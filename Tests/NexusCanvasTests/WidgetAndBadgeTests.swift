import AppKit
import Foundation
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusTheme
@testable import NexusWidgetsUI

/// OPN-64: the Mac's Settings › Export › Watermark row keeps text at 4.5:1 (M47b drew its
/// "Never" as a white badge on the system green, 2.2:1), and the Inbox widget's content
/// fits the Mac's widget frame in both sizes (M47c: five ideas ran 178 points into 138).
@MainActor
struct WidgetAndBadgeTests {
    /// The widget's content area on the Mac: 170 points tall less WidgetKit's 16-point
    /// margins, as the widget snapshot (`IntegrationSnapshotTests`) frames it.
    static let contentHeight: CGFloat = 170 - 32

    /// A view's height at its ideal size for a width, as `ImageRenderer` lays it out.
    static func height(_ view: some View, width: CGFloat) -> CGFloat {
        let r = ImageRenderer(content: view)
        r.proposedSize = ProposedViewSize(width: width, height: nil)
        return r.cgImage.map { CGFloat($0.height) / r.scale } ?? 0
    }

    @Test func theInboxWidgetFitsItsFrame() {
        let full = WidgetSnapshot(
            inbox: [
                "A/B test the pricing page with annual plans first", "Webhook retries with backoff and jitter",
                "Annual plan copy for the checkout", "Onboarding checklist", "Dark mode for the docs site",
                "Ask support about refunds", "Status page",
            ], inboxCount: 12, recents: [])
        let capture = URL(string: "opennexus://inbox/add")!
        // Small (170 wide) and medium (364 wide) less the margins.
        for (width, compact) in [(170 - 32, true), (364 - 32, false)] as [(CGFloat, Bool)] {
            for snap in [full, WidgetSnapshot(inbox: [], inboxCount: 0, recents: []), nil] {
                let mac = Self.height(InboxWidgetView(snapshot: snap, compact: compact), width: width)
                #expect(mac > 40 && mac <= Self.contentHeight, "\(width) wide: \(mac) points")
            }
        }
        let withTile = Self.height(InboxWidgetView(snapshot: full, compact: false, capture: capture), width: 364 - 32)
        #expect(withTile <= Self.contentHeight, "with the Capture tile: \(withTile) points")
        // What M47c measured: five ideas don't fit, so the measure would have caught it.
        let five = Self.height(InboxWidgetView(snapshot: full, compact: false).list(shown: 5), width: 364 - 32)
        #expect(five > Self.contentHeight, "five ideas: \(five) points")
    }

    /// Ink in a rendered view, a band of rows at a time (top to bottom): each band's highest
    /// contrast against the background, which is the corner pixel. Read from a copy redrawn in
    /// sRGB: a picture with only greys in it is a grey image, which `colorAt` reads at another
    /// gamma, so greys on white came out lower than they are (OPN-362).
    static func bands(_ view: some View) throws -> [Double] {
        let r = ImageRenderer(content: view.padding(8).background(Color.controlBackground))
        r.scale = 2
        let rep = NSBitmapImageRep(cgImage: try #require(r.cgImage))
        let pixels = try #require(ImageDiff.rgba(rep))
        func rgba(_ x: Int, _ y: Int) -> RGBA {
            let c = pixels[((y * rep.pixelsWide + x) * 4)...].prefix(4).map { Double($0) / 255 }
            return RGBA(r: c[0], g: c[1], b: c[2], a: c[3])
        }
        let bg = rgba(0, 0)
        var bands: [Double] = []
        var inBand = false
        for y in 0..<rep.pixelsHigh {
            var best = 1.0
            for x in 0..<rep.pixelsWide { best = max(best, Contrast.ratio(rgba(x, y), bg)) }
            if best > 1.3 {
                if inBand { bands[bands.count - 1] = max(bands[bands.count - 1], best) } else { bands.append(best) }
                inBand = true
            } else {
                inBand = false
            }
        }
        return bands
    }

    /// The reader itself: a grey square on the card's background has the contrast its two colours
    /// have. The figure for the system's `.secondary`, which OPN-64 gave as 3.1:1, goes to the log.
    @Test func bandsReadGreysAsTheyAre() throws {
        let ground = try #require(SecondaryTextContrastTests.resolved(.controlBackgroundColor, .aqua))
        for white in [0.36, 0.43, 0.5] {
            let square = Rectangle().fill(Color(white: white)).frame(width: 20, height: 20)
            let read = try Self.bands(square.environment(\.colorScheme, .light))
            let real = Contrast.ratio(RGBA(r: white, g: white, b: white, a: 1), ground)
            #expect(read.count == 1 && abs((read.first ?? 0) - real) < 0.1, "\(white): \(read), really \(real)")
        }
        let system = Rectangle().fill(.secondary).frame(width: 20, height: 20)
        let old = try Self.bands(system.environment(\.colorScheme, .light))
        print("SECONDARY-CONTRAST a Settings row's old grey, read right: \(old)")
    }

    @Test func theWatermarkRowMeetsTheContrastBar() throws {
        let row = try #require(SettingsSchema.allRows.first { $0.2.key == "export.watermark" }?.2)
        let view = RowView(row: row, prefs: .isolated(), availability: .ready, onAction: { _ in })
        // The title, then "Never" under it, each at 4.5:1 at least.
        let title = try Self.bands(view.titleBlock.frame(width: 240, alignment: .leading))
        #expect(title.count == 2, "\(title)")
        for (i, ratio) in title.enumerated() { #expect(ratio >= 4.5, "line \(i + 1): \(ratio):1") }
        // The value beside it: anything drawn there (a badge's fill or text) as well.
        for ratio in try Self.bands(view.control) { #expect(ratio >= 4.5, "the value: \(ratio):1") }
        // A badge as M47b drew it fails, so the measure would have caught it.
        let badge = Text("Never").font(.chrome(13, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.green))
        #expect(try Self.bands(badge).allSatisfy { $0 < 4.5 })
    }
}
