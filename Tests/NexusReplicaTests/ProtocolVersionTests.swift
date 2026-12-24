import Foundation
import NexusCore
import NexusFormat
import Testing

@testable import NexusReplica

/// A connection whose other side is the test: what the client sends is kept, and the test hands
/// it frames itself (`RoomClient.handle`), so nothing here waits.
final class ScriptedRelay: RoomConnector, RoomSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var isClosed = false
    var sent: [String] { lock.withLock { texts } }
    var closed: Bool { lock.withLock { isClosed } }
    func open(_ url: URL, events: @escaping @Sendable (SocketEvent) -> Void) -> any RoomSocket { self }
    func send(_ text: String) { lock.withLock { texts.append(text) } }
    func close() { lock.withLock { isClosed = true } }
}

/// OPN-334, D741: the session's protocol is version 2 since it carries the document's AI lock.
@MainActor
@Suite struct ProtocolVersionTests {
    let relay = ScriptedRelay()
    let invite = Invite(
        server: "https://relay.test", room: Sealed.randomBytes(16).base64URL(), key: Sealed.randomBytes(32),
        read: Invite.secret(), write: Invite.secret())

    /// A host with its document's first batch waiting, connected as far as `hello`.
    func host(_ doc: DocumentModel = sampleDocument()) -> RoomClient {
        let (r, seed) = Replica.seed(doc, id: "host01")
        let c = RoomClient(invite: invite, replica: r, connector: relay)
        c.start()
        c.send(seed)
        c.handle(.opened)
        return c
    }

    @Test func helloSaysVersionTwo() throws {
        _ = host()
        let hello = try CanonicalJSON.parse(Data(try #require(relay.sent.first).utf8))
        #expect(hello["t"] == "hello" && hello["v"] == .number(2))
    }

    /// A relay of version 1 (its welcome says no version) would let an older build in, which
    /// would keep an unlocked copy: nothing is sent to it, the document's first batch included.
    @Test func anOlderRelayGetsNothing() {
        let c = host()
        c.handle(.text(#"{"members":[],"member":"m1","ops":[],"role":"edit","seq":0,"t":"welcome"}"#))
        #expect(c.status != .live)
        #expect(relay.sent.count == 1, "only the hello")
        #expect(relay.closed)
        #expect(c.saved.outbox.count == 1, "what waits is kept")
    }

    /// The lock's entry as it's sent: `["s", stamp, "d", "aiLocalOnly", [true]]`.
    @Test func theLocksEntryIsAnOp() throws {
        let json: JSONValue = .array([
            "s", .string(Stamp(time: 5, count: 0, replica: "host01").code), "d", "aiLocalOnly", .array([.bool(true)]),
        ])
        let op = try #require(Op(json: json), "a build that can't read the entry can't read its batch")
        #expect(op.json == json)
    }

    // MARK: What a relay may have lost (D878, the review's B5)

    /// `welcome` as the relay sends it, with `seqs` as the batches after what the client has.
    func hello(_ seqs: [Int], seq: Int) throws -> SocketEvent {
        let ops = try seqs.map { n in
            RelayFrame.Sequenced(
                seq: n, member: "m1",
                data: try RoomSeal.sealOps(
                    [Op(Stamp(time: Int64(n), count: 0, replica: "peer1a"), .set(.canvas("c1", "title"), "Plan"))],
                    replica: "peer1a", seq: n, key: invite.symmetricKey))
        }
        return .text(
            RelayFrame.welcome(.init(role: .edit, member: "m2", members: [], snapshot: nil, ops: ops, seq: seq)).text)
    }

    func upToDate() throws -> RoomClient {
        let c = RoomClient(invite: invite, replica: Replica(id: "join01"), connector: relay)
        c.start()
        c.handle(.opened)
        c.handle(try hello([1, 2, 3], seq: 3))
        #expect(c.isCurrent && c.saved.lastSeq == 3)
        return c
    }

    enum Loss: CaseIterable { case wentBack, gap, gapInWelcome, unreadable, unreadableInWelcome, refused }

    /// Each leaves the client not up to date, at once.
    @Test(arguments: Loss.allCases) func aRelayThatLostSomethingIsntUpToDate(_ loss: Loss) throws {
        let c = try upToDate()
        switch loss {
        case .wentBack:
            c.handle(.closed(nil))
            c.handle(try hello([], seq: 2))
        case .gap:
            let data = try RoomSeal.sealOps([], replica: "peer1a", seq: 5, key: invite.symmetricKey)
            c.handle(.text(RelayFrame.ops(.init(seq: 5, member: "m1", data: data)).text))
        case .gapInWelcome:
            c.handle(.closed(nil))
            c.handle(try hello([5], seq: 5))
        case .unreadable: c.handle(.text(#"{"t":"ops","seq":4,"member":"m1","data":7}"#))
        case .unreadableInWelcome:
            c.handle(.closed(nil))
            c.handle(
                .text(
                    #"{"t":"welcome","v":2,"role":"edit","member":"m2","members":[],"seq":4,"ops":[{"seq":4,"member":"m1"}]}"#
                ))
        case .refused: c.handle(.text(RelayFrame.error(code: "version", message: "Update").text))
        }
        #expect(!c.isCurrent)
    }
}
