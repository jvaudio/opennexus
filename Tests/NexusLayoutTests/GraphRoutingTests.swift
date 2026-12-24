import CoreGraphics
import Testing

@testable import NexusCore
@testable import NexusLayout

/// `GraphLayout` with links: the lines it routes, and the room it makes for them (OPN-204).
@Suite struct GraphRoutingTests {
    /// A graph as `GraphLayout` takes it, and its links.
    struct Graph {
        var sizes: [NodeID: CGSize] = [:]
        var order: [NodeID] = []
        var edges: [(NodeID, NodeID)] = []
        var options = GraphLayout.Options()

        init(_ names: [NodeID] = [], size: CGSize = CGSize(width: 120, height: 50), _ edges: [(NodeID, NodeID)] = []) {
            order = names
            for n in names { sizes[n] = size }
            self.edges = edges
        }

        var links: [RankRouter.Link] {
            edges.enumerated().map { RankRouter.Link(id: "e\($0)", from: $1.0, to: $1.1) }
        }

        func layout(routed: Bool = true) -> GraphLayout.Result {
            GraphLayout.layout(
                nodes: sizes, order: order, edges: edges, links: routed ? links : [], options: options)
        }
    }

    static func rects(_ r: GraphLayout.Result, _ order: [NodeID]) -> [(NodeID, CGRect)] {
        order.compactMap { id in r.frames[id].map { (id, $0.rect) } }
    }

    /// Every link has a route with right angles that starts and ends on its nodes' edges, and
    /// none goes through a node or shares a line.
    static func expectClean(
        _ r: GraphLayout.Result, order: [NodeID], links: [RankRouter.Link], _ what: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(r.routes.count == links.count, "\(what): every link has a route", sourceLocation: sourceLocation)
        let report = audit(r.routes, links, rects(r, order))
        #expect(report.isClean, "\(what): \(report)", sourceLocation: sourceLocation)
        for l in links {
            guard let route = r.routes[l.id], let a = r.frames[l.from]?.rect, let b = r.frames[l.to]?.rect else {
                continue
            }
            #expect(isRightAngled(route), "\(what) \(l.id): \(route.points)", sourceLocation: sourceLocation)
            #expect(
                onEdge(route.points.first!, route.startSide, a) && onEdge(route.points.last!, route.endSide, b),
                "\(what) \(l.id): ends on its nodes", sourceLocation: sourceLocation)
        }
    }

    static func onEdge(_ p: CGPoint, _ side: Route.Side, _ r: CGRect) -> Bool {
        let near: (CGFloat, CGFloat) -> Bool = { abs($0 - $1) < 0.01 }
        switch side {
        case .left: return near(p.x, r.minX) && p.y >= r.minY && p.y <= r.maxY
        case .right: return near(p.x, r.maxX) && p.y >= r.minY && p.y <= r.maxY
        case .top: return near(p.y, r.minY) && p.x >= r.minX && p.x <= r.maxX
        case .bottom: return near(p.y, r.maxY) && p.x >= r.minX && p.x <= r.maxX
        }
    }

    // MARK: Room

    /// `n` pairs in two ranks whose lines all cross the same strip.
    static func crowd(_ n: Int, _ direction: GraphLayout.Direction) -> Graph {
        var g = Graph()
        g.options.direction = direction
        // A fan out of one tall node and a fan into another, in the same strip.
        g.order = ["a", "z"] + (0..<n).map { NodeID("t\($0)") }
        let tall = CGSize(width: direction == .down ? 700 : 100, height: direction == .down ? 60 : 700)
        g.sizes = ["a": tall, "z": tall]
        for i in 0..<n {
            g.sizes[NodeID("t\(i)")] = CGSize(width: 100, height: 40)
            g.edges.append((i % 2 == 0 ? "z" : "a", NodeID("t\(i)")))
        }
        return g
    }

    @Test func aCrowdedGapWidens() {
        for d in [GraphLayout.Direction.right, .down] {
            var g = Self.crowd(24, d)
            let plain = g.layout(routed: false)
            let r = g.layout()
            Self.expectClean(r, order: g.order, links: g.links, "\(d)")
            func gap(_ r: GraphLayout.Result) -> CGFloat {
                let (a, b) = (r.frames["a"]!.rect, r.frames["t0"]!.rect)
                return d == .down ? b.minY - a.maxY : b.minX - a.maxX
            }
            #expect(gap(plain) == 64)
            #expect(gap(r) > 64 && gap(r) <= 384, "\(gap(r))")
            // Only along the flow: nothing moves across it.
            for id in g.order {
                let (a, b) = (r.frames[id]!.center, plain.frames[id]!.center)
                #expect(d == .down ? a.x == b.x : a.y == b.y)
            }
            // Six times the gap at most, however many lines there are (D781).
            g.options.rankGap = 16
            let narrow = g.layout()
            #expect(gap(narrow) <= 96 && narrow.routes.count == g.edges.count)
            #expect(audit(narrow.routes, g.links, Self.rects(narrow, g.order)).isClean)
        }
    }

    @Test func anUncrowdedGapKeepsItsWidth() throws {
        // No starter needs more room than its type leaves between ranks.
        for g in try GraphFixture.all() {
            let r = g.layout(routed: true)
            #expect(r.frames == g.frames, "\(g.name)")
        }
    }

    // MARK: Swimlanes

    /// Steps in three lanes, back and forth between them, in rows or columns.
    static func lanes(_ direction: GraphLayout.Direction, pairs: Int = 0) -> Graph {
        var g = Graph(
            ["req", "review", "approve", "pay", "done", "reject"],
            [
                ("req", "review"), ("review", "approve"), ("approve", "pay"), ("pay", "done"), ("review", "reject"),
                ("reject", "done"), ("req", "pay"), ("approve", "req"),
            ])
        g.options.direction = direction
        g.options.lanes = ["req": 0, "review": 1, "approve": 2, "pay": 1, "done": 0, "reject": 0]
        g.options.laneCount = 3
        for i in 0..<pairs {
            let (a, b) = (NodeID("p\(i)"), NodeID("q\(i)"))
            g.order += [a, b]
            g.sizes[a] = CGSize(width: 60, height: 30)
            g.sizes[b] = CGSize(width: 60, height: 30)
            g.options.lanes![a] = i % 3
            g.options.lanes![b] = (i + 1) % 3
            g.edges.append((a, b))
        }
        return g
    }

    @Test func bandsGrowWithTheirRanks() {
        for d in [GraphLayout.Direction.right, .down] {
            var g = Self.lanes(d, pairs: 40)
            g.options.rankGap = 24
            let plain = g.layout(routed: false)
            let r = g.layout()
            Self.expectClean(r, order: g.order, links: g.links, "\(d)")
            #expect(r.bands.count == 3)
            func length(_ b: CGRect) -> CGFloat { d == .down ? b.height : b.width }
            func across(_ b: CGRect) -> [CGFloat] { d == .down ? [b.minX, b.width] : [b.minY, b.height] }
            for (i, band) in r.bands.enumerated() {
                #expect(length(band) > length(plain.bands[i]), "\(d): the ranks moved apart")
                #expect(across(band) == across(plain.bands[i]))
            }
            for (id, lane) in g.options.lanes! {
                #expect(r.bands[lane].contains(r.frames[id]!.rect), "\(d): \(id) in lane \(lane)")
            }
        }
    }

    @Test func routesStayInsideTheBands() throws {
        for d in [GraphLayout.Direction.right, .down] {
            for feedback in [RankRouter.Feedback.direct, .loop] {
                var g = Self.lanes(d)
                g.options.feedback = feedback
                let r = g.layout()
                Self.expectClean(r, order: g.order, links: g.links, "\(d) \(feedback)")
                let all = CGRect.enclosing(r.bands)
                for (id, route) in r.routes { #expect(all.contains(route.bounds), "\(d) \(feedback): \(id)") }
                if d == .down {
                    // Nor in the lanes' title strips, above the first step.
                    let titles = all.minY + g.options.laneHeader
                    #expect(r.routes.values.allSatisfy { $0.bounds.minY > titles })
                }
            }
        }
        for g in try GraphFixture.all() where g.type == "swimlane" {
            let r = g.layout(routed: true)
            let all = CGRect.enclosing(r.bands)
            #expect(r.routes.values.allSatisfy { all.contains($0.bounds) }, "\(g.name)")
        }
    }

    /// Many lines round the first and last rank: the lanes reach past them. Lines with no way
    /// through a rank's lanes go round the outside of them all, and are still clean.
    @Test func lanesHoldTheLinesRoundTheirEnds() {
        for d in [GraphLayout.Direction.right, .down] {
            var g = Graph(["a", "b", "c", "e"], [("a", "b"), ("b", "c"), ("c", "e")])
            for _ in 0..<30 { g.edges += [("e", "a"), ("c", "a")] }
            g.options.direction = d
            g.options.feedback = .loop
            g.options.lanes = ["a": 0, "b": 1, "c": 1, "e": 0]
            g.options.laneCount = 2
            let r = g.layout()
            #expect(r.routes.count == g.edges.count)
            let report = audit(r.routes, g.links, Self.rects(r, g.order))
            #expect(report.isClean, "\(d): \(report)")
            let lines = CGRect.enclosing(r.routes.values.map(\.bounds))
            for band in r.bands {
                if d == .down {
                    #expect(band.minY + g.options.laneHeader < lines.minY && band.maxY > lines.maxY)
                } else {
                    #expect(band.minX < lines.minX && band.maxX > lines.maxX)
                }
            }
        }
    }

    // MARK: Shapes of graph

    @Test func cyclesRouteToo() {
        for d in [GraphLayout.Direction.right, .down] {
            for feedback in [RankRouter.Feedback.direct, .loop] {
                var g = Graph(
                    ["a", "b", "c", "d"],
                    [("a", "b"), ("b", "c"), ("c", "d"), ("d", "a"), ("c", "b"), ("b", "b"), ("d", "b")])
                g.options.direction = d
                g.options.feedback = feedback
                Self.expectClean(g.layout(), order: g.order, links: g.links, "\(d) \(feedback)")
            }
        }
    }

    @Test func groupsKeepTheirOrder() {
        var g = Graph(["a", "b", "c", "d", "e"], [("a", "b"), ("a", "c"), ("a", "d"), ("a", "e")])
        g.options.groups = ["b": 1, "d": 1]
        let r = g.layout()
        Self.expectClean(r, order: g.order, links: g.links, "groups")
        let row = ["b", "c", "d", "e"].sorted { r.frames[NodeID($0)]!.center.x < r.frames[NodeID($1)]!.center.x }
        #expect(abs(row.firstIndex(of: "b")! - row.firstIndex(of: "d")!) == 1)
        #expect(r.frames == g.layout(routed: false).frames)
    }

    /// An end that isn't laid out, a link the ranking doesn't know, and a repeated edge.
    @Test func linksAreApartFromEdges() {
        let g = Graph(["a", "b", "c"], [("a", "b"), ("b", "c")])
        var links = g.links
        links.append(.init(id: "again", from: "a", to: "b"))
        links.append(.init(id: "drawn only", from: "a", to: "c"))
        links.append(.init(id: "nowhere", from: "a", to: "folded away"))
        let r = GraphLayout.layout(nodes: g.sizes, order: g.order, edges: g.edges, links: links)
        #expect(Set(r.routes.keys) == ["e0", "e1", "again", "drawn only"])
        #expect(audit(r.routes, links, Self.rects(r, g.order)).isClean)
        #expect(GraphLayout.layout(nodes: [:], order: [], edges: [], links: links).routes.isEmpty)
    }

    @Test func captionsMakeRoomAcrossTheFlow() {
        var g = Graph(["a", "b", "c"], [("a", "b"), ("b", "c"), ("a", "c")])
        g.options.direction = .right
        let near = g.layout().routes["e2"]!
        g.options.clearance = ["b": (before: 30, after: 30)]
        let far = g.layout()
        let b = far.frames["b"]!.rect
        let passes = far.routes["e2"]!.points[2].y
        #expect(min(abs(passes - b.minY), abs(passes - b.maxY)) == 38)
        #expect(near.points[2].y != passes)
    }

    // MARK: Every starter, and random graphs

    @Test func startersRouteCleanly() throws {
        for g in try GraphFixture.all() {
            for feedback in [RankRouter.Feedback.direct, .loop] {
                var g = g
                g.options.feedback = feedback
                Self.expectClean(g.layout(routed: true), order: g.order, links: g.links, "\(g.name) \(feedback)")
            }
        }
    }

    /// Nodes in a random tree with extra edges between any two, some against the flow.
    static func random(nodes: Int, extra: Int, _ rng: inout RouteRandom) -> Graph {
        var g = Graph()
        g.options.direction = Bool.random(using: &rng) ? .down : .right
        g.options.feedback = Bool.random(using: &rng) ? .direct : .loop
        let uniform = Bool.random(using: &rng)
        for i in 0..<nodes {
            let id = NodeID("n\(i)")
            g.order.append(id)
            g.sizes[id] =
                uniform
                ? CGSize(width: 120, height: 44)
                : CGSize(
                    width: Int.random(in: 60...220, using: &rng), height: Int.random(in: 32...100, using: &rng))
            if i > 0 { g.edges.append((NodeID("n\(Int.random(in: 0..<i, using: &rng))"), id)) }
        }
        while g.edges.count < nodes - 1 + extra {
            let a = Int.random(in: 0..<nodes, using: &rng)
            let b = Int.random(in: 0..<nodes, using: &rng)
            if a != b { g.edges.append((NodeID("n\(a)"), NodeID("n\(b)"))) }
        }
        return g
    }

    @Test func randomGraphsRouteCleanly() {
        var rng = RouteRandom(state: 204)
        for i in 0..<300 {
            let n = Int.random(in: 2...40, using: &rng)
            let g = Self.random(nodes: n, extra: Int.random(in: 0...n, using: &rng), &rng)
            Self.expectClean(g.layout(), order: g.order, links: g.links, "graph \(i)")
        }
        // And as large as the budget's.
        let big = Self.random(nodes: 1_000, extra: 201, &rng)
        Self.expectClean(big.layout(), order: big.order, links: big.links, "1,000 nodes")
    }

    /// The order a dictionary hands its entries over varies from one launch to the next.
    @Test func dictionaryOrderDoesntMatter() throws {
        var rng = RouteRandom(state: 328)
        var graphs = try GraphFixture.all().prefix(4).map { f in
            var g = Graph()
            (g.sizes, g.order, g.edges, g.options) = (f.sizes, f.order, f.edges, f.options)
            return g
        }
        for _ in 0..<4 { graphs.append(Self.random(nodes: 40, extra: 30, &rng)) }
        for (i, g) in graphs.enumerated() {
            let want = g.layout()
            for trial in 1...100 {
                var shuffled = g
                shuffled.sizes = [NodeID: CGSize](minimumCapacity: g.sizes.count + trial * 3)
                for (k, v) in g.sizes.shuffled(using: &rng) { shuffled.sizes[k] = v }
                shuffled.options.groups = [NodeID: Int](minimumCapacity: trial * 3)
                for (k, v) in g.options.groups.shuffled(using: &rng) { shuffled.options.groups[k] = v }
                let got = shuffled.layout()
                #expect(got == want && same(got.routes, want.routes), "graph \(i), trial \(trial)")
            }
        }
    }
}
