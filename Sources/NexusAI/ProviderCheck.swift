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
        // The lock reads as set: a check carries no document, and nothing here streams.
        guard
            let provider = ProviderFactory.make(
                config, allowList: allowList, network: network, key: { secret }, localOnly: { nil })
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

    static func outcome(_ error: any Error, secret: String?) -> Outcome {
        switch error as? ProviderError {
        case .noKey?: .noKey
        case .badKey?: .badKey
        case .hostNotAllowed(let h)?: .hostNotAllowed(redact(h, secret))
        case .unreachable(let why)?: .unreachable(redact(why, secret))
        case let e?: .failed(e.redacting(secret))
        case nil:
            error is CancellationError ? .timedOut : .unreachable(redact(String(describing: error), secret))
        }
    }

    /// `text` without the key: every copy of it, and any word holding its first or last 8
    /// characters (a provider may echo part of a key back).
    public static func redact(_ text: String, _ secret: String?) -> String {
        let secret = (secret ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { return text }
        let out = text.replacingOccurrences(of: secret, with: "[key]")
        guard secret.count >= 12 else { return out }
        let ends = [String(secret.prefix(8)), String(secret.suffix(8))]
        return out.split(separator: " ", omittingEmptySubsequences: false)
            .map { w in ends.contains { w.contains($0) } ? "[key]" : String(w) }
            .joined(separator: " ")
    }
}

extension ProviderError {
    /// The same error with the key taken out of every text it carries.
    func redacting(_ secret: String?) -> ProviderError {
        func r(_ s: String) -> String { ProviderCheck.redact(s, secret) }
        switch self {
        case .usageLimit(let s): return .usageLimit(r(s))
        case .badRequest(let s): return .badRequest(r(s))
        case .malformedStream(let s): return .malformedStream(r(s))
        case .hostNotAllowed(let s): return .hostNotAllowed(r(s))
        case .unsupported(let s): return .unsupported(r(s))
        case .unreachable(let s): return .unreachable(r(s))
        default: return self
        }
    }
}
