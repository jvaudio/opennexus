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

    /// Where along the flow a label's middle is.
    static func labelPosition(_ plan: Plan, _ label: Label, near: Int, far: Int) -> Int {
        let c = label.channel
        if label.side < 0 { return trackPosition(plan, label.at, channel: c, near: near, far: far) }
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
        if down { labelStep[l] = min(labelWant[l] * steps[l] / 1000, steps[l] - 1) }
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
    func placeRunLabels(
        _ paths: Ints, _ stepIndex: Ints, _ n: Int, cluster i: Int, _ j: Int, _ tracks: Int,
        _ w: RankPlanner.Channel
    ) -> Int {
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
                        across: placeOnRun(at, paths, stepIndex, n, i, j, w), size: labelAlong[l], side: -1, at: p))
            }
            x += 1
        }
        return total
    }

    /// The middle of the label on the run `order[at]`: as near as it can be to where it wants to
    /// be while it crosses the fewest other lines.
    func placeOnRun(_ at: Int, _ paths: Ints, _ stepIndex: Ints, _ n: Int, _ i: Int, _ j: Int, _ w: Channel) -> Int {
        let run = w.order[at]
        let l = w.path[run]
        let half = labelAcross[l] / 2
        let a = place[first[l] + w.step[run]]
        let b = place[first[l] + w.step[run] + 1]
        // Whole on its run where that is long enough; it may stand past the run's ends, its line
        // still well inside it, when that clears another.
        let reach = max(half - RankRouter.labelHold, 0)
        let low = min(a, b) - reach
        let high = max(a, b) + reach
        // Where on this run the path's own fraction falls.
        let part = min(max(labelWant[l] * steps[l] - 1000 * w.step[run], 0), 1000)
        let fits = max(a, b) - min(a, b) >= 2 * half
        let want = fits ? min(max(a + (b - a) * part / 1000, min(a, b) + half), max(a, b) - half) : (a + b) / 2
        // The lines that cross this track: those that turn after it on their way in, those that
        // turned before it on their way out, and those that don't turn.
        let crossing = w.used
        var lines = 0
        var x = 0
        while x < n {
            let p = first[paths[x]] + stepIndex[x]
            if place[p] == place[p + 1] && paths[x] != l && lines < 2 * n {
                crossing[lines] = place[p]
                lines += 1
            }
            x += 1
        }
        x = i
        while x < j {
            let other = w.order[w.stack[x]]
            let o = w.path[other]
            let (from, to) = (w.from[other], w.to[other])
            let mine = w.height[at]
            let theirs = w.height[w.stack[x]]
            if o != l && from != to && theirs != mine {
                let k = w.step[other]
                let entersNear = way[o] == 1 || k == 0
                let leavesFar = way[o] == 1 || k == steps[o] - 1
                if entersNear == (theirs > mine) {
                    crossing[lines] = from
                    lines += 1
                }
                if leavesFar == (theirs < mine) {
                    crossing[lines] = to
                    lines += 1
                }
            }
            x += 1
        }
        func crossings(_ v: Int) -> Int {
            var hits = 0
            var x = 0
            while x < lines {
                if distance(crossing[x], v) < half + 2 { hits += 1 }
                x += 1
            }
            return hits
        }
        var best = want
        var fewest = crossings(want)
        guard fewest > 0 else { return want }
        x = 0
        while x < lines * 2 {
            // Just past each of them, on either side.
            let v = crossing[x / 2] + (x % 2 == 0 ? half + 2 : -half - 2)
            if v >= low && v <= high {
                let hits = crossings(v)
                if hits < fewest || hits == fewest && distance(v, want) < distance(best, want) {
                    best = v
                    fewest = hits
                }
            }
            x += 1
        }
        return best
    }

    /// Where labels sit on runs a channel's need is its longest cluster's.
    func countCrowded(_ stubs: Ints, _ spans: Ints, widest: Int) {
        var i = 0
        while i < plan.labels.count {
            let c = plan.labels[i].channel
            if 2 * stubs[c] + spans[c] > widest { plan.crowdedLabels += 1 }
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
            if 2 * stubs[c] + spans[c] + plan.rooms[c].near + plan.rooms[c].far > widest { plan.crowdedLabels += 1 }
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
