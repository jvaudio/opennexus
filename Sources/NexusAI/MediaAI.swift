import AVFoundation
import CoreImage
import Foundation
import ImageIO
import ImagePlayground
import NaturalLanguage
import NexusCore
import Speech
import Translation
import Vision
import os

// MARK: Remove background (Vision subject lift)

public enum SubjectLift {
    public struct NoSubject: LocalizedError {
        public var errorDescription: String? { "No subject found in the image." }
    }

    /// The image with everything but its subject made transparent (PNG data).
    public static func removeBackground(_ data: Data) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
            else { throw NoSubject() }
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: image)
            try handler.perform([request])
            guard let obs = request.results?.first, !obs.allInstances.isEmpty else { throw NoSubject() }
            let buffer = try obs.generateMaskedImage(
                ofInstances: obs.allInstances, from: handler, croppedToInstancesExtent: false)
            let ci = CIImage(cvPixelBuffer: buffer)
            let ctx = CIContext()
            guard let out = ctx.createCGImage(ci, from: ci.extent),
                let png = PNG.data(out)
            else { throw NoSubject() }
            return png
        }.value
    }
}

/// PNG bytes with ImageIO, on every platform.
enum PNG {
    static func data(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}

// MARK: Make a sticker (Image Playground)

public enum StickerMaker {
    public enum Style: String, CaseIterable, Sendable {
        case animation, illustration, sketch
        public var title: String { rawValue.capitalized }
        var playground: ImagePlaygroundStyle {
            switch self {
            case .animation: .animation
            case .illustration: .illustration
            case .sketch: .sketch
            }
        }
    }

    /// Prompt pre-filled from the topic and its branch.
    public static func prompt(for id: NodeID, in c: Canvas) -> String {
        let text = c.nodes[id]?.text ?? ""
        let parent = c.parent(of: id).flatMap { c.nodes[$0]?.text }
        return parent.map { "\(text.lowercased()) for \($0.lowercased())" } ?? text.lowercased()
    }

    /// Up to three images (PNG), made on this Mac.
    public static func make(_ prompt: String, style: Style, limit: Int = 3) async throws -> [Data] {
        let creator = try await ImageCreator()
        var out: [Data] = []
        for try await img in creator.images(for: [.text(prompt)], style: style.playground, limit: limit) {
            if let png = PNG.data(img.cgImage) {
                out.append(png)
            }
        }
        return out
    }
}

// MARK: Translate map (Translation framework)

public enum MapTranslator {
    public struct Options: Sendable {
        public var topicsAndLabels = true
        public var notes = true
        public var keepCode = false
        public init() {}
    }

    /// The map's dominant language (NaturalLanguage), English when it can't tell.
    public static func language(of c: Canvas) -> Locale.Language {
        let r = NLLanguageRecognizer()
        r.processString(c.nodes.values.map(\.text).joined(separator: ". "))
        return Locale.Language(identifier: r.dominantLanguage?.rawValue ?? "en")
    }

    /// The strings a translation needs, in a stable order.
    public static func strings(_ c: Canvas, _ o: Options) -> [String] {
        var out: [String] = []
        for id in c.tops.flatMap({ c.subtree($0) }) {
            guard let n = c.nodes[id] else { continue }
            if o.topicsAndLabels && !(o.keepCode && n.textFormat == "code") {
                out.append(n.text)
                out += n.labels
            }
            if o.notes, let note = n.note?.text, !note.isEmpty { out.append(note) }
        }
        return out
    }

    /// A new canvas with the translated strings; structure and styles untouched.
    public static func translatedCopy(
        _ c: Canvas, _ o: Options, translations: [String: String], id: CanvasID, language: String
    ) -> Canvas {
        var copy = c
        copy.id = id
        copy.title = (translations[c.title] ?? c.title) + (c.title.isEmpty ? "" : " (\(language))")
        for id in c.tops.flatMap({ c.subtree($0) }) {
            guard var n = copy.nodes[id] else { continue }
            if o.topicsAndLabels && !(o.keepCode && n.textFormat == "code") {
                n.text = translations[n.text] ?? n.text
                n.labels = n.labels.map { translations[$0] ?? $0 }
                n.marks = []
            }
            if o.notes, let note = n.note?.text { n.note?.text = translations[note] ?? note }
            copy.nodes[id] = n
        }
        return copy
    }

    /// Translates with an installed language pair (download pairs in System Settings ›
    /// General › Language & Region › Translation Languages).
    public static func translate(_ strings: [String], from: Locale.Language, to: Locale.Language) async throws
        -> [String: String]
    {
        let session = TranslationSession(installedSource: from, target: to)
        let unique = Array(Set(strings.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }))
        let requests = unique.enumerated().map {
            TranslationSession.Request(sourceText: $1, clientIdentifier: "\($0)")
        }
        var out: [String: String] = [:]
        for r in try await session.translations(from: requests) {
            out[r.sourceText] = r.targetText
        }
        return out
    }

    public static func status(from: Locale.Language, to: Locale.Language) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(from: from, to: to)
    }
}

// MARK: Record to map (SpeechAnalyzer)

/// What listens for Record to Map: `MapRecorder`, or a stand-in in tests, which have no microphone.
/// Good for one recording.
@MainActor
public protocol MapRecording: AnyObject {
    /// Called with all that was heard so far.
    var onUpdate: ((String) -> Void)? { get set }
    /// Called when the microphone stops without being told to: another device was plugged in, or a call came.
    var onStopped: (() -> Void)? { get set }
    var elapsed: TimeInterval { get }
    /// The microphone is open and sound comes from it: not while the language is downloaded, or paused.
    var isListening: Bool { get }
    func start() async throws
    func pause()
    func resume() throws
    /// Releases the microphone, then returns the final transcript.
    func stop() async -> String
    /// Releases the microphone at once, and drops what was heard. Also while `start` is still at work,
    /// which then never opens it.
    func cancel()
}

/// The microphone, as `MapRecorder` uses it: the audio engine's, or a stand-in in tests.
@MainActor
protocol MapMicrophone: AnyObject {
    /// It's open and sound comes from it.
    var isListening: Bool { get }
    /// Called when it stops without being told to.
    var onStopped: (() -> Void)? { get set }
    /// Opens it. Its sound goes to `sound`, in `format`.
    func open(for format: AVAudioFormat?, into sound: AsyncStream<AnalyzerInput>.Continuation) throws
    func pause()
    func resume() throws
    /// Releases it, whether or not it was opened, or opened whole.
    func close()
}

/// What writes down the microphone's sound for `MapRecorder`: the system's speech recognition, or a
/// stand-in in tests.
@MainActor
protocol MapSpeech: AnyObject {
    /// Gets the language, which can be a download, and says the format it wants the sound in.
    func prepare() async throws -> AVAudioFormat?
    func start(
        _ sound: AsyncStream<AnalyzerInput>, heard: @escaping @MainActor (_ text: String, _ isFinal: Bool) -> Void
    ) async throws
    /// Writes down what's left once the sound has ended.
    func finish() async
    func cancel()
}

/// Live transcription from the microphone, on this Mac.
@MainActor
public final class MapRecorder: MapRecording {
    public private(set) var transcript = ""
    public private(set) var volatile = ""
    public var onUpdate: ((String) -> Void)?
    public var onStopped: (() -> Void)?
    private let microphone: any MapMicrophone
    private let speech: any MapSpeech
    private var inputBuilder: AsyncStream<AnalyzerInput>.Continuation?
    public private(set) var started: Date?
    /// Stopped or cancelled: `start` opens nothing after that.
    private var over = false
    /// Cancelled: no word that still comes is written down.
    private var dropped = false

    public convenience init() { self.init(microphone: EngineMicrophone(), speech: SystemSpeech()) }

    init(microphone: any MapMicrophone, speech: any MapSpeech) {
        self.microphone = microphone
        self.speech = speech
        microphone.onStopped = { [weak self] in self?.onStopped?() }
    }

    public var elapsed: TimeInterval { started.map { Date().timeIntervalSince($0) } ?? 0 }
    public var isListening: Bool { microphone.isListening }
    /// The finished sentences and the one being said, without a space before or after them.
    private var allHeard: String { (transcript + " " + volatile).trimmingCharacters(in: .whitespaces) }

    public func start() async throws {
        let format = try await speech.prepare()
        // Stopped while the language was looked up or downloaded.
        guard !over else { throw CancellationError() }
        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
        inputBuilder = builder
        try microphone.open(for: format, into: builder)
        started = Date()
        try await speech.start(stream) { [weak self] text, isFinal in self?.heard(text, isFinal: isFinal) }
    }

    private func heard(_ text: String, isFinal: Bool) {
        guard !dropped else { return }
        if isFinal {
            transcript += (transcript.isEmpty ? "" : " ") + text
            volatile = ""
        } else {
            volatile = text
        }
        onUpdate?(allHeard)
    }

    public func pause() { microphone.pause() }

    public func resume() throws { try microphone.resume() }

    /// Stops and returns the final transcript.
    public func stop() async -> String {
        release()
        await speech.finish()
        let t = allHeard
        started = nil
        return t
    }

    public func cancel() {
        dropped = true
        release()
        speech.cancel()
        onUpdate = nil
        onStopped = nil
        transcript = ""
        volatile = ""
        started = nil
    }

    private func release() {
        over = true
        microphone.close()
        inputBuilder?.finish()
    }
}

/// The audio engine's microphone.
@MainActor
final class EngineMicrophone: MapMicrophone {
    var onStopped: (() -> Void)?
    private let engine = AVAudioEngine()
    /// The microphone is being listened to.
    private var tapped = false
    /// When sound last came, on the clock that counts from the device's start; the engine's thread says so.
    private let lastSound = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)
    /// Sound comes many times a second. Without any for this long, the microphone isn't delivering.
    private static let silence: TimeInterval = 5
    private var watches: [any NSObjectProtocol] = []

    var isListening: Bool {
        guard tapped, engine.isRunning, let last = lastSound.withLock({ $0 }) else { return false }
        return ProcessInfo.processInfo.systemUptime - last < Self.silence
    }

    func open(for format: AVAudioFormat?, into sound: AsyncStream<AnalyzerInput>.Continuation) throws {
        let input = engine.inputNode
        let hw = input.outputFormat(forBus: 0)
        let converter = format.flatMap { AVAudioConverter(from: hw, to: $0) }
        let lastSound = lastSound
        input.installTap(onBus: 0, bufferSize: 4096, format: hw) { buffer, _ in
            lastSound.withLock { $0 = ProcessInfo.processInfo.systemUptime }
            guard let converter, let format else {
                sound.yield(AnalyzerInput(buffer: buffer))
                return
            }
            let ratio = format.sampleRate / hw.sampleRate
            guard
                let out = AVAudioPCMBuffer(
                    pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1))
            else { return }
            var given = false
            _ = converter.convert(to: out, error: nil) { _, status in
                if given {
                    status.pointee = .noDataNow
                    return nil
                }
                given = true
                status.pointee = .haveData
                return buffer
            }
            sound.yield(AnalyzerInput(buffer: out))
        }
        tapped = true
        watch()
        engine.prepare()
        try engine.start()
    }

    /// The engine stops by itself when the sound hardware changes (headphones, another microphone), and on
    /// the iPad and the iPhone when a call or another app takes the sound.
    private func watch() {
        let center = NotificationCenter.default
        watches.append(
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.tapped, !self.engine.isRunning else { return }
                    self.onStopped?()
                }
            })
        #if os(iOS)
        watches.append(
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) {
                [weak self] note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard type == AVAudioSession.InterruptionType.began.rawValue else { return }
                MainActor.assumeIsolated {
                    guard let self, self.tapped else { return }
                    self.onStopped?()
                }
            })
        #endif
    }

    func pause() { engine.pause() }

    func resume() throws { try engine.start() }

    func close() {
        watches.forEach { NotificationCenter.default.removeObserver($0) }
        watches = []
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            tapped = false
        }
        engine.stop()
    }
}

/// The system's speech recognition (`SpeechAnalyzer`), in this device's language.
@MainActor
final class SystemSpeech: MapSpeech {
    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var resultsTask: Task<Void, Never>?

    func prepare() async throws -> AVAudioFormat? {
        let locale = Locale.current
        let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) ?? Locale(identifier: "en-US")
        let transcriber = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await install.downloadAndInstall()
        }
        self.transcriber = transcriber
        analyzer = SpeechAnalyzer(modules: [transcriber])
        return await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
    }

    func start(
        _ sound: AsyncStream<AnalyzerInput>, heard: @escaping @MainActor (_ text: String, _ isFinal: Bool) -> Void
    ) async throws {
        guard let transcriber, let analyzer else { return }
        resultsTask = Task { @MainActor in
            do {
                for try await r in transcriber.results { heard(String(r.text.characters), r.isFinal) }
            } catch {}
        }
        try await analyzer.start(inputSequence: sound)
    }

    func finish() async {
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        resultsTask?.cancel()
    }

    func cancel() {
        resultsTask?.cancel()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
    }
}
