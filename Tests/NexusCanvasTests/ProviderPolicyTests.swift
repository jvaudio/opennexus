import Foundation
import NexusAI
import NexusCore
import Testing

@testable import NexusCanvas

// Routing R3 (OPN-125) against the app's own settings: the guard reads Settings › AI, the
// network's switches, the person's consent and Data masking from preferences at each
// request; a refused request reaches neither the provider nor the Privacy card's log.
// Nothing here chooses a provider for a feature: the app still answers with Apple's model.

extension ProviderPolicy {
    /// A test's settings: the provider on, consent given for the host `config`'s address names
    /// (nil: none), and every kind of masking on, as the factory's old default had it, so the
    /// tests written before R3 mask as they did.
    static func consented(to config: ProviderConfig?) -> ProviderPolicy {
        let consent = config?.host.map { ProviderConsent(version: ProviderConsent.textVersion, host: $0) }
        return ProviderPolicy(
            isOn: { true }, consent: { consent }, masking: { Masker.Options() }, cloudListing: CloudListing(.unmarked))
    }
}

/// A Chat Completions answer of "Hello".
private let hello = """
    data: {"choices":[{"index":0,"delta":{"content":"Hello"}}]}

    data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

    data: [DONE]


    """

private let hi = ModelRequest(system: "", messages: [.user("Hi")])

extension ProviderSettingsTests {
    /// OpenAI as Settings would set it up in `prefs`: on, the network and its AI switch on,
    /// consent recorded through the API R4's sheet will call; its provider made for a document
    /// whose lock is `lock`, reading `prefs` at each request, through the in-process network
    /// service (`ServiceProviderTransport`, whose log is the Privacy card's).
    static func settled(
        _ prefs: Preferences, lock: DocumentLock
    ) throws -> (ProviderSettings, GuardedProvider, ServiceProviderTransport, BodyRecorder) {
        let secrets = MemorySecrets()
        let (settings, transport) = Self.make(prefs, secrets: secrets)
        settings.setEnabled(true, for: "openai")
        settings.saveKey(Self.key, for: "openai")
        #expect(settings.setModel("gpt-a", for: "openai"))
        Self.networkOn(prefs)
        #expect(settings.recordConsent(for: "openai"))
        let config = try #require(settings.config("openai"))
        let recorder = BodyRecorder(transport)
        let network = ProviderNetwork(gating: recorder, remoteAllowed: Self.switches(prefs))
        let made = ProviderFactory.make(
            config, allowList: HostAllowList(), network: network, key: settings.keys.reader(for: config), lock: lock,
            policy: .settings(for: "openai", prefs: prefs))
        return (settings, try #require(made), transport, recorder)
    }

    static func switches(_ prefs: Preferences) -> @Sendable () -> Bool { PlatformNetwork.aiNetworkOn(prefs.defaults) }

    static func refusal(_ p: GuardedProvider, _ r: ModelRequest? = nil) async -> ProviderError? {
        do {
            for try await _ in p.stream(r ?? hi) {}
            return nil
        } catch {
            return error as? ProviderError
        }
    }

    /// Every refusal, one at a time between two requests that go: the provider turned off,
    /// the network off, its AI switch off, the document locked or unreadable, the consent
    /// withdrawn, given for an older consent text or for another host. Each takes effect at
    /// the next request of the same provider, with nothing rebuilt, and none reaches the
    /// provider or the network log. Each setting changed back, the next request goes.
    @Test func everyRefusalSendsAndLogsNothing() async throws {
        FakeProviders.reset { _ in .reply(200, hello) }
        let prefs = Preferences.isolated()
        let lock = DocumentLock(false)
        let (settings, provider, transport, _) = try Self.settled(prefs, lock: lock)
        let olderText = ProviderConsent(version: ProviderConsent.textVersion - 1, host: "api.openai.com")
        let otherHost = ProviderConsent(version: ProviderConsent.textVersion, host: "api.deepseek.com")
        func store(_ c: ProviderConsent) { prefs.setData(ProviderConsent.key("openai"), try? JSONEncoder().encode(c)) }
        var sent = 0
        func check(_ why: String, _ error: ProviderError, refuse: () -> Void, restore: () -> Void) async {
            #expect(await Self.refusal(provider) == nil, "before: \(why)")
            sent += 1
            #expect(FakeProviders.requests.count == sent && transport.entries.count == sent, "before: \(why)")
            refuse()
            #expect(await Self.refusal(provider) == error, "\(why)")
            #expect(FakeProviders.requests.count == sent, "\(why) reached the provider")
            #expect(transport.entries.count == sent, "\(why) was logged")
            restore()
        }
        await check("provider off", .providerOff) {
            settings.setEnabled(false, for: "openai")
        } restore: {
            settings.setEnabled(true, for: "openai")
        }
        await check("network off", .networkOff) {
            prefs.set("network.enabled", false)
        } restore: {
            prefs.set("network.enabled", true)
        }
        await check("AI switch off", .networkOff) {
            prefs.set("network.ai", false)
        } restore: {
            prefs.set("network.ai", true)
        }
        await check("locked", .localOnly) {
            lock.set(true)
        } restore: {
            lock.set(false)
        }
        await check("unreadable lock", .localOnly) {
            lock.set(nil)
        } restore: {
            lock.set(false)
        }
        await check("consent withdrawn", .noConsent) {
            settings.withdrawConsent(for: "openai")
        } restore: {
            settings.recordConsent(for: "openai")
        }
        await check("older consent text", .noConsent) {
            store(olderText)
        } restore: {
            settings.recordConsent(for: "openai")
        }
        await check("another host", .noConsent) {
            store(otherHost)
        } restore: {
            settings.recordConsent(for: "openai")
        }
        #expect(await Self.refusal(provider) == nil)
        #expect(FakeProviders.requests.count == sent + 1 && transport.entries.count == sent + 1)
    }

    /// Data masking is read from Settings › Privacy & Data at each request: names are off and
    /// emails on as a fresh install has them (not the old factory default), and turning a kind
    /// off or on changes the next request of the same provider.
    @Test func maskingFollowsSettingsAtEachRequest() async throws {
        FakeProviders.reset { _ in .reply(200, hello) }
        let prefs = Preferences.isolated()
        let (_, provider, _, recorder) = try Self.settled(prefs, lock: DocumentLock(false))
        let ask = ModelRequest(system: "", messages: [.user("Ask maria.lopez@acme.io or call +1 (415) 555-0134")])
        func lastBody() -> String { recorder.bodies.last ?? "" }
        #expect(await Self.refusal(provider, ask) == nil)
        #expect(!lastBody().contains("maria.lopez@acme.io") && !lastBody().contains("555-0134"))
        prefs.set("privacy.maskEmails", false)
        #expect(await Self.refusal(provider, ask) == nil)
        #expect(lastBody().contains("maria.lopez@acme.io") && !lastBody().contains("555-0134"))
        prefs.set("privacy.maskPhones", false)
        prefs.set("privacy.maskPatterns", "acme\\.io")
        #expect(await Self.refusal(provider, ask) == nil)
        #expect(!lastBody().contains("acme.io") && lastBody().contains("555-0134"))
        #expect(FakeProviders.requests.count == 3 && recorder.bodies.count == 3)
    }

    /// The factory has no default masking: every caller passes a policy, and the app's reads
    /// Settings, whose fresh-install options (names off) differ from `Masker.Options()`
    /// (names on). The canvas's masking scan reads the same options.
    @Test func theFactoryHasNoDefaultMasking() throws {
        let repo = NetworkPrivacyTests.repo
        for path in ["Sources/NexusAI/ProviderPresets.swift", "Sources/NexusAI/ProviderEngine.swift"] {
            let text = try String(contentsOf: repo.appending(path: path), encoding: .utf8)
            #expect(!text.contains("= Masker.Options()"), "\(path) has a default")
            #expect(!text.contains("masking: Masker.Options"), "\(path) takes options fixed when made")
        }
        let prefs = Preferences.isolated()
        let read = ProviderPolicy.settings(for: "openai", prefs: prefs).masking()
        #expect(read.kinds == [.emails, .phones, .keys, .custom])
        #expect(Masker.Options().kinds.contains(.names))
        let controller = CanvasController(store: DocumentStore(model: launchPlanDocument()))
        controller.prefs = prefs
        #expect(controller.maskOptions == read)
        prefs.set("privacy.maskNames", true)
        prefs.set("privacy.maskPatterns", " TICKET-[0-9]+ \n(\n")
        let changed = ProviderPolicy.settings(for: "openai", prefs: prefs).masking()
        #expect(changed.kinds.contains(.names) && changed.custom == ["TICKET-[0-9]+"])
        #expect(controller.maskOptions == changed)
    }

    /// Consent is recorded per provider, for its host and today's consent text, only through
    /// `ProviderSettings.recordConsent` (R4's sheet): a server on this device can't have one,
    /// and withdrawing it forgets it.
    @Test func consentIsRecordedPerProviderAndHost() {
        let (settings, _) = Self.make(.isolated())
        #expect(settings.consent(for: "openai") == nil)
        #expect(settings.recordConsent(for: "openai"))
        let recorded = ProviderConsent(version: ProviderConsent.textVersion, host: "api.openai.com")
        #expect(settings.consent(for: "openai") == recorded)
        #expect(settings.consent(for: "deepseek") == nil && settings.consent(for: "anthropic") == nil)
        #expect(!settings.recordConsent(for: "ollama") && settings.consent(for: "ollama") == nil)
        #expect(!settings.recordConsent(for: "nobody"))
        settings.withdrawConsent(for: "openai")
        #expect(settings.consent(for: "openai") == nil)
    }

    /// OPN-345, item 1, with the app's own settings: every kind of masking off and no pattern,
    /// a cloud provider's destination isn't masked; one kind on again, it is.
    @Test func aDestinationWithEveryMaskOffIsNotMasked() {
        let prefs = Preferences.isolated()
        let router = AIRouter(lock: DocumentLock(false))
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "m", enabled: true)
        prefs.setData(ProviderSettings.configsKey, try? JSONEncoder().encode([config]))
        router.choose(
            config, allowList: HostAllowList(), network: ProviderNetwork(gating: RecordedTransport([])) { true },
            key: { nil }, policy: .settings(for: "openai", prefs: prefs))
        #expect(!router.destination.onDevice && router.destination.masked)
        for k in ["privacy.maskEmails", "privacy.maskPhones", "privacy.maskKeys", "privacy.maskNames"] {
            prefs.set(k, false)
        }
        prefs.set("privacy.maskPatterns", "")
        #expect(!router.destination.onDevice && !router.destination.masked)
        prefs.set("privacy.maskNames", true)
        #expect(router.destination.masked)
    }

    /// OPN-345, item 4: with a provider chosen, reading what AI can do, over and over, decodes
    /// the saved providers' settings once, and once more when they change; the change still
    /// takes effect at the next read.
    @Test func availabilityDecodesTheSettingsOnlyWhenTheyChange() {
        let prefs = Preferences.isolated()
        let (settings, _) = Self.make(prefs)
        settings.setEnabled(true, for: "openai")
        let decoded = Count()
        let isOn = ProviderSettings.onReader("openai", defaults: prefs.defaults) { data in
            decoded.add()
            return try? JSONDecoder().decode([ProviderConfig].self, from: data)
        }
        let policy = ProviderPolicy(
            isOn: isOn, consent: { nil }, masking: { Masker.Options() }, cloudListing: CloudListing(.unmarked))
        let router = AIRouter(lock: DocumentLock(false), onDevice: ScriptedEngine(defaultIdeas: []))
        router.choose(
            settings.config("openai"), allowList: HostAllowList(),
            network: ProviderNetwork(gating: RecordedTransport([])) { true }, key: { nil }, policy: policy)
        for _ in 0..<50 { #expect(router.availability == .ready && router.capabilities.contextTokens == 128_000) }
        #expect(decoded.value == 1)
        settings.setEnabled(false, for: "openai")
        for _ in 0..<50 { #expect(router.route() is ScriptedEngine) }
        #expect(decoded.value == 2)
        prefs.setData(ProviderSettings.configsKey, Data("not json".utf8))
        #expect(!isOn())
        prefs.setData(ProviderSettings.configsKey, nil)
        #expect(!isOn())
    }

    /// OPN-343 (D742, D753) with the app's own settings: with nothing read since launch, a model
    /// on Ollama might be a cloud model; Test Connection reads which are, and the guard goes by
    /// it. A test that can't read the listing says so in the row, and nothing counts as local
    /// again until it's read; choosing another model asks again too.
    @Test func ollamasListingIsReadForTheGuard() async throws {
        let tags =
            #"{"models":[{"name":"helper:latest","remote_model":"gpt-oss:120b","#
            + #""remote_host":"https://ollama.com:443"},{"name":"plain:latest"}]}"#
        let models = #"{"data":[{"id":"helper:latest"},{"id":"plain:latest"}]}"#
        func answer(tags: String?) {
            FakeProviders.reset { r in
                switch r.url.path() {
                case "/v1/chat/completions": return .reply(200, hello)
                case "/api/tags": return tags == nil ? .reply(500, "") : .reply(200, tags ?? "")
                default: return .reply(200, models)
                }
            }
        }
        func paths() -> [String] { FakeProviders.requests.map { $0.url.path() } }
        answer(tags: tags)
        let prefs = Preferences.isolated()
        let (settings, transport) = Self.make(prefs)
        settings.setEnabled(true, for: "ollama")
        let lock = DocumentLock(true)
        func provider(_ model: String) throws -> GuardedProvider {
            #expect(settings.setModel(model, for: "ollama"))
            let config = try #require(settings.config("ollama"))
            let made = ProviderFactory.make(
                config, allowList: HostAllowList(),
                network: ProviderNetwork(gating: transport, remoteAllowed: Self.switches(prefs)), key: { nil },
                lock: lock, policy: .settings(for: "ollama", prefs: prefs))
            return try #require(made)
        }
        let helper = try provider("helper:latest")
        #expect(helper.locality == .remote, "not read since launch")
        #expect(await settings.test("ollama") == .works(models: ["helper:latest", "plain:latest"]))
        #expect(paths() == ["/v1/models", "/api/tags"] && settings.modelMessage("ollama") == nil)
        // The same provider, with nothing rebuilt, refused in the guard's order (D699): the
        // switches (off on a fresh install), the lock, consent.
        #expect(await Self.refusal(helper) == .networkOff)
        Self.networkOn(prefs)
        #expect(await Self.refusal(helper) == .localOnlyCloudModel)
        lock.set(false)
        #expect(await Self.refusal(helper) == .noConsent)
        #expect(paths().count == 2 && transport.entries.count == 2)
        #expect(settings.recordConsent(for: "ollama") && settings.consent(for: "ollama")?.host == "localhost")
        #expect(await Self.refusal(helper) == nil)
        #expect(paths().last == "/v1/chat/completions")

        // Another model: asked again before its first request, which is local and needs nothing.
        settings.withdrawConsent(for: "ollama")
        lock.set(true)
        answer(tags: tags)
        let plain = try provider("plain:latest")
        #expect(plain.locality == .remote, "the model changed, so nothing is known")
        #expect(await Self.refusal(plain) == nil)
        #expect(paths() == ["/api/tags", "/v1/chat/completions"])
        #expect(plain.locality == .loopback && !settings.recordConsent(for: "ollama"))

        // The listing can't be read: the server still answered the test, and the row says what
        // the rest means; the model is refused again.
        answer(tags: nil)
        #expect(await settings.test("ollama")?.succeeded == true)
        let line =
            "OpenNexus couldn’t check which Ollama models run in the cloud, so it treats them all as cloud models."
        #expect(settings.modelMessage("ollama") == line)
        #expect(await Self.refusal(plain) == .localOnlyUncheckedModel)
        #expect(!paths().contains("/v1/chat/completions"))
        answer(tags: tags)
        #expect(await settings.test("ollama")?.succeeded == true)
        #expect(settings.modelMessage("ollama") == nil && plain.locality == .loopback)
    }

    /// One place in the app records a consent, the consent sheet's Send button, and it does so
    /// once; no code makes a consent or a policy outside the places R3 defines them.
    @Test func noProductionCodeGrantsConsent() throws {
        let sheet = "AIConsentHost.swift"
        let allowed: [String: Set<String>] = [
            // Without its parenthesis: a bare reference would hand it on to be called elsewhere.
            "recordConsent": ["ProviderPolicySettings.swift", sheet],
            "aiConsent = AIConsentAsk": [],
            "AIConsentView(controller:": ["AIConsentHost.swift"],
            "ProviderConsent(version:": ["ProviderPolicySettings.swift"],
            "ProviderConsent.key(": ["ProviderPolicySettings.swift", "ProviderConsent.swift"],
            "ai.consent.": ["ProviderConsent.swift", "ProviderPolicySettings.swift"],
            "ProviderPolicy(": ["GuardedProvider.swift", "ProviderPolicySettings.swift"],
        ]
        for dir in ["Sources", "App"] {
            for f in NetworkPrivacyTests.files(under: dir, ext: ["swift"]) {
                let text = try String(contentsOf: f, encoding: .utf8)
                    .split(separator: "\n", omittingEmptySubsequences: false)
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
                for (needle, files) in allowed where text.contains(needle) {
                    #expect(files.contains(f.lastPathComponent), "\(f.lastPathComponent) uses \(needle)")
                }
                guard f.lastPathComponent == sheet else { continue }
                #expect(text.components(separatedBy: "recordConsent").count == 2, "one call")
                let agree = try #require(text.range(of: "    private func agree() {"), "no other file can reach it")
                let end = try #require(text[agree.upperBound...].range(of: "\n    }\n"))
                #expect(text[agree.upperBound..<end.lowerBound].contains("recordConsent("), "in the Send button's")
                // Only for a sheet on the screen, checked before anything else is done.
                let first = text[agree.upperBound...].split(separator: "\n").first ?? ""
                #expect(first.contains("isShowing(ask) else { return }"), "\(first)")
            }
        }
    }
}

/// How many times something ran, counted from any thread.
private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func add() { lock.withLock { n += 1 } }
}

/// The bodies of the requests a provider hands its transport, as they leave NexusAI, then
/// the requests themselves through `base`.
final class BodyRecorder: ProviderTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String] = []
    let base: any ProviderTransport
    var bodies: [String] { lock.withLock { kept } }

    init(_ base: any ProviderTransport) { self.base = base }

    func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        lock.withLock { kept.append(String(decoding: request.body, as: UTF8.self)) }
        return base.send(request)
    }
}
