import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// D878: in doubt, locked. A document that is or has been in a live session counts as locked to
/// on-device AI unless this device knows it isn't, and a lock is never lost on the way. The five
/// cases are those of the security review of pull request 109 (B1 to B5), then its follow-ups.
extension CollabFileTests {
    // MARK: A lock not sent yet (B1)

    enum Way: CaseIterable { case end, leave }

    /// `m` locks the document, and its connection drops before the relay has the lock.
    func lockUnheard(_ m: CollabMac) async throws {
        relay.queue.sync { relay.losing = true }
        try #require(m.store.setAILocalOnly(true))
        try await disconnect(m)
        relay.queue.sync { relay.losing = false }
    }

    func part(_ m: CollabMac, _ how: Way) async {
        switch how {
        case .end: await m.controller.endCollab()
        case .leave: m.controller.leaveCollab()
        }
    }

    /// Someone locks the document as their connection drops, then ends the session (Ana, the
    /// host) or leaves it (Ben). The others haven't heard of the lock, so the session goes on
    /// until they have, and the person is told; then it ends as asked, on its own.
    @Test(arguments: Way.allCases) func aLockNotSentYetIsSentBeforeTheSessionEnds(_ how: Way) async throws {
        let (a, b) = try await unlockedSession()
        let (locker, other) = how == .end ? (a, b) : (b, a)
        let s = try #require(locker.session)
        try await lockUnheard(locker)
        await part(locker, how)
        try #require(locker.store.collab != nil, "the lock would be lost with the session")
        let then = how == .end ? "The session ends once it has." : "You leave the session once it has."
        #expect(toast(locker) == "Your on-device AI setting hasn’t reached the others yet. " + then)
        #expect(!other.store.model.aiLocalOnly)
        // Taken while the relay is still silent: once it answers, the session can end for the other at
        // any moment, and asking for its session then is a race with that ending.
        let others: CollabSession? = try how == .end ? #require(other.session) : nil
        relay.offline = false
        await whenLocked(other.store) { isLocked(other) }
        await whenReplica(s) { locker.store.collab == nil }
        #expect(isLocked(locker))
        if let others {
            await whenReplica(others) { other.store.collab == nil }
            #expect(isLocked(other))
        }
    }

    /// The same, with the document closed in between: opening it again sends the lock, then leaves.
    @Test func aLockNotSentYetSurvivesQuitting() async throws {
        let (a, b) = try await unlockedSession()
        try await lockUnheard(b)
        b.controller.leaveCollab()
        try #require(b.store.collab != nil, "the lock would be lost with the session")
        try b.closeFile()
        relay.offline = false
        let s = try #require(try b.openFile())
        await whenLocked(a.store) { isLocked(a) }
        await whenReplica(s) { b.store.collab == nil }
        #expect(isLocked(b) && b.center.record(b.documentID) == nil)
    }

    // MARK: A lost replica once the session is over (B2)

    enum Damage: CaseIterable { case altered, deleted }

    /// Ana's document is closed. Ben locks it, and the session goes away. Her replica is damaged or
    /// deleted, by accident or by someone with her disk, and her document is the one from before the
    /// lock. Nothing here says what the session said, so her copy is locked, and says why.
    @Test(arguments: Damage.allCases) func aLostReplicaOfASessionThatEndedLeavesALock(_ how: Damage) async throws {
        let (a, b, key, _) = try await sealedSession()
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        let room = try #require(a.session).invite.room
        try a.save()
        SessionFile.closed(documentID: a.documentID, center: a.center)
        try #require(b.store.setAILocalOnly(true))
        relay.end(room)
        relay.queue.sync { relay.saysGone = true }
        let replica = a.center.place(a.documentID, "replica", sealed: true)
        switch how {
        case .altered:
            var data = try Data(contentsOf: replica)
            data[data.count - 1] ^= 0xFF
            try data.write(to: replica, options: .atomic)
        case .deleted: try FileManager.default.removeItem(at: replica)
        }
        let s = try #require(try a.open(key: key))
        var told = ""
        s.onEnded = { told = $0 }
        #expect(a.store.ai.lock.read() == true)
        await whenReplica(s) { a.store.collab == nil }
        #expect(isLocked(a), "it read unlocked once the session was gone")
        #expect(told.hasSuffix("so its AI requests now use only on-device models. You can turn this off."))
    }

    // MARK: A session that can't be resumed (B3)

    enum Obstacle: CaseIterable { case turnedOff, recordDeleted }

    /// Ana locks while Ben's document is closed. He opens it with live co-editing turned off, or
    /// with the session's record gone: it isn't in the session, but it has been, and nothing says
    /// it's unlocked. He can unlock it himself, and that lasts until it's in the session again.
    @Test(arguments: Obstacle.allCases) func aSessionThatCantBeResumedCountsAsLocked(_ why: Obstacle) async throws {
        let (a, b) = try await unlockedSession()
        try b.closeFile()
        try #require(a.store.setAILocalOnly(true))
        let record = b.center.file(b.documentID, "json")
        switch why {
        case .turnedOff: b.prefs.set("network.collab", false)
        case .recordDeleted: try FileManager.default.removeItem(at: record)
        }
        #expect(try b.openFile() == nil)
        try #require(b.store.ai.lock.read() == true, "unlocked, though nothing says so")
        #expect(!b.store.model.aiLocalOnly, "not written: the session may yet say it's unlocked")
        #expect(showsLocked(b) && canChange(b) && toast(b) == note(b))
        #expect(note(b).hasSuffix("in case someone in it turned this on. You can turn this off."))
        #expect(useControl(b) && b.store.ai.lock.read() == false)
        try b.closeFile()
        #expect(try b.openFile() == nil)
        #expect(b.store.ai.lock.read() == false, "his to lift, once")
        try b.closeFile()
        guard why == .turnedOff else { return }
        b.prefs.set("network.collab", true)
        #expect(try b.openFile() != nil)
        await whenLocked(b.store) { isLocked(b) }
    }

    // MARK: A lock that arrives while the window is sealed (B4)

    /// Ana's encrypted document is locked by its password. Ben locks it to on-device AI and the
    /// session ends. She quits without entering the password, so her file is as it was: opened
    /// again, it's locked.
    @Test func aLockThatCameWhileSealedSurvivesQuitting() async throws {
        let (a, b, key, _) = try await sealedSession()
        let s = try #require(a.session)
        try a.save()
        _ = try a.lock()
        try #require(b.store.setAILocalOnly(true))
        await whenReplica(s) { s.client.replica.aiLocalOnly == true }
        relay.end(s.invite.room)
        await whenReplica(s) { a.store.collab == nil }
        SessionFile.closed(documentID: a.documentID, center: a.center)
        #expect(try !a.read(key: key).aiLocalOnly)
        a.relaunch()
        #expect(try a.open(key: key) == nil)
        #expect(isLocked(a))
        #expect(try leaks(a).isEmpty)
        // Written with the next save, and nothing is owed after that.
        try a.save()
        #expect(try a.read(key: key).aiLocalOnly)
    }

    // MARK: A relay that lost something (B5)

    /// Ben is offline when Ana locks. The relay is then restored from a copy from before the lock
    /// and some edits Ben has: it has less than he does. He isn't told he's up to date, and Ana's
    /// copy says it's locked again when she's back.
    @Test func aRelayThatWentBackIsntBelieved() async throws {
        let (a, b) = try await unlockedSession()
        let risks = try topic(a, "Risks")
        let (anas, bens) = (try #require(a.session), try #require(b.session))
        for i in 1...4 { a.rename(risks, "Risks \(i)") }
        await whenChanged(b.store) { b.text(risks) == "Risks 4" }
        try await disconnect(b)
        try #require(a.store.setAILocalOnly(true))
        await whenSaved(anas) { $0.outbox.isEmpty }
        let room = anas.invite.room
        relay.queue.sync {
            relay.rooms[room]?.tail.removeLast(3)
            relay.rooms[room]?.seq -= 3
        }
        relay.offline = false
        await whenReplica(bens) { bens.status == .live }
        try #require(b.store.ai.lock.read() == true, "unlocked by a relay that has less than he does")
        relay.drop(anas.client.member)
        await whenLocked(b.store) { isLocked(b) }
    }

    /// The Keychain can't be read when Ben opens his document, whether or not anything on disk says
    /// it was in a session: his copy counts as locked, and he's told.
    @Test(arguments: [false, true]) func aKeychainThatCantBeReadLeavesItInDoubt(filesGone: Bool) async throws {
        let (a, _) = try await unlockedSession()
        let secrets = FailingSecrets()
        let b = CollabMac("Cal", relay: relay, secrets: secrets)
        b.fileURL = folder("Cal").appending(path: "Launch plan.nexus")
        try await b.join(try #require(a.controller.inviteLink(canEdit: true)))
        try b.closeFile()
        if filesGone { try FileManager.default.removeItem(at: b.center.file(b.documentID, "json")) }
        b.prefs.set("network.collab", false)
        secrets.failing = true
        #expect(try b.openFile() == nil)
        #expect(b.store.ai.lock.read() == true && !b.store.model.aiLocalOnly && toast(b) == note(b))
    }

    /// A document that was never in a session isn't in doubt, and neither is one whose session
    /// ended while this copy had everything: nothing of it is left to remember.
    @Test func aSessionKnownToHaveEndedUnlockedLeavesNoDoubt() async throws {
        let (a, b) = try await unlockedSession()
        let bens = try #require(b.session)
        let account = CollabCenter.lockAccount(b.documentID)
        #expect(b.share.secrets.hasSecret(account))
        await a.controller.endCollab()
        await whenReplica(bens) { b.store.collab == nil }
        #expect(b.store.ai.lock.read() == false && !b.share.secrets.hasSecret(account))
        for m in [a, b] {
            try m.closeFile()
            #expect(try m.openFile() == nil)
            #expect(m.store.ai.lock.read() == false && !m.store.model.aiLocalOnly)
        }
    }

    /// Ana locks and ends the session at once, without waiting: Ben is locked all the same.
    @Test func aLockSetJustBeforeTheEndIsEveryones() async throws {
        let (a, b) = try await unlockedSession()
        let bens = try #require(b.session)
        try #require(a.store.setAILocalOnly(true))
        await a.controller.endCollab()
        #expect(a.store.collab == nil)
        await whenReplica(bens) { b.store.collab == nil }
        #expect(isLocked(a) && isLocked(b))
    }

    /// A copy of a session's document elsewhere becomes a document of its own. Its session can't
    /// say how the lock stands for it, so it's locked, and says why.
    @Test func aCopyThatBecomesItsOwnDocumentIsLocked() async throws {
        let (_, b) = try await unlockedSession()
        try b.closeFile()
        let original = try #require(b.fileURL)
        b.fileURL = folder("Elsewhere").appending(path: "Launch plan.nexus")
        try CollabMac.write(try NexusPackage.read(from: original), to: try #require(b.fileURL))
        let id = b.documentID
        #expect(try b.openFile() == nil)
        #expect(b.currentID != id && isLocked(b))
        #expect(b.store.model.aiLockReason == "sessionUnknown")
    }

    /// The document says why it's locked, when nobody chose that on this copy, also once it's saved
    /// and opened again; turning the lock off takes the reason with it.
    @Test func theDocumentSaysWhyItWasLocked() async throws {
        let (a, b) = try await unlockedSession()
        try #require(a.store.setAILocalOnly(true))
        await whenLocked(b.store) { isLocked(b) }
        b.controller.leaveCollab()
        try b.closeFile()
        #expect(try b.openFile() == nil)
        #expect(isLocked(b))
        #expect(note(b) == "Someone in a live session turned this on. You can turn it off for this copy.")
        #expect(a.store.model.aiLockReason == nil, "Ana's own choice")
        #expect(useControl(b) && b.store.model.aiLockReason == nil && !b.store.model.aiLocalOnly)
        try b.saveToDisk()
        #expect(try b.readFile().manifestExtra["ai"] == nil)
    }

    // MARK: Been in the session (D884)

    enum Ending: CaseIterable { case left, ended }

    /// Ben joined today. The relay is restored from an earlier copy, so his client starts over, and
    /// before it's welcomed again he leaves, or the session is gone. He was in it, whatever the
    /// relay's numbers say now: his copy is locked, and he's told.
    @Test(arguments: Ending.allCases) func aRollbackDoesntForgetSomeoneWasInTheSession(_ how: Ending) async throws {
        let (a, b) = try await unlockedSession()
        let risks = try topic(a, "Risks")
        let bens = try #require(b.session)
        let room = bens.invite.room
        for i in 1...3 { a.rename(risks, "Risks \(i)") }
        await whenChanged(b.store) { b.text(risks) == "Risks 3" }
        try await disconnect(b)
        relay.queue.sync {
            relay.rooms[room]?.tail.removeLast(2)
            relay.rooms[room]?.seq -= 2
        }
        relay.offline = false
        await whenSaved(bens) { $0.wentBack == true }
        relay.offline = true
        #expect(b.store.ai.lock.read() == true)
        var told = ""
        switch how {
        case .left:
            b.controller.leaveCollab()
            told = toast(b)
        case .ended:
            bens.onEnded = { told = $0 }
            relay.end(room)
            relay.queue.sync {
                relay.saysGone = true
                relay.offline = false
            }
            await whenReplica(bens) { b.store.collab == nil }
        }
        #expect(b.store.collab == nil && isLocked(b), "it read unlocked, as if he had never been there")
        #expect(told.hasSuffix("so its AI requests now use only on-device models. You can turn this off."))
    }

    /// Ana started the session today, and her lock hasn't reached the relay. The relay then has a gap
    /// for her, so her client starts over, and before it's welcomed again she ends the session (and
    /// quits, or not). The lock is kept and sent, and then the session ends.
    @Test(arguments: [false, true]) func aGapDoesntThrowAwayAnUnsentLock(quits: Bool) async throws {
        let (a, b) = try await unlockedSession()
        let risks = try topic(a, "Risks")
        let (anas, bens) = (try #require(a.session), try #require(b.session))
        let room = anas.invite.room
        try await lockUnheard(a)
        for i in 1...2 { b.rename(risks, "Risks \(i)") }
        await whenSaved(bens) { $0.outbox.isEmpty }
        relay.queue.sync { _ = relay.rooms[room]!.tail.remove(at: relay.rooms[room]!.tail.count - 2) }
        relay.offline = false
        await whenSaved(anas) { $0.lastSeq == 0 }
        relay.offline = true
        await a.controller.endCollab()
        try #require(a.store.collab != nil, "the lock would be lost with the session")
        #expect(!b.store.model.aiLocalOnly)
        var last = anas
        if quits { try a.closeFile() }
        relay.offline = false
        if quits { last = try #require(try a.openFile()) }
        await whenLocked(b.store) { isLocked(b) }
        await whenReplica(last) { a.store.collab == nil }
        #expect(isLocked(a))
    }

    /// Ana's window was sealed when Ben's lock came and the session ended. She enters the password,
    /// and the app stops before her document is saved: opened again, it's still locked. What was
    /// remembered goes once the file has the lock.
    @Test func aLockThatCameWhileSealedIsRememberedUntilItsSaved() async throws {
        let (a, b, key, _) = try await sealedSession()
        let s = try #require(a.session)
        try a.save()
        let files = try a.lock()
        try #require(b.store.setAILocalOnly(true))
        await whenReplica(s) { s.client.replica.aiLocalOnly == true }
        relay.end(s.invite.room)
        await whenReplica(s) { a.store.collab == nil }
        #expect(try a.unlock(files, key: key) == nil)
        #expect(isLocked(a))
        #expect(try !a.read(key: key).aiLocalOnly, "not saved yet")
        a.relaunch()
        #expect(try a.open(key: key) == nil)
        try #require(isLocked(a), "forgotten before the file had it")
        try a.save()
        #expect(try a.read(key: key).aiLocalOnly)
        #expect(a.share.secrets.secret("collab-lock:\(a.documentID)") == nil)
    }

    /// Ben's lock hadn't been sent when he closed his document. He opens it with live co-editing off,
    /// turns that on, and starts a new session: the old one still has his lock, so it isn't written
    /// over, and he's told. Opened again, the document sends it.
    @Test func aNewSessionDoesntThrowAwayAnOldOnesUnsentLock() async throws {
        let (a, b) = try await unlockedSession()
        try await lockUnheard(b)
        try b.closeFile()
        b.prefs.set("network.collab", false)
        #expect(try b.openFile() == nil)
        b.prefs.set("network.collab", true)
        let server = try #require(b.center.servers.first)
        var why = ""
        do {
            _ = try await b.center.start(store: b.store, documentID: b.documentID, server: server)
        } catch { why = "\(error)" }
        try #require(b.center.record(b.documentID)?.saved.unsentLock != nil, "the old session was written over")
        #expect(
            why
                == "This document is still in an earlier live session, which hasn’t had its on-device AI setting yet. Close the document and open it again to send it."
        )
        #expect(b.store.collab == nil)
        try b.closeFile()
        relay.offline = false
        #expect(try b.openFile() != nil)
        await whenLocked(a.store) { isLocked(a) }
    }

    // MARK: Follow-ups

    /// When the session is over, the document is saved, and only then do the session's files go.
    /// What's owed to the document is remembered until it's written.
    @Test func theDocumentIsSavedBeforeItsSessionIsForgotten() async throws {
        let (a, b) = try await unlockedSession()
        let id = b.documentID
        let account = CollabCenter.lockAccount(id)
        try #require(a.store.setAILocalOnly(true))
        await whenLocked(b.store) { isLocked(b) }
        try #require(b.session).saveNow()
        var steps: [String] = []
        var finish: (@MainActor (Bool) -> Void)?
        b.store.onSaveNow = { done in
            steps.append(b.center.record(id) == nil ? "files gone" : "asked to save, files there")
            finish = done
        }
        b.controller.leaveCollab()
        #expect(steps == ["asked to save, files there"] && b.store.collab == nil)
        #expect(b.share.secrets.secret(account) == Data("owed".utf8))
        try b.saveToDisk()
        #expect(!b.share.secrets.hasSecret(account), "the file says it now")
        #expect(b.center.record(id) != nil)
        finish?(true)
        #expect(b.center.record(id) == nil)
    }

    /// A canvas saved as a document while it isn't known whether the session is locked.
    @Test func aCanvasSavedInDoubtIsLocked() async throws {
        let (_, b) = try await unlockedSession()
        try await disconnect(b)
        var saved: DocumentModel?
        b.controller.onSaveDocument = { doc, _ in saved = doc }
        b.controller.saveCanvasAsDocument()
        #expect(saved?.aiLocalOnly == true)
        relay.offline = false
    }

    /// The Mac's document closes its AI before its session, as the iPad's does, so a lock that
    /// isn't known never reads as the file's flag in between.
    @Test func aClosingDocumentClosesItsAIFirst() throws {
        let source = try String(
            contentsOf: NetworkPrivacyTests.repo.appending(path: "App/OpenNexus/NexusDocument.swift"), encoding: .utf8)
        let close = try #require(source.range(of: "override func close()"))
        let ai = try #require(source.range(of: "store.ai.close()", range: close.upperBound..<source.endIndex))
        let session = try #require(source.range(of: "suspendSession()", range: close.upperBound..<source.endIndex))
        #expect(ai.lowerBound < session.lowerBound)
    }
}
