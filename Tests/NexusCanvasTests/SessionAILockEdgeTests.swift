import Foundation
import NexusAI
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-334, D741: what happens to the AI lock where a copy can't know what the session says
/// of it, and where one side of the session is too old to carry it.
extension CollabFileTests {
    // MARK: Versions

    /// The server is older than the app. The session doesn't go on through it, the copy counts
    /// as locked, and nothing kept for the session goes: once the server is updated the
    /// document is back in it, with what was edited meanwhile.
    @Test func anOlderServerLeavesTheSessionAsItWas() async throws {
        let (a, b) = try await unlockedSession()
        let risks = try topic(a, "Risks")
        try b.closeFile()
        relay.queue.sync { relay.version = 1 }
        let s = try #require(try b.openFile())
        await whenReplica(s) { s.status == .outdated(.relay) }
        #expect(b.session === s && s.statusText == "Update needed")
        #expect(toast(b) == CollabSession.updateText(.relay))
        #expect(b.store.ai.lock.read() == true && !b.store.model.aiLocalOnly)
        b.rename(risks, "Risks (Ben)")
        try b.closeFile()
        #expect(b.center.record(b.documentID)?.saved.outbox.count == 1)
        relay.queue.sync { relay.version = 2 }
        #expect(try b.openFile() != nil)
        await whenChanged(a.store) { a.text(risks) == "Risks (Ben)" }
        #expect(!b.store.model.aiLocalOnly)
    }

    enum TooOld: CaseIterable { case app, server }

    /// Joining when either side is too old: nothing opens, the person is told which to update,
    /// and nothing of the session is kept.
    @Test(arguments: TooOld.allCases) func joiningWithAnOldSideSaysWhichToUpdate(_ which: TooOld) async throws {
        let (a, _) = try await unlockedSession()
        // An app older than the server is one whose version the server has passed.
        relay.queue.sync { relay.version = which == .server ? 1 : 3 }
        let c = CollabMac("Cal", relay: relay)
        let s = try c.center.join(try #require(a.controller.inviteLink(canEdit: true)))
        var opened = false
        s.onReady = { _ in opened = true }
        var told: String?
        let heard = await signalled { once in
            s.onEnded = { why in
                told = why
                once.fire(true)
            }
        }
        #expect(heard && !opened)
        #expect(told == CollabSession.updateText(which == .server ? .relay : .app))
        await whenReplica(s) { c.center.sessions.isEmpty }
        #expect(c.share.secrets.secret(CollabCenter.account(s.documentID)) == nil)
    }

    /// A build from before (what it sent as `hello` is written out here) gets the line and
    /// nothing else, whether it's joining or coming back, and nobody hears of it. The server's own
    /// tests hold its relay to the same (`anOlderAppCantJoin`, `anOlderHelloIsToldToUpdate`).
    @Test(arguments: [0, 5]) func aBuildFromBeforeIsTurnedAway(since: Int) async throws {
        let (a, _) = try await unlockedSession()
        let invite = try #require(a.session).invite
        let (events, out) = AsyncStream<SocketEvent>.makeStream()
        let socket = relay.open(try #require(invite.socketURL)) { out.yield($0) }
        var it = events.makeAsyncIterator()
        #expect(await it.next() == .opened)
        let cap = try #require(invite.write)
        socket.send(#"{"cap":"\#(cap)","since":\#(since),"t":"hello","v":1}"#)
        guard case .text(let text)? = await it.next(), case .error(let code, let message)? = RelayFrame(text: text)
        else {
            Issue.record("no answer")
            return
        }
        // Version 1 stops, and forgets the session, at `unauthorized`; at a code it doesn't know it
        // shows the message and keeps what it has.
        #expect(code == (since == 0 ? "unauthorized" : "version"))
        #expect(message.contains("newer version of OpenNexus"))
        #expect(relay.room(invite.room)?.members.count == 2)
    }

    // MARK: Not knowing counts as locked

    enum Parting: CaseIterable { case ended, left }

    /// Ben is offline when Ana locks the document and ends the session, or he leaves it while
    /// offline: he never hears of the lock. His copy is locked for that, he's told, and he can
    /// unlock it, as it's his own now.
    @Test(arguments: Parting.allCases) func aCopyThatMissedTheEndIsLocked(_ how: Parting) async throws {
        let (a, b) = try await unlockedSession()
        let s = try #require(b.session)
        try await disconnect(b)
        try #require(a.store.setAILocalOnly(true))
        let line = "so its AI requests now use only on-device models. You can turn this off."
        switch how {
        case .ended:
            await a.controller.endCollab()
            var told = ""
            s.onEnded = { told = $0 }
            relay.queue.sync {
                relay.saysGone = true
                relay.offline = false
            }
            await whenReplica(s) { b.store.collab == nil }
            #expect(told.hasPrefix("This session has ended.") && told.hasSuffix(line))
        case .left:
            b.controller.leaveCollab()
            #expect(toast(b).hasSuffix(line))
        }
        #expect(isLocked(b))
        #expect(useControl(b) && b.store.ai.lock.read() == false)
    }

    /// A session that never reached the server had nobody else in it: ending it locks nothing.
    @Test func aSessionNobodyWasInLocksNothing() async throws {
        let a = CollabMac("Ana", relay: relay)
        a.open(launchPlanDocument())
        relay.offline = true
        let s = try await a.start()
        await whenReplica(s) { s.status == .reconnecting }
        #expect(a.store.ai.lock.read() == true, "in a session it can't hear")
        a.controller.leaveCollab()
        #expect(a.store.ai.lock.read() == false && !a.store.model.aiLocalOnly)
        #expect(toast(a) == "Left the live session · this copy stays as it is")
    }

    /// Something Ben's build can't read arrives: it may have been the lock.
    @Test func aBatchThatCantBeReadCountsAsALock() async throws {
        let (a, b) = try await unlockedSession()
        let (anas, bens) = (try #require(a.session), try #require(b.session))
        let unknown = try RoomSeal.seal(
            .object(["ops": .array([.array(["z", "from a later build"])])]), type: RoomSeal.opsType,
            key: anas.invite.symmetricKey)
        anas.client.send(ClientFrame.ops(id: 900, data: unknown))
        await whenReplica(bens) { bens.client.saved.missed == true }
        #expect(bens.aiLock == .unknown && b.store.ai.lock.read() == true)
        #expect(a.store.ai.lock.read() == false)
        b.controller.leaveCollab()
        #expect(isLocked(b))
    }

    /// A room from before the session carried the lock says nothing of it, so a copy in it counts
    /// as locked, as every copy did then (D680), until its host comes back and says.
    @Test func aRoomFromBeforeCountsAsLockedUntilItsHostSays() async throws {
        let s = Invite.newSecrets()
        let invite = Invite(
            server: "https://relay.example", room: relay.createRoom(read: s.read, write: s.write), key: s.key,
            read: s.read, write: s.write)
        let (replica, seed) = Replica.seed(launchPlanDocument(), id: "host01")
        let before = seed.filter { if case .set(.aiLocalOnly, _) = $0.change { false } else { true } }
        let host = RoomClient(invite: invite, replica: replica, connector: relay)
        host.send(before)
        host.start()
        let b = CollabMac("Ben", relay: relay)
        try await b.join(invite.appLink)
        let bens = try #require(b.session)
        #expect(bens.status == .live && bens.aiLock == .unknown)
        #expect(b.store.ai.lock.read() == true && !b.store.model.aiLocalOnly)
        #expect(!b.store.setAILocalOnly(true), "not his to say for a host who may have locked it")
        // The host's own copy, unlocked, back in this version.
        host.send([Op(Stamp(time: 5, count: 0, replica: "host01"), .set(.aiLocalOnly, false))])
        await whenLocked(b.store) { b.store.ai.lock.read() == false }
        #expect(bens.aiLock == .unlocked(canLock: true))
        host.leave()
    }

    /// The host's session files from before say nothing of the lock either: opening them in this
    /// version, the host's copy says what its own flag is.
    @Test(arguments: [false, true]) func theHostsCopySaysItForARoomFromBefore(locked: Bool) async throws {
        let (a, _) = try await unlockedSession()
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        try a.closeFile()
        let url = a.center.file(a.documentID, "replica")
        var o = try #require(try CanonicalJSON.parse(try Data(contentsOf: url)).objectValue)
        let ops = try #require(o["ops"].flatMap(Op.decode))
        o["ops"] = Op.encode(ops.filter { if case .set(.aiLocalOnly, _) = $0.change { false } else { true } })
        try Data(CanonicalJSON.compact(.object(o)).utf8).write(to: url)
        if locked {
            var m = try a.readFile()
            m.aiLocalOnly = true
            try CollabMac.write(m, to: try #require(a.fileURL))
        }
        relay.offline = true
        let again = try #require(try a.openFile())
        #expect(again.client.replica.aiLocalOnly == locked)
        #expect(again.client.saved.outbox.count == 1, "it goes to the others")
    }

    // MARK: A window locked by its password

    /// Ana's encrypted document is locked by its password when Ben locks it to on-device AI. The
    /// session may even end before she unlocks it. Its content is never readable as unlocked.
    @Test(arguments: [false, true]) func aLockArrivingWhileSealedIsThereAtTheUnlock(ended: Bool) async throws {
        let (a, b, key, _) = try await sealedSession()
        let s = try #require(a.session)
        let files = try a.lock()
        try #require(b.store.setAILocalOnly(true))
        await whenReplica(s) { s.client.replica.aiLocalOnly == true }
        #expect(a.store.ai.lock.read() == nil)
        if ended {
            relay.end(s.invite.room)
            await whenReplica(s) { a.store.collab == nil }
        }
        var seen: [Bool?] = []
        a.store.ai.onPublish = { seen.append($0) }
        try a.unlock(files, key: key)
        #expect(isLocked(a) && !seen.contains(false), "\(seen)")
        try a.save()
        #expect(try a.read(key: key).aiLocalOnly)
    }

    // MARK: Copies and words

    /// Vic's view-only copy has the lock in its session files, but his document, edited by an
    /// agent, doesn't: the copy kept of that edit is the locked document's, and is locked.
    @Test func aCopyKeptBesideALockedDocumentIsLocked() async throws {
        let (a, v) = try await session(canEdit: false)
        let pricing = try topic(v, "Pricing")
        try v.saveToDisk()
        try #require(a.store.setAILocalOnly(true))
        await whenLocked(v.store) { isLocked(v) }
        try #require(v.session).saveNow()
        v.crash()
        try agentEdits(v, pricing, "Pricing (agent)")
        #expect(try !v.readFile().aiLocalOnly)
        let kept = try #require(try v.openFile()?.reopened?.keptAt)
        #expect(try NexusPackage.read(from: kept).aiLocalOnly)
    }

    /// The control says what turning it on does, and why it can't be changed.
    @Test func theControlSaysWhatItDoesInASession() async throws {
        let (a, v) = try await session(canEdit: false)
        #expect(
            note(a)
                == "Turning this on turns it on for everyone in the live session. It can’t be turned off during the session."
        )
        #expect(
            note(v) == "This session is view only: only someone who can edit can turn this on")
        try #require(useControl(a))
        #expect(
            note(a)
                == "AI requests for this document use only on-device models. The others in the live session get this once this copy is connected."
        )
        await whenLocked(v.store) { isLocked(v) }
        await whenSaved(try #require(a.session)) { $0.unsentLock == nil }
        let locked =
            "AI requests for this document use only on-device models, for everyone in the live session. This can’t be turned off during the session."
        #expect(note(a) == locked && note(v) == locked)
        #expect(
            toast(v) == "This document now uses only on-device AI, for everyone in the live session")
        try await disconnect(v)
        #expect(note(v) == locked, "locked, whatever comes")
    }
}
