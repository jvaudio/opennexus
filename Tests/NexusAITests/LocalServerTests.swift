import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

// OPN-343 (D742): a server on this device may run a model in the cloud. One it marks as a
// cloud model, by its name or in its own listing, is treated as a cloud provider in every way.
// Recorded responses only; every key here is fake.

private let ask = ModelRequest(system: "", messages: [.user("Ask maria.lopez@acme.io")])

private func run(_ p: any ModelProvider) async -> ([ModelEvent], ProviderError?) {
    var out: [ModelEvent] = []
    do {
        for try await e in p.stream(ask) { out.append(e) }
        return (out, nil)
    } catch {
        return (out, error as? ProviderError)
    }
}

@Suite struct LocalServerTests {
    /// Ollama's cloud names, as documented and in every spelling its server reads the same way
    /// (it trims the name and ignores letter case), and spellings that only look different.
    static let cloudNames = [
        "gemma4:cloud", "gpt-oss:120b-cloud", "gpt-oss:20b:cloud", "someone/model:cloud", "GEMMA4:Cloud",
        "gpt-oss:120B-CLOUD", " gemma4:cloud\n", "gemma4: cloud", "gemma4:cloud\u{200B}", "gemma4:clo\u{00AD}ud",
        "gemma4:cloud\u{00A0}", "gemma4\u{0301}:cloud", "gemma4-cloud", "gemma4:cloud@sha256:0a1b",
    ]

    /// The acceptance of OPN-343: a locked document's request to a local server with a cloud
    /// model's name is refused, saying why, and nothing is sent; so is one whose lock can't be
    /// read. Through the router, it's answered on the device, as for any cloud provider (D679).
    @Test(arguments: cloudNames) func aLockedDocumentRefusesALocalServersCloudModel(_ model: String) async {
        for lock in [true, nil] as [Bool?] {
            let g = Guarded(.ollama, model: model, lock: DocumentLock(lock))
            let (events, error) = await run(g.provider)
            #expect(events.isEmpty && error == .localOnlyCloudModel)
            #expect(g.router.route() is ScriptedEngine && g.router.destination.onDevice)
            #expect(g.transport.requests.isEmpty)
        }
    }

    /// The reason is a line a person can read, with nothing a redaction would change.
    @Test func theRefusalSaysWhy() {
        let e = ProviderError.localOnlyCloudModel
        let line = "This model runs in the cloud, so it’s off for this document, which uses only on-device AI."
        #expect(e.errorDescription == line && KeyRedaction.line(for: e) == line)
    }

    /// Unlocked, a cloud model on a local server meets the switches, then consent, like any
    /// cloud provider; nothing is sent until both allow it.
    @Test func anUnlockedCloudModelNeedsTheSwitchesAndConsent() async {
        let g = Guarded(.ollama, model: "gpt-oss:120b-cloud", consented: false)
        #expect(g.provider.locality == .remote)
        g.network.value = false
        #expect(await run(g.provider).1 == ProviderError.networkOff)
        g.network.value = true
        #expect(await run(g.provider).1 == .noConsent)
        // Consent given for another host isn't consent for this server.
        g.consent.value = ProviderConsent(version: ProviderConsent.textVersion, host: "ollama.com")
        #expect(await run(g.provider).1 == .noConsent)
        g.on.value = false
        #expect(await run(g.provider).1 == .providerOff)
        #expect(g.transport.requests.isEmpty)
    }

    /// Unlocked, with consent, it's masked and sent to the local server, and said to leave the
    /// device; the server at any other local provider's address is the same.
    @Test func anUnlockedCloudModelWithConsentIsMaskedAndSent() async {
        for preset in [ProviderPreset.ollama, .lmStudio] {
            let g = Guarded(preset, model: "gemma4:cloud")
            let there = AIDestination(name: preset.name, onDevice: false, masked: true, locked: false)
            #expect(g.router.destination == there)
            let (events, error) = await run(g.provider)
            #expect(error == nil && events.first == .masked(1))
            #expect(!g.sent.contains("maria.lopez@acme.io") && g.sent.contains("[EMAIL_1]"))
            #expect(g.transport.requests.count == 1 && g.transport.requests.first?.url.host() == "localhost")
        }
    }

    /// An ordinary model on a local server is as before: no consent, no switch, no unlocked
    /// document, not masked. A name that only mentions a cloud is ordinary.
    @Test(arguments: ["llama3.2:3b", "cloud", "cloud-notes:7b", "cloudy:latest", "my-cloud-model", "x:cloud-8b", "m"])
    func anOrdinaryLocalModelIsUnaffected(_ model: String) async {
        let g = Guarded(.ollama, model: model, lock: DocumentLock(true), consented: false)
        g.network.value = false
        g.marks.value = CloudMarks(names: ["gemma4:cloud", "helper:latest"], digests: [Self.digest])
        #expect(g.provider.locality == .loopback)
        let (events, error) = await run(g.provider)
        #expect(error == nil && !events.contains(.masked(1)) && g.sent.contains("maria.lopez@acme.io"))
    }

    // MARK: The server's own listing

    static let digest = "a80c4f17acd55265feec403c7aef86be0c25983ab279d83f3bcd3abbcb5b8b72"

    /// Ollama's `GET /api/tags`: an ordinary model, a cloud model under its own name, and one
    /// copied from it under a name that says nothing (fields from docs.ollama.com/api/tags).
    static let tags = #"""
        {"models":[
        {"name":"llama3.2:3b","model":"llama3.2:3b","size":2019393189,"digest":"0123456789abcdef","details":{}},
        {"name":"gemma4:cloud","model":"gemma4:cloud","remote_model":"gemma4","remote_host":"https://ollama.com:443","digest":"ffffffffffffffff"},
        {"name":"helper:latest","model":"helper:latest","remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443","digest":"sha256:a80c4f17acd55265feec403c7aef86be0c25983ab279d83f3bcd3abbcb5b8b72"}
        ]}
        """#

    /// A model whose name says nothing, but that the server's listing marks as remote, is a
    /// cloud model, however its name is written, and by its digest; the mark is read at each
    /// request, and marks that can't be read count as marking it.
    @Test func aModelTheListingMarksIsACloudModel() async throws {
        let marks = try #require(CloudMarks(tags: Data(Self.tags.utf8)))
        #expect(marks.names == ["gemma4:cloud", "helper:latest"])
        let names = [
            "helper", "helper:latest", "HELPER", " helper ", "library/helper", "helper:local",
            "registry.ollama.ai/library/helper:latest", "https://registry.ollama.ai/library/helper",
            Self.digest, "sha256:\(Self.digest)", "sha256-\(Self.digest)", String(Self.digest.prefix(12)),
            "ggml:\(Self.digest)",
        ]
        for name in names {
            let g = Guarded(.ollama, model: name, lock: DocumentLock(true))
            #expect(g.provider.locality == .loopback, "\(name): not marked yet")
            g.marks.value = marks
            #expect(await run(g.provider).1 == .localOnlyCloudModel, "\(name)")
            #expect(g.transport.requests.isEmpty, "\(name)")
        }
        for name in ["helper:7b", "other/helper", "helpers", "llama3.2:3b", "a80c"] {
            #expect(!marks.covers(name), "\(name)")
        }
        let unreadable = Guarded(.ollama, lock: DocumentLock(true))
        unreadable.marks.value = nil
        #expect(await run(unreadable.provider).1 == .localOnlyCloudModel && unreadable.transport.requests.isEmpty)
    }

    /// Ollama is asked for its marks at `/api/tags` on the same server, with no content; LM
    /// Studio documents no mark, so it isn't asked, and nor is a server off this device or a
    /// provider that's off. An answer that isn't a model list gives no marks, not empty ones.
    @Test func theMarksComeFromOllamasListing() async throws {
        func marks(
            _ preset: ProviderPreset, _ body: String = Self.tags, status: Int = 200, base: String? = nil,
            on: Bool = true
        ) async -> (CloudMarks?, RecordedTransport) {
            let t = RecordedTransport([.init(status: status, text: body, pieceSize: 64)])
            let config = ProviderConfig(id: "local", preset: preset, baseURL: base, enabled: on)
            var hosts = HostAllowList()
            if let url = config.url { hosts.allow(url, for: config) }
            let network = ProviderNetwork(gating: t) { true }
            return (await ProviderCheck.cloudMarks(config, allowList: hosts, network: network, key: { nil }), t)
        }
        let (read, t) = await marks(.ollama)
        #expect(read?.names == ["gemma4:cloud", "helper:latest"])
        let r = try #require(t.requests.first)
        #expect(t.requests.count == 1 && r.method == "GET" && r.body.isEmpty)
        #expect(r.url.absoluteString == "http://localhost:11434/api/tags" && r.allowedHosts == ["localhost"])
        for (preset, base, on) in [
            (ProviderPreset.lmStudio, nil, true), (.ollama, "https://ollama.example.com/v1", true),
            (.ollama, nil, false),
        ] as [(ProviderPreset, String?, Bool)] {
            let (none, unasked) = await marks(preset, base: base, on: on)
            #expect(none == nil && unasked.requests.isEmpty, "\(preset) \(base ?? "")")
        }
        #expect(await marks(.ollama, "{}").0 == nil)
        #expect(await marks(.ollama, "busy", status: 503).0 == nil)
        #expect(await marks(.ollama, #"{"models":[]}"#).0 == .unmarked)
    }
}

// MARK: OPN-345, item 1

@Suite struct DestinationMaskingTests {
    /// A cloud provider's destination says "masked" only when the options, as they are now,
    /// could mask something: not with every kind off and no pattern, nor with only a pattern
    /// that isn't one.
    @Test func aDestinationIsMaskedOnlyWhenSomethingCouldBe() async {
        let g = Guarded()
        #expect(g.router.destination.masked)
        var none = Masker.Options()
        none.kinds = [.custom]
        g.masking.value = none
        #expect(!g.router.destination.onDevice && !g.router.destination.masked)
        #expect(await run(g.provider).0.first == .masked(0) && g.sent.contains("maria.lopez@acme.io"))
        none.custom = ["", "("]
        g.masking.value = none
        #expect(!g.router.destination.masked)
        none.custom = [#"TICKET-\d+"#]
        g.masking.value = none
        #expect(g.router.destination.masked)
        for kind in [Masker.Kind.emails, .phones, .keys, .names] {
            var one = Masker.Options()
            one.kinds = [kind]
            g.masking.value = one
            #expect(g.router.destination.masked, "\(kind)")
        }
    }
}
