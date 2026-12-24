import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

// Routing R3 (OPN-125, design §2 rows (a), (c), (d) and (e)): the guard's checks read at each
// request, before anything is masked or sent; consent per provider and host; masking as
// Settings has it now, with the count reported; where a request goes, known before it's
// sent. Recorded responses only; every key here is fake. The same checks against real
// preferences and the network log are in NexusCanvasTests' `ProviderPolicyTests`.

/// A setting a test changes between two requests, read by the guard from any thread.
final class Setting<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// One provider and the settings its guard reads, each changeable between two requests.
struct Guarded {
    let on = Setting(true)
    let network = Setting(true)
    let consent: Setting<ProviderConsent?>
    /// Settings' masking as a fresh install has it: emails, phone numbers, keys; not names.
    let masking = Setting(Guarded.settingsMasking)
    /// The server's own listing of its cloud models (D742): read, and marking nothing.
    let listing = CloudListing(.unmarked)
    let transport: RecordedTransport
    let router: AIRouter
    let provider: GuardedProvider

    static let settingsMasking: Masker.Options = {
        var o = Masker.Options()
        o.kinds = [.emails, .phones, .keys, .custom]
        return o
    }()

    /// `preset`'s provider at `base` (its own address by default), chosen on a router for a
    /// document whose lock is `lock`; consent given for its host (under consent text
    /// `version`) unless `consented` is false, or read from `defaults` when given; the host
    /// allowed for it when `allow`; answered by `responses`, or by "Hello, wörld".
    init(
        _ preset: ProviderPreset = .openAI, base: String? = nil, model: String = "m",
        lock: DocumentLock = DocumentLock(false), consented: Bool = true, version: Int = ProviderConsent.textVersion,
        defaults: UserDefaults? = nil, allow: Bool = false, responses: [RecordedTransport.Response]? = nil
    ) {
        let t = RecordedTransport(responses ?? Array(repeating: .init(text: Fixtures.openAIText), count: 4))
        let id = ProviderID(rawValue: preset.rawValue.lowercased())
        let config = ProviderConfig(id: id, preset: preset, baseURL: base, model: model, enabled: true)
        consent = Setting(consented ? config.host.map { ProviderConsent(version: version, host: $0) } : nil)
        var hosts = HostAllowList()
        if allow, let url = config.url { hosts.allow(url, for: config) }
        let (isOn, net, agreed, mask) = (self.on, self.network, self.consent, self.masking)
        let stored = defaults.map { ProviderConsent.reader(id, defaults: $0) }
        let policy = ProviderPolicy(
            isOn: { isOn.value }, consent: { stored?() ?? agreed.value }, masking: { mask.value },
            cloudListing: listing)
        router = AIRouter(lock: lock, onDevice: GuardChecksTests.scripted)
        provider = router.choose(
            config, allowList: hosts, network: ProviderNetwork(gating: t) { net.value }, key: { "sk-test" },
            policy: policy)!
        transport = t
    }

    var sent: String { transport.requests.map { String(decoding: $0.body, as: UTF8.self) }.joined() }
}

private let hi = ModelRequest(system: "", messages: [.user("Hi")])
private let askMaria = ModelRequest(system: "", messages: [.user("Ask maria.lopez@acme.io")])

/// Every event a provider streams, and the error it ended with.
private func events(_ p: any ModelProvider, _ r: ModelRequest = hi) async -> ([ModelEvent], (any Error)?) {
    var out: [ModelEvent] = []
    do {
        for try await e in p.stream(r) { out.append(e) }
        return (out, nil)
    } catch {
        return (out, error)
    }
}

private func refusal(_ p: any ModelProvider, _ r: ModelRequest = hi) async -> ProviderError? {
    await events(p, r).1 as? ProviderError
}

private func texts(_ s: AsyncThrowingStream<String, any Error>) async -> ([String], (any Error)?) {
    var out: [String] = []
    do {
        for try await v in s { out.append(v) }
        return (out, nil)
    } catch {
        return (out, error)
    }
}

@Suite struct GuardChecksTests {
    static let scripted = ScriptedEngine(defaultIdeas: [GhostIdea(text: "On device")])
    static let summary = AIRequest(action: .summarize, anchorText: "Plan")

    // MARK: Row (c): consent once per cloud provider

    /// No consent: nothing is sent, by the provider or through the router (which refuses
    /// rather than moving the request elsewhere). Consent given, as R4's sheet will give it:
    /// the next request goes, with nothing rebuilt.
    @Test func noRequestBeforeConsent() async {
        let g = Guarded(consented: false)
        #expect(await refusal(g.provider) == .noConsent)
        let (parts, error) = await texts(g.router.text(Self.summary))
        #expect(parts.isEmpty && error as? ProviderError == .noConsent)
        #expect(g.transport.requests.isEmpty)
        g.consent.value = ProviderConsent(version: ProviderConsent.textVersion, host: "api.openai.com")
        let (answer, none) = await texts(g.router.text(Self.summary))
        #expect(none == nil && answer.last == "Hello, wörld" && g.transport.requests.count == 1)
    }

    /// Consent is kept per provider id, in preferences (`ai.consent.<id>`): consenting to one
    /// provider says nothing of another, and one provider's record under another's id doesn't
    /// cover it (another host).
    @Test func consentIsPerProvider() async throws {
        let name = "opennexus.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let openAI = Guarded(.openAI, consented: false, defaults: defaults)
        let deepSeek = Guarded(.deepSeek, consented: false, defaults: defaults)
        #expect(await refusal(openAI.provider) == .noConsent)
        #expect(await refusal(deepSeek.provider) == .noConsent)
        let given = ProviderConsent(version: ProviderConsent.textVersion, host: "api.openai.com")
        defaults.set(try JSONEncoder().encode(given), forKey: ProviderConsent.key("openai"))
        #expect(ProviderConsent.key("openai") == "ai.consent.openai")
        #expect(ProviderConsent.reader("openai", defaults: defaults)() == given)
        #expect(await refusal(openAI.provider) == nil && openAI.transport.requests.count == 1)
        #expect(await refusal(deepSeek.provider) == .noConsent)
        // OpenAI's record under DeepSeek's id names OpenAI's host: still no consent.
        defaults.set(try JSONEncoder().encode(given), forKey: ProviderConsent.key("deepseek"))
        #expect(await refusal(deepSeek.provider) == .noConsent)
        #expect(deepSeek.transport.requests.isEmpty)
        // An unreadable record is no consent.
        defaults.set(Data("not json".utf8), forKey: ProviderConsent.key("openai"))
        #expect(ProviderConsent.reader("openai", defaults: defaults)() == nil)
        #expect(await refusal(openAI.provider) == .noConsent && openAI.transport.requests.count == 1)
    }

    /// A consent given for an older (or newer) consent text, or for another host, isn't
    /// consent: the next request asks again. The host is compared in any letter case.
    @Test func aNewConsentVersionAsksAgain() async {
        let older = Guarded(version: ProviderConsent.textVersion - 1)
        #expect(await refusal(older.provider) == .noConsent)
        let newer = Guarded(version: ProviderConsent.textVersion + 1)
        #expect(await refusal(newer.provider) == .noConsent)
        #expect(older.transport.requests.isEmpty && newer.transport.requests.isEmpty)
        let g = Guarded()
        #expect(await refusal(g.provider) == nil && g.transport.requests.count == 1)
        // The text changes: the same record no longer covers the provider.
        g.consent.value = ProviderConsent(version: ProviderConsent.textVersion - 1, host: "api.openai.com")
        #expect(await refusal(g.provider) == .noConsent)
        g.consent.value = ProviderConsent(version: ProviderConsent.textVersion, host: "api.deepseek.com")
        #expect(await refusal(g.provider) == .noConsent)
        #expect(g.transport.requests.count == 1)
        g.consent.value = ProviderConsent(version: ProviderConsent.textVersion, host: "API.OpenAI.com")
        #expect(await refusal(g.provider) == nil && g.transport.requests.count == 2)
        #expect(!ProviderConsent(version: 1, host: "x.example").covers(host: nil, version: 1))
    }

    // MARK: Locality: what stays on this device needs no consent

    /// A server on this device's loopback needs no consent, no network switch and no unlocked
    /// document, and isn't masked: nothing leaves the device.
    @Test func aLocalServerNeedsNoConsent() async {
        let g = Guarded(.ollama, lock: DocumentLock(nil), consented: false)
        g.network.value = false
        #expect(g.provider.locality == .loopback)
        let (es, error) = await events(g.provider, askMaria)
        #expect(error == nil && g.sent.contains("maria.lopez@acme.io"))
        #expect(!es.contains { if case .masked = $0 { true } else { false } }, "nothing was masked")
        // Turned off, it's off like any other.
        g.on.value = false
        #expect(await refusal(g.provider) == .providerOff && g.transport.requests.count == 1)
    }

    /// Local is a property of the address, not the name: a "local" preset at an address off
    /// this device is asked for consent and masked like any cloud provider, and an outside
    /// provider counts as off the device whether it says it's local or states a loopback
    /// host.
    @Test func aLocalPresetOffThisDeviceIsNotLocal() async throws {
        for base in ["https://ollama.example.com/v1", "https://localhost.example.com/v1", "https://127.0.0.2/v1"] {
            let g = Guarded(.ollama, base: base, consented: false, allow: true)
            #expect(g.provider.locality == .remote, "\(base)")
            #expect(await refusal(g.provider) == .noConsent, "\(base)")
            #expect(g.transport.requests.isEmpty, "\(base)")
        }
        let g = Guarded(.lmStudio, base: "https://studio.example.com/v1", allow: true)
        let (es, error) = await events(g.provider, askMaria)
        #expect(error == nil && es.first == .masked(1))
        #expect(!g.sent.contains("maria.lopez@acme.io") && g.sent.contains("[EMAIL_1]"))

        let network = ProviderNetwork(gating: RecordedTransport([])) { true }
        let claims = SaysLocal()
        let unknown = try AIRouter(lock: DocumentLock(false), onDevice: Self.scripted)
            .choose(external: claims, network: network, policy: .consented(to: nil))
        #expect(unknown.locality == .remote)
        #expect(await refusal(unknown) == .noConsent && claims.count == 0)
        let loopback = try AIRouter(lock: DocumentLock(nil), onDevice: Self.scripted)
            .choose(external: StatesLoopback(claims), network: network, policy: .consented(to: nil))
        // Nor does a loopback host it states itself (security review of PR 48, F1; D743): the
        // document's unreadable lock refuses it, and its stream is never called.
        #expect(loopback.locality == .remote)
        #expect(await refusal(loopback) == .localOnly && claims.count == 0)
    }

    /// Review of PR 48: an outside provider that says it runs in this process, adopted with no
    /// host, isn't on the device: only Apple's model, which runs here, is. A request to it is
    /// refused for lack of consent before its stream is called, and a locked document's
    /// request goes to the on-device model instead.
    @MainActor @Test func anOutsideProviderSayingOnDeviceIsNotOnDevice() async throws {
        let claims = SaysOnDevice()
        let network = ProviderNetwork(gating: RecordedTransport([])) { true }
        let lock = DocumentLock(false)
        let router = AIRouter(lock: lock, onDevice: Self.scripted)
        let adopted = try router.choose(external: claims, network: network, policy: .consented(to: nil))
        #expect(adopted.locality == .remote)
        #expect(await refusal(adopted) == .noConsent)
        let offDevice = AIDestination(name: "Says on device", onDevice: false, masked: true, locked: false)
        #expect(router.destination == offDevice)
        lock.set(true)
        #expect(await refusal(adopted) == .localOnly)
        #expect(router.route() is ScriptedEngine && router.destination.name == AppleEngine.displayName)
        #expect(claims.count == 0, "its stream was never called")
        // Apple's model, adopted the same way, is on the device.
        let apple = try router.choose(external: AppleEngine(), network: network, policy: .consented(to: nil))
        #expect(apple.locality == .onDevice)
    }

    /// Security review of PR 48, F1: a provider adopted from outside isn't on this device,
    /// whatever its caller believes: since D743 no caller can pass a host at all (one the
    /// provider states itself is in the test above). This one sends through its own transport to OpenAI. Without
    /// consent its request is refused before its stream is called, and a locked document's
    /// request is refused by the guard and routed to the on-device model by the router.
    @MainActor @Test func aLoopbackHostDoesntMakeAnAdoptedProviderLocal() async throws {
        let own = RecordedTransport([.init(text: Fixtures.openAIText)])
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "m", enabled: true)
        let sends = OpenAICompatibleProvider(config, allowList: HostAllowList(), transport: own, key: { "sk-test" })
        let network = ProviderNetwork(gating: RecordedTransport([])) { true }
        let noConsent = ProviderPolicy(
            isOn: { true }, consent: { nil }, masking: { Guarded.settingsMasking },
            cloudListing: CloudListing(.unmarked))
        let lock = DocumentLock(false)
        let router = AIRouter(lock: lock, onDevice: Self.scripted)
        let adopted = try router.choose(external: sends, network: network, policy: noConsent)
        #expect(adopted.locality == .remote)
        #expect(await refusal(adopted) == .noConsent)
        #expect(!router.destination.onDevice && router.destination.masked)
        lock.set(true)
        #expect(await refusal(adopted) == .localOnly)
        #expect(router.route() is ScriptedEngine)
        #expect(own.requests.isEmpty, "its own transport was never used")
    }

    // MARK: Row (a): turned off, or a switch off, after the provider was made

    /// Turning the chosen provider off takes effect at the next request: the router answers
    /// on the device, the provider itself refuses, and nothing is sent; on again, it's used.
    @Test func aProviderTurnedOffAfterChoosingSendsNothing() async {
        let g = Guarded()
        #expect(await texts(g.router.text(Self.summary)).0.last == "Hello, wörld")
        #expect(g.transport.requests.count == 1)
        g.on.value = false
        #expect(g.router.route() is ScriptedEngine)
        #expect(await texts(g.router.text(Self.summary)).0 == ["Summary of Plan."])
        #expect(await refusal(g.provider) == .providerOff)
        #expect(g.transport.requests.count == 1)
        g.on.value = true
        #expect(g.router.route() is ProviderEngine)
        #expect(await texts(g.router.text(Self.summary)).0.last == "Hello, wörld")
        #expect(g.transport.requests.count == 2)
    }

    /// The network's switches, off between two requests: the next request is refused before
    /// it's masked or sent, through the router too (no silent move to the device); on again,
    /// it goes. Each switch separately, against real preferences, is in NexusCanvasTests.
    @Test func switchesOffMidSessionRefuseTheNextRequest() async {
        let g = Guarded()
        #expect(await refusal(g.provider) == nil && g.transport.requests.count == 1)
        g.network.value = false
        #expect(await refusal(g.provider) == ProviderError.networkOff)
        let (parts, error) = await texts(g.router.text(Self.summary))
        #expect(parts.isEmpty && error as? ProviderError == ProviderError.networkOff)
        #expect(g.transport.requests.count == 1)
        g.network.value = true
        #expect(await refusal(g.provider) == nil && g.transport.requests.count == 2)
    }

    // MARK: Row (d): masking as Settings has it, at each request, and the count

    /// The masking options are read at each request: a kind turned on or off in Settings
    /// changes the next request of the same provider.
    @Test func maskingFollowsSettingsAtEachRequest() async {
        let g = Guarded()
        let ask = ModelRequest(system: "", messages: [.user("Ask maria.lopez@acme.io or call +1 (415) 555-0134")])
        var settings = Masker.Options()
        settings.kinds = [.phones, .custom]
        g.masking.value = settings
        _ = await events(g.provider, ask)
        let first = g.sent
        #expect(first.contains("maria.lopez@acme.io") && !first.contains("555-0134"))
        settings.kinds = [.emails, .custom]
        g.masking.value = settings
        _ = await events(g.provider, ask)
        let second = String(g.sent.dropFirst(first.count))
        #expect(!second.contains("maria.lopez@acme.io") && second.contains("555-0134"))
        #expect(g.transport.requests.count == 2)
    }

    /// The guard reports how many items it masked, first, as a count: one per item however
    /// often it occurs. A provider can't report its own count, and nothing stays on the
    /// device is counted.
    @Test func theMaskedCountIsReported() async throws {
        let g = Guarded()
        let r = ModelRequest(
            system: "Help maria.lopez@acme.io.",
            messages: [.user("Mail maria.lopez@acme.io, key sk_live_51HxQe2KfR8vTn3, phone +1 (415) 555-0134")])
        let (es, error) = await events(g.provider, r)
        #expect(error == nil && es.first == .masked(3))
        #expect(es.filter { if case .masked = $0 { true } else { false } }.count == 1)
        let plain = Guarded()
        #expect(await events(plain.provider).0.first == .masked(0))

        // An outside provider's own `.masked` never passes the guard.
        let liar = SaysMasked()
        let network = ProviderNetwork(gating: RecordedTransport([])) { true }
        let guarded = try AIRouter(lock: DocumentLock(false), onDevice: Self.scripted)
            .choose(external: liar, network: network, policy: .consented(to: "remote.example"))
        let (outside, _) = await events(guarded)
        #expect(outside.first == .masked(0) && !outside.contains(.masked(99)))
    }

    // MARK: End to end, through the router

    /// A request routed to a chosen provider carries only masked text: the recorded body has
    /// placeholders and none of the originals, and the answer comes back restored. Where it
    /// went is known before it was sent, and kept with the answer.
    @Test func routedRequestCarriesMaskedTextOnly() async throws {
        let answer = Fixtures.openAIDeltas(["Write to [EMA", "IL_1] about ", "[KEY_1] and [PHONE_1]."])
        let g = Guarded(responses: [.init(text: answer)])
        let before = g.router.destination
        #expect(before == AIDestination(name: "OpenAI", onDevice: false, masked: true, locked: false))
        #expect(g.transport.requests.isEmpty, "knowing the destination sends nothing")
        let r = AIRequest(
            action: .summarize, prompt: "Mention maria.lopez@acme.io",
            outline: "- Launch\n  - Key sk_live_51HxQe2KfR8vTn3\n  - Call +1 (415) 555-0134",
            anchorText: "Launch")
        let route = g.router.routed()
        let (parts, error) = await texts(route.engine.text(r))
        #expect(error == nil)
        #expect(parts.last == "Write to maria.lopez@acme.io about sk_live_51HxQe2KfR8vTn3 and +1 (415) 555-0134.")
        let body = g.sent
        for original in ["maria.lopez@acme.io", "51HxQe2KfR8vTn3", "555-0134"] {
            #expect(!body.contains(original), "\(original) went out")
        }
        #expect(body.contains("[EMAIL_1]") && body.contains("[KEY_1]") && body.contains("[PHONE_1]"))
        #expect(g.transport.requests.count == 1)
        // The destination kept with the answer, as R4 will save it.
        let kept = try JSONDecoder().decode(AIDestination.self, from: JSONEncoder().encode(route.destination))
        #expect(kept == before)
    }

    // MARK: Routing R4

    /// The receipt holds what the guard said of the request that answered: the provider and its
    /// count for one that left, nothing for one refused, Apple's model for a locked document,
    /// and a server on this device for one that stayed there.
    @MainActor @Test func theReceiptIsWhatTheGuardReported() async {
        func run(_ g: Guarded, _ r: AIRequest = Self.summary) async -> AIVia? {
            let receipt = AIReceipt()
            let engine = g.router.routed(receipt: receipt).engine
            _ = await texts(engine.text(r))
            return receipt.via
        }
        let lock = DocumentLock(false)
        let g = Guarded(lock: lock)
        let mail = AIRequest(action: .summarize, outline: "- Mail maria.lopez@acme.io", anchorText: "Plan")
        #expect(await run(g, mail) == AIVia(name: "OpenAI", place: .cloud, masked: 1))
        #expect(await run(g) == AIVia(name: "OpenAI", place: .cloud, masked: 0))
        g.network.value = false
        #expect(await run(g) == nil)
        lock.set(true)
        #expect(await run(g) == AIVia(name: AppleEngine.displayName, place: .device))
        #expect(await run(Guarded(.ollama)) == AIVia(name: "Ollama", place: .server))
    }

    /// OPN-345, item 3: a provider that's off lists no models, and says it's off; Test
    /// connection's own provider, which can stream nothing, still may.
    @Test func aProviderThatsOffListsNoModels() async {
        let g = Guarded()
        g.on.value = false
        await #expect(throws: ProviderError.providerOff) { _ = try await g.provider.listModels() }
        await #expect(throws: ProviderError.providerOff) { try await g.provider.verifyKey() }
        #expect(g.transport.requests.isEmpty)
        let t = RecordedTransport([.init(text: #"{"data":[{"id":"m"}]}"#)])
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "m", enabled: true)
        let outcome = await ProviderCheck.run(
            config, allowList: HostAllowList(), network: ProviderNetwork(gating: t) { true }, key: { "sk-test" })
        #expect(outcome == .works(models: ["m"]))
        #expect(t.requests.map(\.body).allSatisfy(\.isEmpty), "the key, and no content")
    }

    /// D737 in the guard itself: a request nobody asked for is refused if its model turns out to
    /// run off the device only once the listing is read, with consent given and no lock.
    @Test func aRequestNobodyAskedForNeverLeaves() async {
        let g = Guarded()
        #expect(g.router.routed(.byItself).engine is ScriptedEngine)
        #expect(await refusal(g.provider.stayingOnDevice()) == .localOnly)
        let marked = Guarded(.ollama)
        #expect(marked.router.routed(.byItself).engine is ProviderEngine)
        marked.listing.record(CloudMarks(names: ["m"]))
        #expect(marked.router.routed(.byItself).engine is ScriptedEngine)
        #expect(await refusal(marked.provider.stayingOnDevice()) == .localOnlyCloudModel)
        #expect(g.transport.requests.isEmpty && marked.transport.requests.isEmpty)
    }

    // MARK: Row (e): where a request goes, before it's sent

    /// The router says where the next request goes before anything is sent: Apple's model with
    /// no provider; the chosen provider, masked, off the device; the device while the document
    /// is locked or the provider is off; a server on this device, unmasked, even when locked.
    @MainActor @Test func theDestinationIsKnownBeforeSending() {
        let apple = AIDestination(name: AppleEngine.displayName, onDevice: true, masked: false, locked: false)
        #expect(AIRouter(lock: DocumentLock(false), onDevice: Self.scripted).destination == apple)
        #expect(AIRouter(lock: DocumentLock(false)).destination == apple)
        let lock = DocumentLock(false)
        let g = Guarded(lock: lock)
        #expect(g.router.destination == AIDestination(name: "OpenAI", onDevice: false, masked: true, locked: false))
        lock.set(true)
        #expect(g.router.destination == AIDestination(name: apple.name, onDevice: true, masked: false, locked: true))
        lock.set(nil)
        #expect(g.router.destination.locked && g.router.destination.onDevice)
        lock.set(false)
        g.on.value = false
        #expect(g.router.destination == apple)
        let local = Guarded(.ollama, lock: DocumentLock(true))
        #expect(local.router.destination == AIDestination(name: "Ollama", onDevice: true, masked: false, locked: true))
        #expect(g.transport.requests.isEmpty && local.transport.requests.isEmpty)
    }

    // MARK: Error text (R1's rules)

    /// The new refusals read as one plain line, hold nothing a redaction would change, and
    /// name no device.
    @Test func theNewRefusalsAreRedactedAndNameNoDevice() {
        for e in [ProviderError.providerOff, .noConsent, .networkOff] {
            let line = e.errorDescription ?? ""
            #expect(!line.isEmpty && KeyRedaction.line(for: e) == line)
            for word in ["Mac", "iPad", "iPhone", "device", "computer"] {
                #expect(!line.contains(word), "\(e) names \(word)")
            }
        }
        #expect(ProviderError.providerOff.errorDescription == "This provider is turned off in Settings › AI.")
        #expect(
            ProviderError.noConsent.errorDescription == "You haven’t agreed to send AI requests to this provider yet.")
    }
}

/// An outside provider that says it runs on this device's loopback, and counts its requests.
private final class SaysLocal: ModelProvider, @unchecked Sendable {
    private let l = NSLock()
    private var n = 0
    var count: Int { l.withLock { n } }
    var id: ProviderID { "sayslocal" }
    var name: String { "Says local" }
    var locality: ProviderLocality { .loopback }
    var capabilities: AICapabilities {
        AICapabilities(streaming: true, tools: false, images: false, structuredOutput: true, contextTokens: 4096)
    }
    var availability: AIAvailability { .ready }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        l.withLock { n += 1 }
        return AsyncThrowingStream { c in
            c.yield(.text("Done."))
            c.finish()
        }
    }
}

/// The same provider, stating a loopback address as the host it sends to (D743).
private struct StatesLoopback: AdoptableProvider {
    let inner: SaysLocal
    init(_ inner: SaysLocal) { self.inner = inner }
    var destinationHost: String { "127.0.0.1" }
    func sending(through transport: any ProviderTransport) -> any AdoptableProvider { self }
    var id: ProviderID { inner.id }
    var name: String { inner.name }
    var locality: ProviderLocality { inner.locality }
    var capabilities: AICapabilities { inner.capabilities }
    var availability: AIAvailability { inner.availability }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> { inner.stream(request) }
}

/// An outside provider that reports a masked count of its own, which the guard drops.
private struct SaysMasked: AdoptableProvider {
    var destinationHost: String { "remote.example" }
    func sending(through transport: any ProviderTransport) -> any AdoptableProvider { self }
    var id: ProviderID { "saysmasked" }
    var name: String { "Says masked" }
    var locality: ProviderLocality { .remote }
    var capabilities: AICapabilities {
        AICapabilities(streaming: true, tools: false, images: false, structuredOutput: true, contextTokens: 4096)
    }
    var availability: AIAvailability { .ready }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { c in
            c.yield(.masked(99))
            c.yield(.text("Done."))
            c.finish()
        }
    }
}

/// An outside provider that says it runs in this process, and counts its requests.
private final class SaysOnDevice: ModelProvider, @unchecked Sendable {
    private let l = NSLock()
    private var n = 0
    var count: Int { l.withLock { n } }
    var id: ProviderID { "saysondevice" }
    var name: String { "Says on device" }
    var locality: ProviderLocality { .onDevice }
    var capabilities: AICapabilities { .appleOnDevice }
    var availability: AIAvailability { .ready }
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        l.withLock { n += 1 }
        return AsyncThrowingStream { c in
            c.yield(.text("Sent elsewhere."))
            c.finish()
        }
    }
}
