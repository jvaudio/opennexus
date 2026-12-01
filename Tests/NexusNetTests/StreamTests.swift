import Foundation
import Testing

@testable import NexusFormat
@testable import NexusNet

/// OPN-127, OPN-176: an AI provider's streamed request through the network service. Part of
/// `NexusNetTests`, so it shares `Stub` one test at a time.
extension NexusNetTests {
    static func streamJob(_ url: String, allowed: [String]) -> NetStreamJob {
        NetStreamJob(
            purpose: "AI: DeepSeek", method: "POST", url: url,
            headers: ["Authorization": "Bearer sk-test", "Content-Type": "application/json"], allowedHosts: allowed)
    }

    static func parts(_ s: AsyncStream<NetStreamPart>) async -> [NetStreamPart] {
        var out: [NetStreamPart] = []
        for await p in s { out.append(p) }
        return out
    }

    @Test func streamsAProvidersAnswerFromItsOwnHost() async throws {
        let sse = "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hi\"}}]}\n\ndata: [DONE]\n\n"
        Stub.reset { _ in (200, ["Content-Type": "text/event-stream"], Data(sse.utf8)) }
        let job = Self.streamJob("https://api.deepseek.com/chat/completions", allowed: ["api.deepseek.com"])
        let parts = await Self.parts(Self.service.stream(job, body: Data("{\"model\":\"m\"}".utf8)))
        guard case .head(let status, let headers) = parts.first else {
            Issue.record("no head: \(parts)")
            return
        }
        #expect(status == 200 && headers["content-type"] == "text/event-stream")
        let body = parts.reduce(into: Data()) { d, p in if case .bytes(let b) = p { d.append(b) } }
        #expect(String(decoding: body, as: UTF8.self) == sse)
        // A line at a time: each piece ends a line.
        #expect(parts.filter { if case .bytes = $0 { true } else { false } }.count == 4)
        guard case .end(let error, let log) = parts.last else {
            Issue.record("no end: \(parts)")
            return
        }
        #expect(error == nil)
        #expect(log.count == 1)
        #expect(log.first?.host == "api.deepseek.com" && log.first?.purpose == "AI: DeepSeek")
        #expect(log.first?.status == 200 && log.first?.received == sse.utf8.count && log.first?.sent == 13)
        let seen = try #require(Stub.requests.first)
        #expect(seen.method == "POST" && seen.header("Authorization") == "Bearer sk-test")
        #expect(String(decoding: seen.body, as: UTF8.self) == "{\"model\":\"m\"}")
    }

    /// Nothing is sent to a host the job doesn't allow, or over plain HTTP off this Mac; the
    /// refusal is logged.
    @Test func aStreamReachesOnlyItsAllowedHost() async throws {
        Stub.reset { _ in (200, [:], Data("data: x\n\n".utf8)) }
        let elsewhere = Self.streamJob("https://evil.example.com/v1/chat/completions", allowed: ["api.deepseek.com"])
        let parts = await Self.parts(Self.service.stream(elsewhere, body: Data()))
        #expect(Stub.requests.isEmpty)
        guard case .end(let error, let log) = parts.last else {
            Issue.record("no end: \(parts)")
            return
        }
        #expect(parts.count == 1)
        #expect(error?.contains("evil.example.com") == true)
        #expect(log.first?.purpose == "AI: DeepSeek (refused)" && log.first?.status == 0)

        let plain = Self.streamJob("http://llm.example.com/v1/chat/completions", allowed: ["llm.example.com"])
        let refused = await Self.parts(Self.service.stream(plain, body: Data()))
        #expect(Stub.requests.isEmpty)
        if case .end(let error, _) = refused.last { #expect(error != nil) } else { Issue.record("no end") }
    }

    /// A local model on this Mac: plain HTTP to loopback is fine.
    @Test func aStreamToThisMacMayBePlainHTTP() async throws {
        Stub.reset { _ in (200, [:], Data("data: [DONE]\n\n".utf8)) }
        let job = Self.streamJob("http://localhost:11434/v1/chat/completions", allowed: ["localhost"])
        let parts = await Self.parts(Self.service.stream(job, body: Data()))
        #expect(Stub.requests.count == 1)
        if case .end(let error, let log) = parts.last {
            #expect(error == nil && log.first?.host == "localhost")
        } else {
            Issue.record("no end: \(parts)")
        }
    }

    /// An error status still streams its body (the provider's error JSON), for the adapter
    /// to read.
    @Test func anErrorStatusIsPassedOn() async throws {
        let body = #"{"error":{"message":"Rate limit reached","type":"rate_limit_error"}}"#
        Stub.reset { _ in (429, ["Retry-After": "20"], Data(body.utf8)) }
        let job = Self.streamJob("https://api.deepseek.com/chat/completions", allowed: ["api.deepseek.com"])
        let parts = await Self.parts(Self.service.stream(job, body: Data()))
        guard case .head(let status, let headers) = parts.first else {
            Issue.record("no head: \(parts)")
            return
        }
        #expect(status == 429 && headers["retry-after"] == "20")
        #expect(parts.contains(.bytes(Data(body.utf8))))
        if case .end(let error, let log) = parts.last {
            #expect(error == nil && log.first?.status == 429)
        } else {
            Issue.record("no end: \(parts)")
        }
    }
}
