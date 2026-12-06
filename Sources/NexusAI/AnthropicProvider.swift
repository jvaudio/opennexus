import Foundation
import NexusCore

/// Claude models through Anthropic's Messages API (OPN-122): `POST {base}/v1/messages` with
/// `stream: true`. Text arrives as `text_delta`s; a tool call's input arrives as
/// `input_json_delta` pieces and is passed on whole at its `content_block_stop`.
struct AnthropicProvider: ModelProvider, ModelLister {
    /// The API version every request names. 2026-10-21 removed `temperature`, `top_p` and
    /// `top_k`, which OpenNexus never sends.
    public static let apiVersion = "2026-10-21"
    /// The model list's pages (OPN-318): 1,000 models a page, the most the API gives, and
    /// at most 50 pages, far more than any real list, so a server that never says the list
    /// is done can't keep the request going.
    static let modelPageSize = 1000
    static let maxModelPages = 50
    /// The longest `last_id` sent back as `after_id`; a model id is a few dozen characters.
    static let maxCursorBytes = 512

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
    public var capabilities: AICapabilities {
        AICapabilities(streaming: true, tools: true, images: true, structuredOutput: true, contextTokens: 200_000)
    }
    public var availability: AIAvailability { .ready }

    func headers(_ key: String?, accept: String = "text/event-stream") -> [String: String] {
        [
            "x-api-key": key ?? "", "anthropic-version": Self.apiVersion, "Content-Type": "application/json",
            "Accept": accept,
        ]
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let secret = self.key()
        let call: ProviderHTTPRequest
        do {
            let (url, host) = try ProviderHTTP.checked(
                config, path: "/v1/messages", allowList: allowList, key: secret)
            guard !config.model.isEmpty else { throw ProviderError.badRequest("choose a model in Settings › AI") }
            let body = ProviderHTTP.json(Self.body(request, model: config.model))
            call = ProviderHTTPRequest(
                "POST", url, headers: headers(secret), body: body, allowedHosts: [host], purpose: "AI: \(config.name)")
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

    /// The models the key can use (`GET {base}/v1/models`), for Settings › AI's picker, every
    /// page of them (OPN-318): while a page says `has_more`, the next is asked for with
    /// `after_id` set to its `last_id`, as a query value only. Checked Dec 5, 2026:
    /// https://platform.claude.com/docs/en/api/models/list
    /// A list that doesn't end (`has_more` without a new `last_id` of at most
    /// `maxCursorBytes`, or more than `maxModelPages`) fails rather than loops; so does a
    /// page, the first or a later one, that isn't a JSON object with a `data` list; an id listed
    /// twice is kept once; and all its pages together are held to the
    /// one answer's limit (`ProviderHTTP.maxResponseBytes`).
    public func listModels() async throws -> [String] {
        let secret = self.key()
        return try await ProviderHTTP.redacting(secret) {
            var ids: [String] = []
            var cursor: String?
            var cursors: Set<String> = []
            var seen: Set<String> = []
            var budget = ProviderHTTP.maxResponseBytes
            for _ in 0..<Self.maxModelPages {
                var query = [("limit", String(Self.modelPageSize))]
                if let cursor { query.append(("after_id", cursor)) }
                let (url, host) = try ProviderHTTP.checked(
                    config, path: "/v1/models", query: query, allowList: allowList, key: secret)
                let r = try await ProviderHTTP.data(
                    transport,
                    ProviderHTTPRequest(
                        "GET", url, headers: headers(secret, accept: "application/json"), allowedHosts: [host],
                        purpose: "AI: \(config.name)"), limit: budget, timeouts: timeouts)
                budget -= r.body.count
                guard (200..<300).contains(r.status) else {
                    throw Self.failure(status: r.status, headers: r.headers, body: r.body)
                }
                // A page that can't be read fails the list: the pages before it aren't all
                // the models there are.
                guard let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any],
                    let data = o["data"] as? [[String: Any]]
                else {
                    throw ProviderError.malformedStream("unreadable model list")
                }
                for id in data.compactMap({ $0["id"] as? String }) where seen.insert(id).inserted {
                    ids.append(id)
                }
                guard o["has_more"] as? Bool == true else { return ids }
                guard let next = o["last_id"] as? String, !next.isEmpty, next.utf8.count <= Self.maxCursorBytes,
                    cursors.insert(next).inserted
                else {
                    throw ProviderError.malformedStream("the model list didn’t end")
                }
                cursor = next
            }
            throw ProviderError.malformedStream("the model list didn’t end")
        }
    }

    // MARK: Request

    static func body(_ r: ModelRequest, model: String) -> [String: Any] {
        var messages: [[String: Any]] = []
        for m in r.messages {
            switch m.role {
            case .user: messages.append(["role": "user", "content": m.text])
            case .assistant:
                var blocks: [[String: Any]] = []
                if !m.text.isEmpty { blocks.append(["type": "text", "text": m.text]) }
                for c in m.toolCalls {
                    let input = c.object ?? [:]
                    blocks.append(["type": "tool_use", "id": c.id, "name": c.name, "input": input])
                }
                if !blocks.isEmpty { messages.append(["role": "assistant", "content": blocks]) }
            case .tool:
                let result: [String: Any] = [
                    "type": "tool_result", "tool_use_id": m.toolCallID ?? "", "content": m.text, "is_error": m.isError,
                ]
                // Results of one turn's calls go back together, in one user turn.
                if var last = messages.last, last["role"] as? String == "user",
                    var blocks = last["content"] as? [[String: Any]]
                {
                    blocks.append(result)
                    last["content"] = blocks
                    messages[messages.count - 1] = last
                } else {
                    messages.append(["role": "user", "content": [result]])
                }
            }
        }
        var body: [String: Any] = [
            "model": model, "max_tokens": r.maxTokens, "stream": true, "messages": messages,
        ]
        if !r.system.isEmpty { body["system"] = r.system }
        if !r.tools.isEmpty {
            body["tools"] = r.tools.map { t -> [String: Any] in
                ["name": t.name, "description": t.description, "input_schema": t.parameters.foundation]
            }
            let choice: [String: Any] =
                switch r.toolChoice {
                case .auto: ["type": "auto"]
                case .required: ["type": "any"]
                case .named(let n): ["type": "tool", "name": n]
                case .none: ["type": "none"]
                }
            body["tool_choice"] = choice
        }
        return body
    }

    // MARK: Errors (OPN-161's mapping, for Anthropic's error types)

    static func failure(status: Int, headers: [String: String], body: Data) -> ProviderError {
        let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let e = o?["error"] as? [String: Any]
        return failure(
            status: status, headers: headers, type: (e?["type"] as? String) ?? "",
            message: (e?["message"] as? String) ?? "")
    }

    static func failure(status: Int, headers: [String: String], type: String, message: String) -> ProviderError {
        let m = message.lowercased()
        switch type {
        case "authentication_error", "permission_error": return .badKey
        case "billing_error": return .usageLimit(ProviderHTTP.short(message))
        case "rate_limit_error":
            return m.contains("spend") || m.contains("cap")
                ? .usageLimit(ProviderHTTP.short(message))
                : .rateLimited(retryAfter: ProviderHTTP.retryAfter(headers))
        case "request_too_large": return .contextTooLong
        case "overloaded_error": return .overloaded
        case "api_error", "timeout_error": return .server(status >= 500 ? status : 500)
        case "invalid_request_error":
            if m.contains("prompt is too long") || m.contains("context window") || m.contains("too many tokens") {
                return .contextTooLong
            }
            if m.contains("spend limit") || m.contains("credit balance") {
                return .usageLimit(ProviderHTTP.short(message))
            }
            return .badRequest(ProviderHTTP.short(message))
        default:
            return OpenAICompatibleProvider.failure(
                status: status, headers: headers, message: message, code: "", type: type)
        }
    }

    // MARK: Stream

    /// Reads the Messages stream: `message_start`, then content blocks (`content_block_start`,
    /// `_delta`, `_stop`), `message_delta` with the stop reason, `message_stop`. `ping` and
    /// event types it doesn't know are skipped; `error` fails the stream.
    struct StreamState {
        var tools: [Int: (id: String, name: String, input: String)] = [:]
        var stopReason: FinishReason?
        var stopped = false

        mutating func take(_ e: SSEEvent) throws -> [ModelEvent] {
            guard let o = ProviderHTTP.object(e.data) else {
                if e.data.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
                throw ProviderError.malformedStream("unreadable event")
            }
            let index = o["index"] as? Int ?? 0
            switch (o["type"] as? String) ?? e.event ?? "" {
            case "message_start":
                guard let usage = (o["message"] as? [String: Any])?["usage"] as? [String: Any] else { return [] }
                return [ModelEvent.usage(input: usage["input_tokens"] as? Int, output: nil)]
            case "content_block_start":
                let block = o["content_block"] as? [String: Any] ?? [:]
                switch (block["type"] as? String) ?? "" {
                case "tool_use":
                    tools[index] = ((block["id"] as? String) ?? "", (block["name"] as? String) ?? "", "")
                case "text":
                    if let t = block["text"] as? String, !t.isEmpty { return [.text(t)] }
                default: break
                }
                return []
            case "content_block_delta":
                let delta = o["delta"] as? [String: Any] ?? [:]
                switch (delta["type"] as? String) ?? "" {
                case "text_delta":
                    if let t = delta["text"] as? String, !t.isEmpty { return [.text(t)] }
                case "input_json_delta":
                    tools[index]?.input += (delta["partial_json"] as? String) ?? ""
                default: break  // thinking, signatures, citations
                }
                return []
            case "content_block_stop":
                guard let t = tools.removeValue(forKey: index) else { return [] }
                return [.toolCall(ToolCall(id: t.id, name: t.name, arguments: t.input.isEmpty ? "{}" : t.input))]
            case "message_delta":
                if let r = (o["delta"] as? [String: Any])?["stop_reason"] as? String {
                    switch r {
                    case "end_turn", "stop_sequence": stopReason = .stop
                    case "max_tokens", "model_context_window_exceeded": stopReason = .length
                    case "tool_use": stopReason = .toolCalls
                    case "refusal": stopReason = .refused
                    default: stopReason = .other(r)
                    }
                }
                guard let usage = o["usage"] as? [String: Any] else { return [] }
                return [ModelEvent.usage(input: nil, output: usage["output_tokens"] as? Int)]
            case "message_stop":
                stopped = true
                return []
            case "error":
                let err = o["error"] as? [String: Any] ?? [:]
                let type = (err["type"] as? String) ?? ""
                let status =
                    switch type {
                    case "overloaded_error": 529
                    case "rate_limit_error": 429
                    case "authentication_error": 401
                    case "invalid_request_error": 400
                    default: 500
                    }
                throw AnthropicProvider.failure(
                    status: status, headers: [:], type: type, message: (err["message"] as? String) ?? "")
            default:
                return []  // ping, and event types added later
            }
        }

        /// A stream without `message_stop` was cut off.
        func finish() throws -> [ModelEvent] {
            guard stopped else { throw ProviderError.malformedStream("the answer stopped early") }
            return [.finished(stopReason ?? .stop)]
        }
    }
}
