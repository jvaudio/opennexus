import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

// R1 of the routing track (docs/plans/0.6-ai-routing-r1.md): before any feature routes to a
// provider, its errors carry no key (review F5), its Model field takes no key (OPN-329), and
// every request has a time limit and a token cap (OPN-318). Recorded responses only; every
// key here is fake.

/// A fake key in the shape the listed providers issue (`sk-…`, more than 12 characters).
private let key = "sk-test-0123456789abcdefFAKEKEY"

/// No copy of the key, in any case, nor a word holding its first 12 or last 8 characters.
private func expectNoKey(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
    let t = text.lowercased()
    for part in [key, String(key.prefix(12)), String(key.suffix(8))] {
        #expect(!t.contains(part.lowercased()), "\(text)", sourceLocation: sourceLocation)
    }
}

/// Every form an error is shown or saved in: its description, `String(describing:)`, and its
/// reflection.
private func expectNoKey(in error: (any Error)?, sourceLocation: SourceLocation = #_sourceLocation) {
    guard let error else {
        Issue.record("no error", sourceLocation: sourceLocation)
        return
    }
    for text in [error.localizedDescription, "\(error)", String(reflecting: error)] {
        expectNoKey(text, sourceLocation: sourceLocation)
    }
}

/// `s` as a JSON string, quotes included.
private func quoted(_ s: String) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed), as: UTF8.self)
}

/// The case's name ("badRequest"), for errors whose text differs.
private func kind(_ error: (any Error)?) -> String {
    guard let e = error as? ProviderError else { return "not a ProviderError" }
    return String("\(e)".prefix { $0 != "(" })
}

private func adapter(
    _ preset: ProviderPreset, _ responses: [RecordedTransport.Response], transport: (any ProviderTransport)? = nil,
    timeouts: ProviderTimeouts = .standard, model: String = "test-model"
) -> (any ModelProvider & ModelLister, RecordedTransport) {
    let t = RecordedTransport(responses)
    let config = ProviderConfig(id: ProviderID(rawValue: preset.rawValue), preset: preset, model: model)
    let way = transport ?? t
    if preset.api == .messages {
        var p = AnthropicProvider(config, allowList: HostAllowList(), transport: way, key: { key })
        p.timeouts = timeouts
        return (p, t)
    }
    var p = OpenAICompatibleProvider(config, allowList: HostAllowList(), transport: way, key: { key })
    p.timeouts = timeouts
    return (p, t)
}

/// One server-sent event holding `json`.
private func event(_ json: String) -> TransportPart { .bytes(Data("data: \(json)\n\n".utf8)) }

private let hello = ModelRequest(system: "Be brief.", messages: [.user("Hi")])

private func run(_ p: any ModelProvider, _ r: ModelRequest = hello) async -> (text: String, error: (any Error)?) {
    var text = ""
    do {
        for try await e in p.stream(r) { if case .text(let t) = e { text += t } }
        return (text, nil)
    } catch {
        return (text, error)
    }
}

private func sent(_ t: RecordedTransport, _ i: Int = 0) -> [String: Any] {
    guard t.requests.indices.contains(i) else { return [:] }
    return (try? JSONSerialization.jsonObject(with: t.requests[i].body)) as? [String: Any] ?? [:]
}

// MARK: Redaction at the source (review F5)

@Suite struct ProviderRedactionTests {
    /// The echoes a provider can send back: the whole key, in another case, its first or last
    /// characters around stars, and as a bearer header.
    static let echoes = [
        "Incorrect API key provided: \(key).",
        "Key \(key.uppercased()) is not valid",
        "Unknown key \(key.prefix(12))****\(key.suffix(4)) here",
        "Unknown key ****\(key.suffix(8)) here",
        "Header was Authorization: Bearer \(key)",
    ]

    static func openAIError(_ message: String) -> String { #"{"error":{"message":"# + quoted(message) + "}}" }

    static func anthropicError(_ type: String, _ message: String) -> String {
        #"{"type":"error","error":{"type":"# + quoted(type) + #","message":"# + quoted(message) + "}}"
    }

    /// Chat Completions: every error that carries a provider's text (a refused request, a
    /// usage limit, an error in the middle of the stream, the network's reason) leaves the
    /// adapter without the key, streamed or plain.
    @Test func chatCompletionsFailuresAreRedacted() async {
        for echo in Self.echoes {
            let midStream =
                #"data: {"choices":[{"index":0,"delta":{"content":"Part"}}]}"# + "\n\n"
                + #"data: {"error":{"code":402,"message":"# + quoted(echo) + "}}\n\n"
            let cases: [(RecordedTransport.Response, String)] = [
                (.init(status: 400, text: Self.openAIError(echo)), "badRequest"),
                (.init(status: 402, text: Self.openAIError(echo)), "usageLimit"),
                (.init(status: 429, text: Self.openAIError("quota exceeded: \(echo)")), "usageLimit"),
                (.init(text: midStream), "usageLimit"),
                (.init(status: 200, chunks: [], failure: .unreachable("refused: \(echo)")), "unreachable"),
            ]
            for preset in [ProviderPreset.openAI, .deepSeek, .kimi, .openRouter] {
                for (response, expected) in cases {
                    let (p, _) = adapter(preset, [response, response])
                    let (_, error) = await run(p)
                    #expect(kind(error) == expected, "\(preset)")
                    expectNoKey(in: error)
                    // The model list, a plain request: its failures too (a 200 stream isn't one).
                    do { _ = try await p.listModels() } catch { expectNoKey(in: error) }
                }
            }
        }
    }

    /// Anthropic's Messages API, the same: refused requests, billing, an `error` event in the
    /// middle of the stream, the network's reason, and the model list.
    @Test func anthropicFailuresAreRedacted() async {
        for echo in Self.echoes {
            let midStream = "event: error\ndata: " + Self.anthropicError("invalid_request_error", echo) + "\n\n"
            let cases: [(RecordedTransport.Response, String)] = [
                (.init(status: 400, text: Self.anthropicError("invalid_request_error", echo)), "badRequest"),
                (.init(status: 402, text: Self.anthropicError("billing_error", echo)), "usageLimit"),
                (.init(status: 429, text: Self.anthropicError("rate_limit_error", "spend cap \(echo)")), "usageLimit"),
                (.init(text: midStream), "badRequest"),
                (.init(status: 200, chunks: [], failure: .unreachable("refused: \(echo)")), "unreachable"),
            ]
            for (response, expected) in cases {
                let (p, _) = adapter(.anthropic, [response, response])
                let (_, error) = await run(p)
                #expect(kind(error) == expected)
                expectNoKey(in: error)
                do { _ = try await p.listModels() } catch { expectNoKey(in: error) }
            }
        }
    }

    /// OpenRouter's key check (`GET /key`) fails without the key too.
    @Test func theKeyCheckIsRedacted() async {
        let (p, _) = adapter(.openRouter, [.init(status: 400, text: Self.openAIError("bad \(key)"))])
        do {
            try await p.verifyKey()
            Issue.record("the check passed")
        } catch {
            #expect(error as? ProviderError == .badRequest("bad [key]"))
            expectNoKey(in: error)
        }
    }

    /// A provider's own words stay: only the key goes.
    @Test func aRedactedErrorKeepsItsMessage() async {
        let (p, _) = adapter(.openAI, [.init(status: 400, text: Self.openAIError("Unknown model test-model"))])
        let (_, error) = await run(p)
        #expect(error as? ProviderError == .badRequest("Unknown model test-model"))
        let (k, _) = adapter(.openAI, [.init(status: 400, text: Self.openAIError("Key \(key) is wrong"))])
        #expect(await run(k).error as? ProviderError == .badRequest("Key [key] is wrong"))
    }

    /// Through the guard and the features (ghost ideas, a plan, a text answer), as the canvas
    /// will get them once a feature routes to a provider.
    @Test func featureErrorsCarryNoKey() async throws {
        let echo = Self.openAIError("Incorrect API key provided: \(key)")
        let t = RecordedTransport(Array(repeating: .init(status: 400, text: echo), count: 3))
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "test-model", enabled: true)
        let made = ProviderFactory.make(
            config, allowList: HostAllowList(), network: ProviderNetwork(gating: t) { true }, key: { key },
            lock: DocumentLock(false), policy: .consented(to: config))
        let p = try #require(made)
        let engine = ProviderEngine(p)
        let r = AIRequest(action: .ideas, prompt: "", anchorText: "Risks")
        var errors: [(any Error)?] = []
        do { for try await _ in engine.ideas(r) {} } catch { errors.append(error) }
        do { _ = try await engine.draft(r) } catch { errors.append(error) }
        do { for try await _ in engine.text(r) {} } catch { errors.append(error) }
        #expect(errors.count == 3 && t.requests.count == 3)
        for e in errors {
            #expect(e as? ProviderError == .badRequest("Incorrect API key provided: [key]"))
            expectNoKey(in: e)
        }
    }

    /// One implementation, `KeyRedaction.redact`: the whole key and its ends in any case, a
    /// bearer token, anything shaped like a key; Test connection's `redact` is the same.
    @Test func redactionCatchesEchoesInAnyCase() {
        #expect(KeyRedaction.redact("a \(key) b", key) == "a [key] b")
        #expect(KeyRedaction.redact("a \(key.uppercased()) b", key) == "a [key] b")
        #expect(KeyRedaction.redact("a \(key.prefix(8).uppercased())**** b", key) == "a [key] b")
        #expect(KeyRedaction.redact("a ****\(key.suffix(8).lowercased()) b", key) == "a [key] b")
        #expect(KeyRedaction.redact("Authorization: Bearer abc.def-123", nil) == "Authorization: Bearer [key]")
        #expect(KeyRedaction.redact("other sk-test-9876543210zyxw key", nil) == "other [key] key")
        let run = "0123456789abcdef0123456789ABCDEF"
        #expect(KeyRedaction.scrub("token \(run)") == "token [key]")
        #expect(KeyRedaction.scrub("Unknown model gpt-5-mini, try again.") == "Unknown model gpt-5-mini, try again.")
        #expect(KeyRedaction.scrub(String(repeating: "a", count: 40)) == String(repeating: "a", count: 40))
        #expect(ProviderCheck.redact("x \(key.uppercased())", key) == KeyRedaction.redact("x \(key.uppercased())", key))
        expectNoKey(KeyRedaction.line(for: ProviderError.badRequest("echo \(key)")))
    }
}

extension ProviderRedactionTests {
    /// The pattern layer (no key known) finds a key or a bearer token right after
    /// punctuation, with no space: `key:sk-…`, `a.sk-…`, a quoted key, `Authorization:Bearer`
    /// (review of PR 35, F1). Ordinary words holding "sk-" are left alone.
    @Test func scrubFindsKeysAfterPunctuation() {
        #expect(KeyRedaction.scrub("invalid key:\(key)") == "invalid key:[key]")
        #expect(KeyRedaction.scrub("token a.\(key) sent") == "token a.[key] sent")
        #expect(KeyRedaction.scrub("key \"\(key)\" refused") == "key \"[key]\" refused")
        #expect(KeyRedaction.scrub("Authorization:Bearer x") == "Authorization:Bearer [key]")
        #expect(KeyRedaction.scrub("x-api-key:\(key.uppercased())") == "x-api-key:[key]")
        let prose = "Ask-a-friend tasks: desk-lamp fix, risk-assessment-template review, mask-and-task."
        #expect(KeyRedaction.scrub(prose) == prose)
    }
}

// MARK: The Model field (OPN-329)

@Suite struct ModelNameTests {
    /// Fake keys in each listed provider's documented key format: OpenAI (`sk-proj-`, and
    /// older `sk-`), Anthropic (`sk-ant-api03-`), DeepSeek (`sk-` and 32 hex), Kimi (`sk-` and
    /// 48 letters and digits), OpenRouter (`sk-or-v1-` and 64 hex).
    static let fakeKeys = [
        "sk-proj-TEST" + String(repeating: "0aB", count: 50),
        "sk-TEST" + String(repeating: "0aB", count: 16),
        "sk-ant-api03-TEST" + String(repeating: "0aB_", count: 23) + "-AA",
        "sk-" + String(repeating: "0f", count: 16),
        "sk-" + String(repeating: "0aB", count: 16),
        "sk-or-v1-" + String(repeating: "0f", count: 32),
    ]

    /// Model ids the listed providers document or list (Dec 2026), each preset's default,
    /// and local servers' tags.
    static let models = [
        "gpt-5", "gpt-5-mini", "gpt-4.1-mini", "o3", "o4-mini", "chatgpt-4o-latest", "gpt-4o-2024-08-06",
        "claude-opus-4-1-20250805", "claude-sonnet-4-5", "claude-haiku-4-5", "claude-opus-5",
        "deepseek-chat", "deepseek-reasoner", "deepseek-flash", "kimi-k3", "kimi-k2-0905-preview", "moonshot-v1-128k",
        "openai/gpt-4o", "anthropic/claude-sonnet-4.5", "meta-llama/llama-3.3-70b-instruct:free",
        "nousresearch/hermes-3-llama-3.1-405b", "llama3.2:latest", "qwen2.5-coder:32b",
        "hf.co/bartowski/Llama-3.2-3B-Instruct-GGUF:Q4_K_M", "lmstudio-community/meta-llama-3.1-8b-instruct-gguf",
        "test-model", "",
    ]

    @Test func aKeyInTheModelFieldIsRefused() {
        for k in Self.fakeKeys {
            #expect(ModelName.problem(k) == .looksLikeKey, "\(k.prefix(12))")
            #expect(ModelName.problem("  \(k)\n") == .looksLikeKey)
            #expect(ModelName.problem("Bearer \(k)") == .looksLikeKey)
            #expect(ModelName.problem(k.uppercased()) == .looksLikeKey)
        }
        #expect(ModelName.problem("gpt 5") == .hasSpaces)
        #expect(ModelName.problem("gpt-5\nmini") == .hasSpaces)
        #expect(ModelName.problem(String(repeating: "a-", count: 70)) == .tooLong)
    }

    @Test func everyModelIdIsAccepted() {
        for preset in ProviderPreset.allCases { #expect(ModelName.problem(preset.defaultModel) == nil, "\(preset)") }
        for m in Self.models { #expect(ModelName.problem(m) == nil, "\(m)") }
    }

    /// An id the provider itself listed is taken whatever it looks like (a long digest, a
    /// space, over 128 characters), unless it has a key's shape or holds the saved key
    /// (review of PR 35, F3). Typed, the same ids are refused.
    @Test func aListedModelIsAcceptedUnlessShapedLikeAKey() {
        let digest = "ft-model-" + String(repeating: "0a1b", count: 10)
        let spaced = "My fine-tuned model"
        let long = String(repeating: "model-", count: 25)
        let listed = [digest, spaced, long, Self.fakeKeys[0]]
        #expect(ModelName.problem(digest) == .looksLikeKey)
        #expect(ModelName.problem(spaced) == .hasSpaces && ModelName.problem(long) == .tooLong)
        for m in [digest, spaced, long] { #expect(ModelName.problem(m, listed: listed) == nil, "\(m)") }
        #expect(ModelName.problem(Self.fakeKeys[0], listed: listed) == .looksLikeKey)
        // A saved key without the `sk-` shape: refused typed, listed, or inside a value.
        let plain = "plainTESTkey0123"
        #expect(ModelName.problem(plain) == nil)
        #expect(ModelName.problem(plain, key: plain) == .looksLikeKey)
        let holding = "x/\(plain.lowercased())"
        #expect(ModelName.problem(holding, listed: [holding], key: plain) == .looksLikeKey)
        #expect(ModelName.problem("gpt-5", listed: ["gpt-5"], key: plain) == nil)
    }

    /// On a server on this Mac a typed name may hold spaces (users name their own models
    /// there); a cloud model's may not. A line break never.
    @Test func spacesAreTakenOnlyOnLocalServers() {
        #expect(ModelName.problem("My local model", spaces: true) == nil)
        #expect(ModelName.problem("My local model") == .hasSpaces)
        #expect(ModelName.problem("my\nmodel", spaces: true) == .hasSpaces)
        #expect(ModelName.problem("Bearer \(key)", spaces: true) == .looksLikeKey)
    }

    /// Code that builds a configuration without Settings can't send a key as the model:
    /// the request is refused before anything is sent, and the error doesn't repeat it.
    @Test func aKeyShapedModelIsNeverSent() async {
        for preset in [ProviderPreset.openAI, .anthropic, .ollama] {
            let (p, t) = adapter(preset, [.init(text: "")], model: key)
            let (_, error) = await run(p)
            #expect(kind(error) == "badRequest", "\(preset)")
            expectNoKey(in: error)
            do { _ = try await p.listModels() } catch { expectNoKey(in: error) }
            #expect(t.requests.isEmpty, "\(preset)")
        }
    }

    /// Review of R1, D1: a model that merely holds the key the request would send, with no
    /// word boundary before it (so not shaped like a key), in any letter case, is refused at
    /// send time; nothing is sent, and the error repeats neither the model nor the key.
    @Test func aModelHoldingTheKeyIsNeverSent() async {
        for model in ["gpt-4\(key)", "GPT-4\(key.uppercased())", "x\(key.lowercased())y"] {
            #expect(!KeyRedaction.hasKeyShape(model), "the shape alone misses \(model)")
            for preset in [ProviderPreset.openAI, .anthropic, .ollama] {
                let (p, t) = adapter(preset, [.init(text: "")], model: model)
                let (_, error) = await run(p)
                #expect(kind(error) == "badRequest", "\(preset)")
                #expect(
                    error as? ProviderError
                        == .badRequest("the model’s name holds the API key. Choose a model in Settings › AI"))
                expectNoKey(in: error)
                do {
                    _ = try await p.listModels()
                    Issue.record("listed models for \(preset)")
                } catch {
                    expectNoKey(in: error)
                }
                #expect(t.requests.isEmpty, "\(preset)")
            }
        }
        // A model that doesn't hold the key is still sent.
        let (p, t) = adapter(.openAI, [.init(text: Fixtures.openAIText)], model: "gpt-4o")
        #expect(await run(p).error == nil && t.requests.count == 1)
    }
}

// MARK: Token caps and time limits (OPN-318)

@Suite struct ProviderLimitsTests {
    /// Every streamed request carries a cap on the answer: OpenAI's `max_completion_tokens`,
    /// the other Chat Completions providers' `max_tokens`, never under 4,096; Anthropic's
    /// required `max_tokens`, the request's own.
    @Test func tokenLimitIsSent() async {
        for preset in [ProviderPreset.openAI, .deepSeek, .kimi, .openRouter, .ollama, .lmStudio, .anthropic] {
            for asked in [400, 4096, 10_000] {
                let (p, t) = adapter(preset, [.init(text: "")])
                _ = await run(p, ModelRequest(system: "s", messages: [.user("Hi")], maxTokens: asked))
                let b = sent(t)
                switch preset {
                case .anthropic: #expect(b["max_tokens"] as? Int == asked)
                case .openAI:
                    #expect(b["max_completion_tokens"] as? Int == max(asked, 4096) && b["max_tokens"] == nil)
                default:
                    #expect(b["max_tokens"] as? Int == max(asked, 4096), "\(preset)")
                    #expect(b["max_completion_tokens"] == nil, "\(preset)")
                }
            }
        }
    }

    /// The service's own limits, held on every path.
    @Test func theStandardLimitsAreTheServices() {
        #expect(ProviderTimeouts.standard.idle == .seconds(60) && ProviderTimeouts.standard.total == .seconds(600))
        #expect(OpenAICompatibleProvider.outputCap(400) == 4096)
    }

    /// A provider that never answers: the stream and the model list each end in
    /// `.timedOut` after four quiet quarters of the idle limit, not a hang. The test wakes
    /// the limit's waits itself, so nothing here depends on the clock.
    @Test(.timeLimit(.minutes(1))) func aSilentProviderTimesOut() async {
        for preset in [ProviderPreset.openAI, .anthropic] {
            let clock = TestSleeper()
            let silent = SilentTransport()
            let (p, _) = adapter(preset, [], transport: silent, timeouts: clock.timeouts)
            let streamed = Task { await run(p).error }
            for _ in 0..<4 { await clock.wake(.seconds(1)) }
            #expect(await streamed.value as? ProviderError == .timedOut, "\(preset)")
            let listed = Task { () -> (any Error)? in
                do {
                    _ = try await p.listModels()
                    return nil
                } catch { return error }
            }
            for _ in 0..<4 { await clock.wake(.seconds(1)) }
            #expect(await listed.value as? ProviderError == .timedOut, "\(preset)")
            #expect(silent.count == 2)
        }
    }

    /// A stream that stops in the middle keeps what arrived and then ends in `.timedOut`.
    @Test(.timeLimit(.minutes(1))) func aStallMidStreamTimesOut() async throws {
        let clock = TestSleeper()
        let held = StepTransport()
        let (p, _) = adapter(.openAI, [], transport: held, timeouts: clock.timeouts)
        var events = p.stream(hello).makeAsyncIterator()
        held.push(.head(status: 200, headers: [:]))
        held.push(event(#"{"choices":[{"index":0,"delta":{"content":"Hel"}}]}"#))
        // The piece has been read (a signal, not a wait): then nothing more comes.
        #expect(try await events.next() == .text("Hel"))
        for _ in 0..<5 { await clock.wake(.seconds(1)) }
        do {
            _ = try await events.next()
            Issue.record("the answer had no time limit")
        } catch {
            #expect(error as? ProviderError == .timedOut)
        }
    }

    /// A slow answer that keeps arriving isn't cut off by the idle limit.
    @Test(.timeLimit(.minutes(1))) func aSteadyStreamIsNotCutOff() async throws {
        let clock = TestSleeper()
        let held = StepTransport()
        let (p, _) = adapter(.openAI, [], transport: held, timeouts: clock.timeouts)
        var events = p.stream(hello).makeAsyncIterator()
        held.push(.head(status: 200, headers: [:]))
        for word in ["One ", "two ", "three"] {
            held.push(event(#"{"choices":[{"index":0,"delta":{"content":"\#(word)"}}]}"#))
            #expect(try await events.next() == .text(word))
            // Three quiet quarters: one short of the limit.
            for _ in 0..<3 { await clock.wake(.seconds(1)) }
        }
        held.push(event(#"{"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#))
        held.finish()
        #expect(try await events.next() == .finished(.stop))
        #expect(try await events.next() == nil)
    }

    /// An answer still arriving at the total limit ends in `.timedOut`.
    @Test(.timeLimit(.minutes(1))) func aLongAnswerHitsTheTotalLimit() async throws {
        let clock = TestSleeper()
        let held = StepTransport()
        let (p, _) = adapter(.anthropic, [], transport: held, timeouts: clock.timeouts)
        var events = p.stream(hello).makeAsyncIterator()
        held.push(.head(status: 200, headers: [:]))
        held.push(event(#"{"type":"ping"}"#))
        held.push(event(#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Long"}}"#))
        #expect(try await events.next() == .text("Long"))
        await clock.wake(.seconds(100))
        do {
            _ = try await events.next()
            Issue.record("the answer had no time limit")
        } catch {
            #expect(error as? ProviderError == .timedOut)
        }
    }
}

/// The time limits' waits, woken by the test: `wake(d)` returns once something waiting `d`
/// has been woken. A cancelled wait ends at once, as `Task.sleep` does.
final class TestSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    private var sleeping: [(id: Int, d: Duration, c: CheckedContinuation<Void, any Error>)] = []
    private var cancelled: Set<Int> = []
    private var waiters: [(d: Duration, w: CheckedContinuation<Void, Never>)] = []

    /// Idle 4 s (checked each second) and 100 s in all, waited on through this sleeper.
    var timeouts: ProviderTimeouts {
        ProviderTimeouts(idle: .seconds(4), total: .seconds(100), sleep: { try await self.sleep($0) })
    }

    func sleep(_ d: Duration) async throws {
        let id = lock.withLock {
            next += 1
            return next
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let (gone, waiter): (Bool, CheckedContinuation<Void, Never>?) = lock.withLock {
                    if cancelled.contains(id) { return (true, nil) }
                    sleeping.append((id, d, c))
                    guard let i = waiters.firstIndex(where: { $0.d == d }) else { return (false, nil) }
                    return (false, waiters.remove(at: i).w)
                }
                if gone { c.resume(throwing: CancellationError()) }
                waiter?.resume()
            }
        } onCancel: {
            let c: CheckedContinuation<Void, any Error>? = lock.withLock {
                cancelled.insert(id)
                guard let i = sleeping.firstIndex(where: { $0.id == id }) else { return nil }
                return sleeping.remove(at: i).c
            }
            c?.resume(throwing: CancellationError())
        }
    }

    /// Waits until something sleeps for `d`, then wakes it.
    func wake(_ d: Duration) async {
        await withCheckedContinuation { (w: CheckedContinuation<Void, Never>) in
            let ready: Bool = lock.withLock {
                if sleeping.contains(where: { $0.d == d }) { return true }
                waiters.append((d, w))
                return false
            }
            if ready { w.resume() }
        }
        let c: CheckedContinuation<Void, any Error>? = lock.withLock {
            guard let i = sleeping.firstIndex(where: { $0.d == d }) else { return nil }
            return sleeping.remove(at: i).c
        }
        c?.resume()
    }
}

/// A response the test sends piece by piece; it stays open until `finish`.
final class StepTransport: ProviderTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<TransportPart, any Error>.Continuation?
    private var early: [TransportPart] = []
    private var finished = false

    func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        AsyncThrowingStream { c in
            // Under the lock, so a part pushed meanwhile can't overtake these.
            lock.withLock {
                continuation = c
                for p in early { c.yield(p) }
                early = []
                if finished { c.finish() }
            }
        }
    }

    /// Sends a part now, or as soon as the request is made.
    func push(_ part: TransportPart) {
        lock.withLock {
            if let c = continuation { c.yield(part) } else { early.append(part) }
        }
    }

    func finish() {
        lock.withLock {
            finished = true
            continuation?.finish()
        }
    }
}
