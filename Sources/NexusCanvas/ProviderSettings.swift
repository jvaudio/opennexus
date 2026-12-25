import Foundation
import NexusAI
import NexusScene
import Observation

// Settings › AI › Providers (OPN-124): add or remove a provider's key, choose its model,
// turn it on, and test the connection. Keys live in the Keychain, one item per provider;
// everything else is in preferences. Every provider is off until the user turns it on, and
// until then nothing is sent to it, not even a test.

/// API keys for AI providers (OPN-167): one Keychain item per provider (service
/// `org.opennexus.ai`, account `ai.<id>`, `ProviderConfig.keyAccount`). Never in
/// preferences, the document, a log or an error. Tests use `MemorySecrets`.
public struct ProviderKeys: Sendable {
    public static let service = "org.opennexus.ai"
    public static let label = "OpenNexus AI provider key"
    let store: any SecretStore

    public init(
        store: any SecretStore = KeychainSecrets(
            service: ProviderKeys.service, label: ProviderKeys.label, thisDeviceOnly: true)
    ) {
        self.store = store
    }

    public func key(for config: ProviderConfig) -> String? {
        Self.read(store, config.keyAccount)
    }

    /// Whether a key is saved, without reading it.
    public func hasKey(for config: ProviderConfig) -> Bool { store.hasSecret(config.keyAccount) }

    /// Saves `key` in place of any saved one, without any space, tab or line break a paste
    /// brings, anywhere in it: no provider listed here (OpenAI, Anthropic, DeepSeek, Kimi,
    /// OpenRouter) issues keys with whitespace. An empty key saves nothing.
    /// Whether it was written: false for an empty key, or a write the Keychain refused (the
    /// saved key, if any, is then unchanged).
    @discardableResult
    public func save(_ key: String, for config: ProviderConfig) -> Bool {
        let k = Self.clean(key)
        guard !k.isEmpty else { return false }
        return store.storeSecret(Data(k.utf8), config.keyAccount)
    }

    static func clean(_ key: String) -> String { String(key.filter { !$0.isWhitespace && !$0.isNewline }) }

    public func remove(for config: ProviderConfig) { store.deleteSecret(config.keyAccount) }

    /// How a provider reads its key: from the Keychain, at each request.
    public func reader(for config: ProviderConfig) -> @Sendable () -> String? {
        let store = store
        let account = config.keyAccount
        return { Self.read(store, account) }
    }

    static func read(_ store: any SecretStore, _ account: String) -> String? {
        store.secret(account).flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// The providers Settings › AI lists, their settings, and the last test of each.
@MainActor
@Observable
public final class ProviderSettings {
    public static let shared = ProviderSettings(
        prefs: .shared, keys: ProviderKeys(),
        network: { PlatformNetwork.providerNetwork(log: ShareCenter.shared.log) })

    /// The providers' settings in preferences: on or off and the model. Never a key.
    public nonisolated static let configsKey = "ai.providerConfigs"

    /// The providers a device lists: the cloud ones everywhere; the local servers
    /// (Ollama, LM Studio) only on the Mac, where they run. A typed address
    /// (`.openAICompatible`) isn't offered yet.
    public static func presets(for device: HostDevice) -> [ProviderPreset] {
        let cloud: [ProviderPreset] = [.openAI, .anthropic, .deepSeek, .kimi, .openRouter]
        return device == .mac ? cloud + [.ollama, .lmStudio] : cloud
    }

    /// A listed preset's id, in lower case like `ProviderID.apple` ("openai", "lmstudio"): its
    /// key is the Keychain account `ai.<id>`.
    public static func id(_ preset: ProviderPreset) -> ProviderID { ProviderID(rawValue: preset.rawValue.lowercased()) }

    @ObservationIgnored public let prefs: Preferences
    @ObservationIgnored public let keys: ProviderKeys
    /// The gated way out (`PlatformNetwork.providerNetwork`), made when a test runs.
    @ObservationIgnored let network: @MainActor () -> ProviderNetwork
    /// How long Test connection waits for an answer.
    @ObservationIgnored public var timeout: Duration = .seconds(20)

    public private(set) var configs: [ProviderConfig]
    /// The last test of each provider, until its settings change.
    public private(set) var outcomes: [ProviderID: ProviderCheck.Outcome] = [:]
    /// The models each provider listed when last tested, for the model menu.
    public private(set) var models: [ProviderID: [String]] = [:]
    public private(set) var testing: Set<ProviderID> = []
    /// Providers with a key saved (the Keychain itself isn't observable).
    public private(set) var keyed: Set<ProviderID> = []
    /// Providers whose last key the Keychain refused to save.
    public private(set) var keyFailed: Set<ProviderID> = []
    /// Why the last value typed or pasted into a provider's Model field wasn't kept (OPN-329).
    public private(set) var modelRefused: [ProviderID: ModelName.Problem] = [:]
    /// Providers whose saved model was shaped like a key, so it was dropped when the
    /// settings loaded (it was saved before the Model field refused keys); their row says so.
    public private(set) var modelDropped: Set<ProviderID> = []
    /// Providers whose listing of cloud models couldn't be read when last asked, by a test or
    /// before a request (D753): their row says so.
    public private(set) var listingFailed: Set<ProviderID> = []
    /// Bumped whenever a listing was asked for (the listings themselves aren't observable): what
    /// the chooser says of a server depends on it.
    private(set) var listingReads = 0
    /// Bumped when the Model field refuses a key: the view rebuilds the field from the
    /// stored model, so the typed key isn't left in it, its undo, or its accessibility value.
    public private(set) var modelFieldResets: [ProviderID: Int] = [:]
    /// Bumped by what changes what a test would send or whether it may (the switch, the
    /// key): a test whose provider changed while it ran records nothing.
    @ObservationIgnored var generations: [ProviderID: Int] = [:]
    /// The test running for each provider, cancelled by the same changes, so a request
    /// it hasn't sent yet never goes (OpenRouter's model list after its key check).
    @ObservationIgnored var running: [ProviderID: Task<(ProviderCheck.Outcome, CloudMarks?), Never>] = [:]

    public init(
        prefs: Preferences, keys: ProviderKeys, device: HostDevice = .current,
        network: @escaping @MainActor () -> ProviderNetwork
    ) {
        self.prefs = prefs
        self.keys = keys
        self.network = network
        let configs = Self.load(prefs, device: device)
        self.configs = configs
        keyed = Set(configs.filter { $0.preset.needsKey && keys.hasKey(for: $0) }.map(\.id))
        // A key saved as a model before the Model field refused one leaves preferences now,
        // and the row says so.
        let dropped = Self.saved(prefs).filter { KeyRedaction.hasKeyShape($0.model) }.map(\.id)
        modelDropped = Set(dropped).intersection(configs.map(\.id))
        if !dropped.isEmpty { save() }
    }

    static func saved(_ prefs: Preferences) -> [ProviderConfig] {
        prefs.data(configsKey).flatMap { try? JSONDecoder().decode([ProviderConfig].self, from: $0) } ?? []
    }

    /// The saved settings over each listed preset's defaults: off, its default model. What
    /// can't be read stays off; a saved model shaped like a key is dropped. Other saved
    /// models stay: one the provider listed may be any id, and the list isn't known yet.
    static func load(_ prefs: Preferences, device: HostDevice) -> [ProviderConfig] {
        let saved = Self.saved(prefs)
        return presets(for: device).map { preset in
            let pid = Self.id(preset)
            let s = saved.first { $0.id == pid && $0.preset == preset }
            let model = s.flatMap { KeyRedaction.hasKeyShape($0.model) ? nil : $0.model }
            return ProviderConfig(id: pid, preset: preset, model: model, enabled: s?.enabled ?? false)
        }
    }

    func save() {
        prefs.setData(Self.configsKey, try? JSONEncoder().encode(configs))
    }

    public func config(_ id: ProviderID) -> ProviderConfig? { configs.first { $0.id == id } }

    /// Whether a server on this Mac (Ollama, LM Studio) is turned on: Test Connection
    /// reaches it through the network service even with the network off (D563).
    public static func localServersOn(_ prefs: Preferences, device: HostDevice) -> Bool {
        load(prefs, device: device).contains { $0.enabled && $0.locality == .loopback }
    }

    func update(_ id: ProviderID, _ change: (inout ProviderConfig) -> Void) {
        guard let i = configs.firstIndex(where: { $0.id == id }) else { return }
        change(&configs[i])
        save()
    }

    /// Forgets the last test, and drops the answer of one still running.
    func invalidate(_ id: ProviderID, models clear: Bool) {
        generations[id, default: 0] += 1
        running[id]?.cancel()
        outcomes[id] = nil
        if clear { models[id] = nil }
        forgetListing(id)
    }

    /// The provider or its model changed: its server is asked again which models run in the
    /// cloud before the next request (D753).
    func forgetListing(_ id: ProviderID) {
        prefs.cloudListings[id].forget()
        listingFailed.remove(id)
    }

    /// Provider `id`'s listing was asked for before a request, or when it was chosen; `failed`:
    /// it's still not known which of its models run in the cloud.
    func listingWasRead(_ id: ProviderID, failed: Bool) {
        if failed { listingFailed.insert(id) } else { listingFailed.remove(id) }
        listingReads += 1
    }

    /// Turns a provider on or off. Off, nothing is sent to it, and the models it listed go.
    public func setEnabled(_ on: Bool, for id: ProviderID) {
        update(id) { $0.enabled = on }
        invalidate(id, models: !on)
    }

    /// Sets a provider's model (`ModelName.problem`): a value shaped like a key, or holding
    /// the provider's saved key, is refused even if the provider listed it; a value the
    /// provider listed is otherwise taken as it is; a typed one with a long letters-and-digits
    /// run, a space (on a cloud provider) or over 128 characters is refused. A refused value
    /// never reaches preferences, the model stays as it was, and `modelMessage` says why; a
    /// refused key also resets the field (`modelFieldResets`). Whether it was kept.
    @discardableResult
    public func setModel(_ model: String, for id: ProviderID) -> Bool {
        guard let c = config(id) else { return false }
        let listed = models[id] ?? []
        let spaces = c.locality == .loopback
        var problem = ModelName.problem(model, listed: listed, spaces: spaces)
        // The saved key is read only for a value that passed the rest, to refuse the key
        // itself whatever its shape.
        if problem == nil, keyed.contains(id), let key = keys.key(for: c) {
            problem = ModelName.problem(model, listed: listed, key: key, spaces: spaces)
        }
        if let problem {
            modelRefused[id] = problem
            if problem == .looksLikeKey { modelFieldResets[id, default: 0] += 1 }
            return false
        }
        modelRefused[id] = nil
        modelDropped.remove(id)
        update(id) { $0.model = model.trimmingCharacters(in: .whitespacesAndNewlines) }
        forgetListing(id)
        return true
    }

    /// A line under a provider's Model field: why a value wasn't kept, or that the model
    /// kept isn't one the provider listed when last tested (kept as typed, never silently).
    public func modelMessage(_ id: ProviderID) -> String? {
        guard let c = config(id) else { return nil }
        if let problem = modelRefused[id] { return Self.message(problem) }
        if modelDropped.contains(id) {
            return Loc.t("The saved model looked like an API key, so it was removed. Choose the model again.")
        }
        if listingFailed.contains(id) {
            return Self.listingUnread(c.name)
        }
        if let listed = models[id], !listed.isEmpty, !c.model.isEmpty, !listed.contains(c.model) {
            return Loc.f("%@ isn’t in the models %@ lists. It’s kept as typed.", c.model, c.name)
        }
        return nil
    }

    /// Why a server on this device counts as a cloud provider when its listing couldn't be read
    /// (D753): said in its row, in the chooser (D887) and in the AI panel.
    nonisolated static func listingUnread(_ name: String) -> String {
        Loc.f(
            "OpenNexus couldn’t check which %@ models run in the cloud, so it treats them all as cloud models.", name)
    }

    static func message(_ problem: ModelName.Problem) -> String {
        switch problem {
        case .looksLikeKey:
            Loc.t("That looks like an API key, so it wasn’t kept as the model. Paste keys in the key field.")
        case .hasSpaces: Loc.t("A model’s name has no spaces, so that wasn’t kept.")
        case .tooLong: Loc.t("That’s longer than a model’s name, so it wasn’t kept.")
        }
    }

    public func hasKey(_ id: ProviderID) -> Bool { keyed.contains(id) }

    /// Saves a key to the Keychain, replacing any saved one. Only providers that take a key.
    /// A write the Keychain refuses is in `keyFailed`, and the key saved before stays.
    @discardableResult
    public func saveKey(_ key: String, for id: ProviderID) -> Bool {
        guard let c = config(id), c.preset.needsKey, !ProviderKeys.clean(key).isEmpty else { return false }
        guard keys.save(key, for: c) else {
            keyFailed.insert(id)
            return false
        }
        keyFailed.remove(id)
        keyed.insert(id)
        invalidate(id, models: true)
        return true
    }

    public func removeKey(for id: ProviderID) {
        guard let c = config(id) else { return }
        keys.remove(for: c)
        keyed.remove(id)
        keyFailed.remove(id)
        invalidate(id, models: true)
    }

    /// Test connection: the smallest request the provider answers (`ProviderCheck`), through
    /// the network service, behind the switches. Nothing is sent while the provider is off. A
    /// server on this Mac that says which of its models run in the cloud (Ollama) is then
    /// asked that too, for the guard (D742); if it can't be read, all its models count as cloud
    /// models, and its row says so (D753).
    @discardableResult
    public func test(_ id: ProviderID) async -> ProviderCheck.Outcome? {
        guard let c = config(id), !testing.contains(id) else { return nil }
        testing.insert(id)
        outcomes[id] = nil
        let generation = generations[id, default: 0]
        let net = self.network()
        let key = keys.reader(for: c)
        let limit = self.timeout
        let task = Task { () -> (ProviderCheck.Outcome, CloudMarks?) in
            let o = await ProviderCheck.run(c, allowList: HostAllowList(), network: net, key: key, timeout: limit)
            guard o.succeeded, !Task.isCancelled else { return (o, nil) }
            let marks = await ProviderCheck.cloudMarks(
                c, allowList: HostAllowList(), network: net, key: key, timeout: limit)
            return (o, marks)
        }
        running[id] = task
        let (o, marks) = await task.value
        running[id] = nil
        testing.remove(id)
        // Turned off, or its key removed or replaced, while it ran: the answer is about
        // settings that are gone, so the row stays "not tested".
        guard generations[id, default: 0] == generation else { return o }
        outcomes[id] = o
        if case .works(let m) = o { models[id] = m }
        if o.succeeded, c.preset.marksCloudModels {
            prefs.cloudListings[id].record(marks)
            listingWasRead(id, failed: marks == nil)
        }
        return o
    }

    /// The last test's result in words, if there is one.
    public func message(_ id: ProviderID) -> String? {
        guard let o = outcomes[id], let c = config(id) else { return nil }
        return Self.message(o, name: c.name)
    }

    /// What a test found, in a line: each failure says what to do about it.
    public static func message(_ o: ProviderCheck.Outcome, name: String) -> String {
        switch o {
        case .works(let models):
            models.isEmpty
                ? Loc.f("%@ answered.", name)
                : Loc.f("%@ answered and lists %@ models.", name, "\(models.count)")
        case .off: Loc.f("Turn on %@ first. Nothing was sent.", name)
        case .networkOff:
            Loc.t("Turn on Network and AI providers in Settings › Privacy & Data first. Nothing was sent.")
        case .noKey: Loc.f("Save an API key for %@ first. Nothing was sent.", name)
        case .badKey: Loc.f("%@ didn’t accept the key. Check it, then save it again.", name)
        case .hostNotAllowed(let host): Loc.f("%@ may not reach %@. Nothing was sent.", name, host)
        case .timedOut: Loc.f("%@ didn’t answer in time. Try again in a moment.", name)
        case .unreachable(let why): Loc.f("Couldn’t reach %@: %@", name, why)
        case .failed(let e): message(e, name: name)
        }
    }

    static func message(_ e: ProviderError, name: String) -> String {
        switch e {
        case .rateLimited: Loc.f("%@ is limiting requests for this key. Try again in a moment.", name)
        case .usageLimit(let m):
            m.isEmpty
                ? Loc.f("%@ says this account has reached its usage limit.", name)
                : Loc.f("%@ says this account has reached its usage limit: %@", name, m)
        case .overloaded: Loc.f("%@ is busy. Try again in a moment.", name)
        case .server(let status): Loc.f("%@ had a problem (%@). Try again in a moment.", name, "\(status)")
        case .badRequest(let m):
            m.isEmpty ? Loc.f("%@ refused the request.", name) : Loc.f("%@ refused the request: %@", name, m)
        default: Loc.f("%@: %@", name, e.errorDescription ?? "")
        }
    }
}
