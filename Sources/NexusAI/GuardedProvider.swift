import Foundation
import NexusCore

/// What a guarded provider reads from settings at each request (OPN-125, routing R3): whether
/// the provider is still on, the person's consent for it, Data masking, and the models a
/// server on this device marks as running in the cloud (D742). None is fixed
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
    /// The provider's own listing of its cloud models, as read in this launch (D753): used only
    /// for a server on this device. Not read, every model counts as one.
    package let cloudListing: CloudListing
    /// The consent text's version a request needs (`ProviderConsent.textVersion`).
    package let consentVersion: Int
    /// For Test connection, which has seen for itself that the provider is on (`noRequests`):
    /// it may list models and check the key, and stream nothing.
    let checksOnly: Bool

    package init(
        isOn: @escaping @Sendable () -> Bool, consent: @escaping @Sendable () -> ProviderConsent?,
        masking: @escaping @Sendable () -> Masker.Options, cloudListing: CloudListing,
        consentVersion: Int = ProviderConsent.textVersion
    ) {
        self.init(
            isOn: isOn, consent: consent, masking: masking, cloudListing: cloudListing,
            consentVersion: consentVersion, checksOnly: false)
    }

    private init(
        isOn: @escaping @Sendable () -> Bool, consent: @escaping @Sendable () -> ProviderConsent?,
        masking: @escaping @Sendable () -> Masker.Options, cloudListing: CloudListing, consentVersion: Int,
        checksOnly: Bool
    ) {
        self.isOn = isOn
        self.consent = consent
        self.masking = masking
        self.cloudListing = cloudListing
        self.consentVersion = consentVersion
        self.checksOnly = checksOnly
    }

    /// For a provider that never streams (Test connection lists models and checks the key):
    /// off, with no consent, so any request it were asked for would be refused.
    package static let noRequests = ProviderPolicy(
        isOn: { false }, consent: { nil }, masking: { Masker.Options() }, cloudListing: CloudListing(),
        consentVersion: ProviderConsent.textVersion, checksOnly: true)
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
///    (`ProviderError.localOnly`; for a server on this device, `.localOnlyCloudModel`, or
///    `.localOnlyUncheckedModel` when its listing couldn't be read), and the person's
///    consent covers this host under today's consent text (`ProviderError.noConsent`).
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
/// neither locked out, asked for consent, nor masked, because the request goes no further
/// than the device; the same preset at any other address is treated like any provider off the
/// device. So is a model that server marks as a cloud model (D742, `CloudModel`): the
/// request goes to `localhost`, and the server sends it on. For a server that can mark them
/// (Ollama), the listing is read first, once a launch (`readListing`); until it has been,
/// its models count as cloud models (D753). A server that forwards without saying so can't be
/// told apart from one that doesn't.
public struct GuardedProvider: ModelProvider {
    let inner: any ModelProvider
    /// The host requests go to: for a provider the factory made, its configuration's address;
    /// for one adopted from outside, what the provider itself states, which is also the only
    /// host it can reach (`AdoptableProvider`, D743), never what a caller said. Nil for a model
    /// in this process, or a provider that states none, whose requests no consent covers.
    let host: String?
    /// The factory made it from a preset (`ProviderFactory.make`), so `host` and the address
    /// the adapter sends to come from the same configuration: only then can a loopback host
    /// make it local.
    let fromPreset: Bool
    /// The model a preset's requests name, fixed with the adapter that sends it. Nil when it
    /// isn't known, which on a server on this device counts as a cloud model.
    let model: String?
    /// The preset it was made from: whether that server can mark its cloud models.
    let preset: ProviderPreset?
    /// The lock of the one document this provider serves.
    let lock: DocumentLock
    /// The network's switches (D550), as the gate reads them.
    let remoteAllowed: @Sendable () -> Bool
    let policy: ProviderPolicy
    /// A request nobody asked for (D737): one that would leave the device is refused, whatever
    /// the lock and consent say, also when that's found out only once the listing is read.
    private(set) var staysOnDevice = false

    init(
        _ inner: any ModelProvider, host: String?, fromPreset: Bool, model: String? = nil,
        preset: ProviderPreset? = nil, lock: DocumentLock, remoteAllowed: @escaping @Sendable () -> Bool,
        policy: ProviderPolicy
    ) {
        self.inner = inner
        self.host = host.map { $0.lowercased() }
        self.fromPreset = fromPreset
        self.model = model
        self.preset = preset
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
    /// loopback (`localhost`, `127.0.0.1`, `::1`) and its model isn't one that server runs in
    /// the cloud (D742), or might (D753). Everything else is off the device: nothing a
    /// caller passes and nothing a provider says of itself makes it local (review of PR 48,
    /// and its security review's F1).
    public var locality: ProviderLocality {
        if inner is AppleEngine { return .onDevice }
        guard onLoopback else { return .remote }
        return mark == .unmarked ? .loopback : .remote
    }

    /// This provider for a request that must not leave the device.
    func stayingOnDevice() -> GuardedProvider {
        var p = self
        p.staysOnDevice = true
        return p
    }

    /// What is known of where the model runs, for a provider on this device's loopback; nil for
    /// any other. For what the interface says.
    package var localMark: CloudModel.Mark? { onLoopback ? mark : nil }

    /// What is known now of where the model runs, on a server on this device.
    private var mark: CloudModel.Mark { CloudModel.mark(model, on: preset, listing: policy.cloudListing) }

    /// Whether requests go to a server on this device, whatever it does with them.
    private var onLoopback: Bool { fromPreset && host.map(HostAllowList.loopbackHosts.contains) == true }

    /// Whether the provider is still on in Settings › AI, read now.
    public var isOn: Bool { inner is AppleEngine || policy.isOn() }

    /// The models the provider offers, for Settings › AI's picker. Sends only the key, to the
    /// provider's own host: no document content.
    public func listModels() async throws -> [String] {
        guard let lister = inner as? any ModelLister else { return [] }
        try mayList()
        return try await lister.listModels()
    }

    /// Whether the next request has to wait for the server's listing (D753): a provider that's
    /// on, on this device, that can mark cloud models, with a model its name doesn't mark, and
    /// a listing not read in this launch.
    package var needsListing: Bool {
        onLoopback && mark == .unknown && preset?.marksCloudModels == true && policy.isOn()
    }

    /// Reads the server's listing if the next request needs it. This is a request of its own,
    /// to the same server on this device: it passes the on-off check, the provider's host list
    /// and the network's gate (which lets loopback through), it's in the network log, and it
    /// carries no document content, so it asks neither the lock nor consent. A read that fails
    /// leaves the model unknown, and the next request tries again.
    package func readListing() async {
        guard needsListing else { return }
        await policy.cloudListing.read { [self] in try? await cloudMarks() }
    }

    /// The models the server's own listing marks as cloud models (D742), or nil when its
    /// listing documents no such mark. No document content.
    func cloudMarks() async throws -> CloudMarks? {
        guard fromPreset, let lister = inner as? any ModelLister else { return nil }
        try mayList()
        return try await lister.cloudMarks()
    }

    /// An adopted provider that states no host isn't bound to the network it was adopted with
    /// (`AIRouter.adopt`), so it may not even list its models. Nor may one that's off in
    /// Settings › AI, which says so instead (OPN-345, item 3): listing sends its key.
    private func mayList() throws {
        guard fromPreset || host != nil else { throw ProviderError.unsupported("list models") }
        guard policy.checksOnly || isOn else { throw ProviderError.providerOff }
    }

    /// Fails as the provider would for a key it doesn't take, where `listModels` can't show
    /// that (OpenRouter's public list). Sends only the key, to the provider's own host.
    public func verifyKey() async throws {
        guard let lister = inner as? any ModelLister else { return }
        try mayList()
        try await lister.verifyKey()
    }

    /// The checks a request must pass before anything is masked or sent, each reading its
    /// setting now, on the task starting the request (`DocumentLock`'s threading contract).
    /// The masking options to use, or nil when the request stays on this device.
    func admit() throws -> Masker.Options? {
        if inner is AppleEngine { return nil }
        guard policy.isOn() else { throw ProviderError.providerOff }
        // One reading of the mark decides where it goes and what a refusal says.
        let local = onLoopback ? mark : nil
        if local == .unmarked { return nil }
        guard !staysOnDevice else { throw Self.lockRefusal(local) }
        guard remoteAllowed() else { throw ProviderError.networkOff }
        guard lock.read() == false else { throw Self.lockRefusal(local) }
        guard policy.consent()?.covers(host: host, version: policy.consentVersion) == true else {
            throw ProviderError.noConsent
        }
        return policy.masking()
    }

    /// The lock's own line, for a model of which `local` is known: nil off this device.
    private static func lockRefusal(_ local: CloudModel.Mark?) -> ProviderError {
        switch local {
        case .unknown: .localOnlyUncheckedModel
        case .marked: .localOnlyCloudModel
        default: .localOnly
        }
    }

    /// Why a locked document's request doesn't go to this provider.
    var lockRefusal: ProviderError { Self.lockRefusal(localMark) }

    /// Why a request would be refused now, before anything is masked or sent; nil when it would
    /// go. Asked before the consent sheet; the request itself is checked again.
    var refusal: ProviderError? {
        do {
            _ = try admit()
            return nil
        } catch {
            return error as? ProviderError
        }
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        guard needsListing else { return checked(request) }
        return AsyncThrowingStream { c in
            let task = Task {
                await readListing()
                do {
                    try Task.checkCancellation()
                    for try await e in checked(request) { c.yield(e) }
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }

    /// `request` through the checks (`admit`), then masked if it leaves the device, and sent.
    private func checked(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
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
