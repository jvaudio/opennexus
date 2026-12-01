import AppKit
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange
@testable import NexusKeys
@testable import NexusScene

/// OPN-56 and OPN-57: the Xmind switcher path. Opening from Home is checked here at the
/// command and controller level, as far as a test can go without the app: the picker
/// itself is an NSOpenPanel, and UI tests can't drive one in CI yet.
@MainActor
@Suite struct XmindSwitchTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "NexusInterchangeTests/Fixtures")

    // MARK: OPN-56 · Open an Xmind file from Home

    /// OPN-110: a registered command on the File menu, sent to the app (so it works with no
    /// document open), and a window command so the palette runs it too.
    @Test func openXmindIsACommand() throws {
        let d = try #require(CommandRegistry.standard[.openXmind])
        #expect(d.title == "Open Xmind File…" && d.menu == .file && d.scope == .global)
        #expect(d.standardAction == "openXmindFile:")
        #expect(XmindSwitch.command == .openXmind)
        #expect(CommandRegistry.standard.conflicts(custom: [:]).isEmpty)
    }

    /// OPN-110: the picker shows .xmind files and nothing else.
    @Test func thePickerShowsOnlyXmindFiles() throws {
        let types = XmindSwitch.contentTypes
        #expect(types.count == 1)
        #expect(types.first?.preferredFilenameExtension == "xmind")
        #expect(!XmindSwitch.pickerMessage.isEmpty)
    }

    /// Home shows the entry only where the app can open the picker.
    @Test func homeShowsTheEntryWhenTheAppWiresIt() {
        let home = HomeModel()
        #expect(home.onOpenXmind == nil)
        var asked = 0
        home.onOpenXmind = { asked += 1 }
        home.onOpenXmind?()
        #expect(asked == 1)
    }

    /// OPN-111, OPN-112: Home's entry, as the app runs it once the picker returns a file:
    /// a Zen file and an XMind 8 file each open as a new document on its first canvas,
    /// with the import report listing what converted and what didn't.
    @Test(arguments: ["zen.xmind", "xmind8.xmind"]) func opensFromHomeWithTheReport(_ name: String) throws {
        let home = HomeModel()
        var opened: [Imported] = []
        var failures: [String] = []
        home.onOpenXmind = {
            // The picker's answer; the app's NSOpenPanel stands here.
            XmindSwitch.open(
                [Self.fixtures.appending(path: name)], into: { opened.append($0) },
                failed: { failures.append("\($0): \($1)") })
        }
        home.onOpenXmind?()
        #expect(failures.isEmpty, "\(failures)")
        let im = try #require(opened.first)
        #expect(opened.count == 1 && im.report.format == "Xmind" && im.report.source == name)

        let h = CanvasHarness(model: im.document)
        h.controller.presentImport(im)
        #expect(h.controller.canvasID == im.document.canvasOrder.first)
        let r = try #require(h.controller.importReport)
        #expect(r == im.report)
        let converted = XmindSwitch.converted(r)
        #expect(converted.contains(Loc.n("%lld topic", "%lld topics", r.topics)), "\(converted)")
        #expect(r.topics > 0 && r.canvases == im.canvases.count)
        if name == "zen.xmind" {
            #expect(converted.contains("1 boundary") && converted.contains("1 summary"), "\(converted)")
            #expect(r.lines.contains("Marker “smiley-laugh” (no equivalent)"), "\(r.lines)")
        } else {
            #expect(converted.contains("1 relationship") && converted.contains("1 label"), "\(converted)")
            #expect(r.lines.isEmpty, "\(r.lines)")
        }
    }

    /// Anything else the picker could be talked into is refused with a reason.
    @Test func aFileThatIsntXmindIsRefused() throws {
        var failures: [String] = []
        XmindSwitch.open(
            [Self.fixtures.appending(path: "outline.opml")], into: { _ in Issue.record("opened") },
            failed: { name, _ in failures.append(name) })
        #expect(failures == ["outline.opml"])
    }

    /// The report keeps dropped and approximated apart, and says what converted.
    @Test func reportListsConvertedDroppedAndApproximated() {
        var r = ImportReport(source: "a.xmind", format: "Xmind")
        r.topics = 3
        r.relationships = 1
        r.skip("Xmind zone (not imported)")
        r.approximate("Marker “flag-purple” → blue flag")
        r.approximate("Marker “flag-purple” → blue flag")
        #expect(XmindSwitch.converted(r) == "3 topics · 1 relationship")
        #expect(r.lines == ["Xmind zone (not imported)"] && r.notConverted == 1)
        #expect(r.approximationLines == ["Marker “flag-purple” → blue flag ×2"] && r.approximations == 2)
        #expect(r.text.hasSuffix("2 approximated\n~ Marker “flag-purple” → blue flag ×2\n"))
    }
}
