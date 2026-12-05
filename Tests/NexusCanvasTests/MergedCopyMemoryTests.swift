import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-325: a merged conflict copy that couldn't be moved to the Trash stays hidden until the
/// copy file itself changes, and the memory of such copies is bounded.
extension SavePathTests {
    /// A Dropbox-style copy beside `name`, holding the document plus a canvas "From Dropbox".
    func dropboxCopy(_ name: String) throws -> (url: URL, copy: URL) {
        let url = root.appending(path: "\(name).nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        var theirs = launchPlanDocument()
        theirs.canvases["c8"] = NexusCore.Canvas(id: "c8", title: "From Dropbox", rootText: "From Dropbox")
        theirs.canvasOrder.append("c8")
        let copy = root.appending(path: "\(name) (Jerry's conflicted copy 2026-12-01).nexus")
        try CollabMac.write(theirs, to: copy)
        return (url, copy)
    }

    /// A window on the document whose merges can't move the copy to the Trash.
    func untrashableWindow(
        _ url: URL, prefs: Preferences, undo: StackUndoRegistrar? = nil
    ) async throws -> CanvasController {
        let c = CanvasController(store: DocumentStore(model: try NexusPackage.read(from: url)))
        c.store.undoRegistrar = undo
        c.prefs = prefs
        c.onConflictCopiesMerged = { [weak c] copies in
            c?.finishConflictCopies(copies, of: url, versions: NoVersions()) { _ in
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        await c.offerConflictCopies(ConflictCopies.find(for: url, versions: NoVersions()))
        return c
    }

    /// Saved as the apps save: the contents are made for the document's own file, written,
    /// and the save says it went through.
    func save(_ c: CanvasController, to url: URL) throws {
        let ticket = SessionFile.willSave(c.store, inPlace: true)
        try CollabMac.write(c.store.model, to: url)
        SessionFile.wrote(c.store, ok: true, ticket: ticket)
    }

    /// The copy was merged and saved; the person then deletes the canvas and a topic it
    /// brought. Reopened, the copy isn't offered, so nothing deleted comes back.
    @Test func aRememberedCopyStaysHiddenAfterWhatItBroughtIsDeleted() async throws {
        let (url, _) = try dropboxCopy("Deleted since")
        let prefs = Preferences.isolated()
        let first = try await untrashableWindow(url, prefs: prefs)
        #expect(first.conflictCopies.count == 1)
        first.mergeConflictCopies()
        #expect(first.store.model.canvases["c8"] != nil)
        try save(first, to: url)
        _ = first.store.commitDocument("Delete Canvas", focus: "c1") { d in
            d.canvases["c8"] = nil
            d.canvasOrder.removeAll { $0 == "c8" }
        }
        try save(first, to: url)
        let second = try await untrashableWindow(url, prefs: prefs)
        #expect(second.conflictCopies.isEmpty, "a copy whose content was deleted since is offered again")
        second.mergeConflictCopies()
        #expect(second.store.model.canvases["c8"] == nil)
    }

    /// Review of #37: the person deletes, before the first save, something the copy also
    /// holds: the canvas it brought, or (`sharedTopic`) a topic the document already had.
    /// Saved and reopened, the copy isn't offered, and the deleted content doesn't come back.
    func deletedBeforeTheFirstSave(sharedTopic: Bool) async throws {
        let (url, _) = try dropboxCopy(sharedTopic ? "Topic deleted first" : "Canvas deleted first")
        let prefs = Preferences.isolated()
        let first = try await untrashableWindow(url, prefs: prefs)
        let pricing = try #require(first.store.model.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        first.mergeConflictCopies()
        #expect(first.store.model.canvases["c8"] != nil)
        _ = first.store.commitDocument("Delete", focus: "c1") { d in
            if sharedTopic {
                var undo = UndoStack()
                _ = d.canvases["c1"]?.edit("Delete", undo: &undo) { e in _ = try? e.delete([pricing]) }
            } else {
                d.canvases["c8"] = nil
                d.canvasOrder.removeAll { $0 == "c8" }
            }
        }
        let gone =
            sharedTopic
            ? first.store.model.canvases["c1"]?.nodes[pricing] == nil : first.store.model.canvases["c8"] == nil
        #expect(gone)
        try save(first, to: url)
        let second = try await untrashableWindow(url, prefs: prefs)
        #expect(second.conflictCopies.isEmpty, "the copy is offered again")
        second.mergeConflictCopies()
        #expect(second.store.model.canvases["c8"] == nil || sharedTopic)
        #expect(second.store.model.canvases["c1"]?.nodes[pricing] == nil || !sharedTopic)
    }

    @Test func aCanvasDeletedBeforeTheFirstSaveDoesntComeBack() async throws {
        try await deletedBeforeTheFirstSave(sharedTopic: false)
    }

    @Test func aSharedTopicDeletedBeforeTheFirstSaveDoesntComeBack() async throws {
        try await deletedBeforeTheFirstSave(sharedTopic: true)
    }

    /// Review of #37, the cases around "the merge is still applied when the file is saved".
    /// Undo then Redo before saving, and Undo of a later edit only: still applied, remembered.
    @Test func aMergeUndoneAndRedoneOrBelowALaterUndoIsRemembered() async throws {
        let (url, _) = try dropboxCopy("Undo and redo")
        let prefs = Preferences.isolated()
        let undo = StackUndoRegistrar()
        let first = try await untrashableWindow(url, prefs: prefs, undo: undo)
        first.mergeConflictCopies()
        #expect(undo.undo(first.store) && first.store.model.canvases["c8"] == nil)
        #expect(undo.redo(first.store) && first.store.model.canvases["c8"] != nil)
        _ = first.store.commitDocument("Rename Canvas", focus: "c1") { d in d.canvases["c1"]?.title = "Renamed" }
        #expect(undo.undo(first.store) && first.store.model.canvases["c1"]?.title != "Renamed")
        try save(first, to: url)
        #expect(try await untrashableWindow(url, prefs: prefs).conflictCopies.isEmpty)
    }

    /// Undone and then edited over (Redo can't bring it back), or the document read again
    /// (Revert To Saved): the merge isn't applied, the copy is offered again.
    @Test func aMergeUndoneThenEditedOverOrRevertedIsOfferedAgain() async throws {
        for reverted in [false, true] {
            let (url, _) = try dropboxCopy(reverted ? "Reverted" : "Edited over")
            let prefs = Preferences.isolated()
            let undo = StackUndoRegistrar()
            let first = try await untrashableWindow(url, prefs: prefs, undo: undo)
            first.mergeConflictCopies()
            if reverted {
                SessionFile.read(first.store, try NexusPackage.read(from: url))
            } else {
                #expect(undo.undo(first.store))
                _ = first.store.commitDocument("Rename Canvas", focus: "c1") { d in d.canvases["c1"]?.title = "New" }
            }
            #expect(first.store.model.canvases["c8"] == nil)
            try save(first, to: url)
            #expect(try await untrashableWindow(url, prefs: prefs).conflictCopies.count == 1, "reverted: \(reverted)")
        }
    }

    /// Two copies merged in one go, the second undone: only the first is remembered.
    @Test func ofTwoCopiesMergedTogetherOnlyTheOneStillAppliedIsRemembered() async throws {
        let (url, _) = try dropboxCopy("Two copies")
        var other = launchPlanDocument()
        other.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "From Syncthing", rootText: "From Syncthing")
        other.canvasOrder.append("c9")
        let syncthing = root.appending(path: "Two copies.sync-conflict-20261201-101112-ABCDEFG.nexus")
        try CollabMac.write(other, to: syncthing)
        let prefs = Preferences.isolated()
        let undo = StackUndoRegistrar()
        let first = try await untrashableWindow(url, prefs: prefs, undo: undo)
        #expect(first.conflictCopies.count == 2)
        first.mergeConflictCopies()
        #expect(first.store.model.canvases.values.contains { $0.title == "From Syncthing" })
        #expect(undo.undo(first.store))
        #expect(!first.store.model.canvases.values.contains { $0.title == "From Syncthing" })
        #expect(first.store.model.canvases["c8"] != nil)
        try save(first, to: url)
        let second = try await untrashableWindow(url, prefs: prefs)
        #expect(second.conflictCopies.map(\.source) == ["Syncthing"])
    }

    /// A save while the resolve sheet is still open remembers nothing (the copy isn't finished
    /// yet); once the clashes are applied, the next save remembers it.
    @Test func aSaveWhileTheResolveSheetIsOpenRemembersNothingYet() async throws {
        let url = root.appending(path: "Sheet open.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        var theirs = try NexusPackage.read(from: url)
        let pricing = try #require(theirs.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        theirs.canvases["c1"]?.nodes[pricing]?.text = "Pricing (Dropbox)"
        theirs.canvases["c8"] = NexusCore.Canvas(id: "c8", title: "From Dropbox", rootText: "From Dropbox")
        theirs.canvasOrder.append("c8")
        try CollabMac.write(theirs, to: root.appending(path: "Sheet open (Jerry's conflicted copy 2026-12-01).nexus"))
        let prefs = Preferences.isolated()
        let first = try await untrashableWindow(url, prefs: prefs)
        first.mergeConflictCopies()
        #expect(first.resolveState != nil)
        try save(first, to: url)
        #expect(ConflictCopies.merged(prefs).isEmpty)
        first.applyResolution()
        try save(first, to: url)
        #expect(try await untrashableWindow(url, prefs: prefs).conflictCopies.isEmpty)
    }

    /// Hidden by what the copy holds, not by its name and date: a new conflict written at the
    /// same path with the same modification date but other content is offered.
    @Test func aNewCopyAtTheSamePathAndDateIsOffered() async throws {
        let (url, copy) = try dropboxCopy("Same path")
        let prefs = Preferences.isolated()
        let first = try await untrashableWindow(url, prefs: prefs)
        first.mergeConflictCopies()
        try save(first, to: url)
        #expect(try await untrashableWindow(url, prefs: prefs).conflictCopies.isEmpty)
        let date = try #require(
            try copy.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        var newer = try NexusPackage.read(from: copy)
        newer.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "Later conflict", rootText: "Later conflict")
        newer.canvasOrder.append("c9")
        try CollabMac.write(newer, to: copy)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: copy.path(percentEncoded: false))
        let third = try await untrashableWindow(url, prefs: prefs)
        #expect(third.conflictCopies.count == 1)
        third.mergeConflictCopies()
        #expect(third.store.model.canvases.values.contains { $0.title == "Later conflict" })
    }

    /// The memory keeps a bounded number of copies, however many couldn't be trashed.
    @Test func theMemoryOfMergedCopiesIsBounded() async throws {
        let prefs = Preferences.isolated()
        let folder = root.appending(path: "Many")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var copies: [ConflictCopy] = []
        for i in 0..<250 {
            let u = folder.appending(path: "Plan (Jerry's conflicted copy \(i)).nexus")
            try Data("copy \(i)".utf8).write(to: u)
            copies.append(ConflictCopy(url: u, source: "Dropbox", modified: Date()))
        }
        ConflictCopies.remember(copies, in: prefs)
        #expect(ConflictCopies.merged(prefs).count <= 200)
    }
}

/// A document whose writes fail, as in a folder that turns out to be read-only.
final class UnwritableDocument: SavingDocument {
    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        throw CocoaError(.fileWriteNoPermission)
    }
}

/// Review of #37, D1: a merged copy is remembered when the save of the document's own file
/// has succeeded, for what that save wrote.
extension SavePathTests {
    /// Merges an untrashable copy in a document saved through AppKit, saves it (the write
    /// failing if `fails`), and returns how many copies a new window offers.
    func offeredAfterASave(fails: Bool) async throws -> Int {
        let (url, _) = try dropboxCopy(fails ? "Write fails" : "Write succeeds")
        let doc = try opened(url, fails ? UnwritableDocument() as SavingDocument : SavingDocument())
        let prefs = Preferences.isolated()
        let c = CanvasController(store: doc.store)
        c.prefs = prefs
        c.onConflictCopiesMerged = { [weak c] copies in
            c?.finishConflictCopies(copies, of: url, versions: NoVersions()) { _ in
                throw CocoaError(.fileWriteNoPermission)
            }
        }
        await c.offerConflictCopies(ConflictCopies.find(for: url, versions: NoVersions()))
        c.mergeConflictCopies()
        #expect(c.store.model.canvases["c8"] != nil)
        let error: (any Error)? = await withCheckedContinuation { done in
            doc.save(to: url, ofType: Self.type, for: .saveOperation) { done.resume(returning: $0) }
        }
        #expect((error != nil) == fails, "\(String(describing: error))")
        return try await untrashableWindow(url, prefs: prefs).conflictCopies.count
    }

    @Test(.timeLimit(.minutes(1))) func aMergeWhoseSaveFailedLeavesTheCopyOffered() async throws {
        #expect(try await offeredAfterASave(fails: true) == 1, "hidden although the file never got the merge")
    }

    @Test(.timeLimit(.minutes(1))) func aMergeWhoseSaveSucceededHidesTheCopy() async throws {
        #expect(try await offeredAfterASave(fails: false) == 0)
    }

    /// The merge is undone while the write is under way (after its contents were made), or
    /// redone then: what counts is what that save wrote.
    @Test func aSaveRemembersWhatItWroteNotWhatTheDocumentHoldsWhenItEnds() async throws {
        for undoneDuringTheWrite in [true, false] {
            let (url, _) = try dropboxCopy(undoneDuringTheWrite ? "Undone during" : "Redone during")
            let prefs = Preferences.isolated()
            let undo = StackUndoRegistrar()
            let c = try await untrashableWindow(url, prefs: prefs, undo: undo)
            c.mergeConflictCopies()
            if !undoneDuringTheWrite { #expect(undo.undo(c.store)) }
            // As FileBaseDocument saves: contents made, then the write ends.
            let base = FileBase()
            let save = base.begin(inPlace: true)
            base.writing(save, store: c.store)
            #expect(undoneDuringTheWrite ? undo.undo(c.store) : undo.redo(c.store))
            base.finished(save, ok: true, store: c.store, url: url)
            let offered = try await untrashableWindow(url, prefs: prefs).conflictCopies.count
            #expect(offered == (undoneDuringTheWrite ? 0 : 1), "undone during the write: \(undoneDuringTheWrite)")
        }
    }

    /// Round 3, i1: a save's end that matches no start (the iPad's save of a locked document
    /// makes no contents) isn't taken for the end of the save under way, which then fails.
    @Test func aSaveEndThatMatchesNoStartIsIgnored() async throws {
        let (url, _) = try dropboxCopy("Unmatched end")
        let prefs = Preferences.isolated()
        let c = try await untrashableWindow(url, prefs: prefs)
        c.mergeConflictCopies()
        let ticket = SessionFile.willSave(c.store, inPlace: true)
        SessionFile.wrote(c.store, ok: true, ticket: nil)
        SessionFile.wrote(c.store, ok: false, ticket: ticket)
        #expect(
            try await untrashableWindow(url, prefs: prefs).conflictCopies.count == 1, "hidden by another save's end")
    }

    /// Round 3, i2: the window goes away before the close's save makes its contents and ends
    /// (the iPad lets go of its window as soon as closing starts). The save wrote the merge,
    /// so the copy is remembered all the same.
    @Test func aSaveEndingAfterTheWindowWentAwayStillRemembersTheCopy() async throws {
        let (url, _) = try dropboxCopy("Closed quickly")
        let prefs = Preferences.isolated()
        var window: CanvasController? = try await untrashableWindow(url, prefs: prefs)
        let store = try #require(window?.store)
        window?.mergeConflictCopies()
        weak var gone = window
        window = nil
        #expect(gone == nil, "the window is still held, so this doesn't show the close")
        let ticket = SessionFile.willSave(store, inPlace: true)
        try CollabMac.write(store.model, to: url)
        SessionFile.wrote(store, ok: true, ticket: ticket)
        let offered = try await untrashableWindow(url, prefs: prefs).conflictCopies
        #expect(offered.isEmpty, "offered again after its merge was saved")
    }
}
