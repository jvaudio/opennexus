import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

/// The features on any provider (OPN-120, OPN-163) and the router's privacy rules, against
/// recorded responses.
/// `preset`'s provider, made for a document whose lock is `lock` (on, off, or unreadable).
private func configured(
    _ preset: ProviderPreset, base: String? = nil, lock: DocumentLock = DocumentLock(false),
    _ responses: [RecordedTransport.Response]
) -> (GuardedProvider, RecordedTransport) {
    let t = RecordedTransport(responses)
    let config = ProviderConfig(id: ProviderID(rawValue: preset.rawValue), preset: preset, baseURL: base, model: "m")
    var on = config
    on.enabled = true
    let network = ProviderNetwork(gating: t) { true }
    let p = ProviderFactory.make(
        on, allowList: HostAllowList(), network: network, key: { "sk-test" }, lock: lock, policy: .consented(to: on))!
    return (p, t)
}

/// `router` with `preset`'s provider chosen, as Settings › AI will choose it (R4), answered
/// by `responses`.
@discardableResult
private func choose(
    _ preset: ProviderPreset, on router: AIRouter, _ responses: [RecordedTransport.Response]
) -> RecordedTransport {
    let t = RecordedTransport(responses)
    var config = ProviderConfig(id: ProviderID(rawValue: preset.rawValue), preset: preset, model: "m")
    config.enabled = true
    router.choose(
        config, allowList: HostAllowList(), network: ProviderNetwork(gating: t) { true }, key: { "sk-test" },
        policy: .consented(to: config))
    return t
}

private func sentText(_ t: RecordedTransport) -> String {
    t.requests.map { String(decoding: $0.body, as: UTF8.self) }.joined()
}

private func sentJSON(_ t: RecordedTransport) -> [String: Any] {
    t.requests.first.flatMap { (try? JSONSerialization.jsonObject(with: $0.body)) as? [String: Any] } ?? [:]
}

private func collect<T>(_ s: AsyncThrowingStream<T, any Error>) async -> (values: [T], error: (any Error)?) {
    var out: [T] = []
    do {
        for try await v in s { out.append(v) }
        return (out, nil)
    } catch {
        return (out, error)
    }
}

/// A provider without tools (a small local model): structured answers come back as JSON text.
private struct PlainProvider: ModelProvider {
    var reply: String
    var id: ProviderID { "plain" }
    var name: String { "Plain" }
    var locality: ProviderLocality { .loopback }
    var capabilities: AICapabilities {
        AICapabilities(streaming: true, tools: false, images: false, structuredOutput: true, contextTokens: 4096)
    }
    var availability: AIAvailability { .ready }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        #expect(request.tools.isEmpty)
        #expect(request.system.contains("JSON Schema"))
        let reply = reply
        return AsyncThrowingStream { c in
            c.yield(.text(reply))
            c.yield(.finished(.stop))
            c.finish()
        }
    }
}

/// A provider off this Mac made outside NexusAI (a sign-in provider, say): it records what it's sent.
final class Remote: AdoptableProvider, @unchecked Sendable {
    var destinationHost: String { "remote.example" }
    /// It has no transport: it records what it's asked.
    func sending(through transport: any ProviderTransport) -> any AdoptableProvider { self }
    private let l = NSLock()
    private var texts: [String] = []
    var seen: [String] { l.withLock { texts } }
    var id: ProviderID { "remote" }
    var name: String { "Remote" }
    var locality: ProviderLocality { .remote }
    var capabilities: AICapabilities {
        AICapabilities(streaming: true, tools: false, images: false, structuredOutput: true, contextTokens: 4096)
    }
    var availability: AIAvailability { .ready }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        l.withLock { texts += [request.system] + request.messages.map(\.text) }
        return AsyncThrowingStream { c in
            c.yield(.text("Done."))
            c.yield(.finished(.stop))
            c.finish()
        }
    }
}

@Suite struct ProviderEngineTests {
    static let mapEdits = #"""
        {"answer":"Here is a launch map.","adds":[{"parent":"Launch","text":"Menu"},{"parent":"Menu","text":"Espresso drinks"},{"parent":"Launch","text":"Location"}],"renames":[]}
        """#

    static func generate(_ engine: any AIEngine) async throws -> (PlanDraft, Canvas) {
        var c = Canvas(id: "c1", title: "Launch", rootText: "Launch")
        let req = AIRequest(
            action: .generateMap, prompt: "A coffee shop launch", outline: MapContext.outline(c),
            anchorPath: "Launch", anchorText: "Launch")
        let draft = try await engine.draft(req)
        let plan = draft.plan(in: c, anchor: c.root)
        var undo = UndoStack()
        try c.edit("Generate map", undo: &undo) { e in _ = try plan.apply(in: &e) }
        return (draft, c)
    }

    /// OPN-122's done: a map generated end to end on Claude, streamed, through tool use.
    @Test func generatesAMapOnClaudeThroughToolUse() async throws {
        let (p, t) = configured(.anthropic, [.init(text: Fixtures.anthropicTool("propose_edits", Self.mapEdits))])
        let (draft, map) = try await Self.generate(ProviderEngine(p))
        #expect(draft.answer == "Here is a launch map." && draft.adds.count == 3)
        let titles = Set(map.nodes.values.map(\.text))
        #expect(titles == ["Launch", "Menu", "Espresso drinks", "Location"])
        let menu = try #require(map.nodes.first { $0.value.text == "Menu" })
        #expect(menu.value.children.compactMap { map.nodes[$0]?.text } == ["Espresso drinks"])
        let body = sentJSON(t)
        #expect(body["tool_choice"] as? [String: String] == ["type": "tool", "name": "propose_edits"])
        #expect((body["tools"] as? [[String: Any]])?.first?["name"] as? String == "propose_edits")
    }

    /// OPN-121's done, for each OpenAI-compatible provider: a map generated through a tool call.
    @Test(arguments: [ProviderPreset.openAI, .deepSeek, .kimi, .openRouter, .ollama])
    func generatesAMapOnEachOpenAICompatibleProvider(_ preset: ProviderPreset) async throws {
        let (p, t) = configured(
            preset, [.init(text: Fixtures.openAIToolCall("propose_edits", Self.mapEdits), pieceSize: 31)])
        let (draft, map) = try await Self.generate(ProviderEngine(p))
        #expect(draft.adds.map(\.text) == ["Menu", "Espresso drinks", "Location"])
        #expect(map.nodes.count == 4)
        #expect(t.requests.first?.url.absoluteString == preset.baseURL + "/chat/completions")
    }

    @Test func discussionModeProposesNothing() async throws {
        let (p, _) = configured(.anthropic, [.init(text: Fixtures.anthropicTool("propose_edits", Self.mapEdits))])
        let d = try await ProviderEngine(p).draft(AIRequest(action: .expand, prompt: "Why?", discussion: true))
        #expect(d.answer == "Here is a launch map." && d.adds.isEmpty && d.renames.isEmpty)
    }

    @Test func aModelWithoutToolsAnswersInJSON() async throws {
        let reply = "Sure:\n```json\n" + Self.mapEdits + "\n```"
        let engine = ProviderEngine(PlainProvider(reply: reply))
        let (draft, _) = try await Self.generate(engine)
        #expect(draft.adds.count == 3)
        let none = ProviderEngine(PlainProvider(reply: "No idea."))
        await #expect(throws: ProviderError.unusableAnswer) { _ = try await Self.generate(none) }
    }

    @Test func ideasStreamALineAtATime() async {
        let (p, t) = configured(.openAI, [.init(text: Fixtures.openAIIdeas, pieceSize: 9)])
        let (ideas, error) = await collect(ProviderEngine(p).ideas(AIRequest(action: .ideas, anchorText: "Growth")))
        #expect(error == nil)
        #expect(ideas.map(\.text) == ["Pricing page", "Onboarding", "Churn risks"])
        #expect(sentJSON(t)["tools"] == nil)
    }

    @Test func aBreakdownIsAToolCall() async {
        let args =
            #"{"start":"2027-03-01","phases":[{"title":"Content","priority":1,"weeks":2},"#
            + #"{"title":"QA & launch","priority":2,"weeks":1}]}"#
        let (p, _) = configured(.openAI, [.init(text: Fixtures.openAIToolCall("plan_phases", args))])
        let (ideas, error) = await collect(ProviderEngine(p).ideas(AIRequest(action: .breakdown, anchorText: "Site")))
        #expect(error == nil)
        #expect(ideas.map(\.text) == ["Content", "QA & launch"])
        #expect(ideas.map(\.markers) == [["priority-1"], ["priority-2"]])
        #expect(ideas.map(\.labels) == [["2 wk"], ["1 wk"]] && ideas.map(\.workingDays) == [10, 5])
        #expect(ideas.first?.start == TaskDate("2027-03-01") && ideas.last?.start == nil)
    }

    /// `AIEngine.text` yields the whole answer so far, as the chat panel expects.
    @Test func textIsTheWholeAnswerSoFar() async {
        let (p, _) = configured(.openAI, [.init(text: Fixtures.openAIText)])
        let (parts, error) = await collect(ProviderEngine(p).text(AIRequest(action: .summarize, anchorText: "Plan")))
        #expect(error == nil && parts == ["Hello", "Hello, wörld"])
    }

    /// Data masking applies before anything leaves this Mac, and not to a server on it.
    @Test func masksWhatLeavesThisMac() async throws {
        let outline =
            "- Launch\n  - Ask maria.lopez@acme.io\n  - Key sk_live_51HxQe2KfR8vTn3\n  - Call +1 (415) 555-0134"
        let req = AIRequest(
            action: .expand, prompt: "Tim Cook approved the budget. Email maria.lopez@acme.io?", outline: outline,
            anchorText: "Launch")
        let (cloud, ct) = configured(.anthropic, [.init(text: Fixtures.anthropicTool("propose_edits", Self.mapEdits))])
        _ = try await ProviderEngine(cloud).draft(req)
        let sent = sentText(ct)
        for secret in ["maria.lopez@acme.io", "51HxQe2KfR8vTn3", "Tim Cook", "555-0134"] {
            #expect(!sent.contains(secret), "\(secret) went out")
        }
        // The same email is the same placeholder everywhere in the request.
        #expect(sent.contains("Ask [EMAIL_1]") && sent.contains("Email [EMAIL_1]?") && !sent.contains("EMAIL_2"))
        #expect(sent.contains("[KEY_1]") && sent.contains("[PHONE_1]") && sent.contains("[NAME_1]"))
        #expect(sent.contains("copy them exactly"), "the model is told to keep placeholders")
        let (local, lt) = configured(
            .ollama, [.init(text: Fixtures.openAIToolCall("propose_edits", Self.mapEdits))])
        _ = try await ProviderEngine(local).draft(req)
        #expect(sentText(lt).contains("maria.lopez@acme.io"))
    }
}

/// Placeholders out, originals back (reviewed on PR #13): every way an answer comes back is
/// restored before it reaches the map or the screen.
@Suite struct MaskRoundTripTests {
    static func map() -> Canvas {
        var c = Canvas(id: "c1", title: "Launch", rootText: "Launch")
        var undo = UndoStack()
        c.edit("Sample", undo: &undo) { e in
            _ = try! e.addChild(of: e.canvas.root, text: "Ask maria.lopez@acme.io")
            _ = try! e.addChild(of: e.canvas.root, text: "Budget")
        }
        return c
    }

    static func request(_ c: Canvas, _ action: AIAction = .reorganize) -> AIRequest {
        AIRequest(
            action: action, outline: MapContext.outline(c), anchorPath: "Launch", anchorText: "Launch",
            existingChildren: ["Ask maria.lopez@acme.io", "Budget"])
    }

    /// A rename through the placeholder lands on the real topic with the real text; an add
    /// under a masked parent lands under that topic.
    @Test func renamesAndAddsResolveToTheRealTopics() async throws {
        let edits = #"""
            {"answer":"Grouped [EMAIL_1] under contacts.","adds":[{"parent":"Ask [EMAIL_1]","text":"Follow up with [EMAIL_1]"}],"renames":[{"from":"Ask [EMAIL_1]","to":"Email [email 1] today"}]}
            """#
        let (p, t) = configured(.openAI, [.init(text: Fixtures.openAIToolCall("propose_edits", edits))])
        var c = Self.map()
        let draft = try await ProviderEngine(p).draft(Self.request(c))
        #expect(!sentText(t).contains("maria.lopez@acme.io"))
        #expect(draft.answer == "Grouped maria.lopez@acme.io under contacts.")
        let real = "Ask maria.lopez@acme.io"
        #expect(draft.renames == [PlanDraft.Rename(from: real, to: "Email maria.lopez@acme.io today")])
        #expect(draft.adds == [PlanDraft.Add(parent: real, text: "Follow up with maria.lopez@acme.io")])
        let asker = try #require(c.nodes.first { $0.value.text == "Ask maria.lopez@acme.io" }?.key)
        let plan = draft.plan(in: c, anchor: c.root)
        var undo = UndoStack()
        try c.edit("Reorganize", undo: &undo) { e in _ = try plan.apply(in: &e) }
        #expect(c.nodes[asker]?.text == "Email maria.lopez@acme.io today")
        #expect(c.nodes[asker]?.children.compactMap { c.nodes[$0]?.text } == ["Follow up with maria.lopez@acme.io"])
        #expect(!c.nodes.values.contains { $0.text.contains("[") || $0.text.contains("█") })
    }

    /// A placeholder the model made up is never written: that edit is dropped and the answer
    /// says so; the rest of the plan stands.
    @Test func anInventedPlaceholderIsNotWritten() async throws {
        let edits = #"""
            {"answer":"Done.","adds":[{"parent":"Launch","text":"Call [PHONE_7]"},{"parent":"Launch","text":"Timeline"}],"renames":[{"from":"Budget","to":"[NAME_3] budget"}]}
            """#
        let (p, _) = configured(.anthropic, [.init(text: Fixtures.anthropicTool("propose_edits", edits))])
        var c = Self.map()
        let draft = try await ProviderEngine(p).draft(Self.request(c))
        #expect(draft.adds.map(\.text) == ["Timeline"] && draft.renames.isEmpty)
        #expect(draft.answer == "Done. 2 suggested edits were left out: they named hidden text the model didn’t have.")
        var undo = UndoStack()
        let plan = draft.plan(in: c, anchor: c.root)
        try c.edit("Reorganize", undo: &undo) { e in _ = try plan.apply(in: &e) }
        #expect(!c.nodes.values.contains { $0.text.contains("[") })
    }

    /// Ghost ideas and breakdown titles come back restored; one naming an unknown
    /// placeholder is dropped.
    @Test func ghostTitlesAreRestored() async throws {
        let lines = Fixtures.openAIDeltas(["1. Email [EMA", "IL_1] the brief\n2. Call [PHONE_9]\n", "3. Pricing\n"])
        let (p, _) = configured(.openAI, [.init(text: lines)])
        var ideas: [String] = []
        for try await i in ProviderEngine(p).ideas(Self.request(Self.map(), .ideas)) { ideas.append(i.text) }
        #expect(ideas == ["Email maria.lopez@acme.io the brief", "Pricing"])
        let args = #"{"steps":["Write to [EMAIL_1]","Ask [NAME_4]","Book a room"]}"#
        let (q, _) = configured(.openAI, [.init(text: Fixtures.openAIToolCall("list_steps", args))])
        var steps: [String] = []
        for try await i in ProviderEngine(q).ideas(Self.request(Self.map(), .todos)) { steps.append(i.text) }
        #expect(steps == ["Write to maria.lopez@acme.io", "Book a room"])
    }

    /// A streamed answer with a placeholder split across pieces never shows the half
    /// placeholder, and ends restored.
    @Test func aSplitPlaceholderIsRestoredWhileStreaming() async throws {
        let (p, _) = configured(.openAI, [.init(text: Fixtures.openAIDeltas(["Write to [EMA", "IL_1] soon", "."]))])
        var parts: [String] = []
        for try await s in ProviderEngine(p).text(Self.request(Self.map(), .summarize)) { parts.append(s) }
        #expect(parts.last == "Write to maria.lopez@acme.io soon.")
        #expect(!parts.contains { $0.contains("[") })
    }

    @Test func restorerHandlesEverySplit() {
        let session = MaskSession(options: Masker.Options(), texts: ["Ask maria.lopez@acme.io"])
        let masked = session.mask("Ask maria.lopez@acme.io")
        #expect(masked == "Ask [EMAIL_1]")
        let answer = "Mail [EMAIL_1], not [x] or [EMAIL_1]."
        for cut in 1..<answer.count {
            var r = StreamRestorer(session)
            let a = r.feed(String(answer.prefix(cut)))
            let b = r.feed(String(answer.dropFirst(cut)))
            #expect(a + b + r.finish() == "Mail maria.lopez@acme.io, not [x] or maria.lopez@acme.io.", "cut \(cut)")
        }
    }

    /// Text already in the map that looks like a placeholder can't be confused with one.
    @Test func placeholdersDontCollideWithTheMap() {
        let texts = ["Template [EMAIL_1] field", "Ask maria.lopez@acme.io"]
        let session = MaskSession(options: Masker.Options(), texts: texts)
        let masked = texts.map { session.mask($0) }
        #expect(masked == ["Template [EMAIL_1] field", "Ask [EMAIL_Z1]"])
        #expect(session.text("[EMAIL_1] and [EMAIL_Z1]") == "[EMAIL_1] and maria.lopez@acme.io")
        #expect(session.title("Template [EMAIL_1] field") == "Template [EMAIL_1] field")
        #expect(session.title("[EMAIL_Z2]") == nil)
        #expect(MaskSession.off.title("[EMAIL_1]") == "[EMAIL_1]")
    }
}

/// Review items 1 and 2: one choke point for every request, and one set of hits per request.
@Suite struct GuardedProviderTests {
    /// A name the tagger finds in one field is masked in every field, in any case, including
    /// short ones it would miss on their own, history and tool results.
    @Test func aSecretIsMaskedInEveryField() async throws {
        let edits = Fixtures.anthropicTool("propose_edits", ProviderEngineTests.mapEdits)
        let (p, t) = configured(.anthropic, [.init(text: edits)])
        let req = AIRequest(
            action: .expand, prompt: "Tim Cook approved the budget. Reply to maria.lopez@acme.io.",
            outline: "- Hiring\n  - tim cook offer\n  - Maria.Lopez@acme.io", anchorPath: "Hiring › tim cook offer",
            anchorText: "tim cook offer", existingChildren: ["Tim Cook", "TIM COOK salary"],
            history: [AIMessage(role: "user", text: "What did tim cook say?")])
        _ = try await ProviderEngine(p).draft(req)
        let sent = sentText(t).lowercased()
        #expect(!sent.contains("tim cook") && !sent.contains("maria.lopez"), "\(sent)")
        #expect(sent.contains("] offer") && sent.contains("] salary") && sent.contains("[name_"))
    }

    /// The agent's path: a direct `stream` with tool calls and tool results is masked too, and
    /// the model's tool call comes back restored, with valid JSON around an original that
    /// holds quotes.
    @Test func aDirectRequestIsMaskedAndRestored() async throws {
        let answer = #"{"to":"[EMAIL_1]","note":"say \"hi\" to [NAME_1] at [PHONE_1]","who":"[name 1]"}"#
        let (p, t) = configured(.openAI, [.init(text: Fixtures.openAIToolCall("send", answer))])
        let r = ModelRequest(
            system: "You help maria.lopez@acme.io.",
            messages: [
                .user("Tim Cook approved the budget."),
                .assistant("", toolCalls: [ToolCall(id: "c1", name: "lookup", arguments: #"{"who":"tim cook"}"#)]),
                .toolResult("c1", "Tim Cook: +1 (415) 555-0134"),
            ], tools: [ToolSpec(name: "send", description: "Send", parameters: .schema(["to": .text("Who")]))])
        let (_, calls) = try await p.collect(r)
        let sent = sentText(t).lowercased()
        for secret in ["maria.lopez", "tim cook", "555-0134"] { #expect(!sent.contains(secret), "\(secret) went out") }
        let args = try #require(calls.first?.object)
        #expect(args["to"] as? String == "maria.lopez@acme.io")
        #expect(args["note"] as? String == #"say "hi" to Tim Cook at +1 (415) 555-0134"#)
        #expect(args["who"] as? String == "Tim Cook")
    }

    /// The lock is read at each request, and a lock that can't be read refuses the cloud.
    @MainActor @Test func theLockIsReadAtEachRequestAndFailsClosed() async throws {
        let lock = DocumentLock(true)
        let (p, t) = configured(
            .openAI, lock: lock, [.init(text: Fixtures.openAIText), .init(text: Fixtures.openAIText)])
        let hi = ModelRequest(system: "", messages: [.user("Hi")])
        await #expect(throws: ProviderError.localOnly) { _ = try await p.collect(hi) }
        lock.set(nil)
        await #expect(throws: ProviderError.localOnly) { _ = try await p.collect(hi) }
        #expect(t.requests.isEmpty)
        lock.set(false)
        #expect(try await p.collect(hi).text == "Hello, wörld")
        #expect(t.requests.count == 1)
    }

    /// A provider made outside NexusAI gets the same guard through the document's router
    /// (`AIRouter.choose(external:)`), and a guarded provider is never wrapped twice (second
    /// review, item 2).
    @MainActor @Test func anOutsideProviderIsGuardedOnce() async throws {
        let outside = Remote()
        let lock = DocumentLock(true)
        let router = AIRouter(lock: lock, onDevice: AIRouterTests.scripted)
        let network = ProviderNetwork(gating: RecordedTransport([])) { true }
        let consented = ProviderPolicy.consented(to: "remote.example")
        let guarded = try router.choose(external: outside, host: "remote.example", network: network, policy: consented)
        let hi = ModelRequest(system: "", messages: [.user("Tim Cook approved the budget. Ask maria.lopez@acme.io")])
        await #expect(throws: ProviderError.localOnly) { _ = try await guarded.collect(hi) }
        #expect(outside.seen.isEmpty)
        lock.set(false)
        _ = try await guarded.collect(hi)
        let sent = outside.seen.joined().lowercased()
        #expect(!sent.contains("maria.lopez") && !sent.contains("tim cook") && sent.contains("[email_1]"))
        let again = try router.choose(external: guarded, host: "remote.example", network: network, policy: consented)
        #expect(again.inner is Remote, "not wrapped twice")
        #expect(router.route() is ProviderEngine)
    }

    /// A server on this Mac: nothing leaves, so no lock and no masking.
    @Test func loopbackIsNeitherLockedNorMasked() async throws {
        let (p, t) = configured(.ollama, lock: DocumentLock(nil), [.init(text: Fixtures.openAIText)])
        _ = try await p.collect(ModelRequest(system: "", messages: [.user("Ask maria.lopez@acme.io")]))
        #expect(sentText(t).contains("maria.lopez@acme.io"))
    }
}

@Suite struct AIRouterTests {
    static let scripted = ScriptedEngine(defaultIdeas: [GhostIdea(text: "On device")])

    /// OPN-120's done: with no provider turned on, every feature goes to the on-device engine.
    @Test func withNoProviderEverythingStaysOnDevice() async throws {
        let router = AIRouter(lock: DocumentLock(false), onDevice: Self.scripted)
        #expect(router.provider == nil)
        #expect(router.route() is ScriptedEngine)
        #expect(router.capabilities == .appleOnDevice && router.availability == .ready)
        let (ideas, _) = await collect(router.ideas(AIRequest(action: .ideas, anchorText: "x")))
        #expect(ideas.map(\.text) == ["On device"])
        // The app's default is Apple's model, through the router.
        let app = AIRouter(lock: DocumentLock(nil))
        #expect(app.onDevice is AppleEngine)
        #expect(app.route() is AppleEngine)
        // Choosing Apple's model as the provider is the same thing.
        let none = ProviderNetwork(gating: RecordedTransport([])) { true }
        try app.choose(external: AppleEngine(), host: nil, network: none, policy: .consented(to: nil))
        #expect(app.route() is AppleEngine)
    }

    @Test func aChosenProviderIsUsed() async throws {
        let router = AIRouter(lock: DocumentLock(false), onDevice: Self.scripted)
        let t = choose(.openAI, on: router, [.init(text: Fixtures.openAIText)])
        #expect(router.route() is ProviderEngine)
        #expect(router.capabilities.tools && router.capabilities.contextTokens == 128_000)
        let (parts, _) = await collect(router.text(AIRequest(action: .summarize, anchorText: "Plan")))
        #expect(parts.last == "Hello, wörld" && t.requests.count == 1)
    }

    /// OPN-126's seam: a document set to use only on-device AI refuses cloud providers for every
    /// feature, before anything is sent. Since R2 (OPN-174) the router answers on the device
    /// instead of failing, and the provider's own guard still refuses if it's called
    /// directly; local servers still work.
    @Test func aLocalOnlyDocumentRefusesTheCloud() async throws {
        let router = AIRouter(lock: DocumentLock(true), onDevice: Self.scripted)
        let ct = choose(.anthropic, on: router, [.init(text: Fixtures.anthropicToolUse)])
        let req = AIRequest(action: .ideas, prompt: "x", anchorText: "x")
        #expect(router.route() is ScriptedEngine)
        let (ideas, ideasError) = await collect(router.ideas(req))
        #expect(ideasError == nil && ideas.map(\.text) == ["On device"])
        #expect(await collect(router.text(req)).error == nil)
        _ = try await router.draft(req)
        #expect(ct.requests.isEmpty)
        let cloud = try #require(router.provider)
        let hi = ModelRequest(system: "", messages: [.user("x")])
        await #expect(throws: ProviderError.localOnly) { _ = try await cloud.collect(hi) }
        #expect(ct.requests.isEmpty)
        let why = ProviderError.localOnly.errorDescription
        #expect(why == "AI for this document uses only on-device models, so cloud providers are off for it.")

        let local = AIRouter(lock: DocumentLock(true), onDevice: Self.scripted)
        let lt = choose(.ollama, on: local, [.init(text: Fixtures.openAIText)])
        let (parts, error) = await collect(local.text(AIRequest(action: .summarize, anchorText: "Plan")))
        #expect(error == nil && parts.last == "Hello, wörld" && lt.requests.count == 1)
    }
}

@Suite struct AppleProviderTests {
    /// Apple's model conforms to the provider interface like the rest.
    @Test func appleIsAProvider() async {
        let apple: any ModelProvider = AppleEngine()
        #expect(apple.id == .apple && apple.name == "Apple on-device" && apple.locality == .onDevice)
        #expect(apple.capabilities == .appleOnDevice && !apple.locality.leavesDevice)
        let tool = ToolSpec(name: "t", description: "", parameters: .schema([:]))
        let withTools = ModelRequest(system: "", messages: [.user("x")], tools: [tool])
        var failure: (any Error)?
        do { for try await _ in apple.stream(withTools) {} } catch { failure = error }
        #expect(failure as? ProviderError == .unsupported("call tools"))
        #expect(AppleEngine.transcript([.user("Only")]) == "Only")
        #expect(AppleEngine.transcript([.user("A"), .assistant("B"), .user("C")]) == "User: A\nYou: B\n\nC")
    }
}

/// A provider off this Mac without tools (a small model on a server elsewhere): it records
/// what it's sent and answers with `reply`, as text.
final class PlainRemote: ModelProvider, @unchecked Sendable {
    let reply: String
    private let l = NSLock()
    private var texts: [String] = []
    var seen: String { l.withLock { texts.joined(separator: "\n") } }
    init(reply: String) { self.reply = reply }
    var id: ProviderID { "plain-remote" }
    var name: String { "Plain remote" }
    var locality: ProviderLocality { .remote }
    var capabilities: AICapabilities {
        AICapabilities(streaming: true, tools: false, images: false, structuredOutput: true, contextTokens: 4096)
    }
    var availability: AIAvailability { .ready }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        l.withLock { texts += [request.system] + request.messages.map(\.text) }
        let reply = reply
        return AsyncThrowingStream { c in
            // In pieces, as a model streams, splitting a placeholder.
            for piece in stride(from: 0, to: reply.count, by: 7).map({ i in
                String(reply.dropFirst(i).prefix(7))
            }) { c.yield(.text(piece)) }
            c.yield(.finished(.stop))
            c.finish()
        }
    }
}

/// Masking quality (routing R5): a common word is masked only where it's a name (OPN-316);
/// a secret in a JSON key or number of a tool call is masked, and a structured answer
/// without tools survives an original with a quote (OPN-317).
@Suite struct MaskingQualityTests {
    /// The tagger finds "Grace" and "Mark" alone as names here, and "Will" only as part of
    /// "Will Turner": it never tags a lone "Will".
    static let names = "Grace said yes. Mark signed off on it. Will Turner wrote the brief."
    static let ordinary = [
        "We will ship it next week.", "Will this ship on time?", "Put a mark on the calendar.",
        "Mark the date on the calendar.", "She handled the launch with grace.", "Keep grace under pressure.",
    ]

    /// OPN-316: "will", "mark" and "grace" used as ordinary words go out as written, in the
    /// system prompt and in the turns, while the same words used as names are masked.
    @Test func commonWordsAreMaskedOnlyWhereTheyAreNames() {
        let system = "You will write short titles. Mark each title with care, and keep grace under pressure."
        let first = Self.names + " " + Self.ordinary.joined(separator: " ")
        let second = "Thanks, Grace. Ask Mark and Will Turner about Grace's notes."
        let r = ModelRequest(system: system, messages: [.user(first), .user(second)])
        let session = MaskSession(options: Masker.Options(), texts: MaskSession.texts(r))
        let sent = session.mask(r)
        #expect(sent.system.hasPrefix(system), "the system prompt went out changed: \(sent.system)")
        let text = sent.messages[0].text
        for s in Self.ordinary { #expect(text.contains(s), "“\(s)” went out changed: \(text)") }
        for name in ["Grace said", "Mark signed", "Will Turner"] { #expect(!text.contains(name), "\(name) went out") }
        #expect(text.hasPrefix("[NAME_1] said yes. [NAME_2] signed off on it. [NAME_3] wrote the brief."), "\(text)")
        #expect(sent.messages[1].text == "Thanks, [NAME_1]. Ask [NAME_2] and [NAME_3] about [NAME_1]'s notes.")
        #expect(session.count == 3)
        // Restored text keeps each word's case: nothing ordinary came back as a name.
        #expect(session.restored(text) == first)
        #expect(session.restored(sent.messages[1].text) == second)
    }

    /// OPN-316 fails closed: a common-word name is the ordinary word only in running prose.
    /// In the shapes a map is sent in (outline items, the list of existing children, a note
    /// after a colon) and in lower case with no prose around it, every copy is masked.
    @Test func namesInListsAndLowerCaseCopiesAreMasked() {
        let outline =
            "The map:\n- Owners\n  - Grace\n  - Mark (to-do)\n  - note: Grace owns the budget\n\n"
            + "Existing children of “Owners”: Mark; Grace\n\nGrace said yes. Mark signed off on it. Summarize."
        let others = [
            "cc grace on the thread", "ask mark about it", "Files in /Users/grace/notes", "Owner: Grace",
            "Grace | Owner", "Will (finance) and Mark approved it.", "Mark approved the budget.",
        ]
        let session = MaskSession(options: Masker.Options(), texts: [outline] + others)
        for text in [outline] + others {
            let masked = session.mask(text).lowercased()
            #expect(!masked.contains("grace") && !masked.contains("mark"), "went out: \(masked)")
        }
        // A tool call's value is a text of its own, with no prose around it.
        let call = ToolCall(id: "c1", name: "assign", arguments: #"{"assignee":"grace","by":"Mark"}"#)
        let r = ModelRequest(system: "", messages: [.user(outline), .assistant("", toolCalls: [call])])
        let sent = MaskSession(options: Masker.Options(), texts: MaskSession.texts(r)).mask(r)
        #expect(sent.messages[1].toolCalls[0].arguments == #"{"assignee":"[NAME_1]","by":"[NAME_2]"}"#)
    }

    /// The tagger never finds a lone "Will", so it is never a hit on its own; where it is
    /// one (`NameUse`, given the hit), each copy is judged by its use.
    @Test func willIsJudgedByItsUse() {
        func isName(_ s: String) -> Bool {
            NameUse(s).isName((s as NSString).range(of: "will", options: .caseInsensitive))
        }
        for s in ["We will ship it next week.", "Will this ship on time?", "the will to win", "You will write titles."]
        {
            #expect(!isName(s), "\(s)")
        }
        for s in [
            "Thanks, Will.", "- Will", "Owners: Mark; Will", "cc will on the thread", "Will approved the budget.",
            "Ask Will about it.", "Will's notes", "Will",
        ] {
            #expect(isName(s), "\(s)")
        }
    }

    /// A custom pattern's hit is masked in every copy even when the tagger also found its
    /// text as a common-word name, in either order.
    @Test func aCustomHitIsMaskedEverywhereEvenWhenItIsAlsoACommonWordName() {
        var options = Masker.Options()
        options.custom = [#"(?<=codename: )\w+"#]
        let texts = ["Grace said yes.", "codename: Grace", "keep grace under pressure"]
        let session = MaskSession(options: options, texts: texts)
        #expect(
            texts.map { session.mask($0) } == [
                "[NAME_1] said yes.", "codename: [NAME_1]", "keep [NAME_1] under pressure",
            ])
    }

    /// The same holds whatever order the texts are scanned in: a name hit after a custom hit
    /// for the same word, in another case, doesn't make the word judged by use again.
    @Test func aCustomHitKeepsEveryCopyMaskedInEitherScanOrder() {
        var options = Masker.Options()
        options.custom = [#"(?<=codename: )\w+"#]
        let custom = "codename: grace"
        let name = "Grace said yes."
        let ordinary = "Grace the launch with your presence."
        for texts in [[custom, name, ordinary], [name, custom, ordinary]] {
            let session = MaskSession(options: options, texts: texts)
            let masked = texts.map { session.mask($0) }
            #expect(
                !masked.contains { $0.localizedCaseInsensitiveContains("grace") },
                "scanned as \(texts): \(masked)")
        }
    }

    /// A custom hit inside a common-word name ("ace" in "Grace") doesn't leave the rest of the
    /// name ("Gr") going out: the whole word is masked, even where it reads as the ordinary
    /// word, and the custom hit on its own is still masked.
    @Test func aCustomHitInsideACommonWordNameMasksTheWholeName() {
        var options = Masker.Options()
        options.custom = [#"(?<=code: )ace"#]
        let texts = ["Grace said yes.", "code: ace", "Grace", "Grace the launch with your presence."]
        let session = MaskSession(options: options, texts: texts)
        #expect(
            texts.map { session.mask($0) } == [
                "[NAME_1] said yes.", "code: [PRIVATE_1]", "[NAME_1]", "[NAME_1] the launch with your presence.",
            ])
    }

    /// A name that isn't a common word keeps D548: every copy, in any case, as a whole word,
    /// including short texts the tagger misses.
    @Test func otherNamesAreStillMaskedInAnyCase() {
        let texts = ["Maria said yes.", "ask maria about it", "MARIA offer"]
        let session = MaskSession(options: Masker.Options(), texts: texts)
        #expect(texts.map { session.mask($0) } == ["[NAME_1] said yes.", "ask [NAME_1] about it", "[NAME_1] offer"])
    }

    /// OPN-317: a secret used as a JSON object key, or written as a JSON number, in tool-call
    /// arguments doesn't go out; other keys and numbers go out exactly as written; and the
    /// model's call comes back restored.
    @Test func secretsInJSONKeysAndNumbersAreMasked() async throws {
        let args = #"{"maria.lopez@acme.io": {"phone": 4155550134, "account": 4242, "n": 3, "ratio": 1.50}}"#
        var options = Masker.Options()
        options.custom = [#"\b4242\b"#]
        let r = ModelRequest(
            system: "", messages: [.assistant("", toolCalls: [ToolCall(id: "c1", name: "lookup", arguments: args)])])
        let session = MaskSession(options: options, texts: MaskSession.texts(r))
        let masked = try #require(session.mask(r).messages.first?.toolCalls.first?.arguments)
        #expect(masked == #"{"[EMAIL_1]": {"phone": "[PHONE_1]", "account": "[PRIVATE_1]", "n": 3, "ratio": 1.50}}"#)
        #expect(
            session.restoredArguments(#"{"[EMAIL_1]":{"phone":"[PHONE_1]"}}"#)
                == #"{"maria.lopez@acme.io":{"phone":"4155550134"}}"#)

        // Through the guard, as the agent will send them.
        let answer = #"{"[EMAIL_1]":"call [PHONE_1]"}"#
        let (p, t) = configured(.openAI, [.init(text: Fixtures.openAIToolCall("send", answer))])
        let direct = ModelRequest(
            system: "",
            messages: [
                .user("Look them up."),
                .assistant("", toolCalls: [ToolCall(id: "c1", name: "lookup", arguments: args)]),
                .toolResult("c1", "Found."),
            ], tools: [ToolSpec(name: "send", description: "Send", parameters: .schema(["to": .text("Who")]))])
        let (_, calls) = try await p.collect(direct)
        let sent = sentText(t)
        for secret in ["maria.lopez", "4155550134"] { #expect(!sent.contains(secret), "\(secret) went out") }
        let back = try #require(calls.first?.object)
        #expect(back["maria.lopez@acme.io"] as? String == "call 4155550134")
    }

    /// OPN-317: a model without tools answers a structured request in JSON text; an original
    /// restored into it with a quote or a backslash (only a custom pattern can match one)
    /// keeps the JSON valid, and the edit lands as written.
    @Test func aJSONReplySurvivesAQuoteInARestoredOriginal() async throws {
        let reply =
            #"Sure: {"answer":"Planned [PRIVATE_1].","adds":[{"parent":"Launch","text":"Brief for [PRIVATE_1] in "#
            + #"[PRIVATE_2]"}],"renames":[]} Done."#
        let inner = PlainRemote(reply: reply)
        var options = Masker.Options()
        options.custom = [#"Codename "[^"]+""#, #"C:\\Briefs\\\w+"#]
        let guarded = GuardedProvider(
            inner, host: "remote.example", fromPreset: false, lock: DocumentLock(false), remoteAllowed: { true },
            policy: .consented(to: "remote.example", masking: options))
        let req = AIRequest(
            action: .generateMap, prompt: #"Plan the launch of Codename "Falcon", filed in C:\Briefs\Falcon."#,
            outline: "- Launch", anchorPath: "Launch", anchorText: "Launch")
        let draft = try await ProviderEngine(guarded).draft(req)
        #expect(!inner.seen.contains("Falcon"), "\(inner.seen)")
        #expect(draft.answer == #"Planned Codename "Falcon"."#)
        #expect(
            draft.adds == [PlanDraft.Add(parent: "Launch", text: #"Brief for Codename "Falcon" in C:\Briefs\Falcon"#)])
    }
}
