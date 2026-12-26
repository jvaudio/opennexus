import CoreGraphics
import Foundation
import NexusAI
import NexusCore
import NexusInterchange
import NexusScene
import Observation

/// The AI+ sheets (artboard 52).
public enum AISheet: Equatable, Sendable {
    case translate
    case mask
    case sticker(NodeID)
    case record
    case removeBackground(NodeID)
}

/// What is chosen, typed and made in an AI+ sheet, from when it opens until it closes.
@MainActor
@Observable
final class AISheetDraft {
    /// The sheet's work is under way.
    var busy = false
    // Translate
    var target = "es"
    var options = MapTranslator.Options()
    var preview: [String: String] = [:]
    var previewFailed = false
    /// The hits that aren't to be masked, each with its text: another text in the same place is masked.
    private var excluded: Set<Masker.Hit> = []
    // Sticker: `prompt` is nil until the sheet has filled it in from the topic.
    var prompt: String?
    var style = StickerMaker.Style.animation
    var images: [Data] = []
    var error: String?

    func masks(_ hit: Masker.Hit) -> Bool { !excluded.contains(hit) }

    func setMasks(_ on: Bool, _ hit: Masker.Hit) {
        if on { excluded.remove(hit) } else { excluded.insert(hit) }
    }
}

/// The system's own models behind the AI sheets and Image to Map, so that tests can stand in for each.
@MainActor
struct MediaAI {
    typealias ReadImage =
        @MainActor (
            _ data: Data, _ name: String, _ refine: Bool, _ progress: (@Sendable (Int, Int) -> Void)?,
            _ grouping: (@Sendable () -> Void)?
        ) async throws -> Imported

    var recorder: @MainActor () -> any MapRecording = { MapRecorder() }
    var translate: @MainActor ([String], Locale.Language, Locale.Language) async throws -> [String: String] = {
        try await MapTranslator.translate($0, from: $1, to: $2)
    }
    var cutOut: @MainActor (Data) async throws -> Data = { try await SubjectLift.removeBackground($0) }
    var readImage: ReadImage = {
        try await ImageToMap.importImage($0, name: $1, refine: $2, progress: $3, grouping: $4)
    }
}

/// Record to Map while it listens: the microphone, and what was heard so far.
@MainActor
@Observable
public final class RecordingSession {
    @ObservationIgnored let recorder: any MapRecording
    /// The canvas it was started on, whose root gets the transcript.
    let canvas: CanvasID
    var text = ""
    var paused = false
    /// The last words are being written down.
    var stopping = false

    init(recorder: any MapRecording, canvas: CanvasID) {
        self.recorder = recorder
        self.canvas = canvas
    }

    func togglePause() {
        if !paused {
            recorder.pause()
            paused = true
        } else if (try? recorder.resume()) != nil {
            paused = false
        }
    }
}

extension CanvasController {
    public func openAISheet(_ s: AISheet) {
        if mode == .edit { commitEdit() }
        switch s {
        case .translate, .mask, .removeBackground: break
        // Speech recognition isn't the model: without it there are only no key points.
        case .record: aiNotice = nil
        // The rest use Apple's model, whatever provider is chosen.
        default: guard aiCanRun(onDevice: true) else { return }
        }
        recordingError = nil
        aiSheet = s
    }

    public func closeAISheet() { aiSheet = nil }

    /// Closes `sheet`, when its work is done, if it's still the one that's open.
    func closeAISheet(_ sheet: AISheet) { if aiSheet == sheet { closeAISheet() } }

    /// Whether a recording's key points can be made: by the model that answers what nobody asked for.
    var keyPointsCanRun: Bool { ownAIAvailability.canRun }

    // MARK: Translate map

    /// The map's dominant language.
    public var mapLanguage: Locale.Language { MapTranslator.language(of: canvas) }

    /// Writes a translated copy as a new canvas; the original stays. One step.
    public func translateMap(to target: Locale.Language, options: MapTranslator.Options) async {
        let (c, asked) = (canvas, canvasID)
        let source = mapLanguage
        let seals = aiSeals
        do {
            let table = try await mediaAI.translate(MapTranslator.strings(c, options), source, target)
            // Sealed by its password meanwhile: nothing made from it comes (D730).
            guard aiSeals == seals else { return }
            let name = Locale.current.localizedString(forLanguageCode: target.languageCode?.identifier ?? "") ?? ""
            landAI(on: asked) { me in
                let copy = MapTranslator.translatedCopy(
                    c, options, translations: table, id: me.store.model.makeCanvasID(), language: name)
                guard me.addCanvas(copy, after: asked) else { return }
                me.sayAI(Loc.f("Translated to %@ · new canvas", name))
            }
        } catch {
            sayAI(
                Loc.t(
                    "Translation needs the language pair installed: System Settings › General › Language & Region › Translation Languages."
                ), since: seals)
        }
    }

    /// Adds a canvas after `after`, or the current one, as one undo step, and shows it. False when the
    /// edit was turned away.
    @discardableResult
    func addCanvas(_ c: Canvas, actionName: String = Loc.t("New Canvas"), after: CanvasID? = nil) -> Bool {
        var target = c.id
        let added = commitDocument(actionName, focus: canvasID) { d in
            target = d.add([c], after: d.canvasOrder.firstIndex(of: after ?? canvasID))[0]
        }
        guard added != nil else { return false }
        switchCanvas(to: target)
        return true
    }

    // MARK: Data masking

    public var maskHits: [Masker.Hit] { Masker.scan(canvas, options: maskOptions) }

    /// Those that the person hasn't said to leave, in the canvas as it is now.
    var hitsToMask: [Masker.Hit] { maskHits.filter(aiSheetDraft.masks) }

    /// Settings › Privacy & Data › Data masking (`MaskingSettings`, which a guarded
    /// provider reads at each request too).
    public var maskOptions: Masker.Options {
        MaskingSettings.options(bool: { prefs.bool($0) }, string: { prefs.string($0) })
    }

    /// A masked copy for export, Present or sharing, from the hits you kept.
    public func makeMaskedCopy(_ hits: [Masker.Hit]) {
        let copy = Masker.maskedCopy(canvas, hits: hits, id: store.model.makeCanvasID(), options: maskOptions)
        guard addCanvas(copy) else { return }
        sayAI(Loc.n("Masked %lld item · new canvas", "Masked %lld items · new canvas", hits.count))
    }

    // MARK: Remove background (Vision)

    public func removeBackground(_ id: NodeID, replace: Bool) async {
        guard let asset = canvas.nodes[id]?.image?.asset, let data = store.model.assets[asset] else {
            sayAI(Loc.t("This topic has no image"))
            return
        }
        let (seals, asked) = (aiSeals, canvasID)
        do {
            let png = try await mediaAI.cutOut(data)
            guard aiSeals == seals else { return }
            landAI(on: asked) { me in
                let name = me.storeAsset(png, ext: "png")
                me.perform(replace ? Loc.t("Remove Background") : Loc.t("Add Cut-out"), on: asked) { e in
                    e.update(id) { n in
                        if replace {
                            n.image?.asset = name
                        } else {
                            n.attachments.append(AssetRef(asset: name, name: "Cut-out.png"))
                        }
                    }
                }
            }
        } catch {
            sayAI(error.localizedDescription, since: seals)
        }
    }

    // MARK: Make a sticker (Image Playground)

    /// The pick lands on the topic, with its background removed.
    public func applySticker(_ png: Data, to id: NodeID) async {
        let (seals, asked) = (aiSeals, canvasID)
        let cut = (try? await mediaAI.cutOut(png)) ?? png
        guard aiSeals == seals else { return }
        landAI(on: asked) { me in
            let name = me.storeAsset(cut, ext: "png")
            me.perform(Loc.t("Make Sticker"), on: asked) { e in e.update(id) { $0.sticker = AssetRef(asset: name) } }
        }
    }

    // MARK: Record to map (SpeechAnalyzer)

    /// Whether the microphone is open for this window and sound comes from it, which counts as use of the
    /// document (`IdleClock`). Not while a language is downloaded for it, nor while it's paused.
    public var isRecording: Bool { recording.map { !$0.paused && $0.recorder.isListening } ?? false }

    /// The task ends when it listens, or can't.
    @discardableResult
    func startRecording() -> Task<Void, Never>? {
        guard recording == nil else { return nil }
        recordingError = nil
        recordingStopped = false
        recordingCutOff = false
        recordingDropped = false
        let session = RecordingSession(recorder: mediaAI.recorder(), canvas: canvasID)
        let recorder = session.recorder
        recorder.onUpdate = { [weak session] in session?.text = $0 }
        recorder.onStopped = { [weak self, weak session] in
            guard let self, let session, self.recording === session, !session.stopping else { return }
            self.recordingEnding = Task { @MainActor [weak self] in
                // Unless the document was locked meanwhile, or the sheet closed: another may be listening.
                guard let self, self.recording === session else { return }
                if await self.endRecording() { self.recordingCutOff = true }
            }
        }
        recording = session
        return Task { @MainActor [weak self] in
            var failure: (any Error)?
            do { try await recorder.start() } catch { failure = error }
            // Stopped, or the window closed, while it started: the microphone isn't left on.
            guard let self, self.recording === session else { return recorder.cancel() }
            guard let failure else { return }
            self.cancelRecording()
            self.recordingError = Loc.f("Couldn’t start recording: %@", failure.localizedDescription)
        }
    }

    /// Stop: what was said goes into the map. Not if the document is sealed before the last words are
    /// written down (`dropAIContent`).
    func stopRecording() async { _ = await endRecording() }

    /// The same. Whether what was said goes into the map.
    private func endRecording() async -> Bool {
        guard let session = recording, !session.stopping else { return false }
        session.stopping = true
        let transcript = await session.recorder.stop()
        guard recording === session else { return false }
        recording = nil
        closeAISheet(.record)
        let asked = session.canvas
        let said = !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        landAI(on: asked, isTranscript: said) { $0.finishRecording(transcript, on: asked) }
        return true
    }

    /// The microphone is released and what was heard is dropped.
    func cancelRecording() {
        recording?.recorder.cancel()
        recording = nil
    }

    /// The transcript becomes the root's note (one undo); key points arrive as ghosts, by
    /// themselves, so what was said isn't sent off the device whatever provider is chosen (D737).
    /// `asked`: the canvas it was made on. If another is shown, only the note is written there: ghosts
    /// belong to the canvas that's shown.
    public func finishRecording(_ transcript: String, on asked: CanvasID? = nil) {
        let t = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let asked = asked ?? canvasID
        guard let root = store.canvas(asked)?.root else { return }
        perform(Loc.t("Record to Map"), on: asked) { e in
            e.update(root) { n in
                let before = n.note?.text ?? ""
                n.note = Note(text: before.isEmpty ? t : before + "\n\n" + t)
            }
        }
        guard asked == canvasID else { return }
        select(root)
        beginGhosts(
            .ideas, prompt: "Key points from this recording, as topics: \(t.prefix(4000))", anchor: root,
            origin: .byItself)
    }
}
