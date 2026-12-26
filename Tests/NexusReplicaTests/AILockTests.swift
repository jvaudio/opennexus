import Foundation
import NexusCore
import NexusFormat
import Testing

@testable import NexusReplica

/// OPN-334, D741: the document's AI lock as an entry in the replica.
@Suite struct AILockTests {
    func stamp(_ time: Int64, _ replica: String = "host01") -> Stamp { Stamp(time: time, count: 0, replica: replica) }

    func document(locked: Bool) -> DocumentModel {
        var d = sampleDocument()
        d.aiLocalOnly = locked
        return d
    }

    func joined(_ ops: [Op]) -> Replica {
        var r = Replica(id: "join01")
        _ = r.receive(ops)
        return r
    }

    /// The first batch says whether the document is locked, so nobody has its content without
    /// that; a room from before the session carried it says nothing.
    @Test func theFirstBatchSaysIt() {
        for locked in [false, true] {
            let (r, seed) = Replica.seed(document(locked: locked), id: "host01")
            #expect(r.aiLocalOnly == locked && joined(seed).aiLocalOnly == locked)
            let before = seed.filter { if case .set(.aiLocalOnly, _) = $0.change { false } else { true } }
            #expect(before.count == seed.count - 1 && joined(before).aiLocalOnly == nil)
        }
    }

    /// A lock wins whatever the stamps and whatever order the ops come in: neither a later
    /// "not locked" nor one that was made before and arrives late takes it off.
    @Test func aLockWinsInAnyOrder() {
        let ops = [
            Op(stamp(10), .set(.aiLocalOnly, false)), Op(stamp(20, "peer1a"), .set(.aiLocalOnly, true)),
            Op(stamp(15, "peer2a"), .set(.aiLocalOnly, true)), Op(stamp(30, "peer3a"), .set(.aiLocalOnly, false)),
        ]
        for a in 0..<4 {
            for b in 0..<4 where b != a {
                for c in 0..<4 where c != a && c != b {
                    let order = [a, b, c, 6 - a - b - c]
                    var r = Replica(id: "join01")
                    for i in order { _ = r.receive([ops[i]]) }
                    #expect(r.aiLocalOnly == true, "\(order)")
                    #expect(r.snapshot() == [ops[1]], "every replica keeps the same op: \(order)")
                }
            }
        }
    }

    /// OPN-548: an app from before canvases had the lock in their files takes that key for one it doesn't know, and
    /// brings it into a session with the canvas. It says nothing there of the document, whose lock is the session's.
    @Test func aCanvassKeyFromAnOlderAppLocksNothing() throws {
        let (_, seed) = Replica.seed(document(locked: false), id: "host01")
        let canvas = try #require(document(locked: false).canvasOrder.first)
        let late = Op(stamp(4_000_000_000_000), .set(.canvas(canvas, "ai"), ["localOnly": true]))
        var r = joined(seed)
        _ = r.receive([late])
        #expect(r.aiLocalOnly == false && r.doc.canvases == joined(seed).doc.canvases)
        let files = NexusPackage.files(for: r.doc)
        #expect(try !NexusPackage.read(files: files).aiLocalOnly)
    }

    /// Anything but a plain `false` locks, as in the document's file (D683): a removal, a number,
    /// a text.
    @Test func onlyAPlainFalseIsUnlocked() {
        #expect(joined([Op(stamp(1), .set(.aiLocalOnly, false))]).aiLocalOnly == false)
        for v: JSONValue? in [nil, .null, true, 0, "false", .object([:])] {
            #expect(joined([Op(stamp(1), .set(.aiLocalOnly, v))]).aiLocalOnly == true, "\(String(describing: v))")
        }
    }

    /// Setting it: once, never back, and outside undo.
    @Test func settingItIsOneOpAndNothingTakesItBack() throws {
        var (r, _) = Replica.seed(document(locked: false), id: "host01")
        #expect(r.setAILocalOnly(false).isEmpty)
        #expect(r.setAILocalOnly(true).count == 1 && r.aiLocalOnly == true)
        #expect(r.setAILocalOnly(true).isEmpty && r.setAILocalOnly(false).isEmpty)
        #expect(!r.canUndo && r.undo() == nil && r.aiLocalOnly == true)
        var e = CanvasEditor(try #require(r.doc.canvases["c1"]))
        e.setText(e.canvas.root, "Renamed")
        r.record(e.patch(actionName: "Rename"))
        _ = r.undo()
        #expect(r.aiLocalOnly == true)
    }

    /// The app hears of the entry changing, once, even when it comes alone.
    @Test func aChangeOfTheEntryIsAChange() {
        let (host, seed) = Replica.seed(document(locked: false), id: "host01")
        var r = joined(seed)
        var h = host
        let ops = h.setAILocalOnly(true)
        let first = r.receive(ops)
        #expect(first.aiLock && !first.isEmpty && first.patches.isEmpty)
        #expect(r.receive(ops).isEmpty)
    }

    /// It's in a snapshot (what the relay keeps in place of the batches) and in the session's
    /// file on disk.
    @Test func aSnapshotAndTheSessionsFileKeepIt() throws {
        for locked in [false, true] {
            let (r, _) = Replica.seed(document(locked: locked), id: "host01")
            #expect(joined(r.snapshot()).aiLocalOnly == locked)
            #expect(try Replica(decoding: r.encoded()).aiLocalOnly == locked)
        }
    }
}

/// The client's side of the lock and of the protocol's version, against frames the test makes.
extension ProtocolVersionTests {
    func batch(_ ops: [Op], seq: Int) throws -> RelayFrame.Sequenced {
        let data = try RoomSeal.sealOps(ops, replica: "peer1a", seq: 1, key: invite.symmetricKey)
        return .init(seq: seq, member: "m1", data: data)
    }

    func welcome(_ ops: [RelayFrame.Sequenced] = [], version: Int = RoomProtocol.version) -> SocketEvent {
        .text(
            RelayFrame.welcome(
                .init(
                    role: .edit, member: "m2", members: [], snapshot: nil, ops: ops, seq: ops.last?.seq ?? 0,
                    version: version)
            ).text)
    }

    func joiner() -> RoomClient {
        let c = RoomClient(invite: invite, replica: Replica(id: "join01"), connector: relay)
        c.start()
        c.handle(.opened)
        return c
    }

    @Test func eachSideSaysWhichIsTooOld() {
        let host = host()
        host.handle(welcome(version: 1))
        #expect(host.status == .outdated(.relay) && !host.isCurrent && host.role == nil)
        let c = joiner()
        c.handle(.text(RelayFrame.error(code: "version", message: "Update").text))
        #expect(c.status == .outdated(.app))
        // It isn't taken for a dropped connection.
        c.handle(.closed(nil))
        #expect(c.status == .outdated(.app) && c.retryTask == nil)
        // A later relay may still serve this version: it's the one that decides.
        let d = joiner()
        d.handle(welcome(version: 3))
        #expect(d.status == .live)
    }

    /// A build of version 1 opens batches and snapshots by their old types only, so a relay that
    /// let one in would give it nothing. This version reads both: rooms from before go on.
    @Test func batchesOfAnOlderBuildAreReadAndNewOnesAreOfTheirOwnType() throws {
        let key = invite.symmetricKey
        let ops = [Op(Stamp(time: 1, count: 0, replica: "peer1a"), .set(.canvas("c1", "title"), "Plan"))]
        let old = try RoomSeal.seal(
            .object(["ops": Op.encode(ops)]), type: "application/vnd.opennexus.ops+json", key: key)
        #expect(try RoomSeal.openOps(old, key: key) == ops)
        let oldSnapshot = try RoomSeal.seal(
            .object(["ops": Op.encode(ops)]), type: "application/vnd.opennexus.snapshot+json", key: key)
        #expect(try RoomSeal.openSnapshot(oldSnapshot, key: key) == ops)
        for new in [
            try RoomSeal.sealOps(ops, replica: "peer1a", seq: 1, key: key), try RoomSeal.sealSnapshot(ops, key: key),
        ] {
            let type = try Sealed.header(of: new).type
            #expect(type.contains(".v2+json"), "\(type)")
        }
        #expect(throws: Sealed.SealError.damaged) { try RoomSeal.openOps(oldSnapshot, key: key) }
    }

    /// Whether this copy has all the room has: from the welcome until the connection drops.
    @Test func whatTheClientHasIsCurrentWhileConnected() throws {
        let c = joiner()
        #expect(!c.isCurrent)
        c.handle(welcome())
        #expect(c.isCurrent)
        c.handle(.closed(nil))
        #expect(!c.isCurrent)
        c.leave()
        #expect(!c.isCurrent, "it left without hearing what came since")
        let d = joiner()
        d.handle(welcome())
        d.handle(.text(RelayFrame.ended.text))
        #expect(d.isCurrent, "it heard everything up to the end")
    }

    /// A batch this build can't read may have held the lock: that's kept, across a restart too,
    /// and this copy's snapshot doesn't replace the batches on the relay.
    @Test func aBatchThatCantBeReadIsRemembered() throws {
        let c = joiner()
        c.handle(welcome())
        var heard = 0
        c.onEvent = { if case .knowing = $0 { heard += 1 } }
        let unknown = try RoomSeal.seal(
            .object(["ops": .array([.array(["z", "from a later build"])])]), type: RoomSeal.opsType,
            key: invite.symmetricKey)
        for seq in 1...2 { c.handle(.text(RelayFrame.ops(.init(seq: seq, member: "m1", data: unknown)).text)) }
        #expect(c.saved.missed == true && heard == 1)
        let kept = try JSONDecoder().decode(RoomClient.Saved.self, from: try JSONEncoder().encode(c.saved))
        #expect(kept.missed == true)
        let sent = relay.sent.count
        c.handle(.text(RelayFrame.snapshot.text))
        #expect(relay.sent.count == sent, "no snapshot from it")
        // Records from before say nothing of it, and are read.
        let before = try JSONDecoder().decode(
            RoomClient.Saved.self, from: Data(#"{"lastSeq":4,"nextBatch":2,"outbox":[]}"#.utf8))
        #expect(before.missed == nil && before.lastSeq == 4)
    }

    /// A lock set offline waits like any edit, and goes once there's a connection.
    @Test func aLockSetOfflineWaits() throws {
        let c = joiner()
        c.handle(welcome([try batch(Replica.seed(sampleDocument(), id: "host01").1, seq: 1)]))
        c.handle(.closed(nil))
        c.setAILocalOnly(true)
        #expect(c.saved.outbox.count == 1)
        #expect(c.saved.unsentLock == 1)
        c.connect()
        c.handle(.opened)
        c.handle(try hello([], seq: 1))
        guard case .ops(_, let data)? = relay.sent.last.flatMap(ClientFrame.init(text:)) else {
            Issue.record("nothing sent")
            return
        }
        guard case .set(.aiLocalOnly, true)? = try RoomSeal.openOps(data, key: invite.symmetricKey).first?.change else {
            Issue.record("not the lock")
            return
        }
    }

    // MARK: What a relay left out (D878)

    func edit(_ n: Int, seq: Int) throws -> RelayFrame.Sequenced {
        let op = Op(Stamp(time: Int64(n), count: 0, replica: "peer1a"), .set(.canvas("c1", "title"), "Plan"))
        let data = try RoomSeal.sealOps([op], replica: "peer1a", seq: n, key: invite.symmetricKey)
        return .init(seq: seq, member: "m1", data: data)
    }

    /// A relay that leaves a batch out and numbers the rest again: the batches' own numbers, inside
    /// the seal, show it, until the one left out arrives.
    @Test func aBatchLeftOutShowsByItsMakersNumber() throws {
        let c = joiner()
        c.handle(welcome([try edit(1, seq: 1)]))
        #expect(c.knowsAll)
        var heard = 0
        c.onEvent = { if case .knowing = $0 { heard += 1 } }
        c.handle(.text(RelayFrame.ops(try edit(3, seq: 2)).text))
        #expect(!c.knowsAll && c.isCurrent && heard == 1)
        let sent = relay.sent.count
        c.handle(.text(RelayFrame.snapshot.text))
        #expect(relay.sent.count == sent, "no snapshot that lacks it")
        c.handle(.text(RelayFrame.ops(try edit(2, seq: 3)).text))
        #expect(c.knowsAll && heard == 2)
        // One sent again is no gap; and someone's first batch has to be their first.
        c.handle(.text(RelayFrame.ops(try edit(3, seq: 4)).text))
        #expect(c.knowsAll)
        let late = joiner()
        late.handle(welcome([try edit(2, seq: 1)]))
        #expect(late.status == .live && !late.knowsAll)
    }

    /// A snapshot says which batches of each participant it holds, so the count goes on after it.
    /// One from before that says nothing, and the count starts with what follows.
    @Test func aSnapshotSaysWhichBatchesItHolds() throws {
        let c = joiner()
        c.handle(welcome([try edit(1, seq: 1), try edit(2, seq: 2)]))
        c.handle(.text(RelayFrame.snapshot.text))
        guard case .snapshot(2, let whole)? = relay.sent.last.flatMap(ClientFrame.init(text:)) else {
            Issue.record("no snapshot")
            return
        }
        #expect(try RoomSeal.openWhole(whole, key: invite.symmetricKey).through == ["peer1a": 2, "join01": 0])
        let old = try RoomSeal.sealSnapshot(c.replica.snapshot(), key: invite.symmetricKey)
        for (data, next, known) in [(whole, 3, true), (whole, 4, false), (old, 4, true)] {
            let d = joiner()
            d.handle(
                .text(
                    RelayFrame.welcome(
                        .init(
                            role: .edit, member: "m3", members: [], snapshot: (2, data),
                            ops: [try edit(next, seq: 3)], seq: 3)
                    ).text))
            #expect(d.status == .live && d.knowsAll == known, "\(next)")
        }
    }

    /// A relay with less than it had: everything is asked for again, whether it's locked stays
    /// unknown, also after a restart, and a copy that has the lock says it again.
    @Test func aRelayThatWentBackIsAskedAgainAndToldOfTheLock() throws {
        let c = joiner()
        let locked = try batch(Replica.seed(document(locked: true), id: "host01").1, seq: 1)
        c.handle(welcome([locked, try edit(2, seq: 2)]))
        #expect(c.knowsAll && c.saved.outbox.isEmpty, "it was just told")
        c.handle(.closed(nil))
        c.connect()
        c.handle(.opened)
        c.handle(welcome([]))
        #expect(c.status == .reconnecting && c.saved.lastSeq == 0)
        c.connect()
        c.handle(.opened)
        c.handle(welcome([]))
        #expect(c.status == .live && !c.knowsAll && c.saved.wentBack == true)
        guard case .ops(_, let data)? = relay.sent.last.flatMap(ClientFrame.init(text:)) else {
            Issue.record("nothing sent")
            return
        }
        #expect(try RoomSeal.openOps(data, key: invite.symmetricKey).contains(where: RoomClient.locks))
        #expect(c.saved.unsentLock == nil, "not one of its own to wait for")
        let kept = try JSONDecoder().decode(RoomClient.Saved.self, from: try JSONEncoder().encode(c.saved))
        #expect(kept == c.saved)
    }

    /// Having been let in is noted once, at the first welcome, even one with something missing, and
    /// stays, whatever the relay's numbers do (D884). A record from before says nothing.
    @Test func beingLetInIsNotedAndStays() throws {
        let c = joiner()
        #expect(c.saved.welcomed == false)
        var told = 0
        c.onEvent = { if case .welcomed = $0 { told += 1 } }
        c.handle(welcome([try edit(1, seq: 1), try edit(3, seq: 3)]))
        #expect(c.saved.welcomed == true && c.saved.lastSeq == 0 && c.status == .reconnecting)
        c.connect()
        c.handle(.opened)
        c.handle(welcome([try edit(1, seq: 1), try edit(2, seq: 2)]))
        c.handle(.closed(nil))
        c.connect()
        c.handle(.opened)
        c.handle(welcome())
        #expect(c.saved.wentBack == true && c.saved.lastSeq == 0 && c.saved.welcomed == true && told == 1)
        let refused = joiner()
        refused.handle(welcome(version: 1))
        #expect(refused.saved.welcomed == false)
        let before = Data(#"{"lastSeq":4,"nextBatch":2,"outbox":[]}"#.utf8)
        #expect(try JSONDecoder().decode(RoomClient.Saved.self, from: before).welcomed == nil)
    }

    /// Asked again, the relay still leaves a gap: the session goes on, and it stays unknown.
    @Test func aGapThatStaysIsRemembered() throws {
        let c = joiner()
        c.handle(welcome([try edit(1, seq: 1), try edit(3, seq: 3)]))
        #expect(c.status == .reconnecting && c.saved.missed == nil)
        c.connect()
        c.handle(.opened)
        c.handle(welcome([try edit(1, seq: 1), try edit(3, seq: 3)]))
        #expect(c.status == .live && !c.knowsAll && c.saved.missed == true && c.saved.lastSeq == 3)
        // A frame of a kind it doesn't know is a later relay's, not a gap.
        let d = joiner()
        d.handle(welcome())
        d.handle(.text(#"{"t":"weather"}"#))
        #expect(d.knowsAll)
    }

    func document(locked: Bool) -> DocumentModel {
        var d = sampleDocument()
        d.aiLocalOnly = locked
        return d
    }
}
