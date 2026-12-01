import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

/// The features on any provider (OPN-120, OPN-163) and the router's privacy rules, against
/// recorded responses.
private func configured(
    _ preset: ProviderPreset, base: String? = nil, _ responses: [RecordedTransport.Response]
) -> (any ModelProvider, RecordedTransport) {
    let t = RecordedTransport(responses)
    let config = ProviderConfig(id: ProviderID(rawValue: preset.rawValue), preset: preset, baseURL: base, model: "m")
    var on = config
    on.enabled = true
    let p = ProviderFactory.make(on, allowList: HostAllowList(), transport: t, key: { "sk-test" })!
    return (p, t)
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
        let outline = "- Launch\n  - Ask maria.lopez@acme.io\n  - Key sk_live_51HxQe2KfR8vTn3"
        let req = AIRequest(
            action: .expand, prompt: "Email maria.lopez@acme.io?", outline: outline, anchorText: "Launch")
        let (cloud, ct) = configured(.anthropic, [.init(text: Fixtures.anthropicTool("propose_edits", Self.mapEdits))])
        _ = try await ProviderEngine(cloud).draft(req)
        #expect(!sentText(ct).contains("maria.lopez@acme.io") && !sentText(ct).contains("51HxQe2KfR8vTn3"))
        #expect(sentText(ct).contains("sk_live_"), "a key keeps its type prefix")
        let (local, lt) = configured(
            .ollama, [.init(text: Fixtures.openAIToolCall("propose_edits", Self.mapEdits))])
        _ = try await ProviderEngine(local).draft(req)
        #expect(sentText(lt).contains("maria.lopez@acme.io"))
    }
}

@Suite struct AIRouterTests {
    static let scripted = ScriptedEngine(defaultIdeas: [GhostIdea(text: "On device")])

    /// OPN-120's done: with no provider turned on, every feature goes to the on-device engine.
    @Test func withNoProviderEverythingStaysOnDevice() async throws {
        let router = AIRouter(onDevice: Self.scripted)
        #expect(router.provider == nil && !router.localOnly)
        #expect(try router.route() is ScriptedEngine)
        #expect(router.capabilities == .appleOnDevice && router.availability == .ready)
        let (ideas, _) = await collect(router.ideas(AIRequest(action: .ideas, anchorText: "x")))
        #expect(ideas.map(\.text) == ["On device"])
        // The app's default is Apple's model, through the router.
        let app = AIRouter()
        #expect(app.onDevice is AppleEngine)
        #expect(try app.route() is AppleEngine)
        // Choosing Apple's model as the provider is the same thing.
        app.provider = AppleEngine()
        #expect(try app.route() is AppleEngine)
    }

    @Test func aChosenProviderIsUsed() async throws {
        let (p, t) = configured(.openAI, [.init(text: Fixtures.openAIText)])
        let router = AIRouter(onDevice: Self.scripted)
        router.provider = p
        #expect(try router.route() is ProviderEngine)
        #expect(router.capabilities.tools && router.capabilities.contextTokens == 128_000)
        let (parts, _) = await collect(router.text(AIRequest(action: .summarize, anchorText: "Plan")))
        #expect(parts.last == "Hello, wörld" && t.requests.count == 1)
    }

    /// OPN-126's seam: a document that stays on this Mac refuses cloud providers, in one
    /// place, before anything is sent; local servers still work.
    @Test func aLocalOnlyDocumentRefusesTheCloud() async throws {
        let (cloud, ct) = configured(.anthropic, [.init(text: Fixtures.anthropicToolUse)])
        let router = AIRouter(onDevice: Self.scripted)
        router.provider = cloud
        router.localOnly = true
        #expect(throws: ProviderError.localOnly) { try router.route() }
        let req = AIRequest(action: .ideas, prompt: "x", anchorText: "x")
        #expect(await collect(router.ideas(req)).error as? ProviderError == .localOnly)
        #expect(await collect(router.text(req)).error as? ProviderError == .localOnly)
        await #expect(throws: ProviderError.localOnly) { try await router.draft(req) }
        #expect(ct.requests.isEmpty)
        let why = ProviderError.localOnly.errorDescription
        #expect(why == "This document stays on this Mac, so cloud AI is off for it.")

        let (local, lt) = configured(.ollama, [.init(text: Fixtures.openAIText)])
        router.provider = local
        let (parts, error) = await collect(router.text(AIRequest(action: .summarize, anchorText: "Plan")))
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
