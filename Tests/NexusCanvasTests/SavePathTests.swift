import AppKit
import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusScene

/// The Mac's document, saved through AppKit as the app saves it: `NexusDocument` is a
/// `FileBaseDocument` too, and adds only its contents (`fileWrapper`) and what it tells others
/// once a save is done.
class SavingDocument: FileBaseDocument {
    /// When contents were made, among the test's own steps (to show how AppKit ordered them).
    var events: [String] = []

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        events.append("contents")
        return NexusPackage.directoryWrapper(from: NexusPackage.files(for: store.model))
    }
}

/// One that autosaves in place, as `NexusDocument` does.
final class AutosavingDocument: SavingDocument {
    nonisolated override class var autosavesInPlace: Bool { true }
}

/// One whose in-place save is followed, inside its own write and so before AppKit calls its
/// completion, by `afterOwnWrite`: the test makes the write Duplicate makes there.
final class InterleavingDocument: SavingDocument {
    var afterOwnWrite: (() -> Void)?

    nonisolated override func writeSafely(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType
    ) throws {
        try MainActor.assumeIsolated {
            try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
            if let hook = afterOwnWrite {
                afterOwnWrite = nil
                hook()
            }
        }
    }
}

/// What the AppKit callbacks below hand back.
@MainActor
final class SaveLog {
    private(set) var finished: [(String, (any Error)?)] = []
    var trashed: [URL] = []
    private var waiting: (count: Int, done: Once)?

    /// A save's completion handler: what ended, and its error.
    func ended(_ what: String, _ error: (any Error)?) {
        finished.append((what, error))
        if let w = waiting, finished.count >= w.count { w.done.fire(true) }
    }

    /// Waits, without polling, until `count` saves have ended.
    func untilEnded(_ count: Int) async {
        guard finished.count < count else { return }
        let ok = await signalled { done in waiting = (count, done) }
        #expect(ok, "timed out: \(count) saves to end, \(finished.count) did")
    }
}

/// iCloud's conflict versions of one document, as `NSFileVersion` keeps them: resolving marks
/// the ones named resolved, and removes them all when `ICloudVersions`' rule says so against
/// the list as it is then.
final class ArrivingVersions: ConflictVersions {
    var listed: [URL]
    var resolved: [URL] = []
    var removed = false
    init(_ listed: [URL]) { self.listed = listed }

    func unresolved(_ url: URL) -> [ConflictCopy] {
        listed.map { ConflictCopy(url: $0, source: "iCloud Drive", isVersion: true) }
    }

    func resolve(_ url: URL, versions: [URL]) {
        let fresh = listed
        resolved += versions
        listed.removeAll { versions.contains($0) }
        if ICloudVersions.removesOthers(unresolved: fresh, merged: versions) {
            removed = true
            listed = []
        }
    }
}

/// OPN-300, OPN-301 and OPN-303: the document's save path, and conflicting copies merged.
@MainActor
@Suite(.serialized) struct SavePathTests {
    static let type = "com.opennexus.document"
    let root = FileManager.default.temporaryDirectory.appending(path: "save-path-\(UUID().uuidString)")

    /// A document open from its file, as NSDocument leaves one it has read.
    func opened(_ url: URL, _ doc: SavingDocument = SavingDocument()) throws -> SavingDocument {
        let model = try NexusPackage.read(from: url)
        doc.store.replace(with: model)
        doc.fileBase.read(model)
        doc.fileURL = url
        doc.fileType = Self.type
        doc.fileModificationDate = try url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        return doc
    }

    /// OPN-300 and OPN-303. An in-place save (⌘S) and a Save To at once, the file held by
    /// another access meanwhile so both wait their turn: once both are done, what the document
    /// takes its file to hold is what was written there. AppKit made the first save's contents
    /// before the Save To started (quick run 46840172901), so this held on the old wiring too.
    @Test(.timeLimit(.minutes(1))) func anInPlaceSaveOverlappedByASaveToMovesTheBaseToWhatItWrote() async throws {
        let url = root.appending(path: "Launch plan.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        let doc = try opened(url)
        let pricing = try #require(doc.store.model.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        let log = SaveLog()
        // Another file access under way, let go a second later from another thread. (Letting
        // go from the main thread would deadlock: AppKit can wait there while a save starts.)
        doc.performAsynchronousFileAccess { done in
            nonisolated(unsafe) let done = done
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { done() }
        }
        doc.store.replace(with: editedFile(doc.store.model, pricing, "Pricing (saved)"))
        doc.save(to: url, ofType: Self.type, for: .saveOperation) { log.ended("in place", $0) }
        doc.events.append("in place started")
        let copy = root.appending(path: "Copy.nexus")
        doc.save(to: copy, ofType: Self.type, for: .saveToOperation) { log.ended("to", $0) }
        doc.events.append("save to started")
        await log.untilEnded(2)
        #expect(log.finished.allSatisfy { $0.1 == nil }, "\(log.finished)")
        let disk = try NexusPackage.read(from: url)
        #expect(disk.canvases["c1"]?.nodes[pricing]?.text == "Pricing (saved)")
        let base = try #require(doc.fileBase.model)
        #expect(
            base.canvases["c1"]?.nodes[pricing]?.text == "Pricing (saved)",
            "the base is behind the file; AppKit's order: \(doc.events)")
        #expect(sharedCanonical(base) == sharedCanonical(disk))
    }

    /// OPN-300 and OPN-303. The same with the in-place save an autosave: both calls return
    /// before either's contents are made, but AppKit calls `save(to:)` for the autosave only
    /// once its turn comes (quick run 46840172901). Timing-sensitive: under the parallel run
    /// other tests can hold the main actor past the limit (run 46840801235, diagnosed in
    /// docs/plans/0.5-save-path.md), so it's in ci.yml's `TIMED` and runs alone.
    @Test(.timeLimit(.minutes(1))) func anAutosaveOverlappedByASaveToMovesTheBaseToWhatItWrote() async throws {
        let url = root.appending(path: "Autosaved plan.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        let doc = try opened(url, AutosavingDocument())
        let pricing = try #require(doc.store.model.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        let log = SaveLog()
        doc.performAsynchronousFileAccess { done in
            nonisolated(unsafe) let done = done
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { done() }
        }
        doc.store.replace(with: editedFile(doc.store.model, pricing, "Pricing (saved)"))
        doc.updateChangeCount(.changeDone)
        doc.autosave(withImplicitCancellability: false) { log.ended("autosave", $0) }
        doc.events.append("autosave started")
        let copy = root.appending(path: "Autosaved copy.nexus")
        doc.save(to: copy, ofType: Self.type, for: .saveToOperation) { log.ended("to", $0) }
        doc.events.append("save to started")
        await log.untilEnded(2)
        #expect(log.finished.allSatisfy { $0.1 == nil }, "\(log.finished)")
        let disk = try NexusPackage.read(from: url)
        #expect(disk.canvases["c1"]?.nodes[pricing]?.text == "Pricing (saved)")
        let base = try #require(doc.fileBase.model)
        #expect(
            base.canvases["c1"]?.nodes[pricing]?.text == "Pricing (saved)",
            "the base is behind the file; AppKit's order: \(doc.events)")
        #expect(sharedCanonical(base) == sharedCanonical(disk))
    }

    /// OPN-300 (review of #27, item 2). A write that isn't one of `save(to:)`'s own lands after
    /// an in-place save has written its file and before its completion: the write Duplicate
    /// makes (`write(to:ofType:for:originalContentsURL:)` with Save To), with an edit made
    /// since. The in-place save goes through AppKit; the Duplicate-style write is made by the
    /// test from inside that save's `writeSafely`, since AppKit's own Duplicate can't be timed
    /// to land there. The base is what the file holds, not the later edit.
    @Test(.timeLimit(.minutes(1))) func aWriteOfAnotherKindDuringASaveDoesntMoveTheBaseAheadOfTheFile() async throws {
        let url = root.appending(path: "Interleaved plan.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        let doc = InterleavingDocument()
        _ = try opened(url, doc)
        let pricing = try #require(doc.store.model.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        let log = SaveLog()
        let duplicate = root.appending(path: "Interleaved duplicate.nexus")
        doc.store.replace(with: editedFile(doc.store.model, pricing, "Pricing (saved)"))
        doc.afterOwnWrite = { [unowned doc] in
            doc.store.replace(with: editedFile(doc.store.model, pricing, "Pricing (later)"))
            do {
                try doc.write(to: duplicate, ofType: Self.type, for: .saveToOperation, originalContentsURL: nil)
            } catch {
                log.ended("duplicate", error)
            }
        }
        doc.save(to: url, ofType: Self.type, for: .saveOperation) { log.ended("in place", $0) }
        await log.untilEnded(1)
        #expect(log.finished.allSatisfy { $0.1 == nil }, "\(log.finished)")
        #expect(try NexusPackage.read(from: duplicate).canvases["c1"]?.nodes[pricing]?.text == "Pricing (later)")
        let disk = try NexusPackage.read(from: url)
        #expect(disk.canvases["c1"]?.nodes[pricing]?.text == "Pricing (saved)")
        let base = try #require(doc.fileBase.model)
        #expect(base.canvases["c1"]?.nodes[pricing]?.text == "Pricing (saved)", "the base is ahead of the file")
        #expect(sharedCanonical(base) == sharedCanonical(disk))
    }

    /// OPN-301 (review of #27, item 3). A merge whose copy couldn't be trashed is undone, or
    /// never saved (the document reopens from its file without it): the copy's content isn't in
    /// the document, so it's offered again.
    @Test func aCopyWhoseMergeDidntStayIsOfferedAgain() async throws {
        let url = root.appending(path: "Undone plan.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        var theirs = launchPlanDocument()
        theirs.canvases["c8"] = NexusCore.Canvas(id: "c8", title: "From Dropbox", rootText: "From Dropbox")
        theirs.canvasOrder.append("c8")
        let copy = root.appending(path: "Undone plan (Jerry's conflicted copy 2026-12-01).nexus")
        try CollabMac.write(theirs, to: copy)
        let prefs = Preferences.isolated()
        let undo = StackUndoRegistrar()
        func window() throws -> CanvasController {
            let c = CanvasController(store: DocumentStore(model: try NexusPackage.read(from: url)))
            c.store.undoRegistrar = undo
            c.prefs = prefs
            c.onConflictCopiesMerged = { [weak c] copies in
                c?.finishConflictCopies(copies, of: url, versions: NoVersions()) { _ in
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            return c
        }
        func found() -> [ConflictCopy] { ConflictCopies.find(for: url, versions: NoVersions()) }
        let first = try window()
        await first.offerConflictCopies(found())
        first.mergeConflictCopies()
        #expect(first.store.model.canvases["c8"] != nil)
        // Undone (the toast offers ⌘Z): offered again.
        #expect(undo.undo(first.store))
        #expect(first.store.model.canvases["c8"] == nil)
        await first.offerConflictCopies(found())
        #expect(first.conflictCopies.count == 1, "an undone merge's copy isn't offered")
        // Merged again and never saved: the document opens from its file without it.
        first.mergeConflictCopies()
        #expect(first.store.model.canvases["c8"] != nil)
        let second = try window()
        await second.offerConflictCopies(found())
        #expect(second.conflictCopies.count == 1, "a merge that wasn't kept hides its copy")
    }

    /// The document is never written off the main thread (`write` keeps the base there), for
    /// every save the app makes.
    @Test func savesAreWrittenOnTheMainThread() throws {
        let url = root.appending(path: "Main.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        let doc = try opened(url)
        let ops: [NSDocument.SaveOperationType] = [
            .saveOperation, .saveAsOperation, .autosaveInPlaceOperation, .saveToOperation,
        ]
        for op in ops {
            #expect(!doc.canAsynchronouslyWrite(to: url, ofType: Self.type, for: op), "\(op.rawValue)")
        }
    }

    /// OPN-301. A Dropbox copy is merged but can't be moved to the Trash: it's said, and
    /// opening the document again neither offers nor merges it a second time. Changed since,
    /// it has something new, and it's offered again.
    @Test func aMergedCopyThatCantBeTrashedIsntMergedAgain() async throws {
        let url = root.appending(path: "Plan.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        var theirs = launchPlanDocument()
        theirs.canvases["c8"] = NexusCore.Canvas(id: "c8", title: "From Dropbox", rootText: "From Dropbox")
        theirs.canvasOrder.append("c8")
        let copy = root.appending(path: "Plan (Jerry's conflicted copy 2026-12-01).nexus")
        try CollabMac.write(theirs, to: copy)
        let prefs = Preferences.isolated()
        let log = SaveLog()
        func window() async throws -> CanvasController {
            let c = CanvasController(store: DocumentStore(model: try NexusPackage.read(from: url)))
            c.prefs = prefs
            // As the apps finish a merge (NexusDocument's window, TouchDocumentModel).
            c.onConflictCopiesMerged = { [weak c] copies in
                c?.finishConflictCopies(copies, of: url, versions: NoVersions()) { u in
                    log.trashed.append(u)
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            await c.offerConflictCopies(ConflictCopies.find(for: url, versions: NoVersions()))
            return c
        }
        func fromDropbox(_ c: CanvasController) -> Int {
            c.store.model.canvases.values.filter { $0.title == "From Dropbox" }.count
        }
        let first = try await window()
        #expect(first.conflictCopies.count == 1)
        first.mergeConflictCopies()
        #expect(log.trashed.count == 1 && fromDropbox(first) == 1)
        #expect(
            first.toast?.text == "Couldn’t move the Dropbox copy from Jerry to the Trash · it won’t be merged again")
        #expect(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
        // Saved as the apps save (OPN-325: remembered once a save has written the merge).
        let ticket = SessionFile.willSave(first.store, inPlace: true)
        try CollabMac.write(first.store.model, to: url)
        SessionFile.wrote(first.store, ok: true, ticket: ticket)
        // Opened again.
        let second = try await window()
        #expect(second.conflictCopies.isEmpty, "a merged copy is offered again")
        second.mergeConflictCopies()
        #expect(log.trashed.count == 1 && fromDropbox(second) == 1)
        #expect(second.store.model.canvasOrder == first.store.model.canvasOrder)
        // The copy changed since it was merged (OPN-325: its content, not only its date).
        theirs.canvases["c8"]?.title = "From Dropbox, later"
        try CollabMac.write(theirs, to: copy)
        #expect(try await window().conflictCopies.count == 1)
    }

    /// OPN-302 (the iPad's Resolve Conflicts). A version arrives while the others are being
    /// merged, and one can't be read: only the one read and merged is resolved, nothing is
    /// removed, and the two others are still offered. With nothing else left, all are removed.
    @Test func onlyVersionsReadAndMergedAreResolvedAgainstAFreshList() throws {
        let url = root.appending(path: "Plan.nexus")
        let mine = launchPlanDocument()
        var theirs = mine
        theirs.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "From iCloud", rootText: "From iCloud")
        theirs.canvasOrder.append("c9")
        let v1 = root.appending(path: "v1.nexus")
        let v2 = root.appending(path: "v2.nexus")
        let v3 = root.appending(path: "v3.nexus")
        let versions = ArrivingVersions([v1, v2])
        let store = DocumentStore(model: mine)
        let clashes = ConflictCopies.mergeVersions(of: url, into: store, base: mine, versions: versions) { u in
            guard u == v1 else { return nil }  // v2 is still downloading
            versions.listed.append(v3)  // v3 arrives meanwhile
            return theirs
        }
        #expect(clashes.isEmpty && store.model.canvases["c9"]?.title == "From iCloud")
        #expect(versions.resolved == [v1])
        #expect(!versions.removed, "a version that arrived during the merge was removed unread")
        #expect(versions.unresolved(url).map(\.url) == [v2, v3])
        // Once the others are read too, nothing is left and they're removed.
        let rest = ConflictCopies.mergeVersions(of: url, into: store, base: mine, versions: versions) { _ in mine }
        #expect(rest.isEmpty && versions.resolved == [v1, v2, v3] && versions.removed)
    }
}

/// OPN-303: a session whose file isn't there when a copy of it opens.
extension CollabFileTests {
    /// The session's file is gone (deleted, or moved where this Mac can't see): a copy of it
    /// opening may be the file, moved, so it's asked about (D876). Rejoined, it's in the session and its
    /// edits reach the others.
    @Test func aCopyOpenedWhileTheOriginalIsMissingTakesTheSession() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let id = try #require(a.currentID)
        try a.closeFile()
        let original = try #require(a.fileURL)
        let copy = original.deletingLastPathComponent().appending(path: "Launch plan copy.nexus")
        try FileManager.default.copyItem(at: original, to: copy)
        try FileManager.default.removeItem(at: original)
        a.fileURL = copy
        #expect(try a.openFile() == nil)
        let s = try #require(SessionFile.answer(.rejoin, a.controller))
        #expect(a.currentID == id && a.store.collab === s && s.notice == nil)
        a.rename(pricing, "Pricing (copy)")
        await whenChanged(b.store) { b.text(pricing) == "Pricing (copy)" }
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (copy)")
        #expect(try a.readFile().manifestExtra["documentID"] == .string(id))
    }

    /// The session's file is an iCloud placeholder (evicted, not on this Mac): whether the copy
    /// is the file can't be told, so the session is kept and the person told where the
    /// session's document is.
    @Test func aCopyOpenedWhileTheOriginalIsAnICloudPlaceholderStaysAndSaysSo() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let id = try #require(a.currentID)
        try a.closeFile()
        let original = try #require(a.fileURL)
        let copy = original.deletingLastPathComponent().appending(path: "Launch plan copy.nexus")
        try FileManager.default.copyItem(at: original, to: copy)
        try FileManager.default.removeItem(at: original)
        let placeholder = original.deletingLastPathComponent().appending(path: ".Launch plan.nexus.icloud")
        try Data("bplist00".utf8).write(to: placeholder)
        a.fileURL = copy
        let s = try #require(try a.openFile())
        #expect(a.currentID == id && a.store.collab === s)
        let said = try #require(s.notice)
        #expect(said.hasPrefix("This may be a copy of the session’s document at "))
        #expect(said.hasSuffix("Launch plan.nexus · edits here go to the session"))
        #expect(a.controller.toast?.text.contains(said) == true)
        a.rename(pricing, "Pricing (copy)")
        await whenChanged(b.store) { b.text(pricing) == "Pricing (copy)" }
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (copy)")
    }
}
