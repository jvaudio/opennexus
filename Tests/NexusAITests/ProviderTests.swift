import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

/// The model provider layer (OPN-120 to OPN-122, OPN-127), run against recorded responses:
/// nothing here touches the network.
private func provider(
    _ preset: ProviderPreset, base: String? = nil, model: String = "test-model", key: String? = "sk-test",
    allow: HostAllowList = HostAllowList(), _ responses: [RecordedTransport.Response]
) -> (any ModelProvider, RecordedTransport) {
    let t = RecordedTransport(responses)
    let id = ProviderID(rawValue: preset.rawValue)
    let config = ProviderConfig(id: id, preset: preset, baseURL: base, model: model)
    let p: any ModelProvider =
        preset.api == .messages
        ? AnthropicProvider(config, allowList: allow, transport: t, key: { key })
        : OpenAICompatibleProvider(config, allowList: allow, transport: t, key: { key })
    return (p, t)
}

private let hello = ModelRequest(system: "Be brief.", messages: [.user("Hi")])

private func events(_ p: any ModelProvider, _ r: ModelRequest = hello) async -> (
    events: [ModelEvent], error: ProviderError?
) {
    var out: [ModelEvent] = []
    do {
        for try await e in p.stream(r) { out.append(e) }
        return (out, nil)
    } catch {
        return (out, error as? ProviderError)
    }
}

private func body(_ t: RecordedTransport, _ i: Int = 0) -> [String: Any] {
    guard t.requests.indices.contains(i) else { return [:] }
    return (try? JSONSerialization.jsonObject(with: t.requests[i].body)) as? [String: Any] ?? [:]
}

private func text(_ es: [ModelEvent]) -> String {
    es.reduce(into: "") { s, e in if case .text(let t) = e { s += t } }
}

private func calls(_ es: [ModelEvent]) -> [ToolCall] {
    es.compactMap { e -> ToolCall? in
        guard case .toolCall(let c) = e else { return nil }
        return c
    }
}

private let weather = ToolSpec(
    name: "get_weather", description: "Get the weather",
    parameters: .schema(["location": .text("A city")]))

// MARK: Server-sent events

@Suite struct SSEParserTests {
    @Test func eventsSurviveAnySplit() {
        let stream = "event: a\r\ndata: one\r\ndata: two\r\n\r\n: a comment\n\nevent:b\ndata:{\"x\":\"é\"}\n\n"
        let bytes = Array(stream.utf8)
        // Every piece size, so CRLFs and the two bytes of "é" are split every way.
        for size in 1...bytes.count {
            var parser = SSEParser()
            var out: [SSEEvent] = []
            for start in stride(from: 0, to: bytes.count, by: size) {
                out += parser.feed(Data(bytes[start..<min(start + size, bytes.count)]))
            }
            #expect(
                out == [SSEEvent(event: "a", data: "one\ntwo"), SSEEvent(event: "b", data: "{\"x\":\"é\"}")],
                "piece size \(size)")
        }
    }

    @Test func anUnfinishedEventIsNotDispatched() {
        var parser = SSEParser()
        let first = parser.feed(Data("data: half".utf8))
        let second = parser.feed(Data("\n".utf8))
        let third = parser.feed(Data("\n".utf8))
        #expect(first.isEmpty && second.isEmpty)
        #expect(third == [SSEEvent(data: "half")])
    }
}

// MARK: OpenAI-compatible (OPN-121)

@Suite struct OpenAICompatibleTests {
    @Test func requestShape() async throws {
        let oslo = #"{"location":"Oslo"}"#
        let (p, t) = provider(.openAI, [.init(text: Fixtures.openAIText)])
        let r = ModelRequest(
            system: "Be brief.",
            messages: [
                .user("Weather?"),
                .assistant("", toolCalls: [ToolCall(id: "call_1", name: "get_weather", arguments: oslo)]),
                .toolResult("call_1", "4°C"),
            ], tools: [weather], toolChoice: .named("get_weather"))
        _ = await events(p, r)
        let req = try #require(t.requests.first)
        #expect(req.method == "POST" && req.url.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(req.headers["Authorization"] == "Bearer sk-test" && req.headers["Accept"] == "text/event-stream")
        #expect(req.allowedHosts == ["api.openai.com"] && req.purpose == "AI: OpenAI")
        let b = body(t)
        #expect(b["model"] as? String == "test-model" && b["stream"] as? Bool == true)
        #expect((b["stream_options"] as? [String: Bool])?["include_usage"] == true)
        #expect(b["temperature"] == nil && b["max_tokens"] == nil)
        let messages = try #require(b["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["system", "user", "assistant", "tool"])
        #expect(messages[0]["content"] as? String == "Be brief.")
        let call = try #require((messages[2]["tool_calls"] as? [[String: Any]])?.first)
        #expect(call["id"] as? String == "call_1" && call["type"] as? String == "function")
        #expect((call["function"] as? [String: String])?["arguments"] == #"{"location":"Oslo"}"#)
        #expect(messages[3]["tool_call_id"] as? String == "call_1" && messages[3]["content"] as? String == "4°C")
        let tool = try #require((b["tools"] as? [[String: Any]])?.first)
        let f = try #require(tool["function"] as? [String: Any])
        #expect(tool["type"] as? String == "function" && f["name"] as? String == "get_weather")
        #expect(((f["parameters"] as? [String: Any])?["required"] as? [String]) == ["location"])
        let choice = try #require(b["tool_choice"] as? [String: Any])
        #expect((choice["function"] as? [String: String])?["name"] == "get_weather")
    }

    @Test func streamsText() async {
        let (p, _) = provider(.openAI, [.init(text: Fixtures.openAIText, pieceSize: 5)])
        let (es, error) = await events(p)
        #expect(error == nil)
        #expect(es.filter { if case .text = $0 { true } else { false } } == [.text("Hello"), .text(", wörld")])
        #expect(es.contains(.usage(input: 12, output: 3)))
        #expect(es.last == .finished(.stop))
    }

    @Test func streamsAToolCallWhole() async {
        let args = #"{"location": "San Francisco, CA", "unit": "celsius"}"#
        let (p, _) = provider(.kimi, [.init(text: Fixtures.openAIToolCall("get_weather", args), pieceSize: 13)])
        let (es, error) = await events(p, ModelRequest(system: "", messages: [.user("Weather?")], tools: [weather]))
        #expect(error == nil)
        #expect(calls(es) == [ToolCall(id: "call_abc", name: "get_weather", arguments: args)])
        #expect(calls(es).first?.object?["unit"] as? String == "celsius")
        #expect(es.last == .finished(.toolCalls))
    }

    /// OPN-161: bad key, rate limit, usage limit, context too long, overload, server errors.
    @Test func mapsErrors() async {
        let cases: [(RecordedTransport.Response, ProviderError)] = [
            (.init(status: 401, text: Fixtures.openAI401), .badKey),
            (.init(status: 403, text: "{}"), .badKey),
            (
                .init(status: 429, headers: ["retry-after": "20"], text: Fixtures.openAIRate),
                .rateLimited(retryAfter: 20)
            ),
            (.init(status: 429, text: Fixtures.openAIRate), .rateLimited(retryAfter: nil)),
            (
                .init(status: 429, text: Fixtures.openAIQuota),
                .usageLimit("You exceeded your current quota, please check your plan and billing details.")
            ),
            (.init(status: 402, text: Fixtures.deepSeek402), .usageLimit("Insufficient Balance")),
            (.init(status: 400, text: Fixtures.openAIContext), .contextTooLong),
            (.init(status: 400, text: #"{"error":{"message":"Unknown model"}}"#), .badRequest("Unknown model")),
            (.init(status: 500, text: "Internal error"), .server(500)),
            (.init(status: 502, text: ""), .server(502)),
            (.init(status: 503, text: ""), .overloaded),
        ]
        for (response, expected) in cases {
            let (p, _) = provider(.deepSeek, [response])
            let (es, error) = await events(p)
            #expect(error == expected, "\(response.status)")
            #expect(es.isEmpty)
        }
    }

    /// A limit can arrive mid-stream (OpenRouter sends an error object after a 200): the text
    /// so far is delivered, then the error.
    @Test func midStreamLimit() async {
        let (p, _) = provider(.openRouter, [.init(text: Fixtures.openRouterMidStreamLimit)])
        let (es, error) = await events(p)
        #expect(text(es) == "Partial")
        #expect(error == .rateLimited(retryAfter: nil))
    }

    @Test func brokenStreams() async {
        let (cut, _) = provider(.openAI, [.init(text: Fixtures.openAICutOff)])
        let cutOff = await events(cut)
        #expect(text(cutOff.events) == "Half an ans" && cutOff.error == .malformedStream("the answer stopped early"))
        let (bad, _) = provider(.openAI, [.init(text: Fixtures.openAIMalformed)])
        #expect(await events(bad).error == .malformedStream("unreadable chunk"))
        let (dropped, _) = provider(
            .openAI, [.init(status: 200, chunks: [Data("data: {}\n\n".utf8)], failure: .unreachable("reset"))])
        #expect(await events(dropped).error == .unreachable("reset"))
    }

    /// OPN-160: each provider's endpoint and quirks.
    @Test func presets() async throws {
        #expect(ProviderPreset.deepSeek.baseURL == "https://api.deepseek.com")
        #expect(ProviderPreset.kimi.baseURL == "https://api.moonshot.ai/v1")
        #expect(ProviderPreset.openRouter.baseURL == "https://openrouter.ai/api/v1")
        #expect(ProviderPreset.ollama.baseURL == "http://localhost:11434/v1")
        #expect(ProviderPreset.deepSeek.defaultModel == "deepseek-flash")
        #expect(ProviderPreset.kimi.defaultModel == "kimi-k3")
        let r = ModelRequest(
            system: "", messages: [.user("Weather?")], tools: [weather], toolChoice: .named("get_weather"))
        // DeepSeek refuses a named choice in thinking mode: "auto", and the prompt asks.
        let (ds, dt) = provider(.deepSeek, [.init(text: Fixtures.openAIText)])
        _ = await events(ds, r)
        #expect(body(dt)["tool_choice"] as? String == "auto")
        #expect(dt.requests.first?.url.absoluteString == "https://api.deepseek.com/chat/completions")
        // Ollama: no tool_choice, no key needed, loopback over plain HTTP.
        let (ol, ot) = provider(.ollama, key: nil, [.init(text: Fixtures.openAIText)])
        #expect(ol.locality == .loopback)
        let (_, error) = await events(ol, r)
        #expect(error == nil)
        #expect(body(ot)["tool_choice"] == nil && body(ot)["tools"] != nil)
        let req = try #require(ot.requests.first)
        #expect(req.headers["Authorization"] == nil && req.allowedHosts == ["localhost"])
        // LM Studio doesn't promise usage in streams.
        let (lm, lt) = provider(.lmStudio, key: nil, [.init(text: Fixtures.openAIText)])
        _ = await events(lm)
        #expect(body(lt)["stream_options"] == nil)
    }

    @Test func listsModels() async throws {
        let list = #"{"object":"list","data":[{"id":"kimi-k3"},{"id":"kimi-k3.1-pro"}]}"#
        let t = RecordedTransport([.init(text: list)])
        let p = OpenAICompatibleProvider(
            ProviderConfig(id: "kimi", preset: .kimi), allowList: HostAllowList(), transport: t, key: { "sk" })
        #expect(try await p.listModels() == ["kimi-k3", "kimi-k3.1-pro"])
        #expect(t.requests.first?.method == "GET" && t.requests.first?.url.path() == "/v1/models")
    }
}

// MARK: Anthropic (OPN-122)

@Suite struct AnthropicTests {
    @Test func requestShape() async throws {
        let (p, t) = provider(.anthropic, [.init(text: Fixtures.anthropicToolUse)])
        let r = ModelRequest(
            system: "Be brief.",
            messages: [
                .user("Weather in two cities?"),
                .assistant(
                    "Checking.",
                    toolCalls: [
                        ToolCall(id: "toolu_1", name: "get_weather", arguments: #"{"location":"Oslo"}"#),
                        ToolCall(id: "toolu_2", name: "get_weather", arguments: #"{"location":"Rome"}"#),
                    ]),
                .toolResult("toolu_1", "4°C"), .toolResult("toolu_2", "unknown city", isError: true),
            ], tools: [weather], toolChoice: .named("get_weather"), maxTokens: 1024)
        _ = await events(p, r)
        let req = try #require(t.requests.first)
        #expect(req.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(req.headers["x-api-key"] == "sk-test" && req.headers["anthropic-version"] == "2026-10-21")
        #expect(req.headers["Authorization"] == nil && req.allowedHosts == ["api.anthropic.com"])
        let b = body(t)
        #expect(b["model"] as? String == "test-model" && b["max_tokens"] as? Int == 1024)
        #expect(b["system"] as? String == "Be brief." && b["stream"] as? Bool == true && b["temperature"] == nil)
        let messages = try #require(b["messages"] as? [[String: Any]])
        // The two results go back in one user turn.
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user"])
        let blocks = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(blocks.map { $0["type"] as? String } == ["text", "tool_use", "tool_use"])
        #expect((blocks[1]["input"] as? [String: String])?["location"] == "Oslo")
        let results = try #require(messages[2]["content"] as? [[String: Any]])
        #expect(results.map { $0["tool_use_id"] as? String } == ["toolu_1", "toolu_2"])
        #expect(results.map { $0["is_error"] as? Bool } == [false, true])
        let tool = try #require((b["tools"] as? [[String: Any]])?.first)
        #expect(tool["name"] as? String == "get_weather" && tool["input_schema"] is [String: Any])
        #expect(b["tool_choice"] as? [String: String] == ["type": "tool", "name": "get_weather"])
    }

    /// The tool-use stream from Anthropic's documentation.
    @Test func streamsTextAndToolUse() async {
        let (p, _) = provider(.anthropic, [.init(text: Fixtures.anthropicToolUse, pieceSize: 17)])
        let (es, error) = await events(p)
        #expect(error == nil)
        #expect(text(es) == "Okay, let's check the weather for San Francisco, CA:")
        let call = calls(es)
        #expect(call.map(\.id) == ["toolu_01T1x1fJ34qAmk2tNTrN7Up6"] && call.map(\.name) == ["get_weather"])
        #expect(call.first?.object?["location"] as? String == "San Francisco, CA")
        #expect(es.contains(.usage(input: 472, output: nil)) && es.contains(.usage(input: nil, output: 89)))
        #expect(es.last == .finished(.toolCalls))
    }

    @Test func mapsErrors() async {
        let cases: [(RecordedTransport.Response, ProviderError)] = [
            (.init(status: 401, text: Fixtures.anthropicError("authentication_error", "invalid x-api-key")), .badKey),
            (
                .init(
                    status: 429, headers: ["retry-after": "30"],
                    text: Fixtures.anthropicError("rate_limit_error", "Too many requests")),
                .rateLimited(retryAfter: 30)
            ),
            (
                .init(status: 402, text: Fixtures.anthropicError("billing_error", "Payment required")),
                .usageLimit("Payment required")
            ),
            (
                .init(
                    status: 400, text: Fixtures.anthropicError("invalid_request_error", "prompt is too long: 210000")),
                .contextTooLong
            ),
            (.init(status: 413, text: Fixtures.anthropicError("request_too_large", "Too large")), .contextTooLong),
            (.init(status: 529, text: Fixtures.anthropicError("overloaded_error", "Overloaded")), .overloaded),
            (.init(status: 500, text: Fixtures.anthropicError("api_error", "Internal")), .server(500)),
        ]
        for (response, expected) in cases {
            let (p, _) = provider(.anthropic, [response])
            #expect(await events(p).error == expected, "\(response.status)")
        }
    }

    @Test func midStreamErrors() async {
        let (busy, _) = provider(.anthropic, [.init(text: Fixtures.anthropicMidStreamOverloaded)])
        let overloaded = await events(busy)
        #expect(text(overloaded.events) == "Partly" && overloaded.error == .overloaded)
        let (limited, _) = provider(.anthropic, [.init(text: Fixtures.anthropicMidStreamRateLimit)])
        #expect(await events(limited).error == .rateLimited(retryAfter: nil))
        let (cut, _) = provider(.anthropic, [.init(text: Fixtures.anthropicCutOff)])
        let cutOff = await events(cut)
        #expect(text(cutOff.events) == "Half" && cutOff.error == .malformedStream("the answer stopped early"))
    }
}

// MARK: Hosts and keys (OPN-127)

@Suite struct ProviderHostTests {
    @Test func aTypedAddressNeedsTheUsersAllowance() async throws {
        // An OpenRouter-style address the user typed: refused, and nothing sent, until allowed.
        let (p, t) = provider(.openAICompatible, base: "https://llm.example.com/v1", [.init(text: Fixtures.openAIText)])
        #expect(await events(p).error == .hostNotAllowed("llm.example.com"))
        #expect(t.requests.isEmpty)
        var allow = HostAllowList()
        let allowed = allow.allow(URL(string: "https://llm.example.com/v1")!)
        #expect(allowed)
        let (q, u) = provider(
            .openAICompatible, base: "https://llm.example.com/v1", allow: allow, [.init(text: Fixtures.openAIText)])
        #expect(await events(q).error == nil)
        #expect(u.requests.first?.allowedHosts == ["llm.example.com"])
        // A built-in provider pointed somewhere else is refused too.
        let (moved, m) = provider(.openAI, base: "https://proxy.example.net/v1", [.init(text: Fixtures.openAIText)])
        #expect(await events(moved).error == .hostNotAllowed("proxy.example.net"))
        #expect(m.requests.isEmpty)
        allow.remove("LLM.example.com")
        #expect(allow.allowed.isEmpty)
    }

    @Test func plainHTTPOnlyToThisMac() async {
        var allow = HostAllowList()
        let allowed = allow.allow(URL(string: "http://llm.example.com/v1")!)
        #expect(!allowed, "plain HTTP elsewhere can't be allowed")
        #expect(allow.allowed.isEmpty)
        for local in ["http://localhost:1234/v1", "http://127.0.0.1:8080/v1"] {
            let (p, t) = provider(.openAICompatible, base: local, key: nil, [.init(text: Fixtures.openAIText)])
            #expect(await events(p).error == nil, "\(local)")
            #expect(t.requests.count == 1)
            #expect(p.locality == .loopback)
        }
    }

    @Test func aMissingKeySendsNothing() async {
        let (p, t) = provider(.openAI, key: nil, [.init(text: Fixtures.openAIText)])
        #expect(await events(p).error == .noKey)
        let (a, at) = provider(.anthropic, key: "", [.init(text: Fixtures.anthropicToolUse)])
        #expect(await events(a).error == .noKey)
        #expect(t.requests.isEmpty && at.requests.isEmpty)
    }

    /// The network's master switch: off, only this Mac is reachable.
    @Test func theGateRefusesRemoteHostsWhileOff() async {
        let base = RecordedTransport([.init(text: Fixtures.openAIText), .init(text: Fixtures.openAIText)])
        let gated = GatedTransport(base) { false }
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "m")
        let remote = OpenAICompatibleProvider(config, allowList: HostAllowList(), transport: gated, key: { "sk" })
        if case .unreachable? = await events(remote).error {} else { Issue.record("not refused") }
        #expect(base.requests.isEmpty)
        let local = OpenAICompatibleProvider(
            ProviderConfig(id: "ollama", preset: .ollama, model: "m"), allowList: HostAllowList(), transport: gated,
            key: { nil })
        #expect(await events(local).error == nil)
        #expect(base.requests.count == 1)
    }

    @Test func providersAreOffUntilTurnedOn() {
        let config = ProviderConfig(id: "openai", preset: .openAI)
        #expect(!config.enabled && config.keyAccount == "ai.openai")
        let t = RecordedTransport([])
        #expect(ProviderFactory.make(config, allowList: HostAllowList(), transport: t, key: { "sk" }) == nil)
        var on = config
        on.enabled = true
        let none = HostAllowList()
        #expect(ProviderFactory.make(on, allowList: none, transport: t, key: { "sk" }) is OpenAICompatibleProvider)
        let claude = ProviderConfig(id: "claude", preset: .anthropic, enabled: true)
        #expect(ProviderFactory.make(claude, allowList: none, transport: t, key: { "sk" }) is AnthropicProvider)
    }
}
