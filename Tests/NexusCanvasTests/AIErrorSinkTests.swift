import Foundation
import NexusAI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat

/// Review F5, at the places an AI error is shown or saved: the toast after ghost ideas, the
/// AI panel's answer, and that answer saved in the document's `ai/chats.json`. Nothing routes
/// a feature to a provider yet (R2 to R4), so these set the router's provider by hand; every
/// key here is fake. Each test waits on the request's own task, never on the clock.
@MainActor
@Suite(.serialized) struct AIErrorSinkTests {
    nonisolated static let key = "sk-test-0123456789abcdefSINKKEY"

    static func expectNoKey(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let t = text.lowercased()
        for part in [key, String(key.prefix(12)), String(key.suffix(8))] {
            #expect(!t.contains(part.lowercased()), "\(text)", sourceLocation: sourceLocation)
        }
    }

    /// A map with "Risks" whose AI requests go to `engine`.
    static func harness(_ engine: any AIEngine) -> (CanvasHarness, NodeID) {
        let h = CanvasHarness(model: launchPlanDocument())
        h.controller.ai = engine
        let risks = h.canvas.nodes.first { $0.value.text == "Risks" }!.key
        h.controller.select(risks)
        return (h, risks)
    }

    /// Ghost ideas, a plan and a text answer, each failing: the toast and the two answers
    /// the panel keeps, and the document's files, as they stand afterwards.
    static func failEverywhere(_ h: CanvasHarness) async -> (toast: String?, answers: [String], file: String) {
        h.controller.requestGhosts(.ideas)
        await h.controller.aiTask?.value
        let toast = h.controller.toast?.text
        h.controller.ask("Where is @Risks thin?")
        await h.controller.aiTask?.value
        h.controller.ask(AIAction.summarize.title, action: .summarize)
        await h.controller.aiTask?.value
        let answers = h.controller.chats.flatMap(\.messages).filter { $0.role == "assistant" }.map(\.text)
        let files = NexusPackage.files(for: h.store.model)
        let file = files["ai/chats.json"].map { String(decoding: $0, as: UTF8.self) } ?? ""
        return (toast, answers, file)
    }

    /// A provider that echoes the key in its errors, behind the real guard and adapter: the
    /// adapter redacts it (the first layer), so nothing the user sees or the file keeps has it.
    @Test func anEchoedKeyNeverReachesAToastTheChatOrTheFile() async throws {
        let echo = #"{"error":{"message":"Incorrect API key provided: \#(Self.key)"}}"#
        let t = RecordedTransport(Array(repeating: .init(status: 400, text: echo), count: 3))
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "gpt-test", enabled: true)
        let made = ProviderFactory.make(
            config, allowList: HostAllowList(), network: ProviderNetwork(t) { true }, key: { Self.key },
            localOnly: { false })
        let provider = try #require(made)
        let router = AIRouter(onDevice: ScriptedEngine())
        router.provider = provider
        let (h, _) = Self.harness(router)
        let (toast, answers, file) = await Self.failEverywhere(h)
        #expect(t.requests.count == 3, "each feature asked the provider")
        let shown = try #require(toast)
        #expect(shown == "The provider refused the request: Incorrect API key provided: [key]")
        #expect(answers.count == 2 && answers.allSatisfy { $0.hasPrefix("Couldn’t answer: ") })
        #expect(file.contains("[key]"))
        for text in [shown, file] + answers { Self.expectNoKey(text) }
    }

    /// The second layer: an error that still holds a key-shaped value (an engine that
    /// forgot to redact, or a key the adapter didn't send) is scrubbed where it's shown and
    /// where it's saved.
    @Test func aKeyAnEngineForgotIsScrubbedWhereShownAndSaved() async {
        let (h, _) = Self.harness(Leaky(error: ProviderError.badRequest("bad key \(Self.key)")))
        let (toast, answers, file) = await Self.failEverywhere(h)
        #expect(toast == "The provider refused the request: bad key [key]")
        #expect(answers.count == 2)
        for text in [toast ?? "", file] + answers { Self.expectNoKey(text) }
        let bearer = Leaky(error: ProviderError.unreachable("sent Authorization: Bearer abc.DEF-123"))
        let (b, _) = Self.harness(bearer)
        let (bt, ba, bf) = await Self.failEverywhere(b)
        #expect(bt == "Couldn’t reach the provider: sent Authorization: Bearer [key]")
        for text in [bt ?? "", bf] + ba { #expect(!text.contains("abc.DEF-123"), "\(text)") }
    }

    /// With no provider, which is how every user runs today, the router's errors read as
    /// they did: only key-shaped values change.
    @Test func anErrorWithoutAKeyReadsAsBefore() async {
        let (h, _) = Self.harness(Leaky(error: ProviderError.overloaded))
        let (toast, answers, _) = await Self.failEverywhere(h)
        #expect(toast == ProviderError.overloaded.localizedDescription)
        let line = "Couldn’t answer: \(ProviderError.overloaded.localizedDescription)"
        #expect(answers == [line, line])
    }
}

/// An engine whose every request fails with `error`, unredacted.
private struct Leaky: AIEngine {
    var error: ProviderError
    var availability: AIAvailability { .ready }
    var capabilities: AICapabilities {
        AICapabilities(streaming: true, tools: false, images: false, structuredOutput: false, contextTokens: 4096)
    }
    func prewarm() {}
    func ideas(_ request: AIRequest) -> AsyncThrowingStream<GhostIdea, any Error> {
        AsyncThrowingStream { $0.finish(throwing: error) }
    }
    func draft(_ request: AIRequest) async throws -> PlanDraft { throw error }
    func text(_ request: AIRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.finish(throwing: error) }
    }
}
