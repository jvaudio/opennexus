import Foundation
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
}

/// `s` as a JSON string, quotes included.
private func quotedJSON(_ s: String) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed), as: UTF8.self)
}
