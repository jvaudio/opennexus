import CoreGraphics
import Foundation
import Testing

@testable import NexusCore
@testable import NexusLayout

@Suite struct GraphFramesTests {
    static func bits(_ xs: [CGFloat]) -> [UInt64] { xs.map { UInt64($0.bitPattern) } }

    /// A layout that isn't given links places every starter where it did before it could
    /// route them, to the bit (D777: routing changes no canvas whose type doesn't ask for it).
    @Test func withoutLinksNothingMoves() throws {
        if ProcessInfo.processInfo.environment["REGENERATE_GOLDENS"] == "1" { try GraphFixture.regenerate() }
        let all = try GraphFixture.all()
        #expect(Set(all.map(\.type)) == ["flowchart", "swimlane", "architecture", "dfd", "threatModel"])
        for g in all {
            let r = GraphLayout.layout(nodes: g.sizes, order: g.order, edges: g.edges, options: g.options)
            #expect(g.frames.count == g.order.count && r.frames.count == g.order.count)
            for id in g.order {
                guard let a = r.frames[id], let b = g.frames[id] else { continue }
                #expect(
                    Self.bits([a.center.x, a.center.y]) == Self.bits([b.center.x, b.center.y]) && a == b,
                    "\(g.name) \(id): \(a.center), was \(b.center)")
            }
            #expect(
                r.bands.map { Self.bits([$0.origin.x, $0.origin.y, $0.width, $0.height]) }
                    == g.bands.map { Self.bits([$0.origin.x, $0.origin.y, $0.width, $0.height]) }, "\(g.name): bands")
        }
    }
}
