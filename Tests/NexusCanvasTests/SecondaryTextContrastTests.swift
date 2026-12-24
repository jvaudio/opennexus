import AppKit
import Foundation
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusTheme

/// OPN-287, OPN-354: the Mac's secondary and tertiary chrome text on the opaque backgrounds it
/// sits on, in light and dark: as drawn, at least 4.5:1 on each (D732). Apple documents no
/// values for the macOS label and background colours, so they're read from AppKit on the
/// machine that runs the test, and the style itself is drawn with `ImageRenderer` to see what
/// it resolves to. Every value and ratio also goes to the log as a `SECONDARY-CONTRAST` line
/// (docs/plans/0.5-small-fixes-09.md has the first ones). Materials and Liquid Glass take
/// their colour from what's behind them, so they aren't measured here.
@MainActor
@Suite struct SecondaryTextContrastTests {
    static let appearances: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]

    static let foregrounds: [(String, NSColor)] = [
        ("labelColor", .labelColor), ("secondaryLabelColor", .secondaryLabelColor),
        ("tertiaryLabelColor", .tertiaryLabelColor), ("settingsSecondary", .settingsSecondary),
    ]

    /// The opaque backgrounds `Platform.swift` names, as the chrome uses them.
    static let backgrounds: [(String, NSColor, Color)] = [
        ("windowBackgroundColor", .windowBackgroundColor, .windowBackground),
        ("controlBackgroundColor", .controlBackgroundColor, .controlBackground),
        ("textBackgroundColor", .textBackgroundColor, .textBackground),
        ("underPageBackgroundColor", .underPageBackgroundColor, .underPageBackground),
    ]

    /// A colour as AppKit resolves it in an appearance, in sRGB with its alpha.
    static func resolved(_ c: NSColor, _ name: NSAppearance.Name) -> RGBA? {
        var out: RGBA?
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            if let s = c.usingColorSpace(.sRGB) {
                out = RGBA(r: s.redComponent, g: s.greenComponent, b: s.blueComponent, a: s.alphaComponent)
            }
        }
        return out
    }

    /// The pixel at the centre of a view drawn by `ImageRenderer` in an appearance, redrawn in
    /// sRGB first. A picture with only greys in it is a grey image, and `colorAt` reads those
    /// at another gamma: 0.36 comes back as 0.436, and 0.118 as 0.157.
    static func drawn(_ view: some View, _ name: NSAppearance.Name, dark: Bool) -> RGBA? {
        var out: RGBA?
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            let sized = view.frame(width: 40, height: 40).environment(\.colorScheme, dark ? .dark : .light)
            let r = ImageRenderer(content: sized)
            r.scale = 1
            guard let cg = r.cgImage else { return }
            guard let px = ImageDiff.rgba(NSBitmapImageRep(cgImage: cg)) else { return }
            let i = (cg.height / 2 * cg.width + cg.width / 2) * 4
            let c = px[i..<i + 4].map { Double($0) / 255 }
            out = RGBA(r: c[0], g: c[1], b: c[2], a: c[3])
        }
        return out
    }

    static func text(_ c: RGBA) -> String {
        String(format: "r %.4f g %.4f b %.4f a %.4f (%@)", c.r, c.g, c.b, c.a, c.hex)
    }

    /// The style filling a square on a background, as text in it is drawn.
    struct Swatch: View {
        var ground: Color
        var ink = AnyShapeStyle(.chromeSecondary)

        var body: some View {
            ZStack {
                ground
                Rectangle().fill(ink)
            }
        }
    }

    static func log(_ line: String) { print("SECONDARY-CONTRAST " + line) }

    static func ratio(_ f: RGBA, _ b: RGBA) -> String { String(format: "%.2f:1", Contrast.ratio(f, b)) }

    @Test func measureSecondaryTextOnTheMacsBackgrounds() throws {
        Self.log("macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        for (mode, name) in Self.appearances {
            let dark = name == .darkAqua
            for (fgName, fg) in Self.foregrounds {
                let c = try #require(Self.resolved(fg, name), "\(fgName) in \(mode)")
                Self.log("\(mode) colour \(fgName): \(Self.text(c))")
            }
            for (bgName, bg, swiftUI) in Self.backgrounds {
                let b = try #require(Self.resolved(bg, name), "\(bgName) in \(mode)")
                Self.log("\(mode) colour \(bgName): \(Self.text(b))")
                for (fgName, fg) in Self.foregrounds {
                    let f = try #require(Self.resolved(fg, name))
                    Self.log("\(mode) ratio \(fgName) on \(bgName): \(Self.ratio(f, b))")
                }
                // What `.chromeSecondary` draws: the style filling a square on the background.
                // Both must be drawn: a missing value is a failed measurement, not a pass.
                let ground = try #require(
                    Self.drawn(Rectangle().fill(swiftUI), name, dark: dark), "\(bgName) drawn in \(mode)")
                let ink = try #require(
                    Self.drawn(Swatch(ground: swiftUI), name, dark: dark), "chromeSecondary on \(bgName) in \(mode)")
                Self.log("\(mode) drawn \(bgName): \(Self.text(ground))")
                // The reader is right: the background reads as the colour AppKit resolves.
                #expect(
                    abs(ground.r - b.r) < 0.01 && abs(ground.g - b.g) < 0.01 && abs(ground.b - b.b) < 0.01,
                    "\(bgName) in \(mode): drawn \(Self.text(ground)), resolved \(Self.text(b))")
                Self.log("\(mode) drawn chromeSecondary on \(bgName): \(Self.text(ink))")
                Self.log("\(mode) ratio drawn chromeSecondary on \(bgName): \(Self.ratio(ink, ground))")
                #expect(
                    Contrast.ratio(ink, ground) >= 4.5,
                    "chromeSecondary on \(bgName) in \(mode): \(Self.ratio(ink, ground))")
            }
        }
        // The system's `.secondary`, which the style drew before D732, fails in Light Mode, so
        // the measure would have caught it.
        let system = ZStack {
            Color.windowBackground
            Rectangle().fill(.secondary)
        }
        let white = try #require(Self.drawn(Rectangle().fill(Color.windowBackground), .aqua, dark: false))
        let old = try #require(Self.drawn(system, .aqua, dark: false))
        Self.log("light ratio drawn .secondary on windowBackgroundColor: \(Self.ratio(old, white))")
        #expect(Contrast.ratio(old, white) < 4.5)
        // The appearances really differ, so the dark lines are Dark Mode's.
        #expect(Self.resolved(.windowBackgroundColor, .aqua) != Self.resolved(.windowBackgroundColor, .darkAqua))
    }

    /// The canvas's overlays take the canvas theme's scheme, not the window's: a dark theme in
    /// a light window, and the other way round. The text goes by the scheme it's drawn in.
    @Test func secondaryTextFollowsTheSchemeItsDrawnIn() throws {
        let surfaces: [(NSAppearance.Name, Bool, Color)] = [
            (.aqua, true, Color(white: 0.12)), (.darkAqua, false, .white),
        ]
        for (name, dark, ground) in surfaces {
            let b = try #require(Self.drawn(Rectangle().fill(ground), name, dark: dark))
            let ink = try #require(Self.drawn(Swatch(ground: ground), name, dark: dark))
            #expect(
                Contrast.ratio(ink, b) >= 4.5,
                "a \(dark ? "dark" : "light") surface in \(name.rawValue): \(Self.ratio(ink, b))")
        }
    }

    /// OPN-354: tertiary text says things too (a hint, "No threat recorded", a field's prompt), so
    /// it meets the same bar, and is still lighter than the secondary.
    @Test func tertiaryTextMeetsTheBarOnTheMacsBackgrounds() throws {
        for (mode, name) in Self.appearances {
            let dark = name == .darkAqua
            for (bgName, _, swiftUI) in Self.backgrounds {
                let ground = try #require(Self.drawn(Rectangle().fill(swiftUI), name, dark: dark))
                let ink = try #require(
                    Self.drawn(Swatch(ground: swiftUI, ink: AnyShapeStyle(.chromeTertiary)), name, dark: dark),
                    "chromeTertiary on \(bgName) in \(mode)")
                let secondary = try #require(Self.drawn(Swatch(ground: swiftUI), name, dark: dark))
                Self.log("\(mode) ratio drawn chromeTertiary on \(bgName): \(Self.ratio(ink, ground))")
                #expect(
                    Contrast.ratio(ink, ground) >= 4.5,
                    "chromeTertiary on \(bgName) in \(mode): \(Self.ratio(ink, ground))")
                #expect(Contrast.ratio(ink, ground) < Contrast.ratio(secondary, ground))
            }
        }
        // The system's `.tertiary`, which it drew before, is far under it.
        let white = try #require(Self.drawn(Rectangle().fill(Color.windowBackground), .aqua, dark: false))
        let old = try #require(
            Self.drawn(Swatch(ground: .windowBackground, ink: AnyShapeStyle(.tertiary)), .aqua, dark: false))
        Self.log("light ratio drawn .tertiary on windowBackgroundColor: \(Self.ratio(old, white))")
        #expect(Contrast.ratio(old, white) < 3)
    }

    /// OPN-362: on a selected row the greys give way to the selected text's colour, as the folder
    /// icon in Settings › Integrations › Allowed folders needs: 3:1 is the bar for an icon. The
    /// colour is the accent chosen on the Mac that runs the test.
    @Test func greysOnASelectedRowCanBeSeen() throws {
        let row = Color(nsColor: .selectedContentBackgroundColor)
        for (mode, name) in Self.appearances {
            let dark = name == .darkAqua
            let ground = try #require(Self.drawn(Rectangle().fill(row), name, dark: dark))
            for level in [1, 2] {
                let style = level == 1 ? "chromeSecondary" : "chromeTertiary"
                let swatch = Swatch(ground: row, ink: AnyShapeStyle(ChromeTextStyle(level: level)))
                let before = try #require(Self.drawn(swatch, name, dark: dark))
                let selected = swatch.environment(\.backgroundProminence, .increased)
                let now = try #require(Self.drawn(selected, name, dark: dark))
                let figures = "\(Self.ratio(before, ground)) as a grey, \(Self.ratio(now, ground)) drawn"
                Self.log("\(mode) ratio \(style) on a selected row: \(figures)")
                #expect(Contrast.ratio(now, ground) >= 3, "\(style) in \(mode): \(Self.ratio(now, ground))")
            }
        }
    }

    /// D882: a skipped slide's picture fades, its number and title don't: read off the thumbnail as
    /// the slide strip draws it. The title is the last line of ink.
    @Test func aSkippedSlidesTitleCanBeRead() throws {
        let h = CanvasHarness(model: launchPlanDocument())
        h.controller.startPresent()
        let slides = h.controller.slides
        var skipped = try #require(slides.last)
        skipped.skipped = true
        let strip = SlideStripView(controller: h.controller, state: PresentState(index: 0), slides: slides)
        for (mode, slide) in [("shown", slides[slides.count - 1]), ("skipped", skipped)] {
            let bands = try WidgetAndBadgeTests.bands(strip.thumb(slide, 1).environment(\.colorScheme, .light))
            let title = try #require(bands.last)
            Self.log("light ratio of a \(mode) slide's title: \(String(format: "%.2f:1", title))")
            #expect(title >= 4.5, "\(mode): \(title):1")
        }
    }
}
