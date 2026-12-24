import AppKit
import Foundation
import NexusFormat
import NexusSync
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

    /// A copy that would make an editable document read-only (it brings a canvas whose type
    /// didn't load) isn't merged: the document stays editable and the copy stays offered,
    /// neither resolved nor moved to the Trash.
    @Test func aCopyThatBringsATypeThatDidntLoadIsntMerged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let mine = launchPlanDocument()
        let theirs = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: mine)
            #expect(store.readOnlyMessage == nil)
            let controller = CanvasController(store: store, canvasID: "c1")
            let copy = ConflictCopy(url: root.appending(path: "Plan (Dropbox copy).nexus"), source: "Dropbox")
            controller.readCopy = { _ in theirs }
            var finished: [[ConflictCopy]] = []
            controller.onConflictCopiesMerged = { finished.append($0) }
            controller.conflictCopies = [copy]
            controller.mergeConflictCopies()
            #expect(store.model == mine, "the copy was merged")
            #expect(store.readOnlyMessage == nil, "the merge made the document read-only")
            #expect(finished.allSatisfy { $0.isEmpty }, "the copy was finished (resolved or trashed): \(finished)")
            #expect(controller.conflictCopies == [copy], "the copy is no longer offered")
            #expect(
                controller.toast?.text == "The Dropbox copy has a diagram type that didn’t load · it stays as it is")
        }
    }

    /// Choices that would bring such a canvas into an editable document resolve nothing: the
    /// sheet stays for other choices.
    @Test func choicesThatBringATypeThatDidntLoadResolveNothing() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let mine = renamedCopy(launchPlanDocument(), "My plan")
        let theirs = renamedCopy(try planWithAFlowchart(), "Their plan")
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: mine)
            let controller = CanvasController(store: store, canvasID: "c1")
            var finished: [[ConflictCopy]] = []
            controller.onConflictCopiesMerged = { finished.append($0) }
            let copy = ConflictCopy(url: root.appending(path: "Plan (Dropbox copy).nexus"), source: "Dropbox")
            let clashes = DocumentMerge(base: nil, current: mine, disk: theirs).clashes
            #expect(!clashes.isEmpty)
            controller.resolveState = ResolveState(
                title: copy.label, base: nil, mine: mine, theirs: theirs, merged: mine, clashes: clashes,
                copySuffix: copy.label, origin: .copies([copy]))
            controller.chooseAll(.theirs)
            controller.applyResolution()
            #expect(store.model == mine, "the choices were applied")
            #expect(store.readOnlyMessage == nil, "the resolution made the document read-only")
            #expect(finished.isEmpty, "copies finished (resolved or trashed) unmerged: \(finished)")
            #expect(controller.resolveState != nil, "the sheet closed")
            #expect(
                controller.toast?.text == "These choices bring a diagram type that didn’t load · nothing is resolved")
        }
    }

    /// Closing the sheet keeps both versions and finishes the copies (OPN-324, D724). A read-only
    /// document can't keep them, so nothing changes and no copy is finished: they're left as they
    /// were, to be offered again.
    @Test func closingTheSheetInAReadOnlyDocumentFinishesNoCopy() throws {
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
        DiagramKit.withFailures(errors) {
            let before = store.model
            controller.closeResolve()
            #expect(controller.resolveState == nil && controller.resolveQueue.isEmpty, "the sheet stayed")
            #expect(store.model == before, "the document changed")
            #expect(finished.isEmpty, "copies finished (resolved or trashed) with a side not kept: \(finished)")
            #expect(controller.toast?.text == "This document is read only: the conflicting copies stay as they are")
        }
    }

    /// The same when the copy's side is a canvas whose type didn't load: kept, it would make an
    /// editable document read-only, so it isn't, and the copy isn't finished.
    @Test func closingTheSheetOnATypeThatDidntLoadFinishesNoCopy() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let mine = renamedCopy(launchPlanDocument(), "My plan")
        var flow = renamedCopy(mine, "Their plan")
        flow.canvases["c1"]?.type = .flowchart
        let theirs = flow
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: mine)
            let controller = CanvasController(store: store, canvasID: "c1")
            let copy = ConflictCopy(url: root.appending(path: "Plan (Dropbox copy).nexus"), source: "Dropbox")
            controller.readCopy = { _ in theirs }
            var finished: [[ConflictCopy]] = []
            controller.onConflictCopiesMerged = { finished.append($0) }
            controller.conflictCopies = [copy]
            // The merge keeps this document's side, type and all, so it goes through.
            controller.mergeConflictCopies()
            let sheet = try #require(controller.resolveState)
            #expect(!sheet.clashes.isEmpty && store.readOnlyMessage == nil)
            let before = store.model
            controller.closeResolve()
            #expect(controller.resolveState == nil && controller.resolveQueue.isEmpty, "the sheet stayed")
            #expect(store.model == before, "the copy's side was kept")
            #expect(store.readOnlyMessage == nil, "keeping both made the document read-only")
            #expect(finished.isEmpty, "copies finished (resolved or trashed) with a side not kept: \(finished)")
            #expect(
                controller.toast?.text == "These choices bring a diagram type that didn’t load · nothing is resolved")
        }
    }

    /// An iCloud version that would make an editable document read-only isn't merged or
    /// resolved; the versions after it still are.
    @Test func anICloudVersionThatBringsATypeThatDidntLoadStaysUnresolved() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let mine = launchPlanDocument()
        let flowing = try planWithAFlowchart()
        let url = root.appending(path: "Plan.nexus")
        let v1 = ConflictCopy(url: root.appending(path: "v1"), source: "iCloud Drive", isVersion: true)
        let v2 = ConflictCopy(url: root.appending(path: "v2"), source: "iCloud Drive", isVersion: true)
        let versions = RecordingVersions([v1, v2])
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: mine)
            var kept: [URL] = []
            _ = ConflictCopies.mergeVersions(
                of: url, into: store, base: mine, versions: versions,
                read: { u in u == v1.url ? flowing : renamedCopy(mine, "Their plan") },
                unloaded: { kept.append($0.url) })
            #expect(store.readOnlyMessage == nil, "a version made the document read-only")
            #expect(store.model.canvases["c2"] == nil, "the version's flowchart was merged")
            #expect(versions.resolved == [v2.url], "\(versions.resolved)")
            #expect(kept == [v1.url])
        }
    }

    /// An encrypted read-only document: Set Password… and Remove Password, as the Mac's and the
    /// iPad's documents do them (`DocumentPassword`), leave its key and the password saved in
    /// the Keychain as they were.
    @Test func anEncryptedReadOnlyDocumentKeepsItsKeyAndSavedPassword() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let suite = "read-only-password-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        prefs.set("files.keychain", true)
        let keychain = MemorySecrets()
        let store = DocumentStore(model: try planWithAFlowchart())
        var key = DocumentPassword.set(
            "old one", hint: "hint", remember: true, key: nil, store: store, keychain: keychain, prefs: prefs)
        let account = try #require(key?.info.keychainAccount)
        #expect(keychain.secret(account) == Data("old one".utf8))
        try DiagramKit.withFailures(errors) {
            #expect(store.passwordRefusal != nil)
            let new = DocumentPassword.set(
                "new one", hint: nil, remember: true, key: key, store: store, keychain: keychain, prefs: prefs)
            #expect(new?.info == nil, "it applied")
            key = new ?? key
            #expect(key?.info.keychainAccount == account, "the key changed")
            #expect(key?.info.hint == "hint")
            #expect(keychain.accounts == [account] && keychain.secret(account) == Data("old one".utf8))
            let removed = DocumentPassword.remove(key: key, store: store, keychain: keychain)
            #expect(!removed)
            if removed { key = nil }
            #expect(key?.info.keychainAccount == account, "the key was removed")
            #expect(keychain.accounts == [account] && keychain.secret(account) == Data("old one".utf8))
            // The key still opens what it sealed.
            let sealed = try PackageCrypto.encrypt(["content.json": Data("{}".utf8)], with: try #require(key))
            let opened = try PackageCrypto.decrypt(
                sealed, with: PackageCrypto.derive(password: "old one", info: try #require(key).info))
            #expect(opened["content.json"] == Data("{}".utf8))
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

/// OPN-297's second review: a refused edit stops its caller, a merge redraws every window
/// showing a canvas it changed, a document a merge made read-only can't be undone back to
/// editable, and an iCloud version is resolved only if its merge left the document editable.
extension UnloadedTypeDocumentTests {
    /// A built-in package, copied and broken, as `loadAll` reports it.
    func broken(_ id: String) throws -> [DiagramKitError] {
        let types = root.appending(path: "Types-\(id)")
        try FileManager.default.createDirectory(at: types, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: try #require(DiagramKit.builtInFolder).appending(path: id), to: types.appending(path: id))
        try Data("{ \"format\": 1, \"id\": ".utf8).write(to: types.appending(path: "\(id)/type.json"))
        return DiagramKit.loadAll(in: types).errors
    }

    /// `c` with a new child of its root, under the node id `id`.
    func adding(_ id: NodeID, text: String, to c: Canvas) throws -> Canvas {
        var c = c
        var undo = UndoStack()
        var added = NodeID("")
        try c.edit("Add", undo: &undo) { e in added = try e.addChild(of: e.canvas.root, text: text) }
        let node = c.nodes.removeValue(forKey: added)
        c.nodes[id] = node
        let children = c.nodes[c.root]!.children.map { $0 == added ? id : $0 }
        c.nodes[c.root]?.children = children
        return c
    }

    /// Adding a topic to a read-only document starts no edit on a topic that isn't there, and
    /// the selection stays where it was.
    @Test func aRefusedEditStartsNoEdit() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let controller = CanvasController(store: DocumentStore(model: doc), canvasID: "c1")
            let before = controller.selection
            controller.addChild()
            #expect(controller.selection == before, "the selection is a topic that isn't there")
            #expect(controller.edit == nil, "an edit started on a topic that isn't there")
            #expect(controller.mode == .select)
            #expect(controller.toast?.text == "Read only: your changes aren’t kept")
        }
    }

    /// Document-level edits refused in a read-only document report no success, switch no
    /// canvas and start no edit: only the refusal is said.
    @Test func refusedDocumentEditsReportNoSuccess() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: doc)
            let c = CanvasController(store: store, canvasID: "c1")
            c.host = MemoryCanvasHost()
            let refused = "Read only: your changes aren’t kept"

            #expect(c.addCanvas(from: StarterLibrary.blanks[0]) == nil)
            #expect(c.edit == nil, "an edit started after the refusal")

            c.makeMaskedCopy([])
            #expect(c.toast?.text == refused, "\(String(describing: c.toast?.text))")

            let source = MergeSource(
                name: "Other.nexus", kind: "OpenNexus", detail: "", canvases: [launchPlanDocument().canvases["c1"]!],
                assets: [:])
            c.mergeState = MergeState(intoThisCanvas: false, mapOfContent: true, sources: [source])
            c.applyMerge()
            #expect(c.toast?.text == refused, "\(String(describing: c.toast?.text))")
            c.mergeState = MergeState(intoThisCanvas: true, mapOfContent: false, sources: [source])
            c.applyMerge()
            #expect(c.toast?.text == refused, "\(String(describing: c.toast?.text))")

            let head = HeadRecord(
                revision: "r1", parents: [], device: "Mac", date: Date(), path: "Plan.nexus", files: [:])
            c.applyRevision(launchPlanDocument(), from: head)
            #expect(c.toast?.text == refused, "\(String(describing: c.toast?.text))")

            #expect(store.model == doc)
            #expect(c.canvasID == "c1")
        }
    }

    /// A merge from disk that changes a canvas other than its focus redraws the window
    /// showing it.
    @Test func aMergeRedrawsEveryWindowShowingACanvasItChanged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let doc = try planWithAFlowchart()
        let store = DocumentStore(model: doc)
        let flow = CanvasController(store: store, canvasID: "c2")
        var revealed: [NodeID] = []
        flow.onReveal = { revealed.append($0) }
        #expect(flow.scene.nodes.count == 3)
        var disk = doc
        var undo = UndoStack()
        try disk.canvases["c2"]!.edit("Steps", undo: &undo) { e in try e.addChild(of: e.canvas.root, text: "Test") }
        store.mergeExternal(disk, base: doc, focus: "c1")
        #expect(store.model.canvases["c2"]?.nodes.count == 4)
        #expect(flow.scene.nodes.count == 4, "the window showing the second tab shows what it showed")
        #expect(revealed.isEmpty, "the camera moved in a window the change isn't focused on: \(revealed)")
    }

    /// A change on disk that brings a type that didn't load makes the document read-only; undo
    /// can't take it back out and make the document editable (and saved over the file) again.
    @Test func undoCantMakeADocumentAMergeMadeReadOnlyEditable() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let mine = launchPlanDocument()
        let disk = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            // The app's documents' undo (UIDocument's and NSDocument's undo manager).
            let store = DocumentStore(model: mine)
            let um = UndoManager()
            let registrar = UndoManagerRegistrar { um }
            store.undoRegistrar = registrar
            store.mergeExternal(disk, base: mine, focus: "c1")
            #expect(store.readOnlyMessage != nil)
            #expect(!um.canUndo, "the merge can be undone")
            if um.canUndo { um.undo() }
            #expect(store.readOnlyMessage != nil, "undo made the document editable")
            #expect(store.model.canvases["c2"] != nil)

            // A headless one.
            let other = DocumentStore(model: mine)
            let stack = StackUndoRegistrar()
            other.undoRegistrar = stack
            other.mergeExternal(disk, base: mine, focus: "c1")
            #expect(!stack.undo(other), "the merge was undone")
            #expect(other.readOnlyMessage != nil)

            // Read whole as read-only (a refresh from disk): no earlier step can be undone
            // over it either.
            let third = DocumentStore(model: mine)
            let um3 = UndoManager()
            um3.groupsByEvent = false
            let registrar3 = UndoManagerRegistrar { um3 }
            third.undoRegistrar = registrar3
            let c = CanvasController(store: third, canvasID: "c1")
            um3.beginUndoGrouping()
            c.addChild()
            c.commitEdit()
            um3.endUndoGrouping()
            #expect(um3.canUndo)
            third.replace(with: disk)
            #expect(third.readOnlyMessage != nil)
            #expect(!um3.canUndo, "an earlier step can be undone over the read-only document")
            withExtendedLifetime(registrar3) {}
        }
    }

    /// A version whose merge (not the version itself) brings a type that didn't load: node
    /// ids that collide are renamed, and the canvas's own "type" key with them, so the
    /// flowchart reads as a mind map, whose package failed here. It stays unresolved, and so
    /// does every version after it.
    @Test func anICloudVersionWhoseMergeMakesTheDocumentReadOnlyStaysUnresolved() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try broken("mindmap")
        let flow = try planWithAFlowchart().canvases["c2"]!
        var base = DocumentModel(canvases: [flow], theme: launchPlanDocument().theme)
        base.canvasOrder = [flow.id]
        var mine = base
        mine.canvases[flow.id] = try adding("type", text: "Mine", to: flow)
        var theirs = base
        theirs.canvases[flow.id] = try adding("type", text: "Theirs", to: flow)
        var later = base
        later.canvases[flow.id]?.title = "Later"
        let url = root.appending(path: "Plan.nexus")
        let v1 = ConflictCopy(url: root.appending(path: "v1"), source: "iCloud Drive", isVersion: true)
        let v2 = ConflictCopy(url: root.appending(path: "v2"), source: "iCloud Drive", isVersion: true)
        let versions = RecordingVersions([v1, v2])
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: mine)
            #expect(store.readOnlyMessage == nil)
            var kept: [URL] = []
            _ = ConflictCopies.mergeVersions(
                of: url, into: store, base: base, versions: versions,
                read: { u in u == v1.url ? theirs : later },
                unloaded: { kept.append($0.url) })
            // The first version's merge made it read-only: nothing is resolved, the second
            // version isn't read over the first, and both are said to stay.
            #expect(versions.resolved.isEmpty, "resolved, though their merge can't be saved: \(versions.resolved)")
            #expect(kept == [v1.url, v2.url], "\(kept)")
            #expect(store.readOnlyMessage != nil)
            #expect(store.model.canvases[flow.id]?.title != "Later", "the second version was read over the first")
        }
    }
}

/// OPN-297's third review: a refused text edit leaves the canvas drawn as the document has
/// it, a refused merge keeps its sheet, a revision that would make the document read-only
/// isn't restored, and no iCloud version is resolved once a merge made the document read-only.
extension UnloadedTypeDocumentTests {
    /// Typing into a topic of a read-only document and committing: the canvas draws the
    /// topic's own text again, not what was typed.
    @Test func aRefusedTextEditLeavesTheCanvasAsTheDocumentHasIt() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let c = CanvasController(store: DocumentStore(model: doc), canvasID: "c1")
            let topic = c.canvas.root
            let text = try #require(c.canvas.nodes[topic]?.text)
            let frame = try #require(c.scene.nodes[topic]?.frame)
            c.beginEditing(topic)
            c.editorTextDidChange("A much longer topic text than the one this topic has")
            #expect(c.scene.nodes[topic]?.displayText != text)
            c.commitEdit()
            #expect(c.toast?.text == "Read only: your changes aren’t kept")
            #expect(c.canvas.nodes[topic]?.text == text)
            #expect(c.scene.nodes[topic]?.displayText == text, "the canvas draws the text turned away")
            #expect(c.scene.nodes[topic]?.frame == frame)
        }
    }

    /// Merge… in a read-only document: refused, the sheet stays open with what was chosen.
    @Test func aRefusedMergeKeepsItsSheet() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let c = CanvasController(store: DocumentStore(model: doc), canvasID: "c1")
            let source = MergeSource(
                name: "Other.nexus", kind: "OpenNexus", detail: "", canvases: [launchPlanDocument().canvases["c1"]!],
                assets: [:])
            for into in [false, true] {
                c.mergeState = MergeState(intoThisCanvas: into, mapOfContent: !into, sources: [source])
                c.applyMerge()
                #expect(c.toast?.text == "Read only: your changes aren’t kept")
                #expect(c.mergeState?.sources.map(\.name) == ["Other.nexus"], "the sheet closed (into: \(into))")
            }
        }
    }

    /// Restoring a revision that has a canvas whose type didn't load: it isn't restored (the
    /// document would be read-only, never saved, with no undo), and nothing promises ⌘Z.
    @Test func aRevisionThatBringsATypeThatDidntLoadIsntRestored() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = launchPlanDocument()
        let revision = try planWithAFlowchart()
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: doc)
            let c = CanvasController(store: store, canvasID: "c1")
            let head = HeadRecord(
                revision: "r1", parents: [], device: "Mac", date: Date(), path: "Plan.nexus", files: [:])
            c.applyRevision(revision, from: head)
            #expect(store.readOnlyMessage == nil, "restoring made the document read-only")
            #expect(store.model == doc)
            #expect(c.toast?.text == "This version has a diagram type that didn’t load · nothing is restored")
        }
    }

    /// A version merged cleanly before one whose merge made the document read-only isn't
    /// resolved either: what it brought is never saved.
    @Test func noICloudVersionIsResolvedOnceAMergeMadeTheDocumentReadOnly() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try broken("mindmap")
        let flow = try planWithAFlowchart().canvases["c2"]!
        var base = DocumentModel(canvases: [flow], theme: launchPlanDocument().theme)
        base.canvasOrder = [flow.id]
        var mine = base
        mine.canvases[flow.id] = try adding("type", text: "Mine", to: flow)
        var earlier = base
        earlier.canvases[flow.id]?.title = "Earlier"
        var theirs = base
        theirs.canvases[flow.id] = try adding("type", text: "Theirs", to: flow)
        let url = root.appending(path: "Plan.nexus")
        let v0 = ConflictCopy(url: root.appending(path: "v0"), source: "iCloud Drive", isVersion: true)
        let v1 = ConflictCopy(url: root.appending(path: "v1"), source: "iCloud Drive", isVersion: true)
        let versions = RecordingVersions([v0, v1])
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: mine)
            var kept: [URL] = []
            _ = ConflictCopies.mergeVersions(
                of: url, into: store, base: base, versions: versions,
                read: { u in u == v0.url ? earlier : theirs },
                unloaded: { kept.append($0.url) })
            #expect(store.model.canvases[flow.id]?.title == "Earlier", "the first version wasn't merged")
            #expect(store.readOnlyMessage != nil)
            #expect(versions.resolved.isEmpty, "resolved, though its merge is never saved: \(versions.resolved)")
            #expect(Set(kept) == [v0.url, v1.url], "\(kept)")
        }
    }
}

/// OPN-297's fourth review: an edit in a window doesn't bring a canvas whose type didn't load
/// into an editable document, which would make it read-only, unsaved and with no undo.
extension UnloadedTypeDocumentTests {
    /// Merge Documents and Paste Canvas with a flowchart, whose package failed, into a
    /// document that has none: refused, the document stays editable and as it was, and the
    /// Merge sheet keeps what was chosen.
    @Test func anEditDoesntBringATypeThatDidntLoad() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = launchPlanDocument()
        let flow = try planWithAFlowchart().canvases["c2"]!
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: doc)
            let c = CanvasController(store: store, canvasID: "c1")
            c.host = MemoryCanvasHost()
            let refused = "That would bring a diagram type that didn’t load · nothing changes"

            let source = MergeSource(name: "Flow.nexus", kind: "OpenNexus", detail: "", canvases: [flow], assets: [:])
            c.mergeState = MergeState(intoThisCanvas: false, mapOfContent: true, sources: [source])
            c.applyMerge()
            #expect(c.toast?.text == refused, "\(String(describing: c.toast?.text))")
            #expect(c.mergeState?.sources.map(\.name) == ["Flow.nexus"], "the sheet closed")

            c.pasteboard.setData(CanonicalJSON.data(flow.json), forType: .nexusCanvas)
            c.pasteCanvas()
            #expect(c.toast?.text == refused, "\(String(describing: c.toast?.text))")

            #expect(store.readOnlyMessage == nil, "the document was made read-only")
            #expect(store.model == doc)
            #expect(c.canvasID == "c1")
        }
    }
}

/// OPN-297's fifth review: an edit to a canvas doesn't turn it into a type that didn't load.
extension UnloadedTypeDocumentTests {
    /// With the mind map's and the whiteboard's packages failed, Structure › Mind Map on a
    /// logic chart's root would make the canvas a mind map (`hierarchyType` falls back to it):
    /// refused, the canvas stays a logic chart, and the document stays editable.
    @Test func aCanvasIsntTurnedIntoATypeThatDidntLoad() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try broken("mindmap") + broken("whiteboard")
        var doc = launchPlanDocument()
        doc.canvases["c1"]?.type = .logic
        doc.canvases["c1"]?.layout.structure = .logicRight
        try DiagramKit.withFailures(errors) {
            let store = DocumentStore(model: doc)
            #expect(store.readOnlyMessage == nil)
            let c = CanvasController(store: store, canvasID: "c1")
            c.select(c.canvas.root)
            c.setStructure(.mindmapBalanced)
            #expect(c.toast?.text == "That would bring a diagram type that didn’t load · nothing changes")
            #expect(store.readOnlyMessage == nil, "the document was made read-only")
            #expect(store.model.canvases["c1"]?.type == .logic)
            #expect(store.model == doc)

            // An edit that keeps a loaded type still applies.
            c.setStructure(.logicLeft)
            #expect(store.model.canvases["c1"]?.layout.structure == .logicLeft)
        }
    }
}

/// OPN-297's sixth review: a topic being edited stops being edited once its canvas is one whose
/// type didn't load.
extension UnloadedTypeDocumentTests {
    /// A reload from disk turns the canvas being edited into a flowchart, whose package failed,
    /// and keeps the topic: the editor closes, since only the paper is drawn and typing would go
    /// nowhere.
    @Test func anEditEndsWhenItsCanvasBecomesATypeThatDidntLoad() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let errors = try brokenFlowchart()
        let doc = launchPlanDocument()
        let store = DocumentStore(model: doc)
        let c = CanvasController(store: store, canvasID: "c1")
        var reported: [EditSession?] = []
        c.onEditChange = { reported.append($0) }
        let topic = try #require(c.canvas.nodes[c.canvas.root]?.children.first)
        c.beginEditing(topic)
        #expect(c.edit?.node == topic)
        try DiagramKit.withFailures(errors) {
            var disk = doc
            disk.canvases["c1"]?.type = .flowchart
            store.replace(with: disk)
            #expect(store.readOnlyMessage != nil)
            #expect(c.canvas.nodes[topic] != nil, "the topic is still there")
            #expect(c.edit == nil, "the editor stays open over the paper")
            #expect(c.mode == .select)
            #expect(reported.count == 2 && reported.last! == nil)
        }
    }
}
