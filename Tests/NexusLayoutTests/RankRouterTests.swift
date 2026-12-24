import CoreGraphics
import Testing
import TimingBudget

@testable import NexusCore
@testable import NexusLayout

/// A deterministic generator, so a failure replays.
struct RouteRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Nodes in ranks for the router, placed as `GraphLayout` places them: each rank as thick as
/// its thickest node, and as far from the last as the plan asks.
struct RankedGraph {
    struct Box {
        var id: NodeID
        var rank: Int
        /// Its middle and size across the flow, and its size along it.
        var middle: CGFloat
        var size: CGFloat
        var thick: CGFloat = 60
    }

    var boxes: [Box] = []
    var links: [RankRouter.Link] = []

    /// Rows of nodes, a rank each: a name and its middle across the flow.
    init(_ ranks: [[(String, CGFloat)]], size: CGFloat = 100, _ links: [(String, String)] = []) {
        for (r, row) in ranks.enumerated() {
            for (name, middle) in row { boxes.append(Box(id: NodeID(name), rank: r, middle: middle, size: size)) }
        }
        for (i, l) in links.enumerated() {
            self.links.append(RankRouter.Link(id: "\(i):\(l.0)-\(l.1)", from: NodeID(l.0), to: NodeID(l.1)))
        }
    }

    struct Routed {
        var plan: RankRouter.Plan
        var routes: [String: Route]
        var rects: [(NodeID, CGRect)]
        var report: RouteAudit.Report
        /// Every segment runs along one axis.
        var isRightAngled: Bool
    }

    func options(_ direction: GraphLayout.Direction, _ feedback: RankRouter.Feedback, gap: CGFloat)
        -> RankRouter.Options
    {
        var o = RankRouter.Options(direction: direction, rankGap: gap)
        o.feedback = feedback
        return o
    }

    /// Plans and places the graph. `gapOf` overrides a channel's planned width.
    func routed(
        _ direction: GraphLayout.Direction, feedback: RankRouter.Feedback = .direct, gap: CGFloat = 64,
        gapOf: (CGFloat) -> CGFloat = { $0 }
    ) -> Routed {
        let nodes = boxes.map {
            RankRouter.Node(id: $0.id, rank: $0.rank, across: ($0.middle - $0.size / 2)...($0.middle + $0.size / 2))
        }
        let plan = RankRouter.plan(nodes: nodes, links: links, options: options(direction, feedback, gap: gap))
        var ranks: [ClosedRange<CGFloat>] = []
        var cursor: CGFloat = 0
        for r in 0..<plan.rankCount {
            let thick = boxes.filter { $0.rank == r }.map(\.thick).max() ?? 0
            ranks.append(cursor...(cursor + thick))
            cursor += thick + gapOf(plan.channelWidths[r + 1])
        }
        let along = boxes.map { b -> ClosedRange<CGFloat> in
            let middle = (ranks[b.rank].lowerBound + ranks[b.rank].upperBound) / 2
            return (middle - b.thick / 2)...(middle + b.thick / 2)
        }
        let routes = RankRouter.place(plan, ranks: ranks, along: along)
        let rects = zip(boxes, along).map { b, a -> (NodeID, CGRect) in
            let across = b.middle - b.size / 2
            return (
                b.id,
                direction == .down
                    ? CGRect(x: across, y: a.lowerBound, width: b.size, height: b.thick)
                    : CGRect(x: a.lowerBound, y: across, width: b.thick, height: b.size)
            )
        }
        return Routed(
            plan: plan, routes: routes, rects: rects, report: audit(routes, links, rects),
            isRightAngled: routes.values.allSatisfy { isRightAngled($0) })
    }
}

/// What the gate says about `routes`, in link order.
func audit(_ routes: [String: Route], _ links: [RankRouter.Link], _ rects: [(NodeID, CGRect)]) -> RouteAudit.Report {
    RouteAudit.check(
        routes: links.compactMap { l in routes[l.id].map { (l.id, $0, nil) } },
        ends: Dictionary(links.map { ($0.id, [$0.from, $0.to]) }) { a, _ in a }, nodes: rects)
}

/// Each segment runs along one axis, turning at every corner, and each end meets its side head on.
func isRightAngled(_ r: Route) -> Bool {
    guard r.points.count >= 2 else { return false }
    let across = zip(r.points, r.points.dropFirst()).map { a, b -> Bool? in
        if a.y == b.y && a.x != b.x { return true }
        if a.x == b.x && a.y != b.y { return false }
        return nil
    }
    guard !across.contains(nil), zip(across, across.dropFirst()).allSatisfy({ $0 != $1 }) else { return false }
    func isAcross(_ s: Route.Side) -> Bool { s == .left || s == .right }
    return across.first! == isAcross(r.startSide) && across.last! == isAcross(r.endSide)
}

func bits(_ r: Route) -> [UInt64] { r.points.flatMap { [$0.x, $0.y] }.map { UInt64($0.bitPattern) } }

/// Two routes' drawings, to the bit.
func same(_ a: [String: Route], _ b: [String: Route]) -> Bool {
    a == b && a.allSatisfy { bits($0.value) == b[$0.key].map(bits) }
}

private let directions: [GraphLayout.Direction] = [.right, .down]

@Suite struct RankRouterTests {
    /// Routes in both directions, expecting every link routed, right angles and a clean audit.
    @discardableResult
    static func clean(
        _ g: RankedGraph, feedback: RankRouter.Feedback = .direct, gap: CGFloat = 64, _ what: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> [RankedGraph.Routed] {
        directions.map { d in
            let r = g.routed(d, feedback: feedback, gap: gap)
            #expect(
                r.routes.count == g.links.count, "\(what) \(d): every link has a route", sourceLocation: sourceLocation)
            #expect(r.isRightAngled, "\(what) \(d): right angles", sourceLocation: sourceLocation)
            #expect(r.report.isClean, "\(what) \(d): \(r.report)", sourceLocation: sourceLocation)
            #expect(r.plan.unresolved == 0, "\(what) \(d)", sourceLocation: sourceLocation)
            return r
        }
    }

    /// A route's points across the flow and along it, whichever way the graph runs.
    static func flat(_ r: Route, _ d: GraphLayout.Direction) -> [(u: CGFloat, v: CGFloat)] {
        r.points.map { d == .down ? ($0.y, $0.x) : ($0.x, $0.y) }
    }

    // MARK: Basic

    @Test func alignedNodesJoinWithAStraightLine() {
        // Not quite aligned either: a line alone on its side lines up with its other end.
        for b in [0, 20, -40] as [CGFloat] {
            let g = RankedGraph([[("a", 0)], [("b", b)]], [("a", "b")])
            for r in Self.clean(g) {
                #expect(r.routes["0:a-b"]!.points.count == 2)
                #expect(r.plan.channelWidths == [64, 64, 64])
            }
        }
        let r = RankedGraph([[("a", 0)], [("b", 0)]], [("a", "b")]).routed(.right).routes["0:a-b"]!
        #expect(r.points == [CGPoint(x: 60, y: 0), CGPoint(x: 124, y: 0)])
        #expect(r.startSide == .right && r.endSide == .left)
        let down = RankedGraph([[("a", 0)], [("b", 0)]], [("a", "b")]).routed(.down).routes["0:a-b"]!
        #expect(down.startSide == .bottom && down.endSide == .top)
    }

    @Test func offsetNodesTurnOnceInTheGap() {
        let g = RankedGraph([[("a", 0)], [("b", 200)]], [("a", "b")])
        for (d, r) in zip(directions, Self.clean(g)) {
            let p = Self.flat(r.routes["0:a-b"]!, d)
            #expect(p.map(\.u) == [60, 92, 92, 124], "one turn, in the middle of the gap")
            #expect(p.map(\.v) == [0, 0, 200, 200])
        }
    }

    @Test func aLongEdgeGoesRoundTheRanksItPasses() {
        // b sits exactly on the straight line from a to c.
        let g = RankedGraph([[("a", 0)], [("b", 0)], [("c", 0)]], [("a", "c")])
        for (d, r) in zip(directions, Self.clean(g)) {
            let p = Self.flat(r.routes["0:a-c"]!, d)
            #expect(p.count == 6)
            #expect(abs(p[2].v) == 58, "a margin of 8 off b")
        }
        // Past several ranks at different places it takes one lane, or a place in each.
        let long = RankedGraph(
            [[("a", 0)], [("b", 0)], [("c", 150), ("d", -150)], [("e", 30)], [("f", 0)]],
            [("a", "f"), ("a", "e"), ("b", "f")])
        Self.clean(long)
    }

    @Test func fanOutAndFanInSpreadInOrder() {
        let names = (0..<12).map { "t\($0)" }
        let row = names.enumerated().map { ($1, CGFloat($0) * 150) }
        // Twelve on a side of 100, and a side with room for them.
        for size in [100, 700] as [CGFloat] {
            for outwards in [true, false] {
                var g = RankedGraph(
                    outwards ? [[("hub", 825)], row] : [row, [("hub", 825)]],
                    // Not in the order they sit in.
                    names.reversed().map { outwards ? ("hub", $0) : ($0, "hub") })
                g.boxes = g.boxes.map { b in
                    var b = b
                    if b.id == "hub" { b.size = size }
                    return b
                }
                for (d, r) in zip(directions, Self.clean(g, "\(size) \(outwards)")) {
                    let ports = names.map { n -> CGFloat in
                        let route = r.routes.first { $0.key.hasSuffix(outwards ? "-\(n)" : ":\(n)-hub") }!.value
                        let p = Self.flat(route, d)
                        return outwards ? p.first!.v : p.last!.v
                    }
                    #expect(ports == ports.sorted(), "in the order of their far ends")
                    let gaps = zip(ports, ports.dropFirst()).map { $1 - $0 }
                    #expect(gaps.min()! >= (size == 700 ? 24 : 7) && gaps.max()! <= (size == 700 ? 24 : 8))
                    #expect(r.report.crossings == 0)
                }
            }
        }
    }

    @Test func feedbackIsDirectOrLoops() {
        let g = RankedGraph([[("a", 0)], [("b", 0)], [("c", 0)]], [("a", "b"), ("b", "c"), ("c", "a")])
        for (d, r) in zip(directions, Self.clean(g)) {
            let p = Self.flat(r.routes["2:c-a"]!, d)
            #expect(p.first!.u == 248 && p.last!.u == 60, "direct: from c's near side to a's far side")
            #expect(r.routes["2:c-a"]!.startSide == (d == .down ? .top : .left))
        }
        for (d, r) in zip(directions, Self.clean(g, feedback: .loop)) {
            let route = r.routes["2:c-a"]!
            let p = Self.flat(route, d)
            #expect(p.first!.u == 308 && p.last!.u == 0, "looped: out ahead of c, in from behind a")
            #expect(p.map(\.u).max()! > 308 && p.map(\.u).min()! < 0)
            #expect(route.startSide == (d == .down ? .bottom : .right))
            #expect(route.endSide == (d == .down ? .top : .left))
        }
    }

    @Test func aFixedPortNeverMoves() {
        for d in directions {
            // Offset from the middle, with a spread line beside it.
            var g = RankedGraph([[("a", 0)], [("b", 0), ("c", 200)]], [("a", "b"), ("a", "c")])
            g.links[0].fromPort = -31
            g.links[0].toPort = 12.5
            let r = g.routed(d)
            #expect(r.report.isClean)
            let p = Self.flat(r.routes["0:a-b"]!, d)
            #expect(p.first!.v == -31 && p.last!.v == 12.5)
            // A spread port that would land on a fixed one gives way.
            g.links[0].fromPort = r.routes["1:a-c"].map { Self.flat($0, d).first!.v }
            let moved = g.routed(d)
            #expect(moved.report.isClean)
            #expect(Self.flat(moved.routes["0:a-b"]!, d).first!.v == g.links[0].fromPort)
            #expect(Self.flat(moved.routes["1:a-c"]!, d).first!.v != g.links[0].fromPort)

            // In a circle of constraints the other line's port moves; with every end fixed,
            // none does and it is counted.
            var swapped = RankedGraph(
                [[("a1", 0), ("a2", 200)], [("b1", 0), ("b2", 200)]], [("a1", "b2"), ("a2", "b1")])
            swapped.links[0].fromPort = 0
            swapped.links[0].toPort = 200
            let s = swapped.routed(d)
            #expect(s.report.isClean && s.plan.unresolved == 0)
            let q = Self.flat(s.routes["0:a1-b2"]!, d)
            #expect(q.first!.v == 0 && q.last!.v == 200)
            swapped.links[1].fromPort = 200
            swapped.links[1].toPort = 0
            let stuck = swapped.routed(d)
            #expect(stuck.plan.unresolved == 1 && stuck.routes.count == 2)
            #expect(Self.flat(stuck.routes["1:a2-b1"]!, d).map(\.v) == [200, 200, 0, 0])
        }
    }

    @Test func movedKeepsRightAngles() {
        let lines: [[CGPoint]] = [
            [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)],
            [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 80)],
            [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 50, y: 80), CGPoint(x: 100, y: 80)],
            [
                CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 30, y: 80), CGPoint(x: 60, y: 80),
                CGPoint(x: 60, y: 20), CGPoint(x: 100, y: 20),
            ],
        ]
        #expect(lines.map { $0.count - 1 } == [1, 2, 3, 5])
        let shifts = [
            CGVector(dx: 0, dy: 0), CGVector(dx: 7, dy: 0), CGVector(dx: 0, dy: -9), CGVector(dx: 13, dy: 21.5),
        ]
        for line in lines {
            for turned in [false, true] {
                let points = turned ? line.map { CGPoint(x: $0.y, y: $0.x) } : line
                let r = Route(points: points, startSide: .right, endSide: .left)
                for s in shifts {
                    for e in shifts {
                        let m = r.moved(start: s, end: e)
                        #expect(m.points.first! == CGPoint(x: points[0].x + s.dx, y: points[0].y + s.dy))
                        #expect(m.points.last! == CGPoint(x: points.last!.x + e.dx, y: points.last!.y + e.dy))
                        #expect(
                            zip(m.points, m.points.dropFirst()).allSatisfy { $0.x == $1.x || $0.y == $1.y },
                            "\(line.count - 1) segments, \(s), \(e): \(m.points)")
                    }
                }
                let shift = CGVector(dx: 5, dy: 6)
                #expect(
                    r.moved(start: shift, end: shift).points.count == points.count, "moved whole, it keeps its shape")
                #expect(r.moved(start: .zero, end: .zero) == r)
            }
        }
    }

    @Test func pointsAlongARoute() {
        let r = Route(
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 50, y: 100), CGPoint(x: 100, y: 100)],
            startSide: .right, endSide: .left)
        #expect(r.point(at: 0).point == .zero && r.point(at: 0).horizontal)
        #expect(r.point(at: 0.5).point == CGPoint(x: 50, y: 50) && !r.point(at: 0.5).horizontal)
        #expect(r.point(at: 1).point == CGPoint(x: 100, y: 100) && r.point(at: 1).horizontal)
        #expect(r.point(at: 0.125).point == CGPoint(x: 25, y: 0))
        #expect(r.point(at: 7).point == CGPoint(x: 100, y: 100), "past the end is the end")
        #expect(r.bounds == CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(Route(points: [], startSide: .right, endSide: .left).bounds.isNull)
    }

    // MARK: Crowding

    @Test func aFullGapSendsTheNextEdgeToAnother() {
        // Ten lines past a rank with one gap of 48, which holds three lanes 8 apart and 8 off
        // its nodes and one more at each side: the rest go round the outside.
        let names = (0..<10).map { "s\($0)" }
        var g = RankedGraph(
            [names.enumerated().map { ($1, CGFloat($0) * 150 - 675) }, [("m1", -324), ("m2", 324)], [("t", 0)]],
            names.map { ($0, "t") })
        for i in g.boxes.indices {
            if g.boxes[i].rank == 1 { g.boxes[i].size = 600 }
            if g.boxes[i].id == "t" { g.boxes[i].size = 300 }
        }
        for (d, r) in zip(directions, Self.clean(g)) {
            let lanes = names.enumerated().map { i, n -> CGFloat in
                let p = Self.flat(r.routes["\(i):\(n)-t"]!, d)
                // Where it passes the middle rank, whose thickness is 60.
                let middle = 60 + r.plan.channelWidths[1] + 30
                return zip(p, p.dropFirst()).first { $0.0.u < middle && $0.1.u > middle }!.0.v
            }
            let inside = lanes.filter { abs($0) < 24 }.sorted()
            #expect(inside.count == 5 && zip(inside, inside.dropFirst()).allSatisfy { $1 - $0 == 8 })
            #expect(lanes.filter { abs($0) > 624 }.count == 5, "the rest go outside")
        }
    }

    @Test func parallelEdgesTakeTheirOwnTracks() {
        for b in [0, 170] as [CGFloat] {
            let g = RankedGraph(
                [[("a", 0)], [("b", b)]], [("a", "b"), ("a", "b"), ("a", "b"), ("a", "b"), ("b", "a")])
            Self.clean(g, "direct, \(b)")
            Self.clean(g, feedback: .loop, "looped, \(b)")
        }
    }

    @Test func swappedPairsDontShareALine() {
        // Aligned rows: each line's way out is the other's way in, so neither can turn first.
        let g = RankedGraph([[("a1", 0), ("a2", 200)], [("b1", 0), ("b2", 200)]], [("a1", "b2"), ("a2", "b1")])
        Self.clean(g)
        // Three round in a circle, and two pairs at once.
        let three = RankedGraph(
            [[("a1", 0), ("a2", 200), ("a3", 400)], [("b1", 0), ("b2", 200), ("b3", 400)]],
            [("a1", "b2"), ("a2", "b3"), ("a3", "b1")])
        Self.clean(three)
        Self.clean(three, feedback: .loop)
    }

    @Test func aNarrowChannelClosesTheTracksUp() {
        let names = (0..<8).map { "t\($0)" }
        let g = RankedGraph(
            [[("a", -400), ("b", 1450)], names.enumerated().map { ($1, CGFloat($0) * 150) }],
            names.map { ($0 < "t4" ? "b" : "a", $0) })
        for d in directions {
            let planned = g.routed(d)
            #expect(planned.report.isClean)
            for width in [70, 40, 20] as [CGFloat] {
                let r = g.routed(d, gapOf: { _ in width })
                #expect(r.isRightAngled && r.report.isClean, "\(width): \(r.report)")
                let turns = r.routes.values.flatMap { Self.flat($0, d) }.map(\.u)
                #expect(turns.allSatisfy { $0 >= 60 && $0 <= 60 + width }, "they stay in the channel")
            }
        }
    }

    @Test func aCrowdedChannelAsksForMoreUpToItsLimit() {
        // Lines that all cross each other's way need a track each.
        for (n, wide) in [(12, false), (90, true)] {
            var g = RankedGraph([[("a", 0)], [("b", 6000)]], (0..<n).map { _ in ("a", "b") })
            for i in g.boxes.indices { g.boxes[i].size = 2000 }
            for r in Self.clean(g) {
                #expect(r.plan.channelWidths[1] == CGFloat(wide ? 384 : 32 + 11 * 8), "\(r.plan.channelWidths)")
            }
        }
    }

    // MARK: Adversarial

    @Test func overlappingNodesAreOneBlock() {
        let g = RankedGraph([[("a", 0)], [("b", -30), ("c", 40)], [("d", 0)]], [("a", "d")])
        for (d, r) in zip(directions, Self.clean(g)) {
            let v = Self.flat(r.routes["0:a-d"]!, d)[2].v
            #expect(v == -88 || v == 98, "round both")
        }
    }

    @Test func touchingNodesLeaveNoGap() {
        let g = RankedGraph([[("a", 0)], [("b", -50), ("c", 50)], [("d", 0)]], [("a", "d")])
        for (d, r) in zip(directions, Self.clean(g)) {
            #expect(abs(Self.flat(r.routes["0:a-d"]!, d)[2].v) == 108)
        }
    }

    @Test func aWalledInNodeStillHasARoute() {
        // Ranks with no gaps at all, and lines through every one of them both ways.
        let wall = { (p: String) in (0..<9).map { ("\(p)\($0)", CGFloat($0) * 100 - 400) } }
        let g = RankedGraph(
            [wall("a"), wall("b"), wall("c"), wall("d")],
            [("a4", "d4"), ("d4", "a4"), ("a4", "c4"), ("b4", "d4"), ("a3", "d5")])
        Self.clean(g)
        Self.clean(g, feedback: .loop)
    }

    @Test func twoNodesInOneRankLoop() {
        let g = RankedGraph([[("a", 0), ("b", 200)]], [("a", "b"), ("b", "a")])
        for feedback in [RankRouter.Feedback.direct, .loop] {
            for (d, r) in zip(directions, Self.clean(g, feedback: feedback)) {
                for route in r.routes.values {
                    let p = Self.flat(route, d)
                    #expect(p.first!.u == 60 && p.last!.u == 0, "out ahead and in from behind")
                }
            }
        }
    }

    @Test func aSelfLoopStaysBesideItsNode() {
        let g = RankedGraph(
            [[("z", 0)], [("a", 0), ("b", 124)], [("c", 0)]],
            [("a", "a"), ("a", "c"), ("z", "a"), ("a", "a"), ("z", "c"), ("b", "b")])
        for feedback in [RankRouter.Feedback.direct, .loop] {
            for (d, r) in zip(directions, Self.clean(g, feedback: feedback)) {
                let near = r.rects.first { $0.0 == "a" }!.1.insetBy(dx: -24, dy: -24)
                for id in ["0:a-a", "3:a-a"] {
                    let route = r.routes[id]!
                    #expect(near.contains(route.bounds))
                    #expect(route.points.count == 5)
                    #expect(route.endSide == (d == .down ? .left : .top))
                }
                let p = Self.flat(r.routes["0:a-a"]!, d)
                #expect(p[1].u == p[0].u + 10 && p[2].v == -56 && p[4].v == -50)
            }
        }
    }

    @Test func aNarrowNodesLineStartsAtItsOwnEdge() {
        var g = RankedGraph([[("a", 0), ("wide", 200)], [("b", 0)]], [("a", "b"), ("wide", "b")])
        g.boxes[1].thick = 200
        for (d, r) in zip(directions, Self.clean(g)) {
            #expect(Self.flat(r.routes["0:a-b"]!, d).first!.u == 130)
        }
    }

    @Test func captionsKeepLinesClear() {
        for d in directions {
            let nodes = [("a", 0, 0), ("b", 1, 0), ("c", 2, 0)].map { id, rank, middle -> RankRouter.Node in
                let across = CGFloat(middle - 50)...CGFloat(middle + 50)
                return RankRouter.Node(
                    id: NodeID(id), rank: rank, across: across, clearance: id == "b" ? (before: 40, after: 24) : (0, 0))
            }
            let o = RankRouter.Options(direction: d, rankGap: 64)
            let plan = RankRouter.plan(nodes: nodes, links: [.init(id: "l", from: "a", to: "c")], options: o)
            let ranks: [ClosedRange<CGFloat>] = [0...60, 124...184, 248...308]
            let p = Self.flat(RankRouter.place(plan, ranks: ranks, along: ranks)["l"]!, d)
            #expect(p[2].v == 82, "8 off the shorter caption")
        }
    }

    // MARK: No route

    @Test func unknownEndsAndOverlappingRanksGiveNoRoute() {
        let good = RankedGraph([[("a", 0)], [("b", 0)], [("c", 90)], [("d", 0)]], [("a", "b"), ("c", "d")])
        let want = good.routed(.right).routes
        #expect(want.count == 2)

        // An end that isn't a node, either way round, and both.
        var g = good
        g.links += [
            .init(id: "from", from: "nowhere", to: "b"), .init(id: "to", from: "a", to: "nowhere"),
            .init(id: "both", from: "x", to: "x"),
        ]
        #expect(same(g.routed(.right).routes, want), "the others are unaffected")

        // Ranks 1 and 2 overlap: what runs between them has no route.
        g = good
        g.links += [.init(id: "between", from: "b", to: "c"), .init(id: "past", from: "a", to: "d")]
        let nodes = g.boxes.map {
            RankRouter.Node(id: $0.id, rank: $0.rank, across: ($0.middle - 50)...($0.middle + 50))
        }
        let o = RankRouter.Options(direction: .right, rankGap: 64)
        let plan = RankRouter.plan(nodes: nodes, links: g.links, options: o)
        let ranks: [ClosedRange<CGFloat>] = [0...60, 124...184, 170...230, 300...360]
        #expect(Set(RankRouter.place(plan, ranks: ranks, along: ranks).keys) == ["0:a-b", "1:c-d"])

        // Ranks or nodes that don't match the plan.
        #expect(RankRouter.place(plan, ranks: [0...60], along: ranks).isEmpty)
        #expect(RankRouter.place(plan, ranks: ranks, along: [0...60]).isEmpty)
        // No nodes, and no links.
        #expect(RankRouter.place(RankRouter.plan(nodes: [], links: g.links, options: o), ranks: [], along: []).isEmpty)
        let bare = RankRouter.plan(nodes: nodes, links: [], options: o)
        #expect(bare.channelWidths == [64, 64, 64, 64, 64])
        #expect(RankRouter.place(bare, ranks: ranks, along: ranks).isEmpty)

        // A node with no usable place: a rank below zero or past any layout's, or a
        // coordinate no canvas has.
        for bad in [
            RankRouter.Node(id: "b", rank: -1, across: -50...50),
            RankRouter.Node(id: "b", rank: .max, across: -50...50),
            RankRouter.Node(id: "b", rank: 1, across: -50...CGFloat.infinity),
            RankRouter.Node(id: "b", rank: 1, across: -1e300...50),
        ] {
            var some = nodes
            some[1] = bad
            let plan = RankRouter.plan(nodes: some, links: g.links, options: o)
            let ranks: [ClosedRange<CGFloat>] = [0...60, 124...184, 248...308, 372...432]
            #expect(Set(RankRouter.place(plan, ranks: ranks, along: ranks).keys) == ["1:c-d", "past"])
        }
        // And a rank with none.
        let far: [ClosedRange<CGFloat>] = [0...60, 124...184, 248...308, 372...CGFloat.infinity]
        let good4 = RankRouter.plan(nodes: nodes, links: g.links, options: o)
        #expect(Set(RankRouter.place(good4, ranks: far, along: far).keys) == ["0:a-b", "between"])
    }

    @Test func aSecondLinkOfTheSameIdIsLeftOut() {
        let g = RankedGraph([[("a", 0)], [("b", 0), ("c", 200)]], [("a", "b")])
        var twice = g
        twice.links.append(.init(id: "0:a-b", from: "a", to: "c"))
        let r = twice.routed(.right)
        #expect(r.routes.count == 1 && r.routes["0:a-b"]!.points.last!.y < 50, "the first keeps the id")
    }

    // MARK: Determinism and scale

    /// Up to `most` nodes in ranks 48 apart or closer, and links between any of them.
    static func random(_ rng: inout RouteRandom, most: Int = 25, links: Int = 40) -> RankedGraph {
        var g = RankedGraph([])
        let n = Int.random(in: 2...most, using: &rng)
        let ranks = Int.random(in: 1...max(1, min(n, 8)), using: &rng)
        let uniform = Bool.random(using: &rng)
        // A line from a node to itself needs the room every layout leaves between neighbours.
        let loops = uniform || Bool.random(using: &rng)
        var next = [CGFloat](repeating: 0, count: ranks)
        for r in 0..<ranks { next[r] = uniform ? 0 : CGFloat(Int.random(in: -200...200, using: &rng)) }
        for i in 0..<n {
            // The first few fill the ranks, so none is empty.
            let r = i < ranks ? i : Int.random(in: 0..<ranks, using: &rng)
            let size: CGFloat = uniform ? 60 : CGFloat(Int.random(in: 20...110, using: &rng) * 2)
            let thick: CGFloat = uniform ? 60 : CGFloat(Int.random(in: 10...80, using: &rng) * 2)
            let gap: CGFloat = uniform ? 48 : CGFloat(Int.random(in: (loops ? 24 : 0)...60, using: &rng))
            g.boxes.append(
                .init(id: NodeID("n\(i)"), rank: r, middle: next[r] + size / 2, size: size, thick: thick))
            next[r] += size + gap
        }
        for i in 0..<Int.random(in: 1...links, using: &rng) {
            let a = Int.random(in: 0..<n, using: &rng)
            let b = Int.random(in: 0..<n, using: &rng)
            if a != b || loops {
                g.links.append(.init(id: "l\(i)", from: NodeID("n\(a)"), to: NodeID("n\(b)")))
            }
        }
        return g
    }

    @Test func inputOrderOfNodesDoesntMatter() {
        var rng = RouteRandom(state: 203)
        for i in 0..<10 {
            let g = Self.random(&rng)
            for d in directions {
                let want = g.routed(d, feedback: i % 2 == 0 ? .direct : .loop)
                #expect(want.routes.count == g.links.count)
                for _ in 0..<100 {
                    var shuffled = g
                    shuffled.boxes.shuffle(using: &rng)
                    let got = shuffled.routed(d, feedback: i % 2 == 0 ? .direct : .loop)
                    #expect(same(got.routes, want.routes))
                    #expect(got.plan.channelWidths == want.plan.channelWidths)
                }
            }
        }
    }

    /// 500 seeded graphs, half with boxes of one size in aligned rows, which is where lines
    /// meet each other's places most.
    @Test func randomGraphsNeverCrossANode() {
        var rng = RouteRandom(state: 777)
        var unresolved: [String] = []
        for i in 0..<500 {
            let g = Self.random(&rng)
            for feedback in [RankRouter.Feedback.direct, .loop] {
                let r = g.routed(i % 2 == 0 ? .right : .down, feedback: feedback)
                #expect(r.routes.count == g.links.count, "graph \(i)")
                #expect(r.isRightAngled, "graph \(i)")
                #expect(r.report.throughNodes.isEmpty, "graph \(i) \(feedback): \(r.report.throughNodes)")
                if r.plan.unresolved > 0 {
                    unresolved.append("\(i) \(feedback): \(g.links.count) links, \(g.boxes.count) nodes")
                } else {
                    #expect(r.report.shared.isEmpty, "graph \(i) \(feedback): \(r.report.shared)")
                }
            }
        }
        print("unresolved: \(unresolved.count) of 1,000: \(unresolved)")
    }
}
