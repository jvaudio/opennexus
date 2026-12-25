import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-349: with Keep AI chats on "This Mac", a document's chats aren't in its file, so the
/// sealed copy a lock keeps (and an encrypted file opened locked) has none.
@MainActor
@Suite struct UnlockChatsTests {
    let chat: AIChat = {
        var c = AIChat(id: "kept", title: "Kept on this Mac")
        c.messages = [AIMessage(role: "user", text: "Kept on this Mac")]
        return c
    }()

    func window() -> DocumentModel {
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string("doc-349")
        return m
    }

    /// Lock, then unlock: the chats kept on this device are back without reopening.
    @Test func chatsKeptOnThisDeviceAreBackAfterUnlocking() throws {
        var open = window()
        open.chats = [chat]
        let store = DocumentStore(model: open)
        // As `modelForSaving` writes it with chats kept on this Mac: without them.
        let sealed = try NexusPackage.read(files: NexusPackage.files(for: window()))
        SessionFile.locked(store, placeholder: CollabFileTests.lockedPlaceholder)
        #expect(store.model.chats.isEmpty)
        SessionFile.unlocked(store, sealed, keptChats: { $0 == "doc-349" ? [chat] : [] })
        #expect(store.model.chats == [chat])
        #expect(store.model.canvases == sealed.canvases)
    }

    /// Chats in the file itself are kept as they are, as on opening, with those kept here beside them
    /// (OPN-407).
    @Test func chatsInTheFileStayAsTheyAre() throws {
        var inFile = window()
        inFile.chats = [AIChat(id: "file", title: "In the file")]
        let store = DocumentStore(model: .blank())
        SessionFile.unlocked(store, inFile, keptChats: { _ in [chat] })
        #expect(store.model.chats == inFile.chats + [chat])
    }
}
