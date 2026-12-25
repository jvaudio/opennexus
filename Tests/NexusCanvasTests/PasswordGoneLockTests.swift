import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// D877 with D878: what the document's AI lock is while the question about a vanished password
/// waits, and after each of its answers. In all three, Ben locks the document in the session after
/// Ana has closed hers, and a plain file takes its place, so nothing on her disk says it's locked.
extension CollabFileTests {
    func lockMemory(_ m: CollabMac, _ id: String) -> Data? {
        m.share.secrets.secret(CollabCenter.lockAccount(id))
    }

    /// Decide Later: the document isn't in the session, which may have been locked, so it counts as
    /// locked. That isn't written to the file, and unlocking it here is for this window: what's
    /// remembered of the session is about the real file.
    @Test func decidingLaterLeavesTheAILockInDoubt() async throws {
        let (a, b, _, id) = try await closedSealedSession()
        try #require(b.store.setAILocalOnly(true))
        let (before, memory) = (try keptOf(a, id), lockMemory(a, id))
        try #require(memory != nil)
        try plant(a, id)
        for _ in 0..<2 {
            #expect(try a.openFile() == nil)
            #expect(a.store.passwordGone != nil)
            try #require(a.store.ai.lock.read() == true, "unlocked while the question waits")
            SessionFile.answer(.later, a.controller)
            #expect(a.store.ai.lock.read() == true && showsLocked(a))
            #expect(!a.store.model.aiLocalOnly, "not written: the session may yet say it's unlocked")
            #expect(useControl(a) && a.store.ai.lock.read() == false)
            #expect(lockMemory(a, id) == memory, "this file's unlocking was taken for the real one's")
            try a.closeFile()
            #expect(try keptOf(a, id) == before)
        }
    }

    /// Rejoin Without a Password: it joins as any other whose state was lost. It counts as locked
    /// until it has everything, and as having been in the session whatever the record on this disk
    /// says (D884). Then it has Ben's lock.
    @Test func rejoiningWithoutThePasswordTakesTheSessionsAILock() async throws {
        let (a, b, _, id) = try await closedSealedSession()
        try #require(b.store.setAILocalOnly(true))
        var record = try #require(a.center.record(id))
        record.saved.welcomed = false
        try ShareStore.encoder.encode(record).write(to: a.center.file(id, "json"), options: .atomic)
        try plant(a, id)
        #expect(try a.openFile() == nil)
        let s = try #require(SessionFile.answer(.rejoin, a.controller))
        #expect(a.store.ai.doubt == nil && a.store.ai.inSession)
        try #require(a.store.ai.lock.read() == true, "unlocked before it had caught up")
        #expect(s.wasIn, "a record on this disk was believed")
        await whenReplica(s) { s.status == .live && s.pending == nil }
        await whenLocked(a.store) { isLocked(a) }
        #expect(!canChange(a), "nobody unlocks it in the session")
    }

    enum Before: CaseIterable { case nobodyLocked, benLocked, unlockedHere }

    /// Make It a Separate Document starts locked, and says why, whatever the file's own flag says
    /// (D888): nothing here can tell whether the session is locked, and whoever replaced the file wrote
    /// the flag. Unlocking it while the question waited doesn't change that. The person can turn it off
    /// afterwards, for good. What's remembered of the session stays with the id it had, for the real file.
    @Test(arguments: Before.allCases) func aSeparateDocumentStartsLocked(_ how: Before) async throws {
        let (a, b, key, id) = try await closedSealedSession()
        if how == .benLocked { try #require(b.store.setAILocalOnly(true)) }
        let memory = lockMemory(a, id)
        try #require(memory != nil)
        let original = try a.read(key: key)
        try plant(a, id)
        #expect(try !a.readFile().aiLocalOnly)
        #expect(try a.openFile() == nil)
        if how == .unlockedHere { #expect(useControl(a) && a.store.ai.lock.read() == false) }
        SessionFile.answer(.separate, a.controller)
        let new = try #require(a.currentID)
        #expect(new != id)
        try #require(isLocked(a), "it took the lock of a file that anyone may have written")
        #expect(a.store.model.aiLockReason == "sessionUnknown")
        let why =
            "This copy couldn’t tell whether someone in its live session had turned this on, so it’s on. You can turn it off."
        #expect(note(a) == why)
        try a.closeFile()
        #expect(try a.openFile() == nil)
        #expect(isLocked(a) && note(a) == why, "in its file too")
        #expect(useControl(a) && a.store.ai.lock.read() == false)
        try a.closeFile()
        #expect(try a.openFile() == nil)
        #expect(a.store.ai.lock.read() == false, "turned off for good")
        try a.closeFile()
        #expect(lockMemory(a, id) == memory && lockMemory(a, new) == nil)
        try a.write(original, key: key)
        #expect(try a.open(key: key) != nil)
        if how == .benLocked { await whenLocked(a.store) { isLocked(a) } }
    }
}
