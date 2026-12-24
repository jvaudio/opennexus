import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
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
        #expect(h.store.model.canvases["c2"]?.nodes[root]?.text == "Risks we know")
        #expect(h.controller.keptTexts.isEmpty)
        #expect(h.controller.canvasID == "c2", "and so does the person")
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
            c.typeNote("Typed offline", on: pricing, canvas: copy.id)
        } else {
            c.beginEditing(pricing)
            c.editorTextDidChange("Typed offline")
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
        try #require(typed(iPad) == "Typed offline", "the text is gone")
        #expect(c.keptTexts.isEmpty && c.mode == .select)
        #expect(c.toast?.text == Self.backLine)
        if !inANote {
            #expect(c.canvasID == copy.id && c.selection.primary == pricing, "the person is where they were")
        }
        await whenChanged(mac.store) { typed(mac) == "Typed offline" }
        #expect(mac.controller.toast?.text == Self.backLine)
        #expect(mac.store.model.canvases[newer.id]?.nodes[pricing]?.text == "Pricing (agent 2)")
        #expect(sharedCanonical(mac.store.model) == sharedCanonical(iPad.store.model))
    }
}
