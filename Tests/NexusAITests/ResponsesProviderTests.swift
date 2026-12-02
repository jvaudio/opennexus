import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

// Slice C1 of the routing track (docs/plans/0.6-responses-adapter.md): the Responses API
// adapter for the ChatGPT plan route (OPN-180, OPN-181, OPN-182), run against recorded
// streams built from OpenAI's documented examples. No live stream was available: every
// token here is fake, and nothing touches the network.

/// Fake access tokens in the shape the route issues (a JWT): before and after a refresh.
private let token = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJURVNUMDEyMyJ9.c2lnVEVTVDAxMjM0NTY3ODlhYmNkZWZGQUtFQQ"
private let refreshed = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJURVNUOTg3NiJ9.c2lnUkVGUkVTSEVEMDk4NzY1NDMyMWZlZGNiYQ"

private let model = "gpt-6.1-sol"

private func plan(
    _ responses: [RecordedTransport.Response], bearer: String? = token
) -> (ResponsesProvider, RecordedTransport) {
    let t = RecordedTransport(responses)
    return (ResponsesProvider(model: model, transport: t, token: { bearer }), t)
}

private let hello = ModelRequest(system: "Be brief.", messages: [.user("Hi")])

private func events(_ p: any ModelProvider, _ r: ModelRequest = hello) async -> (
    events: [ModelEvent], error: (any Error)?
) {
    var out: [ModelEvent] = []
    do {
        for try await e in p.stream(r) { out.append(e) }
        return (out, nil)
    } catch {
        return (out, error)
    }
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

private func sentBody(_ t: RecordedTransport, _ i: Int = 0) -> [String: Any] {
    guard t.requests.indices.contains(i) else { return [:] }
    return (try? JSONSerialization.jsonObject(with: t.requests[i].body)) as? [String: Any] ?? [:]
}

/// `o` as the adapter writes JSON (sorted keys), to compare bodies exactly.
private func canonical(_ o: Any) -> String {
    let data = try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
}

/// No copy of either token, in any case, nor a word holding its first 24 or last 8 characters.
private func expectNoToken(
    _ text: String, _ tokens: [String] = [token, refreshed], sourceLocation: SourceLocation = #_sourceLocation
) {
    let t = text.lowercased()
    for k in tokens {
        for part in [k, String(k.prefix(24)), String(k.suffix(8))] {
            #expect(!t.contains(part.lowercased()), "\(text)", sourceLocation: sourceLocation)
        }
    }
}

/// Every form an error is shown or saved in: its description, `String(describing:)`, and its
/// reflection.
private func expectNoToken(in error: (any Error)?, sourceLocation: SourceLocation = #_sourceLocation) {
    guard let error else {
        Issue.record("no error", sourceLocation: sourceLocation)
        return
    }
    for text in [error.localizedDescription, "\(error)", String(reflecting: error)] {
        expectNoToken(text, sourceLocation: sourceLocation)
    }
}

/// Recorded Responses streams, in the documented event shapes (the streaming-events
/// reference and the function-calling guide), each event with its `event:` line.
enum ResponsesFixtures {
    static let created = """
        event: response.created
        data: {"type":"response.created","response":{"id":"resp_1","object":"response","status":"in_progress","output":[]},"sequence_number":0}


        """

    static func delta(_ s: String, _ n: Int = 2) -> String {
        """
        event: response.output_text.delta
        data: {"type":"response.output_text.delta","item_id":"msg_123","output_index":0,"content_index":0,"delta":\(Fixtures.json(s)),"sequence_number":\(n),"logprobs":[]}


        """
    }

    static let completed = """
        event: response.completed
        data: {"type":"response.completed","response":{"id":"resp_1","object":"response","status":"completed","usage":{"input_tokens":12,"output_tokens":3,"total_tokens":15}},"sequence_number":9}


        """

    static let messageAdded = """
        event: response.output_item.added
        data: {"type":"response.output_item.added","output_index":0,"item":{"id":"msg_123","status":"in_progress","type":"message","role":"assistant","content":[]},"sequence_number":1}


        """

    static let textDone = """
        event: response.output_text.done
        data: {"type":"response.output_text.done","item_id":"msg_123","output_index":0,"content_index":0,"text":"Hello, wörld","sequence_number":4,"logprobs":[]}


        """

    static let text = created + messageAdded + delta("Hello") + delta(", wörld", 3) + textDone + completed

    static func callAdded(_ name: String) -> String {
        """
        event: response.output_item.added
        data: {"type":"response.output_item.added","output_index":0,"item":{"type":"function_call","id":"fc_1234xyz","call_id":"call_1234xyz","name":"\(name)","arguments":""},"sequence_number":1}


        """
    }

    static func callDelta(_ piece: String) -> String {
        """
        event: response.function_call_arguments.delta
        data: {"type":"response.function_call_arguments.delta","item_id":"fc_1234xyz","output_index":0,"delta":\(Fixtures.json(piece)),"sequence_number":2}


        """
    }

    static func callDone(_ name: String, _ arguments: String) -> String {
        """
        event: response.function_call_arguments.done
        data: {"type":"response.function_call_arguments.done","item_id":"fc_1234xyz","output_index":0,"arguments":\(Fixtures.json(arguments)),"sequence_number":3}

        event: response.output_item.done
        data: {"type":"response.output_item.done","output_index":0,"item":{"type":"function_call","id":"fc_1234xyz","call_id":"call_1234xyz","name":"\(name)","arguments":\(Fixtures.json(arguments)),"status":"completed"},"sequence_number":4}


        """
    }

    /// A function call whose arguments arrive in pieces of 9 characters (the guide's
    /// `output_item.added` with `id`, `call_id`, `name` and empty `arguments`).
    static func functionCall(_ name: String, _ arguments: String) -> String {
        var out = created + callAdded(name)
        var rest = Substring(arguments)
        while !rest.isEmpty {
            out += callDelta(String(rest.prefix(9)))
            rest = rest.dropFirst(9)
        }
        return out + callDone(name, arguments) + completed
    }

    static func failed(_ code: String, _ message: String = "The model failed to generate a response.") -> String {
        """
        event: response.failed
        data: {"type":"response.failed","response":{"id":"resp_1","object":"response","status":"failed","error":{"code":"\(code)","message":\(Fixtures.json(message))}},"sequence_number":5}


        """
    }

    /// The `error` event, its fields at the top as the reference shows them.
    static func errorEvent(_ code: String, _ message: String = "Something went wrong", param: String? = nil) -> String {
        let p = param.map(Fixtures.json) ?? "null"
        return """
            event: error
            data: {"type":"error","code":"\(code)","message":\(Fixtures.json(message)),"param":\(p),"sequence_number":5}


            """
    }

    static let incomplete = """
        event: response.incomplete
        data: {"type":"response.incomplete","response":{"id":"resp_1","object":"response","status":"incomplete","incomplete_details":{"reason":"max_output_tokens"}},"sequence_number":4}


        """

    /// An HTTP error body in the Responses API's error shape. The plan route's pages give
    /// the codes, statuses and `error.param`, not a whole body (*assumption*: the API's shape).
    static func httpError(_ code: String, _ message: String = "Refused.", param: String? = nil) -> String {
        let p = param.map(Fixtures.json) ?? "null"
        return #"{"error":{"code":"\#(code)","message":\#(Fixtures.json(message)),"param":\#(p)}}"#
    }
}

// MARK: Requests (OPN-180, OPN-181)

@Suite struct ResponsesRequestTests {
    /// A text request, exactly: the plan's address, the bearer token, `store: false`,
    /// `stream: true`, the system prompt in `instructions`, the turn in `input`, and nothing
    /// else.
    @Test func aTextRequestIsExactlyThis() async throws {
        let (p, t) = plan([.init(text: ResponsesFixtures.text)])
        _ = await events(p)
        let req = try #require(t.requests.first)
        #expect(req.method == "POST" && req.url.absoluteString == "https://api.openai.com/v1/responses")
        #expect(
            req.headers == [
                "Authorization": "Bearer \(token)", "Content-Type": "application/json", "Accept": "text/event-stream",
            ])
        #expect(req.allowedHosts == ["api.openai.com"] && req.purpose == "AI: ChatGPT")
        #expect(
            String(decoding: req.body, as: UTF8.self)
                == #"{"input":[{"content":"Hi","role":"user","type":"message"}],"instructions":"Be brief.","#
                + #""model":"gpt-6.1-sol","store":false,"stream":true}"#)
    }

    /// The three tools the features use today (plan of edits, phases, steps) go as function
    /// tools, each exactly; the features' named choice isn't sent (the route doesn't document
    /// it), and no refused parameter is.
    @Test func eachToolRequestIsExactlyThis() async throws {
        for tool in [ProviderEngine.edits, ProviderEngine.phases, ProviderEngine.steps] {
            let (p, t) = plan([.init(text: ResponsesFixtures.text)])
            let r = ModelRequest(
                system: "Answer by calling \(tool.name).", messages: [.user("Plan it")], tools: [tool],
                toolChoice: .named(tool.name), maxTokens: 400)
            _ = await events(p, r)
            let b = sentBody(t)
            #expect(Set(b.keys) == ["input", "instructions", "model", "store", "stream", "tools"], "\(tool.name)")
            #expect(b["store"] as? Bool == false && b["stream"] as? Bool == true)
            #expect(b["instructions"] as? String == "Answer by calling \(tool.name).")
            let expected: [String: Any] = [
                "type": "function", "name": tool.name, "description": tool.description,
                "parameters": tool.parameters.foundation, "strict": false,
            ]
            let tools = try #require(b["tools"] as? [[String: Any]])
            #expect(tools.count == 1 && canonical(tools[0]) == canonical(expected), "\(tool.name)")
            #expect(b["tool_choice"] == nil)
            for f in ResponsesProvider.refusedFields { #expect(b[f] == nil, "\(f) sent") }
        }
    }

    /// The forbidden parameters, whatever the request asks: no temperature, no token cap,
    /// none of the route's refused list; `tool_choice: none` offers no tools at all.
    @Test func refusedParametersAreNeverSent() async throws {
        let asks = [
            hello, ModelRequest(system: "s", messages: [.user("Hi")], maxTokens: 10_000),
            ModelRequest(system: "s", messages: [.user("Hi")], tools: [ProviderEngine.steps], toolChoice: .required),
            ModelRequest(system: "s", messages: [.user("Hi")], tools: [ProviderEngine.steps], toolChoice: .none),
        ]
        for r in asks {
            let (p, t) = plan([.init(text: ResponsesFixtures.text)])
            _ = await events(p, r)
            let b = sentBody(t)
            #expect(!b.isEmpty)
            for f in ResponsesProvider.refusedFields { #expect(b[f] == nil, "\(f) sent") }
            #expect(b["max_tokens"] == nil && b["max_completion_tokens"] == nil && b["tool_choice"] == nil)
        }
        #expect(ResponsesProvider.refusedFields.isSuperset(of: ["temperature", "top_p", "max_output_tokens"]))
        let (p, t) = plan([.init(text: ResponsesFixtures.text)])
        _ = await events(p, asks[3])
        #expect(sentBody(t)["tools"] == nil)
    }

    /// The system prompt is never an input item, and the whole history goes in `input`: the
    /// turns, the model's function calls and their results by `call_id`. Nothing points at a
    /// stored response.
    @Test func theHistoryGoesInInputAndTheSystemPromptNever() async throws {
        let (p, t) = plan([.init(text: ResponsesFixtures.text)])
        let oslo = #"{"steps":["Book"]}"#
        let r = ModelRequest(
            system: "You are terse.",
            messages: [
                .user("Plan the trip"),
                .assistant("Here:", toolCalls: [ToolCall(id: "call_1", name: "list_steps", arguments: oslo)]),
                .toolResult("call_1", "saved"), .assistant("Done."), .user("And then?"),
            ], tools: [ProviderEngine.steps], toolChoice: .auto)
        _ = await events(p, r)
        let b = sentBody(t)
        let input = try #require(b["input"] as? [[String: Any]])
        #expect(
            input.map { ($0["type"] as? String ?? "") + ":" + ($0["role"] as? String ?? "") } == [
                "message:user", "message:assistant", "function_call:", "function_call_output:", "message:assistant",
                "message:user",
            ])
        #expect(input[2]["call_id"] as? String == "call_1" && input[2]["arguments"] as? String == oslo)
        #expect(input[3]["call_id"] as? String == "call_1" && input[3]["output"] as? String == "saved")
        #expect(!input.contains { ["system", "developer"].contains($0["role"] as? String ?? "") })
        #expect(!String(decoding: t.requests[0].body, as: UTF8.self).contains("\"system\""))
        #expect(b["instructions"] as? String == "You are terse." && b["previous_response_id"] == nil)
        // No system prompt: no `instructions` at all, and still no system item.
        let (q, u) = plan([.init(text: ResponsesFixtures.text)])
        _ = await events(q, ModelRequest(system: "", messages: [.user("Hi")]))
        #expect(sentBody(u)["instructions"] == nil)
    }

    /// The features through `ProviderEngine` (OPN-182): a plan of edits, phases and steps
    /// each arrive as a function call and become what the feature shows.
    @Test func theFeaturesToolsWorkOnThisRoute() async throws {
        let edits = #"{"answer":"Added one.","adds":[{"parent":"Risks","text":"Churn"}],"renames":[]}"#
        let phases =
            #"{"start":"","phases":[{"title":"Build","priority":1,"weeks":2},{"title":"Ship","priority":2,"weeks":1}]}"#
        let steps = #"{"steps":["Draft brief","Book room","Send invite"]}"#
        let t = RecordedTransport([
            .init(text: ResponsesFixtures.functionCall("propose_edits", edits), pieceSize: 11),
            .init(text: ResponsesFixtures.functionCall("plan_phases", phases), pieceSize: 11),
            .init(text: ResponsesFixtures.functionCall("list_steps", steps), pieceSize: 11),
        ])
        let engine = ProviderEngine(ResponsesProvider(model: model, transport: t, token: { token }))
        let r = AIRequest(action: .generateMap, prompt: "a launch", anchorText: "Risks")
        let draft = try await engine.draft(r)
        #expect(draft.adds == [PlanDraft.Add(parent: "Risks", text: "Churn")] && draft.answer == "Added one.")
        #expect(try await engine.breakdown(r).map(\.text) == ["Build", "Ship"])
        #expect(try await engine.todos(r).map(\.text) == ["Draft brief", "Book room", "Send invite"])
        for (i, name) in ["propose_edits", "plan_phases", "list_steps"].enumerated() {
            let b = sentBody(t, i)
            #expect((b["tools"] as? [[String: Any]])?.first?["name"] as? String == name)
            #expect((b["instructions"] as? String)?.hasSuffix("Answer by calling \(name).") == true)
            #expect(b["tool_choice"] == nil && b["store"] as? Bool == false)
        }
    }
}

// MARK: Streams (OPN-180)

@Suite struct ResponsesStreamTests {
    @Test func streamsText() async {
        let (p, _) = plan([.init(text: ResponsesFixtures.text, pieceSize: 5)])
        let (es, error) = await events(p)
        #expect(error == nil)
        #expect(es.filter { if case .text = $0 { true } else { false } } == [.text("Hello"), .text(", wörld")])
        #expect(es.contains(.usage(input: 12, output: 3)))
        #expect(es.last == .finished(.stop))
    }

    /// A function call split across events (and the events across pieces) comes out whole,
    /// once, with its `call_id`.
    @Test func streamsAFunctionCallWhole() async {
        let args = #"{"location": "San Francisco, CA", "unit": "celsius"}"#
        for size in [3, 13, 64] {
            let (p, _) = plan([.init(text: ResponsesFixtures.functionCall("get_weather", args), pieceSize: size)])
            let (es, error) = await events(p)
            #expect(error == nil)
            #expect(calls(es) == [ToolCall(id: "call_1234xyz", name: "get_weather", arguments: args)], "\(size)")
            #expect(es.last == .finished(.toolCalls))
        }
    }

    /// `response.failed` before any content, and after content has streamed: the text so far
    /// is passed on, then the error. A plan limit is its own reason.
    @Test func aFailedResponseEndsTheStream() async {
        let before =
            ResponsesFixtures.created + ResponsesFixtures.failed("subscription_sharing_usage_limit_exceeded")
        let (p, _) = plan([.init(text: before)])
        let early = await events(p)
        #expect(early.events.isEmpty && early.error as? ProviderError == .plan(.usageLimit))
        let after =
            ResponsesFixtures.created + ResponsesFixtures.delta("Partial ") + ResponsesFixtures.delta("answer", 3)
            + ResponsesFixtures.failed("subscription_sharing_usage_unavailable")
        let (q, _) = plan([.init(text: after, pieceSize: 9)])
        let late = await events(q)
        #expect(text(late.events) == "Partial answer" && late.error as? ProviderError == .plan(.usageUnavailable))
        #expect(!late.events.contains { if case .finished = $0 { true } else { false } })
        // A model failure that isn't the plan's: a server error.
        let (r, _) = plan([.init(text: ResponsesFixtures.created + ResponsesFixtures.failed("server_error"))])
        #expect(await events(r).error as? ProviderError == .server(500))
    }

    /// The `error` event, before or after content.
    @Test func anErrorEventEndsTheStream() async {
        let after =
            ResponsesFixtures.delta("Half") + ResponsesFixtures.errorEvent("subscription_sharing_usage_limit_exceeded")
        let (p, _) = plan([.init(text: after)])
        let late = await events(p)
        #expect(text(late.events) == "Half" && late.error as? ProviderError == .plan(.usageLimit))
        let unsupported = ResponsesFixtures.errorEvent(
            "subscription_sharing_unsupported_capability", param: "tools[0].type")
        let (q, _) = plan([.init(text: unsupported)])
        #expect(await events(q).error as? ProviderError == .plan(.unsupported(param: "tools[0].type")))
        let (r, _) = plan([.init(text: ResponsesFixtures.errorEvent("ERR_SOMETHING"))])
        #expect(await events(r).error as? ProviderError == .badRequest("Something went wrong"))
    }

    /// Each documented error as an HTTP status: its own reason, `error.param` kept, nothing
    /// streamed. Admission failures (`{"detail": …}`) by their status.
    @Test func documentedErrorsAreDistinct() async {
        let cases: [(Int, String, ProviderError)] = [
            (429, ResponsesFixtures.httpError("subscription_sharing_usage_limit_exceeded"), .plan(.usageLimit)),
            (503, ResponsesFixtures.httpError("subscription_sharing_usage_unavailable"), .plan(.usageUnavailable)),
            (403, ResponsesFixtures.httpError("subscription_sharing_user_not_eligible"), .plan(.notEligible)),
            (
                400, ResponsesFixtures.httpError("subscription_sharing_unsupported_capability", param: "temperature"),
                .plan(.unsupported(param: "temperature"))
            ),
            (503, ResponsesFixtures.httpError("subscription_sharing_user_unavailable"), .plan(.userUnavailable)),
            (401, ResponsesFixtures.httpError("subscription_sharing_invalid_user"), .plan(.invalidUser)),
            (
                403, ResponsesFixtures.httpError("subscription_sharing_route_not_supported"),
                .plan(.notPermitted(code: "subscription_sharing_route_not_supported"))
            ),
            (
                403, ResponsesFixtures.httpError("chatpass_v2_scope_not_authorized"),
                .plan(.notPermitted(code: "chatpass_v2_scope_not_authorized"))
            ),
            (401, #"{"detail":"Unauthorized"}"#, .plan(.invalidUser)),
            (403, #"{"detail":"Forbidden in this region"}"#, .plan(.notPermitted(code: ""))),
            (503, #"{"detail":"Direct routing unavailable"}"#, .overloaded),
            (429, ResponsesFixtures.httpError("rate_limit_exceeded"), .rateLimited(retryAfter: nil)),
            (400, ResponsesFixtures.httpError("invalid_value", "Unknown model"), .badRequest("Unknown model")),
        ]
        for (status, body, expected) in cases {
            let (p, t) = plan([.init(status: status, text: body), .init(status: status, text: body)])
            let (es, error) = await events(p)
            #expect(error as? ProviderError == expected, "\(status) \(body)")
            #expect(es.isEmpty)
            // No retry, and no other request.
            #expect(t.requests.count == 1)
        }
        // Each reason says something different, in a line.
        let reasons: [PlanRefusal] = [
            .usageLimit, .usageUnavailable, .notEligible, .unsupported(param: "x"), .userUnavailable, .invalidUser,
            .notPermitted(code: "c"), .signedOut, .tokenUnavailable,
        ]
        let lines = reasons.map { ProviderError.plan($0).localizedDescription }
        #expect(Set(lines).count == reasons.count && !lines.contains { $0.contains("\n") || $0.isEmpty })
    }

    @Test func incompleteAndCutOffStreams() async {
        let (p, _) = plan([.init(text: ResponsesFixtures.delta("Long") + ResponsesFixtures.incomplete)])
        let incomplete = await events(p)
        #expect(incomplete.error == nil && incomplete.events.last == .finished(.length))
        let (q, _) = plan([.init(text: ResponsesFixtures.created + ResponsesFixtures.delta("Half"))])
        let cut = await events(q)
        #expect(text(cut.events) == "Half")
        #expect(cut.error as? ProviderError == .malformedStream("the answer stopped early"))
        let (r, _) = plan([.init(text: "event: response.output_text.delta\ndata: {\"type\":\n\n")])
        #expect(await events(r).error as? ProviderError == .malformedStream("unreadable event"))
    }

    /// The plan's model list: only entries meant to be listed, shown by name, sent by slug.
    @Test func listsThePlansModels() async throws {
        let list =
            #"{"models":[{"slug":"gpt-6.1-sol","display_name":"GPT-6.1 Sol","visibility":"list"},"#
            + #"{"slug":"internal-x","display_name":"X","visibility":"hide"},"#
            + #"{"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"}]}"#
        let (p, t) = plan([.init(text: list), .init(text: list)])
        #expect(
            try await p.models() == [
                .init(slug: "gpt-6.1-sol", displayName: "GPT-6.1 Sol"),
                .init(slug: "gpt-6.2-sol", displayName: "GPT-6.2 Sol"),
            ])
        #expect(try await p.listModels() == ["gpt-6.1-sol", "gpt-6.2-sol"])
        let req = try #require(t.requests.first)
        #expect(req.method == "GET" && req.url.absoluteString == "https://api.openai.com/v1/models")
        #expect(req.headers["Authorization"] == "Bearer \(token)" && req.allowedHosts == ["api.openai.com"])
    }
}

// MARK: Hosts, tokens, cancelling, time limits

@Suite struct ResponsesSafetyTests {
    /// Only `https://api.openai.com/v1/responses` and `/v1/models`: ChatGPT's `backend-api`,
    /// another host, plain HTTP, a port, a user, another path: refused, nothing sent, and
    /// the token never read.
    @Test func anyOtherHostOrPathIsRefused() async {
        let bases = [
            "https://chatgpt.com/backend-api", "https://api.openai.com/backend-api",
            "https://api.openai.com/v1/backend-api", "http://api.openai.com/v1",
            "https://api.openai.com.evil.example/v1", "https://api.openai.com./v1", "https://api.openai.com:8443/v1",
            "https://user@api.openai.com/v1", "https://evil.example/v1", "https://api.openai.com/v2",
            "https://api.openai.com/v1/chat", "https://api.openai.com/v1?x=1&y=",
        ]
        for base in bases {
            let reads = Counter()
            let t = RecordedTransport([.init(text: ResponsesFixtures.text)])
            var p = ResponsesProvider(model: model, transport: t) {
                _ = reads.next()
                return token
            }
            p.profile.base = base
            let (_, error) = await events(p)
            let refused: Bool =
                switch error as? ProviderError {
                case .hostNotAllowed?, .badRequest?: true
                default: false
                }
            #expect(refused, "\(base): \(String(describing: error))")
            do {
                _ = try await p.models()
                Issue.record("\(base): the model list was asked")
            } catch {}
            #expect(t.requests.isEmpty && reads.value == 0, "\(base)")
        }
    }

    /// Nobody signed in: refused before anything is sent.
    @Test func noTokenSendsNothing() async {
        for missing in [nil, "", "  "] as [String?] {
            let (p, t) = plan([.init(text: ResponsesFixtures.text)], bearer: missing)
            #expect(await events(p).error as? ProviderError == .plan(.signedOut))
            #expect(t.requests.isEmpty)
        }
    }

    /// A key saved as the model is never sent, nor repeated.
    @Test func aKeyShapedModelIsNeverSent() async {
        let t = RecordedTransport([.init(text: ResponsesFixtures.text)])
        let p = ResponsesProvider(model: "sk-proj-TEST0123456789abcdef", transport: t, token: { token })
        let (_, error) = await events(p)
        #expect(!"\(String(describing: error))".contains("TEST0123"))
        #expect(t.requests.isEmpty)
    }

    /// The echoes a server can send back: the whole token, in another case, its ends around
    /// stars, and as a bearer header.
    static let echoes: [@Sendable (String) -> String] = [
        { "Invalid token: \($0)." }, { "Token \($0.uppercased()) is not valid" },
        { "Bad \($0.prefix(24))****\($0.suffix(4))" }, { "Unknown ****\($0.suffix(8)) here" },
        { "Header was Authorization: Bearer \($0)" },
    ]

    /// Every way a request can end in an error, echoing `echo`.
    static func failures(_ echo: String) -> [RecordedTransport.Response] {
        [
            .init(status: 400, text: ResponsesFixtures.httpError("invalid_value", echo)),
            .init(
                status: 400,
                text: ResponsesFixtures.httpError("subscription_sharing_unsupported_capability", param: echo)),
            .init(text: ResponsesFixtures.delta("Part") + ResponsesFixtures.failed("invalid_prompt", echo)),
            .init(text: ResponsesFixtures.errorEvent("invalid_value", echo, param: echo)),
            .init(status: 200, chunks: [], failure: .unreachable("reset: \(echo)")),
            .init(status: 401, text: #"{"detail":"# + Fixtures.json(echo) + "}"),
        ]
    }

    /// Every error a request can end in (an HTTP error with the provider's text or
    /// `error.param`, `response.failed`, the `error` event, the network's reason, the model
    /// list) leaves without the token, in its description, its `String(describing:)` and its
    /// reflection. The token is read once per request: after a refresh, the next request
    /// sends the new one, and redacts it.
    @Test func theTokenNeverReachesAnError() async {
        for echo in Self.echoes {
            let before = Self.failures(echo(token))
            let after = Self.failures(echo(refreshed))
            for i in before.indices {
                // The first request sends one token; a refresh, then the next request another.
                let reads = Counter()
                let t = RecordedTransport([before[i], after[i], after[i]])
                let p = ResponsesProvider(model: model, transport: t) { reads.next() == 1 ? token : refreshed }
                let first = await events(p).error
                let second = await events(p).error
                expectNoToken(in: first)
                expectNoToken(in: second)
                do { _ = try await p.models() } catch { expectNoToken(in: error) }
                let sent = t.requests.map { $0.headers["Authorization"] ?? "" }
                #expect(sent == ["Bearer \(token)", "Bearer \(refreshed)", "Bearer \(refreshed)"])
                // The provider's own words stay, other than the token.
                if case .badRequest(let m)? = first as? ProviderError { #expect(m.contains("[key]")) }
            }
        }
    }

    /// Cancelling the consumer ends the request: the transport's stream is terminated. Both
    /// steps wait on signals, never on the clock.
    @Test(.timeLimit(.minutes(1))) func cancellingEndsTheRequest() async {
        let probe = ProbeTransport()
        let p = ResponsesProvider(model: model, transport: probe, token: { token })
        let consumer = Task {
            var n = 0
            do { for try await _ in p.stream(hello) { n += 1 } } catch {}
            return n
        }
        await probe.started.wait()
        consumer.cancel()
        await probe.ended.wait()
        _ = await consumer.value
        #expect(probe.requests == 1)
    }

    /// The R1 time limits: a stall in the middle of an answer keeps what arrived and ends in
    /// `.timedOut`.
    @Test(.timeLimit(.minutes(1))) func aStallTimesOut() async throws {
        let clock = TestSleeper()
        let held = StepTransport()
        var p = ResponsesProvider(model: model, transport: held, token: { token })
        p.timeouts = clock.timeouts
        var events = p.stream(hello).makeAsyncIterator()
        held.push(.head(status: 200, headers: [:]))
        held.push(.bytes(Data(ResponsesFixtures.delta("Hel").utf8)))
        #expect(try await events.next() == .text("Hel"))
        for _ in 0..<5 { await clock.wake(.seconds(1)) }
        do {
            _ = try await events.next()
            Issue.record("the answer had no time limit")
        } catch {
            #expect(error as? ProviderError == .timedOut)
        }
    }
}

// MARK: Review of PR 40: the token closure's errors (F1), a real token's sections (F2)

extension ResponsesSafetyTests {
    /// `bytes` as base64url, without padding, as a JWT writes its sections.
    static func base64url(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// A token of a real one's shape and size (about 1 KB): an RS256 header, claims holding an
    /// email, and a 256-byte signature whose base64url has `-` and `_`.
    static let realToken: String = {
        let header = ResponsesSafetyTests.base64url(Data(#"{"alg":"RS256","kid":"TEST-KEY-1","typ":"JWT"}"#.utf8))
        let claims =
            #"{"iss":"https://auth.openai.com","sub":"user-TESTsubject0123456789","aud":["https://api.openai.com/v1"],"#
            + #""email":"test.person@example.com","scp":["openid","profile","email","offline_access"],"#
            + #""https://api.openai.com/auth":{"chatgpt_account_id":"TEST-0000-1111-2222-333344445555","#
            + #""chatgpt_plan_type":"plus","chatgpt_user_id":"user-TESTuser0123456789abcdef"},"#
            + #""iat":1764000000,"exp":1764003600,"jti":"TEST-jti-0123456789abcdef0123456789"}"#
        let signature = ResponsesSafetyTests.base64url(Data((0..<256).map { UInt8(($0 * 7 + 3) % 256) }))
        return [header, ResponsesSafetyTests.base64url(Data(claims.utf8)), signature].joined(separator: ".")
    }()

    static var sections: [String] { realToken.split(separator: ".").map(String.init) }

    /// No copy of the token or of any section, nor a section's first or last 16 characters.
    static func expectNoRealToken(in error: (any Error)?, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let error else {
            Issue.record("no error", sourceLocation: sourceLocation)
            return
        }
        for text in [error.localizedDescription, "\(error)", String(reflecting: error)] {
            let t = text.lowercased()
            var parts = [realToken]
            for s in sections { parts += [s, String(s.prefix(16)), String(s.suffix(16))] }
            for part in parts {
                #expect(!t.contains(part.lowercased()), "\(text.prefix(200))", sourceLocation: sourceLocation)
            }
        }
    }

    @Test func theRealTokenIsRealistic() {
        #expect(Self.realToken.count > 900 && Self.sections.count == 3)
        #expect(Self.sections.allSatisfy { $0.count >= ResponsesProvider.minimumSection })
        #expect(Self.sections[2].contains("-") && Self.sections[2].contains("_"))
    }

    /// The whole token, each section alone, and a section inside a JSON body, echoed in a
    /// status error, a mid-stream `error` event and `response.failed`: none of it survives,
    /// in any case.
    @Test func aRealTokensSectionsAreRedactedEachAlone() async {
        let echoes =
            [Self.realToken, Self.realToken.uppercased()] + Self.sections
            + Self.sections.map { #"{"claims":"\#($0)","ok":false}"# } + Self.sections.map { "bad part \($0) here" }
        for echo in echoes {
            let responses: [RecordedTransport.Response] = [
                .init(status: 400, text: ResponsesFixtures.httpError("invalid_value", echo)),
                .init(status: 400, text: ResponsesFixtures.httpError("invalid_value", "claims " + echo + " rejected")),
                .init(
                    status: 400,
                    text: ResponsesFixtures.httpError("subscription_sharing_unsupported_capability", param: echo)),
                .init(text: ResponsesFixtures.delta("Part") + ResponsesFixtures.errorEvent("invalid_value", echo)),
                .init(text: ResponsesFixtures.delta("Part") + ResponsesFixtures.failed("invalid_prompt", echo)),
            ]
            for response in responses {
                let t = RecordedTransport([response, response])
                let p = ResponsesProvider(model: model, transport: t, token: { Self.realToken })
                Self.expectNoRealToken(in: await events(p).error)
                do { _ = try await p.models() } catch { Self.expectNoRealToken(in: error) }
                #expect(t.requests.first?.headers["Authorization"] == "Bearer \(Self.realToken)")
            }
        }
        // A short section is left alone: ordinary text isn't taken for one.
        let e = ResponsesProvider.redacted(ProviderError.badRequest("model gpt-6 is busy"), "ab.gpt-6.cd")
        #expect(e as? ProviderError == .badRequest("model gpt-6 is busy"))
    }

    /// An error thrown by the token closure (a failed refresh) leaves as a fixed reason: none
    /// of its text, whether shaped like a token or not, and nothing is sent. Cancelling stays
    /// cancelling.
    @Test func theTokenClosuresErrorsCarryNoText() async {
        let secret = "correct horse battery staple 42"
        let thrown: [any Error] = [
            NSError(
                domain: "auth", code: 400,
                userInfo: [
                    NSLocalizedDescriptionKey: "refresh failed for \(Self.realToken)",
                    "response": #"{"refresh_token":"rt_\#(Self.sections[1])","id_token":"\#(Self.realToken)"}"#,
                ]),
            NSError(domain: "auth", code: 1, userInfo: [NSLocalizedDescriptionKey: "server said \(secret)"]),
            ProviderError.unreachable("refresh: \(secret)"),
        ]
        for error in thrown {
            let t = RecordedTransport([.init(text: ResponsesFixtures.text)])
            let p = ResponsesProvider(model: model, transport: t, token: { throw error })
            var failures: [(any Error)?] = [await events(p).error]
            do { _ = try await p.models() } catch { failures.append(error) }
            #expect(failures.count == 2)
            for f in failures {
                #expect(f as? ProviderError == .plan(.tokenUnavailable))
                Self.expectNoRealToken(in: f)
                for text in [f?.localizedDescription ?? "", "\(String(describing: f))", String(reflecting: f)] {
                    #expect(!text.contains("horse") && !text.contains("refresh"), "\(text)")
                }
            }
            #expect(t.requests.isEmpty)
        }
        let t = RecordedTransport([.init(text: ResponsesFixtures.text)])
        let p = ResponsesProvider(model: model, transport: t, token: { throw CancellationError() })
        #expect(await events(p).error is CancellationError)
        #expect(t.requests.isEmpty)
    }
}

/// A one-time signal: `wait()` returns once `fire()` has been called, before or after.
final class TestSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func fire() {
        let w: [CheckedContinuation<Void, Never>] = lock.withLock {
            fired = true
            defer { waiters = [] }
            return waiters
        }
        for c in w { c.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now: Bool = lock.withLock {
                if fired { return true }
                waiters.append(c)
                return false
            }
            if now { c.resume() }
        }
    }
}

/// A response that starts and then stays open: `started` fires once its first text has been
/// sent, `ended` when the request's stream is terminated (by cancelling, here).
final class ProbeTransport: ProviderTransport, @unchecked Sendable {
    let started = TestSignal()
    let ended = TestSignal()
    private let lock = NSLock()
    private var count = 0
    var requests: Int { lock.withLock { count } }

    func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        lock.withLock { count += 1 }
        return AsyncThrowingStream { c in
            c.onTermination = { _ in self.ended.fire() }
            c.yield(.head(status: 200, headers: [:]))
            c.yield(.bytes(Data(ResponsesFixtures.delta("Hel").utf8)))
            self.started.fire()
        }
    }
}
