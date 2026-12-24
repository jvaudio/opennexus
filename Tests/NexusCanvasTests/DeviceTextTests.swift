import Foundation
import NexusCore
import NexusFormat
import NexusKeys
import NexusSync
import Testing

@testable import NexusCanvas

/// OPN-54: Settings on the iPad and the iPhone name the device they run on, not the Mac
/// (the M47b and M47c gaps), and so do the sentences around sync, sharing and AI, Privacy &
/// Data's network summary and the Shortcuts pane's conflict check.
@MainActor
struct DeviceTextTests {
    /// Every piece of text a pane shows: titles, subtitles, footnotes, details, options,
    /// values and why a row is locked.
    static func shownText(_ panes: [SettingPane]) -> [String] {
        var out: [String] = []
        for p in panes {
            out += [p.title, p.subtitle]
            for s in p.sections {
                out.append(s.title)
                if let f = s.footnote { out.append(f) }
                for r in s.rows {
                    out.append(r.title)
                    if let d = r.detail { out.append(d) }
                    if let l = r.locked { out.append(l) }
                    switch r.kind {
                    case .segmented(let o), .menu(let o): out += o.map(\.label)
                    case .info(let v), .button(let v): out.append(v)
                    default: break
                    }
                }
            }
        }
        return out
    }

    static func namesTheMac(_ s: String) -> Bool {
        s.range(of: "\\b(Mac|macOS)\\b", options: .regularExpression) != nil
    }

    static func says(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }

    @Test func settingsOnIPadAndIPhoneNeverSayMac() {
        // The Mac's own text does name it, so the check can find one.
        #expect(Self.shownText(SettingsSchema.panes(for: .mac)).contains(where: Self.namesTheMac))
        // Nor the other device's system: the iPhone's never says iPadOS, the iPad's never iOS.
        for (device, other) in [(HostDevice.iPad, "\\biOS\\b"), (.iPhone, "\\biPadOS\\b|\\biPad\\b")] {
            let text = Self.shownText(SettingsSchema.panes(for: device))
            let said = text.filter { Self.namesTheMac($0) || Self.says($0, other) }
            #expect(said.isEmpty, "\(device): \(said)")
            #expect(text.contains(device.system), "\(device): the integrations section is titled \(device.system)")
        }
    }

    @Test func settingsNameTheDevice() throws {
        #expect(SettingsSchema.panes(for: .mac) == SettingsSchema.panes, "the Mac's Settings are as written")
        func row(_ key: String, on d: HostDevice) -> SettingRow? {
            SettingsSchema.panes(for: d).lazy.flatMap(\.sections).flatMap(\.rows).first { $0.key == key }
        }
        #expect(
            row("editing.commentAuthor", on: .iPhone)?.detail
                == "Your name on new comments. Empty uses this iPhone’s name.")
        #expect(row("appearance.animations", on: .iPad)?.detail == "Reduce Motion in iPadOS overrides this")
        #expect(row("appearance.animations", on: .iPhone)?.detail == "Reduce Motion in iOS overrides this")
        if case .segmented(let options) = try #require(row("privacy.keepChats", on: .iPad)).kind {
            #expect(options.map(\.label).contains("This iPad"))
        } else {
            Issue.record("Keep AI chats is a segmented row")
        }
        #expect(row("sync.keepDeleted", on: .iPhone)?.detail == "In the bucket, so any device can restore them")
        // The Mac's Versions (File › Revert To…) isn't on iOS.
        #expect(row("files.versions", on: .iPad) == nil && row("files.versions", on: .mac) != nil)
        let ai = SettingsSchema.panes(for: .iPad).first { $0.id == "ai" }
        #expect(ai?.subtitle.hasPrefix("Apple’s on-device model on this iPad is the default.") == true)
    }

    @Test func sentencesNameTheDevice() {
        let pad = HostDevice.iPad
        #expect(pad.says("Leave empty to keep this Mac’s key") == "Leave empty to keep this iPad’s key")
        #expect(
            HostDevice.iPhone.says("Use an https:// address; http:// works only for this Mac.")
                == "Use an https:// address; http:// works only for this iPhone.")
        #expect(pad.says("Added Plan.nexus from another Mac") == "Added Plan.nexus from another device")
        let kept = pad.says("Kept: deleted on one Mac, changed on another")
        #expect(kept == "Kept: deleted on one device, changed on another")
        #expect(pad.says("This Mac") == "This iPad")
        #expect(pad.says("Nothing could leave the Mac") == "Nothing could leave the iPad")
        // A Mac that isn't this device, and words that only start with Mac, stay.
        let mirroring = "To present on a TV or a Mac, start Screen Mirroring"
        #expect(pad.says(mirroring) == mirroring)
        #expect(pad.says("the Machine and two Macs") == "the Machine and two Macs")
        #expect(HostDevice.mac.says("this Mac and macOS") == "this Mac and macOS")
    }

    /// Privacy & Data's network card, in every state its switches can be in, with and without
    /// a log: the update prefs are set too, so a summary that still read them would show.
    static func networkText(on device: HostDevice) -> [String] {
        var out: [String] = []
        let log = [
            NetLogEntry(
                date: Date(), host: "maps.example.com", method: "PUT", purpose: "Share link", status: 200, sent: 10,
                received: 2)
        ]
        for network in [false, true] {
            for uses in [[], ["network.sharing"], ["network.sync", "network.collab"]] {
                let prefs = Preferences.isolated()
                prefs.set("network.enabled", network)
                for k in uses { prefs.set(k, true) }
                prefs.set("general.updatesCheck", true)
                prefs.set("general.updatesLastCheck", Date(timeIntervalSince1970: 1_792_800_000).timeIntervalSince1970)
                for l in [[], log] {
                    out.append(NetworkActivity.summary(prefs, log: l, on: device))
                    let head = NetworkActivity.headline(prefs, log: l, on: device)
                    out += [head.value, head.unit]
                }
            }
        }
        return out
    }

    /// The Shortcuts pane's text: the conflict card's note and why each of the system's
    /// own shortcuts is refused.
    static func shortcutText(on device: HostDevice) -> [String] {
        [ShortcutsPane.conflictNote(on: device)]
            + ShortcutsPane.systemShortcuts(on: device).keys.compactMap { ShortcutsPane.systemClash($0, on: device) }
    }

    @Test func privacyAndShortcutsNameTheDevice() {
        // The Mac's text names it, so the check can find one, and is as it was.
        #expect(Self.networkText(on: .mac).contains(where: Self.namesTheMac))
        #expect(Self.shortcutText(on: .mac).contains(where: Self.namesTheMac))
        let prefs = Preferences.isolated()
        #expect(NetworkActivity.summary(prefs, log: [], on: .mac) == NetworkActivity.summary(prefs))
        #expect(
            ShortcutsPane.conflictNote(on: .mac)
                == "Conflicts are checked against OpenNexus, the menu bar and macOS system shortcuts.")
        for (device, other) in [(HostDevice.iPad, "\\biOS\\b"), (.iPhone, "\\biPadOS\\b|\\biPad\\b")] {
            let text = Self.networkText(on: device) + Self.shortcutText(on: device)
            let said = text.filter { Self.namesTheMac($0) || Self.says($0, other) }
            #expect(said.isEmpty, "\(device): \(said)")
            // No separate service, no network permission to withhold, no update checks.
            let network = Self.networkText(on: device)
            #expect(!network.contains { $0.contains("network service") || $0.contains("Update") }, "\(device)")
            #expect(!network.contains { $0.contains("network permission") }, "\(device)")
        }
    }

    @Test func theNetworkSummaryOnTheIPadSaysWhatTheAppConnectsFor() {
        let prefs = Preferences.isolated()
        let off = NetworkActivity.summary(prefs, log: [], on: .iPad)
        #expect(off.hasPrefix("Documents, AI prompts and AI results never leave this iPad unsealed."))
        #expect(off.hasSuffix("The network is off (Privacy & Data › Network), so OpenNexus connects to nothing."))
        #expect(NetworkActivity.headline(prefs, log: [], on: .iPhone) == ("0", "requests"))
        prefs.set("network.enabled", true)
        let none = NetworkActivity.summary(prefs, log: [], on: .iPad)
        #expect(none.contains("are off, so OpenNexus connects to nothing"), "\(none)")
        prefs.set("network.sharing", true)
        prefs.set("network.sync", true)
        let on = NetworkActivity.summary(prefs, log: [], on: .iPhone)
        #expect(on.contains("The network is on for share links and library sync,"), "\(on)")
        #expect(on.hasSuffix("OpenNexus has made no requests in the last 7 days."))
        let entry = NetLogEntry(
            date: Date(), host: "s3.example.com", method: "GET", purpose: "Sync", status: 200, sent: 1, received: 1)
        let logged = NetworkActivity.summary(prefs, log: [entry, entry], on: .iPhone)
        #expect(logged.hasSuffix("In the last 7 days OpenNexus made 2 requests to s3.example.com."), "\(logged)")
    }

    /// D730: while live sessions are on, Privacy & Data names what a password doesn't cover.
    @Test func theSessionNoteSaysWhatAPasswordDoesntCover() {
        let prefs = Preferences.isolated()
        prefs.set("network.collab", true)
        #expect(NetworkActivity.sessionNote(prefs, on: .mac) == nil, "the network is off")
        prefs.set("network.enabled", true)
        for device in [HostDevice.mac, .iPad, .iPhone] {
            let text = NetworkActivity.sessionNote(prefs, on: device) ?? ""
            let memory = "A live session keeps a password-protected document in memory while it’s locked."
            #expect(text.hasPrefix(memory), "\(device): \(text)")
            #expect(text.contains(device.says("What it keeps on this Mac’s disk is sealed")), "\(device): \(text)")
            // Not everything is: said in the same breath.
            #expect(text.contains("once you’ve unlocked it in this version"), "\(device): \(text)")
            #expect(text.hasSuffix("Single-file documents (.nexusjson) aren’t sealed."), "\(device): \(text)")
            #expect(device == .mac || !Self.namesTheMac(text), "\(device): \(text)")
        }
        prefs.set("network.collab", false)
        #expect(NetworkActivity.sessionNote(prefs, on: .mac) == nil)
    }

    /// Open log… says it too, between the summary and the requests, as the card does.
    @Test func theLogWindowShowsTheSessionNote() throws {
        let prefs = Preferences.isolated()
        prefs.set("network.enabled", true)
        let entry = NetLogEntry(
            date: Date(), host: "relay.example.com", method: "GET", purpose: "Live session", status: 101, sent: 1,
            received: 1)
        let without = NetworkActivity.report(prefs, recent: [entry], all: [entry], on: .mac)
        #expect(!without.contains("A live session keeps"), "live sessions are off")
        prefs.set("network.collab", true)
        let summary = NetworkActivity.summary(prefs, log: [entry], on: .mac)
        let note = try #require(NetworkActivity.sessionNote(prefs, on: .mac))
        let report = NetworkActivity.report(prefs, recent: [entry], all: [entry], on: .mac)
        #expect(report == [summary, note, NetworkActivity.table([entry])].joined(separator: "\n\n"))
    }

    @Test func theRecorderRefusesTheDevicesOwnShortcuts() {
        let spotlight = KeyChord([.command], .space)
        #expect(
            ShortcutsPane.systemClash(spotlight, on: .iPad)
                == "⌘Space is an iPadOS shortcut (Spotlight); choose another.")
        #expect(
            ShortcutsPane.systemClash(spotlight, on: .iPhone)
                == "⌘Space is an iOS shortcut (Spotlight); choose another.")
        // The Mac's own (Hide) isn't the iPad's; the iPhone has no windows to close.
        #expect(ShortcutsPane.systemClash(KeyChord([.command], .character("h")), on: .iPad) == nil)
        #expect(ShortcutsPane.systemClash(KeyChord([.command], .character("w")), on: .iPhone) == nil)
        #expect(ShortcutsPane.systemClash(KeyChord([.command], .character("w")), on: .iPad) != nil)
        #expect(
            ShortcutsPane.conflictNote(on: .iPhone)
                == "Conflicts are checked against OpenNexus and iOS system shortcuts.")
    }

    /// Text from modules that can't know the device (NexusCore's AI notice, NexusSync's
    /// reasons) is put in its words where it's shown.
    @Test func reasonsFromOtherModulesNameTheDevice() {
        #expect(
            HostDevice.iPad.says(AIAvailability.unsupported.explanation)
                == "This iPad can’t run Apple’s on-device model.")
        let errors: [SyncError] = [.wrongKey, .changedHere, .encryptionMismatch(remoteEncrypted: false)]
        let reasons = errors.map(\.description) + ["Another Mac kept changing it; it will sync next time."]
        for d in [HostDevice.iPad, .iPhone] {
            let said = reasons.map(d.says).filter(Self.namesTheMac)
            #expect(said.isEmpty, "\(d): \(said)")
        }
        #expect(
            HostDevice.iPhone.says(SyncError.wrongKey.description)
                == "This iPhone’s recovery key doesn’t open this library.")
    }
}
