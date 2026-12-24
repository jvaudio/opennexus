import Foundation
import NexusAI
import NexusCore
import NexusScene

/// Where the next AI request someone asks for goes, for the AI panel and the toolbar's chip
/// (`DocumentAI.route`). What answered a request already made is `AIVia`, kept with the answer.
struct AIRoute: Equatable {
    var destination: AIDestination
    var place: AIVia.Place
    /// For a server on this device: whether its model runs in the cloud, as far as is known.
    var mark: CloudModel.Mark?
    /// The name of the provider chosen in Settings › AI; nil for Apple's model.
    var chosen: String?
    /// Why the chosen provider isn't the one that answers.
    var passedOver: ProviderError?

    /// Who answers, and where it runs.
    func name(on device: HostDevice) -> String {
        switch place {
        case .device: Loc.t("Apple on-device model")
        case .server: Self.server(destination.name, on: device)
        case .cloud: mark == .marked ? Loc.f("%@ · runs in the cloud", destination.name) : destination.name
        }
    }

    static func server(_ name: String, on device: HostDevice) -> String {
        device.says(Loc.f("%@ · a server on this Mac", name))
    }

    /// Whether anything leaves the device, in a few words.
    func leaves(on device: HostDevice) -> String {
        switch place {
        case .device: device.says(Loc.t("Nothing leaves this Mac"))
        case .server: Loc.t("Not masked")
        case .cloud:
            device.says(
                destination.masked
                    ? Loc.t("Leaves this Mac, masked first") : Loc.t("Leaves this Mac, nothing masked"))
        }
    }

    /// What else there is to say: why the chosen provider isn't used, or what OpenNexus can't
    /// tell about a server on this device.
    var note: String? {
        if let passedOver { return Self.passedOver(passedOver, chosen) }
        switch (place, mark) {
        case (.server, _): return Loc.t("OpenNexus can’t see whether it forwards requests.")
        case (.cloud, .unknown):
            return Loc.f(
                "OpenNexus couldn’t check which %@ models run in the cloud, so it treats them all as cloud models.",
                destination.name)
        default: return nil
        }
    }

    /// The request went to Apple's model instead of `chosen`: why.
    static func passedOver(_ why: ProviderError, _ chosen: String?) -> String {
        guard why == .providerOff, let chosen else { return why.errorDescription ?? "" }
        return Loc.f("%@ is turned off in Settings › AI, so requests go to Apple’s on-device model.", chosen)
    }

    /// The request was refused, because Apple's model can't answer either: why.
    static func refused(_ why: ProviderError, _ chosen: String?) -> String {
        guard why == .providerOff, let chosen else { return why.errorDescription ?? "" }
        return Loc.f("%@ is turned off in Settings › AI, so nothing was sent.", chosen)
    }
}

extension AIVia {
    /// The badge on an answer or on ghost ideas: who answered, and how much was masked.
    func badge(on device: HostDevice) -> String {
        switch place {
        case .device: name
        case .server: AIRoute.server(name, on: device)
        case .cloud:
            name + " · "
                + (masked == 0 ? Loc.t("nothing masked") : Loc.n("%lld item masked", "%lld items masked", masked))
        }
    }
}

/// The consent sheet's text (D739), version `ProviderConsent.textVersion`. **Any change to these
/// words raises that version**, which asks everyone again (D697); a test pins the two together.
enum AIConsentText {
    static func title(_ provider: String) -> String { Loc.f("Send AI requests to %@?", provider) }

    static func body(_ provider: String, masking: Masker.Options, on device: HostDevice) -> String {
        device.says(
            Loc.f(
                "For documents not locked to this Mac, OpenNexus sends %@ the map’s titles, labels, notes (if Let AI read notes is on) and your question. %@ %@’s terms apply.",
                provider, maskingLine(masking), provider))
    }

    /// What Data masking takes out first, as Settings › Privacy & Data has it now.
    static func maskingLine(_ o: Masker.Options) -> String {
        guard o.masksAnything, o.glyph.isEmpty else {
            return Loc.t("Nothing is masked first: Data masking is off in Privacy & Data.")
        }
        let kinds = [
            o.kinds.contains(.emails) ? Loc.t("email addresses") : nil,
            o.kinds.contains(.phones) ? Loc.t("phone numbers") : nil,
            o.kinds.contains(.keys) ? Loc.t("API keys") : nil,
            o.kinds.contains(.names) ? Loc.t("person names") : nil,
            o.kinds.contains(.custom) && !o.custom.isEmpty ? Loc.t("your own patterns") : nil,
        ]
        return Loc.f(
            "OpenNexus masks what it finds of these first: %@.",
            ListFormatter.localizedString(byJoining: kinds.compactMap { $0 }))
    }

    static func send(_ provider: String) -> String { Loc.f("Send to %@", provider) }
}
