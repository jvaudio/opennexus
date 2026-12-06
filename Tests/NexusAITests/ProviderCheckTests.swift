import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

/// Test connection (OPN-169) against recorded responses: nothing here touches the network.
@Suite struct ProviderCheckTests {
    static let key = "sk-live-0123456789abcdefSECRET"

    static func config(_ preset: ProviderPreset, on: Bool = true, base: String? = nil) -> ProviderConfig {
        ProviderConfig(id: ProviderID(rawValue: preset.rawValue), preset: preset, baseURL: base, enabled: on)
    }

    static func check(
        _ config: ProviderConfig, _ responses: [RecordedTransport.Response], key: String? = ProviderCheckTests.key,
        networkOn: Bool = true
    ) async -> (ProviderCheck.Outcome, RecordedTransport) {
        let t = RecordedTransport(responses)
        let o = await ProviderCheck.run(
            config, allowList: HostAllowList(), network: ProviderNetwork(gating: t) { networkOn }, key: { key })
        return (o, t)
    }

    static let models = #"{"object":"list","data":[{"id":"model-b"},{"id":"model-a"}]}"#

    /// "No request may leave unless the user has turned that provider on": off, nothing is
    /// sent, even with a key and the network on.
    @Test func aProviderThatIsOffSendsNothing() async {
        for preset in [ProviderPreset.openAI, .anthropic, .deepSeek, .kimi, .openRouter, .ollama, .lmStudio] {
            let (o, t) = await Self.check(Self.config(preset, on: false), [.init(text: Self.models)])
            #expect(o == .off, "\(preset)")
            #expect(t.requests.isEmpty, "\(preset)")
        }
    }

    /// D550: with the network or its AI switch off, a cloud provider's check sends nothing and
    /// says why; a server on this Mac still answers (D563).
    @Test func theSwitchesOffSendNothingToTheCloud() async {
        let (o, t) = await Self.check(Self.config(.openAI), [.init(text: Self.models)], networkOn: false)
        #expect(o == .networkOff && t.requests.isEmpty)
        let (local, lt) = await Self.check(
            Self.config(.ollama), [.init(text: Self.models)], key: nil, networkOn: false)
        #expect(local == .works(models: ["model-a", "model-b"]))
        #expect(lt.requests.first?.url.absoluteString == "http://localhost:11434/v1/models")
    }

    @Test func noKeySendsNothing() async {
        for key in [nil, ""] as [String?] {
            let (o, t) = await Self.check(Self.config(.anthropic), [.init(text: Self.models)], key: key)
            #expect(o == .noKey && t.requests.isEmpty)
        }
    }

    /// The smallest request: the model list, a GET with the key and no body, to the
    /// provider's own host only.
    @Test func theCheckListsModelsWithTheKeyAndNoContent() async throws {
        let (o, t) = await Self.check(Self.config(.openAI), [.init(text: Self.models)])
        #expect(o == .works(models: ["model-a", "model-b"]))
        let r = try #require(t.requests.first)
        #expect(t.requests.count == 1)
        #expect(r.method == "GET" && r.url.absoluteString == "https://api.openai.com/v1/models")
        #expect(r.body.isEmpty && r.allowedHosts == ["api.openai.com"] && r.purpose == "AI: OpenAI")
        #expect(r.headers["Authorization"] == "Bearer \(Self.key)")
        let (a, at) = await Self.check(Self.config(.anthropic), [.init(text: Self.models)])
        #expect(a == .works(models: ["model-b", "model-a"]))
        let ar = try #require(at.requests.first)
        // Anthropic's list comes a page at a time; this one has no `has_more`, so one request.
        #expect(at.requests.count == 1)
        #expect(
            ar.url.absoluteString == "https://api.anthropic.com/v1/models?limit=1000"
                && ar.headers["x-api-key"] == Self.key)
        for (preset, url) in [
            (ProviderPreset.deepSeek, "https://api.deepseek.com/models"),
            (.kimi, "https://api.moonshot.ai/v1/models"), (.lmStudio, "http://localhost:1234/v1/models"),
        ] {
            let (p, pt) = await Self.check(Self.config(preset), [.init(text: Self.models)])
            #expect(p.succeeded && pt.requests.map(\.url.absoluteString) == [url], "\(preset)")
        }
    }

    /// OpenRouter lists models to anyone, so its key is checked first (`GET /key`).
    @Test func openRouterChecksTheKeyFirst() async {
        let (bad, bt) = await Self.check(
            Self.config(.openRouter), [.init(status: 401, text: #"{"error":{"code":401,"message":"No auth"}}"#)])
        #expect(bad == .badKey)
        #expect(bt.requests.map(\.url.absoluteString) == ["https://openrouter.ai/api/v1/key"])
        let (good, gt) = await Self.check(
            Self.config(.openRouter), [.init(text: #"{"data":{"label":"x"}}"#), .init(text: Self.models)])
        #expect(good == .works(models: ["model-a", "model-b"]))
        #expect(
            gt.requests.map(\.url.absoluteString) == [
                "https://openrouter.ai/api/v1/key", "https://openrouter.ai/api/v1/models",
            ])
        #expect(gt.requests.allSatisfy { $0.headers["Authorization"] == "Bearer \(Self.key)" })
    }

    @Test func aWrongKeyIsReported() async {
        for status in [401, 403] {
            let (o, _) = await Self.check(
                Self.config(.deepSeek), [.init(status: status, text: #"{"error":{"message":"Authentication Fails"}}"#)])
            #expect(o == .badKey)
        }
        let (a, _) = await Self.check(
            Self.config(.anthropic),
            [.init(status: 401, text: #"{"type":"error","error":{"type":"authentication_error","message":"x"}}"#)])
        #expect(a == .badKey)
    }

    /// An address the provider may not reach: nothing is sent (D554).
    @Test func aHostTheProviderMayNotReachSendsNothing() async {
        let (o, t) = await Self.check(
            Self.config(.openAI, base: "https://evil.example.com/v1"), [.init(text: Self.models)])
        #expect(o == .hostNotAllowed("evil.example.com") && t.requests.isEmpty)
    }

    /// No answer within the limit: the request is cancelled and the check says so.
    @Test func noAnswerTimesOut() async {
        let silent = SilentTransport()
        let o = await ProviderCheck.run(
            Self.config(.kimi), allowList: HostAllowList(), network: ProviderNetwork(gating: silent) { true },
            key: { Self.key }, timeout: .milliseconds(200))
        #expect(o == .timedOut)
        #expect(silent.count == 1)
    }

    @Test func noServerIsUnreachable() async {
        let (o, _) = await Self.check(Self.config(.lmStudio), [])
        #expect(o == .unreachable("no recorded response"))
    }

    /// A provider's error comes back with its own message, and never with the key, even
    /// when the provider echoes the key, or part of it, back.
    @Test func providerErrorsKeepTheirMessageButNotTheKey() async {
        let partial = "sk-live-0123****cdefSECRET"
        let cases: [(RecordedTransport.Response, ProviderCheck.Outcome)] = [
            (
                .init(status: 400, text: #"{"error":{"message":"Key \#(Self.key) can't list models"}}"#),
                .failed(.badRequest("Key [key] can't list models"))
            ),
            (
                .init(status: 404, text: #"{"error":{"message":"Unknown key \#(partial) here"}}"#),
                .failed(.badRequest("Unknown key [key] here"))
            ),
            (
                .init(status: 429, text: #"{"error":{"message":"You exceeded your current quota","type":"x"}}"#),
                .failed(.usageLimit("You exceeded your current quota"))
            ),
            (.init(status: 429, headers: ["retry-after": "7"], text: "{}"), .failed(.rateLimited(retryAfter: 7))),
            (.init(status: 500, text: "{}"), .failed(.server(500))),
            (.init(status: 503, text: "{}"), .failed(.overloaded)),
        ]
        for (response, expected) in cases {
            let (o, _) = await Self.check(Self.config(.openAI), [response])
            #expect(o == expected)
            #expect(!"\(o)".contains(Self.key) && !"\(o)".contains("SECRET"), "\(o)")
        }
        // A reason from the network service that names the key.
        let failing = RecordedTransport.Response(chunks: [], failure: .unreachable("refused \(Self.key)"))
        let (o, _) = await Self.check(Self.config(.openAI), [failing])
        #expect(o == .unreachable("refused [key]"))
    }

    /// The key is read once: the request and the redaction use the same one, so a key
    /// changed in the Keychain while the check runs can't leave the sent key in the outcome
    /// (review on PR #30).
    @Test func theKeySentIsTheKeyRedacted() async {
        let sent = "sk-first-0123456789abcdefSENT"
        let calls = Counter()
        let key: @Sendable () -> String? = {
            switch calls.next() {
            case 1: sent
            case 2: "sk-second-9876543210zyxwvuOTHER"
            default: nil
            }
        }
        let t = RecordedTransport([
            .init(status: 400, text: #"{"error":{"message":"Key \#(sent) can't list models"}}"#)
        ])
        let o = await ProviderCheck.run(
            Self.config(.openAI), allowList: HostAllowList(), network: ProviderNetwork(gating: t) { true }, key: key)
        #expect(t.requests.first?.headers["Authorization"] == "Bearer \(sent)")
        #expect(o == .failed(.badRequest("Key [key] can't list models")))
        #expect(!"\(o)".contains(sent) && !"\(o)".contains("SENT"), "\(o)")
        #expect(calls.value == 1, "read once")
    }

    @Test func redactionTakesOutTheKeyAndItsEnds() {
        #expect(ProviderCheck.redact("a sk-1 b", "sk-1") == "a [key] b")
        #expect(ProviderCheck.redact("nothing", nil) == "nothing" && ProviderCheck.redact("x", "") == "x")
        let k = "sk-ant-api03-AAAABBBBCCCCDDDD"
        #expect(ProviderCheck.redact("bad: sk-ant-a…CCCCDDDD.", k) == "bad: [key]")
        #expect(ProviderCheck.redact("bad: \(k), try again", k) == "bad: [key], try again")
    }
}

/// A server that never answers; the request ends when its consumer is cancelled.
final class SilentTransport: ProviderTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [AsyncThrowingStream<TransportPart, any Error>.Continuation] = []

    var count: Int { lock.withLock { held.count } }

    func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        AsyncThrowingStream { c in lock.withLock { held.append(c) } }
    }
}

/// Counts calls from any thread.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func next() -> Int {
        lock.withLock {
            n += 1
            return n
        }
    }
}
