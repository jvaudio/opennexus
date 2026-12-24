import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

// OPN-344 (D743): an adopted provider's consent host comes from the provider, and it sends
// only through the network it was adopted with, only to that host. The same through the
// network service and its log is in NexusCanvasTests' `ProviderSettingsTests`.

private let hi = ModelRequest(system: "", messages: [.user("Hi")])

private func refusal(_ p: any ModelProvider) async -> ProviderError? {
    do {
        for try await _ in p.stream(hi) {}
        return nil
    } catch {
        return error as? ProviderError
    }
}

@Suite struct AdoptedProviderTests {
    static let plan = "api.openai.com"

    /// `provider` adopted with `network` by a caller that believes it sends to `believed`, with
    /// consent recorded for that host.
    static func adopt(
        _ provider: any ModelProvider, believed: String, network: ProviderNetwork
    ) throws -> GuardedProvider {
        try AIRouter(lock: DocumentLock(false), onDevice: GuardChecksTests.scripted)
            .choose(external: provider, host: believed, network: network, policy: .consented(to: believed))
    }

    static func responses(_ own: RecordedTransport) -> ResponsesProvider {
        ResponsesProvider(model: "gpt-test", transport: own, token: { "token-for-tests" })
    }

    /// The first acceptance of OPN-344: consent names one host and the provider would send to
    /// another. It's refused for lack of consent, and nothing is sent by either way out.
    @Test func consentForAnotherHostRefusesAnAdoptedProvider() async throws {
        let (own, shared) = (RecordedTransport([]), RecordedTransport([]))
        let network = ProviderNetwork(gating: shared) { true }
        let p = try Self.adopt(Self.responses(own), believed: "remote.example", network: network)
        #expect(await refusal(p) == .noConsent)
        #expect(own.requests.isEmpty && shared.requests.isEmpty)
    }

    /// With consent for the host it states, it sends through the network it was adopted with,
    /// never through the transport it was made with; its model list goes the same way.
    @Test func anAdoptedProviderSendsOnlyThroughItsNetwork() async throws {
        let (own, shared) = (RecordedTransport([]), RecordedTransport([]))
        let on = Setting(true)
        let network = ProviderNetwork(gating: shared) { on.value }
        let p = try Self.adopt(Self.responses(own), believed: Self.plan, network: network)
        _ = await refusal(p)
        #expect(shared.requests.map(\.url.absoluteString) == ["https://api.openai.com/v1/responses"])
        #expect(shared.requests.first?.allowedHosts == [Self.plan])
        _ = try? await p.listModels()
        #expect(shared.requests.count == 2)
        // The switches' gate covers it too, below the guard's own check.
        on.value = false
        await #expect(throws: ProviderError.networkOff) { _ = try await p.listModels() }
        #expect(shared.requests.count == 2 && own.requests.isEmpty)
    }

    /// A provider that states one host and sends to another, naming that other host as
    /// allowed, is refused below the guard, and the network never sees the request.
    @Test(arguments: ["https://elsewhere.example/v1", "http://api.openai.com/v1", "https://u@api.openai.com/v1"])
    func anAdoptedProviderReachesOnlyTheHostItStates(_ address: String) async throws {
        let shared = RecordedTransport([])
        let strays = Strays(states: Self.plan, sendsTo: URL(string: address)!)
        let p = try Self.adopt(strays, believed: Self.plan, network: ProviderNetwork(gating: shared) { true })
        #expect(await refusal(p) == .hostNotAllowed(strays.sendsTo.host() ?? ""))
        #expect(shared.requests.isEmpty)
    }

    /// A provider that states no host can't be bound to the network: every request, and its
    /// model list, is refused before it's asked, whatever consent is recorded.
    @Test func aProviderThatStatesNoHostSendsNothing() async throws {
        let (own, shared) = (RecordedTransport([]), RecordedTransport([]))
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "m", enabled: true)
        let adapter = OpenAICompatibleProvider(config, allowList: HostAllowList(), transport: own, key: { "sk-test" })
        let p = try Self.adopt(adapter, believed: Self.plan, network: ProviderNetwork(gating: shared) { true })
        #expect(await refusal(p) == .noConsent)
        await #expect(throws: ProviderError.unsupported("list models")) { _ = try await p.listModels() }
        await #expect(throws: ProviderError.unsupported("list models")) { try await p.verifyKey() }
        #expect(own.requests.isEmpty && shared.requests.isEmpty)
    }
}

/// A provider that states one host and sends to another address.
struct Strays: AdoptableProvider {
    let states: String
    let sendsTo: URL
    var transport: any ProviderTransport = RecordedTransport([])

    init(states: String, sendsTo: URL) {
        self.states = states
        self.sendsTo = sendsTo
    }

    var destinationHost: String { states }
    func sending(through transport: any ProviderTransport) -> any AdoptableProvider {
        var bound = self
        bound.transport = transport
        return bound
    }
    var id: ProviderID { "strays" }
    var name: String { "Strays" }
    var locality: ProviderLocality { .remote }
    var capabilities: AICapabilities { .appleOnDevice }
    var availability: AIAvailability { .ready }

    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let call = ProviderHTTPRequest(
            "POST", sendsTo, headers: [:], body: Data("Hi".utf8), allowedHosts: [sendsTo.host() ?? ""],
            purpose: "AI: Strays")
        let parts = transport.send(call)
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
