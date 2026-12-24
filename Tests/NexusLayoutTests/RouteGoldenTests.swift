import CoreGraphics
import Foundation
import Testing

@testable import NexusCore
@testable import NexusLayout

/// Each routing case's lines, exactly: `RouteGoldens/<case>.txt` holds every corner and label
/// centre, in both directions, so a line that moves by half a point is a change to review
/// (OPN-147). `REGENERATE_GOLDENS=1` writes them again.
@Suite struct RouteGoldenTests {
    typealias Graph = GraphRoutingTests.Graph

    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "RouteGoldens")

    struct Case {
        var name: String
        var graph: Graph
        var links: [RankRouter.Link]

        /// `edges` as "a b"; labels by the edge's place, with their widths and where along the
        /// line they want to be.
        init(
            _ name: String, _ edges: [String], sizes: [NodeID: CGSize] = [:], labels: [Int: (CGFloat, CGFloat)] = [:],
            then change: (inout Graph, inout [RankRouter.Link]) -> Void = { _, _ in }
        ) {
            self.name = name
            let pairs = edges.map { e in
                let ends = e.split(separator: " ").map { NodeID(String($0)) }
                return (ends[0], ends[1])
            }
            var order: [NodeID] = []
            for (a, b) in pairs { for id in [a, b] where !order.contains(id) { order.append(id) } }
            graph = Graph(order, pairs)
            for (id, size) in sizes { graph.sizes[id] = size }
            graph.options.rankGap = 80
            links = graph.links
            for (i, (width, at)) in labels {
                links[i].label = CGSize(width: width, height: 22)
                links[i].labelAt = at
            }
            change(&graph, &links)
        }
    }

    static let cases: [Case] = [
        Case("straight", ["a b"]),
        Case("oneTurn", ["a b", "a c"]),
        Case("pastARank", ["a b", "b c", "a c"]),
        Case("fanOut", ["a b", "a c", "a d", "a e", "a f"]),
        Case("fanIn", ["a f", "b f", "c f", "d f", "e f"]),
        Case("parallel", ["a b", "a b", "a b"]),
        Case("crossed", ["a d", "b c", "a c", "b d"]),
        Case("backDirect", ["a b", "b c", "c a"]),
        Case("backLoop", ["a b", "b c", "c a"]) { g, _ in g.options.feedback = .loop },
        Case("fixedPorts", ["a c", "b c", "b c"], sizes: ["c": CGSize(width: 150, height: 150)]) { _, l in
            l[0].toPort = 110
            l[1].toPort = 40.5
        },
        Case("caption", ["a b", "b c", "a c"]) { g, _ in g.options.clearance = ["b": (before: 30, after: 12)] },
        Case("labelMiddle", ["a b", "a c"], labels: [0: (70, 0.5)]),
        Case("labelStart", ["a b", "b c", "a c"], labels: [2: (60, 0.22)]),
        Case("labelEnd", ["a b", "b c", "a c"], labels: [2: (60, 0.78)]),
        Case("labelWide", ["a b", "b c"], labels: [0: (190, 0.5)]),
        Case(
            "labelsFanIn", ["a f", "b f", "c f", "d f"], sizes: ["f": CGSize(width: 180, height: 140)],
            labels: [0: (50, 0.5), 1: (90, 0.5), 2: (64, 0.5), 3: (40, 0.5)]),
        Case("labelsBothWays", ["a b", "b a"], labels: [0: (44, 0.22), 1: (58, 0.22)]),
        Case(
            "labelsCrowded", ["a b", "a b", "a b", "a b", "a b"],
            labels: [0: (150, 0.5), 1: (150, 0.5), 2: (150, 0.5), 3: (150, 0.5), 4: (150, 0.5)]),
    ]

    static func text(_ c: Case) -> String {
        func number(_ x: CGFloat) -> String { x == x.rounded() ? "\(Int(x))" : "\(Double(x))" }
        func point(_ p: CGPoint) -> String { "\(number(p.x)),\(number(p.y))" }
        var out = ""
        for (d, name) in [(GraphLayout.Direction.right, "right"), (.down, "down")] {
            var g = c.graph
            g.options.direction = d
            let r = GraphLayout.layout(
                nodes: g.sizes, order: g.order, edges: g.edges, links: c.links, options: g.options)
            out += "\(name)\n"
            for id in g.order { out += "  \(id) \(point(r.frames[id]!.center))\n" }
            for l in c.links {
                guard let route = r.routes[l.id] else {
                    out += "  \(l.from) to \(l.to): no route\n"
                    continue
                }
                out += "  \(l.from) to \(l.to): \(route.points.map(point).joined(separator: " "))"
                if let label = route.label { out += ", label \(point(label))\(route.labelIsCrowded ? " crowded" : "")" }
                out += "\n"
            }
        }
        return out
    }

    @Test func everyCaseIsAsItWas() throws {
        let isNew = ProcessInfo.processInfo.environment["REGENERATE_GOLDENS"] == "1"
        if isNew { try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true) }
        #expect(Set(Self.cases.map(\.name)).count == Self.cases.count)
        for c in Self.cases {
            let file = Self.folder.appending(path: "\(c.name).txt")
            let now = Self.text(c)
            if isNew { try now.write(to: file, atomically: true, encoding: .utf8) }
            let was = try String(contentsOf: file, encoding: .utf8)
            #expect(now == was, "\(c.name)")
        }
        // And none is left over from a case that is gone.
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path).filter {
            $0.hasSuffix(".txt")
        }
        #expect(Set(files) == Set(Self.cases.map { "\($0.name).txt" }))
    }
}
