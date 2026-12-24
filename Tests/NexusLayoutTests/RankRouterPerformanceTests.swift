import CoreGraphics
import Testing
import TimingBudget

@testable import NexusCore
@testable import NexusLayout

/// Routing's own ceiling inside the 50 ms reflow bar (D777), in the debug build CI tests with.
@Suite(.serialized) struct RankRouterPerformanceTests {
    static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }

    static func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count / 2] }

    /// 1,000 nodes in a random tree and 1,200 links: 201 more, a good part of them against the
    /// flow and past several ranks.
    static func graph() -> GraphRoutingTests.Graph {
        var rng = RouteRandom(state: 1_000)
        var g = GraphRoutingTests.random(nodes: 1_000, extra: 201, &rng)
        g.options.direction = .right
        g.options.feedback = .direct
        return g
    }

    @Test func routes1000Nodes() {
        let g = Self.graph()
        let links = g.links
        #expect(links.count == 1_200)
        let laid = g.layout()
        // The router's input as the layout makes it.
        let nodes = g.order.map { id -> RankRouter.Node in
            let f = laid.frames[id]!
            return RankRouter.Node(id: id, rank: f.depth, across: f.rect.minY...f.rect.maxY)
        }
        let along = g.order.map { id in laid.frames[id]!.rect.minX...laid.frames[id]!.rect.maxX }
        let depth = nodes.map(\.rank).max()! + 1
        var ranks = [ClosedRange<CGFloat>](repeating: 0...0, count: depth)
        for r in 0..<depth {
            let those = zip(nodes, along).filter { $0.0.rank == r }.map(\.1)
            ranks[r] = those.map(\.lowerBound).min()!...those.map(\.upperBound).max()!
        }
        let options = RankRouter.Options(direction: .right, rankGap: g.options.rankGap)

        var times: [Double] = []
        var planning: [Double] = []
        for _ in 0..<15 {
            let clock = SuspendingClock()
            let start = clock.now
            let plan = RankRouter.plan(nodes: nodes, links: links, options: options)
            let planned = clock.now
            let routes = RankRouter.place(plan, ranks: ranks, along: along)
            times.append(Self.ms(clock.now - start))
            planning.append(Self.ms(planned - start))
            #expect(routes == laid.routes)
        }
        let m = Self.median(times)
        print("routing 1,000 nodes, 1,200 links in \(depth) ranks: \(m) ms, \(Self.median(planning)) of it planning")
        let note = timed("1k nodes, 1.2k links routed, median", m, under: 10)
        #expect(m < 10, "\(note)")
    }

    /// A diagram that flows down with a few topics everything else hangs from, and a label on every
    /// line: 1,000 nodes, 10 of them with some 100 lines each, all in one gap, and 200 more lines
    /// between any two. Placing a label among its gap's lines is what costs here (D881).
    @Test func routesLabelledHubsFlowingDown() {
        var rng = RouteRandom(state: 881)
        let hubs = 10
        let count = 1_000
        var nodes: [RankRouter.Node] = []
        for i in 0..<count {
            let middle = i < hubs ? CGFloat(i) * 9_900 + 5_000 : CGFloat(i - hubs) * 100
            let half: CGFloat = i < hubs ? 100 : 36
            nodes.append(
                RankRouter.Node(
                    id: NodeID("n\(i)"), rank: i < hubs ? 0 : 1 + i % 2, across: (middle - half)...(middle + half)))
        }
        var links: [RankRouter.Link] = []
        func link(_ a: Int, _ b: Int) {
            links.append(
                RankRouter.Link(
                    id: "l\(links.count)", from: nodes[a].id, to: nodes[b].id,
                    label: CGSize(width: 40 + links.count % 90, height: 22)))
        }
        for i in hubs..<count { link((i - hubs) / 99 % hubs, i) }
        while links.count < 1_200 {
            let (a, b) = (Int.random(in: 0..<count, using: &rng), Int.random(in: 0..<count, using: &rng))
            if a != b { link(a, b) }
        }
        let options = RankRouter.Options(direction: .down, rankGap: 96)
        var times: [Double] = []
        for _ in 0..<15 {
            let clock = SuspendingClock()
            var plan: RankRouter.Plan?
            var routes: [String: Route] = [:]
            let took = clock.measure {
                let made = RankRouter.plan(nodes: nodes, links: links, options: options)
                // Each rank 60 thick, the gaps between them as wide as they were asked to be.
                var ranks: [ClosedRange<CGFloat>] = []
                for r in 0..<3 {
                    let start = (ranks.last?.upperBound ?? 0) + (r > 0 ? made.channelWidths[r] : 0)
                    ranks.append(start...(start + 60))
                }
                routes = RankRouter.place(made, ranks: ranks, along: nodes.map { ranks[$0.rank] })
                plan = made
            }
            times.append(Self.ms(took))
            #expect(routes.count == links.count)
            #expect(plan?.labels.count == links.count)
        }
        let m = Self.median(times)
        print("routing 1,000 nodes, 1,200 labelled links from 10 hubs, flowing down: \(m) ms")
        let note = timed("1k nodes, 1.2k labelled links, 10 hubs, down, median", m, under: 10)
        #expect(m < 10, "\(note)")
    }

    /// The layout on the same graph, without links and with them. It has no budget of its own
    /// yet (OPN-147 times the whole reflow): the figures are printed.
    @Test func layout1000NodesIsReported() {
        let g = Self.graph()
        var labelled = g.links
        for i in labelled.indices where i % 2 == 0 { labelled[i].label = CGSize(width: 40 + i % 90, height: 22) }
        for (what, links) in [("not routed", []), ("routed", g.links), ("routed, half with labels", labelled)] {
            var times: [Double] = []
            for _ in 0..<5 {
                var frames = 0
                let time = SuspendingClock().measure {
                    frames =
                        GraphLayout.layout(
                            nodes: g.sizes, order: g.order, edges: g.edges, links: links, options: g.options
                        ).frames.count
                }
                times.append(Self.ms(time))
                #expect(frames == 1_000)
            }
            print("layout of 1,000 nodes, 1,200 edges, \(what): \(Self.median(times)) ms")
        }
    }
}
