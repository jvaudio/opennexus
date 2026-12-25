import Foundation
import NexusFormat

/// How a socket finds out that the other end has gone without closing it, as when a laptop changes
/// networks or a router forgets the connection (OPN-374): it pings while nothing else proves the
/// connection, and closes when no answer comes. Folding copy canvases relies on "offline" being
/// known (D727, D782).
///
/// A ping every 15 seconds, answered within 10: a dead connection is known in 25 seconds at most.
/// It's well under the minute after which many proxies drop an idle connection, so it also keeps a
/// quiet one open, and 10 seconds is long enough for a slow mobile network's pauses.
public struct Heartbeat: Sendable {
    public var interval = Duration.seconds(15)
    public var timeout = Duration.seconds(10)
    /// Time the Mac or iPad is awake: waking up isn't a missed answer. Tests end each wait
    /// themselves.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0, clock: .suspending) }

    /// The slowest upload allowed for, in bytes a second.
    static let slowest = 64 * 1024

    public init() {}

    /// How long an answer may take while `bytes` are still going out: the ping waits behind them.
    func limit(sending bytes: Int) -> Duration { timeout + .seconds(bytes / Self.slowest) }
}

/// A live session's WebSocket (M46), allow-listed like every request: the address's host
/// must be the job's. The Privacy card's log gets one entry when it opens and one, with the
/// byte totals, when it closes; never a frame's content.
public final class NetSocket: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    public enum Event: Sendable {
        /// Open, with its log entry.
        case opened(NetLogEntry)
        case text(String)
        /// Closed or failed (why, if it failed), with the log entry and its byte totals.
        case closed(String?, NetLogEntry)
    }

    let url: URL
    let host: String
    let allowed: Set<String>
    let purpose: String
    let events: @Sendable (Event) -> Void
    let lock = NSLock()
    var session: URLSession?
    var task: URLSessionWebSocketTask?
    var sent = 0
    var received = 0
    var finished = false
    var refused = false
    /// Sends are one at a time, in order.
    var queue: [String] = []
    var sending = false
    /// The size of the text being sent.
    var outgoing = 0
    let heartbeat: Heartbeat
    var beat: Task<Void, Never>?

    /// The largest frame accepted: a snapshot with images in it.
    public static let maxFrame = 64 * 1024 * 1024

    public init(
        url: URL, allowed: [String], purpose: String, heartbeat: Heartbeat = Heartbeat(),
        events: @escaping @Sendable (Event) -> Void
    ) {
        self.url = url
        host = url.host()?.lowercased() ?? url.absoluteString
        self.allowed = Set(allowed.map { $0.lowercased() })
        self.purpose = purpose
        self.heartbeat = heartbeat
        self.events = events
    }

    /// `ws` and `wss` follow the same rule as HTTP: TLS, or this Mac only.
    public static func isAllowed(_ url: URL, allowed: Set<String>) -> Bool {
        guard let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased(), allowed.contains(host)
        else { return false }
        return scheme == "wss" || (scheme == "ws" && ["localhost", "127.0.0.1", "::1"].contains(host))
    }

    public func open() {
        guard Self.isAllowed(url, allowed: allowed) else {
            lock.withLock { refused = true }
            return finish("\(host) isn’t the session’s server, so OpenNexus didn’t contact it.")
        }
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.waitsForConnectivity = false
        let s = URLSession(configuration: c, delegate: self, delegateQueue: nil)
        let t = s.webSocketTask(with: url)
        t.maximumMessageSize = Self.maxFrame
        lock.withLock {
            session = s
            task = t
        }
        t.resume()
        receive(t)
    }

    public func send(_ text: String) {
        lock.withLock { queue.append(text) }
        pump()
    }

    func pump() {
        let next: (URLSessionWebSocketTask, String)? = lock.withLock {
            guard !sending, !finished, let task, !queue.isEmpty else { return nil }
            sending = true
            outgoing = queue[0].utf8.count
            return (task, queue.removeFirst())
        }
        guard let (t, text) = next else { return }
        t.send(.string(text)) { [weak self] error in
            guard let self else { return }
            self.lock.withLock {
                self.sending = false
                self.outgoing = 0
                if error == nil { self.sent += text.utf8.count }
            }
            if let error { return self.finish(error.localizedDescription) }
            self.pump()
        }
    }

    public func close() {
        let t = lock.withLock { task }
        t?.cancel(with: .normalClosure, reason: nil)
        finish(nil)
    }

    func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let s)):
                self.lock.withLock { self.received += s.utf8.count }
                self.startBeating(t)
                self.events(.text(s))
                self.receive(t)
            case .success(.data(let d)):
                self.lock.withLock { self.received += d.count }
                self.receive(t)
            case .success:
                self.receive(t)
            case .failure(let e):
                self.finish(e.localizedDescription)
            }
        }
    }

    /// Pings from the first message on. That one can be a snapshot that takes minutes to arrive,
    /// and until it's here the session doesn't read as live.
    func startBeating(_ t: URLSessionWebSocketTask) {
        lock.withLock {
            guard beat == nil, !finished else { return }
            beat = Task { [weak self, heartbeat] in
                while true {
                    do { try await heartbeat.sleep(heartbeat.interval) } catch { return }
                    guard let self else { return }
                    guard await self.answers(t) else {
                        return self.finish("\(self.host) stopped answering.")
                    }
                }
            }
        }
    }

    /// Whether the other end answers a ping in time. Anything else it sends meanwhile counts too:
    /// the answer waits behind a large message that is still arriving.
    func answers(_ t: URLSessionWebSocketTask) async -> Bool {
        let (heard, waiting) = lock.withLock {
            (received, outgoing + queue.reduce(0) { $0 + $1.utf8.count })
        }
        let arrived = t.countOfBytesReceived
        let limit = heartbeat.limit(sending: waiting)
        let sleep = heartbeat.sleep
        let answered = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let first = FirstAnswer(c)
            let timer = Task {
                do { try await sleep(limit) } catch { return }
                first.give(false)
            }
            t.sendPing { error in
                timer.cancel()
                first.give(error == nil)
            }
        }
        return answered || lock.withLock { received } > heard || t.countOfBytesReceived > arrived
    }

    /// The pong, or the end of the wait for it, whichever comes first.
    private final class FirstAnswer: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Bool, Never>?

        init(_ c: CheckedContinuation<Bool, Never>) { waiting = c }

        func give(_ answer: Bool) {
            let c = lock.withLock {
                defer { waiting = nil }
                return waiting
            }
            c?.resume(returning: answer)
        }
    }

    public func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
    ) {
        events(.opened(entry(status: 101, purpose: purpose, sent: 0, received: 0)))
    }

    public func urlSession(
        _ session: URLSession, webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        finish(closeCode == .normalClosure ? nil : "closed (\(closeCode.rawValue))")
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        finish(error?.localizedDescription)
    }

    func finish(_ why: String?) {
        let closing: NetLogEntry? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            beat?.cancel()
            return entry(
                status: 0, purpose: refused ? "\(purpose) (refused)" : "\(purpose) (closed)", sent: sent,
                received: received)
        }
        guard let closing else { return }
        session?.invalidateAndCancel()
        events(.closed(why, closing))
    }

    func entry(status: Int, purpose: String, sent: Int, received: Int) -> NetLogEntry {
        NetLogEntry(
            date: Date(), host: host, method: "WS", purpose: purpose, status: status, sent: sent, received: received)
    }
}
