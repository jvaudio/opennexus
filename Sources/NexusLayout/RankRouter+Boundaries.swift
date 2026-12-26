/// Lines round boundaries (OPN-400, D886, D913).
///
/// A boundary's box covers a stretch across the flow in every rank it spans and in the gaps between
/// them, and reaches a little into the gaps before and after. A line neither of whose ends is in it is
/// *kept off* it: it passes no rank inside the box, and runs across the flow where the box is only
/// when no way that goes with the flow avoids that (its ends stand on either side of a box that spans
/// both their ranks). Then it crosses once, in one gap, straight.
///
/// Lines are first given the places they would have without boundaries, and only one that a boundary
/// is in the way of looks for others, so no other line's own places change.
extension RankRouter {
    /// The boundaries, each after the ones round it, in half points.
    struct Boundaries {
        var count: Int
        /// By node: the innermost round it, and by boundary the next one out; -1 for none.
        var owner: Ints
        var parent: Ints
        /// The ranks each spans, its box across the flow, and how far the box reaches into the gaps
        /// before its first rank and after its last.
        var first: Ints
        var last: Ints
        var low: Ints
        var high: Ints
        var before: Ints
        var after: Ints
        /// The boundaries by where their boxes start across the flow.
        var byLow: Ints
        /// Holds the numbers.
        var scratch: RankScratch
    }

    /// Room between a line and the box of a boundary it isn't in.
    static let boxMargin = 8
    /// What a line through a box is worth, as a way across the flow. No canvas is as wide.
    static let boxCost = 100_000_000
}

extension RankPlanner {
    /// Whether boundary `b` holds the innermost boundary `inner`, or is it.
    func holds(_ boxes: RankRouter.Boundaries, _ b: Int, _ inner: Int) -> Bool {
        var x = inner
        while x > b { x = boxes.parent[x] }
        return x == b
    }

    /// Whether path `l` is to keep off box `x`: neither of its ends is in it, and it spans two ranks
    /// with one of the path's gaps between them, or a rank the path passes. The gaps are
    /// `from...to`; gap `c` is before rank `c`.
    func isForeign(_ boxes: RankRouter.Boundaries, _ x: Int, _ l: Int, _ from: Int, _ to: Int) -> Bool {
        let (f, e) = (boxes.first[x], boxes.last[x])
        return e >= from && (f < e ? f < to : f < to && f >= from)
            && !holds(boxes, x, boxes.owner[source[l]]) && !holds(boxes, x, boxes.owner[target[l]])
    }

    /// How often path `l`, at the places it has, goes through a box it is to keep off, which those
    /// are, listed in `hit`, and how many of them no way avoids: those that stand between its ends in
    /// every rank from one to the other.
    func inTheWay(
        _ boxes: RankRouter.Boundaries, _ l: Int, into hit: Ints
    ) -> (times: Int, boxes: Int, sure: Int) {
        let (c0, w, k0) = (channel[l], way[l], first[l])
        let to = c0 + w * (steps[l] - 1)
        let (from, last) = c0 < to ? (c0, to) : (to, c0)
        let margin = RankRouter.boxMargin
        // Where the path goes across the flow: most boxes are nowhere near it.
        var (least, most) = (place[k0], place[k0])
        var k = 1
        while k <= steps[l] {
            let v = place[k0 + k]
            if v < least { least = v }
            if v > most { most = v }
            k += 1
        }
        least -= margin
        most += margin
        var times = 0
        var hits = 0
        var sure = 0
        var i = 0
        while i < boxes.count {
            let x = boxes.byLow[i]
            i += 1
            let (low, high) = (boxes.low[x], boxes.high[x])
            if low >= most { break }
            if high <= least || !isForeign(boxes, x, l, from, last) { continue }
            let (f, e) = (boxes.first[x], boxes.last[x])
            let before = times
            var c = c0
            k = 0
            while k < steps[l] {
                let (a, b) = (place[k0 + k], place[k0 + k + 1])
                if f < c && e >= c && (a < b ? low < b && high > a : low < a && high > b) { times += 1 }
                if k + 1 < steps[l] {
                    let r = w == 1 ? c : c - 1
                    if low - margin < b && high + margin > b && f <= r && e >= r { times += 1 }
                }
                c += w
                k += 1
            }
            if times > before {
                hit[hits] = x
                hits += 1
                let (a, b) = (place[k0], place[k0 + steps[l]])
                if f < from && e >= last && (a < b ? low < b && high > a : low < a && high > b) { sure += 1 }
            }
        }
        return (times, hits, sure)
    }

    /// Working lists for the lines boundaries are in the way of.
    final class Detours {
        /// The boxes in a line's way, and those to keep off near its way round.
        let hit, close: Ints
        /// The places looked at, sorted, and by those: how many boxes start before each in the gap in
        /// hand, and what it costs to be there in the rank in hand and in the one before.
        @exclusivity(unchecked) var places, starts, cost, last: Ints
        /// By rank passed and place: the place in the rank before it.
        @exclusivity(unchecked) var from: Ints
        @exclusivity(unchecked) var spare, spareToo, item: Ints
        /// By rank passed: where the line was.
        @exclusivity(unchecked) var was: Ints
        @exclusivity(unchecked) var room = 0
        @exclusivity(unchecked) var ranks = 0
        @exclusivity(unchecked) var table = 0

        init(_ count: Int, _ scratch: RankScratch) {
            hit = scratch.take(count)
            close = scratch.take(count)
            (places, starts, cost, last) = (hit, hit, hit, hit)
            (from, spare, spareToo, item, was) = (hit, hit, hit, hit, hit)
        }

        /// Room for `count` places to look at, for a line that passes `ranks` ranks.
        func makeRoom(_ count: Int, _ ranks: Int, _ scratch: RankScratch) {
            if count > room {
                room = 2 * count
                places = scratch.take(room)
                starts = scratch.take(room)
                cost = scratch.take(room)
                last = scratch.take(room)
                spare = scratch.take(room)
                spareToo = scratch.take(room)
                item = scratch.take(room)
            }
            if ranks > self.ranks {
                self.ranks = 2 * ranks
                was = scratch.take(self.ranks)
            }
        }

        /// Room for `from`, if that isn't more than there may be.
        func makeTable(_ count: Int, _ ranks: Int, _ scratch: RankScratch) -> Bool {
            let size = count * ranks
            if size > RankPlanner.mostPlaces { return false }
            if size > table {
                table = min(2 * size, RankPlanner.mostPlaces)
                from = scratch.take(table)
            }
            return true
        }
    }

    /// The most ranks times boxes looked at for a line that goes through a box whatever it does.
    static let mostLookedAt = 16

    /// The most ranks times places kept for one line's way round. A line with more to choose from is left as
    /// it is.
    static let mostPlaces = 4_000_000

    /// Path `l` keeps off the boxes of boundaries it isn't in, if it can.
    func keepOff(_ boxes: RankRouter.Boundaries, _ d: Detours, _ l: Int) {
        var found = inTheWay(boxes, l, into: d.hit)
        // A line that can't keep off them all, past many ranks and through many boxes, is left as it
        // is: finding the fewest for it takes longer than all else about it.
        if found.sure > 0 && (steps[l] - 1) * found.boxes > Self.mostLookedAt { return }
        // Going round some may lead through others: those are gone round too, next time.
        var tries = 0
        while found.times > found.sure && tries < 3 {
            guard goRound(boxes, d, found.boxes, l) else { return }
            let now = inTheWay(boxes, l, into: d.hit)
            if now.times >= found.times {
                var k = 1
                while k < steps[l] {
                    place[first[l] + k] = d.was[k]
                    k += 1
                }
                return
            }
            found = now
            tries += 1
        }
    }

    /// Whether `v` is in a box of `close`, or too near to it, where rank `r` is passed: that box, or -1.
    func box(_ boxes: RankRouter.Boundaries, _ close: Ints, _ n: Int, rank r: Int, at v: Int) -> Int {
        let margin = RankRouter.boxMargin
        var i = 0
        while i < n {
            let x = close[i]
            if boxes.low[x] - margin >= v { return -1 }
            if boxes.high[x] + margin > v && boxes.first[x] <= r && boxes.last[x] >= r { return x }
            i += 1
        }
        return -1
    }

    /// New places for path `l` in the ranks it passes, looking beside the `hits` boxes in its way:
    /// through as few boxes as can be, then as short and as straight. The old ones are kept in `was`. False
    /// if there are too many places to choose from, and the path is as it was.
    func goRound(_ boxes: RankRouter.Boundaries, _ d: Detours, _ hits: Int, _ l: Int) -> Bool {
        let margin = RankRouter.boxMargin
        let passed = steps[l] - 1
        let (k0, w) = (first[l], way[l])
        let (start, end) = (place[k0], place[k0 + steps[l]])
        let r0 = w == 1 ? channel[l] : channel[l] - 1
        let seeds = 2 + 2 * hits
        d.makeRoom(seeds * (2 * passed + 1) + 1, passed + 1, scratch)
        let (places, starts, cost, last) = (d.places, d.starts, d.cost, d.last)
        var (least, most) = (start < end ? start : end, start < end ? end : start)
        var i = 0
        while i < hits {
            let x = d.hit[i]
            if boxes.low[x] - margin < least { least = boxes.low[x] - margin }
            if boxes.high[x] + margin > most { most = boxes.high[x] + margin }
            i += 1
        }
        var near = 0
        let to = channel[l] + w * passed
        let (low, high) = to < channel[l] ? (to, channel[l]) : (channel[l], to)
        i = 0
        while i < boxes.count && boxes.low[boxes.byLow[i]] - margin < most {
            let x = boxes.byLow[i]
            i += 1
            if boxes.high[x] + margin > least && isForeign(boxes, x, l, low, high) {
                d.close[near] = x
                near += 1
            }
        }
        let close = d.close

        // Worth looking at in every rank: straight on from either end, beside each box, and where
        // something is there, the nearest places on either side of it.
        var found = 0
        var s = 0
        while s < seeds {
            let v: Int
            if s < 2 {
                v = s == 0 ? start : end
            } else {
                let x = d.hit[(s - 2) / 2]
                v = s % 2 == 0 ? boxes.low[x] - margin : boxes.high[x] + margin
            }
            places[found] = v
            found += 1
            i = 0
            while i < passed {
                let r = r0 + w * i
                i += 1
                var side = 0
                while side < 2 {
                    let up = side == 0
                    side += 1
                    var at = v
                    while true {
                        at = free(at, r, r, up: up, reach: RankRouter.anywhere)
                        let x = box(boxes, close, near, rank: r, at: at)
                        if x < 0 { break }
                        at = up ? boxes.high[x] + margin : boxes.low[x] - margin
                    }
                    if at == v { break }
                    places[found] = at
                    found += 1
                }
            }
            s += 1
        }
        i = 0
        while i < found {
            d.item[i] = 0
            i += 1
        }
        sort(places, d.item, found, d.spare, d.spareToo)
        var count = 0
        i = 0
        while i < found {
            if count == 0 || places[count - 1] != places[i] {
                places[count] = places[i]
                count += 1
            }
            i += 1
        }

        guard d.makeTable(count, passed + 1, scratch) else { return false }
        let from = d.from

        // Rank by rank, the least it costs to be at each place. A run's length and the boxes it goes
        // through both only grow with where it ends, so one look each way finds the best start.
        let turn = 2 * RankRouter.bendCost
        let never = Int.max / 4
        var p = 0
        while p < count {
            last[p] = places[p] == start ? 0 : never
            p += 1
        }
        var k = 0
        while k <= passed {
            // The gap before this rank, or before its target.
            let c = channel[l] + w * k
            i = 0
            var before = 0
            p = 0
            while p < count {
                let v = places[p]
                while i < near && boxes.low[close[i]] < v {
                    if boxes.first[close[i]] < c && boxes.last[close[i]] >= c { before += 1 }
                    i += 1
                }
                starts[p] = v + RankRouter.boxCost * before
                p += 1
            }
            let row = k * count
            p = 0
            while p < count {
                cost[p] = last[p]
                from[row + p] = p
                p += 1
            }
            var best = never
            var at = 0
            p = 0
            while p < count {
                if best + starts[p] + turn < cost[p] {
                    cost[p] = best + starts[p] + turn
                    from[row + p] = at
                }
                if last[p] - starts[p] < best {
                    best = last[p] - starts[p]
                    at = p
                }
                p += 1
            }
            best = never
            p = count - 1
            while p >= 0 {
                if best - starts[p] + turn < cost[p] {
                    cost[p] = best - starts[p] + turn
                    from[row + p] = at
                }
                if last[p] + starts[p] < best {
                    best = last[p] + starts[p]
                    at = p
                }
                p -= 1
            }
            if k < passed {
                // Only where nothing is in the way in the rank itself.
                let r = r0 + w * k
                let (los, his) = (blockLo + blockStart[r], blockHi + blockStart[r])
                var b = 0
                var x = 0
                var reach = -RankRouter.anywhere
                p = 0
                while p < count {
                    let v = places[p]
                    while b < blockCount[r] && his[b] <= v { b += 1 }
                    while x < near && boxes.low[close[x]] - margin < v {
                        let end = boxes.high[close[x]] + margin
                        if end > reach && boxes.first[close[x]] <= r && boxes.last[close[x]] >= r { reach = end }
                        x += 1
                    }
                    last[p] = reach > v || b < blockCount[r] && los[b] < v ? never : cost[p]
                    p += 1
                }
            }
            k += 1
        }
        p = 0
        while places[p] != end { p += 1 }
        k = passed
        while k > 0 {
            p = from[k * count + p]
            d.was[k] = place[k0 + k]
            place[k0 + k] = places[p]
            k -= 1
        }
        return true
    }

    /// The straight stretch each gap needs at its ends for the boxes that reach into it, where a line
    /// that isn't theirs runs beside one: past the box. `stepPath` and `stepIndex` are each gap's steps,
    /// from `start` on.
    func clearBoxes(
        _ boxes: RankRouter.Boundaries, _ stepPath: Ints, _ stepIndex: Ints, _ start: Ints, _ stubs: Ints
    ) {
        var x = 0
        while x < boxes.count {
            var side = 0
            while side < 2 {
                let c = side == 0 ? boxes.first[x] : boxes.last[x] + 1
                let reach = (side == 0 ? boxes.before[x] : boxes.after[x]) + RankRouter.boxMargin
                side += 1
                // Most reach no further than caps need.
                var i = reach > stubs[c] ? start[c] : start[c + 1]
                while i < start[c + 1] {
                    let l = stepPath[i]
                    let p = first[l] + stepIndex[i]
                    i += 1
                    let (a, b) = (place[p], place[p + 1])
                    if (a < b ? boxes.low[x] < b && boxes.high[x] > a : boxes.low[x] < a && boxes.high[x] > b)
                        && !holds(boxes, x, boxes.owner[source[l]]) && !holds(boxes, x, boxes.owner[target[l]])
                    {
                        stubs[c] = reach
                        break
                    }
                }
            }
            x += 1
        }
    }
}
