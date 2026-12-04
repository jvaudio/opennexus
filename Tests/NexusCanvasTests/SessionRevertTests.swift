import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// A live session as the store sees it: view only or editing, and what reached it.
@MainActor
final class CountingBinding: CollabBinding {
    let allowsEdits: Bool
    var sent: [Patch] = []
    var refusals = 0

    init(allowsEdits: Bool) { self.allowsEdits = allowsEdits }

    func committed(_ patch: Patch, store: DocumentStore) { sent.append(patch) }
    func refused(_ patch: Patch) { refusals += 1 }
}

/// OPN-309: Revert To Saved, or a version restored, in a live session (`DocumentStore.revert`).
@MainActor
@Suite struct SessionRevertTests {
    func chat(_ id: String, _ text: String) -> AIChat {
        var c = AIChat(id: id, title: text)
        c.messages = [AIMessage(role: "user", text: text)]
        return c
    }

    /// The window as it is, and the file it reverts to: Pricing renamed, another chat, a new asset.
    func windowAndFile() throws -> (DocumentModel, DocumentModel) {
        var window = launchPlanDocument()
        window.chats = [chat("a", "In the window")]
        let pricing = try #require(window.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        var file = editedFile(window, pricing, "Pricing (file)")
        file.chats = [chat("b", "In the file")]
        file.assets["file.png"] = Data([1, 2, 3])
        return (window, file)
    }

    /// A view-only window's revert changes nothing, chats and assets included, and the person
    /// is told once.
    @Test func aViewOnlyRevertChangesNothingAndSaysSoOnce() throws {
        let (window, file) = try windowAndFile()
        let store = DocumentStore(model: window)
        let session = CountingBinding(allowsEdits: false)
        store.collab = session
        store.revert(to: file)
        #expect(store.model == window)
        #expect(session.refusals == 1 && session.sent.isEmpty)
    }

    /// Also when only the chats differ: nothing changes, and the person is told once.
    @Test func aViewOnlyRevertToTheSameMapKeepsTheWindowsChats() {
        var window = launchPlanDocument()
        window.chats = [chat("a", "In the window")]
        var file = window
        file.chats = [chat("b", "In the file")]
        let store = DocumentStore(model: window)
        let session = CountingBinding(allowsEdits: false)
        store.collab = session
        store.revert(to: file)
        #expect(store.model.chats == window.chats)
        #expect(store.model == window)
        #expect(session.refusals == 1 && session.sent.isEmpty)
    }

    /// With the AI lock (routing R2, D688): the lock is this copy's, not the session's. A
    /// view-only revert to a file that is locked still locks this copy, and one to a file
    /// without the lock never lifts it; nothing else of the file is taken either time.
    @Test func aViewOnlyRevertStillFollowsTheLocksRule() throws {
        let (window, file) = try windowAndFile()
        var lockedFile = file
        lockedFile.aiLocalOnly = true
        let store = DocumentStore(model: window)
        var edited = 0
        store.onEditedOutsideUndo = { edited += 1 }
        let session = CountingBinding(allowsEdits: false)
        store.collab = session
        store.revert(to: lockedFile)
        var expected = window
        expected.aiLocalOnly = true
        #expect(store.model == expected && edited == 0)
        #expect(session.refusals == 1 && session.sent.isEmpty)
        // A file without the lock doesn't lift it, and the document is marked edited so the
        // next save writes the lock.
        store.revert(to: file)
        #expect(store.model == expected && edited == 1)
        #expect(session.sent.isEmpty)
        store.collab = nil
        #expect(store.ai.lock.read() == true)
    }

    /// An editor's revert is as before: one edit that reaches the session, and the file's chats.
    @Test func anEditorsRevertTakesTheFileAsOneEdit() throws {
        let (window, file) = try windowAndFile()
        let store = DocumentStore(model: window)
        let session = CountingBinding(allowsEdits: true)
        store.collab = session
        store.revert(to: file)
        #expect(store.model.canvases == file.canvases && store.model.canvasOrder == file.canvasOrder)
        #expect(store.model.chats == file.chats && store.model.assets["file.png"] == Data([1, 2, 3]))
        #expect(session.sent.count == 1 && session.refusals == 0)
    }
}
