import CoreGraphics
import Foundation
import Testing

@testable import NexusCore
@testable import NexusLayout

/// Each routing case's lines, exactly: `RouteGoldens/<case>.txt` holds every corner and label
/// centre, in both directions, so a line that moves by half a point is a change to review
/// (OPN-147). `REGENERATE_GOLDENS=1` writes them again, and fails, since nothing was compared.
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

    /// What a rule check's "!" adds to the right of a label's chip (`Scene.flagWidth`), which the
    /// scene asks the router for as a chip that much wider.
    static let flag: CGFloat = 18

    static let cases: [Case] = [
        Case("straight", ["a b"]),
        Case("oneTurn", ["a b", "a c"]),
        Case("pastARank", ["a b", "b c", "a c"]),
        Case("fanOut", ["a b", "a c", "a d", "a e", "a f"]),
        Case("fanIn", ["a f", "b f", "c f", "d f", "e f"]),
        Case("parallel", ["a b", "a b", "a b"]),
        Case("parallelBothWays", ["a b", "a b", "a b", "b a"]),
        Case("crossed", ["a d", "b c", "a c", "b d"]),
        Case("backDirect", ["a b", "b c", "c a"]),
        Case("backLoop", ["a b", "b c", "c a"]) { g, _ in g.options.feedback = .loop },
        Case("fixedPorts", ["a c", "b c", "b c"], sizes: ["c": CGSize(width: 150, height: 150)]) { _, l in
            l[0].toPort = 110
            l[1].toPort = 40.5
        },
        Case("caption", ["a b", "b c", "a c"]) { g, _ in g.options.clearance = ["b": (before: 30, after: 12)] },
        Case("labelMiddle", ["a b", "a c"], labels: [0: (70, 0.5)]),
        Case("labelFlagged", ["a b", "a c"], labels: [0: (70 + flag, 0.5), 1: (70, 0.5)]),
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

    /// What no layout makes, or not on purpose: nodes placed by hand and handed to the router,
    /// the crowded and faulty cases of `RankRouterTests`.
    struct Placed {
        var name: String
        var graph: RankedGraph
        var feedback: [RankRouter.Feedback] = [.direct]
        /// The gaps between the ranks, when they aren't as wide as the plan asks.
        var gap: CGFloat?
    }

    static let placed: [Placed] = {
        let ten = (0..<10).map { "s\($0)" }
        var full = RankedGraph(
            [ten.enumerated().map { ($1, CGFloat($0) * 150 - 675) }, [("m1", -324), ("m2", 324)], [("t", 0)]],
            ten.map { ($0, "t") })
        for i in full.boxes.indices {
            if full.boxes[i].rank == 1 { full.boxes[i].size = 600 }
            if full.boxes[i].id == "t" { full.boxes[i].size = 300 }
        }
        let eight = (0..<8).map { "t\($0)" }
        let narrow = RankedGraph(
            [[("a", -400), ("b", 1450)], eight.enumerated().map { ($1, CGFloat($0) * 150) }],
            eight.map { ($0 < "t4" ? "b" : "a", $0) })
        let wall = { (p: String) in (0..<9).map { ("\(p)\($0)", CGFloat($0) * 100 - 400) } }
        let walled = RankedGraph(
            [wall("a"), wall("b"), wall("c"), wall("d")],
            [("a4", "d4"), ("d4", "a4"), ("a4", "c4"), ("b4", "d4"), ("a3", "d5")])
        return [
            Placed(name: "fullGap", graph: full),
            Placed(name: "narrowedChannel", graph: narrow, gap: 40),
            Placed(
                name: "overlappingNodes",
                graph: RankedGraph([[("a", 0)], [("b", -30), ("c", 40)], [("d", 0)]], [("a", "d")])),
            Placed(
                name: "touchingNodes",
                graph: RankedGraph([[("a", 0)], [("b", -50), ("c", 50)], [("d", 0)]], [("a", "d")])),
            Placed(name: "walledIn", graph: walled, feedback: [.direct, .loop]),
            Placed(
                name: "sameRank", graph: RankedGraph([[("a", 0), ("b", 200)]], [("a", "b"), ("b", "a")]),
                feedback: [.direct, .loop]),
            Placed(
                name: "unknownEnds",
                graph: RankedGraph(
                    [[("a", 0)], [("b", 0), ("c", 200)]],
                    [("a", "b"), ("nowhere", "b"), ("a", "nowhere"), ("x", "x"), ("a", "c")])),
        ]
    }()

    static func number(_ x: CGFloat) -> String { x == x.rounded() ? "\(Int(x))" : "\(Double(x))" }
    static func point(_ p: CGPoint) -> String { "\(number(p.x)),\(number(p.y))" }
    static func line(_ l: RankRouter.Link, _ route: Route?) -> String {
        guard let route else { return "  \(l.from) to \(l.to): no route\n" }
        var out = "  \(l.from) to \(l.to): \(route.points.map(point).joined(separator: " "))"
        if let label = route.label { out += ", label \(point(label))\(route.labelIsCrowded ? " crowded" : "")" }
        return out + "\n"
    }

    static func text(_ c: Placed) -> String {
        var out = ""
        for (d, name) in [(GraphLayout.Direction.right, "right"), (.down, "down")] {
            for feedback in c.feedback {
                let r = c.graph.routed(d, feedback: feedback, gapOf: { c.gap ?? $0 })
                out += "\(name)\(c.feedback.count > 1 ? ", \(feedback)" : "")\n"
                for (id, box) in r.rects { out += "  \(id) \(point(CGPoint(x: box.midX, y: box.midY)))\n" }
                for l in c.graph.links { out += line(l, r.routes[l.id]) }
            }
        }
        return out
    }

    static func text(_ c: Case) -> String {
        var out = ""
        for (d, name) in [(GraphLayout.Direction.right, "right"), (.down, "down")] {
            var g = c.graph
            g.options.direction = d
            let r = GraphLayout.layout(
                nodes: g.sizes, order: g.order, edges: g.edges, links: c.links, options: g.options)
            out += "\(name)\n"
            for id in g.order { out += "  \(id) \(point(r.frames[id]!.center))\n" }
            for l in c.links { out += line(l, r.routes[l.id]) }
        }
        return out
    }

    @Test func everyCaseIsAsItWas() throws {
        let isNew = ProcessInfo.processInfo.environment["REGENERATE_GOLDENS"] == "1"
        if isNew { try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true) }
        let all = Self.cases.map { ($0.name, Self.text($0)) } + Self.placed.map { ($0.name, Self.text($0)) }
        #expect(Set(all.map(\.0)).count == all.count)
        for (name, now) in all {
            let file = Self.folder.appending(path: "\(name).txt")
            if isNew {
                try now.write(to: file, atomically: true, encoding: .utf8)
                continue
            }
            let was = try String(contentsOf: file, encoding: .utf8)
            #expect(now == was, "\(name)")
        }
        if isNew { Issue.record("The route goldens were regenerated and nothing was compared. Run again without it.") }
        // And none is left over from a case that is gone.
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path).filter {
            $0.hasSuffix(".txt")
        }
        #expect(Set(files) == Set(all.map { "\($0.0).txt" }))
    }
}
