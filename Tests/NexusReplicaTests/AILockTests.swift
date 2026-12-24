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
        c.onEvent = { if case .missed = $0 { heard += 1 } }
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
        c.connect()
        c.handle(.opened)
        c.handle(welcome())
        guard case .ops(_, let data)? = relay.sent.last.flatMap(ClientFrame.init(text:)) else {
            Issue.record("nothing sent")
            return
        }
        guard case .set(.aiLocalOnly, true)? = try RoomSeal.openOps(data, key: invite.symmetricKey).first?.change else {
            Issue.record("not the lock")
            return
        }
    }
}
