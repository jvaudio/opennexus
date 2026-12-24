import Foundation
import NexusCore

/// Settings › AI's Test connection (OPN-169): the smallest request that shows a provider
/// answers and takes its key. It asks for the provider's model list (OpenRouter lists its
/// models to anyone, so its key is checked first with `GET /key`): the key goes only to the
/// provider's own host, and no document text is sent. Nothing at all is sent for a provider
/// that's off, or for one off this Mac while the network or its AI switch is off. What it
/// reports never holds the key.
public enum ProviderCheck {
    public enum Outcome: Equatable, Sendable {
        /// The provider answered and took the key; the models it lists (may be empty).
        case works(models: [String])
        /// The provider is off in Settings › AI: nothing was sent.
        case off
        /// The network, or its AI switch, is off (D550): nothing was sent.
        case networkOff
        /// No key is saved for a provider that needs one: nothing was sent.
        case noKey
        /// The provider refused the key (401, 403).
        case badKey
        /// The address isn't one this provider may reach (D554): nothing was sent.
        case hostNotAllowed(String)
        /// No answer within the check's time limit.
        case timedOut
        /// No answer at all (offline, the server isn't running, TLS failed): why.
        case unreachable(String)
        /// The provider answered with an error: rate or usage limit, a refusal with its
        /// message, a server error.
        case failed(ProviderError)

        public var succeeded: Bool {
            if case .works = self { return true }
            return false
        }
    }

    /// Checks `config` through the gated `network`. `key` is read once, when the check
    /// starts.
    public static func run(
        _ config: ProviderConfig, allowList: HostAllowList, network: ProviderNetwork,
        key: @escaping @Sendable () -> String?, timeout: Duration = .seconds(20)
    ) async -> Outcome {
        guard config.enabled else { return .off }
        // The gate would refuse it anyway; asking first says why, and sends nothing.
        if config.locality.leavesDevice, !network.remoteAllowed() { return .networkOff }
        // The key is read once: what is sent (by `verifyKey` and `listModels` alike) is what
        // is taken out of the outcome, even if the Keychain changes while the check runs.
        let secret = key()
        // A check carries no document, and nothing here streams: its lock is one that reads
        // as locked and can't be opened, and its policy refuses any request.
        guard
            let provider = ProviderFactory.make(
                config, allowList: allowList, network: network, key: { secret }, lock: .noDocument,
                policy: .noRequests)
        else { return .off }
        return await withTaskGroup(of: Outcome?.self) { group in
            group.addTask {
                do {
                    try await provider.verifyKey()
                    // Turned off or its key changed meanwhile (the caller cancels): the
                    // second request would carry a key that's gone.
                    try Task.checkCancellation()
                    return .works(models: try await provider.listModels())
                } catch {
                    return ProviderCheck.outcome(error, secret: secret)
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .timedOut
        }
    }

    /// The models `config`'s server marks as cloud models in its own listing (D742), for a server
    /// on this device that documents such a mark (Ollama); nil otherwise, and when the listing
    /// can't be read. Asked after a check that worked, of the same server, with no document
    /// content. `key` is read once.
    package static func cloudMarks(
        _ config: ProviderConfig, allowList: HostAllowList, network: ProviderNetwork,
        key: @escaping @Sendable () -> String?, timeout: Duration = .seconds(20)
    ) async -> CloudMarks? {
        guard config.enabled, config.preset.marksCloudModels, config.locality == .loopback else { return nil }
        let secret = key()
        guard
            let provider = ProviderFactory.make(
                config, allowList: allowList, network: network, key: { secret }, lock: .noDocument,
                policy: .noRequests)
        else { return nil }
        return await withTaskGroup(of: CloudMarks?.self) { group in
            group.addTask { try? await provider.cloudMarks() }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    static func outcome(_ error: any Error, secret: String?) -> Outcome {
        switch error as? ProviderError {
        case .noKey?: .noKey
        case .badKey?: .badKey
        case .hostNotAllowed(let h)?: .hostNotAllowed(redact(h, secret))
        case .unreachable(let why)?: .unreachable(redact(why, secret))
        case .timedOut?: .timedOut
        case let e?: .failed(e.redacting(secret))
        case nil:
            error is CancellationError ? .timedOut : .unreachable(redact(String(describing: error), secret))
        }
    }

    /// `text` without the key (`KeyRedaction.redact`, the one implementation the adapters
    /// use too).
    public static func redact(_ text: String, _ secret: String?) -> String { KeyRedaction.redact(text, secret) }
}
