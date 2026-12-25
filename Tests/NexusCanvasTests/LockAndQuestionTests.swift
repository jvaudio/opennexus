import Foundation
import NexusAI
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// Where the AI lock of a live session (D878, D884, D888) meets the question about a session's file that
/// isn't found (D876), and a Keychain that can't be read.
extension CollabFileTests {
    /// The session's file is gone and a copy of it opens, whose own flag says unlocked. Ben locked the
    /// document after Ana closed hers, or (`unsent`) she did and the relay hasn't heard. Until the answer
    /// the copy counts as locked, and that isn't written. Decide Later: still so, and unlocking the copy
    /// says nothing of the session. Separate: it's locked, says why, and leaves what's remembered to the
    /// session. Rejoin: a lock not sent yet goes to the others, and Ben's comes here.
    @Test(arguments: PasswordGone.Answer.allCases, [false, true])
    func aSessionsFileThatIsntFoundLeavesTheAILockInDoubt(_ answer: PasswordGone.Answer, unsent: Bool) async throws {
        let (a, b) = try await unlockedSession()
        let id = try #require(a.currentID)
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        if unsent { try await lockUnheard(a) }
        try a.closeFile()
        if !unsent { try #require(b.store.setAILocalOnly(true)) }
        #expect((a.center.record(id)?.saved.unsentLock != nil) == unsent)
        let (before, memory) = (try keptOf(a, id), lockMemory(a, id))
        try #require(memory != nil)
        var copy = try a.readFile()
        copy.aiLocalOnly = false
        try FileManager.default.removeItem(at: try #require(a.fileURL))
        a.fileURL = folder("Ana").appending(path: "Launch plan copy.nexus")
        try CollabMac.write(copy, to: try #require(a.fileURL))
        a.relaunch()

        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone?.why == .notFound)
        try #require(a.store.ai.lock.read() == true, "unlocked while the question waits")
        #expect(!a.store.model.aiLocalOnly, "not written: the session may yet say it's unlocked")
        switch answer {
        case .later:
            SessionFile.answer(.later, a.controller)
            #expect(a.store.ai.lock.read() == true && showsLocked(a))
            #expect(useControl(a) && a.store.ai.lock.read() == false)
            #expect(lockMemory(a, id) == memory, "this file's unlocking was taken for the session's")
            try a.closeFile()
            #expect(try keptOf(a, id) == before)
        case .separate:
            SessionFile.answer(.separate, a.controller)
            let new = try #require(a.currentID)
            #expect(new != id)
            try #require(isLocked(a), "it took the lock of a file that may be anyone's")
            #expect(a.store.model.aiLockReason == "sessionUnknown")
            try a.closeFile()
            #expect(try a.readFile().aiLocalOnly)
            #expect(lockMemory(a, id) == memory && lockMemory(a, new) == nil)
            #expect(try keptOf(a, id) == before)
        case .rejoin:
            relay.offline = false
            #expect(SessionFile.answer(.rejoin, a.controller) != nil)
            await whenLocked(b.store) { isLocked(b) }
            await whenLocked(a.store) { isLocked(a) }
            try a.closeFile()
        }
        relay.offline = false
    }

    /// Cal's lock hasn't been sent when the Keychain can't be read. That isn't "there's no session": his
    /// document counts as locked, no other session starts, and everything of the old one stays. Once the
    /// Keychain can be read, the lock goes to the others.
    @Test func anUnsentLockWaitsForAKeychainThatCantBeRead() async throws {
        let (a, _) = try await unlockedSession()
        let secrets = LockableSecrets()
        let c = CollabMac("Cal", relay: relay, secrets: secrets)
        c.fileURL = folder("Cal").appending(path: "Launch plan.nexus")
        try await c.join(try #require(a.controller.inviteLink(canEdit: true)))
        await whenLocked(c.store) { c.store.ai.lock.read() == false }
        try await lockUnheard(c)
        let id = try #require(c.currentID)
        try c.closeFile()
        try #require(c.center.record(id)?.saved.unsentLock != nil)
        // Only the session's files say it's locked.
        var file = try c.readFile()
        file.aiLocalOnly = false
        try CollabMac.write(file, to: try #require(c.fileURL))
        let (before, memory) = (try keptOf(c, id), lockMemory(c, id))
        // With what the Keychain said of the files' versions read already, and not.
        for relaunched in [false, true] {
            if relaunched { c.relaunch() }
            secrets.locked = true
            #expect(try c.openFile() == nil)
            #expect(toast(c) == CollabCenter.keychainNote)
            try #require(c.store.ai.lock.read() == true, "unlocked, though nothing could be read")
            #expect(!c.store.model.aiLocalOnly)
            c.controller.openCollaborate()
            #expect(c.controller.collabSheet == nil)
            let store = c.store
            await #expect(throws: CollabCenter.Failure.keychainUnreadable) {
                _ = try await c.center.start(store: store, documentID: id, server: CollabMac.server)
            }
            #expect(c.center.sessions.isEmpty && store.collab == nil)
            SessionFile.closed(documentID: id, center: c.center)
            secrets.locked = false
            #expect(try keptOf(c, id) == before && lockMemory(c, id) == memory)
        }
        relay.offline = false
        #expect(try c.openFile() != nil)
        await whenLocked(a.store) { isLocked(a) }
        #expect(isLocked(c))
        try c.closeFile()
    }
}

/// Where the AI lock meets chats kept on this Mac (D896).
extension SecondFileTests {
    enum LockedBy: CaseIterable { case itsFile, doubt }

    /// The AI lock says where requests go, not where chats are kept (D679, D686). A locked document, or one
    /// whose session's lock is in doubt, shows the chats kept here and keeps them out of its file until the
    /// person adds them. Neither that nor a save takes the lock off, writes a doubt down, or sends anything.
    @Test(arguments: LockedBy.allCases) func keptChatsLeaveTheAILockAsItIs(_ by: LockedBy) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try keptEarlier(mac)
        if by == .itsFile {
            var m = try Self.read(url, nil)
            m.aiLocalOnly = true
            try Self.write(m, to: url, nil)
        }
        let before = kept(mac, id)
        let w = try open(mac, url)
        if by == .doubt { w.store.doubt(.unresumed) }
        let cloud = DocumentAITests.chooseCloud(w.store)
        for added in [false, true] {
            if added { w.harness.controller.addKeptChatsToDocument() }
            #expect(texts(w) == [["B?", "B."], ["Private A?", "A."]])
            try w.save()
            #expect(try holds(url, "Private A?") == added)
            #expect(try Self.read(url, nil).aiLocalOnly == (by == .itsFile))
            #expect(w.store.ai.lock.read() == true && w.store.ai.router.route() is AppleEngine)
            #expect(kept(mac, id) == before, "what's kept here stays")
        }
        #expect(cloud.requests.isEmpty)
    }
}
