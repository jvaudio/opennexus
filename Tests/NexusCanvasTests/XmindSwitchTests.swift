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

    // MARK: OPN-292 · Open an Xmind file on the iPad

    /// OPN-292: on the iPad, Open Xmind File… is one of the document screen's commands, as it
    /// is one of the Mac window's: the palette offers it in a document and sends it to the
    /// screen, which opens the picker, and so does a menu's item. A controller with no screen
    /// to send it to doesn't offer it.
    @Test func theIPadsDocumentScreenRunsOpenXmind() throws {
        #expect(TouchCommands.window.contains(.openXmind))
        #expect(TouchCommands.window.allSatisfy { CommandRegistry.standard[$0] != nil })

        let h = CanvasHarness(model: launchPlanDocument())
        h.controller.openPalette()
        h.controller.palette?.query = "Open Xmind"
        #expect(!h.controller.paletteRows.contains { $0.id == CommandID.openXmind.rawValue }, "no screen to run it")

        var sent: [CommandID] = []
        h.controller.externalCommands = TouchCommands.window
        h.controller.onExternalCommand = { sent.append($0) }
        h.controller.openPalette()
        h.controller.palette?.query = "Open Xmind"
        let row = try #require(h.controller.paletteRows.first { $0.id == CommandID.openXmind.rawValue })
        h.controller.runPaletteRow(row)
        #expect(sent == [.openXmind] && h.controller.palette == nil)
        #expect(h.controller.runMenuAction(.command(.openXmind)))
        #expect(sent == [.openXmind, .openXmind])
    }

    // MARK: OPN-57 · First-run note for Xmind users

    /// OPN-113: the note's keys come from the registry and are ones that follow Xmind.
    @Test func theNoteNamesKeysThatFollowXmind() {
        let note = XmindSwitch.note()
        for id in XmindSwitch.sameKeys {
            let d = CommandRegistry.standard[id]
            #expect(d?.isXmindDefault == true, "\(id) isn't marked as Xmind's key")
            let glyph = CommandRegistry.standard.primaryBinding(for: id, profile: .xmind)?.glyphs ?? "∅"
            #expect(note.keys.contains(glyph), "\(id): \(glyph) missing from \(note.keys)")
        }
        #expect(note.keys.contains("⇥ adds a child, ↩ a sibling"))
        #expect(note.differs.contains { $0.contains("⇧⌘L") }, "Connect mode's key")
        #expect(note.differs.contains { $0.contains("⇧⌘E") }, "Export's key")
        #expect(note.files.contains("XMind 8") && note.files.contains("Xmind 2020"))
    }

    /// The note's "don't import" line matches what the importer reports.
    @Test func theNoteMatchesWhatTheImporterDrops() throws {
        let im = try Interchange.importFile(
            name: "zen.xmind", data: try Data(contentsOf: Self.fixtures.appending(path: "zen.xmind")))
        #expect(im.report.lines.contains { $0.hasPrefix("Audio note") })
        #expect(im.report.lines.contains { $0.hasPrefix("Marker") && $0.contains("no equivalent") })
        #expect(XmindSwitch.note().differs.contains { $0.contains("audio notes") && $0.contains("markers") })
    }

    /// OPN-114: the option sets the Xmind key profile, as Settings › Shortcuts would.
    @Test func theOptionUsesTheXmindKeyProfile() {
        let prefs = Preferences.isolated()
        #expect(XmindSwitch.usesXmindKeys(prefs), "the default profile is Xmind's (D11)")
        prefs.set("shortcuts.profile", "vim")
        #expect(!XmindSwitch.usesXmindKeys(prefs))
        XmindSwitch.useXmindKeys(prefs)
        #expect(XmindSwitch.usesXmindKeys(prefs))
        #expect(prefs.string("shortcuts.profile") == KeyProfile.xmind.id)

        // A controller picks it up: Tab adds a child, Return a sibling.
        let h = CanvasHarness(model: launchPlanDocument())
        h.controller.prefs = prefs
        h.controller.applyPreferences()
        #expect(h.controller.profile.id == KeyProfile.xmind.id)
        #expect(h.controller.registry.command(for: KeyChord("tab")!, in: .canvas, profile: .xmind) == .addChild)
        #expect(
            h.controller.registry.command(for: KeyChord("return")!, in: .canvas, profile: .xmind) == .addSiblingAfter)
    }

    /// The welcome screen takes the note without a new step: the same three choices.
    @Test func theWelcomeOffersTheNote() {
        var used = 0
        let v = WelcomeView(
            onTour: {}, onSkip: {}, onImport: {}, xmindNote: XmindSwitch.note(), xmindKeysOn: false,
            onUseXmindKeys: { used += 1 })
        #expect(v.xmindNote == XmindSwitch.note())
        v.onUseXmindKeys()
        #expect(used == 1)
    }
}
