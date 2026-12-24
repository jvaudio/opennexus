import CoreGraphics

/// Room for labels between ranks, and their places in it (OPN-146).
///
/// Where the flow runs right a label is long along it and thin across it, so it sits on its line
/// just before the channel's tracks or just after them, in a column as wide as the widest label
/// there; labels too near each other across the flow take a column each. Nothing runs across those
/// columns but the lines that go straight through them. Where the flow runs down a label is long
/// across it, so it sits on its line's run and the tracks beside it stand farther off. It may stand
/// to one side there, its line still well inside it, when that clears another line.
///
/// Either way a label is inside its channel, past the straight stretch the caps need at each end,
/// so it can't reach a node or a cap; and the channel is widened for it before ranks are placed.
/// That holds up to the widest a channel may be (D781); `Plan.crowdedLabels` counts the labels of
/// channels that would need more.
extension RankRouter {
    /// A label's place in its channel.
    struct Label: Sendable {
        var path: Int
        var channel: Int
        /// Its middle across the flow, and its size along it.
        var across: Int
        var size: Int
        /// Which room it is in; -1 when it sits on the run that starts from `at`.
        var side: Int
        /// Its middle, from the start of the room or, for the far one, back from its end.
        var at: Int
        /// Its channel would have to be wider than it may be.
        var isCrowded = false
    }

    /// The room a channel keeps for labels before its tracks and after them, and how long its
    /// longest cluster is.
    struct LabelRoom: Sendable {
        var near = 0
        var far = 0
        var span = 0
    }

    // Half points.
    /// Between a label's column and what is next to it, and between labels end to end.
    static let labelGap = 16
    /// How far a label's middle must be, across the flow, from another line and from another
    /// label in its column. A label is 22 points tall.
    static let labelToLine = 24
    static let labelToLabel = 46
    /// How far inside a label its own line stays when the label stands past the end of its run.
    static let labelHold = 20
    /// Lines nearer than this, though clear of it, make a place crowded.
    static let labelCrowd = 60

    /// Where a channel's rooms and tracks are, end to end in its middle, or drawn closer together
    /// in a channel too narrow for them: labels first, then tracks.
    static func zones(_ room: LabelRoom, near: Int, far: Int, stub: Int)
        -> (near: Int, nearSize: Int, tracks: Int, span: Int, farSize: Int)
    {
        let width = far - near
        let need = room.near + room.span + room.far
        if need + 2 * stub <= width + 2 {
            let start = near + (width - need) / 2
            return (start, room.near, start + room.near, room.span, room.far)
        }
        let inner = max(width - 2 * stub, 0)
        let start = near + (width - inner) / 2
        // Tracks keep a point between them while there is one.
        let span = min(room.span, max(inner - room.near - room.far, min(room.span / 8, inner)))
        let before = (inner - span) * room.near / max(room.near + room.far, 1)
        return (start, before, start + before, span, inner - span - before)
    }

    /// `x` of `whole`, where `whole` was drawn `size` long.
    static func scaled(_ x: Int, _ size: Int, _ whole: Int) -> Int {
        size == whole || whole <= 0 ? x : x * size / whole
    }

    /// Where along the flow the middle of a label in a column is. One on a run is on its track.
    static func labelPosition(_ plan: Plan, _ label: Label, _ near: Int, _ far: Int) -> Int {
        let c = label.channel
        let room = plan.rooms[c]
        let z = zones(room, near: near, far: far, stub: plan.channelStubs[c])
        let at =
            label.side == 0
            ? z.near + scaled(label.at, z.nearSize, room.near)
            : z.tracks + z.span + z.farSize - scaled(label.at, z.farSize, room.far)
        // In a channel drawn too close it still keeps off the nodes beside it, if it fits at all.
        let half = label.size / 2 + 4
        return near + half <= far - half ? min(max(at, near + half), far - half) : (near + far) / 2
    }
}

extension RankPlanner {
    /// Notes path `l`'s label. One with no size, or none a canvas has, is left out.
    func readLabel(_ size: CGSize, at t: CGFloat, _ l: Int, reversed: Bool) {
        let down = options.direction == .down
        let along = down ? size.height : size.width
        let across = down ? size.width : size.height
        guard along > 0, across > 0, along < RankRouter.limit, across < RankRouter.limit else { return }
        labelAlong[l] = RankRouter.half(along)
        labelAcross[l] = RankRouter.half(across)
        let want = t > 0 ? (t < 1 ? Int((t * 1000).rounded()) : 1000) : 0
        labelWant[l] = reversed ? 1000 - want : want
        labelled += 1
    }

    // MARK: Labels on runs (the flow runs down)

    /// How far apart one side's ports are: far enough that a label on a straight line from one
    /// clears the line from the next, where the side is long enough.
    func labelPitch(_ ends: Ints, _ n: Int, _ length: Int) -> Int {
        var widest = 0
        var i = 0
        while i < n {
            let w = labelAcross[ends[i] / 2]
            if w > widest { widest = w }
            i += 1
        }
        return max(RankRouter.portPitch, min(widest / 2 + 4, length / (n + 1)))
    }

    /// Makes room for the labels on the runs of one cluster (`stack[i..<j]`, of `tracks` tracks)
    /// and finds each its place along its run; how much longer the cluster gets.
    func placeRunLabels(cluster i: Int, _ j: Int, _ tracks: Int, _ w: RankPlanner.Channel) -> Int {
        let flags = w.flags
        var t = 0
        while t < tracks {
            flags[t] = 0
            t += 1
        }
        var any = false
        var x = i
        while x < j {
            let run = w.order[w.stack[x]]
            if labelStep[w.path[run]] == w.step[run] {
                let tall = labelAlong[w.path[run]] / 2
                let at = w.height[w.stack[x]] - 1
                if tall > flags[at] { flags[at] = tall }
                any = true
            }
            x += 1
        }
        guard any else { return 0 }
        // Each track's shift from where it would be: half of every label it stands beside.
        var extra = flags[0]
        var before = flags[0]
        flags[0] = extra
        t = 1
        while t < tracks {
            let half = flags[t]
            if before + half > 0 { extra += max(before + half + 4 - RankRouter.trackPitch, 0) }
            flags[t] = extra
            before = half
            t += 1
        }
        let total = extra + before
        x = i
        while x < j {
            let at = w.stack[x]
            let run = w.order[at]
            let l = w.path[run]
            let p = first[l] + w.step[run]
            shift[p] = flags[w.height[at] - 1]
            spread[p] = total
            if labelStep[l] == w.step[run] {
                plan.labels.append(
                    RankRouter.Label(
                        path: l, channel: channel[l] + way[l] * w.step[run],
                        across: placeOnRun(at, w), size: labelAlong[l], side: -1, at: p))
            }
            x += 1
        }
        return total
    }

    /// How many lines on each side a label looks at for a place between them. More than that many
    /// under one label can't be cleared by moving it.
    static let closest = 8

    /// Where a label on a run from `a` to `b` may have its middle, and where path `l` wants it, on
    /// its step `k`. Whole on its run where that is long enough; it may stand past the run's ends,
    /// its line still well inside it, when that clears another.
    func span(_ l: Int, _ k: Int) -> (low: Int, high: Int, want: Int) {
        let half = labelAcross[l] / 2
        let a = place[first[l] + k]
        let b = place[first[l] + k + 1]
        let (left, right) = a < b ? (a, b) : (b, a)
        let reach = half > RankRouter.labelHold ? half - RankRouter.labelHold : 0
        // Where on this run the path's own fraction falls.
        var part = labelWant[l] * steps[l] - 1000 * k
        if part < 0 { part = 0 }
        if part > 1000 { part = 1000 }
        var want = (a + b) / 2
        if right - left >= 2 * half {
            want = a + (b - a) * part / 1000
            if want < left + half { want = left + half }
            if want > right - half { want = right - half }
        }
        return (left - reach, right + reach, want)
    }

    /// The first of `n` sorted numbers that is over `v`.
    func firstOver(_ v: Int, _ list: Ints, _ n: Int) -> Int {
        var a = 0
        var b = n
        while a < b {
            let m = (a + b) / 2
            if list[m] > v { b = m } else { a = m + 1 }
        }
        return a
    }

    /// The place in `low...high` nearest `want` where a label `half` wide each way covers the
    /// fewest of `n` sorted lines, and how many. Beyond `from...to` lines aren't known.
    func clearest(_ list: Ints, _ n: Int, half: Int, low: Int, high: Int, want: Int, from: Int, to: Int)
        -> (at: Int, covers: Int)
    {
        let wide = half + 2
        var best = want
        var fewest = firstOver(want + wide - 1, list, n) - firstOver(want - wide, list, n)
        if fewest == 0 { return (want, 0) }
        var away = 0
        let lowest = low > from + wide ? low : from + wide
        let highest = high < to - wide ? high : to - wide
        // Just past each line, on either side. The lines a label there covers are the next ones
        // on or before it, so both ends of what it covers only ever move on.
        var ahead = 0
        var behind = 0
        var same = 0
        var i = 0
        while i < n {
            let line = list[i]
            while same < n && list[same] <= line { same += 1 }
            while ahead < n && list[ahead] < line + 2 * wide { ahead += 1 }
            while list[behind] <= line - 2 * wide { behind += 1 }
            let after = line + wide
            if after >= lowest && after <= highest {
                let hits = ahead - same
                let d = after > want ? after - want : want - after
                if hits < fewest || hits == fewest && d < away {
                    best = after
                    fewest = hits
                    away = d
                }
            }
            let before = line - wide
            // The first line at this place stands for all of them.
            if before >= lowest && before <= highest && (i == 0 || list[i - 1] < line) {
                let hits = i - behind
                let d = before > want ? before - want : want - before
                if hits < fewest || hits == fewest && d < away {
                    best = before
                    fewest = hits
                    away = d
                }
            }
            i += 1
        }
        return (best, fewest)
    }

    /// Picks the gap each label goes in, of those its line crosses, in link order: where it is
    /// likely to cover the fewest lines, then where there is room, then nearest to where it wants
    /// to be. Tracks aren't known yet, so a line that turns in a gap counts half where it comes in
    /// and half where it goes out.
    func chooseGaps(_ stepPath: Ints, _ stepIndex: Ints, _ start: Ints, _ stubs: Ints, widest: Int) {
        let channels = plan.rankCount + 1
        let total = start[channels]
        let ends = scratch.take(total * 2)
        let owners = scratch.take(total * 2)
        let spare = scratch.take(total * 2)
        let spareOwner = scratch.take(total * 2)
        var i = 0
        while i < total {
            let p = first[stepPath[i]] + stepIndex[i]
            ends[i * 2] = place[p]
            ends[i * 2 + 1] = place[p + 1]
            // As `gather` reads them: every line counts, whatever its track.
            owners[i * 2] = stepPath[i] * 3 + 2
            owners[i * 2 + 1] = stepPath[i] * 3 + 2
            i += 1
        }
        var c = 0
        while c < channels {
            let n = (start[c + 1] - start[c]) * 2
            if n > 1 { sort(ends + start[c] * 2, owners + start[c] * 2, n, spare, spareOwner) }
            c += 1
        }
        let load = scratch.take(channels)
        let close = scratch.take(Self.closest * 2)
        var l = 0
        while l < count {
            if labelAlong[l] > 0 {
                var step = 0
                var least = Int.max
                // The gap it wants first: when that is clear, no other is looked at.
                let wanted = min(labelWant[l] * steps[l] / 1000, steps[l] - 1)
                step = wanted
                var turn = 0
                while turn < steps[l] && steps[l] > 1 {
                    let k = turn == 0 ? wanted : turn <= wanted ? turn - 1 : turn
                    turn += 1
                    let off = distance((1000 * k + 500) / steps[l], labelWant[l])
                    if off >= least { continue }
                    let c = channel[l] + way[l] * k
                    let s = span(l, k)
                    let base = start[c] * 2
                    let known = gather(
                        ends + base, owners + base, (start[c + 1] - start[c]) * 2, base: 1, own: l, mine: 0,
                        round: s.want, into: close)
                    let (_, covers) = clearest(
                        close, known.count, half: labelAcross[l] / 2, low: s.low, high: s.high, want: s.want,
                        from: known.from, to: known.to)
                    let isFull = 2 * stubs[c] + load[c] + labelAlong[l] > widest
                    let cost = covers * 10_000 + (isFull ? 5_000 : 0) + off
                    if cost < least {
                        least = cost
                        step = k
                    }
                }
                labelStep[l] = step
                load[channel[l] + way[l] * step] += labelAlong[l] + 4
            }
            l += 1
        }
    }

    /// The lines nearest `v` in a sorted list, `closest` at most each way, that cross track `mine`
    /// and aren't path `own`'s; and between which places those are all there are. Each entry of
    /// `by` is its path and its track, in a number of `base`, and 0 for the near side of its
    /// channel, 1 for the far, 2 for both.
    func gather(
        _ list: Ints, _ by: Ints, _ n: Int, base: Int, own: Int, mine: Int, round v: Int, into close: Ints
    ) -> (count: Int, from: Int, to: Int) {
        let most = Self.closest
        let middle = firstOver(v, list, n)
        var i = middle > most ? middle - most : 0
        let end = middle + most < n ? middle + most : n
        let from = i > 0 ? list[i] : -RankRouter.anywhere
        let to = end < n ? list[end - 1] : RankRouter.anywhere
        var count = 0
        while i < end {
            let entry = by[i]
            let code = entry / 3
            let path = code / base
            if path != own {
                let side = entry - code * 3
                let track = code - path * base
                if side == 2 || side == 0 && track > mine || side == 1 && track < mine {
                    close[count] = list[i]
                    count += 1
                }
            }
            i += 1
        }
        return (count, from, to)
    }

    /// Lists where this channel's lines cross its tracks, once its runs have theirs. A line that
    /// doesn't turn crosses them all; one that does crosses those before its own where it meets the
    /// near side, and those after it where it meets the far one.
    func listCrossings(_ paths: Ints, _ stepIndex: Ints, _ n: Int, _ runs: Int, _ w: Channel) {
        let (at, by) = (w.crossAt, w.crossBy)
        // Each entry is its path, its track, and 0 for the near side, 1 for the far, 2 for both.
        var count = 0
        var i = 0
        while i < n {
            let l = paths[i]
            let k = stepIndex[i]
            let p = first[l] + k
            let code = (l * (n + 1) + track[p]) * 3
            if place[p] == place[p + 1] {
                at[count] = place[p]
                by[count] = code + 2
                count += 1
            } else {
                at[count] = place[p]
                by[count] = code + (way[l] == 1 || k == 0 ? 0 : 1)
                at[count + 1] = place[p + 1]
                by[count + 1] = code + (way[l] == 1 || k == steps[l] - 1 ? 1 : 0)
                count += 2
            }
            i += 1
        }
        if count > 1 { sort(at, by, count, w.spareKey, w.spare) }
        w.crossings = count
        w.steps = n
    }

    /// The middle of the label on the run `order[at]`: as near as it can be to where it wants to
    /// be while it crosses the fewest other lines.
    func placeOnRun(_ at: Int, _ w: Channel) -> Int {
        let run = w.order[at]
        let l = w.path[run]
        let s = span(l, w.step[run])
        let known = gather(
            w.crossAt, w.crossBy, w.crossings, base: w.steps + 1, own: l, mine: w.height[at] - 1, round: s.want,
            into: w.close)
        return clearest(
            w.close, known.count, half: labelAcross[l] / 2, low: s.low, high: s.high, want: s.want, from: known.from,
            to: known.to
        ).at
    }

    /// Where labels sit on runs a channel's need is its longest cluster's.
    func countCrowded(_ stubs: Ints, _ spans: Ints, widest: Int) {
        var i = 0
        while i < plan.labels.count {
            let c = plan.labels[i].channel
            if 2 * stubs[c] + spans[c] > widest { plan.labels[i].isCrowded = true }
            i += 1
        }
    }

    // MARK: Labels in columns (the flow runs right)

    /// Gives every label its column, in link order.
    func placeLabels(
        _ stepPath: Ints, _ stepIndex: Ints, _ start: Ints, _ stubs: Ints, _ spans: Ints, widest: Int
    ) {
        let channels = plan.rankCount + 1
        // Where lines meet each channel's near side (2c) and far side (2c + 1), sorted.
        let at = scratch.take(channels * 2 + 1)
        let total = start[channels]
        let lines = scratch.take(total * 2)
        let owners = scratch.take(total * 2)
        let spare = scratch.take(total * 2)
        let spareOwner = scratch.take(total * 2)
        var end = 0
        var c = 0
        while c < channels {
            var side = 0
            while side < 2 {
                at[2 * c + side] = end
                var i = start[c]
                while i < start[c + 1] {
                    let l = stepPath[i]
                    let k = stepIndex[i]
                    let p = first[l] + k
                    let entersNear = way[l] == 1 || k == 0
                    let leavesFar = way[l] == 1 || k == steps[l] - 1
                    if entersNear == (side == 0) {
                        lines[end] = place[p]
                        owners[end] = l
                        end += 1
                    }
                    if leavesFar == (side == 1) {
                        lines[end] = place[p + 1]
                        owners[end] = l
                        end += 1
                    }
                    i += 1
                }
                let n = end - at[2 * c + side]
                if n > 1 { sort(lines + at[2 * c + side], owners + at[2 * c + side], n, spare, spareOwner) }
                side += 1
            }
            c += 1
        }
        at[channels * 2] = end

        // Each side's columns as a list, from the side in, and each column's labels as another.
        let head = scratch.take(channels * 2, -1)
        let room = scratch.take(channels * 2)
        let width = scratch.take(labelled)
        let next = scratch.take(labelled, -1)
        let labels = scratch.take(labelled, -1)
        let nextLabel = scratch.take(labelled, -1)
        let sideOf = scratch.take(labelled)
        let columnOf = scratch.take(labelled)
        let placeOf = scratch.take(labelled)
        var columns = 0
        plan.labels.reserveCapacity(labelled)

        /// The column of side `s` a label at `v` fits in, the first; -1 for none.
        func column(_ s: Int, _ v: Int) -> Int {
            var col = head[s]
            while col >= 0 {
                var other = labels[col]
                while other >= 0 && distance(placeOf[other], v) >= RankRouter.labelToLabel { other = nextLabel[other] }
                if other < 0 { return col }
                col = next[col]
            }
            return -1
        }
        /// How bad side `s` at `v` is for path `l`'s label: lines it would cover first, then a
        /// channel past its limit, then how far it is from where it wants to be, how much wider
        /// it makes its channel, and how near other lines are.
        func cost(_ l: Int, _ s: Int, _ v: Int, off: Int) -> Int {
            var a = at[s]
            var b = at[s + 1]
            let last = b
            while a < b {
                let m = (a + b) / 2
                if lines[m] > v - RankRouter.labelCrowd { b = m } else { a = m + 1 }
            }
            var covers = 0
            var beside = 0
            while a < last && lines[a] < v + RankRouter.labelCrowd {
                if owners[a] != l {
                    if distance(lines[a], v) < RankRouter.labelToLine { covers += 1 } else { beside += 1 }
                }
                a += 1
            }
            let size = labelAlong[l] + RankRouter.labelGap
            let col = column(s, v)
            let more = col < 0 ? size : max(size - width[col], 0)
            let c = s / 2
            let need = 2 * stubs[c] + spans[c] + room[2 * c] + room[2 * c + 1] + more
            return covers * 10_000_000 + (need > widest ? 1_000_000 : 0) + off * 4 + more + beside * 60
        }

        var l = 0
        while l < count {
            if labelAlong[l] > 0 {
                var best = Int.max
                var (side, across) = (0, 0)
                var k = 0
                while k < steps[l] {
                    let c = channel[l] + way[l] * k
                    let entersNear = way[l] == 1 || k == 0
                    let leavesFar = way[l] == 1 || k == steps[l] - 1
                    let into = cost(
                        l, entersNear ? 2 * c : 2 * c + 1, place[first[l] + k],
                        off: distance((1000 * k + 250) / steps[l], labelWant[l]))
                    if into < best {
                        best = into
                        side = entersNear ? 2 * c : 2 * c + 1
                        across = place[first[l] + k]
                    }
                    let out = cost(
                        l, leavesFar ? 2 * c + 1 : 2 * c, place[first[l] + k + 1],
                        off: distance((1000 * k + 750) / steps[l], labelWant[l]))
                    if out < best {
                        best = out
                        side = leavesFar ? 2 * c + 1 : 2 * c
                        across = place[first[l] + k + 1]
                    }
                    k += 1
                }
                let label = plan.labels.count
                let size = labelAlong[l] + RankRouter.labelGap
                var col = column(side, across)
                if col < 0 {
                    col = columns
                    columns += 1
                    // Last of its side's, so it is the farthest in.
                    if head[side] < 0 {
                        head[side] = col
                    } else {
                        var tail = head[side]
                        while next[tail] >= 0 { tail = next[tail] }
                        next[tail] = col
                    }
                }
                if size > width[col] {
                    room[side] += size - width[col]
                    width[col] = size
                }
                nextLabel[label] = labels[col]
                labels[col] = label
                sideOf[label] = side
                columnOf[label] = col
                placeOf[label] = across
                plan.labels.append(
                    RankRouter.Label(
                        path: l, channel: side / 2, across: across, size: labelAlong[l], side: side % 2, at: 0))
            }
            l += 1
        }

        // Where each column's middle is in its room.
        let middle = scratch.take(columns)
        plan.rooms = [RankRouter.LabelRoom](repeating: .init(), count: channels)
        c = 0
        while c < channels {
            var side = 0
            while side < 2 {
                var col = head[2 * c + side]
                var before = 0
                while col >= 0 {
                    middle[col] = before + (width[col] - RankRouter.labelGap) / 2
                    before += width[col]
                    col = next[col]
                }
                side += 1
            }
            // The last column's gap is for the tracks or the columns past it; with neither, there
            // is nothing to keep it from.
            var (near, far) = (room[2 * c], room[2 * c + 1])
            if spans[c] == 0 && !hasRuns(stepPath, stepIndex, start[c], start[c + 1]) {
                if far == 0 { near = max(near - RankRouter.labelGap, 0) }
                if near == 0 { far = max(far - RankRouter.labelGap, 0) }
            }
            plan.rooms[c] = RankRouter.LabelRoom(near: near, far: far, span: spans[c])
            c += 1
        }
        var i = 0
        while i < plan.labels.count {
            plan.labels[i].at = middle[columnOf[i]]
            let c = sideOf[i] / 2
            if 2 * stubs[c] + spans[c] + plan.rooms[c].near + plan.rooms[c].far > widest {
                plan.labels[i].isCrowded = true
            }
            i += 1
        }
    }

    /// Whether any of a channel's steps turns.
    func hasRuns(_ stepPath: Ints, _ stepIndex: Ints, _ from: Int, _ to: Int) -> Bool {
        var i = from
        while i < to {
            let p = first[stepPath[i]] + stepIndex[i]
            if place[p] != place[p + 1] { return true }
            i += 1
        }
        return false
    }
}
