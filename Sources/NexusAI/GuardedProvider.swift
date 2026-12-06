import Foundation
import NexusCore

/// What a guarded provider reads from settings at each request (OPN-125, routing R3): whether
/// the provider is still on, the person's consent for it, and Data masking. None is fixed
/// when the provider is made, so turning the provider off, a consent withdrawn or a masking
/// option changed takes effect at the next request, with nothing rebuilt. Each read is a
/// closure any thread may call, on the task that starts the request.
///
/// Made only inside the package: in the app from preferences (`ProviderPolicy.settings`, in
/// NexusCanvas), the same keys Settings › AI and Settings › Privacy & Data write. No code
/// outside the package can hand a guard a consent the person didn't give, or masking other
/// than Settings'.
public struct ProviderPolicy: Sendable {
    /// Whether the provider is on in Settings › AI.
    package let isOn: @Sendable () -> Bool
    /// The person's consent for this provider, if any.
    package let consent: @Sendable () -> ProviderConsent?
    /// Settings › Privacy & Data › Data masking.
    package let masking: @Sendable () -> Masker.Options
    /// The consent text's version a request needs (`ProviderConsent.textVersion`).
    package let consentVersion: Int

    package init(
        isOn: @escaping @Sendable () -> Bool, consent: @escaping @Sendable () -> ProviderConsent?,
        masking: @escaping @Sendable () -> Masker.Options, consentVersion: Int = ProviderConsent.textVersion
    ) {
        self.isOn = isOn
        self.consent = consent
        self.masking = masking
        self.consentVersion = consentVersion
    }

    /// For a provider that never streams (Test connection lists models and checks the key):
    /// off, with no consent, so any request it were asked for would be refused.
    package static let noRequests = ProviderPolicy(isOn: { false }, consent: { nil }, masking: { Masker.Options() })
}

/// The one place every request to a provider other than Apple's passes (OPN-120, OPN-126,
/// OPN-125): `ProviderFactory` hands out nothing else, so the features, the agent and
/// anything later get the same rules. Each is made for one document, behind that document's
/// lock (OPN-315), and serves no other (`AIRouter`).
///
/// Each request is checked first, in this order, each check reading its setting now, and is
/// refused before anything is masked or sent if one fails (`admit`):
/// 1. the provider is still on in Settings › AI (`ProviderError.providerOff`);
/// 2. off this device only: the network and its AI switch are on (`ProviderError.networkOff`),
///    the document's lock reads unlocked, unreadable counting as locked
///    (`ProviderError.localOnly`), and the person's consent covers this host under today's
///    consent text (`ProviderError.noConsent`).
///
/// Then, off this device, every text the request carries (the system prompt, each turn,
/// tool-call arguments, tool results) is masked with one `MaskSession`, using the masking
/// options as Settings has them now; the stream opens with `ModelEvent.masked(n)`, the
/// number of items masked; and every event that comes back is restored (text as it
/// streams, tool-call arguments string by string, and a reply asked for as JSON whole at the
/// end, string by string: `ModelRequest.expectsJSON`). A refused request reaches neither the
/// transport nor the network log.
///
/// Where a request goes is a property of its address, not of the provider's name, what it
/// says of itself or what a caller says of it (`locality`): a server on this device's loopback
/// (Ollama, LM Studio), made by the factory from its preset, is
/// neither locked out, asked for consent, nor masked, because nothing leaves the device; the
/// same preset at any other address is treated like any provider off the device.
public struct GuardedProvider: ModelProvider {
    let inner: any ModelProvider
    /// The host requests go to: for a provider the factory made, its configuration's address;
    /// for one adopted from outside, what the caller said (used only to match consent). Nil
    /// for a model in this process, or an address not known.
    let host: String?
    /// The factory made it from a preset (`ProviderFactory.make`), so `host` and the address
    /// the adapter sends to come from the same configuration: only then can a loopback host
    /// make it local.
    let fromPreset: Bool
    /// The lock of the one document this provider serves.
    let lock: DocumentLock
    /// The network's switches (D550), as the gate reads them.
    let remoteAllowed: @Sendable () -> Bool
    let policy: ProviderPolicy

    init(
        _ inner: any ModelProvider, host: String?, fromPreset: Bool, lock: DocumentLock,
        remoteAllowed: @escaping @Sendable () -> Bool, policy: ProviderPolicy
    ) {
        self.inner = inner
        self.host = host.map { $0.lowercased() }
        self.fromPreset = fromPreset
        self.lock = lock
        self.remoteAllowed = remoteAllowed
        self.policy = policy
    }

    public var id: ProviderID { inner.id }
    public var name: String { inner.name }
    public var capabilities: AICapabilities { inner.capabilities }
    public var availability: AIAvailability { inner.availability }

    /// Where requests go. Apple's model, which runs in this process, is on the device: decided
    /// by its type (`AppleEngine` is final, so nothing outside NexusAI can be one). A provider
    /// the factory made from a preset is on this device when its configuration's address is
    /// loopback (`localhost`, `127.0.0.1`, `::1`). Everything else is off the device: nothing a
    /// caller passes and nothing a provider says of itself makes it local (review of PR 48,
    /// and its security review's F1).
    public var locality: ProviderLocality {
        if inner is AppleEngine { return .onDevice }
        if fromPreset, let host, HostAllowList.loopbackHosts.contains(host) { return .loopback }
        return .remote
    }

    /// Whether the provider is still on in Settings › AI, read now.
    public var isOn: Bool { locality == .onDevice || policy.isOn() }

    /// The models the provider offers, for Settings › AI's picker. Sends only the key, to the
    /// provider's own host: no document content.
    public func listModels() async throws -> [String] {
        guard let lister = inner as? any ModelLister else { return [] }
        return try await lister.listModels()
    }

    /// Fails as the provider would for a key it doesn't take, where `listModels` can't show
    /// that (OpenRouter's public list). Sends only the key, to the provider's own host.
    public func verifyKey() async throws {
        guard let lister = inner as? any ModelLister else { return }
        try await lister.verifyKey()
    }

    /// The checks a request must pass before anything is masked or sent, each reading its
    /// setting now, on the task starting the request (`DocumentLock`'s threading contract).
    /// The masking options to use, or nil when the request stays on this device.
    func admit() throws -> Masker.Options? {
        let destination = locality
        if destination == .onDevice { return nil }
        guard policy.isOn() else { throw ProviderError.providerOff }
        guard destination.leavesDevice else { return nil }
        guard remoteAllowed() else { throw ProviderError.networkOff }
        guard lock.read() == false else { throw ProviderError.localOnly }
        guard policy.consent()?.covers(host: host, version: policy.consentVersion) == true else {
            throw ProviderError.noConsent
        }
        return policy.masking()
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let masking: Masker.Options
        do {
            guard let options = try admit() else { return inner.stream(request) }
            masking = options
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let mask = MaskSession(options: masking, texts: MaskSession.texts(request))
        let events = inner.stream(mask.mask(request))
        let json = request.expectsJSON
        return AsyncThrowingStream { c in
            c.yield(.masked(mask.count))
            let task = Task {
                var restorer = StreamRestorer(mask)
                // A JSON reply is held whole: an original can only be put back into it safely
                // once its strings can be found (OPN-317).
                var reply = ""
                func flush() {
                    let rest = json ? mask.restoredReply(reply) : restorer.finish()
                    reply = ""
                    if !rest.isEmpty { c.yield(.text(rest)) }
                }
                do {
                    for try await e in events {
                        switch e {
                        case .text(let t) where json:
                            reply += t
                        case .text(let t):
                            let ready = restorer.feed(t)
                            if !ready.isEmpty { c.yield(.text(ready)) }
                        case .toolCall(var call):
                            flush()
                            call.arguments = mask.restoredArguments(call.arguments)
                            c.yield(.toolCall(call))
                        case .finished:
                            flush()
                            c.yield(e)
                        case .usage:
                            c.yield(e)
                        case .masked:
                            // Only the guard says what it masked.
                            break
                        }
                    }
                    flush()
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}
