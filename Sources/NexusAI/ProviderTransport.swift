import Foundation
import NexusCore

// How a provider's requests reach the network (OPN-127). NexusAI has no network code: an
// adapter hands a request to a `ProviderTransport`, which on the Mac is the network service
// (`OpenNexusNet.xpc`, through NexusCanvas) and on the iPad and iPhone the app's one
// network adapter. Tests use `RecordedTransport`. Bodies are never logged anywhere.

/// One HTTP request to a provider, with the only hosts it may reach.
public struct ProviderHTTPRequest: Equatable, Sendable {
    public var method: String
    public var url: URL
    /// Includes the credential header: never log these.
    public var headers: [String: String]
    public var body: Data
    /// The provider's own host, and nothing else.
    public var allowedHosts: [String]
    /// For the request log ("AI: DeepSeek").
    public var purpose: String

    public init(
        _ method: String, _ url: URL, headers: [String: String], body: Data = Data(), allowedHosts: [String],
        purpose: String
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.allowedHosts = allowedHosts
        self.purpose = purpose
    }
}

/// A response as it arrives: its status and headers once, then its bytes in pieces.
public enum TransportPart: Equatable, Sendable {
    /// Header names in lower case.
    case head(status: Int, headers: [String: String])
    case bytes(Data)
}

public protocol ProviderTransport: Sendable {
    /// The response as it arrives. Fails with `ProviderError.hostNotAllowed` or
    /// `.unreachable`; cancelling the consumer cancels the request.
    func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error>
}

/// No way to the network: every request fails.
public struct NoProviderTransport: ProviderTransport {
    public var why: String
    public init(_ why: String = "This device has no way to the network yet.") { self.why = why }
    public func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        let why = why
        return AsyncThrowingStream { $0.finish(throwing: ProviderError.unreachable(why)) }
    }
}

/// The way providers reach the network, as `ProviderFactory` takes it: always behind the
/// switches. Only code in this package can make one (`PlatformNetwork.providerNetwork`, and
/// tests), so the app and its extensions can't hand the factory an ungated transport.
public struct ProviderNetwork: Sendable {
    package let transport: any ProviderTransport
    /// The switches the gate reads (D550), for a caller that explains a refusal before
    /// making a request (`ProviderCheck`). The gate itself is `transport`.
    package let remoteAllowed: @Sendable () -> Bool

    package init(_ base: any ProviderTransport, remoteAllowed: @escaping @Sendable () -> Bool) {
        transport = GatedTransport(base, remoteAllowed: remoteAllowed)
        self.remoteAllowed = remoteAllowed
    }
}

/// Refuses every request outside this Mac while `remoteAllowed` says no (the network's
/// master switch, D313); requests to a loopback host go through.
package struct GatedTransport: ProviderTransport {
    package var base: any ProviderTransport
    package var remoteAllowed: @Sendable () -> Bool

    package init(_ base: any ProviderTransport, remoteAllowed: @escaping @Sendable () -> Bool) {
        self.base = base
        self.remoteAllowed = remoteAllowed
    }

    package func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        if HostAllowList.isLoopback(request.url) || remoteAllowed() { return base.send(request) }
        return AsyncThrowingStream {
            $0.finish(throwing: ProviderError.unreachable("the network is off in Settings › Privacy & Data"))
        }
    }
}

/// Recorded responses (tests and previews): each request is kept, and answered with the
/// next response in order, its body in the given pieces.
public final class RecordedTransport: ProviderTransport, @unchecked Sendable {
    public struct Response: Sendable {
        public var status: Int
        public var headers: [String: String]
        public var chunks: [Data]
        /// Thrown after the chunks (a dropped connection).
        public var failure: ProviderError?

        public init(status: Int = 200, headers: [String: String] = [:], chunks: [Data], failure: ProviderError? = nil) {
            self.status = status
            self.headers = headers
            self.chunks = chunks
            self.failure = failure
        }

        /// `text` cut into pieces of `size` bytes, so events straddle the pieces.
        public init(status: Int = 200, headers: [String: String] = [:], text: String, pieceSize size: Int = 7) {
            let bytes = Array(text.utf8)
            let chunks = stride(from: 0, to: bytes.count, by: max(size, 1)).map {
                Data(bytes[$0..<min($0 + max(size, 1), bytes.count)])
            }
            self.init(status: status, headers: headers, chunks: chunks)
        }
    }

    private let lock = NSLock()
    private var responses: [Response]
    private var seen: [ProviderHTTPRequest] = []

    public init(_ responses: [Response]) { self.responses = responses }

    public var requests: [ProviderHTTPRequest] { lock.withLock { seen } }

    public func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        let next: Response? = lock.withLock {
            seen.append(request)
            return responses.isEmpty ? nil : responses.removeFirst()
        }
        return AsyncThrowingStream { c in
            guard let r = next else { return c.finish(throwing: ProviderError.unreachable("no recorded response")) }
            c.yield(.head(status: r.status, headers: r.headers))
            for chunk in r.chunks { c.yield(.bytes(chunk)) }
            if let f = r.failure { c.finish(throwing: f) } else { c.finish() }
        }
    }
}

// MARK: Hosts

/// The hosts each AI provider may reach (OPN-127). A keyed cloud preset (OpenAI, DeepSeek,
/// Kimi, OpenRouter, Anthropic) reaches only its own documented host, over `https`: never
/// loopback, never a host allowed for another provider. A local or custom preset reaches
/// this Mac's loopback, and hosts the user allowed for that provider by an explicit action
/// (a local server's or an OpenRouter-style address they typed), `https` off this Mac.
public struct HostAllowList: Codable, Equatable, Sendable {
    /// Hosts the user allowed (lower case), by provider id. Changed only by `allow` and
    /// `remove`, which Settings › AI calls when the user says so (OPN-123).
    public private(set) var allowed: [String: Set<String>] = [:]

    public init() {}

    public static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1"]

    public static func host(_ url: URL) -> String? { url.host()?.lowercased() }

    public static func isLoopback(_ url: URL) -> Bool { host(url).map { loopbackHosts.contains($0) } ?? false }

    /// `https`, or `http` to this Mac only: elsewhere plain HTTP would carry the key in the clear.
    public static func isSecure(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || (scheme == "http" && isLoopback(url))
    }

    /// The user allows `url`'s host for provider `id`. Nothing else adds to the list.
    @discardableResult
    public mutating func allow(_ url: URL, for id: ProviderID) -> Bool {
        guard let h = Self.host(url), url.scheme?.lowercased() == "https", !Self.loopbackHosts.contains(h) else {
            return false
        }
        allowed[id.rawValue, default: []].insert(h)
        return true
    }

    public mutating func remove(_ host: String, for id: ProviderID) {
        allowed[id.rawValue]?.remove(host.lowercased())
        if allowed[id.rawValue]?.isEmpty == true { allowed[id.rawValue] = nil }
    }

    public func hosts(for id: ProviderID) -> Set<String> { allowed[id.rawValue] ?? [] }

    /// Whether provider `config` may reach `url`.
    public func permits(_ url: URL, for config: ProviderConfig) -> Bool {
        guard let h = Self.host(url), let scheme = url.scheme?.lowercased() else { return false }
        let builtIn = config.preset.builtInHosts
        if !builtIn.isEmpty { return scheme == "https" && builtIn.contains(h) }
        if Self.loopbackHosts.contains(h) { return scheme == "http" || scheme == "https" }
        return scheme == "https" && hosts(for: config.id).contains(h)
    }
}

// MARK: Server-sent events

/// One server-sent event: its `event:` name, if any, and its `data:` lines joined.
public struct SSEEvent: Equatable, Sendable {
    public var event: String?
    public var data: String

    public init(event: String? = nil, data: String) {
        self.event = event
        self.data = data
    }
}

/// Reads server-sent events (the WHATWG format) from bytes that arrive in any pieces: a
/// line, or a character, may be split between two pieces. Comment lines (`:`) are skipped.
public struct SSEParser: Sendable {
    private var buffer: [UInt8] = []
    private var event: String?
    private var data: [String] = []
    private var dataBytes = 0
    private var hasData = false
    /// The longest line, or event, it keeps; past it, `feed` fails with `answerTooLarge`.
    public let limit: Int

    public init(limit: Int = 1 << 20) { self.limit = limit }

    /// The events these bytes complete.
    public mutating func feed(_ bytes: Data) throws -> [SSEEvent] {
        buffer.append(contentsOf: bytes)
        var out: [SSEEvent] = []
        var start = 0
        var i = 0
        while i < buffer.count {
            let b = buffer[i]
            if b == 0x0A || b == 0x0D {
                // A CR at the end may be half of a CRLF: wait for the next piece.
                if b == 0x0D && i + 1 == buffer.count { break }
                let line = String(decoding: buffer[start..<i], as: UTF8.self)
                if let e = take(line) { out.append(e) }
                i += (b == 0x0D && buffer[i + 1] == 0x0A) ? 2 : 1
                start = i
            } else {
                i += 1
            }
        }
        buffer.removeFirst(start)
        guard buffer.count <= limit, dataBytes <= limit else { throw ProviderError.answerTooLarge }
        return out
    }

    private mutating func take(_ line: String) -> SSEEvent? {
        if line.isEmpty {
            defer {
                event = nil
                data = []
                dataBytes = 0
                hasData = false
            }
            return hasData ? SSEEvent(event: event, data: data.joined(separator: "\n")) : nil
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data":
            data.append(String(value))
            dataBytes += value.utf8.count
            hasData = true
        default: break  // id, retry: not used
        }
        return nil
    }
}
