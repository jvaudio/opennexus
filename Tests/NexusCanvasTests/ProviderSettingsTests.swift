import Foundation
import NexusAI
import NexusNet
import Security
import Testing

@testable import NexusCanvas
@testable import NexusFormat
@testable import NexusScene

/// Providers' hosts, in memory: each request is recorded and answered by `answer` (nil
/// never answers; `fail` drops the connection). Requests arrive through `NetService`, the
/// code the network service and the iPad's adapter run.
final class FakeProviders: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: Data
    }

    enum Answer: Sendable {
        case reply(Int, String)
        case silence
        case fail
    }

    nonisolated(unsafe) static var answer: @Sendable (Seen) -> Answer = { _ in .reply(500, "") }
    nonisolated(unsafe) static var seen: [Seen] = []
    static let lock = NSLock()

    static func reset(_ answer: @escaping @Sendable (Seen) -> Answer) {
        lock.withLock {
            self.answer = answer
            seen = []
        }
    }

    static var requests: [Seen] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let s = Seen(
            method: request.httpMethod ?? "GET", url: url, headers: request.allHTTPHeaderFields ?? [:],
            body: request.httpBody ?? Data())
        let a = Self.lock.withLock {
            Self.seen.append(s)
            return Self.answer(s)
        }
        switch a {
        case .reply(let status, let body):
            let headers = ["Content-Type": "application/json"]
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .silence: break
        case .fail: client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        }
    }

    override func stopLoading() {}
}

/// A provider's requests through `NetService` in this process, as `InProcessNetwork` sends
/// them on the iPad and `OpenNexusNet.xpc` on the Mac; the log entries the service writes
/// are kept, as the Privacy card would get them.
final class ServiceProviderTransport: ProviderTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [NetLogEntry] = []
    var entries: [NetLogEntry] { lock.withLock { kept } }

    func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        let parts = NetService(protocolClasses: [FakeProviders.self]).stream(NetStreamJob(request), body: request.body)
        return AsyncThrowingStream { c in
            let task = Task {
                for await part in parts {
                    switch part {
                    case .head(let status, let headers): c.yield(.head(status: status, headers: headers))
                    case .bytes(let bytes): c.yield(.bytes(bytes))
                    case .end(let why, let log):
                        self.lock.withLock { self.kept += log }
                        if let why { c.finish(throwing: ProviderError.unreachable(why)) } else { c.finish() }
                    }
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

/// A provider that answers only when told to, so a test can act while a request is out.
/// `pending()` returns when a request has arrived: a signal from `send`, not a poll, so a
/// busy main actor in the parallel run only delays it.
final class HeldTransport: ProviderTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var held: [AsyncThrowingStream<TransportPart, any Error>.Continuation] = []
    /// Requests that arrived with nobody waiting for them yet.
    private var unclaimed = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private var urls: [String] = []
    /// Every request that reached this transport, in order.
    var sent: [String] { lock.withLock { urls } }

    func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        AsyncThrowingStream { c in
            let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
                urls.append(request.url.absoluteString)
                held.append(c)
                if waiters.isEmpty {
                    unclaimed += 1
                    return nil
                }
                return waiters.removeFirst()
            }
            waiter?.resume()
        }
    }

    /// Returns once the next request is out (each request is claimed by one call).
    func pending() async {
        await withCheckedContinuation { (w: CheckedContinuation<Void, Never>) in
            let ready: Bool = lock.withLock {
                if unclaimed > 0 {
                    unclaimed -= 1
                    return true
                }
                waiters.append(w)
                return false
            }
            if ready { w.resume() }
        }
    }

    /// Answers every request waiting with 200 and `body`.
    func release(_ body: String) {
        let waiting = lock.withLock {
            defer { held = [] }
            return held
        }
        for c in waiting {
            c.yield(.head(status: 200, headers: [:]))
            c.yield(.bytes(Data(body.utf8)))
            c.finish()
        }
    }
}

/// Settings › AI › Providers (OPN-124: OPN-167, OPN-168, OPN-169).
@MainActor
@Suite(.serialized) struct ProviderSettingsTests {
    nonisolated static let key = "sk-proj-TEST0123456789abcdefKEY"

    /// Settings with keys in memory and the network through the in-process service.
    static func make(
        _ prefs: Preferences = .isolated(), device: HostDevice = .mac, secrets: MemorySecrets = MemorySecrets()
    ) -> (ProviderSettings, ServiceProviderTransport) {
        let transport = ServiceProviderTransport()
        let on = PlatformNetwork.aiNetworkOn(prefs.defaults)
        let settings = ProviderSettings(
            prefs: prefs, keys: ProviderKeys(store: secrets), device: device,
            network: { ProviderNetwork(gating: transport, remoteAllowed: on) })
        return (settings, transport)
    }

    static func networkOn(_ prefs: Preferences) {
        prefs.set("network.enabled", true)
        prefs.set("network.ai", true)
    }

    nonisolated static let models = #"{"object":"list","data":[{"id":"gpt-b"},{"id":"gpt-a"}]}"#

    // MARK: OPN-168 · the pane

    /// Every provider is off until turned on; the Mac lists local servers, the iPad and the
    /// iPhone only cloud providers. The AI switch is off on a fresh install too.
    @Test func everyProviderIsOffAtFirst() {
        let prefs = Preferences.isolated()
        let (mac, _) = Self.make(prefs)
        #expect(mac.configs.map(\.preset) == [.openAI, .anthropic, .deepSeek, .kimi, .openRouter, .ollama, .lmStudio])
        #expect(mac.configs.allSatisfy { !$0.enabled })
        #expect(
            mac.configs.map(\.id.rawValue) == [
                "openai", "anthropic", "deepseek", "kimi", "openrouter", "ollama", "lmstudio",
            ])
        #expect(mac.configs.map(\.keyAccount).first == "ai.openai")
        for device in [HostDevice.iPad, .iPhone] {
            let (pad, _) = Self.make(.isolated(), device: device)
            #expect(pad.configs.map(\.preset) == [.openAI, .anthropic, .deepSeek, .kimi, .openRouter])
        }
        #expect(!prefs.bool("network.ai") && !PlatformNetwork.aiNetworkOn(prefs.defaults)())
        let row = SettingsSchema.allRows.first { $0.2.key == "network.ai" }
        #expect(row?.0.id == "privacy" && row?.2.defaultValue == .bool(false))
        let card = SettingsSchema.allRows.first { $0.2.key == "ai.providers" }
        #expect(card?.0.id == "ai" && card?.2.kind == .card("aiProviders"))
        #expect(SettingsSchema.search("anthropic").contains { $0.2.key == "ai.providers" })
        let pad = SettingsSchema.panes(for: .iPad).first { $0.id == "ai" }
        #expect(pad?.sections.contains { $0.title == "Providers" } == true)
    }

    /// On or off and the model persist in preferences; what can't be read stays off.
    @Test func settingsPersistWithoutTheKey() throws {
        let prefs = Preferences.isolated()
        let secrets = MemorySecrets()
        let (s, _) = Self.make(prefs, secrets: secrets)
        s.setEnabled(true, for: "anthropic")
        s.setModel("  claude-test \n", for: "anthropic")
        #expect(s.saveKey(Self.key, for: "anthropic"))
        let (again, _) = Self.make(prefs, secrets: secrets)
        let c = try #require(again.config("anthropic"))
        #expect(c.enabled && c.model == "claude-test" && c.baseURL == "https://api.anthropic.com")
        #expect(again.hasKey("anthropic") && !again.hasKey("openai"))
        #expect(again.config("deepseek")?.model == "deepseek-flash" && again.config("deepseek")?.enabled == false)
        prefs.setData(ProviderSettings.configsKey, Data("not json".utf8))
        #expect(Self.make(prefs).0.configs.allSatisfy { !$0.enabled })
    }

    // MARK: OPN-167 · keys

    /// One Keychain item per provider, under `ai.<id>`; never in preferences. Replacing
    /// overwrites, removing deletes, a paste's spaces are dropped, and an empty key saves
    /// nothing. Local servers take no key.
    @Test func keysAreOneItemPerProviderAndNeverInPreferences() throws {
        let prefs = Preferences.isolated()
        let secrets = MemorySecrets()
        let (s, _) = Self.make(prefs, secrets: secrets)
        #expect(s.saveKey("  \(Self.key)\n", for: "openai"))
        #expect(s.saveKey("sk-ant-other", for: "anthropic"))
        #expect(!s.saveKey("   ", for: "deepseek") && !s.saveKey("x", for: "ollama"))
        #expect(secrets.accounts == ["ai.anthropic", "ai.openai"])
        #expect(secrets.secret("ai.openai") == Data(Self.key.utf8))
        s.setEnabled(true, for: "openai")
        s.setModel("gpt-a", for: "openai")
        // Nothing in preferences holds it, in any form.
        for (name, value) in prefs.defaults.dictionaryRepresentation() {
            let text = (value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
            #expect(!text.contains(Self.key) && !text.contains("sk-ant-other"), "\(name)")
        }
        let stored = try #require(prefs.data(ProviderSettings.configsKey))
        #expect(!String(decoding: stored, as: UTF8.self).contains(Self.key))
        #expect(!String(decoding: stored, as: UTF8.self).contains("sk-ant-other"))
        #expect(s.saveKey("sk-proj-replacement", for: "openai"))
        #expect(secrets.secret("ai.openai") == Data("sk-proj-replacement".utf8) && secrets.accounts.count == 2)
        s.removeKey(for: "openai")
        #expect(secrets.secret("ai.openai") == nil && !s.hasKey("openai") && s.hasKey("anthropic"))
    }

    /// The real Keychain store's item: the app's generic password under `org.opennexus.ai`,
    /// readable only while unlocked, never synced. Built here without calling the Keychain.
    @Test func theKeychainItemIsPrivateToThisDevice() throws {
        let keys = ProviderKeys()
        let store = try #require(keys.store as? KeychainSecrets)
        #expect(store.service == "org.opennexus.ai" && store.label == "OpenNexus AI provider key")
        let item = store.item(Data("k".utf8), "ai.openai")
        #expect(item[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(item[kSecAttrService as String] as? String == "org.opennexus.ai")
        #expect(item[kSecAttrAccount as String] as? String == "ai.openai")
        // This device only: not in a backup restored to another device (review F1).
        #expect(
            item[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        #expect(item[kSecAttrSynchronizable as String] == nil)
        #expect(item[kSecValueData as String] as? Data == Data("k".utf8))
        // Sharing's items keep their own service and label.
        #expect(KeychainSecrets().label == "OpenNexus sharing" && KeychainSecrets().service == "org.opennexus.sharing")
    }

    /// The real Keychain, end to end. Off unless NEXUS_KEYCHAIN_TESTS is set: on a runner
    /// whose login Keychain is locked, macOS would ask to unlock it and the test would wait.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_KEYCHAIN_TESTS"] != nil))
    func theRealKeychainKeepsAndRemovesAKey() {
        // This device only, as provider keys are stored: a Keychain that refused that setting
        // would fail here and not in a user's Settings.
        let store = KeychainSecrets(
            service: "org.opennexus.ai.test.\(UUID().uuidString)", label: "OpenNexus test", thisDeviceOnly: true)
        let keys = ProviderKeys(store: store)
        let config = ProviderConfig(id: "openai", preset: .openAI)
        defer { keys.remove(for: config) }
        #expect(keys.key(for: config) == nil)
        #expect(keys.save(Self.key, for: config))
        #expect(keys.key(for: config) == Self.key)
        #expect(keys.save("sk-replaced", for: config))
        #expect(keys.reader(for: config)() == "sk-replaced")
        keys.remove(for: config)
        #expect(keys.key(for: config) == nil)
    }

    // MARK: OPN-169 · Test connection

    /// Off, or with the switches off, nothing reaches the service: no request, no log entry.
    @Test func nothingLeavesUntilTurnedOn() async {
        FakeProviders.reset { _ in .reply(200, Self.models) }
        let prefs = Preferences.isolated()
        let (s, transport) = Self.make(prefs)
        s.saveKey(Self.key, for: "openai")
        Self.networkOn(prefs)
        #expect(await s.test("openai") == .off)
        #expect(s.message("openai") == "Turn on OpenAI first. Nothing was sent.")
        s.setEnabled(true, for: "openai")
        prefs.set("network.ai", false)
        #expect(await s.test("openai") == .networkOff)
        #expect(FakeProviders.requests.isEmpty && transport.entries.isEmpty)
        #expect(s.message("openai")?.hasSuffix("Nothing was sent.") == true)
        s.removeKey(for: "openai")
        Self.networkOn(prefs)
        #expect(await s.test("openai") == .noKey)
        #expect(s.message("openai") == "Save an API key for OpenAI first. Nothing was sent.")
        #expect(FakeProviders.requests.isEmpty && transport.entries.isEmpty)
    }

    /// Settings with keys in memory and a provider that answers when the test says.
    static func makeHeld(_ prefs: Preferences) -> (ProviderSettings, HeldTransport) {
        let transport = HeldTransport()
        let settings = ProviderSettings(
            prefs: prefs, keys: ProviderKeys(store: MemorySecrets()), device: .mac,
            network: { ProviderNetwork(gating: transport) { true } })
        return (settings, transport)
    }

    /// The key removed while a test is out: its answer, got with the old key, is dropped,
    /// and the row is back to not tested, with no model list (review on PR #30).
    @Test(.timeLimit(.minutes(2))) func removingTheKeyDuringATestDropsItsResult() async {
        let (s, transport) = Self.makeHeld(.isolated())
        s.saveKey(Self.key, for: "openai")
        s.setEnabled(true, for: "openai")
        let running = Task { await s.test("openai") }
        await transport.pending()
        s.removeKey(for: "openai")
        transport.release(Self.models)
        _ = await running.value
        #expect(s.outcomes["openai"] == nil && s.message("openai") == nil)
        #expect(s.models["openai"] == nil)
        #expect(!s.testing.contains("openai"))
    }

    /// Turned off while a test is out: nothing is recorded, and the models an earlier test
    /// listed are gone too.
    @Test(.timeLimit(.minutes(2))) func turningAProviderOffDuringATestDropsItsResult() async {
        let (s, transport) = Self.makeHeld(.isolated())
        s.saveKey(Self.key, for: "openai")
        s.setEnabled(true, for: "openai")
        let first = Task { await s.test("openai") }
        await transport.pending()
        transport.release(Self.models)
        #expect(await first.value == .works(models: ["gpt-a", "gpt-b"]))
        #expect(s.models["openai"] == ["gpt-a", "gpt-b"])
        let second = Task { await s.test("openai") }
        await transport.pending()
        s.setEnabled(false, for: "openai")
        transport.release(Self.models)
        _ = await second.value
        #expect(s.outcomes["openai"] == nil && s.models["openai"] == nil)
        // A new key saved mid-test drops the result as well.
        s.setEnabled(true, for: "openai")
        let third = Task { await s.test("openai") }
        await transport.pending()
        s.saveKey("sk-proj-another-key-0000", for: "openai")
        transport.release(Self.models)
        _ = await third.value
        #expect(s.outcomes["openai"] == nil && s.models["openai"] == nil)
    }

    /// Through the service: the key goes to the provider's own host, the log has the host,
    /// method, status and sizes, and neither the log nor anything shown holds the key.
    @Test func aWorkingProviderListsItsModelsAndLogsNoKey() async throws {
        FakeProviders.reset { _ in .reply(200, Self.models) }
        let prefs = Preferences.isolated()
        Self.networkOn(prefs)
        let (s, transport) = Self.make(prefs)
        s.saveKey(Self.key, for: "openai")
        s.setEnabled(true, for: "openai")
        #expect(await s.test("openai") == .works(models: ["gpt-a", "gpt-b"]))
        #expect(s.models["openai"] == ["gpt-a", "gpt-b"])
        #expect(s.message("openai") == "OpenAI answered and lists 2 models.")
        let seen = try #require(FakeProviders.requests.first)
        #expect(FakeProviders.requests.count == 1)
        #expect(seen.method == "GET" && seen.url.absoluteString == "https://api.openai.com/v1/models")
        #expect(seen.headers["Authorization"] == "Bearer \(Self.key)" && seen.body.isEmpty)
        let entry = try #require(transport.entries.first)
        #expect(transport.entries.count == 1)
        #expect(entry.host == "api.openai.com" && entry.method == "GET" && entry.purpose == "AI: OpenAI")
        #expect(entry.status == 200 && entry.sent == 0 && entry.received == Self.models.utf8.count)
        try Self.expectNoKey(in: transport.entries)
    }

    /// Every failure says what's wrong in a line, and neither it nor the log holds the key,
    /// even when the provider echoes the key back.
    @Test func everyFailureIsSpecificAndHoldsNoKey() async throws {
        let prefs = Preferences.isolated()
        Self.networkOn(prefs)
        let (s, transport) = Self.make(prefs)
        s.timeout = .milliseconds(400)
        s.saveKey(Self.key, for: "openai")
        s.setEnabled(true, for: "openai")
        let echo = #"{"error":{"message":"Incorrect API key provided: \#(Self.key)","code":"invalid_api_key"}}"#
        let cases: [(FakeProviders.Answer, ProviderCheck.Outcome, String)] = [
            (.reply(401, echo), .badKey, "OpenAI didn’t accept the key. Check it, then save it again."),
            (
                .reply(400, #"{"error":{"message":"Bad key \#(Self.key) for this org"}}"#),
                .failed(.badRequest("Bad key [key] for this org")),
                "OpenAI refused the request: Bad key [key] for this org"
            ),
            (
                .reply(429, #"{"error":{"message":"You exceeded your current quota.","type":"insufficient_quota"}}"#),
                .failed(.usageLimit("You exceeded your current quota.")),
                "OpenAI says this account has reached its usage limit: You exceeded your current quota."
            ),
            (
                .reply(429, "{}"), .failed(.rateLimited(retryAfter: nil)),
                "OpenAI is limiting requests for this key. Try again in a moment."
            ),
            (.reply(502, "{}"), .failed(.server(502)), "OpenAI had a problem (502). Try again in a moment."),
            (.silence, .timedOut, "OpenAI didn’t answer in time. Try again in a moment."),
        ]
        var shown: [String] = []
        for (answer, outcome, message) in cases {
            FakeProviders.reset { _ in answer }
            #expect(await s.test("openai") == outcome)
            #expect(s.message("openai") == message)
            shown.append(s.message("openai") ?? "")
        }
        FakeProviders.reset { _ in .fail }
        if case .unreachable(let why)? = await s.test("openai") {
            #expect(!why.isEmpty && s.message("openai")?.hasPrefix("Couldn’t reach OpenAI: ") == true)
        } else {
            Issue.record("a dropped connection isn't unreachable: \(String(describing: s.outcomes["openai"]))")
        }
        shown.append(s.message("openai") ?? "")
        // The ones nothing here can make happen, in words.
        for o in [ProviderCheck.Outcome.hostNotAllowed("evil.example.com"), .networkOff, .off, .noKey] {
            shown.append(ProviderSettings.message(o, name: "OpenAI"))
        }
        #expect(
            ProviderSettings.message(ProviderCheck.Outcome.hostNotAllowed("evil.example.com"), name: "OpenAI")
                == "OpenAI may not reach evil.example.com. Nothing was sent.")
        for m in shown {
            #expect(!m.isEmpty && !m.contains(Self.key) && !m.contains("TEST0123"), "\(m)")
        }
        #expect(!transport.entries.isEmpty)
        try Self.expectNoKey(in: transport.entries)
        for o in s.outcomes.values { #expect(!"\(o)".contains(Self.key)) }
    }

    /// The log as the Privacy card keeps it (JSON) and exports it (CSV), without the key.
    static func expectNoKey(in entries: [NetLogEntry]) throws {
        let log = NetworkLog(file: nil)
        log.append(entries)
        let json = String(decoding: try JSONEncoder().encode(log.entries), as: UTF8.self)
        for text in [json, log.csv(), NetworkActivity.table(log.entries)] {
            #expect(!text.contains(Self.key) && !text.contains("TEST0123") && !text.contains("Bearer"))
            #expect(!text.contains("/v1/models"), "no paths in the log")
        }
    }

    /// Removing the key while OpenRouter's key check is out cancels the test: the model
    /// list, which would carry the removed key, is never requested (review F3).
    @Test(.timeLimit(.minutes(2))) func removingTheKeyCancelsARunningTest() async {
        let (s, transport) = Self.makeHeld(.isolated())
        s.timeout = .seconds(2)
        s.saveKey(Self.key, for: "openrouter")
        s.setEnabled(true, for: "openrouter")
        let running = Task { await s.test("openrouter") }
        await transport.pending()
        s.removeKey(for: "openrouter")
        transport.release(#"{"data":{"label":"x"}}"#)
        _ = await running.value
        #expect(transport.sent == ["https://openrouter.ai/api/v1/key"])
        #expect(s.outcomes["openrouter"] == nil && !s.testing.contains("openrouter"))
    }

    /// A key the Keychain won't take isn't shown as saved, and the key saved before stays
    /// (review F4).
    @Test func aFailedKeychainWriteIsNotShownAsSaved() {
        let secrets = MemorySecrets()
        let (s, _) = Self.make(secrets: secrets)
        secrets.failWrites = true
        #expect(!s.saveKey(Self.key, for: "openai"))
        #expect(!s.hasKey("openai") && secrets.accounts.isEmpty)
        secrets.failWrites = false
        #expect(s.saveKey("sk-proj-first-key-1111", for: "anthropic"))
        secrets.failWrites = true
        #expect(!s.saveKey("sk-proj-second-key-2222", for: "anthropic"))
        #expect(s.hasKey("anthropic") && secrets.secret("ai.anthropic") == Data("sk-proj-first-key-1111".utf8))
    }

    /// Opening Settings asks the Keychain whether each key exists, without reading any key's
    /// bytes (review F4).
    @Test func openingSettingsReadsNoKey() {
        let secrets = MemorySecrets()
        secrets.setSecret(Data(Self.key.utf8), "ai.openai")
        let (s, _) = Self.make(secrets: secrets)
        #expect(s.hasKey("openai") && !s.hasKey("anthropic"))
        #expect(secrets.dataReads == 0)
    }

    /// A key pasted with a line break, a tab or a space inside it is saved without them:
    /// no listed provider's keys hold whitespace (review on PR #30).
    @Test func aPastedKeyLosesEveryInnerSpaceAndLineBreak() {
        let secrets = MemorySecrets()
        let (s, _) = Self.make(secrets: secrets)
        #expect(s.saveKey(" sk-proj-AB\nCD\tEF GH\r\n", for: "openai"))
        #expect(secrets.secret("ai.openai") == Data("sk-proj-ABCDEFGH".utf8))
        #expect(!s.saveKey(" \n\t ", for: "openai"))
    }

    /// Privacy & Data's summary, in every combination of the master switch, the four feature
    /// switches and a local server (Ollama) on or off, on the Mac and the iPad: each sentence
    /// agrees with what the gates allow. Whether the local server is reached is what Test
    /// Connection really sends, not a copy of the rule (review on PR #30, F2).
    @Test func theNetworkSummaryAgreesWithTheGates() async {
        let switches = ["network.enabled", "network.sharing", "network.sync", "network.collab", "network.ai"]
        for bits in 0..<(1 << (switches.count + 1)) {
            let prefs = Preferences.isolated()
            for (i, k) in switches.enumerated() { prefs.set(k, bits & (1 << i) != 0) }
            let share = ShareCenter(
                store: ShareStore(file: nil), log: NetworkLog(file: nil), secrets: MemorySecrets(),
                transport: NoNetwork(), prefs: prefs)
            let sync = SyncCenter(
                directory: nil, secrets: MemorySecrets(), transport: NoNetwork(), prefs: prefs,
                networkLog: NetworkLog(file: nil))
            let collab = CollabCenter(directory: nil, share: share, prefs: prefs)
            let ai = PlatformNetwork.aiNetworkOn(prefs.defaults)()
            // The local server: turned on or not, then asked whether a test reaches it.
            let recorded = RecordedTransport([])
            let on = PlatformNetwork.aiNetworkOn(prefs.defaults)
            let providers = ProviderSettings(
                prefs: prefs, keys: ProviderKeys(store: MemorySecrets()), device: .mac,
                network: { ProviderNetwork(gating: recorded, remoteAllowed: on) })
            providers.setEnabled(bits & (1 << switches.count) != 0, for: "ollama")
            await providers.test("ollama")
            let local = !recorded.requests.isEmpty
            let open = [share.networkOn, sync.networkOn, collab.networkOn, ai]
            let any = open.contains(true)
            let master = prefs.bool("network.enabled")
            let mac = NetworkActivity.summary(prefs, log: [], on: .mac)
            let label = "\(bits): \(mac)"
            #expect(mac.contains("connects to nothing") == (!any && !local), "\(label)")
            #expect(mac.contains("The network is off") == !master, "\(label)")
            #expect(mac.contains("Share links are on") == share.networkOn, "\(label)")
            // Named as on when its gate is open; named as off only when nothing is on.
            #expect(mac.contains("library sync") == (sync.networkOn || (master && !any)), "\(label)")
            #expect(mac.contains("live co-editing") == (collab.networkOn || (master && !any)), "\(label)")
            #expect(mac.contains("AI providers are on") == ai, "\(label)")
            #expect(mac.contains("Local AI servers are on") == local, "\(label)")
            // The iPad lists no local servers, so it never reaches one.
            let pad = NetworkActivity.summary(prefs, log: [], on: .iPad)
            #expect(pad.contains("connects to nothing") == !any, "\(pad)")
            #expect(pad.contains("The network is off") == !master, "\(pad)")
            #expect(!pad.contains("Local AI servers"), "\(pad)")
            let onFor = pad.components(separatedBy: "The network is on for ").dropFirst().first ?? ""
            for (name, isOpen) in zip(["share links", "library sync", "live co-editing", "AI providers"], open) {
                #expect(onFor.contains(name) == isOpen, "\(name): \(pad)")
            }
        }
    }

    /// The AI pane says what it is now, and the privacy summary says when AI requests can go.
    @Test func thePaneAndThePrivacyCardSayWhatCanLeave() {
        let ai = SettingsSchema.panes(for: .mac).first { $0.id == "ai" }
        #expect(
            ai?.subtitle
                == "Apple’s on-device model on this Mac is the default. Other providers stay off until you turn one on."
        )
        let prefs = Preferences.isolated()
        #expect(!NetworkActivity.summary(prefs, log: [], on: .mac).contains("AI providers are on"))
        Self.networkOn(prefs)
        let mac = NetworkActivity.summary(prefs, log: [], on: .mac)
        #expect(mac.contains("AI providers are on") && !mac.contains("The network is off"), "\(mac)")
        let pad = NetworkActivity.summary(prefs, log: [], on: .iPad)
        #expect(pad.contains("The network is on for AI providers,"), "\(pad)")
    }

    // MARK: R1 · keys never in the log, never in the Model field (review F5, OPN-329)

    /// A feature's request through the network service, answered with an error that echoes
    /// the key: the error has no key, and nor does the Privacy card's log (it keeps no error
    /// text, header or body at all).
    @Test func aStreamedErrorEchoingTheKeyReachesNoLog() async throws {
        FakeProviders.reset { _ in .reply(400, #"{"error":{"message":"Bad key \#(Self.key) here"}}"#) }
        let transport = ServiceProviderTransport()
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "gpt-a", enabled: true)
        let made = ProviderFactory.make(
            config, allowList: HostAllowList(), network: ProviderNetwork(gating: transport) { true }, key: { Self.key },
            lock: DocumentLock(false), policy: .consented(to: config))
        let provider = try #require(made)
        var failure: (any Error)?
        do {
            for try await _ in provider.stream(ModelRequest(system: "s", messages: [.user("Hi")])) {}
        } catch { failure = error }
        let error = try #require(failure)
        #expect(error as? ProviderError == .badRequest("Bad key [key] here"))
        for text in [error.localizedDescription, "\(error)"] {
            #expect(!text.contains(Self.key) && !text.contains("TEST0123"), "\(text)")
        }
        #expect(FakeProviders.requests.first?.url.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(transport.entries.count == 1 && transport.entries.first?.status == 400)
        try Self.expectNoKey(in: transport.entries)
    }

    /// Fake keys in each listed provider's format (OpenAI, Anthropic, DeepSeek, Kimi,
    /// OpenRouter).
    nonisolated static let fakeKeys = [
        "sk-proj-TEST" + String(repeating: "0aB", count: 50),
        "sk-ant-api03-TEST" + String(repeating: "0aB_", count: 23),
        "sk-" + String(repeating: "0f", count: 16), "sk-" + String(repeating: "0aB", count: 16),
        "sk-or-v1-" + String(repeating: "0f", count: 32), Self.key,
    ]

    /// A key pasted into a provider's Model field is refused for every provider: the model
    /// stays, preferences never hold the key, and the row says why. A model the provider
    /// didn't list is kept as typed, and the row says so.
    @Test func aKeyInTheModelFieldIsRefused() async {
        let prefs = Preferences.isolated()
        let (s, _) = Self.make(prefs)
        for c in s.configs {
            let before = c.model
            for k in Self.fakeKeys + ["  \(Self.key)\n", "Bearer \(Self.key)"] {
                #expect(!s.setModel(k, for: c.id), "\(c.id.rawValue)")
                #expect(s.config(c.id)?.model == before)
                #expect(
                    s.modelMessage(c.id)
                        == "That looks like an API key, so it wasn’t kept as the model. Paste keys in the key field.")
            }
            #expect(s.setModel("model-\(c.id.rawValue)", for: c.id) && s.modelMessage(c.id) == nil)
        }
        #expect(!s.setModel("gpt 5", for: "openai"))
        #expect(s.modelMessage("openai") == "A model’s name has no spaces, so that wasn’t kept.")
        #expect(!s.setModel(String(repeating: "m-", count: 70), for: "openai"))
        #expect(s.modelMessage("openai") == "That’s longer than a model’s name, so it wasn’t kept.")
        for (name, value) in prefs.defaults.dictionaryRepresentation() {
            let text = (value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
            for k in Self.fakeKeys { #expect(!text.contains(k), "\(name)") }
        }
        // Listed models: one not in the list is kept, and said to be.
        FakeProviders.reset { _ in .reply(200, Self.models) }
        Self.networkOn(prefs)
        s.saveKey(Self.key, for: "openai")
        s.setEnabled(true, for: "openai")
        #expect(await s.test("openai") == .works(models: ["gpt-a", "gpt-b"]))
        #expect(s.setModel("gpt-a", for: "openai") && s.modelMessage("openai") == nil)
        #expect(s.setModel("gpt-custom", for: "openai") && s.config("openai")?.model == "gpt-custom")
        #expect(s.modelMessage("openai") == "gpt-custom isn’t in the models OpenAI lists. It’s kept as typed.")
    }

    /// A key saved as a model before the field refused one is dropped from preferences the
    /// next time the settings load; the provider gets its default model back.
    @Test func aKeySavedAsAModelBeforeIsDropped() throws {
        let prefs = Preferences.isolated()
        let old = [
            ProviderConfig(id: "deepseek", preset: .deepSeek, model: Self.key, enabled: true),
            ProviderConfig(id: "openai", preset: .openAI, model: "gpt-a", enabled: true),
        ]
        prefs.setData(ProviderSettings.configsKey, try JSONEncoder().encode(old))
        let (s, _) = Self.make(prefs)
        #expect(s.config("deepseek")?.model == "deepseek-flash" && s.config("deepseek")?.enabled == true)
        #expect(s.config("openai")?.model == "gpt-a")
        let stored = try #require(prefs.data(ProviderSettings.configsKey))
        #expect(!String(decoding: stored, as: UTF8.self).contains(Self.key))
    }

    // MARK: R1 review (PR 35): F2 and F3

    /// A refused key rebuilds the Model field from the stored model (the view keys the field
    /// on `modelFieldResets`), so the typed key leaves the field; a refusal that isn't a key
    /// (a space) leaves the field as typed.
    @Test func aRefusedKeyResetsTheModelField() {
        let (s, _) = Self.make()
        #expect(s.setModel("gpt-a", for: "openai"))
        let before = s.modelFieldResets["openai", default: 0]
        #expect(!s.setModel(Self.key, for: "openai"))
        #expect(s.modelFieldResets["openai", default: 0] == before + 1)
        #expect(s.config("openai")?.model == "gpt-a", "what the rebuilt field shows")
        #expect(!s.setModel("gpt 5", for: "openai"))
        #expect(s.modelFieldResets["openai", default: 0] == before + 1)
    }

    /// An id the provider listed is accepted whatever it looks like; one with a key's shape
    /// is refused even from the list (F3). Typed, the long id is refused.
    @Test func aModelTheProviderListedIsAccepted() async {
        let digest = "ft-model-" + String(repeating: "0a1b", count: 10)
        let listing = #"{"data":[{"id":"\#(digest)"},{"id":"My tuned model"},{"id":"\#(Self.fakeKeys[2])"}]}"#
        FakeProviders.reset { _ in .reply(200, listing) }
        let prefs = Preferences.isolated()
        Self.networkOn(prefs)
        let (s, _) = Self.make(prefs)
        #expect(!s.setModel(digest, for: "openai"), "typed before any list")
        s.saveKey(Self.key, for: "openai")
        s.setEnabled(true, for: "openai")
        #expect(await s.test("openai")?.succeeded == true)
        #expect(s.setModel(digest, for: "openai") && s.modelMessage("openai") == nil)
        #expect(s.setModel("My tuned model", for: "openai") && s.config("openai")?.model == "My tuned model")
        #expect(!s.setModel(Self.fakeKeys[2], for: "openai"))
        #expect(s.config("openai")?.model == "My tuned model")
        let stored = String(decoding: prefs.data(ProviderSettings.configsKey) ?? Data(), as: UTF8.self)
        #expect(!stored.contains(Self.fakeKeys[2]) && !stored.contains(Self.key))
    }

    /// The provider's saved key is refused as its model whatever its shape, and never reaches
    /// preferences.
    @Test func theSavedKeyIsRefusedWhateverItsShape() {
        let prefs = Preferences.isolated()
        let (s, _) = Self.make(prefs)
        let plain = "plainTESTkey0123"
        #expect(s.saveKey(plain, for: "kimi"))
        #expect(!s.setModel(plain, for: "kimi") && s.modelRefused["kimi"] == .looksLikeKey)
        #expect(s.setModel(plain, for: "deepseek"), "another provider's key isn't known to this row")
        let stored = String(decoding: prefs.data(ProviderSettings.configsKey) ?? Data(), as: UTF8.self)
        #expect(stored.components(separatedBy: plain).count == 2, "only in DeepSeek's row")
    }

    /// Spaces are taken in a typed model name on a server on this Mac, not on a cloud one.
    @Test func spacesAreTakenOnlyOnLocalServers() {
        let (s, _) = Self.make()
        #expect(s.setModel("My local model", for: "lmstudio") && s.setModel("my model", for: "ollama"))
        #expect(!s.setModel("My cloud model", for: "openai"))
        #expect(!s.setModel("Bearer \(Self.key)", for: "lmstudio"))
    }

    /// A saved model dropped at load because it had a key's shape is said in its row, until
    /// a model is chosen; a saved id that only looks long (no key shape) is kept.
    @Test func aDroppedModelIsReportedInItsRow() throws {
        let prefs = Preferences.isolated()
        let digest = "ft-model-" + String(repeating: "0a1b", count: 10)
        let old = [
            ProviderConfig(id: "deepseek", preset: .deepSeek, model: Self.key, enabled: true),
            ProviderConfig(id: "openai", preset: .openAI, model: digest, enabled: true),
        ]
        prefs.setData(ProviderSettings.configsKey, try JSONEncoder().encode(old))
        let (s, _) = Self.make(prefs)
        #expect(
            s.modelMessage("deepseek")
                == "The saved model looked like an API key, so it was removed. Choose the model again.")
        #expect(s.config("openai")?.model == digest && s.modelMessage("openai") == nil)
        #expect(s.setModel("deepseek-chat", for: "deepseek") && s.modelMessage("deepseek") == nil)
    }
}
