import CoreGraphics
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene

/// The bounds of a scene or a layout don't depend on the order a dictionary hands its
/// values over (OPN-328): Swift varies that order from one launch to the next, and a chain
/// of `CGRect.union` rounded an edge a hair either side of an integer, so the same document
/// exported an image one pixel wider or narrower (the fishbone starter, 1376 vs 1377 px).
@MainActor
@Suite(.serialized) struct StableBoundsTests {
    /// A deterministic generator, so a failure replays.
    struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The same entries in another iteration order: inserted shuffled into storage of
    /// another capacity, so they land in other buckets.
    static func reordered<V>(_ d: [NodeID: V], _ rng: inout SplitMix64, trial: Int) -> [NodeID: V] {
        var out = [NodeID: V](minimumCapacity: d.count + trial * 3)
        for (k, v) in d.shuffled(using: &rng) { out[k] = v }
        return out
    }

    static func bits(_ r: CGRect) -> [UInt64] {
        [r.origin.x, r.origin.y, r.size.width, r.size.height].map { UInt64($0.bitPattern) }
    }

    /// Every starter's scene bounds, and the layout bounds over its frames, come out
    /// bit-identical however its nodes are ordered. The fishbone starters' cause spacing
    /// divides by count + 1, so their edges aren't round binary values; they get 400 orders
    /// each (on next/0.6, ishikawa's scene bounds took two values over 300), the rest 40.
    @Test func boundsDoNotDependOnIterationOrder() throws {
        var rng = SplitMix64(state: 328)
        var checked = 0
        var orderDependent: [String] = []
        for s in StarterLibrary.all {
            let h = CanvasHarness(model: s.document(), width: 880, height: 560)
            let scene = h.controller.scene
            let frames = scene.nodes.mapValues(\.frame)
            // A cell for every other node, offset off its centre, as matrices and tree
            // tables carry.
            var cells: [NodeID: LayoutCell] = [:]
            for (i, (id, f)) in frames.sorted(by: { $0.key < $1.key }).enumerated() where i % 2 == 0 {
                cells[id] = LayoutCell(
                    kind: .tableCell,
                    rect: CGRect(x: -f.size.width / 3, y: -f.size.height / 7, width: 41.3, height: 17.9))
            }
            let want = (
                scene: Self.bits(scene.bounds),
                result: Self.bits(LayoutResult(frames: frames).bounds),
                graph: Self.bits(GraphLayout.Result(frames: frames).bounds),
                local: Self.bits(LocalLayout(frames: frames, cells: cells).bbox)
            )
            for trial in 1...(s.type == "fishbone" ? 400 : 40) {
                var shuffled = scene
                shuffled.nodes = Self.reordered(scene.nodes, &rng, trial: trial)
                let f = Self.reordered(frames, &rng, trial: trial)
                let c = Self.reordered(cells, &rng, trial: trial)
                let got = (
                    scene: Self.bits(shuffled.bounds),
                    result: Self.bits(LayoutResult(frames: f).bounds),
                    graph: Self.bits(GraphLayout.Result(frames: f).bounds),
                    local: Self.bits(LocalLayout(frames: f, cells: c).bbox)
                )
                if got.scene != want.scene { orderDependent.append("\(s.id) Scene.bounds trial \(trial)") }
                if got.result != want.result { orderDependent.append("\(s.id) LayoutResult.bounds trial \(trial)") }
                if got.graph != want.graph { orderDependent.append("\(s.id) GraphLayout.Result.bounds trial \(trial)") }
                if got.local != want.local { orderDependent.append("\(s.id) LocalLayout.bbox trial \(trial)") }
                checked += 1
            }
        }
        #expect(checked > 100 * 40)
        #expect(orderDependent.isEmpty, "\(orderDependent.count) order-dependent: \(orderDependent.prefix(20))")
    }

    /// Rectangles with fractional edges, as many as a large map has, in any order: the
    /// shared helper gives the same bits, and the same box `CGRect.union` encloses.
    @Test func fractionalRectsInAnyOrder() {
        var rng = SplitMix64(state: 1377)
        let rects = (0..<500).map { i in
            CGRect(
                x: Double(Int.random(in: -4000...4000, using: &rng)) / 7 + 0.1 * Double(i),
                y: Double(Int.random(in: -4000...4000, using: &rng)) / 11,
                width: Double(Int.random(in: 1...900, using: &rng)) / 3,
                height: Double(Int.random(in: 1...300, using: &rng)) / 9)
        }
        let want = CGRect.enclosing(rects)
        for _ in 0..<200 {
            #expect(Self.bits(CGRect.enclosing(rects.shuffled(using: &rng))) == Self.bits(want))
        }
        let unioned = rects.reduce(CGRect.null) { $0.union($1) }
        #expect(abs(want.minX - unioned.minX) < 1e-9 && abs(want.maxX - unioned.maxX) < 1e-9)
        #expect(abs(want.minY - unioned.minY) < 1e-9 && abs(want.maxY - unioned.maxY) < 1e-9)
        // Null rectangles are skipped, as `union` skips them; empty ones count.
        #expect(CGRect.enclosing([]).isNull)
        #expect(CGRect.enclosing([.null, .null]).isNull)
        #expect(
            CGRect.enclosing([.null, CGRect(x: 3, y: 4, width: 0, height: 0)])
                == CGRect(x: 3, y: 4, width: 0, height: 0))
        #expect(
            CGRect.enclosing([CGRect(x: 0, y: 0, width: 1, height: 1), CGRect(x: 5, y: 5, width: -2, height: -2)])
                == CGRect(x: 0, y: 0, width: 5, height: 5))
    }
}
