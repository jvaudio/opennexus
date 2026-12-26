import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-558, OPN-559: what a sync service's other version of a document says beside its map. The merged version is
/// gone afterwards, so its AI lock and its chats are in the document.
@MainActor
@Suite(.serialized) struct ConflictCopyLockTests {
    final class OneVersion: ConflictVersions {
        var isResolved = false
        func unresolved(_ url: URL) -> [ConflictCopy] {
            isResolved ? [] : [ConflictCopy(url: url, source: "iCloud Drive", isVersion: true)]
        }
        func resolve(_ url: URL, versions: [URL]) { isResolved = true }
    }

    static func chat(_ id: String, _ text: String) -> AIChat {
        var chat = AIChat(id: id, title: text)
        chat.messages = [AIMessage(role: "user", text: text)]
        return chat
    }

    static func plan(_ title: String, _ isLocked: Bool, _ chats: [AIChat]) -> DocumentModel {
        var m = DocumentModel(canvases: [NexusCore.Canvas(id: "c1", title: title, rootText: "Plan")])
        m.aiLocalOnly = isLocked
        m.chats = chats
        return m
    }

    /// The iPad's Resolve Conflicts. What's in a chat is there once, though both have it.
    /// `wasLocked`: both had the lock, and it was turned off here (D937).
    @Test(arguments: [true, false]) func aVersionBringsItsLockAndItsChats(_ wasLocked: Bool) {
        let shared = Self.chat("a", "Asked before")
        let base = Self.plan("Plan", wasLocked, [shared])
        let store = DocumentStore(model: Self.plan("Plan, here", false, [shared, Self.chat("b", "Asked here")]))
        store.chatsOnDisk = store.model.chats
        var isToSave = false
        store.onNeedsSave = { isToSave = true }
        let theirs = Self.plan("Plan", true, [shared, Self.chat("b", "Asked there")])
        let versions = OneVersion()
        let clashes = ConflictCopies.mergeVersions(
            of: URL(fileURLWithPath: "/Maps/Plan.nexus"), into: store, base: base, versions: versions,
            read: { _ in theirs })
        #expect(clashes.isEmpty && versions.isResolved && isToSave)
        #expect(store.model.aiLocalOnly && !store.ai.allowsCloud)
        let asked = store.model.chats.flatMap { $0.messages.map(\.text) }
        #expect(asked.sorted() == ["Asked before", "Asked here", "Asked there"])
        #expect(Set(store.model.chats.map(\.id)).count == 3)
    }
}

extension SavePathTests {
    /// The Mac's Merge Conflicting Copies. Nobody knows which came first, so a lock on either side stays.
    @Test(arguments: [true, false]) func aMergedCopyBringsItsLockAndItsChats(_ isTheirs: Bool) async throws {
        let url = root.appending(path: "Locked copy.nexus")
        typealias Plan = ConflictCopyLockTests
        try CollabMac.write(Plan.plan("Plan", !isTheirs, [Plan.chat("a", "Asked here")]), to: url)
        try CollabMac.write(
            Plan.plan("Plan", isTheirs, [Plan.chat("a", "Asked there")]),
            to: root.appending(path: "Locked copy (Jerry's conflicted copy 2026-12-01).nexus"))
        let c = try await untrashableWindow(url, prefs: .isolated())
        #expect(c.store.model.aiLocalOnly == !isTheirs)
        c.mergeConflictCopies()
        #expect(c.store.model.aiLocalOnly && !c.store.ai.allowsCloud)
        #expect(c.store.model.chats.flatMap { $0.messages.map(\.text) } == ["Asked there", "Asked here"])
    }
}
