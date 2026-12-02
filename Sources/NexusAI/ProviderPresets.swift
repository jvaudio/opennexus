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

    public var forcing: Forcing {
        switch self {
        case .openAI, .kimi, .openRouter, .anthropic: .named
        case .deepSeek: .auto
        case .ollama, .lmStudio, .openAICompatible: .omit
        }
    }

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

    public var url: URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed)
    }

    public var locality: ProviderLocality {
        url.map { HostAllowList.isLoopback($0) ? .loopback : .remote } ?? .remote
    }
}

/// Makes the provider a configuration describes: always a `GuardedProvider`, so every
/// request to it, from a feature or from the agent, is checked against the document's lock
/// and masked. The adapters themselves aren't reachable outside NexusAI.
public enum ProviderFactory {
    /// Nil while the configuration is off: cloud and local providers are opt-in.
    /// `key` reads the Keychain at request time, so the key is never kept in memory longer.
    /// `localOnly` reads the document's lock at request time; nil (unreadable) counts as
    /// locked. `masking` is Settings › Privacy & Data › Data masking.
    /// `network` is the switches' transport (`PlatformNetwork.providerNetwork` in the app):
    /// nothing else can be passed.
    public static func make(
        _ config: ProviderConfig, allowList: HostAllowList, network: ProviderNetwork,
        key: @escaping @Sendable () -> String?, localOnly: @escaping @Sendable () -> Bool?,
        masking: Masker.Options = Masker.Options()
    ) -> GuardedProvider? {
        guard config.enabled else { return nil }
        let transport = network.transport
        let adapter: any ModelProvider =
            switch config.preset.api {
            case .chatCompletions:
                OpenAICompatibleProvider(config, allowList: allowList, transport: transport, key: key)
            case .messages: AnthropicProvider(config, allowList: allowList, transport: transport, key: key)
            }
        return GuardedProvider(adapter, localOnly: localOnly, masking: masking)
    }

    /// Any other provider (one made outside NexusAI, such as a sign-in provider), behind the
    /// same lock and masking: the only form `AIRouter` takes. A guarded provider comes back as
    /// it is, never wrapped twice.
    public static func guarded(
        _ provider: any ModelProvider, localOnly: @escaping @Sendable () -> Bool?,
        masking: Masker.Options = Masker.Options()
    ) -> GuardedProvider {
        if let g = provider as? GuardedProvider { return g }
        return GuardedProvider(provider, localOnly: localOnly, masking: masking)
    }
}

/// An adapter that can list its server's models.
protocol ModelLister: Sendable {
    func listModels() async throws -> [String]
    /// Fails as the provider would for a key it doesn't take, where listing models doesn't
    /// show that (`ProviderPreset.keyCheckPath`).
    func verifyKey() async throws
}

extension ModelLister {
    func verifyKey() async throws {}
}

// MARK: Shared HTTP plumbing

enum ProviderHTTP {
    /// The request after the checks every provider makes: the URL is allowed, a key is there
    /// when the provider needs one, a model is chosen.
    static func checked(
        _ config: ProviderConfig, path: String, allowList: HostAllowList, key: String?
    ) throws -> (url: URL, host: String) {
        guard let base = config.url, let url = URL(string: base.absoluteString + path),
            let host = HostAllowList.host(url)
        else { throw ProviderError.badRequest("the provider’s address isn’t valid") }
        guard allowList.permits(url, for: config) else {
            throw ProviderError.hostNotAllowed(host)
        }
        if config.preset.needsKey, (key ?? "").isEmpty { throw ProviderError.noKey }
        return (url, host)
    }

    static func json(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    static func object(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    /// A provider's message, short and on one line, for a toast.
    static func short(_ s: String) -> String {
        let line = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > 160 ? String(line.prefix(160)) + "…" : line
    }

    static func retryAfter(_ headers: [String: String]) -> Int? {
        headers["retry-after"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// The server-sent events of a 2xx response. Any other status fails with what `failure`
    /// makes of its body (read up to 64 KB, never logged).
    /// The most an answer may be, in bytes (a stream, or a model list).
    static let maxResponseBytes = 16 << 20

    static func events(
        _ transport: any ProviderTransport, _ request: ProviderHTTPRequest, limit: Int = maxResponseBytes,
        failure: @escaping @Sendable (Int, [String: String], Data) -> ProviderError
    ) -> AsyncThrowingStream<SSEEvent, any Error> {
        AsyncThrowingStream { c in
            let task = Task {
                var parser = SSEParser()
                var status = 0
                var headers: [String: String] = [:]
                var errorBody = Data()
                var total = 0
                do {
                    for try await part in transport.send(request) {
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
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    /// A whole response (model lists).
    static func data(
        _ transport: any ProviderTransport, _ request: ProviderHTTPRequest, limit: Int = maxResponseBytes
    ) async throws -> (status: Int, headers: [String: String], body: Data) {
        var status = 0
        var headers: [String: String] = [:]
        var body = Data()
        for try await part in transport.send(request) {
            switch part {
            case .head(let s, let h):
                status = s
                headers = h
            case .bytes(let d):
                guard body.count + d.count <= limit else { throw ProviderError.answerTooLarge }
                body.append(d)
            }
        }
        return (status, headers, body)
    }
}
