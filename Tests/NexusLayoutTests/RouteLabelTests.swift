import CoreGraphics
import Testing

@testable import NexusCore
@testable import NexusLayout

/// Labels on routed lines (OPN-146): each on its own line, clear of nodes, other labels and the
/// stretch at each end of a line where its cap is, with room made for them between the ranks.
@Suite struct RouteLabelTests {
    typealias Graph = GraphRoutingTests.Graph

    /// What labels cover, over one graph or many.
    struct Tally: CustomStringConvertible {
        var labels = 0
        var offLine: [String] = []
        var onNodes: [String] = []
        var onLabels: [String] = []
        /// On the stub of any line, its own too.
        var onCaps: [String] = []
        var onLines: [String] = []
        /// Labels the router says are in a gap that may not widen as far as they need (D781), and
        /// how many of `onLines` are theirs.
        var crowded = 0
        var crowdedOnLines = 0

        var isClean: Bool { offLine.isEmpty && onNodes.isEmpty && onLabels.isEmpty && onCaps.isEmpty }
        var description: String {
            "\(labels) labels: \(offLine.count) off their line, \(onNodes.count) on nodes, \(onLabels.count) on labels, "
                + "\(onCaps.count) on caps, \(onLines.count) on other lines (\(crowdedOnLines) of them in gaps at their limit); "
                + "\(crowded) in gaps at their limit"
        }
        mutating func add(_ o: Tally) {
            labels += o.labels
            offLine += o.offLine
            onNodes += o.onNodes
            onLabels += o.onLabels
            onCaps += o.onCaps
            onLines += o.onLines
            crowded += o.crowded
            crowdedOnLines += o.crowdedOnLines
        }
    }

    static func chip(_ r: Route, _ size: CGSize) -> CGRect? {
        r.label.map {
            CGRect(x: $0.x - size.width / 2, y: $0.y - size.height / 2, width: size.width, height: size.height)
        }
    }

    /// Whether `p` is on one of the route's segments.
    static func isOn(_ p: CGPoint, _ r: Route) -> Bool {
        zip(r.points, r.points.dropFirst()).contains { a, b in
            p.x >= min(a.x, b.x) && p.x <= max(a.x, b.x) && p.y >= min(a.y, b.y) && p.y <= max(a.y, b.y)
        }
    }

    /// Whether the route runs through `box`, 9 points inside its sides and near its middle height.
    static func holds(_ box: CGRect, _ r: Route) -> Bool {
        let inner = box.insetBy(dx: min(9, box.width / 2 - 0.5), dy: box.height / 2 - 0.5)
        return zip(r.points, r.points.dropFirst()).contains { a, b in
            min(a.x, b.x) <= inner.maxX && max(a.x, b.x) >= inner.minX && min(a.y, b.y) <= inner.maxY
                && max(a.y, b.y) >= inner.minY
        }
    }

    static func tally(
        _ routes: [String: Route], _ links: [RankRouter.Link], _ rects: [(NodeID, CGRect)], cap: CGFloat = 12
    ) -> Tally {
        var t = Tally()
        var caps: [(String, CGRect)] = []
        for l in links {
            guard let p = routes[l.id]?.points, p.count > 1 else { continue }
            for (a, b) in [(p[0], p[1]), (p[p.count - 1], p[p.count - 2])] {
                let length = max(abs(b.x - a.x) + abs(b.y - a.y), 1)
                let f = min(cap / length, 1)
                let q = CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)
                caps.append(
                    (l.id, CGRect(x: min(a.x, q.x), y: min(a.y, q.y), width: abs(a.x - q.x), height: abs(a.y - q.y))))
            }
        }
        for l in links {
            guard let size = l.label, let r = routes[l.id] else { continue }
            t.labels += 1
            if r.labelIsCrowded { t.crowded += 1 }
            // On its line, which runs well inside it: through its middle where the flow runs right.
            guard let box = chip(r, size), holds(box, r) else {
                t.offLine.append(l.id)
                continue
            }
            for (id, cap) in caps where box.intersects(cap.insetBy(dx: -0.25, dy: -0.25)) {
                t.onCaps.append("\(l.id) on \(id)'s")
            }
        }
        let report = RouteAudit.check(
            routes: links.compactMap { l in routes[l.id].map { r in (l.id, r, l.label.flatMap { chip(r, $0) }) } },
            ends: Dictionary(links.map { ($0.id, [$0.from, $0.to]) }) { a, _ in a }, nodes: rects)
        t.onNodes = report.labelsOnNodes
        t.onLabels = report.labelsOnLabels
        t.onLines = report.labelsOnLines
        for l in links where routes[l.id]?.labelIsCrowded == true {
            t.crowdedOnLines += report.labelsOnLines.count { $0.hasPrefix("\(l.id) + ") }
        }
        #expect(report.throughNodes.isEmpty && report.shared.isEmpty, "\(report)")
        return t
    }

    static func layout(_ g: Graph, _ links: [RankRouter.Link]) -> (GraphLayout.Result, Tally) {
        let r = GraphLayout.layout(nodes: g.sizes, order: g.order, edges: g.edges, links: links, options: g.options)
        #expect(r.routes.count == links.count)
        #expect(r.routes.values.allSatisfy { isRightAngled($0) })
        return (r, tally(r.routes, links, GraphRoutingTests.rects(r, g.order)))
    }

    static func label(_ width: CGFloat) -> CGSize { CGSize(width: width, height: 22) }

    // MARK: Room

    @Test func aWideLabelWidensItsGap() throws {
        for d in [GraphLayout.Direction.right, .down] {
            var g = Graph(["a", "b", "c"], [("a", "b"), ("b", "c")])
            g.options.direction = d
            var links = g.links
            func gap(_ r: GraphLayout.Result, _ a: NodeID, _ b: NodeID) -> CGFloat {
                let (a, b) = (r.frames[a]!.rect, r.frames[b]!.rect)
                return d == .down ? b.minY - a.maxY : b.minX - a.maxX
            }
            let (plain, _) = Self.layout(g, links)
            #expect(gap(plain, "a", "b") == 64)
            links[0].label = d == .right ? Self.label(140) : CGSize(width: 60, height: 60)
            let (r, t) = Self.layout(g, links)
            #expect(t.isClean && t.labels == 1, "\(t)")
            // The label and a straight stretch at each end of it; the other gap is as it was.
            #expect(gap(r, "a", "b") == CGFloat(d == .right ? 172 : 92))
            #expect(gap(r, "b", "c") == 64)
            // In the middle of its line.
            let at = try #require(r.routes["e0"]?.label)
            let (a, b) = (r.frames["a"]!.rect, r.frames["b"]!.rect)
            #expect(d == .right ? at.x == (a.maxX + b.minX) / 2 : at.y == (a.maxY + b.minY) / 2)
        }
    }

    /// A label is before the turn at the start of its line, after it at the end, and in the order
    /// it was asked for along a line past several ranks.
    @Test func labelsAtStartMiddleAndEnd() throws {
        for d in [GraphLayout.Direction.right, .down] {
            var g = Graph(["a", "b", "c", "d"], [("a", "b"), ("b", "c"), ("c", "d"), ("a", "d")])
            g.options.direction = d
            var last: CGFloat = -.infinity
            for at in [0.22, 0.5, 0.78] as [CGFloat] {
                var links = g.links
                links[3].label = Self.label(70)
                links[3].labelAt = at
                let (r, t) = Self.layout(g, links)
                #expect(t.isClean && t.onLines.isEmpty, "\(d) \(at): \(t)")
                let p = try #require(r.routes["e3"]?.label)
                #expect((d == .right ? p.x : p.y) > last, "\(d) \(at)")
                last = d == .right ? p.x : p.y
            }
        }
        // Drawn against the flow, its start is still its source's end.
        var g = Graph(["a", "b"], [("a", "b"), ("b", "a")])
        g.options.direction = .right
        var links = g.links
        links[1].label = Self.label(40)
        links[1].labelAt = 0.22
        links[0].label = Self.label(40)
        links[0].labelAt = 0.22
        let (r, t) = Self.layout(g, links)
        #expect(t.isClean && t.onLines.isEmpty, "\(t)")
        let ahead = try #require(r.routes["e0"]?.label)
        let back = try #require(r.routes["e1"]?.label)
        #expect(ahead.x < back.x)
    }

    @Test func fanInLabelsDontStack() {
        for d in [GraphLayout.Direction.right, .down] {
            for outward in [false, true] {
                var g = Graph()
                g.options.direction = d
                g.order = (0..<6).map { NodeID("s\($0)") } + ["t"]
                for id in g.order { g.sizes[id] = CGSize(width: 110, height: 44) }
                g.sizes["t"] = CGSize(width: 200, height: 170)
                g.edges = (0..<6).map { outward ? ("t", NodeID("s\($0)")) : (NodeID("s\($0)"), "t") }
                var links = g.links
                for i in links.indices { links[i].label = Self.label(CGFloat(40 + 17 * i)) }
                let (_, t) = Self.layout(g, links)
                #expect(t.isClean && t.onLines.isEmpty && t.labels == 6, "\(d) \(outward): \(t)")
            }
        }
    }

    /// A gap widens to six times its usual size (D781). Labels that still don't fit are counted,
    /// and stay between the ranks, off every node, as long as one alone would fit.
    @Test func anImpossibleLabelTakesTheLeastOverlap() {
        var g = RankedGraph(
            [[("a", 0)], [("b", 0)]], size: 160, (0..<5).map { _ in ("a", "b") })
        for i in g.links.indices { g.links[i].label = Self.label(90) }
        // Fifteen points apart: a column each, five of them in a gap of 6 × 24.
        g.boxes[0].size = 90
        g.boxes[1].size = 90
        let tight = g.routed(.right, gap: 24)
        #expect(tight.plan.crowdedLabels == 5)
        #expect(tight.plan.channelWidths[1] == 144)
        let t = Self.tally(tight.routes, g.links, tight.rects)
        #expect(t.offLine.isEmpty && t.onNodes.isEmpty && !t.onLabels.isEmpty && t.crowded == 5, "\(t)")
        // With room there is nothing to count.
        let free = g.routed(.right, gap: 120)
        #expect(free.plan.crowdedLabels == 0)
        let roomy = Self.tally(free.routes, g.links, free.rects)
        #expect(roomy.isClean && roomy.crowded == 0, "\(roomy)")
    }

    /// The label of a line whose ends move stays on it (a drag, until it is laid out again).
    @Test func aMovedLinesLabelStaysOnIt() {
        var g = Graph(["a", "b", "c"], [("a", "b"), ("a", "c")])
        g.options.direction = .right
        var links = g.links
        for i in links.indices { links[i].label = Self.label(60) }
        let (r, _) = Self.layout(g, links)
        for route in r.routes.values {
            for (s, e) in [(CGVector(dx: 9, dy: 31), CGVector.zero), (.zero, CGVector(dx: 40, dy: -25))] {
                let m = route.moved(start: s, end: e)
                #expect(m.label.map { Self.isOn($0, m) } == true, "\(m)")
            }
        }
    }

    // MARK: Loops and rows

    /// What reaches past a node along the flow makes its rank thicker, and what reaches past it
    /// across the flow parts it from its neighbours.
    @Test func overhangsKeepTheirRoom() {
        var g = Graph(["a", "b", "c", "d"], [("a", "b"), ("a", "c"), ("b", "d")])
        g.options.direction = .right
        g.options.nodeGap = 30
        let plain = g.layout()
        g.options.overhang = ["b": 45]
        g.options.clearance = ["b": (before: 20, after: 50), "c": (before: 50, after: 0)]
        let r = g.layout()
        func rect(_ id: NodeID, _ r: GraphLayout.Result) -> CGRect { r.frames[id]!.rect }
        #expect(rect("b", r).minX - rect("a", r).maxX == 109)
        #expect(rect("d", r).minX - rect("b", r).maxX == 109)
        #expect(rect("c", plain).minY - rect("b", plain).maxY == 30)
        #expect(rect("c", r).minY - rect("b", r).maxY == 106)
    }

    /// Ends given a place on their node (an entity's column) keep it exactly, in the order of the
    /// rows whatever the order of the lines, and lines without one go round them.
    @Test func rowPortsStayInOrder() {
        var g = Graph(["a", "b", "c", "d"], [("a", "d"), ("b", "d"), ("c", "d"), ("b", "d")])
        g.options.direction = .right
        g.sizes["d"] = CGSize(width: 120, height: 150)
        var links = g.links
        let rows: [CGFloat] = [110, 40.5, 75]
        for i in 0..<3 {
            links[i].toPort = rows[i]
            links[i].label = Self.label(50)
        }
        links[1].fromPort = 11
        let (r, t) = Self.layout(g, links)
        #expect(t.isClean, "\(t)")
        let d = r.frames["d"]!.rect
        for i in 0..<3 { #expect(r.routes["e\(i)"]!.points.last!.y == d.minY + rows[i]) }
        #expect(r.routes["e1"]!.points.first!.y == r.frames["b"]!.rect.minY + 11)
        #expect(!rows.contains(r.routes["e3"]!.points.last!.y - d.minY))
    }

    // MARK: Random graphs

    /// 400 seeded graphs in both directions, with labels of any length on half their lines, at
    /// any of the three places. None covers a node, another label or a cap, and each is on its
    /// line. A label can still lie over another line where lines enter a node or pass a rank
    /// closer together than a label is tall, or, flowing down, than half its width: how many is
    /// printed.
    @Test func labelsClearNodesLabelsAndLines() {
        var rng = RouteRandom(state: 146)
        for d in [GraphLayout.Direction.right, .down] {
            var all = Tally()
            for i in 0..<200 {
                let n = Int.random(in: 2...30, using: &rng)
                var g = GraphRoutingTests.random(nodes: n, extra: Int.random(in: 0...n / 2, using: &rng), &rng)
                g.options.direction = d
                g.options.rankGap = 130
                var links = g.links
                for j in links.indices where Bool.random(using: &rng) {
                    links[j].label = Self.label(CGFloat(Int.random(in: 26...160, using: &rng)))
                    links[j].labelAt = [0.22, 0.5, 0.78].randomElement(using: &rng)!
                }
                let (_, t) = Self.layout(g, links)
                #expect(t.isClean, "\(d) graph \(i): \(t)")
                all.add(t)
            }
            print("\(d): \(all)")
            #expect(all.labels > 1_500, "\(d)")
            // Exactly what it is today: sizes are given, not measured, so it is the same everywhere.
            // None of it comes from a gap at its limit.
            #expect(all.onLines.count <= (d == .right ? 13 : 61), "\(d): \(all)")
            #expect(all.crowded == 0 && all.crowdedOnLines == 0, "\(d): \(all)")
        }
    }
}
