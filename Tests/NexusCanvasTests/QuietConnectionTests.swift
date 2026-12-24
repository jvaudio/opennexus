import Foundation
import Network
import Testing

@testable import NexusCanvas
@testable import NexusFormat
@testable import NexusNet
@testable import NexusReplica

/// OPN-374: a session whose connection was dropped without a close stops reading as live. The
/// socket is the app's own (`NetSocket`), against a WebSocket server on this Mac that answers
/// pings or doesn't. No test waits for time to pass: each ends the heartbeat's waits itself.
@MainActor
@Suite struct QuietConnectionTests {
    /// A server that answers every message with `reply` of it, on a port of its own.
    final class Server: @unchecked Sendable {
        private let listener: NWListener
        private let queue = DispatchQueue(label: "quiet-server")
        private var connections: [NWConnection] = []
        private let (pings, pinged) = AsyncStream<Void>.makeStream()

        init(answersPings: Bool, reply: @escaping @Sendable (String) -> String) throws {
            let socket = NWProtocolWebSocket.Options()
            socket.autoReplyPing = answersPings
            let p = NWParameters.tcp
            p.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
            p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: p)
            listener.newConnectionHandler = { [weak self] c in
                guard let self else { return }
                self.connections.append(c)
                c.start(queue: self.queue)
                self.receive(c, reply)
            }
        }

        /// Starts listening; the address to open.
        func start() async throws -> URL {
            let port = await withCheckedContinuation { (c: CheckedContinuation<UInt16?, Never>) in
                listener.stateUpdateHandler = { [listener] state in
                    switch state {
                    case .ready:
                        listener.stateUpdateHandler = nil
                        c.resume(returning: listener.port?.rawValue)
                    case .failed, .cancelled:
                        listener.stateUpdateHandler = nil
                        c.resume(returning: nil)
                    default: break
                    }
                }
                listener.start(queue: queue)
            }
            let ready = try #require(port, "the server didn't start")
            return try #require(URL(string: "http://127.0.0.1:\(ready)"))
        }

        private func receive(_ c: NWConnection, _ reply: @escaping @Sendable (String) -> String) {
            c.receiveMessage { [weak self] data, context, _, error in
                guard let self, error == nil else { return }
                let metadata =
                    context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                    as? NWProtocolWebSocket.Metadata
                switch metadata?.opcode {
                case .text?: self.send(reply(String(decoding: data ?? Data(), as: UTF8.self)), on: c)
                case .ping?: self.pinged.yield()
                case .close?: return
                default: break
                }
                self.receive(c, reply)
            }
        }

        private func send(_ text: String, on c: NWConnection) {
            let context = NWConnection.ContentContext(
                identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            c.send(content: Data(text.utf8), contentContext: context, completion: .idempotent)
        }

        /// Sends to everyone connected.
        func say(_ text: String) { queue.async { [self] in for c in connections { send(text, on: c) } } }

        /// A ping has arrived that nothing will answer.
        func wasPinged() async { for await _ in pings { return } }

        func stop() {
            listener.cancel()
            queue.async { [self] in for c in connections { c.cancel() } }
        }
    }

    /// The heartbeat's waits: each is reported as it starts, and lasts until the test ends it or
    /// the heartbeat gives it up.
    final class Waits: @unchecked Sendable {
        struct Wait: Sendable {
            var length: Duration
            var end: @Sendable () -> Void
        }

        private let (started, start) = AsyncStream<Wait>.makeStream()

        func sleep(_ length: Duration) async throws {
            let (over, end) = AsyncStream<Void>.makeStream()
            start.yield(Wait(length: length) { end.finish() })
            for await _ in over {}
            try Task.checkCancellation()
        }

        func next() async throws -> Wait {
            for await w in started { return w }
            throw CancellationError()
        }

        var heartbeat: Heartbeat {
            var h = Heartbeat()
            h.sleep = { [self] in try await sleep($0) }
            return h
        }
    }

    /// The app's connector, with the heartbeat's waits in the test's hands.
    struct Connector: RoomConnector {
        var heartbeat: Heartbeat

        final class Socket: RoomSocket {
            let socket: NetSocket
            init(_ s: NetSocket) { socket = s }
            func send(_ text: String) { socket.send(text) }
            func close() { socket.close() }
        }

        func open(_ url: URL, events: @escaping @Sendable (SocketEvent) -> Void) -> any RoomSocket {
            let s = NetSocket(
                url: url, allowed: [url.host() ?? ""], purpose: "Live session", heartbeat: heartbeat
            ) { e in
                switch e {
                case .opened: events(.opened)
                case .text(let t): events(.text(t))
                case .closed(let why, _): events(.closed(why))
                }
            }
            s.open()
            return Socket(s)
        }
    }

    /// The relay's welcome, whatever is said to it.
    static let welcome: @Sendable (String) -> String = { _ in
        RelayFrame.welcome(.init(role: .edit, member: "m1", members: [], snapshot: nil, ops: [], seq: 0)).text
    }

    /// A participant connected to `server`, live, and each status it has from then on.
    func live(_ server: Server, _ waits: Waits) async throws -> (RoomClient, AsyncStream<RoomClient.Status>) {
        let s = Invite.newSecrets()
        let invite = Invite(
            server: try await server.start().absoluteString, room: Sealed.randomBytes(16).base64URL(), key: s.key,
            read: s.read, write: s.write)
        let (statuses, status) = AsyncStream<RoomClient.Status>.makeStream()
        let client = RoomClient(
            invite: invite, replica: Replica(id: "ipad01"), connector: Connector(heartbeat: waits.heartbeat),
            // No second try within a test: these are about noticing.
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        client.onEvent = { if case .status(let s) = $0 { status.yield(s) } }
        client.start()
        #expect(await first(statuses) == .live)
        return (client, statuses)
    }

    func first(_ statuses: AsyncStream<RoomClient.Status>) async -> RoomClient.Status? {
        for await s in statuses { return s }
        return nil
    }

    @Test func aConnectionThatStopsAnsweringIsOffline() async throws {
        let server = try Server(answersPings: false, reply: Self.welcome)
        defer { server.stop() }
        let waits = Waits()
        let (client, statuses) = try await live(server, waits)
        let quiet = try await waits.next()
        #expect(quiet.length == .seconds(15))
        quiet.end()
        let answer = try await waits.next()
        try #require(answer.length == .seconds(10), "no ping went out")
        await server.wasPinged()
        #expect(client.status == .live, "until the time for an answer is up")
        answer.end()
        #expect(await first(statuses) == .reconnecting)
        client.leave()
    }

    /// Each answer starts the next wait, and nothing changes for the person.
    @Test func aConnectionThatAnswersStaysLive() async throws {
        let server = try Server(answersPings: true, reply: Self.welcome)
        defer { server.stop() }
        let waits = Waits()
        let (client, _) = try await live(server, waits)
        for _ in 0..<3 {
            var wait = try await waits.next()
            // The wait for the last answer, given up when the answer came.
            while wait.length == .seconds(10) { wait = try await waits.next() }
            #expect(wait.length == .seconds(15))
            wait.end()
        }
        #expect(client.status == .live)
        client.leave()
    }

    /// A message that arrives while the answer is awaited proves the connection as well: the pong
    /// may be waiting behind a large one.
    @Test func aConnectionThatIsBusyStaysLive() async throws {
        let server = try Server(answersPings: false, reply: Self.welcome)
        defer { server.stop() }
        let waits = Waits()
        let (client, _) = try await live(server, waits)
        let joined = AsyncStream<Void>.makeStream()
        client.onEvent = { if case .joined = $0 { joined.continuation.finish() } }
        try await waits.next().end()
        let answer = try await waits.next()
        try #require(answer.length == .seconds(10), "no ping went out")
        server.say(RelayFrame.joined("m2").text)
        for await _ in joined.stream {}
        answer.end()
        #expect(try await waits.next().length == .seconds(15), "it goes on to the next ping")
        #expect(client.status == .live)
        client.leave()
    }

    /// The ping waits behind what's still going out, so a large picture on a slow connection isn't
    /// taken for a dead one.
    @Test func aLargeUploadHasLongerToAnswer() {
        #expect(Heartbeat().limit(sending: 0) == .seconds(10))
        #expect(Heartbeat().limit(sending: 10 * 1024 * 1024) == .seconds(170))
    }
}
