import Foundation
import NexusCore
import Testing

@testable import NexusAI
@testable import NexusCanvas

// Slice C1 (docs/plans/0.6-responses-adapter.md): the ChatGPT plan adapter's errors and the
// Privacy card's log, as R1 checks them for the API-key adapters.
extension ProviderSettingsTests {
    /// A fake access token holding the text `expectNoKey` looks for.
    nonisolated static let planToken = "eyJhbGciOiJSUzI1NiJ9.eyJTEST0123456789abcdefTOKEN.c2lnVEVTVDAxMjM0NTY3"

    /// The plan adapter's requests through the network service, answered with an HTTP error
    /// and a `response.failed` that echo the bearer token: the token was sent, and neither
    /// the error nor the Privacy card's log (JSON, CSV, table) holds it.
    @Test func aPlanErrorEchoingTheTokenReachesNoLog() async throws {
        let echo = "Bad token Bearer \(Self.planToken) here"
        let (message, param) = (quotedJSON(echo), quotedJSON(echo))
        let refused =
            #"{"error":{"code":"subscription_sharing_unsupported_capability","message":\#(message),"param":\#(param)}}"#
        let failed = """
            event: response.failed
            data: {"type":"response.failed","response":{"status":"failed","error":{"code":"invalid_prompt","message":\(message)}}}


            """
        for (status, body) in [(400, refused), (200, failed)] {
            FakeProviders.reset { _ in .reply(status, body) }
            let transport = ServiceProviderTransport()
            let network = ProviderNetwork(gating: transport) { true }
            let p = ResponsesProvider(model: "gpt-6.1-sol", transport: network.transport, token: { Self.planToken })
            var failure: (any Error)?
            do {
                for try await _ in p.stream(ModelRequest(system: "s", messages: [.user("Hi")])) {}
            } catch { failure = error }
            let error = try #require(failure)
            for text in [error.localizedDescription, "\(error)", String(reflecting: error)] {
                #expect(!text.contains(Self.planToken) && !text.contains("TEST0123"), "\(text)")
            }
            let sent = try #require(FakeProviders.requests.first)
            #expect(sent.url.absoluteString == "https://api.openai.com/v1/responses")
            #expect(sent.headers["Authorization"] == "Bearer \(Self.planToken)")
            #expect(transport.entries.count == 1 && transport.entries.first?.status == status)
            try Self.expectNoKey(in: transport.entries)
        }
    }

    /// The second acceptance of OPN-344 (D743): an adopted provider's request goes through the
    /// network it was adopted with, so it's in the Privacy card's log; one to a host other than
    /// the one it stated is refused, reaching neither the network nor the log.
    @Test func anAdoptedProvidersRequestIsLoggedAndHeldToItsHost() async throws {
        FakeProviders.reset { _ in .reply(200, "") }
        let transport = ServiceProviderTransport()
        let network = ProviderNetwork(gating: transport) { true }
        let own = RecordedTransport([])
        let policy = ProviderPolicy(
            isOn: { true },
            consent: { ProviderConsent(version: ProviderConsent.textVersion, host: "api.openai.com") },
            masking: { Masker.Options() }, cloudMarks: { .unmarked })
        let hi = ModelRequest(system: "", messages: [.user("Hi")])
        func adopt(_ p: any ModelProvider) throws -> GuardedProvider {
            try AIRouter(lock: DocumentLock(false)).choose(
                external: p, host: "api.openai.com", network: network, policy: policy)
        }
        let plan = try adopt(ResponsesProvider(model: "gpt-test", transport: own, token: { Self.planToken }))
        _ = await Self.refusal(plan, hi)
        #expect(own.requests.isEmpty && FakeProviders.requests.count == 1)
        #expect(transport.entries.count == 1 && transport.entries.first?.host == "api.openai.com")
        #expect(transport.entries.first?.purpose == "AI: ChatGPT")
        let strays = try adopt(StraysFromItsHost())
        #expect(await Self.refusal(strays, hi) == .hostNotAllowed("elsewhere.example"))
        #expect(FakeProviders.requests.count == 1 && transport.entries.count == 1)
    }
}

/// A provider that states OpenAI's host and sends to another, which it lists as allowed.
private struct StraysFromItsHost: AdoptableProvider {
    var transport: any ProviderTransport = RecordedTransport([])
    var destinationHost: String { "api.openai.com" }
    func sending(through transport: any ProviderTransport) -> any AdoptableProvider {
        StraysFromItsHost(transport: transport)
    }
    var id: ProviderID { "strays" }
    var name: String { "Strays" }
    var locality: ProviderLocality { .remote }
    var capabilities: AICapabilities { .appleOnDevice }
    var availability: AIAvailability { .ready }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let parts = transport.send(
            ProviderHTTPRequest(
                "POST", URL(string: "https://elsewhere.example/v1")!, headers: [:],
                allowedHosts: ["elsewhere.example"], purpose: "AI: Strays"))
        return AsyncThrowingStream { c in
            let task = Task {
                do {
                    for try await _ in parts {}
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

/// `s` as a JSON string, quotes included.
private func quotedJSON(_ s: String) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed), as: UTF8.self)
}
