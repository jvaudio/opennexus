import Foundation
import NexusFormat
import NexusScene

/// What can leave this device, in words, for Settings › Privacy & Data (D275, D313). On the
/// Mac, OpenNexus itself has no network entitlement. Two separate services may connect, each
/// only once you turn it on: Sparkle's Downloader for updates, and OpenNexusNet for share
/// links, which reaches only the destinations you set up and logs every request. On the iPad
/// and the iPhone there is neither (M47b): the app connects itself, through `NexusNet` in its
/// own process, behind the same switches and the same log, and the App Store updates it.
@MainActor
public enum NetworkActivity {
    /// Where updates come from (the feed and the downloads).
    public static let source = "github.com/jvaudio/opennexus"

    public static func updateChecksOn(_ prefs: Preferences) -> Bool { prefs.bool("general.updatesCheck") }

    /// The master switch (Privacy & Data › Network) and share links under it.
    public static func networkOn(_ prefs: Preferences) -> Bool { prefs.bool("network.enabled") }
    public static func sharingOn(_ prefs: Preferences) -> Bool { networkOn(prefs) && prefs.bool("network.sharing") }
    /// Library sync and live co-editing under it (`SyncCenter.networkOn`, `CollabCenter.networkOn`).
    public static func syncOn(_ prefs: Preferences) -> Bool { networkOn(prefs) && prefs.bool("network.sync") }
    public static func collabOn(_ prefs: Preferences) -> Bool { networkOn(prefs) && prefs.bool("network.collab") }
    /// The AI switch under it (D545, D550), which the providers' requests need.
    public static func aiOn(_ prefs: Preferences) -> Bool { networkOn(prefs) && prefs.bool("network.ai") }

    /// When Sparkle last looked for an update, if ever.
    public static func lastCheck(_ prefs: Preferences) -> Date? {
        let t = prefs.number("general.updatesLastCheck")
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    /// The card's headline: the logged requests of the last 7 days when there are any; else,
    /// while update checks are on, that they're the only traffic; with them off, "0 requests"
    /// until someone chooses Check for Updates…, then that checks happen on request.
    public static func headline(_ prefs: Preferences, log: [NetLogEntry] = []) -> (value: String, unit: String) {
        headline(prefs, log: log, on: .current)
    }

    /// The headline as `device` shows it: with no update checks off the Mac, only the log counts.
    public static func headline(_ prefs: Preferences, log: [NetLogEntry], on device: HostDevice) -> (
        value: String, unit: String
    ) {
        if !log.isEmpty { return ("\(log.count)", log.count == 1 ? Loc.t("request") : Loc.t("requests")) }
        guard device == .mac else { return ("0", Loc.t("requests")) }
        if updateChecksOn(prefs) { return (Loc.t("Updates"), Loc.t("only")) }
        return lastCheck(prefs) == nil ? ("0", Loc.t("requests")) : (Loc.t("Updates"), Loc.t("on request"))
    }

    public static func summary(_ prefs: Preferences, log: [NetLogEntry] = []) -> String {
        summary(prefs, log: log, on: .current)
    }

    /// The summary as `device` says it (OPN-54): the Mac's names its separate services; the
    /// iPad's and the iPhone's say the app connects itself, and for what.
    public static func summary(_ prefs: Preferences, log: [NetLogEntry], on device: HostDevice) -> String {
        guard device == .mac else { return appSummary(prefs, log: log, on: device) }
        var s =
            chosenCloud(prefs, on: device).map {
                $0 + " "
                    + Loc.t(
                        "OpenNexus itself has no network permission, so macOS blocks any connection it might try.")
            }
            ?? Loc.t(
                "Documents, AI prompts and AI results never leave this Mac unsealed. OpenNexus itself has no network permission, so macOS blocks any connection it might try."
            )
        // Each sentence follows the switch the feature's own gate reads, so none can say the
        // service connects to nothing while one of them may connect (review on PR #30).
        // A local AI server is reached through the service with the network off (D563).
        let local = ProviderSettings.localServersOn(prefs, device: .mac)
        if !networkOn(prefs) {
            s +=
                " "
                + (local
                    ? Loc.t("The network is off (Privacy & Data › Network), so OpenNexus sends nothing off this Mac.")
                    : Loc.t(
                        "The network is off (Privacy & Data › Network), so the network service connects to nothing."))
        } else if !(sharingOn(prefs) || syncOn(prefs) || collabOn(prefs) || aiOn(prefs)) {
            s +=
                " "
                + (local
                    ? Loc.t(
                        "The network is on, but share links, library sync, live co-editing and AI providers are off, so OpenNexus sends nothing off this Mac."
                    )
                    : Loc.t(
                        "The network is on, but share links, library sync, live co-editing and AI providers are off, so the network service connects to nothing."
                    ))
        }
        if local {
            s +=
                " "
                + Loc.t(
                    "Local AI servers are on: the network service connects to a server on this Mac (Ollama or LM Studio), even with the network off. OpenNexus can’t see whether that server forwards requests."
                )
        }
        if sharingOn(prefs) {
            let hosts = Set(log.map(\.host)).sorted()
            s +=
                " "
                + (log.isEmpty
                    ? Loc.t(
                        "Share links are on: the separate network service uploads maps, sealed on this Mac, only to the destinations in Settings › Sharing. It has made no requests in the last 7 days."
                    )
                    : Loc.f(
                        "Share links are on: the separate network service uploads maps, sealed on this Mac, only to the destinations in Settings › Sharing. In the last 7 days it made %@ to %@.",
                        Loc.n("%lld request", "%lld requests", log.count), hosts.joined(separator: ", ")))
        }
        let others = [
            syncOn(prefs) ? Loc.t("library sync") : nil, collabOn(prefs) ? Loc.t("live co-editing") : nil,
        ]
        .compactMap { $0 }
        if !others.isEmpty {
            s +=
                " "
                + Loc.f(
                    "The network is on for %@: the network service connects only to the buckets and servers you set up.",
                    ListFormatter.localizedString(byJoining: others))
        }
        if aiOn(prefs) {
            s +=
                " "
                + Loc.t(
                    "AI providers are on: the network service sends AI requests only to the providers you turn on in Settings › AI, each to its own address."
                )
        }
        if updateChecksOn(prefs) {
            s +=
                " "
                + Loc.f(
                    "Update checks are on: about once a day, the separate update service fetches the list of versions from %@, and downloads a new version only when there is one. Nothing about you or your documents is sent.",
                    source)
        } else {
            s +=
                " "
                + Loc.t(
                    "Update checks are off (Settings › General › Updates); the update service connects only when you choose Check for Updates…"
                )
        }
        if let d = lastCheck(prefs) {
            s += " " + Loc.f("Last update check: %@.", d.formatted(date: .abbreviated, time: .shortened))
        }
        return s
    }

    /// The summary's first sentences while requests go to a cloud provider (D739): it's chosen in
    /// Settings › AI and on. Nil otherwise, when no prompt leaves the device.
    static func chosenCloud(_ prefs: Preferences, on device: HostDevice) -> String? {
        ProviderSettings.chosenCloud(prefs, device: device).flatMap { _ in nil as String? }.map {
            device.says(
                Loc.f(
                    "Documents never leave this Mac unsealed. AI prompts go to %@ only because you chose it in Settings › AI, masked as set in Privacy & Data, and never for documents locked to this Mac.",
                    $0))
        }
    }

    /// The iPad's and the iPhone's summary. There's no separate service and no network
    /// entitlement to withhold, so it says what the app connects for, and that the log holds
    /// every request; there are no update checks (the App Store updates the app).
    static func appSummary(_ prefs: Preferences, log: [NetLogEntry], on device: HostDevice) -> String {
        var s =
            chosenCloud(prefs, on: device).map {
                $0 + " "
                    + Loc.t(
                        "OpenNexus connects only for what you turn on under Network, and logs every request it makes.")
            }
            ?? device.says(
                Loc.t(
                    "Documents, AI prompts and AI results never leave this Mac unsealed. OpenNexus connects only for what you turn on under Network, and logs every request it makes."
                ))
        let uses = [
            prefs.bool("network.sharing") ? Loc.t("share links") : nil,
            prefs.bool("network.sync") ? Loc.t("library sync") : nil,
            prefs.bool("network.collab") ? Loc.t("live co-editing") : nil,
            prefs.bool("network.ai") ? Loc.t("AI providers") : nil,
        ]
        .compactMap { $0 }
        if !networkOn(prefs) {
            s += " " + Loc.t("The network is off (Privacy & Data › Network), so OpenNexus connects to nothing.")
        } else if uses.isEmpty {
            s +=
                " "
                + Loc.t(
                    "The network is on, but share links, library sync, live co-editing and AI providers are off, so OpenNexus connects to nothing."
                )
        } else {
            let list = ListFormatter.localizedString(byJoining: uses)
            s +=
                " "
                + (log.isEmpty
                    ? Loc.f(
                        "The network is on for %@, which reach only the servers and buckets you set up. OpenNexus has made no requests in the last 7 days.",
                        list)
                    : Loc.f(
                        "The network is on for %@, which reach only the servers and buckets you set up. In the last 7 days OpenNexus made %@ to %@.",
                        list, Loc.n("%lld request", "%lld requests", log.count),
                        Set(log.map(\.host)).sorted().joined(separator: ", ")))
        }
        return s
    }

    /// What a password doesn't cover while live sessions are on (D730), under the summary.
    /// Not part of it: the summary is about the network, this is about the disk and memory.
    public static func sessionNote(_ prefs: Preferences, on device: HostDevice) -> String? {
        guard networkOn(prefs), prefs.bool("network.collab") else { return nil }
        return device.says(
            Loc.t(
                "A live session keeps a password-protected document in memory while it’s locked. What it keeps on this Mac’s disk is sealed with the document’s password once you’ve unlocked it in this version. Single-file documents (.nexusjson) aren’t sealed."
            ))
    }

    /// What Open log… shows, as Markdown: the summary, the note on live sessions that the card
    /// has under it, then every request in the log.
    public static func report(
        _ prefs: Preferences, recent: [NetLogEntry], all: [NetLogEntry], on device: HostDevice
    ) -> String {
        [summary(prefs, log: recent, on: device), sessionNote(prefs, on: device), table(all)]
            .compactMap { $0 }.joined(separator: "\n\n")
    }

    /// The log as a Markdown table, newest first (Open log…).
    public static func table(_ log: [NetLogEntry]) -> String {
        guard !log.isEmpty else { return Loc.t("No requests in the last 30 days.") }
        var out =
            "| \(Loc.t("Time")) | \(Loc.t("Host")) | \(Loc.t("Request")) | \(Loc.t("Status")) | \(Loc.t("Sent")) | \(Loc.t("Received")) |\n|---|---|---|---|---|---|\n"
        for e in log.reversed() {
            let status = e.status == 0 ? Loc.t("refused") : "\(e.status)"
            out +=
                "| \(e.date.formatted(date: .abbreviated, time: .standard)) | \(e.host) | \(e.method) · \(e.purpose) | \(status) | \(ByteCountFormatter.string(fromByteCount: Int64(e.sent), countStyle: .file)) | \(ByteCountFormatter.string(fromByteCount: Int64(e.received), countStyle: .file)) |\n"
        }
        return out
    }
}
