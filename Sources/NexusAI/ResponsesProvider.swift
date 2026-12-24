import Foundation
import NexusCore

/// A ChatGPT plan's models through OpenAI's Responses API (OPN-180, OPN-181, OPN-182), as the
/// plan route documents it (docs/plans/0.6-responses-adapter.md lists each page): only
/// `POST https://api.openai.com/v1/responses`, never ChatGPT's own endpoints; `store: false`
/// and `stream: true` on every request; the system prompt in `instructions`, never as a
/// message; the whole conversation in `input` (no `previous_response_id`); none of the
/// parameters the route refuses (no temperature, no token cap); function tools only.
/// The bearer token comes from the caller for each request (the sign-in slice's session) and
/// is never kept: it is read once per request, and every error that request throws leaves
/// without it (review F5). Nothing in the app makes one yet: the ChatGPT provider slice (C4)
/// will, through the router.
struct ResponsesProvider: AdoptableProvider, ModelLister {
    /// Where the provider may go. One profile today, the ChatGPT plan's.
    struct Profile: Equatable, Sendable {
        /// Requests go to `{base}/responses` and `{base}/models`; anything but the plan's own
        /// host and those two paths is refused before a request is made.
        var base: String

        static let chatGPTPlan = Profile(base: "https://api.openai.com/v1")

        /// The only host, matched exactly.
        static let host = "api.openai.com"
        /// The only paths: inference, and the plan's model list.
        static let paths: Set<String> = ["/v1/responses", "/v1/models"]
        /// Whether a request names the tool the model must call (`tool_choice`). The plan
        /// route's pages don't say it's taken (preview-limitations lists what is refused and
        /// doesn't name it), so it isn't sent: the model chooses, the instructions ask for the
        /// call, and `ProviderEngine.structured` reads a JSON reply if the model writes one
        /// instead (D553). Turn on once a person has seen the route take it.
        var namesTool = false
    }

    var profile = Profile.chatGPTPlan
    /// The plan's model to use: a `slug` from `models()`.
    var model: String
    var transport: any ProviderTransport
    /// The bearer token for one request: read once, when the request starts, and never kept.
    /// Nil or empty when nobody is signed in.
    var token: @Sendable () async throws -> String?
    /// How long a request may stall or run (OPN-318).
    var timeouts = ProviderTimeouts.standard

    init(
        model: String, transport: any ProviderTransport, token: @escaping @Sendable () async throws -> String?
    ) {
        self.model = model
        self.transport = transport
        self.token = token
    }

    /// The profile's host, the only one `address(_:)` lets a request name (D743).
    var destinationHost: String { Profile.host }

    func sending(through transport: any ProviderTransport) -> any AdoptableProvider {
        var bound = self
        bound.transport = transport
        return bound
    }

    var id: ProviderID { "chatgpt" }
    var name: String { "ChatGPT" }
    var locality: ProviderLocality { .remote }
    /// Text and function tools. Images and files are taken by the route where the model
    /// takes them, but no feature sends one.
    var capabilities: AICapabilities {
        AICapabilities(streaming: true, tools: true, images: false, structuredOutput: true, contextTokens: 128_000)
    }
    var availability: AIAvailability { .ready }

    static func headers(_ token: String, accept: String = "text/event-stream") -> [String: String] {
        ["Authorization": "Bearer \(token)", "Content-Type": "application/json", "Accept": accept]
    }

    /// `path`'s address, if it is one the plan allows: `https`, exactly `api.openai.com` (no
    /// port, user or query), and one of the profile's two paths. Never ChatGPT's `backend-api`.
    func address(_ path: String) throws -> (url: URL, host: String) {
        guard let url = URL(string: profile.base + path), let host = HostAllowList.host(url) else {
            throw ProviderError.badRequest("the plan’s address isn’t valid")
        }
        guard url.scheme?.lowercased() == "https", host == Profile.host, url.port == nil, url.user() == nil,
            url.password() == nil
        else { throw ProviderError.hostNotAllowed(host) }
        guard Profile.paths.contains(url.path()), url.query() == nil, url.fragment() == nil,
            !url.absoluteString.lowercased().contains("backend-api")
        else { throw ProviderError.badRequest("the ChatGPT plan takes only /v1/responses and /v1/models") }
        return (url, host)
    }

    /// The token for one request, or the reason there is none. An error the token closure
    /// throws (a failed refresh, later) leaves as a fixed reason that carries none of its text:
    /// that text could hold an old access token, a refresh token or an ID token, which no
    /// redaction here knows (review of PR 40, F1). Cancelling stays cancelling.
    static func bearer(_ token: @Sendable () async throws -> String?) async throws -> String {
        let raw: String?
        do {
            raw = try await token()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ProviderError.plan(.tokenUnavailable)
        }
        let t = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw ProviderError.plan(.signedOut) }
        return t
    }

    /// The shortest part of a token, between its dots, that is redacted on its own. A JWT's
    /// sections are base64url; 16 of those characters (96 bits) don't occur in ordinary words
    /// or model names by chance, while every section of a real token (the 20-character RS256
    /// header and up) is longer, so a provider that echoes one section (the claims, which hold
    /// the account's email) without the token's ends is caught (review of PR 40, F2).
    static let minimumSection = 16

    /// `error` as the adapter passes it on: R1's redaction with the token this request sent,
    /// then with each of its dot-separated sections of `minimumSection` characters or more.
    /// `KeyRedaction` itself is unchanged, so the API-key adapters redact as before.
    static func redacted(_ error: any Error, _ token: String?) -> any Error {
        var out = ProviderError.redacted(error, token)
        let sections = (token ?? "").split(separator: ".").map(String.init).filter {
            $0.count >= minimumSection && $0.count < (token ?? "").count
        }
        for section in sections { out = ProviderError.redacted(out, section) }
        return out
    }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let target: (url: URL, host: String)
        do {
            target = try address("/responses")
            guard !model.isEmpty else { throw ProviderError.badRequest("choose a model in Settings › AI") }
            // A key saved as the model is never sent (OPN-329); the error doesn't repeat it.
            if KeyRedaction.hasKeyShape(model) {
                throw ProviderError.badRequest(
                    "the model’s name looks like an API key. Choose a model in Settings › AI")
            }
        } catch {
            let failure = ProviderError.redacted(error, nil)
            return AsyncThrowingStream { $0.finish(throwing: failure) }
        }
        let body = ProviderHTTP.json(Self.body(request, model: model, profile: profile))
        let (transport, timeouts, token) = (self.transport, self.timeouts, self.token)
        return AsyncThrowingStream { c in
            let task = Task {
                var secret: String?
                var state = StreamState()
                do {
                    let t = try await Self.bearer(token)
                    secret = t
                    let call = ProviderHTTPRequest(
                        "POST", target.url, headers: Self.headers(t), body: body, allowedHosts: [target.host],
                        purpose: "AI: ChatGPT")
                    let events = ProviderHTTP.events(transport, call, timeouts: timeouts) {
                        Self.failure(status: $0, headers: $1, body: $2)
                    }
                    for try await e in events {
                        for m in try state.take(e) { c.yield(m) }
                    }
                    for m in try state.finish() { c.yield(m) }
                    c.finish()
                } catch {
                    // Every error leaves without the token this request sent (review F5).
                    // OPN-183 hooks in here: when `state.streamed` is true, the text and whole
                    // tool calls already yielded are the partial answer to keep.
                    c.finish(throwing: Self.redacted(error, secret))
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Models

    /// A model the signed-in plan offers: `displayName` to show, `slug` to send.
    struct PlanModel: Equatable, Sendable {
        var slug: String
        var displayName: String
    }

    /// The plan's models (`GET /v1/models`): the entries whose `visibility` is `"list"`, in
    /// the order given. Its shape is the plan route's own (`models[]` with `slug` and
    /// `display_name`), not the API's `data[].id`.
    func models() async throws -> [PlanModel] {
        var secret: String?
        do {
            let (url, host) = try address("/models")
            let t = try await Self.bearer(token)
            secret = t
            let r = try await ProviderHTTP.data(
                transport,
                ProviderHTTPRequest(
                    "GET", url, headers: Self.headers(t, accept: "application/json"), allowedHosts: [host],
                    purpose: "AI: ChatGPT"), timeouts: timeouts)
            guard (200..<300).contains(r.status) else {
                throw Self.failure(status: r.status, headers: r.headers, body: r.body)
            }
            let o = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]
            return (o?["models"] as? [[String: Any]] ?? []).compactMap { m -> PlanModel? in
                guard m["visibility"] as? String == "list", let slug = m["slug"] as? String, !slug.isEmpty else {
                    return nil
                }
                return PlanModel(slug: slug, displayName: (m["display_name"] as? String) ?? slug)
            }
        } catch {
            throw Self.redacted(error, secret)
        }
    }

    /// The slugs, for code that takes a provider's model list as ids.
    func listModels() async throws -> [String] { try await models().map(\.slug) }

    // MARK: Request

    /// The fields the plan route refuses (preview-limitations, read Dec 2, 2026). None is
    /// ever written; the tests check the body against this list.
    static let refusedFields: Set<String> = [
        "background", "conversation", "max_output_tokens", "max_tool_calls", "metadata", "moderation",
        "multi_agent", "prompt", "prompt_cache_retention", "safety_identifier", "temperature", "top_logprobs",
        "top_p", "truncation", "user", "previous_response_id",
    ]

    static func body(_ r: ModelRequest, model: String, profile: Profile = .chatGPTPlan) -> [String: Any] {
        var input: [[String: Any]] = []
        for m in r.messages {
            switch m.role {
            case .user: input.append(["type": "message", "role": "user", "content": m.text])
            case .assistant:
                if !m.text.isEmpty { input.append(["type": "message", "role": "assistant", "content": m.text]) }
                for c in m.toolCalls {
                    input.append(["type": "function_call", "call_id": c.id, "name": c.name, "arguments": c.arguments])
                }
            case .tool:
                input.append(["type": "function_call_output", "call_id": m.toolCallID ?? "", "output": m.text])
            }
        }
        var body: [String: Any] = ["model": model, "input": input, "store": false, "stream": true]
        // The system prompt goes here, never as a message item: the route refuses those.
        if !r.system.isEmpty { body["instructions"] = r.system }
        // "None" offers no tools at all, so no `tool_choice` is needed for it either.
        if !r.tools.isEmpty, r.toolChoice != .none {
            body["tools"] = r.tools.map { t -> [String: Any] in
                // `strict: false`: the same checking as the API-key route's Chat Completions,
                // whose schemas these are (strict mode limits the JSON Schema it takes).
                [
                    "type": "function", "name": t.name, "description": t.description,
                    "parameters": t.parameters.foundation, "strict": false,
                ]
            }
            if profile.namesTool {
                switch r.toolChoice {
                case .named(let n): body["tool_choice"] = ["type": "function", "name": n] as [String: Any]
                case .required: body["tool_choice"] = "required"
                case .auto, .none: break
                }
            }
        }
        return body
    }

    // MARK: Errors

    /// An HTTP error: the route's `error.code` when it has one, else the status. Admission
    /// failures carry only `{"detail": …}` (errors-and-recovery).
    static func failure(status: Int, headers: [String: String], body: Data) -> ProviderError {
        let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let e = o?["error"] as? [String: Any]
        return failure(
            status: status, headers: headers, code: (e?["code"] as? String) ?? "",
            message: (e?["message"] as? String) ?? (o?["detail"] as? String) ?? "", param: e?["param"] as? String,
            type: (e?["type"] as? String) ?? "")
    }

    /// `status` is nil for an error inside the stream (`error`, `response.failed`), which
    /// carries a code and no status.
    static func failure(
        status: Int?, headers: [String: String] = [:], code: String, message: String, param: String?, type: String = ""
    ) -> ProviderError {
        if let reason = PlanRefusal(code: code, param: param) { return .plan(reason) }
        let s: Int
        switch status {
        // The signed identity or its permission wasn't accepted: not an API key's problem.
        case 401?: return .plan(.invalidUser)
        case 403?: return .plan(.notPermitted(code: code))
        case let known?: s = known
        case nil:
            s =
                switch code {
                case "rate_limit_exceeded", "insufficient_quota": 429
                case "", "server_error": 500
                default: 400
                }
        }
        return OpenAICompatibleProvider.failure(status: s, headers: headers, message: message, code: code, type: type)
    }

    // MARK: Stream

    /// Reads the Responses stream: text deltas, function calls (announced by
    /// `response.output_item.added`, their arguments in `response.function_call_arguments.delta`
    /// pieces, passed on whole at `response.output_item.done`), and the end:
    /// `response.completed`, `response.incomplete`, or `response.failed` and `error`, which fail
    /// it. A stream that ends with none of those was cut off. Other events are skipped.
    struct StreamState {
        /// Function calls in progress, by item id.
        var calls: [String: (callID: String, name: String, arguments: String)] = [:]
        /// Item ids in the order they began.
        var order: [String] = []
        var sentCalls = 0
        var refused = false
        var ended: FinishReason?
        /// Whether any text or tool call has been passed on (OPN-183's partial answer).
        var streamed = false

        mutating func take(_ e: SSEEvent) throws -> [ModelEvent] {
            guard let o = ProviderHTTP.object(e.data) else {
                if e.data.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
                throw ProviderError.malformedStream("unreadable event")
            }
            let out = try read(o, type: (o["type"] as? String) ?? e.event ?? "")
            if out.contains(where: { if case .usage = $0 { false } else { true } }) { streamed = true }
            return out
        }

        private mutating func read(_ o: [String: Any], type: String) throws -> [ModelEvent] {
            switch type {
            case "response.output_text.delta":
                guard let t = o["delta"] as? String, !t.isEmpty else { return [] }
                return [.text(t)]
            case "response.refusal.delta":
                // A refusal is the model's answer: show it, and finish as refused.
                refused = true
                guard let t = o["delta"] as? String, !t.isEmpty else { return [] }
                return [.text(t)]
            case "response.output_item.added":
                guard let item = o["item"] as? [String: Any], item["type"] as? String == "function_call" else {
                    return []
                }
                let id = (item["id"] as? String) ?? (item["call_id"] as? String) ?? "item_\(order.count)"
                if calls[id] == nil { order.append(id) }
                calls[id] = (
                    (item["call_id"] as? String) ?? id, (item["name"] as? String) ?? "",
                    (item["arguments"] as? String) ?? ""
                )
                return []
            case "response.function_call_arguments.delta":
                guard let id = o["item_id"] as? String, calls[id] != nil else { return [] }
                calls[id]?.arguments += (o["delta"] as? String) ?? ""
                return []
            case "response.function_call_arguments.done":
                // The whole arguments: they replace the pieces.
                guard let id = o["item_id"] as? String, calls[id] != nil, let a = o["arguments"] as? String else {
                    return []
                }
                calls[id]?.arguments = a
                return []
            case "response.output_item.done":
                guard let item = o["item"] as? [String: Any], item["type"] as? String == "function_call" else {
                    return []
                }
                let id = (item["id"] as? String) ?? (item["call_id"] as? String) ?? ""
                var call: (callID: String, name: String, arguments: String) =
                    calls.removeValue(forKey: id) ?? (callID: "", name: "", arguments: "")
                order.removeAll { $0 == id }
                if let c = item["call_id"] as? String, !c.isEmpty { call.callID = c }
                if let n = item["name"] as? String, !n.isEmpty { call.name = n }
                if let a = item["arguments"] as? String, !a.isEmpty { call.arguments = a }
                return whole(call, fallbackID: id).map { [$0] } ?? []
            case "response.completed":
                let end: FinishReason = sentCalls > 0 || !calls.isEmpty ? .toolCalls : .stop
                ended = end
                return Self.usage(o)
            case "response.incomplete":
                let details = (o["response"] as? [String: Any])?["incomplete_details"] as? [String: Any]
                let reason = (details?["reason"] as? String) ?? ""
                let end: FinishReason =
                    switch reason {
                    case "max_output_tokens": .length
                    case "content_filter": .refused
                    default: .other(reason)
                    }
                ended = end
                return Self.usage(o)
            case "response.failed":
                // A plan limit can arrive here after the answer has started (models-and-inference).
                let err = (o["response"] as? [String: Any])?["error"] as? [String: Any] ?? [:]
                throw ResponsesProvider.failure(
                    status: nil, code: (err["code"] as? String) ?? "", message: (err["message"] as? String) ?? "",
                    param: err["param"] as? String)
            case "error":
                // The documented shape has the fields at the top; take a nested `error` too.
                let err = o["error"] as? [String: Any] ?? o
                throw ResponsesProvider.failure(
                    status: nil, code: (err["code"] as? String) ?? "", message: (err["message"] as? String) ?? "",
                    param: err["param"] as? String)
            default:
                return []  // response.created, .in_progress, content parts, and events added later
            }
        }

        private mutating func whole(
            _ c: (callID: String, name: String, arguments: String), fallbackID: String
        ) -> ModelEvent? {
            guard !c.name.isEmpty else { return nil }
            sentCalls += 1
            let id = c.callID.isEmpty ? (fallbackID.isEmpty ? "call_\(sentCalls)" : fallbackID) : c.callID
            return .toolCall(ToolCall(id: id, name: c.name, arguments: c.arguments.isEmpty ? "{}" : c.arguments))
        }

        static func usage(_ o: [String: Any]) -> [ModelEvent] {
            guard let u = (o["response"] as? [String: Any])?["usage"] as? [String: Any] else { return [] }
            return [.usage(input: u["input_tokens"] as? Int, output: u["output_tokens"] as? Int)]
        }

        /// Calls whose item never closed, whole, and the finish. A stream without
        /// `response.completed` or `response.incomplete` was cut off.
        mutating func finish() throws -> [ModelEvent] {
            guard let end = ended else { throw ProviderError.malformedStream("the answer stopped early") }
            var out: [ModelEvent] = []
            for id in order {
                if let c = calls.removeValue(forKey: id), let e = whole(c, fallbackID: id) { out.append(e) }
            }
            order = []
            out.append(.finished(refused ? .refused : end))
            return out
        }
    }
}

/// Why the ChatGPT plan route refused a request (OPN-130), from its documented `error.code`
/// (errors-and-recovery). None is retried, and none switches to another provider.
public enum PlanRefusal: Equatable, Sendable {
    /// `subscription_sharing_usage_limit_exceeded` (429): pause plan requests. No reset time
    /// is known.
    case usageLimit
    /// `subscription_sharing_usage_unavailable` (503): usage couldn't be checked.
    case usageUnavailable
    /// `subscription_sharing_user_not_eligible` (403): not for this user, workspace or policy.
    case notEligible
    /// `subscription_sharing_unsupported_capability` (400): `param` names what to remove.
    case unsupported(param: String)
    /// `subscription_sharing_user_unavailable` (503): the account couldn't be read just now.
    case userUnavailable
    /// `subscription_sharing_invalid_user` (401), or a 401 without a code.
    case invalidUser
    /// `subscription_sharing_route_not_supported`, `chatpass_v2_scope_not_authorized`,
    /// `chatpass_v2_invalid_authorization_context` (403), or a 403 without a code.
    case notPermitted(code: String)
    /// No token: nobody is signed in to ChatGPT. Nothing was sent.
    case signedOut
    /// The token couldn't be had (a refresh failed). Carries none of that error's text.
    case tokenUnavailable

    init?(code: String, param: String?) {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": self = .usageLimit
        case "subscription_sharing_usage_unavailable": self = .usageUnavailable
        case "subscription_sharing_user_not_eligible": self = .notEligible
        case "subscription_sharing_unsupported_capability": self = .unsupported(param: param ?? "")
        case "subscription_sharing_user_unavailable": self = .userUnavailable
        case "subscription_sharing_invalid_user": self = .invalidUser
        case "subscription_sharing_route_not_supported", "chatpass_v2_scope_not_authorized",
            "chatpass_v2_invalid_authorization_context":
            self = .notPermitted(code: code)
        default: return nil
        }
    }

    var message: String {
        switch self {
        case .usageLimit: "Your ChatGPT plan has reached its usage limit. See Usage in ChatGPT settings."
        case .usageUnavailable: "ChatGPT couldn’t check your plan’s usage. Try again in a moment."
        case .notEligible: "Your ChatGPT plan can’t be used for this."
        case .unsupported(let p): "Your ChatGPT plan can’t take part of this request\(p.isEmpty ? "." : " (\(p)).")"
        case .userUnavailable: "ChatGPT couldn’t read your account just now. Try again in a moment."
        case .invalidUser: "ChatGPT couldn’t confirm your account."
        case .notPermitted: "ChatGPT didn’t allow this request."
        case .signedOut: "Sign in with ChatGPT first. Nothing was sent."
        case .tokenUnavailable: "Your ChatGPT sign-in couldn’t be renewed. Nothing was sent. Try again in a moment."
        }
    }

    /// The same refusal with the token taken out of the provider's text it carries.
    func redacting(_ secret: String?) -> PlanRefusal {
        switch self {
        case .unsupported(let p): .unsupported(param: KeyRedaction.redact(p, secret))
        case .notPermitted(let c): .notPermitted(code: KeyRedaction.redact(c, secret))
        default: self
        }
    }
}
