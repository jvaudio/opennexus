import Foundation
import Testing

@testable import NexusCanvas

/// OPN-54: Settings on the iPad and the iPhone name the device they run on, not the Mac
/// (the M47b and M47c gaps), and so do the sentences around sync, sharing and AI.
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
        #expect(ai?.subtitle.hasPrefix("Every model runs on this iPad.") == true)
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
}
