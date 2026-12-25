import AppKit
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene

/// Temporary: prints each boundary diagram that moves, before and after, for the contact sheet.
@MainActor
@Suite(.serialized) struct ZZSheet {
    static func png(_ c: NexusCore.Canvas) -> Data? {
        let h = CanvasHarness(model: DocumentModel(canvases: [c]), width: 880, height: 560)
        h.host.canvasView.fitToWindow()
        return h.renderOffscreen(scale: 1)?.representation(using: .png, properties: [:])
    }

    @Test func zzTimes() {
        defer { BoundaryBands.isOff = false }
        for (name, c) in [
            ("c4", RouteSamples.largeWithBoundaries()),
            ("network", RouteSamples.largeWithBoundaries("networkDiagram", kind: "link")),
        ] {
            for round in 0..<3 {
                for off in [true, false] {
                    BoundaryBands.isOff = off
                    let controller = CanvasController(store: DocumentStore(model: DocumentModel(canvases: [c])))
                    let target = c.nodes[c.root]!.children[3]
                    controller.select(target)
                    let clock = SuspendingClock()
                    let times = (0..<15).map { i in
                        clock.measure { controller.perform("Typing") { $0.setText(target, "Renamed \(i)") } }
                    }
                    print("TIMES \(name) \(round) \(off ? "before" : "after"): \(ms(median(times))) ms")
                }
            }
        }
    }

    @Test func zzPrint() throws {
        defer { BoundaryBands.isOff = false }
        for (name, c) in BoundaryStarterTests.diagrams() {
            var drawn: [Data] = []
            var counts: [Int] = []
            var frames: [[NodeID: CGRect]] = []
            for off in [true, false] {
                BoundaryBands.isOff = off
                let s = RouteSceneTests.scene(c)
                counts.append(BoundaryLayoutTests.crossings(s, c))
                frames.append(s.nodes.mapValues(\.frame.rect))
                drawn.append(try #require(Self.png(c)))
            }
            let isSame = frames[0] == frames[1]
            print("MOVES|\(name)|\(c.type.rawValue)|\(isSame ? "same" : "moved")|\(counts[0])|\(counts[1])")
            if isSame { continue }
            for (side, data) in zip(["before", "after"], drawn) {
                let text = Array(data.base64EncodedString())
                for i in stride(from: 0, to: text.count, by: 4_000) {
                    let piece = String(text[i..<min(i + 4_000, text.count)])
                    print("SHEET \(side)-\(name.replacing(" ", with: "_")) \(piece)")
                }
            }
        }
        // The starters' goldens that no longer match to the pixel, as the golden test draws them.
        for s in StarterContentTests.templates where s.type != .mindmap && !s.boundaries.isEmpty {
            BoundaryBands.isOff = true
            let was = StarterContentTests.render(s)?.representation(using: .png, properties: [:])
            BoundaryBands.isOff = false
            guard let now = StarterContentTests.render(s)?.representation(using: .png, properties: [:]), now != was
            else { continue }
            let text = Array(now.base64EncodedString())
            for i in stride(from: 0, to: text.count, by: 4_000) {
                print("SHEET golden-\(s.id) \(String(text[i..<min(i + 4_000, text.count)]))")
            }
        }
    }
}
