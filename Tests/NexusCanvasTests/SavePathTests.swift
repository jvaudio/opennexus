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

/// What the AppKit callbacks below hand back.
@MainActor
final class SaveLog {
    var finished: [(String, (any Error)?)] = []
    var trashed: [URL] = []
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

    /// OPN-300. Two saves at once, the document's own file and a Save To, the file held by
    /// another access meanwhile so both wait their turn: once both are done, what the document
    /// takes its file to hold is what was written there. `autosave`: the in-place one is an
    /// autosave (which AppKit may run without waiting on the main thread), else ⌘S.
    func overlappingSaves(autosave: Bool) async throws -> [String] {
        let url = root.appending(path: "Launch plan \(autosave).nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        let doc = try opened(url, autosave ? AutosavingDocument() : SavingDocument())
        let pricing = try #require(doc.store.model.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        let log = SaveLog()
        // Another file access under way, let go a second later from another thread. (Letting
        // go from the main thread would deadlock: AppKit can wait there while a save starts.)
        doc.performAsynchronousFileAccess { done in
            nonisolated(unsafe) let done = done
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { done() }
        }
        doc.store.replace(with: editedFile(doc.store.model, pricing, "Pricing (saved)"))
        if autosave {
            doc.updateChangeCount(.changeDone)
            doc.autosave(withImplicitCancellability: false) { log.finished.append(("autosave", $0)) }
        } else {
            doc.save(to: url, ofType: Self.type, for: .saveOperation) { log.finished.append(("in place", $0)) }
        }
        doc.events.append("in place started")
        let copy = root.appending(path: "Copy \(autosave).nexus")
        doc.save(to: copy, ofType: Self.type, for: .saveToOperation) { log.finished.append(("to", $0)) }
        doc.events.append("save to started")
        try await waitUntil("both saves are done", seconds: 10) { log.finished.count == 2 }
        #expect(log.finished.allSatisfy { $0.1 == nil }, "\(log.finished)")
        let disk = try NexusPackage.read(from: url)
        #expect(disk.canvases["c1"]?.nodes[pricing]?.text == "Pricing (saved)")
        let base = try #require(doc.fileBase.model)
        #expect(
            base.canvases["c1"]?.nodes[pricing]?.text == "Pricing (saved)",
            "the base is behind the file; AppKit's order: \(doc.events)")
        #expect(sharedCanonical(base) == sharedCanonical(disk))
        return doc.events
    }

    @Test(.timeLimit(.minutes(1))) func anInPlaceSaveOverlappedByASaveToMovesTheBaseToWhatItWrote() async throws {
        let order = try await overlappingSaves(autosave: false)
        print("⌘S then Save To, as AppKit ran them: \(order)")
    }

    @Test(.timeLimit(.minutes(1))) func anAutosaveOverlappedByASaveToMovesTheBaseToWhatItWrote() async throws {
        let order = try await overlappingSaves(autosave: true)
        print("Autosave in place then Save To, as AppKit ran them: \(order)")
    }

    /// OPN-301. A Dropbox copy is merged but can't be moved to the Trash: it's said, and
    /// opening the document again neither offers nor merges it a second time. Changed since,
    /// it has something new, and it's offered again.
    @Test func aMergedCopyThatCantBeTrashedIsntMergedAgain() throws {
        let url = root.appending(path: "Plan.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        var theirs = launchPlanDocument()
        theirs.canvases["c8"] = NexusCore.Canvas(id: "c8", title: "From Dropbox", rootText: "From Dropbox")
        theirs.canvasOrder.append("c8")
        let copy = root.appending(path: "Plan (Jerry's conflicted copy 2026-12-01).nexus")
        try CollabMac.write(theirs, to: copy)
        let prefs = Preferences.isolated()
        let log = SaveLog()
        func window() throws -> CanvasController {
            let c = CanvasController(store: DocumentStore(model: try NexusPackage.read(from: url)))
            c.prefs = prefs
            // As the apps finish a merge (NexusDocument's window, TouchDocumentModel).
            c.onConflictCopiesMerged = { [weak c] copies in
                c?.finishConflictCopies(copies, of: url, versions: NoVersions()) { u in
                    log.trashed.append(u)
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            c.offerConflictCopies(ConflictCopies.find(for: url, versions: NoVersions()))
            return c
        }
        func fromDropbox(_ c: CanvasController) -> Int {
            c.store.model.canvases.values.filter { $0.title == "From Dropbox" }.count
        }
        let first = try window()
        #expect(first.conflictCopies.count == 1)
        first.mergeConflictCopies()
        #expect(log.trashed.count == 1 && fromDropbox(first) == 1)
        #expect(
            first.toast?.text == "Couldn’t move the Dropbox copy from Jerry to the Trash · it won’t be merged again")
        #expect(FileManager.default.fileExists(atPath: copy.path(percentEncoded: false)))
        try CollabMac.write(first.store.model, to: url)
        // Opened again.
        let second = try window()
        #expect(second.conflictCopies.isEmpty, "a merged copy is offered again")
        second.mergeConflictCopies()
        #expect(log.trashed.count == 1 && fromDropbox(second) == 1)
        #expect(second.store.model.canvasOrder == first.store.model.canvasOrder)
        // The copy changed since it was merged.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: copy.path(percentEncoded: false))
        #expect(try window().conflictCopies.count == 1)
    }
}

/// OPN-303: a session whose file isn't there when a copy of it opens.
extension CollabFileTests {
    /// The session's file is gone (deleted, or moved where this Mac can't see): a copy of it
    /// opening is taken as the file, moved; it stays in the session and its edits reach the
    /// others.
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
        let s = try #require(try a.openFile())
        #expect(a.currentID == id && a.store.collab === s && s.notice == nil)
        a.rename(pricing, "Pricing (copy)")
        try await waitUntil("Ben has it") { b.text(pricing) == "Pricing (copy)" }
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
        try await waitUntil("Ben has it") { b.text(pricing) == "Pricing (copy)" }
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (copy)")
    }
}
