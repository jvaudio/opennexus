import Foundation
import NexusAI
import NexusScene

// Settings › AI's one choice of who answers (OPN-125, D736): `ai.provider`, Apple's on-device
// model unless the person chooses another. Turning a provider on doesn't choose it, and
// choosing one doesn't turn it on or agree to anything: the consent sheet asks at the first
// request.

extension ProviderSettings {
    /// The chosen provider's id, in preferences; nothing kept means Apple's model.
    public nonisolated static let choiceKey = "ai.provider"

    /// The id kept in `prefs`, whether or not this device lists that provider.
    static func choice(_ prefs: Preferences) -> ProviderID {
        let id = prefs.string(choiceKey)
        return id.isEmpty ? .apple : ProviderID(rawValue: id)
    }

    /// Which provider answers: Apple's model unless another was chosen that this device lists.
    public var chosen: ProviderID {
        let id = Self.choice(prefs)
        return config(id) == nil ? .apple : id
    }

    /// The chosen provider as it's set up, on or off; nil for Apple's model.
    var chosenConfig: ProviderConfig? { config(Self.choice(prefs)) }

    /// What a provider still needs before it can be chosen.
    public enum ChoiceGap: Equatable, Sendable {
        case off, noKey, noModel
    }

    /// What keeps provider `id` from being chosen, if anything: it has to be on, with its key
    /// and a model.
    public func choiceGap(_ id: ProviderID) -> ChoiceGap? {
        guard let c = config(id), c.enabled else { return .off }
        if c.preset.needsKey, !hasKey(id) { return .noKey }
        return c.model.isEmpty ? .noModel : nil
    }

    /// Chooses who answers. Apple's model can always be chosen; another provider only once it's
    /// set up (`choiceGap`). Whether it's chosen now.
    @discardableResult
    public func choose(_ id: ProviderID) -> Bool {
        guard id == .apple || choiceGap(id) == nil else { return false }
        prefs.set(Self.choiceKey, id.rawValue)
        return true
    }

    /// The providers the chooser lists beside Apple's model: the ones that are on, and the
    /// chosen one even while it's off, so that its row can say so.
    var choices: [ProviderConfig] {
        let chosen = chosen
        return configs.filter { $0.enabled || $0.id == chosen }
    }

    /// A line under a provider in the chooser: what it needs, or where its requests go.
    func choiceDetail(_ c: ProviderConfig) -> String {
        // A server's listing isn't observable itself: read again whenever one was asked for.
        _ = listingReads
        switch choiceGap(c.id) {
        case .off: return Loc.f("%@ is turned off below, so requests go to Apple’s on-device model.", c.name)
        case .noKey: return Loc.t("Save an API key for it below to use it.")
        case .noModel: return Loc.t("Choose a model for it below to use it.")
        case nil: break
        }
        guard leavesDevice(c) else {
            return HostDevice.current.says(
                Loc.t("A server on this Mac. OpenNexus can’t see whether it forwards requests."))
        }
        let cloud = Loc.f(
            "Requests go to %@, masked as set in Privacy & Data. OpenNexus asks you before the first one.", c.name)
        // A server on this Mac that counts as a cloud provider only because it couldn't be asked
        // says why (D753, D887).
        let unread =
            !c.locality.leavesDevice
            && CloudModel.mark(c.model, on: c.preset, listing: prefs.cloudListings[c.id]) == .unknown
        return unread ? cloud + " " + Self.listingUnread(c.name) : cloud
    }

    /// The name of the cloud provider AI requests go to, as `prefs` has it for `device`: chosen,
    /// on, and off the device or with a model that might be (D742). Nil otherwise.
    static func chosenCloud(_ prefs: Preferences, device: HostDevice) -> String? {
        let id = choice(prefs)
        guard id != .apple, let c = load(prefs, device: device).first(where: { $0.id == id }), c.enabled,
            leavesDevice(c, prefs)
        else { return nil }
        return c.name
    }
}
