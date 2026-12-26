import AVFoundation
import Speech
import Testing

@testable import NexusAI

// Record to Map's recorder itself, with stand-ins for the microphone and for the system's speech
// recognition, which would need a person's permission and a language's download. What `EngineMicrophone`
// does with the audio engine needs a real microphone, and is a person's to check.

/// A microphone that knows whether it's open, and whether sound comes from it.
@MainActor
private final class FakeMicrophone: MapMicrophone {
    var onStopped: (() -> Void)?
    private(set) var isOpen = false
    private(set) var openings = 0
    var hasSound = true
    private var paused = false

    var isListening: Bool { isOpen && hasSound && !paused }

    func open(for format: AVAudioFormat?, into sound: AsyncStream<AnalyzerInput>.Continuation) throws {
        isOpen = true
        openings += 1
    }
    func pause() { paused = true }
    func resume() throws { paused = false }
    func close() { isOpen = false }
}

/// A speech recognition that waits, where the test says so, until it's let go on.
@MainActor
private final class FakeSpeech: MapSpeech {
    enum Step { case download, finish }

    private let waitsAt: Step?
    private var heard: (@MainActor (String, Bool) -> Void)?
    private var waiting: CheckedContinuation<Void, Never>?
    private var watcher: CheckedContinuation<Void, Never>?
    private(set) var cancelled = false

    init(waitsAt: Step? = nil) { self.waitsAt = waitsAt }

    private func pass(_ step: Step) async {
        guard step == waitsAt else { return }
        await withCheckedContinuation {
            waiting = $0
            watcher?.resume()
            watcher = nil
        }
    }

    /// Returns once it waits.
    func reached() async {
        if waiting == nil { await withCheckedContinuation { watcher = $0 } }
    }

    func goOn() {
        waiting?.resume()
        waiting = nil
    }

    func say(_ text: String, isFinal: Bool) { heard?(text, isFinal) }

    func prepare() async throws -> AVAudioFormat? {
        await pass(.download)
        return nil
    }
    func start(
        _ sound: AsyncStream<AnalyzerInput>, heard: @escaping @MainActor (_ text: String, _ isFinal: Bool) -> Void
    ) async throws { self.heard = heard }
    func finish() async { await pass(.finish) }
    func cancel() { cancelled = true }
}

@MainActor
@Suite struct MapRecorderTests {
    @Test func whatIsSaidIsWrittenDown() async throws {
        let (microphone, speech) = (FakeMicrophone(), FakeSpeech())
        let r = MapRecorder(microphone: microphone, speech: speech)
        var updates: [String] = []
        r.onUpdate = { updates.append($0) }
        #expect(!r.isListening)
        try await r.start()
        #expect(microphone.isOpen && r.isListening && r.started != nil)
        speech.say("Ship", isFinal: false)
        speech.say("Ship the beta.", isFinal: true)
        speech.say("In May", isFinal: false)
        #expect(updates == ["Ship", "Ship the beta.", "Ship the beta. In May"])
        #expect(await r.stop() == "Ship the beta. In May")
        #expect(!microphone.isOpen && !r.isListening && r.started == nil)
    }

    enum Moment: CaseIterable {
        case downloading, listening, paused, finishing
    }

    /// Cancelled at any moment: the microphone is released at once, or never opened, and nothing of what
    /// was said is left, nor comes after.
    @Test(arguments: Moment.allCases) func cancellingReleasesTheMicrophone(_ moment: Moment) async {
        let microphone = FakeMicrophone()
        let speech = FakeSpeech(
            waitsAt: moment == .downloading ? .download : moment == .finishing ? .finish : nil)
        let r = MapRecorder(microphone: microphone, speech: speech)
        var updates = 0
        r.onUpdate = { _ in updates += 1 }
        let start = Task { try await r.start() }
        var stop: Task<String, Never>?
        if moment == .downloading {
            await speech.reached()
        } else {
            _ = await start.result
            speech.say("The merger is off.", isFinal: true)
            speech.say("Tell", isFinal: false)
        }
        if moment == .paused { r.pause() }
        if moment == .finishing {
            stop = Task { await r.stop() }
            await speech.reached()
        }
        #expect(microphone.isOpen == (moment == .listening || moment == .paused))
        let before = updates
        r.cancel()
        #expect(!microphone.isOpen && !r.isListening && speech.cancelled)
        #expect(r.transcript.isEmpty && r.volatile.isEmpty && r.started == nil)
        speech.goOn()
        if moment == .downloading {
            await #expect(throws: CancellationError.self) { try await start.value }
            #expect(microphone.openings == 0, "nor opened after")
        }
        if let stop { #expect(await stop.value.isEmpty) }
        speech.say("nobody.", isFinal: true)
        #expect(r.transcript.isEmpty && updates == before && !microphone.isOpen)
    }

    /// It listens only while sound comes from the microphone, and it says when that stops by itself.
    @Test func itSaysWhetherItListens() async throws {
        let (microphone, speech) = (FakeMicrophone(), FakeSpeech(waitsAt: .download))
        let r = MapRecorder(microphone: microphone, speech: speech)
        var stopped = 0
        r.onStopped = { stopped += 1 }
        let start = Task { try await r.start() }
        await speech.reached()
        #expect(!r.isListening, "a download isn't listening")
        speech.goOn()
        try await start.value
        #expect(r.isListening)
        r.pause()
        #expect(!r.isListening)
        try r.resume()
        #expect(r.isListening)
        microphone.hasSound = false
        #expect(!r.isListening)
        microphone.onStopped?()
        #expect(stopped == 1)
        r.cancel()
        microphone.onStopped?()
        #expect(stopped == 1, "not once it's over")
    }
}
