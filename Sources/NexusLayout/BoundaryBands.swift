import CoreGraphics
import NexusCore

/// Keeps boundaries apart across the flow (OPN-400, D886): each boundary has a band of its own over
/// the ranks it spans, nested ones inside the band of the one around them, and nothing else stands
/// in it.
///
/// Nodes that already keep out of each other's boundaries stay where the alignment put them. Where
/// one doesn't, everything is given one order across the flow, a boundary being one thing in it, and
/// is moved apart in that order: once pushing one way, once the other, and halfway between, which
/// keeps every distance both keep.
struct BoundaryBands {
    /// The room between a boundary's edge and what stands next to it across the flow.
    static let gap = 16.0
    /// The same along the flow, where the gaps between ranks are too narrow for their boundaries.
    static let rankGap: CGFloat = 4

    /// How many other orders are tried.
    static let orders = 2

    private let count: Int
    /// How many boundaries there are, a boundary coming after the ones around it.
    private(set) var bands = 0
    /// The innermost boundary round each node, and the one round each boundary; -1 for none.
    private let owner: Ints
    private let parent: Ints
    /// The ranks each boundary spans, and what it keeps before and after its nodes, across the
    /// flow and along it.
    fileprivate let first: Ints
    fileprivate let last: Ints
    fileprivate let before: Doubles
    fileprivate let after: Doubles
    fileprivate let rankBefore: Doubles
    fileprivate let rankAfter: Doubles
    /// Where each boundary's nodes start and end across the flow.
    fileprivate let low: Doubles
    fileprivate let high: Doubles
    private let scratch: RankScratch

    /// Boundaries that share some nodes, neither holding the other's, can't be kept apart: the
    /// larger is, and the first of two as large.
    init(_ groups: [GraphLayout.Boundary], index: [NodeID: Int], count: Int, rank: Ints, _ scratch: RankScratch) {
        self.count = count
        self.scratch = scratch
        owner = scratch.take(count, -1)
        parent = scratch.take(groups.count, -1)
        first = scratch.take(groups.count, Int.max)
        last = scratch.take(groups.count, -1)
        before = scratch.numbers(groups.count)
        after = scratch.numbers(groups.count)
        rankBefore = scratch.numbers(groups.count)
        rankAfter = scratch.numbers(groups.count)
        low = scratch.numbers(groups.count)
        high = scratch.numbers(groups.count)
        let members = groups.map { g in g.nodes.compactMap { index[$0] } }
        var sizes: [Int] = []
        let bySize = members.indices.sorted {
            (members[$1].count, $0) < (members[$0].count, $1)
        }
        for g in bySize {
            guard let one = members[g].first else { continue }
            let around = owner[one]
            var together = true
            for v in members[g] where owner[v] != around { together = false }
            guard together else { continue }
            // Two round the same nodes are one, with the room of both.
            let band = around >= 0 && sizes[around] == members[g].count ? around : bands
            if band == bands {
                bands += 1
                sizes.append(members[g].count)
                parent[band] = around
                for v in members[g] {
                    owner[v] = band
                    if rank[v] < first[band] { first[band] = rank[v] }
                    if rank[v] > last[band] { last[band] = rank[v] }
                }
            }
            before[band] = max(before[band], Double(groups[g].across.before))
            after[band] = max(after[band], Double(groups[g].across.after))
            rankBefore[band] = max(rankBefore[band], Double(groups[g].along.before))
            rankAfter[band] = max(rankAfter[band], Double(groups[g].along.after))
        }
    }

    /// Whether node `v`, or a boundary inside `band` (-1 for neither), is in `band`.
    private func holds(_ band: Int, _ inner: Int) -> Bool {
        var b = inner
        while b > band { b = parent[b] }
        return b == band
    }

    /// Notes where each boundary's nodes are.
    private func measure(_ cross: Doubles, _ size: Doubles) {
        var b = 0
        while b < bands {
            low[b] = .infinity
            high[b] = -.infinity
            b += 1
        }
        var v = 0
        while v < count {
            let b = owner[v]
            if b >= 0 {
                if cross[v] - size[v] / 2 < low[b] { low[b] = cross[v] - size[v] / 2 }
                if cross[v] + size[v] / 2 > high[b] { high[b] = cross[v] + size[v] / 2 }
            }
            v += 1
        }
        b = bands - 1
        while b >= 0 {
            let up = parent[b]
            if up >= 0 {
                if low[b] < low[up] { low[up] = low[b] }
                if high[b] > high[up] { high[up] = high[b] }
            }
            b -= 1
        }
    }

    /// Whether every boundary's box holds its own nodes only, and meets no box but those it holds or
    /// is held by.
    private func isApart(_ cross: Doubles, _ size: Doubles, layerStart: Ints, layer: Ints) -> Bool {
        measure(cross, size)
        var b = 0
        while b < bands {
            let top = low[b] - before[b]
            let bottom = high[b] + after[b]
            var i = layerStart[first[b]]
            while i < layerStart[last[b] + 1] {
                let v = layer[i]
                if cross[v] + size[v] / 2 > top && cross[v] - size[v] / 2 < bottom && !holds(b, owner[v]) {
                    return false
                }
                i += 1
            }
            var o = b + 1
            while o < bands {
                if first[o] <= last[b] && first[b] <= last[o] && high[o] + after[o] > top
                    && low[o] - before[o] < bottom && !holds(b, o)
                {
                    return false
                }
                o += 1
            }
            b += 1
        }
        return true
    }

    /// Every node and boundary by `key`, then by number, merged in pairs: a sort with a closure takes
    /// several times as long in an unoptimised build (OPN-147).
    private func sorted(_ items: Ints, by key: Doubles) -> Ints {
        let n = count + bands
        var from = items
        var to = scratch.take(n)
        var width = 1
        while width < n {
            var start = 0
            while start < n {
                let middle = start + width < n ? start + width : n
                let end = middle + width < n ? middle + width : n
                var a = start
                var b = middle
                var k = start
                while k < end {
                    // The left one unless the right one is less: they start in order of number.
                    if b == end || a < middle && key[from[a]] <= key[from[b]] {
                        to[k] = from[a]
                        a += 1
                    } else {
                        to[k] = from[b]
                        b += 1
                    }
                    k += 1
                }
                start = end
            }
            let done = to
            to = from
            from = done
            width *= 2
        }
        return from
    }

    /// Everything in order across the flow: a node by its number, and where boundary `b` opens and
    /// closes as `count + b` and `count + bands + b`. Things side by side in one boundary go by
    /// their middle, a boundary's being the mean of its nodes', so it has one place in every rank.
    private func inOrder(_ cross: Doubles) -> Ints {
        let key = scratch.numbers(count + bands)
        let nodes = scratch.take(bands)
        var items = scratch.take(count + bands)
        var v = 0
        while v < count {
            key[v] = cross[v]
            items[v] = v
            if owner[v] >= 0 {
                key[count + owner[v]] += cross[v]
                nodes[owner[v]] += 1
            }
            v += 1
        }
        var b = bands - 1
        while b >= 0 {
            items[count + b] = count + b
            if parent[b] >= 0 {
                key[count + parent[b]] += key[count + b]
                nodes[parent[b]] += nodes[b]
            }
            key[count + b] /= Double(nodes[b])
            b -= 1
        }
        items = sorted(items, by: key)
        // What each boundary holds, in that order; the canvas's own things come first.
        let around = scratch.take(count + bands)
        var i = 0
        while i < count + bands {
            around[i] = 1 + (items[i] < count ? owner[items[i]] : parent[items[i] - count])
            i += 1
        }
        let held = Neighbours(of: around, are: items, count + bands, nodes: bands + 1, scratch)
        let out = scratch.take(count + 2 * bands)
        let next = scratch.take(bands + 1)
        i = 0
        while i <= bands {
            next[i] = held.start[i]
            i += 1
        }
        var n = 0
        var open = 0  // 0 for the canvas, else one more than the boundary
        while true {
            if next[open] < held.start[open + 1] {
                let item = held.list[next[open]]
                next[open] += 1
                out[n] = item
                n += 1
                if item >= count { open = 1 + item - count }
            } else if open > 0 {
                out[n] = count + bands + open - 1
                n += 1
                open = 1 + parent[open - 1]
            } else {
                return out
            }
        }
    }

    /// How many boundaries the lines pass through that neither end is in, by the order alone: one
    /// stands between a line's ends across the flow in ranks the line runs beside it. In halves, one
    /// for each end of a line, since a line over several ranks may pass before or after it.
    private struct Crossings {
        let bands: BoundaryBands
        let rank: Ints
        let edges: Neighbours
        /// For each of `edges`, how many boundaries hold both its ends, and the innermost of them.
        let shared: Ints
        let meet: Ints
        /// How many of the boundaries round each node go on into the rank after its own, and into the
        /// one before.
        let goOn: Ints
        let goBack: Ints
        /// By the gap before a rank: how many boundaries that span it have opened so far, and at
        /// each node how many had in the gaps after its rank and before it.
        let opened: Ints
        let after: Ints
        let before: Ints
        /// Where each node and each boundary is in the order.
        let place: Ints
        let ranks: Int

        init(_ bands: BoundaryBands, rank: Ints, ranks: Int, edges: Neighbours) {
            let (count, scratch) = (bands.count, bands.scratch)
            self.bands = bands
            self.rank = rank
            self.ranks = ranks
            self.edges = edges
            shared = scratch.take(edges.start[count])
            meet = scratch.take(edges.start[count], -1)
            goOn = scratch.take(count)
            goBack = scratch.take(count)
            opened = scratch.take(ranks + 1)
            after = scratch.take(count)
            before = scratch.take(count)
            place = scratch.take(count + bands.bands)
            let (owner, parent, first, last) = (bands.owner, bands.parent, bands.first, bands.last)
            let depth = scratch.take(bands.bands)
            var b = 0
            while b < bands.bands {
                depth[b] = parent[b] < 0 ? 1 : depth[parent[b]] + 1
                b += 1
            }
            var v = 0
            while v < count {
                b = owner[v]
                while b >= 0 {
                    if last[b] > rank[v] { goOn[v] += 1 }
                    if first[b] < rank[v] { goBack[v] += 1 }
                    b = parent[b]
                }
                var k = edges.start[v]
                while k < edges.start[v + 1] {
                    // Up from the later one, which is the inner of two or beside it.
                    var (x, y) = (owner[v], owner[edges.list[k]])
                    while x != y { if x > y { x = parent[x] } else { y = parent[y] } }
                    meet[k] = x
                    shared[k] = x < 0 ? 0 : depth[x]
                    k += 1
                }
                v += 1
            }
        }

        func count(in order: Ints) -> Int {
            let (count, all) = (bands.count, bands.bands)
            let (owner, parent, first, last) = (bands.owner, bands.parent, bands.first, bands.last)
            var r = 0
            while r <= ranks {
                opened[r] = 0
                r += 1
            }
            var i = 0
            while i < count + 2 * all {
                let item = order[i]
                if item < count {
                    r = rank[item]
                    before[item] = opened[r]
                    after[item] = opened[r + 1]
                    place[item] = i
                } else if item < count + all {
                    place[item] = i
                    r = first[item - count] + 1
                    while r <= last[item - count] {
                        opened[r] += 1
                        r += 1
                    }
                }
                i += 1
            }
            var halves = 0
            var v = 0
            while v < count {
                var k = edges.start[v]
                while k < edges.start[v + 1] {
                    let u = edges.list[k]
                    if rank[v] == rank[u] + 1 {
                        // The ones opened between the two, less those the later of them is still in.
                        halves +=
                            place[u] < place[v]
                            ? 2 * (before[v] - after[u] - goBack[v] + shared[k])
                            : 2 * (after[u] - before[v] - goOn[u] + shared[k])
                    } else {
                        let (low, high, inner) = place[u] < place[v] ? (u, v, owner[v]) : (v, u, owner[u])
                        var b = 0
                        while b < all {
                            if place[count + b] > place[low] && place[count + b] < place[high] {
                                if first[b] <= rank[u] && last[b] > rank[u] { halves += 1 }
                                if first[b] < rank[v] && last[b] >= rank[v] { halves += 1 }
                            }
                            b += 1
                        }
                        b = inner
                        while b != meet[k] {
                            if first[b] <= rank[u] && last[b] > rank[u] { halves -= 1 }
                            if first[b] < rank[v] && last[b] >= rank[v] { halves -= 1 }
                            b = parent[b]
                        }
                    }
                    k += 1
                }
                v += 1
            }
            return halves
        }
    }

    /// Moves nodes apart where one stands in a boundary it isn't in, or two boundaries meet, each as
    /// near as can be to where it was and to its neighbours. `cross`: the nodes' middles; `clear`: what
    /// each keeps clear before and after it; `isRouted`: whether lines are routed after this.
    func keepApart(
        _ cross: Doubles, _ size: Doubles, rank: Ints, ranks: Int, layerStart: Ints, layer: Ints,
        neighbours: (Neighbours, Neighbours), nodeGap: Double, clear: (before: Doubles, after: Doubles)?, isRouted: Bool
    ) {
        guard bands > 0, !isApart(cross, size, layerStart: layerStart, layer: layer) else { return }
        var order = inOrder(cross)
        let things = count + 2 * bands
        let (ahead, behind) = neighbours
        let wanted = scratch.numbers(count)
        let one = scratch.numbers(count)
        let other = scratch.numbers(count)
        /// In each rank, the least place for a boundary's edge, for a node after one, and for a node
        /// after a node, and what the last node there keeps clear.
        let edges = scratch.numbers(ranks)
        let inside = scratch.numbers(ranks)
        let past = scratch.numbers(ranks)
        let kept = scratch.numbers(ranks)
        let end = scratch.numbers(bands)

        /// Places everything at `wanted` or, in order, as little after it as it must be. `back`: the
        /// other way round, from the last thing to the first, before it.
        func push(_ out: Doubles, back: Bool) {
            let sign = back ? -1.0 : 1.0
            var r = 0
            while r < ranks {
                edges[r] = -.infinity
                inside[r] = -.infinity
                past[r] = -.infinity
                kept[r] = 0
                r += 1
            }
            var b = 0
            while b < bands {
                end[b] = -.infinity
                b += 1
            }
            var i = 0
            while i < things {
                let item = order[back ? things - 1 - i : i]
                i += 1
                if item < count {
                    let r = rank[item]
                    let half = size[item] / 2
                    var room = nodeGap
                    var ahead = 0.0
                    if let clear {
                        ahead = back ? clear.after[item] : clear.before[item]
                        let both = kept[r] + ahead
                        if both > 0 && both + Double(GraphLayout.clearanceGap) > room {
                            room = both + Double(GraphLayout.clearanceGap)
                        }
                        kept[r] = back ? clear.before[item] : clear.after[item]
                    }
                    var top = sign * wanted[item] - half
                    if past[r] + room > top { top = past[r] + room }
                    if inside[r] + ahead > top { top = inside[r] + ahead }
                    out[item] = sign * (top + half)
                    past[r] = top + size[item]
                    edges[r] = past[r] + (kept[r] > Self.gap ? kept[r] : Self.gap)
                    let b = owner[item]
                    if b >= 0 && past[r] > end[b] { end[b] = past[r] }
                    continue
                }
                let b = (item - count) % bands
                r = first[b]
                if (item < count + bands) != back {
                    // Its near edge: past everything before it in the ranks it spans.
                    var edge = -Double.infinity
                    while r <= last[b] {
                        if edges[r] > edge { edge = edges[r] }
                        r += 1
                    }
                    let room = back ? after[b] : before[b]
                    r = first[b]
                    while r <= last[b] {
                        edges[r] = edge
                        if edge + room > inside[r] { inside[r] = edge + room }
                        r += 1
                    }
                } else {
                    let edge = end[b] + (back ? before[b] : after[b]) + Self.gap
                    while r <= last[b] {
                        edges[r] = edge
                        if edge > inside[r] { inside[r] = edge }
                        r += 1
                    }
                    let up = parent[b]
                    if up >= 0 && end[b] > end[up] { end[up] = end[b] }
                }
            }
        }

        /// Each node's place `share` of the way to the mean of its neighbours'.
        func lean(_ share: Double) {
            var v = 0
            while v < count {
                var sum = 0.0
                var k = ahead.start[v]
                let before = ahead.start[v + 1] - k
                while k < ahead.start[v + 1] {
                    sum += cross[ahead.list[k]]
                    k += 1
                }
                k = behind.start[v]
                let others = before + behind.start[v + 1] - k
                while k < behind.start[v + 1] {
                    sum += cross[behind.list[k]]
                    k += 1
                }
                wanted[v] = others == 0 ? cross[v] : cross[v] + (sum / Double(others) - cross[v]) * share
                v += 1
            }
        }
        /// Puts everything in `order`, near `wanted`, then nearer its neighbours, and says how far
        /// across the flow its lines go.
        func settle() -> Double {
            var pass = 0
            while pass < 3 {
                // Halfway: all move at once, and two that face each other would change places.
                if pass > 0 { lean(0.5) }
                push(one, back: false)
                push(other, back: true)
                var v = 0
                while v < count {
                    cross[v] = (one[v] + other[v]) / 2
                    v += 1
                }
                pass += 1
            }
            var length = 0.0
            let near = ahead
            var v = 0
            while v < count {
                let at = cross[v]
                var k = near.start[v]
                while k < near.start[v + 1] {
                    let run = cross[near.list[k]] - at
                    length += run < 0 ? -run : run
                    k += 1
                }
                v += 1
            }
            return length
        }

        let crossings = Crossings(self, rank: rank, ranks: ranks, edges: ahead)
        wanted.update(from: cross, count: count)
        let asIs = crossings.count(in: order)
        let least = settle()
        let best = scratch.numbers(count)
        best.update(from: cross, count: count)
        // What is next to what came from places that didn't have to keep apart: try the order the
        // neighbours ask for now. One with fewer lines through boundaries is better, then one with
        // shorter lines, and none with more is taken. Lines that aren't routed may bow out of the way
        // they go, so for those one line fewer, or a little shorter, isn't surely better.
        var fewest = asIs
        var shortest = isRouted ? least : least * 0.75
        var tried = 0
        while tried < Self.orders {
            lean(1)
            order = inOrder(wanted)
            let through = crossings.count(in: order)
            let length = settle()
            if through < fewest && (isRouted || fewest < asIs || through + 2 < asIs)
                || through == fewest && length < shortest
            {
                fewest = through
                shortest = length
                best.update(from: cross, count: count)
            }
            tried += 1
        }
        cross.update(from: best, count: count)
    }

    /// The boundaries as the router takes them, once nodes are where they will be across the flow.
    func forRouter(_ cross: Doubles, _ size: Doubles) -> RankRouter.Boundaries {
        measure(cross, size)
        let (low, high) = (scratch.take(bands), scratch.take(bands))
        let (before, after) = (scratch.take(bands), scratch.take(bands))
        var b = 0
        while b < bands {
            low[b] = Int(((self.low[b] - self.before[b]) * 2).rounded(.down))
            high[b] = Int(((self.high[b] + self.after[b]) * 2).rounded(.up))
            before[b] = Int((rankBefore[b] * 2).rounded(.up))
            after[b] = Int((rankAfter[b] * 2).rounded(.up))
            b += 1
        }
        let byLow = scratch.take(bands)
        b = 0
        while b < bands {
            var i = b
            while i > 0 && low[byLow[i - 1]] > low[b] {
                byLow[i] = byLow[i - 1]
                i -= 1
            }
            byLow[i] = b
            b += 1
        }
        return RankRouter.Boundaries(
            count: bands, owner: owner, parent: parent, first: first, last: last, low: low, high: high,
            before: before, after: after, byLow: byLow, scratch: scratch)
    }

    /// Where each rank has to start along the flow, given where the ones before it end: a boundary that
    /// ended in any of them keeps off this rank's nodes and the boundaries that start here, and
    /// those keep off the nodes before them. A box reaches further the more are inside it, so it can
    /// reach past the rank next to it.
    struct RankStarts {
        fileprivate let bands: BoundaryBands
        fileprivate let size: Doubles
        fileprivate let cross: Doubles
        fileprivate let layerStart: Ints
        fileprivate let layer: Ints
        /// The furthest any boundary reaches back.
        fileprivate let furthest: Double

        /// Where rank `r` starts: `start`, or as far on as the boundaries need. `ends`: where the
        /// ranks before it end.
        func start(of r: Int, from start: Double, ends: Doubles) -> Double {
            let (first, last) = (bands.first, bands.last)
            let (before, after) = (bands.rankBefore, bands.rankAfter)
            let room = Double(BoundaryBands.rankGap)
            var start = start
            var b = 0
            while b < bands.bands {
                if last[b] < r {
                    let edge = ends[last[b]] + after[b] + room
                    if edge > start && isFaced(b, by: r) { start = edge }
                    if edge + furthest > start {
                        var o = 0
                        while o < bands.bands {
                            if first[o] == r && edge + before[o] > start && faces(b, o) { start = edge + before[o] }
                            o += 1
                        }
                    }
                } else if first[b] == r {
                    var q = r - 1
                    while q >= 0 && ends[q] + before[b] + room > start {
                        if isFaced(b, by: q) { start = ends[q] + before[b] + room }
                        q -= 1
                    }
                }
                b += 1
            }
            return start
        }

        /// Whether one of rank `r`'s nodes is beside `b`'s ranks, in its way along the flow. One that
        /// only touches the line its box's side is on is: a rounding error more and it is inside.
        private func isFaced(_ b: Int, by r: Int) -> Bool {
            let low = bands.low[b] - bands.before[b] - 0.5
            let high = bands.high[b] + bands.after[b] + 0.5
            var i = layerStart[r]
            while i < layerStart[r + 1] {
                let v = layer[i]
                if cross[v] + size[v] / 2 > low && cross[v] - size[v] / 2 < high { return true }
                i += 1
            }
            return false
        }

        private func faces(_ b: Int, _ o: Int) -> Bool {
            bands.high[o] + bands.after[o] + 0.5 > bands.low[b] - bands.before[b]
                && bands.low[o] - bands.before[o] < bands.high[b] + bands.after[b] + 0.5
        }
    }

    func rankStarts(_ cross: Doubles, _ size: Doubles, layerStart: Ints, layer: Ints) -> RankStarts {
        measure(cross, size)
        var furthest = 0.0
        var b = 0
        while b < bands {
            if rankBefore[b] > furthest { furthest = rankBefore[b] }
            b += 1
        }
        return RankStarts(
            bands: self, size: size, cross: cross, layerStart: layerStart, layer: layer, furthest: furthest)
    }
}
