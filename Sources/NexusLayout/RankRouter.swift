import CoreGraphics
import NexusCore

/// Right-angled lines for a layered layout, routed through the strips between its ranks (D777;
/// `docs/plans/0.6-edge-routing-design.md`).
///
/// Every node sits in a rank, so the strip between two ranks (a *channel*) is known to be
/// empty. A line leaves its node into a channel, runs along it, and goes straight through any
/// rank it passes at a place no node covers. `plan` decides everything across the flow (where
/// each line meets its nodes, where it passes each rank, and which track it takes in each
/// channel) and so how wide each channel must be; `place` turns that into points once the
/// ranks have positions.
///
/// The same input gives the same routes to the bit on every device: between entry and exit all
/// coordinates are whole numbers of half points, nothing iterates a dictionary or set, and
/// every order ends in an index.
///
/// Inside, `u` runs along the flow and `v` across it. "Ahead" is the side of a node later ranks
/// are on, "behind" the other. Channel `c` is the strip before rank `c`; channels 0 and
/// `rankCount` are outside the graph.
public enum RankRouter {
    /// How a line against the flow is drawn: straight back, or leaving ahead and coming in
    /// from behind like any other (D781).
    public enum Feedback: Sendable { case direct, loop }

    public struct Node: Sendable {
        public var id: NodeID
        public var rank: Int
        /// Its extent across the flow, on the half-point grid.
        public var across: ClosedRange<CGFloat>
        /// Extra room kept before and after it across the flow (a caption).
        public var clearance: (before: CGFloat, after: CGFloat)

        public init(
            id: NodeID, rank: Int, across: ClosedRange<CGFloat>, clearance: (before: CGFloat, after: CGFloat) = (0, 0)
        ) {
            self.id = id
            self.rank = rank
            self.across = across
            self.clearance = clearance
        }
    }

    public struct Link: Sendable {
        public var id: String
        public var from: NodeID
        public var to: NodeID
        /// A fixed place across the flow for an end (an ER row); nil spreads it.
        public var fromPort: CGFloat?
        public var toPort: CGFloat?
        /// The straight run its caps need at each end.
        public var stub: CGFloat
        /// The label's size, and how far along the line it wants to be (OPN-146). Its place is
        /// the route's `label`.
        public var label: CGSize?
        public var labelAt: CGFloat

        public init(
            id: String, from: NodeID, to: NodeID, fromPort: CGFloat? = nil, toPort: CGFloat? = nil,
            stub: CGFloat = 16, label: CGSize? = nil, labelAt: CGFloat = 0.5
        ) {
            self.id = id
            self.from = from
            self.to = to
            self.fromPort = fromPort
            self.toPort = toPort
            self.stub = stub
            self.label = label
            self.labelAt = labelAt
        }
    }

    public struct Options: Sendable {
        public var direction: GraphLayout.Direction
        public var feedback: Feedback = .direct
        /// The gap between ranks, and the widest it may grow; past that, tracks close up.
        public var rankGap: CGFloat
        public var maxChannel: CGFloat

        public init(direction: GraphLayout.Direction, rankGap: CGFloat) {
            self.direction = direction
            self.rankGap = rankGap
            maxChannel = 6 * rankGap
        }
    }

    /// Everything decided before the ranks are placed: ports, corridors and tracks.
    public struct Plan: Sendable {
        /// How wide each channel should be, `0...rankCount`.
        public internal(set) var channelWidths: [CGFloat] = []
        /// Links left sharing a line because no order or port separates them.
        public internal(set) var unresolved = 0
        /// Labels in a channel that would have to be wider than it may be to keep them apart.
        public var crowdedLabels: Int { labels.count { $0.isCrowded } }

        var direction = GraphLayout.Direction.right
        var rankCount = 0
        var nodeCount = 0
        var channelStubs: [Int] = []
        /// Every link's id, and a path for each that has both its nodes.
        var ids: [String] = []
        var paths: [Path] = []
        /// Each path's places across the flow, `Path.steps + 1` of them from `Path.first`: its
        /// port, where it passes each rank, its other port. Step `k` is what it does in its
        /// `k`th channel, from place `k` to place `k + 1`.
        var places: [Int] = []
        /// By the place a step starts from: its track, and how many its cluster has. No tracks
        /// means it goes straight through.
        var tracks: [Int] = []
        var clusters: [Int] = []
        /// Where labels go, and the room kept for them (`RankRouter+Labels.swift`). Empty when no
        /// link has one.
        var labels: [Label] = []
        var rooms: [LabelRoom] = []
        /// By the place a step starts from, when labels sit on runs: how much farther its track is
        /// from its cluster's first than tracks alone would put it, and how much longer its
        /// cluster is.
        var shifts: [Int] = []
        var spreads: [Int] = []
    }

    struct Path: Sendable {
        /// The link's place in the input.
        var link: Int
        /// Nodes, oriented: it leaves `from` ahead and enters `to` from behind.
        var from: Int
        var to: Int
        /// Its points are to be reversed: it was drawn against the flow.
        var reversed: Bool
        var first: Int
        var steps: Int
        /// Its first channel, and which way it goes from there: 1 along the flow, -1 against.
        var channel: Int
        var way: Int
    }

    // Half points.
    static let margin = 16
    static let trackPitch = 16
    static let portPitch = 48
    static let portInset = 8
    static let slideStep = 8
    static let bendCost = 100
    static let minStub = 32
    /// Farther than any walk goes.
    static let anywhere = 1_000_000_000
    /// Past this a coordinate is bad input, and so is a rank past `maxRank`.
    static let limit: CGFloat = 50_000_000
    static let maxRank = 100_000

    static func half(_ x: CGFloat) -> Int { Int((x * 2).rounded()) }
    static func isUsable(_ r: ClosedRange<CGFloat>) -> Bool { r.lowerBound > -limit && r.upperBound < limit }
}

// MARK: Plan

extension RankRouter {
    /// Ports, corridors and tracks for `links`, and the width each channel needs for them. A
    /// link with an end that isn't among `nodes` gets no route.
    ///
    /// A link from a node to itself gets none either: loops are drawn the one way everywhere,
    /// by `RelationshipGeometry.loop`, and `Node.clearance` keeps lines off them.
    ///
    /// Links take their corridors in the order given, so that order is part of the input; the
    /// order of `nodes` isn't.
    public static func plan(nodes: [Node], links: [Link], options: Options) -> Plan {
        var index = [NodeID: Int](minimumCapacity: nodes.count)
        var i = 0
        while i < nodes.count {
            let id = nodes[i].id
            if index[id] == nil { index[id] = i }
            i += 1
        }
        var ends: [Int] = []
        ends.reserveCapacity(links.count * 2)
        i = 0
        while i < links.count {
            ends.append(index[links[i].from] ?? -1)
            ends.append(index[links[i].to] ?? -1)
            i += 1
        }
        return plan(nodes: nodes, links: links, ends: ends, options: options)
    }

    /// `ends`: each link's two nodes by their place in `nodes`, -1 for one that isn't there.
    static func plan(
        nodes: [Node], links: [Link], ends: [Int], options: Options, boundaries: Boundaries? = nil
    ) -> Plan {
        let planner = RankPlanner(nodes: nodes, links: links, ends: ends, options: options)
        planner.boundaries = boundaries
        planner.run()
        return planner.plan
    }
}

/// A block of whole numbers handed out in runs, all freed together.
///
/// The router's inner loops read and write these through pointers. An unoptimised build, which
/// is what the tests' budget is measured in (D777), calls a function for every array access and
/// several for a loop over a range; a pointer's subscript and a `while` cost next to nothing.
final class RankScratch {
    private var blocks: [UnsafeMutablePointer<Int>] = []
    private var fractions: [Doubles] = []
    /// How many whole numbers have been handed out.
    private(set) var taken = 0

    /// `count` numbers, each `value`.
    func take(_ count: Int, _ value: Int = 0) -> UnsafeMutablePointer<Int> {
        taken += count
        let p = UnsafeMutablePointer<Int>.allocate(capacity: count + 1)
        var i = 0
        while i <= count {
            p[i] = value
            i += 1
        }
        blocks.append(p)
        return p
    }

    /// `count` numbers with fractions, each `value`.
    func numbers(_ count: Int, _ value: Double = 0) -> Doubles {
        let p = Doubles.allocate(capacity: count + 1)
        p.initialize(repeating: value, count: count + 1)
        fractions.append(p)
        return p
    }

    /// The numbers of `list`, or none.
    func copy(_ list: [Int]) -> UnsafeMutablePointer<Int> {
        let p = UnsafeMutablePointer<Int>.allocate(capacity: list.count + 1)
        list.withUnsafeBufferPointer { b in
            if let from = b.baseAddress { p.initialize(from: from, count: b.count) }
        }
        blocks.append(p)
        return p
    }

    deinit {
        for p in blocks { p.deallocate() }
        for p in fractions { p.deallocate() }
    }
}

typealias Ints = UnsafeMutablePointer<Int>
typealias Doubles = UnsafeMutablePointer<Double>

final class RankPlanner {
    var plan = RankRouter.Plan()
    let nodes: [RankRouter.Node]
    let links: [RankRouter.Link]
    let ends: [Int]
    let options: RankRouter.Options
    let scratch = RankScratch()
    @exclusivity(unchecked) var boundaries: RankRouter.Boundaries?

    // Nodes.
    let rank: Ints
    let lo: Ints
    let hi: Ints
    // Paths, one per link that has a route.
    @exclusivity(unchecked) var count = 0
    let source: Ints
    let target: Ints
    let first: Ints
    let steps: Ints
    let channel: Ints
    let way: Ints
    /// The place its source's end is fixed at, and its target's.
    let fixedSource: Ints
    let fixedTarget: Ints
    /// By path, its label's size along the flow and across it, both 0 without one, and where
    /// along the path it wants to be, in thousandths.
    let labelAlong: Ints
    let labelAcross: Ints
    let labelWant: Ints
    /// By path, the step whose run its label sits on; -1 for none.
    let labelStep: Ints
    @exclusivity(unchecked) var labelled = 0
    /// By place: `Plan.shifts` and `Plan.spreads`.
    @exclusivity(unchecked) var shift: Ints
    @exclusivity(unchecked) var spread: Ints
    /// By place: where across the flow, the track of the step starting there, and its cluster's.
    @exclusivity(unchecked) var place: Ints
    @exclusivity(unchecked) var track: Ints
    @exclusivity(unchecked) var cluster: Ints

    static let none = Int.min

    init(nodes: [RankRouter.Node], links: [RankRouter.Link], ends: [Int], options: RankRouter.Options) {
        self.nodes = nodes
        self.links = links
        self.ends = ends
        self.options = options
        rank = scratch.take(nodes.count, -1)
        lo = scratch.take(nodes.count)
        hi = scratch.take(nodes.count)
        source = scratch.take(links.count)
        target = scratch.take(links.count)
        first = scratch.take(links.count)
        steps = scratch.take(links.count)
        channel = scratch.take(links.count)
        way = scratch.take(links.count)
        fixedSource = scratch.take(links.count, Self.none)
        fixedTarget = scratch.take(links.count, Self.none)
        labelAlong = scratch.take(links.count)
        labelAcross = scratch.take(links.count)
        labelWant = scratch.take(links.count)
        labelStep = scratch.take(links.count, -1)
        place = scratch.take(0)
        track = place
        cluster = place
        shift = place
        spread = place
        blockStart = place
        blockCount = place
        blockLo = place
        blockHi = place
        blockSeen = place
    }

    func run() {
        readNodes()
        orient()
        placePorts()
        findCorridors()
        assignTracks()
        finish()
    }

    // MARK: 1. Orient

    func readNodes() {
        var ranks = 0
        var i = 0
        while i < nodes.count {
            let n = nodes[i]
            if n.rank >= 0 && n.rank < RankRouter.maxRank && RankRouter.isUsable(n.across) {
                rank[i] = n.rank
                lo[i] = RankRouter.half(n.across.lowerBound)
                hi[i] = RankRouter.half(n.across.upperBound)
                if n.rank >= ranks { ranks = n.rank + 1 }
            }
            i += 1
        }
        plan.rankCount = ranks
        plan.nodeCount = nodes.count
        plan.direction = options.direction
    }

    func orient() {
        plan.ids.reserveCapacity(links.count)
        plan.paths.reserveCapacity(links.count)
        var places = 0
        var i = 0
        while i < links.count {
            var a = ends[i * 2]
            var b = ends[i * 2 + 1]
            let link = links[i]
            plan.ids.append(link.id)
            i += 1
            // A line from a node to itself is the scene's to draw (`RelationshipGeometry.loop`).
            guard a >= 0 && b >= 0 && a != b && rank[a] >= 0 && rank[b] >= 0 else { continue }
            let l = count
            var reversed = false
            if rank[a] > rank[b] && options.feedback == .direct {
                swap(&a, &b)
                reversed = true
            }
            channel[l] = rank[a] + 1
            way[l] = rank[b] > rank[a] ? 1 : -1
            steps[l] = way[l] * (rank[b] - rank[a] - 1) + 1
            source[l] = a
            target[l] = b
            first[l] = places
            places += steps[l] + 1
            if let p = reversed ? link.toPort : link.fromPort { fixedSource[l] = fixed(p, a) }
            if let p = reversed ? link.fromPort : link.toPort { fixedTarget[l] = fixed(p, b) }
            if let size = link.label { readLabel(size, at: link.labelAt, l, reversed: reversed) }
            plan.paths.append(
                RankRouter.Path(
                    link: i - 1, from: a, to: b, reversed: reversed, first: first[l], steps: steps[l],
                    channel: channel[l], way: way[l]))
            count += 1
        }
        place = scratch.take(places)
        track = scratch.take(places)
        cluster = scratch.take(places)
        if labelled > 0 && options.direction == .down {
            shift = scratch.take(places)
            spread = scratch.take(places)
        }
    }

    /// A fixed port, kept on its node's edge.
    func fixed(_ port: CGFloat, _ node: Int) -> Int {
        guard port > -RankRouter.limit && port < RankRouter.limit else { return Self.none }
        return min(max(RankRouter.half(port), lo[node]), hi[node])
    }

    // MARK: 3. Ports

    /// Where each path's source and target ends are, by path.
    func sourcePlace(_ l: Int) -> Int { first[l] }
    func targetPlace(_ l: Int) -> Int { first[l] + steps[l] }

    func placePorts() {
        // Ends by side: a node's behind is side 2n, its ahead 2n + 1. An end is 2l for a
        // path's source and 2l + 1 for its target.
        let sides = nodes.count * 2
        let start = scratch.take(sides + 1)
        var l = 0
        while l < count {
            start[source[l] * 2 + 1] += 1
            start[target[l] * 2] += 1
            l += 1
        }
        var total = 0
        var s = 0
        while s <= sides {
            let n = start[s]
            start[s] = total
            total += n
            s += 1
        }
        let fill = scratch.take(sides)
        let end = scratch.take(total)
        let key = scratch.take(total)
        l = 0
        while l < count {
            let a = source[l]
            let b = target[l]
            var at = start[a * 2 + 1] + fill[a * 2 + 1]
            fill[a * 2 + 1] += 1
            end[at] = l * 2
            key[at] = lo[b] + hi[b]
            at = start[b * 2] + fill[b * 2]
            fill[b * 2] += 1
            end[at] = l * 2 + 1
            key[at] = lo[a] + hi[a]
            l += 1
        }
        let spareKey = scratch.take(total)
        let spareEnd = scratch.take(total)
        s = 0
        while s < sides {
            let n = start[s + 1] - start[s]
            if n > 0 {
                sort(key + start[s], end + start[s], n, spareKey, spareEnd)
                spread(end + start[s], n, node: s / 2)
            }
            s += 1
        }
        // A line alone on its side lines up with its other end when it can, and is straight.
        l = 0
        while l < count {
            if way[l] == 1 {
                let a = source[l]
                let b = target[l]
                let p = sourcePlace(l)
                let q = targetPlace(l)
                if place[p] != place[q] {
                    let slack = 2 * RankRouter.portInset
                    if fixedSource[l] == Self.none && start[a * 2 + 2] - start[a * 2 + 1] == 1
                        && place[q] >= lo[a] + slack && place[q] <= hi[a] - slack
                    {
                        place[p] = place[q]
                    } else if fixedTarget[l] == Self.none && start[b * 2 + 1] - start[b * 2] == 1
                        && place[p] >= lo[b] + slack && place[p] <= hi[b] - slack
                    {
                        place[q] = place[p]
                    }
                }
            }
            l += 1
        }
    }

    /// Spreads one side's `n` ends, already in order, round its middle.
    func spread(_ ends: Ints, _ n: Int, node: Int) {
        let length = hi[node] - lo[node]
        let twice = lo[node] + hi[node]
        let pitch = labelled > 0 && options.direction == .down ? labelPitch(ends, n, length) : RankRouter.portPitch
        let roomy = pitch * (n + 1) <= length
        var anyFixed = false
        var i = 0
        while i < n {
            let l = ends[i] / 2
            let isSource = ends[i] % 2 == 0
            let at = isSource ? sourcePlace(l) : targetPlace(l)
            let set = isSource ? fixedSource[l] : fixedTarget[l]
            if set != Self.none {
                place[at] = set
                anyFixed = true
            } else if roomy {
                place[at] = (twice + (2 * i - n + 1) * pitch) / 2
            } else {
                place[at] = lo[node] + length * (i + 1) / (n + 1)
            }
            i += 1
        }
        guard n > 1 else { return }
        // Fixed ports stay; a spread one that fell on another moves off it. Two at the same
        // fixed place, or more than the side has half points for, share a line.
        if anyFixed {
            let used = scratch.take(n)
            i = 0
            while i < n {
                used[i] = place[endPlace(ends[i])]
                i += 1
            }
            i = 0
            while i < n {
                let l = ends[i] / 2
                let isFixed = (ends[i] % 2 == 0 ? fixedSource[l] : fixedTarget[l]) != Self.none
                if uses(used, n, used[i]) > 1 {
                    if !isFixed, let v = slide(from: used[i], node: node, used: used, n) {
                        place[endPlace(ends[i])] = v
                        used[i] = v
                    } else {
                        // Counted once for each beyond the first.
                        var j = 0
                        while j < i && used[j] != used[i] { j += 1 }
                        if j < i { plan.unresolved += 1 }
                    }
                }
                i += 1
            }
        } else if length <= n {
            i = 1
            while i < n {
                if place[endPlace(ends[i])] == place[endPlace(ends[i - 1])] { plan.unresolved += 1 }
                i += 1
            }
        }
    }

    /// Where an end is: `2l` for path `l`'s source, `2l + 1` for its target.
    func endPlace(_ end: Int) -> Int { end % 2 == 0 ? sourcePlace(end / 2) : targetPlace(end / 2) }

    func uses(_ used: Ints, _ n: Int, _ v: Int) -> Int {
        var i = 0
        var hits = 0
        while i < n {
            if used[i] == v { hits += 1 }
            i += 1
        }
        return hits
    }

    /// The nearest place to `v` inside `node`, by steps, that nothing in `used` is at.
    func slide(from v: Int, node: Int, used: Ints, _ n: Int) -> Int? {
        let from = lo[node] + RankRouter.portInset
        let to = hi[node] - RankRouter.portInset
        var step = RankRouter.slideStep
        while v + step <= to || v - step >= from {
            if v + step <= to && v + step >= from && uses(used, n, v + step) == 0 { return v + step }
            if v - step >= from && v - step <= to && uses(used, n, v - step) == 0 { return v - step }
            step += RankRouter.slideStep
        }
        return nil
    }

    // MARK: 2 and 4. Blocks and corridors

    /// Each rank's blocks: where across the flow nothing may pass, sorted and apart. A path that
    /// takes a corridor blocks it for the next.
    @exclusivity(unchecked) var blockStart: Ints
    @exclusivity(unchecked) var blockCount: Ints
    @exclusivity(unchecked) var blockLo: Ints
    @exclusivity(unchecked) var blockHi: Ints
    /// By rank, the block a walk last looked at.
    @exclusivity(unchecked) var blockSeen: Ints

    func findBlocks() {
        let ranks = plan.rankCount
        let size = scratch.take(ranks + 1)
        let start = scratch.take(ranks + 1)
        blockCount = scratch.take(ranks)
        blockSeen = scratch.take(ranks)
        // Room for each node and for each corridor.
        var i = 0
        while i < nodes.count {
            if rank[i] >= 0 { size[rank[i]] += 1 }
            i += 1
        }
        var l = 0
        while l < count {
            var r = way[l] == 1 ? channel[l] : channel[l] - 1
            var k = 1
            while k < steps[l] {
                size[r] += 1
                r += way[l]
                k += 1
            }
            l += 1
        }
        var total = 0
        var r = 0
        while r <= ranks {
            start[r] = total
            total += size[r]
            r += 1
        }
        blockStart = start
        blockLo = scratch.take(total)
        blockHi = scratch.take(total)
        let spareLo = scratch.take(total)
        let spareHi = scratch.take(total)
        i = 0
        while i < nodes.count {
            let r = rank[i]
            if r >= 0 {
                let at = start[r] + blockCount[r]
                blockCount[r] += 1
                let extra = nodes[i].clearance
                let before = extra.before > 0 && extra.before < RankRouter.limit ? RankRouter.half(extra.before) : 0
                let after = extra.after > 0 && extra.after < RankRouter.limit ? RankRouter.half(extra.after) : 0
                blockLo[at] = lo[i] - RankRouter.margin - before
                blockHi[at] = hi[i] + RankRouter.margin + after
            }
            i += 1
        }
        r = 0
        while r < ranks {
            let los = blockLo + start[r]
            let his = blockHi + start[r]
            let n = blockCount[r]
            sort(los, his, n, spareLo, spareHi)
            var kept = 0
            i = 0
            while i < n {
                if kept > 0 && los[i] < his[kept - 1] {
                    if his[i] > his[kept - 1] { his[kept - 1] = his[i] }
                } else {
                    los[kept] = los[i]
                    his[kept] = his[i]
                    kept += 1
                }
                i += 1
            }
            blockCount[r] = kept
            r += 1
        }
    }

    /// The first of rank `r`'s blocks that ends after `v`.
    func block(_ r: Int, after v: Int) -> Int {
        let his = blockHi + blockStart[r]
        var a = 0
        var b = blockCount[r]
        while a < b {
            let m = (a + b) / 2
            if his[m] > v { b = m } else { a = m + 1 }
        }
        return a
    }

    /// The nearest free place to `v` in every rank `r0...r1`, only ever going up in `v` or
    /// only down. Beyond a rank's outermost blocks everything is free, so there is one.
    /// Gives up `reach` away, and is then somewhere past that.
    func free(_ v: Int, _ r0: Int, _ r1: Int, up: Bool, reach: Int) -> Int {
        let (los, his, start, counts) = (blockLo, blockHi, blockStart, blockCount)
        let end = up ? v + reach : v - reach
        let seen = blockSeen
        var v = v
        var r = r0
        var clear = 0
        var checks = 0
        let ranks = r1 - r0 + 1
        while clear < ranks {
            // The block `v` is in, if any: the first that ends after it. The first time in a
            // rank it is searched for; after that it is near the last one, the way `v` went.
            let first = start[r]
            let last = first + counts[r]
            var a = first
            if checks < ranks {
                var b = last
                while a < b {
                    let m = (a + b) / 2
                    if his[m] > v { b = m } else { a = m + 1 }
                }
                checks += 1
            } else {
                a = seen[r]
                if up {
                    while a < last && his[a] <= v { a += 1 }
                } else {
                    while a > first && his[a - 1] > v { a -= 1 }
                }
            }
            seen[r] = a
            if a < last && los[a] < v {
                v = up ? his[a] : los[a]
                if up ? v > end : v < end { return v }
                clear = 0
            }
            clear += 1
            r = r == r1 ? r0 : r + 1
        }
        return v
    }

    /// Blocks a corridor at `v` in rank `r` for later paths.
    func take(_ v: Int, _ r: Int) {
        let los = blockLo + blockStart[r]
        let his = blockHi + blockStart[r]
        let count = blockCount[r]
        var low = v - RankRouter.trackPitch
        var high = v + RankRouter.trackPitch
        let i = block(r, after: low)
        var j = i
        while j < count && los[j] < high {
            if los[j] < low { low = los[j] }
            if his[j] > high { high = his[j] }
            j += 1
        }
        if j == i {
            var k = count
            while k > i {
                los[k] = los[k - 1]
                his[k] = his[k - 1]
                k -= 1
            }
            blockCount[r] += 1
        } else if j > i + 1 {
            var k = j
            while k < count {
                los[k - j + i + 1] = los[k]
                his[k - j + i + 1] = his[k]
                k += 1
            }
            blockCount[r] -= j - i - 1
        }
        los[i] = low
        his[i] = high
    }

    /// `abs(a - b)`, which is generic and so slow in an unoptimised build.
    func distance(_ a: Int, _ b: Int) -> Int { a > b ? a - b : b - a }

    /// What a run from `a` to `b` costs: its length and its two bends.
    func cost(_ a: Int, _ b: Int) -> Int { a == b ? 0 : distance(a, b) + 2 * RankRouter.bendCost }

    func findCorridors() {
        var most = 0
        var l = 0
        while l < count {
            if steps[l] > most { most = steps[l] }
            l += 1
        }
        guard most > 1 else { return }
        findBlocks()
        let stepped = scratch.take(most)
        let detours = boundaries.map { Detours($0.count, scratch) }
        l = 0
        while l < count {
            let passed = steps[l] - 1
            if passed > 0 {
                let from = place[sourcePlace(l)]
                let to = place[targetPlace(l)]
                let near = way[l] == 1 ? channel[l] : channel[l] - 1
                let far = near + way[l] * (passed - 1)
                let r0 = min(near, far)
                let r1 = max(near, far)

                let straight = from == to ? 0 : cost(from, to)
                var ownPlaces = false
                var best = from
                var bestCost = Int.max
                // Straight on from one end or the other: nothing is cheaper.
                if free(from, r0, r1, up: true, reach: 0) == from {
                    bestCost = straight
                } else if to != from && free(to, r0, r1, up: true, reach: 0) == to {
                    best = to
                    bestCost = straight
                }
                var r = near
                var i = 0
                if bestCost != straight {
                    // A place of its own in each rank it passes, the nearest free one that
                    // heads for the target.
                    var own = 0
                    var at = from
                    while i < passed {
                        let down = free(at, r, r, up: false, reach: RankRouter.anywhere)
                        var next = down
                        if down != at {
                            let up = free(at, r, r, up: true, reach: RankRouter.anywhere)
                            if distance(up, at) + distance(up, to) < distance(down, at) + distance(down, to) {
                                next = up
                            }
                        }
                        own += cost(at, next)
                        stepped[i] = next
                        at = next
                        r += way[l]
                        i += 1
                    }
                    own += cost(at, to)

                    // Or one place for them all, down or up from either end, which it takes
                    // when that costs no more. A walk stops where its cost would pass the
                    // best so far: every step beyond the two ends counts twice, and it turns
                    // off each of them.
                    ownPlaces = true
                    bestCost = own + 1
                    let between = distance(from, to)
                    i = 0
                    while i < 4 {
                        let origin = i < 2 ? from : to
                        let other = i < 2 ? to : from
                        let up = i % 2 == 1
                        let past = max(0, (bestCost - between - 4 * RankRouter.bendCost) / 2)
                        let towards = up ? other > origin : other < origin
                        let v = free(origin, r0, r1, up: up, reach: towards ? between + past : past)
                        let c = cost(from, v) + cost(v, to)
                        if c < bestCost {
                            best = v
                            bestCost = c
                            ownPlaces = false
                        }
                        i += 1
                    }
                }
                r = near
                i = 0
                while i < passed {
                    place[first[l] + 1 + i] = ownPlaces ? stepped[i] : best
                    i += 1
                }
                if let boundaries, let detours { keepOff(boundaries, detours, l) }
                i = 0
                while i < passed {
                    take(place[first[l] + 1 + i], r)
                    r += way[l]
                    i += 1
                }
            }
            l += 1
        }
    }

    // MARK: 5. Runs and tracks

    func assignTracks() {
        // Every path's steps, by channel, in link order.
        let channels = plan.rankCount + 1
        let start = scratch.take(channels + 1)
        var l = 0
        while l < count {
            var c = channel[l]
            var k = 0
            while k < steps[l] {
                start[c] += 1
                c += way[l]
                k += 1
            }
            l += 1
        }
        var total = 0
        var most = 0
        var c = 0
        while c <= channels {
            let n = start[c]
            if n > most { most = n }
            start[c] = total
            total += n
            c += 1
        }
        let fill = scratch.take(channels)
        let stepPath = scratch.take(total)
        let stepIndex = scratch.take(total)
        l = 0
        while l < count {
            var c = channel[l]
            var k = 0
            while k < steps[l] {
                let at = start[c] + fill[c]
                fill[c] += 1
                stepPath[at] = l
                stepIndex[at] = k
                c += way[l]
                k += 1
            }
            l += 1
        }

        let stubs = scratch.take(channels)
        l = 0
        while l < count {
            // The room its caps need where it leaves and arrives.
            let asked = links[plan.paths[l].link].stub
            var stub = asked > 0 && asked < RankRouter.limit ? Int((asked * 2).rounded(.up)) : 0
            if stub < RankRouter.minStub { stub = RankRouter.minStub }
            let a = channel[l]
            let b = a + way[l] * (steps[l] - 1)
            if stub > stubs[b] { stubs[b] = stub }
            if stub > stubs[a] { stubs[a] = stub }
            l += 1
        }
        if let boundaries { clearBoxes(boundaries, stepPath, stepIndex, start, stubs) }

        // A gap no canvas has is bad input, like such a coordinate.
        let gap = options.rankGap > 0 && options.rankGap < RankRouter.limit ? options.rankGap : 0
        let widest = options.maxChannel > 0 && options.maxChannel < RankRouter.limit ? options.maxChannel : gap
        if labelled > 0 && options.direction == .down {
            chooseGaps(stepPath, stepIndex, start, stubs, widest: RankRouter.half(widest))
        }
        let work = Channel(most, scratch)
        // How long each channel's longest cluster is, from its first track to its last.
        let spans = scratch.take(channels)
        c = 0
        while c < channels {
            let n = start[c + 1] - start[c]
            if n > 0 { spans[c] = assignTracks(stepPath + start[c], stepIndex + start[c], n, work) }
            c += 1
        }
        if labelled > 0 {
            if options.direction == .right {
                placeLabels(stepPath, stepIndex, start, stubs, spans, widest: RankRouter.half(widest))
            } else {
                countCrowded(stubs, spans, widest: RankRouter.half(widest))
            }
        }
        c = 0
        while c < channels {
            let room = plan.rooms.isEmpty ? 0 : plan.rooms[c].near + plan.rooms[c].far
            let need = 2 * stubs[c] + spans[c] + room
            plan.channelWidths.append(max(gap, min(CGFloat(need) / 2, widest)))
            plan.channelStubs.append(stubs[c])
            c += 1
        }
    }

    /// One channel's working lists.
    final class Channel {
        /// Runs: the path and step, where each starts and ends across the flow.
        let path, step, from, to: Ints
        /// Runs that must have an earlier track, two at most each, and where across the flow
        /// the two would overlap; -1 for none.
        let before, beforeAt: Ints
        /// Where runs meet the channel's near and far sides, and which run does.
        let near, nearRun, far, farRun: Ints
        let used, slots, state, stack, order, low, high, height, key, spare, spareKey: Ints
        /// Where lines cross this channel's tracks, sorted, with which do (`listCrossings`).
        let crossAt, crossBy: Ints
        @exclusivity(unchecked) var crossings = 0
        /// How many steps the channel has.
        @exclusivity(unchecked) var steps = 0
        /// The few of those near the label in hand.
        let close: Ints
        /// By track of the cluster in hand: 1 when a label sits on it, then how far along it is.
        let flags: Ints

        init(_ n: Int, _ scratch: RankScratch) {
            path = scratch.take(n)
            step = scratch.take(n)
            from = scratch.take(n)
            to = scratch.take(n)
            before = scratch.take(n * 2)
            beforeAt = scratch.take(n * 2)
            near = scratch.take(n * 2)
            nearRun = scratch.take(n * 2)
            far = scratch.take(n * 2)
            farRun = scratch.take(n * 2)
            used = scratch.take(n * 2)
            slots = scratch.take(n)
            state = scratch.take(n)
            stack = scratch.take(n)
            order = scratch.take(n)
            low = scratch.take(n)
            high = scratch.take(n)
            height = scratch.take(n)
            key = scratch.take(n * 2)
            spare = scratch.take(n * 2)
            spareKey = scratch.take(n * 2)
            flags = scratch.take(n)
            crossAt = scratch.take(n * 2)
            crossBy = scratch.take(n * 2)
            close = scratch.take(RankPlanner.closest * 2)
        }
    }

    /// Gives one channel's `n` steps their tracks; how long its longest cluster is.
    func assignTracks(_ paths: Ints, _ stepIndex: Ints, _ n: Int, _ w: Channel) -> Int {
        // Held here rather than read from the objects at every step.
        let (first, steps, way, place) = (self.first, self.steps, self.way, self.place)
        let (runPath, runStep, from, to, before, beforeAt) = (w.path, w.step, w.from, w.to, w.before, w.beforeAt)
        let (near, nearRun, far, farRun) = (w.near, w.nearRun, w.far, w.farRun)
        let (stack, order, key, spare, spareKey) = (w.stack, w.order, w.key, w.spare, w.spareKey)
        let (lows, highs, heights) = (w.low, w.high, w.height)
        var runs = 0
        var nears = 0
        var fars = 0
        // Labels that sit on this channel's runs. A straight line's label takes a track too.
        let labelStep = self.labelStep
        var labels = 0
        var i = 0
        while i < n {
            let l = paths[i]
            let k = stepIndex[i]
            let a = place[first[l] + k]
            i += 1
            let b = place[first[l] + k + 1]
            let hasLabel = labelStep[l] == k
            if hasLabel { labels += 1 }
            if a == b {
                if hasLabel {
                    runPath[runs] = l
                    runStep[runs] = k
                    from[runs] = a
                    to[runs] = b
                    before[runs * 2] = -1
                    before[runs * 2 + 1] = -1
                    runs += 1
                }
                continue
            }
            runPath[runs] = l
            runStep[runs] = k
            from[runs] = a
            to[runs] = b
            before[runs * 2] = -1
            before[runs * 2 + 1] = -1
            // A path with the flow comes from the near side and leaves on the far one. One
            // against it does the opposite, but for leaving its source and reaching its target.
            if way[l] == 1 || k == 0 {
                near[nears] = a
                nearRun[nears] = runs
                nears += 1
            } else {
                far[fars] = a
                farRun[fars] = runs
                fars += 1
            }
            if way[l] == 1 || k == steps[l] - 1 {
                far[fars] = b
                farRun[fars] = runs
                fars += 1
            } else {
                near[nears] = b
                nearRun[nears] = runs
                nears += 1
            }
            runs += 1
        }
        guard runs > 0 else { return 0 }
        guard runs > 1 || labels > 0 else {
            cluster[first[runPath[0]] + runStep[0]] = 1
            return 0
        }

        // Where one run leaves on the near side at the place another leaves on the far side,
        // the first must turn before the second, or the two lie on top of each other.
        sort(near, nearRun, nears, spareKey, spare)
        sort(far, farRun, fars, spareKey, spare)
        var constrained = false
        i = 0
        var j = 0
        while i < fars {
            while j < nears && near[j] < far[i] { j += 1 }
            let a = farRun[i]
            if j < nears && near[j] == far[i] {
                let b = nearRun[j]
                if b != a {
                    let slot = before[a * 2] < 0 ? a * 2 : a * 2 + 1
                    before[slot] = b
                    beforeAt[slot] = far[i]
                    constrained = true
                }
            }
            i += 1
        }
        if constrained { breakCycles(paths, stepIndex, n, runs, w) }

        // The base order: runs towards lower places first, by ascending start, then runs
        // towards higher ones, by descending start, so runs of one direction don't cross.
        var lower = 0
        i = 0
        while i < runs {
            if to[i] <= from[i] {
                key[lower] = from[i]
                order[lower] = i
                lower += 1
            }
            i += 1
        }
        var at = lower
        i = 0
        while i < runs {
            if to[i] > from[i] {
                key[at] = -from[i]
                order[at] = i
                at += 1
            }
            i += 1
        }
        sort(key, order, lower, spareKey, spare)
        sort(key + lower, order + lower, runs - lower, spareKey, spare)
        if constrained { putBefore(runs, w) }

        // One more than the highest track among earlier runs it touches. Looked for from the
        // highest down, through each track's runs, so a crowded channel soon has its answer.
        let (lastOn, earlier) = (w.flags, w.state)
        let (hold, gap) = (RankRouter.labelHold, RankRouter.labelGap / 2)
        var highestTrack = 0
        var span = 0
        i = 0
        while i < runs {
            let run = order[i]
            let a = from[run]
            let b = to[run]
            var low = a < b ? a : b
            var high = a < b ? b : a
            // A label may stand past either end of its run.
            if labels > 0 && labelStep[runPath[run]] == runStep[run] {
                let across = labelAcross[runPath[run]]
                let past = across - hold > across / 2 ? across - hold : across / 2
                low -= past + gap
                high += past + gap
            }
            var t = highestTrack
            while t > 0 {
                j = lastOn[t - 1]
                while j >= 0 && (lows[j] > high || highs[j] < low) { j = earlier[j] }
                if j >= 0 { break }
                t -= 1
            }
            if t == highestTrack {
                highestTrack += 1
                lastOn[t] = -1
            }
            earlier[i] = lastOn[t]
            lastOn[t] = i
            lows[i] = low
            highs[i] = high
            heights[i] = t + 1
            track[first[runPath[run]] + runStep[run]] = t
            i += 1
        }

        if labels > 0 { listCrossings(paths, stepIndex, n, runs, w) }

        // Clusters: runs that touch, directly or through others.
        i = 0
        while i < runs {
            key[i] = lows[i]
            stack[i] = i
            i += 1
        }
        sort(key, stack, runs, spareKey, spare)
        i = 0
        while i < runs {
            var reach = highs[stack[i]]
            var highest = heights[stack[i]]
            j = i + 1
            while j < runs && lows[stack[j]] <= reach {
                if highs[stack[j]] > reach { reach = highs[stack[j]] }
                if heights[stack[j]] > highest { highest = heights[stack[j]] }
                j += 1
            }
            var length = (highest - 1) * RankRouter.trackPitch
            if labels > 0 {
                length += placeRunLabels(cluster: i, j, highest, w)
            }
            if length > span { span = length }
            while i < j {
                let run = order[stack[i]]
                cluster[first[runPath[run]] + runStep[run]] = highest
                i += 1
            }
        }
        return span
    }

    /// Runs that must each come before the next, round in a circle, have no order. One of
    /// their ports slides to a place of its own, which takes it out of the circle; when none
    /// can, the circle is broken at its lowest run and those two share a line.
    func breakCycles(_ paths: Ints, _ stepIndex: Ints, _ n: Int, _ runs: Int, _ w: Channel) {
        // Every place taken on either side of the channel, by lines that go straight through too.
        var places = 0
        var i = 0
        while i < n {
            let at = first[paths[i]] + stepIndex[i]
            w.used[places] = place[at]
            w.used[places + 1] = place[at + 1]
            places += 2
            i += 1
        }
        let slots = w.slots
        var root = 0
        i = 0
        while i < runs {
            w.state[i] = 0
            i += 1
        }
        while root < runs {
            guard w.state[root] == 0, let cycle = findCycle(from: root, slots, w) else {
                root += 1
                continue
            }
            // The circle is `stack[cycle.start..<cycle.end]`, each run after the next one in it.
            var broken = false
            var lowest = -1
            var tried = -1
            while !broken {
                // The circle's runs from the lowest up.
                var at = -1
                i = cycle.start
                while i < cycle.end {
                    if w.stack[i] > tried && (at < 0 || w.stack[i] < w.stack[at]) { at = i }
                    i += 1
                }
                guard at >= 0 else { break }
                if lowest < 0 { lowest = at }
                let run = w.stack[at]
                tried = run
                let l = w.path[run]
                let previous = w.stack[at == cycle.start ? cycle.end - 1 : at - 1]
                // Its source's port, if that is where the run before it in the circle meets it.
                let into = slots[previous]
                let out = slots[run]
                if w.step[run] == 0, fixedSource[l] == Self.none, w.beforeAt[into] == w.from[run],
                    let v = slide(from: w.from[run], node: source[l], used: w.used, places)
                {
                    replace(w.from[run], v, w.used, places)
                    w.from[run] = v
                    place[sourcePlace(l)] = v
                    w.before[into] = -1
                    broken = true
                } else if w.step[run] == steps[l] - 1, fixedTarget[l] == Self.none, w.beforeAt[out] == w.to[run],
                    let v = slide(from: w.to[run], node: target[l], used: w.used, places)
                {
                    replace(w.to[run], v, w.used, places)
                    w.to[run] = v
                    place[targetPlace(l)] = v
                    w.before[out] = -1
                    broken = true
                }
            }
            if !broken {
                w.before[slots[w.stack[lowest]]] = -1
                plan.unresolved += 1
            }
            // Look again, from the start of this one: each time round removes a constraint.
            i = 0
            while i < runs {
                if w.state[i] == 1 { w.state[i] = 0 }
                i += 1
            }
        }
    }

    func replace(_ old: Int, _ new: Int, _ list: Ints, _ n: Int) {
        var i = 0
        while i < n {
            if list[i] == old {
                list[i] = new
                return
            }
            i += 1
        }
    }

    /// Follows the constraints from `root`. The circle it runs into, as a range of `stack`, with
    /// the constraint each run follows in `slots`; nil when there is none, everything reached
    /// then being done with (state 2).
    func findCycle(from root: Int, _ slots: Ints, _ w: Channel) -> (start: Int, end: Int)? {
        var depth = 1
        w.stack[0] = root
        w.state[root] = 1
        slots[root] = root * 2 - 1
        while depth > 0 {
            let run = w.stack[depth - 1]
            slots[run] += 1
            if slots[run] > run * 2 + 1 {
                w.state[run] = 2
                depth -= 1
                continue
            }
            let next = w.before[slots[run]]
            if next < 0 || w.state[next] == 2 { continue }
            if w.state[next] == 1 {
                var start = depth - 1
                while w.stack[start] != next { start -= 1 }
                return (start, depth)
            }
            w.stack[depth] = next
            w.state[next] = 1
            slots[next] = next * 2 - 1
            depth += 1
        }
        return nil
    }

    /// Moves each run in `order` behind the runs that must come before it, keeping the order
    /// otherwise. There are no circles left.
    func putBefore(_ runs: Int, _ w: Channel) {
        var i = 0
        while i < runs {
            w.key[i] = w.order[i]
            w.state[i] = 0
            i += 1
        }
        var out = 0
        i = 0
        while i < runs {
            var depth = 0
            if w.state[w.key[i]] == 0 {
                w.stack[0] = w.key[i]
                w.state[w.key[i]] = 1
                depth = 1
            }
            while depth > 0 {
                let run = w.stack[depth - 1]
                var next = w.before[run * 2]
                if next < 0 || w.state[next] != 0 { next = w.before[run * 2 + 1] }
                if next >= 0 && w.state[next] == 0 {
                    w.stack[depth] = next
                    w.state[next] = 1
                    depth += 1
                } else {
                    w.order[out] = run
                    out += 1
                    depth -= 1
                }
            }
            i += 1
        }
    }

    // MARK: Finish

    func finish() {
        var total = 0
        if count > 0 { total = first[count - 1] + steps[count - 1] + 1 }
        plan.places = Array(UnsafeBufferPointer(start: place, count: total))
        plan.tracks = Array(UnsafeBufferPointer(start: track, count: total))
        plan.clusters = Array(UnsafeBufferPointer(start: cluster, count: total))
        if labelled > 0 && options.direction == .down {
            plan.shifts = Array(UnsafeBufferPointer(start: shift, count: total))
            plan.spreads = Array(UnsafeBufferPointer(start: spread, count: total))
        }
    }

    // MARK: Sorting

    /// Sorts `item` by `key`, keeping the order of equal keys. The items always start in
    /// index order, so that is how ties end.
    func sort(_ key: Ints, _ item: Ints, _ n: Int, _ spareKey: Ints, _ spareItem: Ints) {
        // Runs of 8 by insertion, then merged.
        let run = 8
        var start = 0
        while start < n {
            let end = start + run < n ? start + run : n
            var i = start + 1
            while i < end {
                let k = key[i]
                let v = item[i]
                var j = i
                while j > start && key[j - 1] > k {
                    key[j] = key[j - 1]
                    item[j] = item[j - 1]
                    j -= 1
                }
                key[j] = k
                item[j] = v
                i += 1
            }
            start = end
        }
        var width = run
        while width < n {
            start = 0
            while start + width < n {
                let middle = start + width
                let end = middle + width < n ? middle + width : n
                // Already in order: nothing to merge.
                if key[middle - 1] > key[middle] {
                    var i = 0
                    while i < width {
                        spareKey[i] = key[start + i]
                        spareItem[i] = item[start + i]
                        i += 1
                    }
                    var a = 0
                    var b = middle
                    var to = start
                    while a < width {
                        if b < end && key[b] < spareKey[a] {
                            key[to] = key[b]
                            item[to] = item[b]
                            b += 1
                        } else {
                            key[to] = spareKey[a]
                            item[to] = spareItem[a]
                            a += 1
                        }
                        to += 1
                    }
                }
                start = end
            }
            width *= 2
        }
    }
}

// MARK: Place

extension RankRouter {
    /// The routes, once ranks are placed. `ranks[r]` is rank r's extent along the flow, and
    /// `along[i]` node i's own (a narrow node's line starts at its edge, not its rank's).
    ///
    /// A link goes without a route when one of its ends wasn't there, or when two ranks it runs
    /// between overlap; the others keep theirs.
    public static func place(
        _ plan: Plan, ranks: [ClosedRange<CGFloat>], along: [ClosedRange<CGFloat>]
    ) -> [String: Route] {
        guard ranks.count == plan.rankCount, along.count == plan.nodeCount, plan.rankCount > 0 else { return [:] }
        let scratch = RankScratch()
        // Each channel's near and far edges.
        let channels = plan.rankCount + 1
        let near = scratch.take(channels)
        let far = scratch.take(channels)
        let usable = scratch.take(channels, 1)
        var c = 0
        while c < channels {
            if c > 0 {
                if isUsable(ranks[c - 1]) { near[c] = half(ranks[c - 1].upperBound) } else { usable[c] = 0 }
            }
            if c < channels - 1 {
                if isUsable(ranks[c]) { far[c] = half(ranks[c].lowerBound) } else { usable[c] = 0 }
            }
            if c == 0 { near[c] = far[c] - half(plan.channelWidths[c]) }
            if c == channels - 1 { far[c] = near[c] + half(plan.channelWidths[c]) }
            if far[c] < near[c] { usable[c] = 0 }
            c += 1
        }

        var most = 1
        var i = 0
        while i < plan.paths.count {
            if plan.paths[i].steps > most { most = plan.paths[i].steps }
            i += 1
        }
        // Each path's label, and where along the flow it is.
        let labelOf = plan.labels.isEmpty ? nil : scratch.take(plan.paths.count, -1)
        if let labelOf {
            i = 0
            while i < plan.labels.count {
                labelOf[plan.labels[i].path] = i
                i += 1
            }
        }
        let tracks = PlacedTracks(plan, near: near, far: far, scratch)
        let places = scratch.copy(plan.places)
        let us = scratch.take(2 * most + 6)
        let vs = scratch.take(2 * most + 6)
        let down = plan.direction == .down
        var out = [String: Route](minimumCapacity: plan.paths.count)
        i = 0
        while i < plan.paths.count {
            let path = plan.paths[i]
            i += 1
            guard isUsable(along[path.from]), isUsable(along[path.to]) else { continue }
            let start = along[path.from].upperBound
            let end = along[path.to].lowerBound
            var points = 0

            /// Adds a corner, dropping the one before it when the line runs straight through.
            func add(_ u: Int, _ v: Int) {
                if points > 0 && us[points - 1] == u && vs[points - 1] == v { return }
                if points > 1
                    && (us[points - 1] == u && us[points - 2] == u || vs[points - 1] == v && vs[points - 2] == v)
                {
                    points -= 1
                }
                us[points] = u
                vs[points] = v
                points += 1
            }

            let u = half(start)
            let labelled = labelOf?[i - 1] ?? -1
            let label = labelled >= 0 ? plan.labels[labelled] : nil
            // The step its label sits on, where labels sit on runs, and how far along that is.
            let labelStep = label.map { $0.side < 0 ? $0.at - path.first : -1 } ?? -1
            var labelAt = 0
            var v = places[path.first]
            add(u, v)
            var c = path.channel
            var k = 0
            var isRouted = true
            while k < path.steps {
                let next = places[path.first + k + 1]
                if usable[c] == 0 { isRouted = false }
                if tracks.clusters[path.first + k] > 0 {
                    let at = tracks.position(path.first + k, channel: c)
                    if k == labelStep { labelAt = at }
                    add(at, v)
                    add(at, next)
                }
                v = next
                c += path.way
                k += 1
            }
            guard isRouted else { continue }
            add(half(end), v)

            let n = points
            let line = [CGPoint](unsafeUninitializedCapacity: n) { buffer, filled in
                let p = buffer.baseAddress!
                var j = 0
                while j < n {
                    // The ends exactly where the node's edges are; the rest on the grid.
                    let along = j == 0 ? start : j == n - 1 ? end : CGFloat(us[j]) / 2
                    let across = CGFloat(vs[j]) / 2
                    let at = path.reversed ? n - 1 - j : j
                    p[at] = down ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across)
                    j += 1
                }
                filled = n
            }
            let ahead: Route.Side = down ? .bottom : .right
            let behind: Route.Side = down ? .top : .left
            let id = plan.ids[path.link]
            if out[id] == nil {
                var route = Route(
                    points: line, startSide: path.reversed ? behind : ahead, endSide: path.reversed ? ahead : behind)
                if let label {
                    let at =
                        labelStep >= 0 ? labelAt : labelPosition(plan, label, near[label.channel], far[label.channel])
                    let along = CGFloat(at) / 2
                    let across = CGFloat(label.across) / 2
                    route.labelIsCrowded = label.isCrowded
                    route.label = down ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across)
                }
                out[id] = route
            }
        }
        return out
    }
}

/// A plan's tracks and the channels they are placed in, read through pointers as the planner's
/// lists are.
struct PlacedTracks {
    let clusters, tracks, stubs, near, far: Ints
    /// Nil when no label sits on a run.
    let shifts, spreads: Ints?
    /// Nil when no label has a column.
    let rooms: [RankRouter.LabelRoom]?

    init(_ plan: RankRouter.Plan, near: Ints, far: Ints, _ scratch: RankScratch) {
        clusters = scratch.copy(plan.clusters)
        tracks = scratch.copy(plan.tracks)
        stubs = scratch.copy(plan.channelStubs)
        shifts = plan.shifts.isEmpty ? nil : scratch.copy(plan.shifts)
        spreads = plan.spreads.isEmpty ? nil : scratch.copy(plan.spreads)
        rooms = plan.rooms.isEmpty ? nil : plan.rooms
        self.near = near
        self.far = far
    }

    /// Where along the flow the track of the step starting at `place` lies: its cluster in the
    /// middle of the channel (of what labels leave of it), its tracks a pitch apart, or closer in
    /// a channel too narrow for that.
    func position(_ place: Int, channel c: Int) -> Int {
        let count = clusters[place]
        let track = tracks[place]
        let stub = stubs[c]
        let near = self.near[c]
        let far = self.far[c]
        let pitch = RankRouter.trackPitch
        var span = (count - 1) * pitch
        var at = track * pitch
        if let shifts, let spreads {
            span += spreads[place]
            at += shifts[place]
        }
        if let rooms {
            let room = rooms[c]
            if room.near + room.far > 0 {
                let z = RankRouter.zones(room, near: near, far: far, stub: stub)
                let middle = z.tracks + (z.span - RankRouter.scaled(span, z.span, room.span)) / 2
                return middle + RankRouter.scaled(at, z.span, room.span)
            }
        }
        let width = far - near
        // A rank's own rounding may take half a point off each side.
        if span + 2 * stub <= width + 2 { return near + (width - span) / 2 + at }
        let inner = width - 2 * stub
        if inner >= (count - 1) * 2 { return near + stub + inner * at / span }
        return near + width * (track + 1) / (count + 1)
    }
}
