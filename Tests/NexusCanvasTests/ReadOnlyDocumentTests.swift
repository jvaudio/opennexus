import AppKit
import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-297's review: a read-only document turns every edit away, so what follows an edit
/// mustn't act as if it applied. Conflict copies and iCloud versions stay as they are, the
/// password stays as it is, the edit's own window says so, and a whole replacement redraws
/// every window.
extension UnloadedTypeDocumentTests {
    /// The plan with its first topic renamed: a copy whose merge clashes with the document.
    func renamedCopy(_ doc: DocumentModel, _ text: String) -> DocumentModel {
        var copy = doc
        let root = copy.canvases["c1"]!.root
        copy.canvases["c1"]!.nodes[root]!.text = text
        return copy
    }

    @Test func conflictCopiesOfAReadOnlyDocumentAreNeitherMergedNorTrashed() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: doc)
            let controller = CanvasController(store: store, canvasID: "c1")
            let copy = ConflictCopy(url: root.appending(path: "Plan (Dropbox copy).nexus"), source: "Dropbox")
            controller.readCopy = { _ in renamedCopy(doc, "Their plan") }
            var finished: [[ConflictCopy]] = []
            controller.onConflictCopiesMerged = { finished.append($0) }
            controller.conflictCopies = [copy]
            controller.mergeConflictCopies()
            #expect(store.model == doc)
            #expect(finished.isEmpty, "copies finished (resolved or trashed) unmerged: \(finished)")
            #expect(controller.conflictCopies == [copy], "the copy is no longer offered")
            #expect(controller.toast?.text == "This document is read only: the conflicting copies stay as they are")
        }
    }

    @Test func resolvingConflictsInAReadOnlyDocumentResolvesNothing() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        let store = DocumentStore(model: renamedCopy(doc, "My plan"))
        let controller = CanvasController(store: store, canvasID: "c1")
        let copy = ConflictCopy(url: root.appending(path: "Plan (Dropbox copy).nexus"), source: "Dropbox")
        controller.readCopy = { _ in renamedCopy(doc, "Their plan") }
        var finished: [[ConflictCopy]] = []
        controller.onConflictCopiesMerged = { finished.append($0) }
        controller.conflictCopies = [copy]
        // Merged in a good build, its clash left to choose.
        controller.mergeConflictCopies()
        #expect(controller.resolveState?.clashes.isEmpty == false)
        try DiagramKit.withFailures(errors) {
            let before = store.model
            controller.chooseAll(.theirs)
            controller.applyResolution()
            #expect(store.model == before, "the document changed")
            #expect(finished.isEmpty, "copies finished (resolved or trashed) unmerged: \(finished)")
            #expect(controller.toast?.text == "This document is read only: the conflicting copies stay as they are")
        }
    }

    /// The iPad's iCloud versions (`TouchDocument.resolveConflicts`): none is read over the
    /// document or resolved away.
    @Test func iCloudVersionsOfAReadOnlyDocumentStayUnresolved() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        let url = root.appending(path: "Plan.nexus")
        let versions = RecordingVersions([
            ConflictCopy(url: root.appending(path: "v1"), source: "iCloud Drive", isVersion: true),
            ConflictCopy(url: root.appending(path: "v2"), source: "iCloud Drive", isVersion: true),
        ])
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: doc)
            _ = ConflictCopies.mergeVersions(of: url, into: store, base: doc, versions: versions) { u in
                renamedCopy(doc, u.lastPathComponent)
            }
            #expect(store.model == doc, "a version was read over the document")
            #expect(versions.resolved.isEmpty, "versions resolved unmerged: \(versions.resolved)")
        }
    }

    /// The edit's own window says it was turned away, whichever window was made last (Move
    /// Canvas to New Window makes a second controller on the same store).
    @Test func theWindowWhoseEditWasTurnedAwaySaysSo() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: doc)
            let first = CanvasController(store: store, canvasID: "c1")
            let second = CanvasController(store: store, canvasID: "c1")
            first.addChild()
            #expect(first.toast?.text == "Read only: your changes aren’t kept")
            #expect(second.toast == nil)
            second.addChild()
            #expect(second.toast?.text == "Read only: your changes aren’t kept")
        }
    }

    /// Read whole (a read-only document refreshed from disk, Revert To Saved), every window
    /// draws what was read, not only the one showing the first tab.
    @Test func aWholeReplacementRedrawsEveryWindow() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let doc = try planWithAFlowchart()
        let store = DocumentStore(model: doc)
        let plan = CanvasController(store: store, canvasID: "c1")
        let flow = CanvasController(store: store, canvasID: "c2")
        #expect(flow.scene.nodes.count == 3)
        var read = doc
        var undo = UndoStack()
        try read.canvases["c2"]!.edit("Steps", undo: &undo) { e in try e.addChild(of: e.canvas.root, text: "Test") }
        store.replace(with: read)
        #expect(flow.scene.nodes.count == 4, "the second tab's window shows what it showed")
        #expect(plan.scene.nodes.count == plan.canvas.nodes.count)

        // A read-only document's change on disk is such a replacement.
        let errors = try brokenFlowchart()
        try DiagramKit.withFailures(errors) {
            var disk = read
            try disk.canvases["c2"]!.edit("Steps", undo: &undo) { e in try e.addChild(of: e.canvas.root, text: "Ship") }
            _ = store.mergeExternal(disk, base: read, focus: "c1")
            #expect(store.model == disk)
            #expect(flow.canvas.nodes.count == 5, "the second tab's window shows what it showed")
        }
    }

    /// A document that became read-only while edited (a change on disk brought the type that
    /// didn't load) can still be reverted: clearing the edited mark goes through, edits don't.
    @Test func revertToSavedClearsTheEditedMarkOfAReadOnlyDocument() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let file = AutosavingDocument()
            file.store.replace(with: launchPlanDocument())
            file.updateChangeCount(.changeDone)
            #expect(file.isDocumentEdited)
            file.store.replace(with: doc)
            #expect(file.store.readOnlyMessage != nil)
            file.updateChangeCount(.changeDone)
            file.updateChangeCount(.changeCleared)
            #expect(!file.isDocumentEdited, "Revert To Saved can't clear the edited mark")
            file.updateChangeCount(.changeDone)
            #expect(!file.isDocumentEdited)
            file.close()
        }
    }

    /// Set Password… and Remove Password are refused before anything changes (the Keychain,
    /// the key), since no save would write the file with the new one.
    @Test func aReadOnlyDocumentsPasswordStaysAsItIs() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let store = DocumentStore(model: try planWithAFlowchart())
        #expect(store.passwordRefusal == nil)
        DiagramKit.withFailures(errors) {
            #expect(store.passwordRefusal == "This document is read only: its password stays as it is")
        }
    }
}
