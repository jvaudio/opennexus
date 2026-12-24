import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-324, D724: closing the resolve sheet with clashes open keeps both versions of them on an
/// extra canvas, as one undo step, and finishes the copies.
extension SavePathTests {
    /// A copy beside `url` from `day`, in which Pricing says `text` and there's one more canvas.
    func clashingCopy(of url: URL, day: String, text: String, canvas: CanvasID) throws {
        var theirs = try NexusPackage.read(from: url)
        let pricing = try #require(theirs.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        theirs.canvases["c1"]?.nodes[pricing]?.text = text
        theirs.canvases[canvas] = NexusCore.Canvas(id: canvas, title: "Extra \(day)", rootText: "Extra \(day)")
        theirs.canvasOrder.append(canvas)
        let stem = url.deletingPathExtension().lastPathComponent
        try CollabMac.write(theirs, to: root.appending(path: "\(stem) (Jerry's conflicted copy \(day)).nexus"))
    }

    func says(_ c: CanvasController, _ text: String) -> Bool {
        c.store.model.canvases.values.contains { $0.nodes.values.contains { $0.text == text } }
    }

    /// The ticket's steps: merge a copy with a clash and a new canvas, close the sheet, delete the
    /// new canvas, save and open again. The copy isn't offered, so the canvas doesn't come back,
    /// and the copy's side of the clash is in the document.
    @Test func closingTheSheetKeepsTheOpenClashAndDoesntOfferTheCopyAgain() async throws {
        let url = root.appending(path: "Closed sheet.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        try clashingCopy(of: url, day: "2026-12-01", text: "Pricing (Dropbox)", canvas: "c8")
        let prefs = Preferences.isolated()
        let c = try await untrashableWindow(url, prefs: prefs)
        c.mergeConflictCopies()
        #expect(c.resolveState?.clashes.count == 1)
        c.closeResolve()
        #expect(c.resolveState == nil && c.resolveQueue.isEmpty)
        #expect(c.store.model.canvases["c1"]?.nodes.values.contains { $0.text == "Pricing" } == true, "ours in place")
        let kept = c.store.model.canvases.values.first { $0.title == "Launch plan (Dropbox copy from Jerry)" }
        #expect(kept?.nodes.values.contains { $0.text == "Pricing (Dropbox)" } == true, "theirs beside it")
        _ = c.store.commitDocument("Delete Canvas", focus: "c1") { d in
            d.canvases["c8"] = nil
            d.canvasOrder.removeAll { $0 == "c8" }
        }
        try save(c, to: url)
        let again = try await untrashableWindow(url, prefs: prefs)
        #expect(again.conflictCopies.isEmpty, "offered again")
        #expect(!says(again, "Extra 2026-12-01") && says(again, "Pricing (Dropbox)"))
    }

    /// Two copies with a clash each, closed at the first: one undo step keeps both clashes, the
    /// copies are finished together, and the toast counts them.
    @Test func closingWithSeveralCopiesOpenIsOneUndoStep() async throws {
        let url = root.appending(path: "Two sheets.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        try clashingCopy(of: url, day: "2026-12-01", text: "Pricing (first)", canvas: "c8")
        try clashingCopy(of: url, day: "2026-12-02", text: "Pricing (second)", canvas: "c9")
        let c = CanvasController(store: DocumentStore(model: try NexusPackage.read(from: url)))
        let undo = StackUndoRegistrar()
        c.store.undoRegistrar = undo
        c.prefs = .isolated()
        var finished: [[ConflictCopy]] = []
        c.onConflictCopiesMerged = { finished.append($0) }
        await c.offerConflictCopies(ConflictCopies.find(for: url, versions: NoVersions()))
        c.mergeConflictCopies()
        #expect(c.resolveState != nil && c.resolveQueue.count == 1 && finished.isEmpty)
        let (before, steps) = (c.store.model, undo.stack.undoStack.count)
        c.closeResolve()
        #expect(c.resolveState == nil && c.resolveQueue.isEmpty)
        #expect(finished.map(\.count) == [2])
        #expect(says(c, "Pricing (first)") && says(c, "Pricing (second)"))
        #expect(c.store.model.canvasOrder.count == before.canvasOrder.count + 2)
        #expect(c.toast?.text == "Kept both versions of 2 things · ⌘Z undoes")
        #expect(undo.stack.undoStack.count == steps + 1 && undo.stack.undoStack.last?.actionName == "Keep Both")
        #expect(undo.undo(c.store) && c.store.model.canvases == before.canvases)
        #expect(c.store.model.canvasOrder == before.canvasOrder)
    }

    /// D783. The merge is undone while the sheet is up, so what else the copy added isn't in the
    /// document any more. However the sheet is closed, the copy isn't finished, and it's offered
    /// again on opening. Of two copies, the one whose merge is still there is finished.
    @Test(arguments: [false, true], [false, true]) func aCopyWhoseMergeWasUndoneIsLeft(
        _ applying: Bool, _ two: Bool
    ) async throws {
        let url = root.appending(path: "Undone \(applying) \(two).nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        try clashingCopy(of: url, day: "2026-12-01", text: "Pricing (first)", canvas: "c8")
        if two { try clashingCopy(of: url, day: "2026-12-02", text: "Pricing (second)", canvas: "c9") }
        let c = CanvasController(store: DocumentStore(model: try NexusPackage.read(from: url)))
        let undo = StackUndoRegistrar()
        c.store.undoRegistrar = undo
        c.prefs = .isolated()
        var finished: [ConflictCopy] = []
        c.onConflictCopiesMerged = { finished += $0 }
        await c.offerConflictCopies(ConflictCopies.find(for: url, versions: NoVersions()))
        let offered = c.conflictCopies
        #expect(offered.count == (two ? 2 : 1))
        c.mergeConflictCopies()
        #expect(undo.undo(c.store), "the last copy's merge")
        while c.resolveState != nil {
            if applying { c.applyResolution() } else { c.closeResolve() }
        }
        #expect(finished.map(\.url) == offered.dropLast().map(\.url), "only a copy whose merge is in the document")
        #expect(says(c, "Extra 2026-12-01") == two && !says(c, "Extra 2026-12-02"))
        if !applying {
            let kept = c.store.model.canvases.values.filter { $0.title.hasSuffix("(\(offered[0].label))") }
            #expect(kept.count == (two ? 1 : 0), "nothing of the copy that's left")
        }
    }

    /// Clashes from sync stay listed when the sheet is closed, as before: nothing is kept twice.
    @Test func closingTheSheetOfASyncMergeChangesNothing() {
        let c = CanvasController(store: DocumentStore(model: launchPlanDocument()))
        let mine = c.store.model
        var theirs = mine
        theirs.canvases["c1"]?.title = "Theirs"
        let clashes = DocumentMerge(base: nil, current: mine, disk: theirs).clashes
        c.resolveState = ResolveState(
            title: "Changes from Mac", base: nil, mine: mine, theirs: theirs, merged: mine, clashes: clashes,
            copySuffix: "from Mac", origin: .sync(URL(fileURLWithPath: "/tmp/Plan.nexus")))
        #expect(!clashes.isEmpty)
        c.closeResolve()
        #expect(c.resolveState == nil && c.store.model == mine)
    }
}
