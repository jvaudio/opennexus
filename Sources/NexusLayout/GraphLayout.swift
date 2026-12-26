import CoreGraphics
import Foundation
import NexusCore

/// Layered layout for technical canvases (Sugiyama-lite): flowcharts top-down; DFD,
/// threat model and architecture left-to-right; swimlanes with lanes as rows.
///
/// 1. Break cycles (DFS back edges are reversed for ranking only).
/// 2. Rank by longest path; sources are pulled next to their first successor.
/// 3. Order each rank by tree order, then barycentre sweeps, keeping boundary groups
///    together.
/// 4. Align nodes with their neighbours across the flow and place ranks along it, with room
///    between them for the lines `RankRouter` routes there (D777).
/// 5. Move apart whatever stands in a boundary it isn't in (`BoundaryBands`, D886).
public enum GraphLayout {
    public enum Direction: Sendable { case down, right }

    public struct Result: Sendable, Equatable {
        public var frames: [NodeID: NodeFrame] = [:]
        /// Swimlane bands (one per lane), in canvas coordinates.
        public var bands: [CGRect] = []
        /// Each link's line, by its id. A link without one (an end that isn't laid out) is
        /// drawn as an edge that isn't routed (D779).
        public var routes: [String: Route] = [:]
        /// Every frame, the same in any dictionary order (`BoundingBox`, OPN-328).
        public var bounds: CGRect { CGRect.enclosing(frames.values.lazy.map(\.rect)) }
    }

    /// What a boundary is drawn round, every node of it that is laid out, and how far its box
    /// reaches past them, across the flow and along it.
    public struct Boundary: Sendable {
        public var nodes: [NodeID]
        public var across: (before: CGFloat, after: CGFloat)
        public var along: (before: CGFloat, after: CGFloat)

        public init(
            nodes: [NodeID], across: (before: CGFloat, after: CGFloat), along: (before: CGFloat, after: CGFloat)
        ) {
            self.nodes = nodes
            self.across = across
            self.along = along
        }
    }

    public struct Options: Sendable {
        public var direction: Direction = .down
        /// Gap between ranks (along the flow).
        public var rankGap: CGFloat = 64
        /// Gap between neighbours in a rank (across the flow).
        public var nodeGap: CGFloat = 48
        /// Node → group (boundary) so members stay together.
        public var groups: [NodeID: Int] = [:]
        /// The boundaries' boxes, which hold only their own nodes and overlap only where one is
        /// inside the other. Not on swimlanes, whose lanes place the nodes across the flow.
        public var boundaries: [Boundary] = []
        /// Swimlanes: node → lane index, and the number of lanes.
        public var lanes: [NodeID: Int]? = nil
        public var laneCount: Int = 0
        public var lanePadding: CGFloat = 36
        public var laneHeader: CGFloat = 32
        /// How links against the flow are drawn.
        public var feedback: RankRouter.Feedback = .direct
        /// Room lines keep before and after a node across the flow, for a caption or a loop
        /// there. Neighbours in a rank stand far enough apart for both of theirs.
        public var clearance: [NodeID: (before: CGFloat, after: CGFloat)] = [:]
        /// How far past a node, at each end along the flow, such a thing reaches (a loop's label
        /// wider than its node): its rank is that much thicker.
        public var overhang: [NodeID: CGFloat] = [:]
        public init() {}
    }

    /// `edges` rank and align the nodes; `links` are the lines drawn between them, which get a
    /// route each and whatever room between ranks they need. Without `links` nothing is routed
    /// and no gap grows.
    ///
    /// A link's `fromPort` and `toPort` are given here from its node's own start across the flow
    /// (its top, where the flow runs right): where nodes go isn't known before.
    public static func layout(
        nodes: [NodeID: CGSize], order: [NodeID], edges: [(NodeID, NodeID)], links: [RankRouter.Link] = [],
        options: Options = Options()
    ) -> Result {
        // Everything up to the frames is worked out on numbers held in blocks and read through
        // pointers, a node being its place in `ids` and its neighbours a stretch of one list
        // (`Neighbours`): a canvas is laid out again at every edit, and an unoptimised build, which
        // the 50 ms bar is measured in, calls a function for each step of an array or a closure
        // (OPN-147).
        var ids: [NodeID] = []
        ids.reserveCapacity(order.count)
        var index = [NodeID: Int](minimumCapacity: order.count)
        let scratch = RankScratch()
        let width = scratch.numbers(order.count)
        let height = scratch.numbers(order.count)
        for id in order {
            guard let size = nodes[id] else { continue }
            precondition(index.updateValue(ids.count, forKey: id) == nil, "a node is laid out once")
            width[ids.count] = Double(size.width)
            height[ids.count] = Double(size.height)
            ids.append(id)
        }
        let count = ids.count
        guard count > 0 else { return Result() }

        // Each pair of nodes with an edge between them, the first time it comes.
        let tails = scratch.take(edges.count)
        let heads = scratch.take(edges.count)
        var pairs = 0
        var seen = Set<Int>(minimumCapacity: edges.count)
        for (a, b) in edges {
            guard let i = index[a], let j = index[b], i != j, seen.insert(i * count + j).inserted else { continue }
            tails[pairs] = i
            heads[pairs] = j
            pairs += 1
        }
        let succ = Neighbours(of: tails, are: heads, pairs, nodes: count, scratch)
        let pred = Neighbours(of: heads, are: tails, pairs, nodes: count, scratch)

        // 1. Cycle breaking: DFS in tree order; edges into a node on the stack are back edges.
        let dagTails = scratch.take(pairs)
        let dagHeads = scratch.take(pairs)
        var dagPairs = 0
        let state = scratch.take(count)  // 0 new, 1 on stack, 2 done
        let next = scratch.take(count)
        let stack = scratch.take(count)
        var v = 0
        while v < count {
            if state[v] == 0 {
                var depth = 1
                stack[0] = v
                state[v] = 1
                next[v] = succ.start[v]
                while depth > 0 {
                    let from = stack[depth - 1]
                    if next[from] == succ.start[from + 1] {
                        state[from] = 2
                        depth -= 1
                        continue
                    }
                    let to = succ.list[next[from]]
                    next[from] += 1
                    let isBack = state[to] == 1
                    dagTails[dagPairs] = isBack ? to : from
                    dagHeads[dagPairs] = isBack ? from : to
                    dagPairs += 1
                    if state[to] == 0 {
                        stack[depth] = to
                        state[to] = 1
                        next[to] = succ.start[to]
                        depth += 1
                    }
                }
            }
            v += 1
        }
        let dagSucc = Neighbours(of: dagTails, are: dagHeads, dagPairs, nodes: count, scratch)
        let dagPred = Neighbours(of: dagHeads, are: dagTails, dagPairs, nodes: count, scratch)

        // 2. Ranks: longest path over the DAG (Kahn order).
        let rank = scratch.take(count)
        let waiting = scratch.take(count)
        let topo = scratch.take(count)
        var queued = 0
        v = 0
        while v < count {
            waiting[v] = dagPred.start[v + 1] - dagPred.start[v]
            if waiting[v] == 0 {
                topo[queued] = v
                queued += 1
            }
            v += 1
        }
        var done = 0
        while done < queued {
            let v = topo[done]
            done += 1
            var k = dagSucc.start[v]
            while k < dagSucc.start[v + 1] {
                let w = dagSucc.list[k]
                if rank[v] + 1 > rank[w] { rank[w] = rank[v] + 1 }
                waiting[w] -= 1
                if waiting[w] == 0 {
                    topo[queued] = w
                    queued += 1
                }
                k += 1
            }
        }
        // Sources sit just before their nearest successor (an entity feeding step 3 sits at rank 2).
        while done > 0 {
            done -= 1
            let v = topo[done]
            if dagPred.start[v] == dagPred.start[v + 1] && dagSucc.start[v] < dagSucc.start[v + 1] {
                var nearest = Int.max
                var k = dagSucc.start[v]
                while k < dagSucc.start[v + 1] {
                    if rank[dagSucc.list[k]] < nearest { nearest = rank[dagSucc.list[k]] }
                    k += 1
                }
                rank[v] = nearest > 1 ? nearest - 1 : 0
            }
        }
        var maxRank = 0
        v = 0
        while v < count {
            if rank[v] > maxRank { maxRank = rank[v] }
            v += 1
        }
        let ranks = maxRank + 1
        // The nodes rank by rank, in tree order within each; rank `r`'s are
        // `layer[layerStart[r]..<layerStart[r + 1]]`.
        let layerStart = scratch.take(ranks + 1)
        let layer = scratch.take(count)
        v = 0
        while v < count {
            layerStart[rank[v] + 1] += 1
            v += 1
        }
        var r = 0
        while r < ranks {
            layerStart[r + 1] += layerStart[r]
            next[r] = layerStart[r]
            r += 1
        }
        v = 0
        while v < count {
            layer[next[rank[v]]] = v
            next[rank[v]] += 1
            v += 1
        }

        // 3. Ordering: barycentre sweeps, stable by tree order, boundary groups together.
        let allPred = Neighbours(pred, and: succ, rank, before: true, nodes: count, scratch)
        let allSucc = Neighbours(succ, and: pred, rank, before: false, nodes: count, scratch)
        if maxRank > 0 {
            let sorter = LayerSorter(ids: ids, options: options, rank: rank, scratch)
            r = 0
            while r < ranks {
                sorter.number(layer + layerStart[r], layerStart[r + 1] - layerStart[r])
                r += 1
            }
            var sweep = 0
            while sweep < 4 {
                r = 1
                while r <= maxRank {
                    sorter.sort(layer + layerStart[r], layerStart[r + 1] - layerStart[r], r, by: allPred)
                    r += 1
                }
                r = maxRank - 1
                while r >= 0 {
                    sorter.sort(layer + layerStart[r], layerStart[r + 1] - layerStart[r], r, by: allSucc)
                    r -= 1
                }
                sweep += 1
            }
        }

        // 4. Coordinates, rounded to the format's half-point grid so files and goldens stay stable.
        func onGrid(_ x: Double) -> Double { (x * 2).rounded() / 2 }
        let down = options.direction == .down
        let along = down ? height : width
        let across = down ? width : height
        let nodeGap = Double(options.nodeGap)
        let rankGap = Double(options.rankGap)
        let cross = scratch.numbers(count)
        var result = Result()
        /// The boundaries kept apart, where there are any.
        var bands: BoundaryBands?
        /// Each lane's place across the flow.
        var laneTop: [CGFloat] = []
        var laneHeight: [CGFloat] = []

        if let lanes = options.lanes, options.laneCount > 0 {
            // Swimlanes: each lane is a band; same-rank nodes in a lane stack within it. Lanes
            // are rows when the flow runs right, columns when it runs down (OPN-60); a row's
            // title strip is at its top, across the flow, and a column's above its first step.
            let header = down ? 0 : options.laneHeader
            func lane(_ v: Int) -> Int { min(max(lanes[ids[v]] ?? 0, 0), options.laneCount - 1) }
            laneHeight = [CGFloat](repeating: 0, count: options.laneCount)
            for r in 0..<ranks {
                var used = [CGFloat](repeating: 0, count: options.laneCount)
                for i in layerStart[r]..<layerStart[r + 1] {
                    let l = lane(layer[i])
                    used[l] += CGFloat(across[layer[i]]) + (used[l] > 0 ? options.nodeGap / 2 : 0)
                }
                for l in 0..<options.laneCount { laneHeight[l] = max(laneHeight[l], used[l]) }
            }
            var top: CGFloat = 0
            for l in 0..<options.laneCount {
                laneHeight[l] = max(140, laneHeight[l] + 2 * options.lanePadding + header)
                laneTop.append(top)
                top += laneHeight[l]
            }
            for r in 0..<ranks {
                var byLane: [Int: [Int]] = [:]
                for i in layerStart[r]..<layerStart[r + 1] { byLane[lane(layer[i]), default: []].append(layer[i]) }
                for (l, vs) in byLane {
                    let total =
                        vs.map { CGFloat(across[$0]) }.reduce(0, +) + CGFloat(vs.count - 1) * options.nodeGap / 2
                    var c = laneTop[l] + header + (laneHeight[l] - header - total) / 2
                    for v in vs {
                        cross[v] = Double(c + CGFloat(across[v]) / 2)
                        c += CGFloat(across[v]) + options.nodeGap / 2
                    }
                }
            }
        } else {
            // The gap before each place in its rank, from the neighbour there: what each keeps
            // clear counts.
            let gap = scratch.numbers(count, nodeGap)
            if !options.clearance.isEmpty {
                r = 0
                while r < ranks {
                    var i = layerStart[r] + 1
                    while i < layerStart[r + 1] {
                        let room =
                            Double(options.clearance[ids[layer[i - 1]]]?.after ?? 0)
                            + Double(options.clearance[ids[layer[i]]]?.before ?? 0)
                        let asked = room > 0 ? room + Double(clearanceGap) : 0
                        if asked > nodeGap { gap[i] = asked }
                        i += 1
                    }
                    r += 1
                }
            }
            // Initial packing, then neighbour alignment sweeps with minimum separation.
            r = 0
            while r < ranks {
                let end = layerStart[r + 1]
                var c = 0.0
                var i = layerStart[r]
                while i < end {
                    let size = across[layer[i]]
                    cross[layer[i]] = c + size / 2
                    c += size + (i + 1 < end ? gap[i + 1] : nodeGap)
                    i += 1
                }
                let shift = (c - nodeGap) / 2
                i = layerStart[r]
                while i < end {
                    cross[layer[i]] -= shift
                    i += 1
                }
                r += 1
            }
            let desired = scratch.numbers(count)
            let original = scratch.numbers(count)
            func align(_ r: Int, toward neighbours: Neighbours) {
                let start = layerStart[r]
                let end = layerStart[r + 1]
                var i = start
                while i < end {
                    let v = layer[i]
                    let first = neighbours.start[v]
                    let last = neighbours.start[v + 1]
                    var place = cross[v]
                    if first < last {
                        place = 0
                        var k = first
                        while k < last {
                            place += cross[neighbours.list[k]]
                            k += 1
                        }
                        place /= Double(last - first)
                    }
                    desired[i] = place
                    original[i] = place
                    i += 1
                }
                // Forward pass: honour order and separation.
                func separate() {
                    var i = start + 1
                    while i < end {
                        let least = desired[i - 1] + (across[layer[i - 1]] + across[layer[i]]) / 2 + gap[i]
                        if least > desired[i] { desired[i] = least }
                        i += 1
                    }
                }
                separate()
                // Backward pass pulls an over-pushed run back toward its targets.
                var drift = 0.0
                i = start
                while i < end {
                    drift += desired[i] - original[i]
                    i += 1
                }
                drift /= Double(end - start)
                i = start
                while i < end {
                    desired[i] -= drift / 2
                    i += 1
                }
                separate()
                i = start
                while i < end {
                    cross[layer[i]] = desired[i]
                    i += 1
                }
            }
            var sweep = 0
            while sweep < 4 {
                r = 1
                while r < ranks {
                    align(r, toward: allPred)
                    r += 1
                }
                r = ranks - 2
                while r >= 0 {
                    align(r, toward: allSucc)
                    r -= 1
                }
                sweep += 1
            }
            if !options.boundaries.isEmpty {
                // On the grid now: two boxes that only touch there are apart.
                v = 0
                while v < count {
                    cross[v] = onGrid(cross[v])
                    v += 1
                }
                let b = BoundaryBands(options.boundaries, index: index, count: count, rank: rank, scratch)
                var clear: (before: Doubles, after: Doubles)?
                if !options.clearance.isEmpty {
                    let before = scratch.numbers(count)
                    let after = scratch.numbers(count)
                    for (id, room) in options.clearance {
                        guard let v = index[id] else { continue }
                        before[v] = Double(room.before)
                        after[v] = Double(room.after)
                    }
                    clear = (before, after)
                }
                b.keepApart(
                    cross, across, rank: rank, ranks: ranks, layerStart: layerStart, layer: layer,
                    neighbours: (allPred, allSucc), nodeGap: nodeGap, clear: clear,
                    isRouted: !links.isEmpty)
                if b.bands > 0 { bands = b }
            }
        }

        v = 0
        while v < count {
            cross[v] = onGrid(cross[v])
            v += 1
        }

        // The lines' way across the flow, and so how much room they need between ranks.
        var plan: RankRouter.Plan?
        if !links.isEmpty {
            var o = RankRouter.Options(direction: options.direction, rankGap: options.rankGap)
            o.feedback = options.feedback
            var routed = links
            var ends = [Int](repeating: -1, count: links.count * 2)
            for i in links.indices {
                let a = index[links[i].from]
                let b = index[links[i].to]
                if let a { ends[2 * i] = a }
                if let b { ends[2 * i + 1] = b }
                if let a, let port = links[i].fromPort {
                    routed[i].fromPort = CGFloat(cross[a] - across[a] / 2) + port
                }
                if let b, let port = links[i].toPort { routed[i].toPort = CGFloat(cross[b] - across[b] / 2) + port }
            }
            var boxes: [RankRouter.Node] = []
            boxes.reserveCapacity(count)
            let isClear = options.clearance.isEmpty
            v = 0
            while v < count {
                boxes.append(
                    RankRouter.Node(
                        id: ids[v], rank: rank[v], across: extent(cross[v], across[v]),
                        clearance: isClear ? (0, 0) : options.clearance[ids[v]] ?? (0, 0)))
                v += 1
            }
            plan = RankRouter.plan(
                nodes: boxes, links: routed, ends: ends, options: o, boundaries: bands?.forRouter(cross, across))
        }
        // Each rank's thickness, its nodes' overhang included, and its middle along the flow.
        let thick = scratch.numbers(ranks)
        let middle = scratch.numbers(ranks)
        v = 0
        while v < count {
            var size = along[v]
            if !options.overhang.isEmpty, let past = options.overhang[ids[v]], past > 0 { size += 2 * Double(past) }
            if size > thick[rank[v]] { thick[rank[v]] = size }
            v += 1
        }
        let starts = bands?.rankStarts(cross, across, layerStart: layerStart, layer: layer)
        let ends = scratch.numbers(ranks)
        var cursor = 0.0
        r = 0
        while r < ranks {
            if let starts { cursor = starts.start(of: r, from: cursor, ends: ends) }
            middle[r] = onGrid(cursor + thick[r] / 2)
            ends[r] = cursor + thick[r]
            cursor += thick[r] + (r == maxRank ? rankGap : plan.map { Double($0.channelWidths[r + 1]) } ?? rankGap)
            r += 1
        }
        let length = CGFloat(cursor - rankGap)

        result.frames.reserveCapacity(count)
        v = 0
        while v < count {
            let center =
                down ? CGPoint(x: cross[v], y: middle[rank[v]]) : CGPoint(x: middle[rank[v]], y: cross[v])
            result.frames[ids[v]] = NodeFrame(
                center: center, size: CGSize(width: width[v], height: height[v]), side: down ? .down : .right,
                depth: rank[v])
            v += 1
        }
        if let plan {
            var extents: [ClosedRange<CGFloat>] = []
            extents.reserveCapacity(count)
            v = 0
            while v < count {
                extents.append(extent(middle[rank[v]], along[v]))
                v += 1
            }
            result.routes = RankRouter.place(
                plan, ranks: (0..<ranks).map { extent(middle[$0], thick[$0]) }, along: extents)
        }

        // Lanes run the length of the graph, and past any line that goes round its ends.
        if !laneTop.isEmpty {
            let top = options.laneHeader + options.lanePadding
            var before: CGFloat = 0
            var after: CGFloat = 0
            for l in links {
                guard let b = result.routes[l.id]?.bounds else { continue }
                let (first, last) = down ? (b.minY, b.maxY) : (b.minX, b.maxX)
                let margin = down ? options.lanePadding : laneMargin
                before = max(before, laneLineRoom - first - margin)
                after = max(after, last + laneLineRoom - length - margin)
            }
            for l in laneTop.indices {
                if down {
                    result.bands.append(
                        CGRect(
                            x: laneTop[l], y: -top - before, width: laneHeight[l],
                            height: length + top + options.lanePadding + before + after))
                } else {
                    result.bands.append(
                        CGRect(
                            x: -laneMargin - before, y: laneTop[l], width: length + 2 * laneMargin + before + after,
                            height: laneHeight[l]))
                }
            }
        }
        return result
    }

    /// A lane row's room before the first rank and after the last.
    static let laneMargin: CGFloat = 150
    /// The least room between what two neighbours in a rank keep clear.
    static let clearanceGap: CGFloat = 6
    /// The least room between a line round the graph's end and its lane's.
    static let laneLineRoom: CGFloat = 8

    /// What a node this size covers round its middle.
    static func extent(_ middle: Double, _ size: Double) -> ClosedRange<CGFloat> {
        let half = size > 0 ? size / 2 : 0
        return CGFloat(middle - half)...CGFloat(middle + half)
    }
}

/// Every node's neighbours, one after another: node `v`'s are `list[start[v]..<start[v + 1]]`.
struct Neighbours {
    let start: Ints
    let list: Ints

    /// Node `of[i]` has the neighbour `are[i]`; each node's keep the order of the pairs.
    init(of: Ints, are: Ints, _ pairs: Int, nodes: Int, _ scratch: RankScratch) {
        start = scratch.take(nodes + 1)
        list = scratch.take(pairs)
        let next = scratch.take(nodes)
        var i = 0
        while i < pairs {
            start[of[i] + 1] += 1
            i += 1
        }
        i = 0
        while i < nodes {
            start[i + 1] += start[i]
            next[i] = start[i]
            i += 1
        }
        i = 0
        while i < pairs {
            let v = of[i]
            list[next[v]] = are[i]
            next[v] += 1
            i += 1
        }
    }

    /// Each node's neighbours in `first`, then those of its others in ranks before its own, or
    /// after it.
    init(
        _ first: Neighbours, and others: Neighbours, _ rank: Ints, before: Bool, nodes: Int, _ scratch: RankScratch
    ) {
        start = scratch.take(nodes + 1)
        list = scratch.take(first.start[nodes] + others.start[nodes])
        var count = 0
        var v = 0
        while v < nodes {
            var k = first.start[v]
            while k < first.start[v + 1] {
                list[count] = first.list[k]
                count += 1
                k += 1
            }
            k = others.start[v]
            while k < others.start[v + 1] {
                let w = others.list[k]
                if before ? rank[w] < rank[v] : rank[w] > rank[v] {
                    list[count] = w
                    count += 1
                }
                k += 1
            }
            v += 1
            start[v] = count
        }
    }
}

/// Orders the nodes of one rank by where their neighbours in others are, keeping lanes in order
/// and the members of a boundary together.
private struct LayerSorter {
    let rank: Ints
    /// Each node's lane and group, 0 and -1 without one.
    let lane: Ints
    let group: Ints
    /// Each node's place in its rank, the mean of its neighbours', and its group's mean of those.
    let place: Doubles
    let key: Doubles
    let primary: Doubles
    let spare: Ints
    let spareToo: Ints
    let hasGroups: Bool
    let hasLanes: Bool

    init(ids: [NodeID], options: GraphLayout.Options, rank: Ints, _ scratch: RankScratch) {
        self.rank = rank
        lane = scratch.take(ids.count)
        group = scratch.take(ids.count, -1)
        place = scratch.numbers(ids.count)
        key = scratch.numbers(ids.count)
        primary = scratch.numbers(ids.count)
        spare = scratch.take(ids.count)
        spareToo = scratch.take(ids.count)
        hasGroups = !options.groups.isEmpty
        hasLanes = options.lanes != nil
        if let lanes = options.lanes { for (i, id) in ids.enumerated() { lane[i] = lanes[id] ?? 0 } }
        if hasGroups { for (i, id) in ids.enumerated() { group[i] = options.groups[id] ?? -1 } }
    }

    /// Notes where each of a rank's `n` nodes is.
    func number(_ layer: Ints, _ n: Int) {
        var i = 0
        while i < n {
            place[layer[i]] = Double(i)
            i += 1
        }
    }

    /// Whether node `a` goes before node `b`.
    func isBefore(_ a: Int, _ b: Int) -> Bool {
        if hasLanes && lane[a] != lane[b] { return lane[a] < lane[b] }
        let apart = primary[a] - primary[b]
        if apart > 1e-9 || apart < -1e-9 { return apart < 0 }
        if hasGroups {
            if group[a] != group[b] { return group[a] < group[b] }
            let own = key[a] - key[b]
            if own > 1e-9 || own < -1e-9 { return own < 0 }
        }
        return a < b
    }

    /// Sorts `n` nodes by merging, and says whether it did. Places a hair apart count as one,
    /// which three of them in a row can take two ways: then the order is left to `sort(by:)`, as it
    /// always was, and nothing is changed here.
    private func merge(_ layer: Ints, _ n: Int) -> Bool {
        var from = layer
        var to = spare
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
                    if b == end || a < middle && !isBefore(from[b], from[a]) {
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
            // The first pass reads the nodes from where they are; they stay there till the end.
            let sorted = to
            to = from == layer ? spareToo : from
            from = sorted
            width *= 2
        }
        var i = 1
        while i < n {
            let apart = primary[from[i]] - primary[from[i - 1]]
            if apart != 0 && apart < 1e-8 && apart > -1e-8 { return false }
            let own = key[from[i]] - key[from[i - 1]]
            if own != 0 && own < 1e-8 && own > -1e-8 { return false }
            i += 1
        }
        i = 0
        while i < n {
            layer[i] = from[i]
            i += 1
        }
        return true
    }

    func sort(_ layer: Ints, _ n: Int, _ r: Int, by neighbours: Neighbours) {
        var i = 0
        while i < n {
            let v = layer[i]
            var sum = 0.0
            var others = 0
            var k = neighbours.start[v]
            let end = neighbours.start[v + 1]
            while k < end {
                let w = neighbours.list[k]
                if rank[w] != r {
                    sum += place[w]
                    others += 1
                }
                k += 1
            }
            key[v] = others == 0 ? place[v] : sum / Double(others)
            primary[v] = key[v]
            i += 1
        }
        if hasGroups {
            var sums: [Int: (sum: Double, count: Int)] = [:]
            i = 0
            while i < n {
                let v = layer[i]
                if group[v] >= 0 {
                    let so = sums[group[v]] ?? (0, 0)
                    sums[group[v]] = (so.sum + key[v], so.count + 1)
                }
                i += 1
            }
            i = 0
            while i < n {
                let v = layer[i]
                if let g = sums[group[v]] { primary[v] = g.sum / Double(g.count) }
                i += 1
            }
        }
        // Mostly in order already, once the first sweeps are done: nothing to sort then, and
        // sorting would leave it so.
        i = 1
        while i < n && !isBefore(layer[i], layer[i - 1]) { i += 1 }
        if i < n && !merge(layer, n) {
            var nodes = UnsafeMutableBufferPointer(start: layer, count: n)
            nodes.sort(by: isBefore)
        }
        number(layer, n)
    }
}
