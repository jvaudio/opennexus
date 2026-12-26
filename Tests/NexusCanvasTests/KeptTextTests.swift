import AppKit
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// OPN-382: text being typed is never dropped because its topic or canvas was removed meanwhile.
@MainActor
@Suite struct KeptTextTests {
    let h: CanvasHarness
    let pasteboard = MemoryPasteboard()

    init() {
        var doc = launchPlanDocument()
        doc.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
        doc.canvasOrder = ["c1", "c2"]
        h = CanvasHarness(model: doc)
        h.controller.pasteboard = pasteboard
    }

    func node(_ text: String) -> NodeID { h.canvas.nodes.first { $0.value.text == text }!.key }

    func type(_ text: String, in id: NodeID) {
        h.controller.beginEditing(id)
        h.controller.editorTextDidChange(text)
    }

    /// Someone else's edit, as a live session applies it.
    func documentRemotely(_ edit: (inout DocumentModel) -> Void) {
        var after = h.store.model
        edit(&after)
        h.store.applyRemote(h.store.model.canvasSetPatch(to: after, focus: "c1", actionName: ""))
    }

    func remotely(_ edit: (inout CanvasEditor) throws -> Void) rethrows {
        var e = CanvasEditor(h.store.model.canvases["c1"]!)
        try edit(&e)
        h.store.applyRemote(e.patch(actionName: ""))
    }

    @Test func aRemovedTopicsTextIsShownToCopy() throws {
        let pricing = node("Pricing")
        type("Pricing in detail", in: pricing)
        try remotely { try $0.delete([pricing]) }
        #expect(h.controller.mode == .select && h.controller.edit == nil)
        #expect(h.controller.keptTexts == ["Pricing in detail"])
        h.controller.copyKeptTexts()
        #expect(pasteboard.string(forType: .string) == "Pricing in detail")
        #expect(h.controller.keptTexts.isEmpty, "copied, so the card closes")
    }

    /// A canvas someone deleted stays deleted (D782): its text is shown, and the person is on a
    /// canvas that exists.
    @Test func aRemovedCanvassTextIsShownToCopy() {
        h.controller.switchCanvas(to: "c2")
        type("Risks we know", in: h.canvas.root)
        documentRemotely {
            $0.canvases["c2"] = nil
            $0.canvasOrder = ["c1"]
        }
        #expect(h.controller.canvasID == "c1" && h.controller.mode == .select)
        #expect(h.controller.keptTexts == ["Risks we know"])
        #expect(h.store.model.canvasOrder == ["c1"])
    }

    /// A label whose relationship was removed, while the topics it joined are still there.
    @Test func aRemovedRelationshipsLabelIsShownToCopy() throws {
        let (a, b) = (node("Pricing"), node("Channels"))
        remotely { _ = $0.connect(a, to: b, label: "drives") }
        let id = try #require(h.canvas.relationships.first?.id)
        h.controller.beginEditingElement(.relationship(id))
        h.controller.editorTextDidChange("pays for")
        remotely { e in e.updateMeta { $0.relationships = [] } }
        #expect(h.controller.mode == .select)
        #expect(h.controller.keptTexts == ["pays for"])
    }

    /// Nothing typed, nothing to keep.
    @Test func anUntouchedEditorJustCloses() throws {
        let pricing = node("Pricing")
        h.controller.beginEditing(pricing)
        try remotely { try $0.delete([pricing]) }
        #expect(h.controller.mode == .select && h.controller.keptTexts.isEmpty)
    }

    /// Another person's edit elsewhere leaves the editor open with its text.
    @Test func otherEditsLeaveTheEditorAlone() {
        let (pricing, channels) = (node("Pricing"), node("Channels"))
        type("Pricing in detail", in: pricing)
        remotely { $0.setText(channels, "Channels (Ben)") }
        #expect(h.controller.mode == .edit && h.controller.edit?.text == "Pricing in detail")
        #expect(h.controller.keptTexts.isEmpty)
    }

    /// One change made of several patches, the first of which takes the canvas away: the text goes
    /// back where it was typed.
    @Test func aPlaceThatIsBackByTheEndOfTheChangeKeepsItsText() {
        h.controller.switchCanvas(to: "c2")
        let root = h.canvas.root
        type("Risks we know", in: root)
        let with = h.store.model
        var without = with
        without.canvases["c2"] = nil
        without.canvasOrder = ["c1"]
        h.store.change {
            h.store.applyRemote(with.canvasSetPatch(to: without, focus: "c1", actionName: ""))
            h.store.applyRemote(without.canvasSetPatch(to: with, focus: "c1", actionName: ""))
        }
        #expect(h.controller.keptTexts.isEmpty)
        #expect(h.controller.canvasID == "c2" && h.controller.mode == .edit, "and so does the person")
        h.controller.commitEdit()
        #expect(h.store.model.canvases["c2"]?.nodes[root]?.text == "Risks we know")
    }

    /// A canvas the person deletes while typing on it takes the text with it, and undo brings both.
    @Test func deletingTheCanvasYouTypeOnIsYourOwnDoing() {
        h.controller.switchCanvas(to: "c2")
        let root = h.canvas.root
        type("Risks we know", in: root)
        h.controller.deleteCanvas()
        #expect(h.controller.keptTexts.isEmpty && h.store.model.canvasOrder == ["c1"])
        h.undo.undo(h.store)
        #expect(h.store.model.canvases["c2"]?.nodes[root]?.text == "Risks we know")
    }

    // MARK: D882

    /// Another device's change to the first canvas comes in through the file while this person types
    /// on the second. The change names the first canvas, as the iPad's did.
    @Test func aChangeFromElsewhereLeavesAPersonTypingWhereTheyAre() throws {
        h.controller.switchCanvas(to: "c2")
        let root = h.canvas.root
        type("Risks we know", in: root)
        let base = h.store.model
        var disk = base
        for id in ["c1", "c2"] as [CanvasID] {
            var e = CanvasEditor(try #require(disk.canvases[id]))
            try e.addChild(of: e.canvas.root, text: "From the Mac")
            disk.canvases[id] = e.canvas
        }
        #expect(h.store.mergeExternal(disk, base: base, focus: "c1") == [])
        #expect(h.controller.canvasID == "c2" && h.controller.mode == .edit, "moved")
        #expect(h.controller.edit?.text == "Risks we know" && h.controller.keptTexts.isEmpty)
        #expect(h.controller.scene.nodes.count == 2, "what changed on this canvas is drawn")
        h.controller.commitEdit()
        #expect(h.store.model.canvases["c2"]?.nodes[root]?.text == "Risks we know")
        #expect(h.store.model.canvases["c1"]?.nodes.values.contains { $0.text == "From the Mac" } == true)
    }

    /// With nobody typing, a merge of iCloud's versions stays on the canvas in view too.
    @Test func mergingVersionsStaysOnTheCanvasInView() throws {
        h.controller.switchCanvas(to: "c2")
        let base = h.store.model
        var theirs = base
        theirs.canvases["c1"]?.title = "Launch plan (Mac)"
        let url = URL(filePath: "/tmp/plan.nexus")
        let versions = ArrivingVersions([url])
        _ = ConflictCopies.mergeVersions(
            of: url, into: h.store, base: base, focus: h.controller.canvasID, versions: versions
        ) { _ in theirs }
        #expect(h.store.model.canvases["c1"]?.title == "Launch plan (Mac)")
        #expect(h.controller.canvasID == "c2")
    }

    /// The topic goes and comes back while a word is half typed: the next key continues it, at the
    /// caret, through the real editor.
    @Test func theEditorReopensWithTheCaretWhereItWas() throws {
        let pricing = node("Pricing")
        h.controller.select(pricing)
        h.controller.beginEditing(replacingWith: "")
        h.type("Hello wold")
        h.host.canvasView.editor.setSelectedRange(NSRange(location: 8, length: 0))
        let with = h.store.model
        var without = with
        var e = CanvasEditor(try #require(with.canvases["c1"]))
        try e.delete([pricing])
        without.canvases["c1"] = e.canvas
        h.store.change {
            h.store.applyRemote(with.canvasSetPatch(to: without, focus: "c1", actionName: ""))
            h.store.applyRemote(without.canvasSetPatch(to: with, focus: "c1", actionName: ""))
        }
        h.type("r")
        #expect(h.controller.edit?.text == "Hello world")
        h.controller.commitEdit()
        #expect(h.text(pricing) == "Hello world")
    }

    /// The rest of a word typed after its topic went doesn't replace the selected topic's text, and
    /// Delete, Tab and Return do nothing to the map.
    @Test func lettersTypedWhileTheCardShowsGoNowhere() throws {
        let pricing = node("Pricing")
        h.controller.select(pricing)
        h.controller.beginEditing(replacingWith: "")
        h.type("Hello wor")
        try remotely { try $0.delete([pricing]) }
        let before = h.store.model
        h.type("ld")
        h.press("delete")
        h.press("tab")
        #expect(h.controller.mode == .select && h.store.model.canvases == before.canvases)
        #expect(h.controller.keptTexts == ["Hello wor"], "and the card stays")
        h.press("return")
        #expect(h.store.model.canvases == before.canvases)
        #expect(pasteboard.string(forType: .string) == "Hello wor" && h.controller.keptTexts.isEmpty)
        h.type("G")
        #expect(h.controller.mode == .edit, "typing works again")
    }

    /// A card that still shows when the window goes: its text is a topic on the canvas in view, in
    /// one undo step.
    @Test func aCardStillShowingBecomesATopic() throws {
        let pricing = node("Pricing")
        type("Pricing in detail", in: pricing)
        try remotely { try $0.delete([pricing]) }
        h.controller.switchCanvas(to: "c2")
        TypedText.keep(h.controller, undoManager: nil) {}
        let children = h.canvas.nodes[h.canvas.root]?.children ?? []
        #expect(children.compactMap { h.canvas.nodes[$0]?.text } == ["Pricing in detail"])
        #expect(h.controller.keptTexts.isEmpty)
        h.undo.undo(h.store)
        #expect(h.canvas.nodes.count == 1)
    }

    @Test func aNoteWhoseTopicIsGoneBecomesATopic() throws {
        let pricing = node("Pricing")
        h.controller.typeNote("Why this price", on: pricing, canvas: "c1")
        try remotely { try $0.delete([pricing]) }
        TypedText.keep(h.controller, undoManager: nil) {}
        #expect(h.canvas.nodes.values.contains { $0.text == "Why this price" })
    }

    static let placeholder = DocumentModel(canvases: [Canvas(id: "c1", title: "Locked", rootText: "Locked")])

    /// What the Mac does before it seals an idle document: typed text and cards are in it.
    @Test func whatsTypedIsInTheDocumentBeforeItLocks() throws {
        let (pricing, channels) = (node("Pricing"), node("Channels"))
        type("Pricing in detail", in: pricing)
        try remotely { try $0.delete([pricing]) }
        type("Channels we", in: channels)
        h.controller.keepTypedText()
        let sealed = h.store.model
        SessionFile.locked(h.store, placeholder: Self.placeholder)
        #expect(h.controller.keptTexts.isEmpty && h.controller.mode == .select)
        let texts = sealed.canvases["c1"]?.nodes.values.map(\.text) ?? []
        #expect(texts.contains("Pricing in detail") && texts.contains("Channels we"))
    }

    /// A lock that nothing prepared (the file was read again and has another password): no text shows
    /// on the locked window, none goes into what's written, and it's there to copy once a password
    /// opens it. A plain file read in its place meanwhile (D877) doesn't get it.
    @Test func nothingTypedShowsWhileLocked() throws {
        let key = PackageCrypto.derive(
            password: "correct horse", info: .init(salt: PackageCrypto.newInfo(hint: nil).salt, iterations: 1000))
        h.store.fileSeal = .key(key)
        let (pricing, channels) = (node("Pricing"), node("Channels"))
        type("Pricing in detail", in: pricing)
        try remotely { try $0.delete([pricing]) }
        h.controller.typeNote("Why this price", on: channels, canvas: "c1")
        type("Launch pl", in: h.canvas.root)
        var closed = 0
        h.controller.onLocked = { closed += 1 }
        let held = h.store.model
        SessionFile.locked(h.store, placeholder: Self.placeholder)
        #expect(h.controller.keptTexts.isEmpty && h.controller.edit == nil && closed == 1)
        TypedText.keep(h.controller, undoManager: nil) {}
        #expect(h.store.model.canvases == Self.placeholder.canvases)
        SessionFile.unlocked(h.store, Self.placeholder)
        #expect(h.controller.keptTexts.isEmpty, "a plain document")
        TypedText.keep(h.controller, undoManager: nil) {}
        #expect(h.store.model.canvases == Self.placeholder.canvases)
        SessionFile.unlocked(h.store, held, key: key)
        #expect(Set(h.controller.keptTexts) == ["Pricing in detail", "Why this price", "Launch pl"])
    }

    /// The same without a lock between: the card of an encrypted document isn't put into a plain one
    /// that takes its place.
    @Test func anEncryptedDocumentsCardStaysOutOfAPlainOne() throws {
        let key = PackageCrypto.derive(
            password: "correct horse", info: .init(salt: PackageCrypto.newInfo(hint: nil).salt, iterations: 1000))
        h.store.fileSeal = .key(key)
        let pricing = node("Pricing")
        type("Pricing in detail", in: pricing)
        try remotely { try $0.delete([pricing]) }
        #expect(h.controller.keptTexts == ["Pricing in detail"])
        h.store.fileSeal = .plain
        h.store.replace(with: launchPlanDocument())
        TypedText.keep(h.controller, undoManager: nil) {}
        #expect(h.controller.keptTexts.isEmpty && h.store.model.canvases == launchPlanDocument().canvases)
    }

    /// Typing that isn't an edit yet keeps an idle document from locking.
    @Test func typingCountsAsUse() {
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        var use = IdleClock(now: start)
        func look(_ minutes: Double) {
            use.look(revision: h.store.revision, typed: h.controller.typedCount, now: at(minutes))
        }
        look(0)
        type("Pricing in detail", in: node("Pricing"))
        look(4)
        #expect(!use.isIdle(minutes: 5, now: at(8)), "typed four minutes ago")
        look(8)
        #expect(use.isIdle(minutes: 5, now: at(9.5)), "nothing since")
        h.controller.typeNote("Why", on: node("Channels"), canvas: "c1")
        look(10)
        #expect(!use.isIdle(minutes: 5, now: at(11)) && !use.isIdle(minutes: 0, now: at(99)))
    }

    /// So does Record to Map while it listens; paused, it doesn't.
    @Test func recordingCountsAsUse() async {
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        var use = IdleClock(now: start)
        func look(_ minutes: Double) {
            use.look(
                revision: h.store.revision, typed: h.controller.typedCount, recording: h.controller.isRecording,
                now: at(minutes))
        }
        look(0)
        h.controller.mediaAI.recorder = { StandInRecorder() }
        await h.controller.startRecording()?.value
        look(9)
        #expect(!use.isIdle(minutes: 5, now: at(10)), "listening for ten minutes")
        h.controller.recording?.togglePause()
        look(14)
        #expect(use.isIdle(minutes: 5, now: at(15)), "paused six minutes ago")
        h.controller.recording?.togglePause()
        look(16)
        #expect(!use.isIdle(minutes: 5, now: at(17)), "listening again")
    }

    // MARK: The note's and the legend's popovers

    @Test func aNoteIsSavedWithItsPopoverStillOpen() {
        let pricing = node("Pricing")
        h.controller.typeNote("Why this price", on: pricing, canvas: "c1")
        #expect(h.canvas.nodes[pricing]?.note == nil)
        TypedText.keep(h.controller, undoManager: nil) {}
        #expect(h.canvas.nodes[pricing]?.note?.text == "Why this price")
        // The popover goes away later: nothing more to save.
        let steps = h.undo.stack.undoStack.count
        h.controller.savePopoverDraft()
        #expect(h.undo.stack.undoStack.count == steps)
    }

    @Test func theLegendsDescriptionsAreSavedWithItsPopoverStillOpen() {
        let pricing = node("Pricing")
        remotely { e in e.update(pricing) { $0.markers = ["flag-red", "priority-1"] } }
        h.controller.typeLegend("Bloc", for: "flag-red", canvas: "c1")
        h.controller.typeLegend("Blocked ", for: "flag-red", canvas: "c1")
        h.controller.typeLegend("First", for: "priority-1", canvas: "c1")
        TypedText.keep(h.controller, undoManager: nil) {}
        #expect(h.canvas.legend?.markers == ["flag-red": "Blocked", "priority-1": "First"])
    }

    /// The note goes to the canvas its popover was opened on, whatever the window shows by then.
    @Test func aNoteGoesToItsOwnCanvas() {
        let root = h.canvas.root
        h.controller.typeNote("About the plan", on: root, canvas: "c1")
        h.controller.switchCanvas(to: "c2")
        h.controller.savePopoverDraft()
        #expect(h.store.model.canvases["c1"]?.nodes[root]?.note?.text == "About the plan")
        #expect(h.store.model.canvases["c2"]?.nodes.values.allSatisfy { $0.note == nil } == true)
        #expect(h.controller.canvasID == "c2")
    }

    @Test func aRemovedTopicsNoteIsShownToCopy() throws {
        let pricing = node("Pricing")
        h.controller.typeNote("Why this price", on: pricing, canvas: "c1")
        try remotely { try $0.delete([pricing]) }
        h.controller.savePopoverDraft()
        #expect(h.controller.keptTexts == ["Why this price"])
    }
}

/// The same in a live session, with the file and a folded copy canvas (D782).
extension CollabFileTests {
    /// The iPad, offline, is typing on a "(changed on disk)" canvas, or in a note's popover there;
    /// the Mac folds it. When the iPad is back the canvas is there again on both with the text, and
    /// both say so.
    @Test(arguments: [false, true]) func textBeingTypedOnAFoldedCopyBringsItBack(_ inANote: Bool) async throws {
        let (mac, iPad) = try await session()
        let pricing = try topic(mac, "Pricing")
        mac.rename(pricing, "Pricing (Mac 1)")
        try agentClashes(mac) { $0.nodes[pricing]?.text = "Pricing (agent 1)" }
        let copy = try #require(changedOnDiskCopies(mac).first)
        await whenChanged(iPad.store) { iPad.store.model.canvases[copy.id] != nil }
        try mac.saveToDisk()
        try await goesOffline(iPad, alone: mac)
        let c = iPad.controller
        c.switchCanvas(to: copy.id)
        if inANote {
            c.typeNote("Typed off", on: pricing, canvas: copy.id)
        } else {
            c.select(pricing)
            c.beginEditing(replacingWith: "")
            iPad.harness?.type("Typed off")
        }

        mac.rename(pricing, "Pricing (Mac 2)")
        try agentClashes(mac) { $0.nodes[pricing]?.text = "Pricing (agent 2)" }
        #expect(mac.store.model.canvases[copy.id] == nil, "folded")
        let newer = try #require(changedOnDiskCopies(mac).first)
        relay.offline = false
        await whenChanged(iPad.store) { iPad.store.model.canvases[newer.id] != nil }
        if inANote { c.savePopoverDraft() }
        func typed(_ m: CollabMac) -> String? {
            let n = m.store.model.canvases[copy.id]?.nodes[pricing]
            return inANote ? n?.note?.text : n?.text
        }
        try #require(typed(iPad) == "Typed off", "the text is gone")
        #expect(c.keptTexts.isEmpty)
        #expect(c.toast?.text == Self.backLine)
        await whenChanged(mac.store) { typed(mac) == "Typed off" }
        #expect(mac.controller.toast?.text == Self.backLine)
        if !inANote {
            // The person is where they were, and their next letters finish the word (D882).
            #expect(c.canvasID == copy.id && c.selection.primary == pricing)
            try #require(c.mode == .edit, "the next letter would replace the text")
            iPad.harness?.type("line")
            c.commitEdit()
            #expect(typed(iPad) == "Typed offline")
            await whenChanged(mac.store) { typed(mac) == "Typed offline" }
        }
        #expect(mac.store.model.canvases[newer.id]?.nodes[pricing]?.text == "Pricing (agent 2)")
        #expect(sharedCanonical(mac.store.model) == sharedCanonical(iPad.store.model))
    }
}
