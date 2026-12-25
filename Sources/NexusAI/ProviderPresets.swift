import Foundation
import NexusCore

// The providers OpenNexus knows (OPN-160), checked against each provider's documentation on
// Dec 1, 2026 (sources in docs/plans/0.6-providers-core.md). Settings › AI (OPN-123) lists
// them; anything else that speaks OpenAI's Chat Completions is `.openAICompatible`.

public enum ProviderPreset: String, Codable, Sendable, CaseIterable {
    case openAI, deepSeek, kimi, openRouter, ollama, lmStudio, openAICompatible, anthropic

    public enum API: Sendable {
        /// `POST {base}/chat/completions`, server-sent events ending in `data: [DONE]`.
        case chatCompletions
        /// Anthropic's Messages API, `POST {base}/v1/messages`.
        case messages
    }

    /// How a request can make the model call one tool (a feature's structured answer).
    public enum Forcing: Sendable {
        /// `tool_choice: {"type": "function", "function": {"name": …}}`.
        case named
        /// Only `tool_choice: "auto"`: DeepSeek refuses a named or required choice in
        /// thinking mode (400), so the prompt asks for the call instead.
        case auto
        /// No `tool_choice` at all (Ollama ignores it; other local servers vary).
        case omit
    }

    public var api: API { self == .anthropic ? .messages : .chatCompletions }

    public var name: String {
        switch self {
        case .openAI: "OpenAI"
        case .deepSeek: "DeepSeek"
        case .kimi: "Kimi"
        case .openRouter: "OpenRouter"
        case .ollama: "Ollama"
        case .lmStudio: "LM Studio"
        case .openAICompatible: "OpenAI-compatible server"
        case .anthropic: "Anthropic"
        }
    }

    /// Where requests go unless the user changes it.
    public var baseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .deepSeek: "https://api.deepseek.com"
        case .kimi: "https://api.moonshot.ai/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .ollama: "http://localhost:11434/v1"
        case .lmStudio: "http://localhost:1234/v1"
        case .openAICompatible: ""
        case .anthropic: "https://api.anthropic.com"
        }
    }

    /// The host the provider may reach without the user allowing it: its own documented
    /// one. Loopback is always allowed; anything a user types must be allowed by them.
    public var builtInHosts: Set<String> {
        guard let url = URL(string: baseURL), let h = HostAllowList.host(url), !HostAllowList.isLoopback(url)
        else { return [] }
        return [h]
    }

    /// Local servers take any key, or none.
    public var needsKey: Bool { ![.ollama, .lmStudio, .openAICompatible].contains(self) }

    /// A model the provider documents, used until the user picks another from its list
    /// (`listModels`). Empty where the list changes too often to name one.
    public var defaultModel: String {
        switch self {
        case .deepSeek: "deepseek-flash"
        case .kimi: "kimi-k3"
        default: ""
        }
    }

    /// Where a request checks the key when the model list doesn't need one: OpenRouter
    /// lists its models to anyone, so Test connection asks `GET {base}/key` first (401 for a
    /// key it doesn't take). Checked Dec 2, 2026:
    /// https://openrouter.ai/docs/api/api-reference/api-keys/get-current-key
    public var keyCheckPath: String? { self == .openRouter ? "/key" : nil }

    /// Whether the server's own listing marks the models it runs in the cloud (D742): Ollama's
    /// `GET /api/tags` documents `remote_model` and `remote_host`. LM Studio's listings
    /// document no such mark. Checked Dec 23, 2026: https://docs.ollama.com/api/tags and
    /// https://lmstudio.ai/docs/developer/rest/list
    package var marksCloudModels: Bool { self == .ollama }

    public var forcing: Forcing {
        switch self {
        case .openAI, .kimi, .openRouter, .anthropic: .named
        case .deepSeek: .auto
        case .ollama, .lmStudio, .openAICompatible: .omit
        }
    }

    /// Where a Chat Completions request puts its cap on the answer's tokens (OPN-318): OpenAI
    /// documents `max_completion_tokens` (its reasoning models refuse `max_tokens`); DeepSeek,
    /// Kimi, OpenRouter, Ollama and LM Studio document `max_tokens`.
    public var tokenLimitField: String { self == .openAI ? "max_completion_tokens" : "max_tokens" }

    /// The stream's last chunk carries token counts (`stream_options.include_usage`).
    public var streamsUsage: Bool { [.openAI, .deepSeek, .kimi, .openRouter, .ollama].contains(self) }

    /// What the provider's models can generally do; a model without tools still works,
    /// through the JSON fallback.
    public var capabilities: AICapabilities {
        switch self {
        case .ollama, .lmStudio, .openAICompatible:
            AICapabilities(streaming: true, tools: true, images: false, structuredOutput: true, contextTokens: 8192)
        default:
            AICapabilities(streaming: true, tools: true, images: true, structuredOutput: true, contextTokens: 128_000)
        }
    }
}

/// One provider as the user set it up. Stored by Settings › AI; the key is never here: it's
/// in the Keychain under `keyAccount`.
public struct ProviderConfig: Codable, Equatable, Sendable, Identifiable {
    public var id: ProviderID
    public var preset: ProviderPreset
    public var name: String
    public var baseURL: String
    public var model: String
    /// Off until the user turns it on.
    public var enabled = false

    public init(
        id: ProviderID, preset: ProviderPreset, name: String? = nil, baseURL: String? = nil, model: String? = nil,
        enabled: Bool = false
    ) {
        self.id = id
        self.preset = preset
        self.name = name ?? preset.name
        self.baseURL = baseURL ?? preset.baseURL
        self.model = model ?? preset.defaultModel
        self.enabled = enabled
    }

    /// The Keychain account for this provider's API key.
    public var keyAccount: String { "ai.\(id.rawValue)" }

    /// The base address requests are built on (`ProviderAddress.base`): scheme and host in
    /// lower case, no trailing slash. Nil when it is empty, or refused because it holds
    /// credentials, a query or fragment, a dot segment, or anything that could send a request
    /// to another host than the one it shows (OPN-318). A provider without one sends nothing.
    public var url: URL? { ProviderAddress.base(baseURL) }

    /// Where the address is, whatever the model: a server on this Mac may still run a model in
    /// the cloud (`GuardedProvider.locality` decides for a request).
    public var locality: ProviderLocality {
        url.map { HostAllowList.isLoopback($0) ? .loopback : .remote } ?? .remote
    }

    /// The host requests go to (lower case), or nil when the address isn't valid: what a
    /// consent is given for (`ProviderConsent`).
    public var host: String? { url.flatMap(HostAllowList.host) }
}

/// What a provider's Model field takes (OPN-329): a model's id, never a key. A key pasted
/// there would be kept in preferences in the clear and sent as the model. Every key the
/// listed providers issue starts `sk-`; no model id does.
/// - Always refused, even when the provider lists it: a value shaped like a key
///   (`KeyRedaction.hasKeyShape`: `sk-…`, `Bearer …`), one holding the provider's saved
///   key, and a line break.
/// - Accepted as listed: anything else the provider's own model list holds (it came from
///   the provider, so it can't be the user's key unless it has the shapes above).
/// - Refused when typed: a run of 32 or more letters and digits (`looksLikeKey`), a
///   space (except on a server on this Mac, where users name their own models and nothing
///   typed leaves the Mac), and anything longer than 128 characters.
public enum ModelName {
    public enum Problem: Equatable, Sendable {
        case looksLikeKey, hasSpaces, tooLong
    }

    public static let maxLength = 128

    /// Why `model` can't be a model's id, or nil when it can (an empty value is "none
    /// chosen"). `listed` is what the provider listed; `key` its saved key, if read;
    /// `spaces` whether a typed value may hold spaces (servers on this Mac).
    public static func problem(
        _ model: String, listed: [String] = [], key: String? = nil, spaces: Bool = false
    ) -> Problem? {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return nil }
        if KeyRedaction.hasKeyShape(m) { return .looksLikeKey }
        let k = (key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !k.isEmpty, m.range(of: k, options: .caseInsensitive) != nil { return .looksLikeKey }
        if m.contains(where: \.isNewline) { return .hasSpaces }
        if listed.contains(m) { return nil }
        if KeyRedaction.looksLikeKey(m) { return .looksLikeKey }
        if !spaces, m.contains(where: \.isWhitespace) { return .hasSpaces }
        if m.count > maxLength { return .tooLong }
        return nil
    }
}

/// Makes the provider a configuration describes: always a `GuardedProvider`, made for one
/// document (behind its lock) and masked, so every request to it, from a feature or from the
/// agent, is checked against that document's lock and the settings `policy` reads. The
/// adapters themselves aren't reachable outside NexusAI, and neither is this factory outside
/// the package: features get their provider from the document's router (`AIRouter.choose`),
/// which passes its own lock, and Test Connection (`ProviderCheck`) passes
/// `DocumentLock.noDocument`.
package enum ProviderFactory {
    /// Nil while the configuration is off: cloud and local providers are opt-in.
    /// `key` reads the Keychain at request time, so the key is never kept in memory longer.
    /// `lock` is the lock of the document the provider serves, read at each request; nil
    /// (unreadable) counts as locked. `policy` reads, at each request, whether the provider
    /// is still on, the person's consent and Settings › Privacy & Data › Data masking: there
    /// is no default, so no caller gets masking other than what Settings says (Settings has
    /// names off; `Masker.Options()` has them on). `network` is the switches' transport
    /// (`PlatformNetwork.providerNetwork` in the app): nothing else can be passed, and the
    /// guard reads the same switches before it masks anything.
    package static func make(
        _ config: ProviderConfig, allowList: HostAllowList, network: ProviderNetwork,
        key: @escaping @Sendable () -> String?, lock: DocumentLock, policy: ProviderPolicy
    ) -> GuardedProvider? {
        guard config.enabled else { return nil }
        let transport = network.transport
        let adapter: any ModelProvider =
            switch config.preset.api {
            case .chatCompletions:
                OpenAICompatibleProvider(config, allowList: allowList, transport: transport, key: key)
            case .messages: AnthropicProvider(config, allowList: allowList, transport: transport, key: key)
            }
        return GuardedProvider(
            adapter, host: config.host, fromPreset: true, model: config.model, preset: config.preset, lock: lock,
            remoteAllowed: network.remoteAllowed, policy: policy)
    }
}

/// An adapter that can list its server's models.
protocol ModelLister: Sendable {
    func listModels() async throws -> [String]
    /// Fails as the provider would for a key it doesn't take, where listing models doesn't
    /// show that (`ProviderPreset.keyCheckPath`).
    func verifyKey() async throws
    /// The models the server's listing marks as cloud models (D742); nil where it documents
    /// no mark.
    func cloudMarks() async throws -> CloudMarks?
}

extension ModelLister {
    func verifyKey() async throws {}
    func cloudMarks() async throws -> CloudMarks? { nil }
}

/// A provider the factory doesn't make, which a document's router may adopt
/// (`AIRouter.choose(external:network:policy:)`, D743). It states its own host, so no caller
/// can name another for consent, and takes its way out from the router. Internal: only
/// NexusAI's own types can meet it.
protocol AdoptableProvider: ModelProvider {
    /// The host every request goes to: what consent has to name, and the only host the
    /// router lets it reach (`PinnedTransport`).
    var destinationHost: String { get }
    /// This provider with `transport` as its only way to the network, in place of any it had.
    func sending(through transport: any ProviderTransport) -> any AdoptableProvider
}

// MARK: Shared HTTP plumbing

enum ProviderHTTP {
    /// The request after the checks every provider makes: the URL is allowed, a key is there
    /// when the provider needs one, a model is chosen.
    /// The address is the configuration's base with `path` and `query` built on it
    /// (`ProviderAddress.join`), never joined as text: its host is the configuration's host.
    static func checked(
        _ config: ProviderConfig, path: String, query: [(String, String)] = [], allowList: HostAllowList,
        key: String?
    ) throws -> (url: URL, host: String) {
        guard let base = config.url, let url = try? ProviderAddress.join(base, path: path, query: query),
            let host = HostAllowList.host(url), host == config.host
        else { throw ProviderError.badRequest("the provider’s address isn’t valid") }
        guard allowList.permits(url, for: config) else {
            throw ProviderError.hostNotAllowed(host)
        }
        // A key saved as the model (by code that skipped Settings' check) is never sent
        // (OPN-329). The error doesn't repeat the value.
        if KeyRedaction.hasKeyShape(config.model) {
            throw ProviderError.badRequest("the model’s name looks like an API key. Choose a model in Settings › AI")
        }
        // Nor a model that holds the key this request is about to send, in any letter case,
        // where no word boundary comes before it (`gpt-4sk-proj-…`), which the shape misses
        // (review of R1, D1). The error doesn't repeat either value.
        let secret = (key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty, config.model.range(of: secret, options: .caseInsensitive) != nil {
            throw ProviderError.badRequest("the model’s name holds the API key. Choose a model in Settings › AI")
        }
        if config.preset.needsKey, (key ?? "").isEmpty { throw ProviderError.noKey }
        return (url, host)
    }

    /// What `body` returns, or its error without the key `secret` that its requests sent
    /// (review F5): the adapters' plain requests go through here, their streams through
    /// `ProviderError.redacted`.
    static func redacting<T>(_ secret: String?, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            throw ProviderError.redacted(error, secret)
        }
    }

    static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// A provider's message, short and on one line, for a toast or a chat. It may repeat the prompt, and
    /// a chat is sent on as its earlier messages, masked then: so it isn't cut through an address or
    /// another thing masking finds, of which a piece would no longer be found (`Masker.cut`). Patterns
    /// of the person's own aren't known here.
    static func short(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        // A repeated prompt can be long; what's far past the cut can't be cut by it.
        return line.count > 160
            ? Masker.cut(String(line.prefix(4000)), to: 160, options: Masker.Options()) + "…" : line
    }

    static func retryAfter(_ headers: [String: String]) -> Int? {
        headers["retry-after"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The server-sent events of a 2xx response. Any other status fails with what `failure`
    /// makes of its body (read up to 64 KB, never logged). A response that stalls, or runs
    /// too long, fails with `.timedOut` (`timeouts`).
    /// The most an answer may be, in bytes (a stream, or a model list).
    static let maxResponseBytes = 16 << 20

    static func events(
        _ transport: any ProviderTransport, _ request: ProviderHTTPRequest, limit: Int = maxResponseBytes,
        timeouts: ProviderTimeouts = .standard,
        failure: @escaping @Sendable (Int, [String: String], Data) -> ProviderError
    ) -> AsyncThrowingStream<SSEEvent, any Error> {
        AsyncThrowingStream { c in
            let task = Task {
                do {
                    try await bounded(timeouts) { alive in
                        var parser = SSEParser()
                        var status = 0
                        var headers: [String: String] = [:]
                        var errorBody = Data()
                        var total = 0
                        for try await part in transport.send(request) {
                            alive()
                            switch part {
                            case .head(let s, let h):
                                status = s
                                headers = h
                            case .bytes(let d):
                                total += d.count
                                guard total <= limit else { throw ProviderError.answerTooLarge }
                                if (200..<300).contains(status) {
                                    for e in try parser.feed(d) { c.yield(e) }
                                } else if errorBody.count < 65_536 {
                                    errorBody.append(d)
                                }
                            }
                        }
                        guard status != 0 else { throw ProviderError.malformedStream("no response") }
                        guard (200..<300).contains(status) else { throw failure(status, headers, errorBody) }
                    }
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    /// A whole response (model lists), within the same time limits as a stream.
    static func data(
        _ transport: any ProviderTransport, _ request: ProviderHTTPRequest, limit: Int = maxResponseBytes,
        timeouts: ProviderTimeouts = .standard
    ) async throws -> (status: Int, headers: [String: String], body: Data) {
        let whole = try await bounded(timeouts) { alive -> Whole in
            var whole = Whole()
            for try await part in transport.send(request) {
                alive()
                switch part {
                case .head(let s, let h):
                    whole.status = s
                    whole.headers = h
                case .bytes(let d):
                    guard whole.body.count + d.count <= limit else { throw ProviderError.answerTooLarge }
                    whole.body.append(d)
                }
            }
            return whole
        }
        return (whole.status, whole.headers, whole.body)
    }

    struct Whole: Sendable {
        var status = 0
        var headers: [String: String] = [:]
        var body = Data()
    }

    /// Runs `work`, which calls `alive()` as each piece of the response arrives, and fails it
    /// with `.timedOut` once nothing has arrived for `timeouts.idle` or it has run for
    /// `timeouts.total`. The quiet is checked in quarters of `idle`, so a stall ends between
    /// `idle` and 1¼ × `idle` after the last piece. Cancelling the caller cancels `work`.
    static func bounded<T: Sendable>(
        _ timeouts: ProviderTimeouts,
        _ work: @escaping @Sendable (_ alive: @escaping @Sendable () -> Void) async throws -> T
    ) async throws -> T {
        let pulse = Pulse()
        return try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await work { pulse.beat() } }
            group.addTask {
                var quiet = 0
                while quiet < 4 {
                    try await timeouts.sleep(timeouts.idle / 4)
                    quiet = pulse.take() ? 0 : quiet + 1
                }
                throw ProviderError.timedOut
            }
            group.addTask {
                try await timeouts.sleep(timeouts.total)
                throw ProviderError.timedOut
            }
            defer { group.cancelAll() }
            // The first to end decides: the answer, its error, or a time limit.
            guard let first = try await group.next(), let value = first else { throw ProviderError.timedOut }
            return value
        }
    }

    /// Whether anything arrived since the watchdog last looked.
    final class Pulse: @unchecked Sendable {
        private let lock = NSLock()
        private var beaten = false
        func beat() { lock.withLock { beaten = true } }
        /// Whether it beat since the last call, and resets it.
        func take() -> Bool {
            lock.withLock {
                defer { beaten = false }
                return beaten
            }
        }
    }
}

/// How long a provider request may take (OPN-318): it fails with `ProviderError.timedOut`
/// when nothing arrives for `idle` (before the response starts, or between two pieces of
/// it), or when the whole answer takes longer than `total`. The standard limits are the
/// network service's own (60 s, 10 minutes), held here too so that every way out (the
/// network service, the iPad's adapter, anything later) ends a stalled answer with a clear
/// error instead of waiting.
struct ProviderTimeouts: Sendable {
    var idle: Duration
    var total: Duration
    /// How the time limits wait: `Task.sleep`, or a test's signal.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    static let standard = ProviderTimeouts(idle: .seconds(60), total: .seconds(600))
}
