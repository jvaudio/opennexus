import Foundation
import NexusFormat

// Streamed requests (OPN-127, OPN-176): an AI provider's answer, passed on as it arrives.
// Same rules as every other request (D313, D336): only the job's hosts, `https` or `http`
// to this Mac, every request in the log, and never a header or a body in it.

/// A streamed response, in order: its head, its bytes in pieces, then the end.
public enum NetStreamPart: Equatable, Sendable {
    /// Header names in lower case.
    case head(status: Int, headers: [String: String])
    case bytes(Data)
    /// The last part: the error, if the request failed, and the request's log.
    case end(error: String?, log: [NetLogEntry])
}

extension HTTPClient {
    /// Sends `r` and hands its response to `emit` as it arrives, a line at a time (server-
    /// sent events end each field with one) or 16 KB at most. Redirects aren't followed: a
    /// provider's API doesn't redirect, and its key mustn't follow one.
    nonisolated func stream(_ r: HTTPRequest, _ emit: @Sendable (NetStreamPart) -> Void) async throws {
        let host = r.url.host()?.lowercased() ?? r.url.absoluteString
        guard allowed.contains(host), ShareDestination.secure(r.url) else {
            await record(host, r.method, status: 0, sent: 0, received: 0, refused: true)
            throw NetError.notAllowed(host)
        }
        var u = URLRequest(url: r.url)
        u.httpMethod = r.method
        for (k, v) in r.headers { u.setValue(v, forHTTPHeaderField: k) }
        if !r.body.isEmpty { u.httpBody = r.body }
        var status = 0
        var received = 0
        do {
            let (bytes, response) = try await session.bytes(for: u, delegate: NoRedirects())
            let http = response as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (k, v) in http?.allHeaderFields ?? [:] {
                if let k = k as? String, let v = v as? String { headers[k.lowercased()] = v }
            }
            status = http?.statusCode ?? 0
            emit(.head(status: status, headers: headers))
            var piece = Data()
            for try await b in bytes {
                piece.append(b)
                if b == 0x0A || piece.count >= 16_384 {
                    received += piece.count
                    emit(.bytes(piece))
                    piece = Data()
                }
            }
            if !piece.isEmpty {
                received += piece.count
                emit(.bytes(piece))
            }
            await record(host, r.method, status: status, sent: r.body.count, received: received)
        } catch {
            await record(host, r.method, status: status, sent: r.body.count, received: received)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw NetError.unreachable((error as NSError).localizedDescription)
        }
    }
}

extension NetService {
    /// A streamed request, for the network service and the iPad's adapter. Never fails: the
    /// last part says how it ended, with the log.
    public func stream(_ job: NetStreamJob, body: Data) -> AsyncStream<NetStreamPart> {
        let client = HTTPClient(allowed: job.allowedHosts, purpose: job.purpose, protocolClasses: protocolClasses)
        return AsyncStream { c in
            let task = Task {
                var why: String?
                do {
                    guard let url = URL(string: job.url) else { throw NetError.unexpected("the address isn’t valid") }
                    try await client.stream(HTTPRequest(job.method, url, headers: job.headers, body: body)) {
                        c.yield($0)
                    }
                } catch let e as NetError {
                    why = e.description
                } catch is CancellationError {
                    why = "Cancelled."
                } catch {
                    why = String(describing: error)
                }
                c.yield(.end(error: why, log: await client.log))
                c.finish()
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}
