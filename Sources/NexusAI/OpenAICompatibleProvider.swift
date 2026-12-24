import Foundation
import NexusCore

/// One adapter for every server that speaks OpenAI's Chat Completions (OPN-121): OpenAI,
/// DeepSeek, Kimi, OpenRouter, and local servers such as Ollama and LM Studio. Requests
/// stream (`stream: true`); tool calls arrive in pieces by `index` and are passed on whole.
struct OpenAICompatibleProvider: ModelProvider, ModelLister {
    public var config: ProviderConfig
    public var allowList: HostAllowList
    public var transport: any ProviderTransport
    public var key: @Sendable () -> String?
    /// How long a request may stall or run (OPN-318).
    var timeouts = ProviderTimeouts.standard

    public init(
        _ config: ProviderConfig, allowList: HostAllowList, transport: any ProviderTransport,
        key: @escaping @Sendable () -> String?
    ) {
        self.config = config
        self.allowList = allowList
        self.transport = transport
        self.key = key
    }

    public var id: ProviderID { config.id }
    public var name: String { config.name }
    public var locality: ProviderLocality { config.locality }
    public var capabilities: AICapabilities { config.preset.capabilities }
    /// Ready once set up; a missing key or model is explained by the request itself.
    public var availability: AIAvailability { .ready }

    func headers(_ key: String?) -> [String: String] {
        var h = ["Content-Type": "application/json", "Accept": "text/event-stream"]
        if let key, !key.isEmpty { h["Authorization"] = "Bearer \(key)" }
        return h
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let secret = self.key()
        let call: ProviderHTTPRequest
        do {
            let (url, host) = try ProviderHTTP.checked(
                config, path: "/chat/completions", allowList: allowList, key: secret)
            guard !config.model.isEmpty else { throw ProviderError.badRequest("choose a model in Settings › AI") }
            call = ProviderHTTPRequest(
                "POST", url, headers: headers(secret), body: ProviderHTTP.json(Self.body(request, config: config)),
                allowedHosts: [host], purpose: "AI: \(config.name)")
        } catch {
            let failure = ProviderError.redacted(error, secret)
            return AsyncThrowingStream { $0.finish(throwing: failure) }
        }
        let events = ProviderHTTP.events(transport, call, timeouts: timeouts) {
            Self.failure(status: $0, headers: $1, body: $2)
        }
        return AsyncThrowingStream { c in
            let task = Task {
                var state = StreamState()
                do {
                    for try await e in events {
                        for m in try state.take(e) { c.yield(m) }
                    }
                    for m in try state.finish() { c.yield(m) }
                    c.finish()
                } catch {
                    // Every error leaves without the key this request sent (review F5).
                    c.finish(throwing: ProviderError.redacted(error, secret))
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    /// The models the server offers (`GET {base}/models`), for Settings › AI's picker.
    public func listModels() async throws -> [String] {
        let secret = self.key()
        return try await ProviderHTTP.redacting(secret) {
            let (url, host) = try ProviderHTTP.checked(config, path: "/models", allowList: allowList, key: secret)
            var h = headers(secret)
            h["Accept"] = "application/json"
            let r = try await ProviderHTTP.data(
                transport,
                ProviderHTTPRequest("GET", url, headers: h, allowedHosts: [host], purpose: "AI: \(config.name)"),
                timeouts: timeouts)
            guard (200..<300).contains(r.status) else {
                throw Self.failure(status: r.status, headers: r.headers, body: r.body)
            }
            let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]
            let ids = (o?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            return ids.sorted()
        }
    }

    /// The models Ollama runs in the cloud (`GET /api/tags`, beside the `/v1` its Chat
    /// Completions are under): those listed with a `remote_model` or `remote_host` (D742).
    /// Asked only of a server on this device; nil for one that documents no mark. A request may
    /// be waiting for the answer, so the server gets seconds, not a stream's minute.
    func cloudMarks() async throws -> CloudMarks? {
        guard config.preset.marksCloudModels, config.locality == .loopback, var base = config.url?.absoluteString
        else { return nil }
        if base.hasSuffix("/v1") { base = String(base.dropLast(3)) }
        var root = config
        root.baseURL = base
        var limits = timeouts
        limits.idle = min(limits.idle, .seconds(5))
        limits.total = min(limits.total, .seconds(10))
        let (quick, secret) = (limits, self.key())
        return try await ProviderHTTP.redacting(secret) {
            let (url, host) = try ProviderHTTP.checked(root, path: "/api/tags", allowList: allowList, key: secret)
            var h = headers(secret)
            h["Accept"] = "application/json"
            let r = try await ProviderHTTP.data(
                transport,
                ProviderHTTPRequest("GET", url, headers: h, allowedHosts: [host], purpose: "AI: \(config.name)"),
                timeouts: quick)
            guard (200..<300).contains(r.status) else {
                throw Self.failure(status: r.status, headers: r.headers, body: r.body)
            }
            guard let marks = CloudMarks(tags: r.body) else { throw ProviderError.malformedStream("not a model list") }
            return marks
        }
    }

    /// OpenRouter's key check (`GET {base}/key`): its model list is public, so a wrong key
    /// would still list models. Sends only the key, to the provider's own host.
    func verifyKey() async throws {
        guard let path = config.preset.keyCheckPath else { return }
        let secret = self.key()
        try await ProviderHTTP.redacting(secret) {
            let (url, host) = try ProviderHTTP.checked(config, path: path, allowList: allowList, key: secret)
            var h = headers(secret)
            h["Accept"] = "application/json"
            let r = try await ProviderHTTP.data(
                transport,
                ProviderHTTPRequest("GET", url, headers: h, allowedHosts: [host], purpose: "AI: \(config.name)"),
                limit: 1 << 20, timeouts: timeouts)
            guard (200..<300).contains(r.status) else {
                throw Self.failure(status: r.status, headers: r.headers, body: r.body)
            }
        }
    }

    // MARK: Request

    static func body(_ r: ModelRequest, config: ProviderConfig) -> [String: Any] {
        var messages: [[String: Any]] = []
        if !r.system.isEmpty { messages.append(["role": "system", "content": r.system]) }
        for m in r.messages {
            switch m.role {
            case .user: messages.append(["role": "user", "content": m.text])
            case .assistant:
                var o: [String: Any] = ["role": "assistant", "content": m.text.isEmpty ? NSNull() : m.text]
                if !m.toolCalls.isEmpty {
                    o["tool_calls"] = m.toolCalls.map { c -> [String: Any] in
                        ["id": c.id, "type": "function", "function": ["name": c.name, "arguments": c.arguments]]
                    }
                }
                messages.append(o)
            case .tool: messages.append(["role": "tool", "tool_call_id": m.toolCallID ?? "", "content": m.text])
            }
        }
        var body: [String: Any] = ["model": config.model, "stream": true, "messages": messages]
        body[config.preset.tokenLimitField] = outputCap(r.maxTokens)
        if config.preset.streamsUsage { body["stream_options"] = ["include_usage": true] }
        if !r.tools.isEmpty {
            body["tools"] = r.tools.map { t -> [String: Any] in
                let function: [String: Any] = [
                    "name": t.name, "description": t.description, "parameters": t.parameters.foundation,
                ]
                return ["type": "function", "function": function]
            }
            switch (config.preset.forcing, r.toolChoice) {
            case (.omit, _): break
            case (_, .none): body["tool_choice"] = "none"
            case (.named, .named(let n)):
                body["tool_choice"] = ["type": "function", "function": ["name": n]] as [String: Any]
            case (.named, .required): body["tool_choice"] = "required"
            default: body["tool_choice"] = "auto"
            }
        }
        return body
    }

    /// The cap on an answer's tokens (OPN-318): the request's own, but never under 4,096.
    /// Reasoning models (OpenAI's, and DeepSeek's and Kimi's thinking modes) count their
    /// thinking in it, so a feature that asks for a short answer (400 tokens for ghost ideas)
    /// still leaves them room to think. It stays within every listed provider's documented
    /// output limit (DeepSeek's non-thinking model allows 8,192): the cap ends a runaway
    /// answer, it doesn't shape one.
    static func outputCap(_ maxTokens: Int) -> Int { max(maxTokens, 4096) }

    // MARK: Errors (OPN-161)

    /// An HTTP error, or an error object in the stream.
    static func failure(status: Int, headers: [String: String], body: Data) -> ProviderError {
        let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let e = o?["error"] as? [String: Any]
        let message =
            (e?["message"] as? String) ?? (o?["message"] as? String) ?? (e == nil ? (o?["error"] as? String) : nil)
        let code = e?["code"].map { "\($0)" } ?? ""
        let type = (e?["type"] as? String) ?? ""
        return failure(status: status, headers: headers, message: message ?? "", code: code, type: type)
    }

    static func failure(status: Int, headers: [String: String], message: String, code: String, type: String)
        -> ProviderError
    {
        let all = "\(message) \(code) \(type)".lowercased()
        let context = ["context_length", "context length", "context window", "maximum context", "too many tokens"]
        if [400, 413, 422].contains(status), context.contains(where: { all.contains($0) }) { return .contextTooLong }
        switch status {
        case 401, 403: return .badKey
        case 402: return .usageLimit(ProviderHTTP.short(message))
        case 413: return .contextTooLong
        case 429:
            let usage = ["quota", "billing", "balance", "credits", "spend"]
            return usage.contains(where: { all.contains($0) })
                ? .usageLimit(ProviderHTTP.short(message))
                : .rateLimited(retryAfter: ProviderHTTP.retryAfter(headers))
        case 503, 529: return .overloaded
        case 500...599: return .server(status)
        default: return .badRequest(ProviderHTTP.short(message))
        }
    }

    // MARK: Stream

    /// Reads `chat.completion.chunk`s: text deltas, tool-call pieces by `index`, the finish
    /// reason, usage, and an error object (OpenRouter's mid-stream errors).
    struct StreamState {
        var calls: [Int: (id: String, name: String, arguments: String)] = [:]
        var finishReason: FinishReason?
        var refused = false
        var done = false

        mutating func take(_ e: SSEEvent) throws -> [ModelEvent] {
            let data = e.data.trimmingCharacters(in: .whitespaces)
            if data == "[DONE]" {
                done = true
                return []
            }
            if data.isEmpty { return [] }
            guard let o = ProviderHTTP.object(data) else { throw ProviderError.malformedStream("unreadable chunk") }
            if let err = o["error"] as? [String: Any] {
                let code = err["code"].map { "\($0)" } ?? ""
                let status = Int(code) ?? ((err["status"] as? Int) ?? 500)
                throw OpenAICompatibleProvider.failure(
                    status: status, headers: [:], message: (err["message"] as? String) ?? "", code: code,
                    type: (err["type"] as? String) ?? "")
            }
            var out: [ModelEvent] = []
            for choice in o["choices"] as? [[String: Any]] ?? [] where (choice["index"] as? Int ?? 0) == 0 {
                let delta = choice["delta"] as? [String: Any] ?? [:]
                if let t = delta["content"] as? String, !t.isEmpty { out.append(.text(t)) }
                // A refusal is the model's answer: show it, and finish as refused.
                if let t = delta["refusal"] as? String, !t.isEmpty {
                    out.append(.text(t))
                    refused = true
                }
                for (n, piece) in (delta["tool_calls"] as? [[String: Any]] ?? []).enumerated() {
                    let i = piece["index"] as? Int ?? n
                    var call = calls[i] ?? (id: "", name: "", arguments: "")
                    if let id = piece["id"] as? String, !id.isEmpty { call.id = id }
                    let f = piece["function"] as? [String: Any] ?? [:]
                    if let name = f["name"] as? String, !name.isEmpty { call.name = name }
                    if let a = f["arguments"] as? String { call.arguments += a }
                    calls[i] = call
                }
                if let r = choice["finish_reason"] as? String {
                    switch r {
                    case "stop": finishReason = .stop
                    case "length": finishReason = .length
                    case "tool_calls", "function_call": finishReason = .toolCalls
                    case "content_filter": finishReason = .refused
                    case "error": throw ProviderError.server(502)
                    default: finishReason = .other(r)
                    }
                }
                if let u = choice["usage"] as? [String: Any] { out.append(Self.usage(u)) }
            }
            if let u = o["usage"] as? [String: Any] { out.append(Self.usage(u)) }
            return out
        }

        static func usage(_ u: [String: Any]) -> ModelEvent {
            .usage(input: u["prompt_tokens"] as? Int, output: u["completion_tokens"] as? Int)
        }

        /// The tool calls, whole, and the finish. A stream that ends with neither `[DONE]` nor
        /// a finish reason was cut off.
        mutating func finish() throws -> [ModelEvent] {
            guard done || finishReason != nil else { throw ProviderError.malformedStream("the answer stopped early") }
            var out: [ModelEvent] = calls.keys.sorted().compactMap { i -> ModelEvent? in
                guard let c = calls[i], !c.name.isEmpty else { return nil }
                let id = c.id.isEmpty ? "call_\(i)" : c.id
                return .toolCall(ToolCall(id: id, name: c.name, arguments: c.arguments.isEmpty ? "{}" : c.arguments))
            }
            out.append(.finished(refused ? .refused : finishReason ?? (calls.isEmpty ? .stop : .toolCalls)))
            return out
        }
    }
}
