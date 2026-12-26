import AppKit
import NexusAI
import NexusKeys
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange

// Routing R6: what an AI request was made of is the document's, so nothing of it arrives, or is
// shown, once the document is sealed by its password; a recording is stopped by it; and nothing AI
// says shows over Present. The system's models and the microphone are stand-ins that wait at a gate,
// so each test decides what comes first and none waits on the clock.

/// Where a stand-in waits until the test lets it go on.
@MainActor
final class Gate {
    private var isOpen = false
    private var arrived = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var watcher: CheckedContinuation<Void, Never>?

    func pass() async {
        arrived = true
        watcher?.resume()
        watcher = nil
        if !isOpen { await withCheckedContinuation { waiting = $0 } }
    }

    /// Returns once something waits here.
    func reached() async {
        if !arrived { await withCheckedContinuation { watcher = $0 } }
    }

    func open() {
        isOpen = true
        waiting?.resume()
        waiting = nil
    }
}

/// A microphone that knows whether it's listened to. It opens it even if it was cancelled while it
/// started: closing it again is up to who asked.
@MainActor
final class StandInRecorder: MapRecording {
    var onUpdate: ((String) -> Void)?
    var onStopped: (() -> Void)?
    var elapsed: TimeInterval { 0 }
    var isListening: Bool { microphone && !paused }
    private(set) var microphone = false
    private(set) var paused = false
    var starting: Gate?
    var finishing: Gate?
    var failure: (any Error)?
    static let words = "The merger is off."

    func start() async throws {
        await starting?.pass()
        if let failure { throw failure }
        microphone = true
        onUpdate?(Self.words)
    }

    func pause() { paused = true }
    func resume() throws { paused = false }

    func stop() async -> String {
        microphone = false
        await finishing?.pass()
        return Self.words
    }

    func cancel() { microphone = false }

    /// The microphone stops without being told to.
    func breakOff() {
        microphone = false
        onStopped?()
    }
}

@MainActor
@Suite(.serialized) struct AILockTests {
    struct Failed: LocalizedError {
        var errorDescription: String? { "Merger" }
    }

    /// What a locked document's window shows, with the root of the map that was there.
    static func placeholder(_ root: NodeID) -> DocumentModel {
        var c = NexusCore.Canvas(id: "c1", title: "Locked", rootText: "Locked")
        if c.root != root, let n = c.nodes.removeValue(forKey: c.root) {
            c.nodes[root] = n
            c.root = root
        }
        return DocumentModel(canvases: [c])
    }

    static func height(_ c: CanvasController) -> CGFloat {
        NSHostingView(rootView: AIMessagesView(controller: c)).fittingSize.height
    }

    // MARK: Nothing arrives in a locked document (D730)

    /// The requests that work outside the document's router; ideas, answers and summaries are in
    /// `AIRoutingTests.nothingComesOnceSealed`.
    enum Kind: CaseIterable {
        case translation, cutOut, cutOutBesides, sticker, image, mergedImage
    }

    @Test(arguments: Kind.allCases, [false, true])
    func nothingArrivesOnceSealed(_ kind: Kind, _ fails: Bool) async throws {
        let r = RoutedCanvas()
        let c = r.c
        let root = r.h.canvas.root
        let gate = Gate()
        c.mediaAI.translate = { strings, _, _ in
            await gate.pass()
            if fails { throw Failed() }
            return Dictionary(strings.map { ($0, $0 + "!") }, uniquingKeysWith: { a, _ in a })
        }
        c.mediaAI.cutOut = { _ in
            await gate.pass()
            if fails { throw Failed() }
            return Data("cut".utf8)
        }
        c.mediaAI.readImage = { _, name, _, progress, grouping in
            await gate.pass()
            progress?(1, 3)
            grouping?()
            if fails { throw Failed() }
            return Imported(
                canvases: [NexusCore.Canvas(id: "c1", title: "Read", rootText: "Read")],
                report: ImportReport(source: name, format: "Image"))
        }
        if kind == .cutOut || kind == .cutOutBesides {
            let name = c.storeAsset(Data("picture".utf8), ext: "png")
            c.perform("Picture") { e in e.update(root) { $0.image = AssetRef(asset: name) } }
        }
        let work: Task<Void, Never>
        switch kind {
        case .translation:
            work = Task { await c.translateMap(to: Locale.Language(identifier: "es"), options: .init()) }
        case .cutOut: work = Task { await c.removeBackground(root, replace: true) }
        case .cutOutBesides: work = Task { await c.removeBackground(root, replace: false) }
        case .sticker: work = Task { await c.applySticker(Data("sticker".utf8), to: root) }
        case .image: work = c.importImage(Data(), name: "Plan.png")
        case .mergedImage:
            c.openMerge()
            work = c.readMergeImage(Data(), name: "Plan.png")
        }
        await gate.reached()
        let locked = Self.placeholder(root)
        r.h.store.seal(showing: locked)
        gate.open()
        await work.value
        // What the stand-in said on the way is on the main actor's queue before this is.
        await Task { @MainActor in }.value
        #expect(r.h.store.model == locked && c.canvasID == "c1" && c.toast == nil)
        #expect(c.importReport == nil && c.mergeState?.sources.isEmpty != false)
    }

    /// Nor in one that was unlocked again by then: what was asked for before is over.
    @Test func nothingArrivesOnceUnlockedAgain() async {
        let r = RoutedCanvas()
        let gate = Gate()
        r.c.mediaAI.translate = { _, _, _ in
            await gate.pass()
            return [:]
        }
        let document = launchPlanDocument()
        let work = Task { await r.c.translateMap(to: Locale.Language(identifier: "es"), options: .init()) }
        await gate.reached()
        r.h.store.seal(showing: Self.placeholder(r.h.canvas.root))
        r.h.store.replace(with: document)
        #expect(!r.h.store.ai.sealed)
        gate.open()
        await work.value
        #expect(r.h.store.model.canvasOrder == document.canvasOrder && r.c.toast == nil)
    }

    /// The sheets show the document's text (a translation's preview, what masking finds, a sticker's
    /// prompt), so they go too.
    @Test func theSheetsGoOnceSealed() {
        let r = RoutedCanvas()
        r.c.mediaAI.translate = { _, _, _ in [:] }
        let root = r.h.canvas.root
        for sheet in [AISheet.translate, .mask, .sticker(root), .record, .removeBackground(root)] {
            r.c.openAISheet(sheet)
            #expect(r.c.aiSheet == sheet)
            r.h.store.seal(showing: Self.placeholder(root))
            #expect(r.c.aiSheet == nil, "\(sheet)")
        }
    }

    // MARK: Record to Map

    func recording(_ recorder: StandInRecorder) -> RoutedCanvas {
        let r = RoutedCanvas()
        r.c.mediaAI.recorder = { recorder }
        r.c.openAISheet(.record)
        return r
    }

    @Test func aRecordingGoesIntoTheMap() async {
        let microphone = StandInRecorder()
        let r = recording(microphone)
        await r.c.startRecording()?.value
        #expect(microphone.microphone && r.c.isRecording && r.c.recording?.text == StandInRecorder.words)
        await r.c.stopRecording()
        #expect(!microphone.microphone && !r.c.isRecording && r.c.aiSheet == nil && !r.c.recordingStopped)
        #expect(r.h.canvas.nodes[r.h.canvas.root]?.note?.text == StandInRecorder.words)
    }

    enum Moment: CaseIterable {
        case starting, listening, paused, finishing
    }

    /// Locked by hand, or sealed by another device, at any moment of a recording: the microphone is
    /// released, nothing of what was said is in the locked map, and it's said why, until OK.
    @Test(arguments: Moment.allCases) func aLockStopsTheRecording(_ moment: Moment) async {
        let microphone = StandInRecorder()
        let gate = Gate()
        if moment == .starting { microphone.starting = gate }
        if moment == .finishing { microphone.finishing = gate }
        let r = recording(microphone)
        let none = Self.height(r.c)
        let start = r.c.startRecording()
        var stop: Task<Void, Never>?
        if moment == .starting { await gate.reached() } else { await start?.value }
        if moment == .paused { r.c.recording?.togglePause() }
        if moment == .finishing {
            stop = Task { await r.c.stopRecording() }
            await gate.reached()
        }
        #expect(microphone.microphone == (moment == .listening || moment == .paused))
        let locked = Self.placeholder(r.h.canvas.root)
        r.h.store.seal(showing: locked)
        #expect(!microphone.microphone && r.c.recording == nil && !r.c.isRecording && r.c.aiSheet == nil)
        gate.open()
        await start?.value
        await stop?.value
        #expect(!microphone.microphone, "nor opened after")
        #expect(r.h.store.model == locked && r.c.ghosts == nil && r.c.recordingError == nil)
        #expect(r.c.recordingStopped && Self.height(r.c) > none)
        r.c.recordingStopped = false
        #expect(Self.height(r.c) == none)
    }

    /// The same for a recording without Apple's model, which has a transcript and no key points.
    @Test func aLockStopsARecordingWithoutAModel() async {
        let microphone = StandInRecorder()
        let r = RoutedCanvas(nil, apple: .off)
        r.c.mediaAI.recorder = { microphone }
        r.c.openAISheet(.record)
        await r.c.startRecording()?.value
        #expect(microphone.microphone && r.c.isRecording && !r.c.keyPointsCanRun)
        let locked = Self.placeholder(r.h.canvas.root)
        r.h.store.seal(showing: locked)
        #expect(!microphone.microphone && r.c.recording == nil && r.c.aiSheet == nil && r.c.recordingStopped)
        #expect(r.h.store.model == locked && r.c.ghosts == nil && r.c.aiNotice == nil)
    }

    /// While the language is downloaded the microphone isn't open, so the document can still lock.
    @Test func aDownloadIsntUse() async {
        let microphone = StandInRecorder()
        let gate = Gate()
        microphone.starting = gate
        let r = recording(microphone)
        let start = r.c.startRecording()
        await gate.reached()
        #expect(r.c.recording != nil && !r.c.isRecording)
        gate.open()
        await start?.value
        #expect(r.c.isRecording)
    }

    /// The microphone stops by itself: that ends the recording as Stop does, with what was said in the
    /// map, it isn't use of the document any more, and it's said, until OK.
    @Test func aMicrophoneThatStopsEndsTheRecording() async {
        let microphone = StandInRecorder()
        let r = recording(microphone)
        let none = Self.height(r.c)
        await r.c.startRecording()?.value
        microphone.breakOff()
        #expect(!r.c.isRecording)
        await r.c.recordingEnding?.value
        #expect(r.c.recording == nil && r.c.aiSheet == nil)
        #expect(r.h.canvas.nodes[r.h.canvas.root]?.note?.text == StandInRecorder.words)
        #expect(r.c.recordingCutOff && !r.c.recordingStopped && Self.height(r.c) > none)
        r.c.recordingCutOff = false
        #expect(Self.height(r.c) == none)
    }

    /// One that stopped by itself and was closed before its end came doesn't end the next one.
    @Test func aMicrophoneThatStoppedDoesntEndTheNextRecording() async {
        let (first, second) = (StandInRecorder(), StandInRecorder())
        let r = recording(first)
        await r.c.startRecording()?.value
        first.breakOff()
        r.c.closeAISheet()
        r.c.mediaAI.recorder = { second }
        r.c.openAISheet(.record)
        let start = r.c.startRecording()
        await r.c.recordingEnding?.value
        await start?.value
        #expect(r.c.isRecording && second.microphone && r.c.aiSheet == .record)
        #expect(!r.c.recordingCutOff && r.h.canvas.nodes[r.h.canvas.root]?.note == nil)
    }

    /// Locked while its last words are written down: what was said is dropped, and the lock is why.
    @Test func aLockAfterTheMicrophoneStoppedDropsTheRecording() async throws {
        let microphone = StandInRecorder()
        let gate = Gate()
        microphone.finishing = gate
        let r = recording(microphone)
        await r.c.startRecording()?.value
        microphone.breakOff()
        let ending = try #require(r.c.recordingEnding)
        await gate.reached()
        let locked = Self.placeholder(r.h.canvas.root)
        r.h.store.seal(showing: locked)
        gate.open()
        await ending.value
        #expect(r.h.store.model == locked && r.c.recordingStopped && !r.c.recordingCutOff)
    }

    /// A lock with no recording says nothing of one.
    @Test func aLockWithoutARecordingSaysNothing() {
        let r = RoutedCanvas()
        r.h.store.seal(showing: Self.placeholder(r.h.canvas.root))
        #expect(!r.c.recordingStopped)
    }

    /// However the sheet goes, the microphone doesn't stay on without it.
    @Test(arguments: [false, true]) func theMicrophoneGoesWithTheSheet(_ starting: Bool) async {
        let microphone = StandInRecorder()
        let gate = Gate()
        if starting { microphone.starting = gate }
        let r = recording(microphone)
        let start = r.c.startRecording()
        if starting { await gate.reached() } else { await start?.value }
        r.c.closeAISheet()
        gate.open()
        await start?.value
        #expect(!microphone.microphone && r.c.recording == nil && !r.c.recordingStopped)
        #expect(r.h.canvas.nodes[r.h.canvas.root]?.note == nil)
    }

    @Test func aRecordingThatCantStartSaysWhy() async {
        let microphone = StandInRecorder()
        microphone.failure = Failed()
        let r = recording(microphone)
        await r.c.startRecording()?.value
        #expect(r.c.recording == nil && r.c.recordingError == "Couldn’t start recording: Merger")
        #expect(r.c.aiSheet == .record)
    }

    // MARK: Present

    /// No card, toast or notice of AI's shows over Present, whichever came first; each is there when it
    /// ends. The app's own toasts still show.
    @Test(arguments: [CanvasViewMode.canvas, .outline, .gantt], [false, true])
    func nothingOfAIsShowsOverPresent(_ mode: CanvasViewMode, _ before: Bool) async {
        let r = RoutedCanvas()
        let c = r.c
        r.settings.recordConsent(for: "openai")
        c.mediaAI.translate = { _, _, _ in [:] }
        c.viewMode = mode
        let none = Self.height(c)
        func views() -> [CGFloat] {
            [
                NSHostingView(rootView: AINoticeView(controller: c)).fittingSize.height,
                NSHostingView(rootView: AIIdeasCard(controller: c)).fittingSize.height,
                NSHostingView(rootView: AIAnswerCard(controller: c)).fittingSize.height,
                NSHostingView(rootView: RecordingStoppedCard(controller: c)).fittingSize.height,
                NSHostingView(rootView: AISheetView(controller: c)).fittingSize.height,
                NSHostingView(rootView: PromptBarView(controller: c)).fittingSize.height,
            ]
        }
        let empty = views()
        if !before { c.startPresent() }
        c.requestGhosts()
        await r.finish()
        c.promptBar = PromptBarState(anchor: r.h.canvas.root)
        c.aiNotice = "A notice"
        c.aiAnswerWaits = AIAnswerWaiting(canvas: "c1", chat: "chat1")
        c.recordingStopped = true
        c.openAISheet(.translate)
        c.aiNotice = "A notice"
        c.sayAI("Couldn’t answer")
        if before { c.startPresent() }
        #expect(c.ghosts?.ideas.isEmpty == false)
        #expect(c.toast == nil && Self.height(c) == none && views() == empty)
        #expect(!c.scene.nodes.keys.contains(CanvasController.ghostID(0)), "nor on the slide")
        c.showToast("Saved")
        #expect(c.toast?.text == "Saved")
        c.endPresent()
        #expect(c.toast?.text == "Couldn’t answer" && Self.height(c) > none)
        #expect(zip(views(), empty).allSatisfy { $0 > $1 })
        #expect(c.scene.nodes.keys.contains(CanvasController.ghostID(0)))
    }

    /// What the person has typed is still there when Present ends.
    @Test(arguments: [false, true]) func whatIsTypedSurvivesPresent(_ inSheet: Bool) async throws {
        let h = CanvasHarness()
        let c = h.controller
        if inSheet { c.aiSheet = .sticker(h.canvas.root) } else { c.promptBar = PromptBarState(anchor: h.canvas.root) }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host: NSView =
            inSheet
            ? NSHostingView(rootView: AISheetView(controller: c))
            : NSHostingView(rootView: PromptBarView(controller: c))
        window.contentView = host
        func field() async -> NSTextField? {
            for _ in 0..<20 {
                host.layoutSubtreeIfNeeded()
                try? await Task.sleep(for: .milliseconds(10))
            }
            return Self.fields(in: host).first
        }
        let typing = try #require(await field())
        window.makeFirstResponder(typing)
        let editor = try #require(typing.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("A lighthouse", replacementRange: editor.selectedRange())
        c.startPresent()
        #expect(await field() == nil)
        c.endPresent()
        #expect(await field()?.stringValue == "A lighthouse")
    }

    /// What's chosen and made in a sheet, and that it's at work, is kept while it's hidden, and goes when it
    /// closes, another opens or the document is locked.
    @Test func aSheetsDraftIsKeptUntilItCloses() {
        let r = RoutedCanvas()
        r.c.openAISheet(.translate)
        let draft = r.c.aiSheetDraft
        (draft.target, draft.busy) = ("fr", true)
        r.c.startPresent()
        r.c.endPresent()
        #expect(r.c.aiSheetDraft === draft && draft.target == "fr" && draft.busy)
        r.c.openAISheet(.mask)
        #expect(r.c.aiSheetDraft !== draft && !r.c.aiSheetDraft.busy)
        let hit = Masker.scan(Canvas(id: "c1", title: "", rootText: "dana@acme.io"))[0]
        r.c.aiSheetDraft.setMasks(false, hit)
        #expect(!r.c.aiSheetDraft.masks(hit))
        r.c.closeAISheet()
        #expect(r.c.aiSheetDraft.masks(hit))
        r.c.aiSheet = .sticker(r.h.canvas.root)
        r.c.aiSheetDraft.images = [Data("sticker".utf8)]
        r.h.store.seal(showing: Self.placeholder(r.h.canvas.root))
        #expect(r.c.aiSheetDraft.images.isEmpty)
    }

    /// What the person said not to mask is that text. Another's text in its place, which can come while Present
    /// hides the sheet, is masked until the person says otherwise.
    @Test func anotherTextIsMaskedAgain() throws {
        let h = CanvasHarness()
        let c = h.controller
        let root = h.canvas.root
        func say(_ text: String) {
            var after = h.store.model
            after.canvases[c.canvasID]?.nodes[root]?.text = text
            h.store.applyRemote(h.store.model.canvasSetPatch(to: after, focus: c.canvasID, actionName: ""))
        }
        say("Ask press@acme.io")
        c.openAISheet(.mask)
        let hit = try #require(c.maskHits.first { $0.kind == .emails })
        c.aiSheetDraft.setMasks(false, hit)
        #expect(!c.hitsToMask.contains { $0.kind == .emails })
        c.startPresent()
        say("Ask dana@acme.io")
        c.endPresent()
        #expect(c.hitsToMask.filter { $0.kind == .emails }.map(\.text) == ["dana@acme.io"])
        say("Ask press@acme.io")
        #expect(!c.hitsToMask.contains { $0.kind == .emails }, "the text that was left is left")
    }

    static func fields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { v in ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + fields(in: v) }
    }

    /// How far a reading is isn't news once Present ends.
    @Test func progressIsntSaidAfterPresent() {
        let r = RoutedCanvas()
        r.c.sayAI("Reading…", progress: true)
        #expect(r.c.toast?.text == "Reading…")
        r.c.startPresent()
        r.c.sayAI("Grouping…", progress: true)
        #expect(r.c.toast == nil)
        r.c.endPresent()
        #expect(r.c.toast == nil)
    }

    /// The consent sheet waits too, with nothing sent or agreed to, and Present has the keys meanwhile.
    @Test(arguments: [false, true]) func theConsentSheetWaitsForPresentToEnd(_ before: Bool) async throws {
        let r = RoutedCanvas()
        if !before { r.c.startPresent() }
        await r.ask()
        #expect((r.c.consentShowing != nil) == before)
        if before { r.c.startPresent() }
        try #require(r.c.aiConsent != nil && r.c.consentShowing == nil && r.sheet.shown == nil)
        r.send()
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
        #expect(r.c.handleKey(KeyChord([], .right), characters: nil) == .handled && r.c.present?.index == 1)
        await withCheckedContinuation { shown in
            r.c.onConsentPlace = {
                r.c.onConsentPlace = nil
                shown.resume()
            }
            r.c.endPresent()
        }
        #expect(r.c.consentShowing === r.sheet && r.transport.requests.isEmpty)
        r.send()
        await r.finish()
        #expect(r.transport.requests.count == 1)
    }

    /// Sealed during Present: what AI had to say is dropped with the rest.
    @Test func nothingIsSaidAfterPresentOnceSealed() {
        let r = RoutedCanvas()
        r.c.startPresent()
        r.c.sayAI("Couldn’t answer: Plan")
        r.h.store.seal(showing: Self.placeholder(r.h.canvas.root))
        r.c.endPresent()
        #expect(r.c.toast == nil)
    }

    /// What AI made comes once Present ends, however it ends: until then the slides, the canvas shown and
    /// the document are as they were, and no report shows. Locked meanwhile, it doesn't come at all.
    @Test(arguments: [Kind.translation, .cutOut, .cutOutBesides, .sticker, .image], Ending.allCases)
    func nothingArrivesDuringPresent(_ kind: Kind, _ ending: Ending) async {
        let r = RoutedCanvas()
        let c = r.c
        let root = r.h.canvas.root
        Self.answer(c)
        if kind == .cutOut || kind == .cutOutBesides {
            let name = c.storeAsset(Data("picture".utf8), ext: "png")
            c.perform("Picture") { e in e.update(root) { $0.image = AssetRef(asset: name) } }
        }
        c.startPresent()
        let before = r.h.store.model
        switch kind {
        case .translation: await c.translateMap(to: Locale.Language(identifier: "es"), options: .init())
        case .cutOut: await c.removeBackground(root, replace: true)
        case .cutOutBesides: await c.removeBackground(root, replace: false)
        case .sticker: await c.applySticker(Data("sticker".utf8), to: root)
        default: await c.importImage(Data(), name: "Plan.png").value
        }
        #expect(r.h.store.model == before && c.canvasID == "c1" && c.importReport == nil && c.toast == nil)
        let locked = Self.placeholder(root)
        switch ending {
        case .end: c.endPresent()
        case .onSlide: c.endPresentOnSlide()
        case .locked:
            r.h.store.seal(showing: locked)
            c.endPresent()
        }
        if ending == .locked {
            #expect(r.h.store.model == locked && c.canvasID == "c1" && c.importReport == nil && c.toast == nil)
            return
        }
        #expect(c.present == nil && r.h.store.model != before)
        #expect((c.importReport != nil) == (kind == .image))
        #expect((c.canvasID != "c1") == (kind == .image || kind == .translation))
        #expect(c.canvas.nodes[c.selection.primary] != nil)
    }

    enum Ending: CaseIterable {
        case end, onSlide, locked
    }

    /// The system's models, answering at once.
    static func answer(_ c: CanvasController) {
        c.mediaAI.translate = { strings, _, _ in
            Dictionary(strings.map { ($0, $0 + "!") }, uniquingKeysWith: { a, _ in a })
        }
        c.mediaAI.cutOut = { _ in Data("cut".utf8) }
        c.mediaAI.readImage = { _, name, _, _, _ in
            Imported(
                canvases: [NexusCore.Canvas(id: "c1", title: "Read", rootText: "Read")],
                report: ImportReport(source: name, format: "Image"))
        }
    }

    /// An untouched map, which the picture's fills, isn't filled under the slide either.
    @Test func anUntouchedMapIsntFilledDuringPresent() async {
        let h = CanvasHarness()
        Self.answer(h.controller)
        let before = h.store.model
        h.controller.startPresent()
        await h.controller.importImage(Data(), name: "Plan.png").value
        #expect(h.store.model == before && h.controller.importReport == nil)
        h.controller.endPresent()
        #expect(h.text(h.canvas.root) == "Read" && h.controller.canvasID == "c1")
        #expect(h.controller.importReport != nil)
    }

    /// A recording whose microphone stopped during Present: its transcript, and the ideas, wait too.
    @Test func aRecordingThatEndsDuringPresentWaits() async {
        let microphone = StandInRecorder()
        let r = recording(microphone)
        await r.c.startRecording()?.value
        r.c.startPresent()
        let before = r.h.store.model
        microphone.breakOff()
        await r.c.recordingEnding?.value
        #expect(r.c.recording == nil && r.h.store.model == before)
        r.c.endPresent()
        #expect(r.h.canvas.nodes[r.h.canvas.root]?.note?.text == StandInRecorder.words && r.c.recordingCutOff)
    }

    // MARK: Undo (D921)

    /// What's done before the lock.
    enum Step: CaseIterable {
        case translationUndone, edit, editUndone
    }

    static func rename(_ c: CanvasController, _ text: String) {
        c.perform("Rename") { e in e.update(e.canvas.root) { $0.text = text } }
    }

    /// A lock takes the undo and redo steps with it: each holds the document's content, and would put it
    /// back over the placeholder. After the unlock the history starts empty, and works.
    @Test(arguments: Step.allCases) func aLockForgetsTheSteps(_ step: Step) async {
        let r = RoutedCanvas()
        let store = r.h.store
        Self.answer(r.c)
        if step == .translationUndone {
            await r.c.translateMap(to: Locale.Language(identifier: "es"), options: .init())
        } else {
            Self.rename(r.c, "The merger")
        }
        if step != .edit { #expect(r.h.undo.undo(store)) }
        #expect(step == .edit ? r.h.undo.stack.canUndo : r.h.undo.stack.canRedo)
        let document = store.model
        let locked = Self.placeholder(r.h.canvas.root)
        store.seal(showing: locked)
        #expect(!r.h.undo.stack.canUndo && !r.h.undo.stack.canRedo)
        #expect(!r.h.undo.redo(store) && !r.h.undo.undo(store))
        #expect(store.model == locked && r.c.canvasID == "c1")
        // Something put into the placeholder isn't a step of the document's either.
        Self.rename(r.c, "Captured")
        store.replace(with: document)
        #expect(!r.h.undo.undo(store) && !r.h.undo.redo(store) && store.model == document)
        Self.rename(r.c, "After")
        #expect(r.h.undo.undo(store) && store.model.canvases == document.canvases)
    }

    /// The same through the undo manager that Edit › Undo and Redo ask, locked and unlocked as the Mac's
    /// document does it (`NexusDocument.lockNow`, `unlock`). A text field's steps, which are on the same
    /// manager and hold what was typed, go too.
    @Test(arguments: Step.allCases) func theMenusUndoFindsNothingOnceLocked(_ step: Step) async {
        let r = RoutedCanvas()
        let store = r.h.store
        let manager = UndoManager()
        manager.groupsByEvent = false
        let registrar = UndoManagerRegistrar { manager }
        store.undoRegistrar = registrar
        Self.answer(r.c)
        let field = NSTextField(string: "The merger")
        manager.beginUndoGrouping()
        manager.registerUndo(withTarget: field) { f in MainActor.assumeIsolated { f.stringValue = "" } }
        manager.endUndoGrouping()
        manager.beginUndoGrouping()
        if step == .translationUndone {
            await r.c.translateMap(to: Locale.Language(identifier: "es"), options: .init())
        } else {
            Self.rename(r.c, "The merger")
        }
        manager.endUndoGrouping()
        if step != .edit { manager.undo() }
        #expect(manager.canUndo && manager.canRedo == (step != .edit))
        let document = store.model
        SessionFile.locked(store, placeholder: Self.placeholder(r.h.canvas.root))
        let locked = store.model
        #expect(!manager.canUndo && !manager.canRedo)
        manager.redo()
        manager.undo()
        #expect(store.model == locked)
        SessionFile.unlocked(store, document)
        #expect(!manager.canUndo && !manager.canRedo)
        manager.beginUndoGrouping()
        Self.rename(r.c, "After")
        manager.endUndoGrouping()
        manager.undo()
        #expect(store.model.canvases == document.canvases)
        withExtendedLifetime(registrar) {}
    }

    /// A label still being typed: its editor's own steps go with it.
    @Test func aLockForgetsTheTyping() throws {
        let h = CanvasHarness(model: launchPlanDocument())
        h.controller.select(h.canvas.root)
        h.controller.beginEditing(replacingWith: "")
        let typing = try #require(h.host.canvasView.editor.undoManager)
        typing.registerUndo(withTarget: h.host.canvasView.editor) { e in
            MainActor.assumeIsolated { e.string = "The merger" }
        }
        SessionFile.locked(h.store, placeholder: Self.placeholder(h.canvas.root))
        #expect(h.controller.edit == nil && !typing.canUndo && !typing.canRedo)
    }
}
