import Foundation

/// A person's consent to send AI requests to one provider off this device (OPN-125, routing
/// R3): the version of the consent text they agreed to, and the host the requests go to. Kept
/// in preferences, one per provider, under `ai.consent.<id>`; never in the document.
///
/// Asked once per provider, and again when the consent text changes (`textVersion`) or the
/// provider's host does: a consent covers only the text and the host it was given for. A
/// server on this device needs none: that follows from the destination's address
/// (`GuardedProvider.locality`), not from the provider's name. A model that server marks as a
/// cloud model needs one (D742), given for the server's own host (`localhost`), the only one
/// OpenNexus reaches.
///
/// The guard reads it at each request (`ProviderPolicy.consent`) and refuses with
/// `ProviderError.noConsent` before anything is masked or sent. Only the consent sheet records
/// one (`CanvasController.agreeToSend`), through `ProviderSettings.recordConsent`.
public struct ProviderConsent: Codable, Equatable, Sendable {
    /// The consent text's version the person agreed to.
    public var version: Int
    /// The host the requests go to, as it was when they agreed (lower case).
    public var host: String

    public init(version: Int, host: String) {
        self.version = version
        self.host = host.lowercased()
    }

    /// The version of the consent sheet's text now (`AIConsentText`, D739). Changing the text
    /// means raising this, so everyone is asked again. Version 2 also names to-do states and the
    /// chat's earlier messages (D887), and text pasted with a question (D905); agreeing to version 1 doesn't cover them.
    public static let textVersion = 2

    /// Where preferences keep provider `id`'s consent.
    public static func key(_ id: ProviderID) -> String { "ai.consent.\(id.rawValue)" }

    /// Whether this consent covers a request to `host` under consent text `version`: the same
    /// version, and the same host in any letter case. No host covers nothing.
    public func covers(host: String?, version: Int) -> Bool {
        guard let host, !host.isEmpty else { return false }
        return self.version == version && self.host.lowercased() == host.lowercased()
    }

    /// Provider `id`'s consent as kept in `defaults`, read at each call, from any thread: nil
    /// when none is kept or it can't be read.
    public static func reader(_ id: ProviderID, defaults: UserDefaults) -> @Sendable () -> ProviderConsent? {
        nonisolated(unsafe) let d = defaults
        let name = Self.key(id)
        return { d.data(forKey: name).flatMap { try? JSONDecoder().decode(ProviderConsent.self, from: $0) } }
    }
}
