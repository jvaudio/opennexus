import Foundation
import NexusAI
import Synchronization

// What a guarded provider reads from settings at each request (OPN-125, routing R3): the same
// preferences Settings › AI and Settings › Privacy & Data write, read from any thread when a
// request starts, never copied when the provider is made. Settings › AI's chooser and the
// consent sheet write them, through `ProviderSettings`.

extension ProviderPolicy {
    /// Provider `id`'s policy as Settings keeps it in `prefs`: on or off (Settings › AI,
    /// `ai.providerConfigs`), the person's consent (`ai.consent.<id>`), Data masking (Settings ›
    /// Privacy & Data), each read at each request, and the models its server marks as cloud, as
    /// read in this launch (`CloudListings`).
    @MainActor package static func settings(for id: ProviderID, prefs: Preferences) -> ProviderPolicy {
        let defaults = prefs.defaults
        return ProviderPolicy(
            isOn: ProviderSettings.onReader(id, defaults: defaults),
            consent: ProviderConsent.reader(id, defaults: defaults),
            masking: MaskingSettings.reader(defaults), cloudListing: prefs.cloudListings[id])
    }
}

/// Settings › Privacy & Data › Data masking as `Masker.Options`: one reading of the same
/// keys for the masking scan, the masked copy and every request to a provider off the device.
/// Emails, phone numbers and keys are masked unless turned off, names only if turned on, and
/// custom patterns that are valid expressions.
public enum MaskingSettings {
    /// The options, from the settings `bool` and `string` read (Preferences, or the defaults
    /// behind it).
    public static func options(bool: (String) -> Bool, string: (String) -> String) -> Masker.Options {
        var o = Masker.Options()
        var kinds: Set<Masker.Kind> = [.custom]
        if bool("privacy.maskEmails") { kinds.insert(.emails) }
        if bool("privacy.maskPhones") { kinds.insert(.phones) }
        if bool("privacy.maskKeys") { kinds.insert(.keys) }
        if bool("privacy.maskNames") { kinds.insert(.names) }
        o.kinds = kinds
        o.custom = string("privacy.maskPatterns").split(separator: "\n").map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        .filter { !$0.isEmpty && (try? NSRegularExpression(pattern: $0)) != nil }
        o.glyph = string("privacy.maskGlyph")
        return o
    }

    /// The options as `defaults` holds them now, with Settings' defaults for what's unset, at
    /// each call, from any thread: what a guarded provider reads at each request.
    static func reader(_ defaults: UserDefaults) -> @Sendable () -> Masker.Options {
        nonisolated(unsafe) let d = defaults
        return {
            MaskingSettings.options(
                bool: { key in
                    if let v = d.object(forKey: key) as? Bool { return v }
                    if case .bool(let b)? = SettingsSchema.defaults[key] { return b }
                    return false
                },
                string: { key in
                    if let v = d.string(forKey: key) { return v }
                    if case .string(let s)? = SettingsSchema.defaults[key] { return s }
                    return ""
                })
        }
    }
}

/// Each provider's listing of its cloud models (D753), one for everything that uses the same
/// `Preferences`: the app has one, for the life of the process.
final class CloudListings: Sendable {
    private let all = Mutex<[ProviderID: CloudListing]>([:])

    subscript(id: ProviderID) -> CloudListing {
        all.withLock { a in
            if let l = a[id] { return l }
            let new = CloudListing()
            a[id] = new
            return new
        }
    }
}

extension ProviderSettings {
    /// Whether provider `id` is on in Settings › AI as `defaults` holds it now, at each call,
    /// from any thread. Off when it isn't saved or can't be read. The saved settings are
    /// decoded (`decode`) only when they changed since the last call: the interface asks at
    /// every read of what AI can do, on the main actor (OPN-345).
    nonisolated static func onReader(
        _ id: ProviderID, defaults: UserDefaults,
        decode: @escaping @Sendable (Data) -> [ProviderConfig]? = ProviderSettings.decoded
    ) -> @Sendable () -> Bool {
        nonisolated(unsafe) let d = defaults
        let key = configsKey
        let on = DecodedOnce<Bool> { data in decode(data)?.first { $0.id == id }?.enabled ?? false }
        return { d.data(forKey: key).map { on.value($0) } ?? false }
    }

    /// The providers' saved settings, or nil when they can't be read.
    @Sendable nonisolated static func decoded(_ data: Data) -> [ProviderConfig]? {
        try? JSONDecoder().decode([ProviderConfig].self, from: data)
    }

    /// Whether provider `c`'s requests leave the device: its address is off it, or its model is
    /// one a server on this device marks as a cloud model, or might (D742, D753). With no model
    /// chosen, a server on this device has nothing to send.
    func leavesDevice(_ c: ProviderConfig) -> Bool { Self.leavesDevice(c, prefs) }

    static func leavesDevice(_ c: ProviderConfig, _ prefs: Preferences) -> Bool {
        if c.locality.leavesDevice { return true }
        return !c.model.isEmpty
            && CloudModel.mark(c.model, on: c.preset, listing: prefs.cloudListings[c.id]) != .unmarked
    }

    /// The consent kept for provider `id`, if any (`ProviderConsent`).
    public func consent(for id: ProviderID) -> ProviderConsent? {
        ProviderConsent.reader(id, defaults: prefs.defaults)()
    }

    /// Records that the person agreed to send AI requests to provider `id`, at the host its
    /// address names now, under today's consent text (`ProviderConsent.textVersion`). Only the
    /// consent sheet, which shows that text, calls it (`CanvasController.agreeToSend`; a test
    /// checks the sources). A provider on this device needs no consent unless its model is, or
    /// might be, a cloud model, and one without a valid address can't have one. Whether it was
    /// recorded.
    @discardableResult
    package func recordConsent(for id: ProviderID) -> Bool {
        guard let c = config(id), leavesDevice(c), let host = c.host,
            let data = try? JSONEncoder().encode(ProviderConsent(version: ProviderConsent.textVersion, host: host))
        else { return false }
        prefs.setData(ProviderConsent.key(id), data)
        return true
    }

    /// Forgets provider `id`'s consent: its next request is refused until it's given again.
    package func withdrawConsent(for id: ProviderID) {
        prefs.setData(ProviderConsent.key(id), nil)
    }
}
