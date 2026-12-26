import CoreGraphics
import Testing

@testable import NexusCore
@testable import NexusLayout

/// Lines and boundaries in a layout by ranks (OPN-400, OPN-467, D913), on graphs whose sizes are
/// given: the numbers here are the same on every machine.
@Suite struct BoundaryRoutingTests {
    typealias Graph = GraphRoutingTests.Graph

    /// A graph and which nodes are in each of its boundaries.
    struct Diagram {
        var graph = Graph()
        var inside: [Set<NodeID>] = []

        /// Puts a boundary round `nodes`; ones round others come before those.
        mutating func surround(_ nodes: [NodeID]) {
            inside.append(Set(nodes))
        }

        /// The boundaries as the scene hands them over: 14 points round their nodes, 12 more for each
        /// boundary inside, and 16 for a title before them across a flow to the right, or before
        /// their first rank in one that runs down.
        mutating func finish() {
            let down = graph.options.direction == .down
            graph.options.boundaries = inside.map { nodes in
                let level = inside.count { $0.count < nodes.count && $0.isSubset(of: nodes) }
                let pad = 14 + 12 * CGFloat(level)
                return GraphLayout.Boundary(
                    nodes: graph.order.filter(nodes.contains), across: (down ? pad : pad + 16, pad),
                    along: (down ? pad + 16 : pad, pad))
            }
        }

        func layout(routed: Bool) -> GraphLayout.Result { graph.layout(routed: routed) }

        func boxes(_ r: GraphLayout.Result) -> [CGRect] {
            let down = graph.options.direction == .down
            return graph.options.boundaries.map { b in
                let nodes = CGRect.enclosing(b.nodes.map { r.frames[$0]!.rect })
                let (x, y) = down ? (b.across, b.along) : (b.along, b.across)
                return CGRect(
                    x: nodes.minX - x.before, y: nodes.minY - y.before, width: nodes.width + x.before + x.after,
                    height: nodes.height + y.before + y.after)
            }
        }

        /// How many times a line goes through a boundary neither of its ends is in: its route, or the
        /// straight line between its nodes where nothing is routed.
        func through(_ r: GraphLayout.Result) -> Int {
            let boxes = boxes(r)
            var count = 0
            for (i, (a, b)) in graph.edges.enumerated() where a != b {
                let points = r.routes["e\(i)"]?.points ?? [r.frames[a]!.center, r.frames[b]!.center]
                for (nodes, box) in zip(inside, boxes) where !nodes.contains(a) && !nodes.contains(b) {
                    if zip(points, points.dropFirst()).contains(where: { passes($0, $1, box) }) { count += 1 }
                }
            }
            return count
        }
    }

    static func passes(_ a: CGPoint, _ b: CGPoint, _ box: CGRect) -> Bool {
        var (from, to) = (CGFloat(0), CGFloat(1))
        for (p, d, low, high) in [(a.x, b.x - a.x, box.minX, box.maxX), (a.y, b.y - a.y, box.minY, box.maxY)] {
            if d == 0 {
                if p <= low || p >= high { return false }
            } else {
                from = max(from, min((low - p) / d, (high - p) / d))
                to = min(to, max((low - p) / d, (high - p) / d))
            }
        }
        return from < to
    }

    /// 6 to 20 nodes in up to five boundaries, some with another inside.
    static func random(_ rng: inout RouteRandom, _ direction: GraphLayout.Direction) -> Diagram {
        var d = Diagram()
        let n = Int.random(in: 6...20, using: &rng)
        d.graph = GraphRoutingTests.random(nodes: n, extra: Int.random(in: 0...n / 2, using: &rng), &rng)
        d.graph.options.direction = direction
        d.graph.options.rankGap = 96
        let groups = Int.random(in: 2...5, using: &rng)
        var members: [[NodeID]] = Array(repeating: [], count: groups + 1)
        for id in d.graph.order { members[Int.random(in: 0...groups, using: &rng)].append(id) }
        for nodes in members.dropFirst() where !nodes.isEmpty {
            d.surround(nodes)
            let some = nodes.filter { _ in Bool.random(using: &rng) }
            if some.count < nodes.count, !some.isEmpty, Bool.random(using: &rng) { d.surround(some) }
        }
        d.finish()
        return d
    }

    /// A node on the very line a box's side is on isn't beside the box, a rounding error from inside it:
    /// it stands clear along the flow. Seeded graphs whose sides line up: nodes all of one size, in boxes
    /// that reach as far past them as the next node is.
    @Test func noNodeTouchesABoundaryItIsNotIn() {
        for direction in [GraphLayout.Direction.right, .down] {
            var rng = RouteRandom(state: 400)
            var touching: [String] = []
            for i in 0..<1_000 {
                var d = Self.random(&rng, direction)
                for id in d.graph.order { d.graph.sizes[id] = CGSize(width: 120, height: 48) }
                for b in d.graph.options.boundaries.indices {
                    // As wide as the gap beside a node, and higher than the gap between ranks.
                    d.graph.options.boundaries[b].across = (d.graph.options.nodeGap, d.graph.options.nodeGap)
                    d.graph.options.boundaries[b].along = (d.graph.options.rankGap + 20, d.graph.options.rankGap + 20)
                }
                let r = d.layout(routed: false)
                for (b, (nodes, box)) in zip(d.inside, d.boxes(r)).enumerated() {
                    for id in d.graph.order where !nodes.contains(id) {
                        let f = r.frames[id]!.rect
                        // Beside the box's own ranks it may stand as near as a node may to another.
                        let own = CGRect.enclosing(nodes.map { r.frames[$0]!.rect })
                        let isBeside =
                            direction == .down
                            ? f.minY < own.maxY && f.maxY > own.minY : f.minX < own.maxX && f.maxX > own.minX
                        if isBeside { continue }
                        if min(f.maxX, box.maxX) - max(f.minX, box.minX) > -0.25,
                            min(f.maxY, box.maxY) - max(f.minY, box.minY) > -0.25
                        {
                            touching.append("\(i): \(id.rawValue) on boundary \(b)")
                        }
                    }
                }
            }
            #expect(touching.isEmpty, "\(direction), \(touching.count): \(touching.prefix(5))")
        }
    }

    /// How often straight lines go through boundaries on 300 seeded graphs each way (OPN-467). Exactly
    /// what it is today; with orders chosen by length alone it was 1,284 and 1,355.
    @Test func fewLinesGoThroughBoundaries() {
        for (direction, most) in [(GraphLayout.Direction.right, 1_100), (.down, 1_112)] {
            var rng = RouteRandom(state: 467)
            var count = 0
            for _ in 0..<300 {
                let d = Self.random(&rng, direction)
                count += d.through(d.layout(routed: false))
            }
            print("lines through boundaries, \(direction): \(count)")
            #expect(count <= most, "\(direction)")
        }
    }

    /// A line past a boundary goes beside its box, not through it, though the straight way is free of
    /// nodes: the boundary's nodes stand to either side of it.
    @Test func aLineGoesRoundABoundaryItPasses() throws {
        for direction in [GraphLayout.Direction.right, .down] {
            var d = Diagram()
            // a to e, past the ranks of b, c and d; l and r on either side in each, all in one boundary.
            d.graph = Graph(
                ["a", "l1", "r1", "l2", "r2", "e"],
                [("a", "l1"), ("a", "r1"), ("l1", "l2"), ("r1", "r2"), ("l2", "e"), ("r2", "e"), ("a", "e")])
            d.graph.options.direction = direction
            d.graph.options.nodeGap = 90
            d.surround(["l1", "r1", "l2", "r2"])
            d.finish()
            let r = d.layout(routed: true)
            let box = d.boxes(r)[0]
            let route = try #require(r.routes["e6"])
            #expect(isRightAngled(route))
            #expect(
                !zip(route.points, route.points.dropFirst()).contains { Self.passes($0, $1, box) },
                "\(direction): \(route.points) and \(box)")
            // The boundary's own lines still go straight in.
            #expect(r.routes["e2"]?.points.count == 2)
            // Without the boundary it goes between the two.
            var without = d
            without.graph.options.boundaries = []
            let plain = try #require(without.layout(routed: true).routes["e6"])
            #expect(zip(plain.points, plain.points.dropFirst()).contains { Self.passes($0, $1, box) }, "\(direction)")
        }
    }

    /// Between two nodes on either side of a boundary that spans both their ranks no way that goes with
    /// the flow is free of it: the line crosses it once, straight.
    @Test func aLineBetweenTheSidesCrossesOnce() throws {
        for direction in [GraphLayout.Direction.right, .down] {
            var d = Diagram()
            d.graph = Graph(
                ["s", "a", "m1", "z", "b", "m2", "y"],
                [("s", "a"), ("s", "m1"), ("s", "z"), ("a", "b"), ("m1", "m2"), ("z", "y"), ("a", "y")])
            d.graph.options.direction = direction
            d.surround(["m1", "m2"])
            d.finish()
            let r = d.layout(routed: true)
            let box = d.boxes(r)[0]
            let route = try #require(r.routes["e6"])
            let crossing = zip(route.points, route.points.dropFirst()).filter { Self.passes($0, $1, box) }
            #expect(crossing.count == 1, "\(direction): \(route.points)")
            // Across the flow, from one side to the other.
            if let (a, b) = crossing.first {
                #expect(direction == .down ? a.y == b.y : a.x == b.x)
                #expect(
                    direction == .down
                        ? min(a.x, b.x) < box.minX && max(a.x, b.x) > box.maxX
                        : min(a.y, b.y) < box.minY && max(a.y, b.y) > box.maxY)
            }
        }
    }

    /// A line past a chain of `ranks` nodes, `size` giving each one's half width, with a boundary round the
    /// middle one that reaches further out than the line would run.
    static func pastAChain(_ ranks: Int, size: (Int) -> Int) -> RankPlanner {
        let nodes = (0..<ranks).map { i in
            let half = CGFloat(size(i))
            return RankRouter.Node(id: NodeID("n\(i)"), rank: i, across: -half...half)
        }
        let planner = RankPlanner(
            nodes: nodes, links: [RankRouter.Link(id: "l", from: "n0", to: NodeID("n\(ranks - 1)"))],
            ends: [0, ranks - 1], options: RankRouter.Options(direction: .right, rankGap: 96))
        let scratch = RankScratch()
        var owner = Array(repeating: -1, count: ranks)
        owner[ranks / 2] = 0
        let far = 2 * (0..<ranks).map(size).max()! + 200
        planner.boundaries = RankRouter.Boundaries(
            count: 1, owner: scratch.copy(owner), parent: scratch.copy([-1]), first: scratch.copy([ranks / 2]),
            last: scratch.copy([ranks / 2]), low: scratch.copy([-far]), high: scratch.copy([far]),
            before: scratch.copy([28]), after: scratch.copy([28]), byLow: scratch.copy([0]), scratch: scratch)
        planner.run()
        return planner
    }

    /// The way round a boundary for a line past a thousand ranks is found in little memory: what is kept for
    /// each rank is only the places the line could be at.
    @Test func aLongWayRoundTakesLittleRoom() {
        let planner = Self.pastAChain(1_000) { _ in 60 }
        #expect(planner.count == 1 && planner.steps[0] == 999)
        #expect(abs(planner.place[planner.first[0] + 500]) >= 320 + RankRouter.boxMargin, "it goes round")
        print("numbers for a line past 1,000 ranks: \(planner.scratch.taken)")
        #expect(planner.scratch.taken < 500_000)
    }

    /// Past still more ranks, each with other places to be at, there is a limit: the line stays where it would
    /// be without the boundary.
    @Test func aLineWithTooManyWaysRoundStays() {
        let planner = Self.pastAChain(3_000) { 60 + $0 }
        let places = (1...2_998).map { planner.place[planner.first[0] + $0] }
        #expect(abs(places[1_499]) < 2 * 3_059 + 200, "it isn't taken round")
        #expect(places.enumerated().allSatisfy { abs($1) >= 2 * (61 + $0) }, "it keeps off the nodes")
        print("numbers for a line past 3,000 ranks: \(planner.scratch.taken)")
        #expect(planner.scratch.taken < 3 * RankPlanner.mostPlaces)
    }

    /// Routed graphs keep the routing gate with boundaries in them.
    @Test func linesStillKeepOffNodesAndEachOther() {
        for direction in [GraphLayout.Direction.right, .down] {
            var rng = RouteRandom(state: 416)
            var same = 0
            for i in 0..<300 {
                let d = Self.random(&rng, direction)
                let r = d.layout(routed: true)
                #expect(r.routes.count == d.graph.edges.count, "\(direction) \(i)")
                #expect(r.routes.values.allSatisfy { isRightAngled($0) }, "\(direction) \(i)")
                let report = audit(r.routes, d.graph.links, GraphRoutingTests.rects(r, d.graph.order))
                #expect(report.throughNodes.isEmpty && report.shared.isEmpty, "\(direction) \(i): \(report)")
                if d.through(r) == 0 { same += 1 }
            }
            print("graphs with no line through a boundary, \(direction): \(same) of 300")
        }
    }
}
