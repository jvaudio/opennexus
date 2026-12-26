import CoreGraphics
import Foundation
import NexusCore

/// A box a structure draws behind its topics (matrix cells, tree-table cells), stored
/// relative to its owning node's centre so it follows that node's animation.
public struct LayoutCell: Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// A matrix quadrant, titled by its node.
        case matrixCell
        /// A tree-table row header (colour bar on the left).
        case tableRow
        /// A tree-table cell.
        case tableCell
    }

    public var kind: Kind
    public var rect: CGRect

    public init(kind: Kind, rect: CGRect) {
        self.kind = kind
        self.rect = rect
    }
}

/// One subtree laid out on its own, relative to its top node's centre at the origin.
struct LocalLayout {
    var frames: [NodeID: NodeFrame] = [:]
    var families: [NodeID: String] = [:]
    var cells: [NodeID: LayoutCell] = [:]

    /// Every frame and cell, the same in any dictionary order (`BoundingBox`, OPN-328).
    var bbox: CGRect {
        var r = BoundingBox()
        for f in frames.values { r.add(f.rect) }
        for (id, c) in cells {
            guard let f = frames[id] else { continue }
            r.add(c.rect.offsetBy(dx: f.center.x, dy: f.center.y))
        }
        return r.rect
    }

    func translated(by d: CGPoint) -> LocalLayout {
        var out = self
        for (id, f) in frames {
            out.frames[id]?.center = CGPoint(x: f.center.x + d.x, y: f.center.y + d.y)
        }
        return out
    }
}

/// Timeline, fishbone, matrix, tree table and indented tree (artboard S4). Each lays out
/// its whole subtree; deeper levels hang as indented stacks.
struct StructureLayouts {
    let nodes: [NodeID: LayoutNode]
    let spacing: LayoutSpacing

    static let indent: CGFloat = 22
    static let stackGap: CGFloat = 10

    func size(_ id: NodeID) -> CGSize { nodes[id]?.size ?? .zero }
    func kids(_ id: NodeID) -> [NodeID] { nodes[id]?.children ?? [] }

    func layout(_ top: NodeID, structure: LayoutStructure, depth: Int, side: Side) -> LocalLayout {
        var l = LocalLayout()
        let s = size(top)
        l.frames[top] = NodeFrame(center: .zero, size: s, side: side, depth: depth)
        switch structure.family {
        case "timeline":
            switch structure {
            case .timelineVertical: timelineVertical(top, depth: depth, into: &l)
            case .timelineAlternating: timelineAlternating(top, depth: depth, side: side, into: &l)
            case .timelineWrapped: timeline(top, depth: depth, side: side, wrap: Self.wrapWidth, into: &l)
            default: timeline(top, depth: depth, side: side, into: &l)
            }
        case "fishbone":
            // fishbone.left: bones grow left of the head; .right mirrors. A branch on the
            // left of its parent always grows left so it never folds back.
            let bodyLeft = structure == .fishboneLeft ? side != .right || depth == 0 : side == .left
            fishbone(top, depth: depth, bodyLeft: bodyLeft, into: &l)
        case "matrix":
            matrix(top, depth: depth, into: &l)
        case "treeTable":
            treeTable(top, depth: depth, into: &l)
        default:  // tree.indented
            let r = l.frames[top]!.rect
            l.families[top] = "indent"
            let x = side == .left ? r.maxX - Self.indent : r.minX + Self.indent
            _ = stack(
                kids(top), x: x, top: r.maxY + 12, depth: depth + 1, side: side == .left ? .left : .right, into: &l)
        }
        return l
    }

    /// Stacks `ids` (and, indented, their subtrees) downward starting at `top`. `x` is the
    /// left edge for `.right` and the right edge for `.left`. Returns the bottom edge.
    @discardableResult
    func stack(
        _ ids: [NodeID], x: CGFloat, top: CGFloat, depth: Int, side: Side, gap: CGFloat = Self.stackGap,
        into l: inout LocalLayout
    ) -> CGFloat {
        /// One topic's children, part of the way down their stack.
        struct Level {
            let ids: [NodeID]
            let x: CGFloat
            let depth: Int
            var next = 0
            var y: CGFloat
            var bottom: CGFloat
        }
        var levels = [Level(ids: ids, x: x, depth: depth, y: top, bottom: top)]
        while true {
            let at = levels.count - 1
            guard levels[at].next < levels[at].ids.count else {
                // The end of a stack: what follows its parent goes on below it.
                let bottom = levels.removeLast().bottom
                guard at > 0 else { return bottom }
                levels[at - 1].bottom = bottom
                levels[at - 1].y = bottom + gap
                continue
            }
            let k = levels[at].ids[levels[at].next]
            levels[at].next += 1
            let (x, y, depth) = (levels[at].x, levels[at].y, levels[at].depth)
            let s = size(k)
            let cx = side == .left ? x - s.width / 2 : x + s.width / 2
            l.frames[k] = NodeFrame(center: CGPoint(x: cx, y: y + s.height / 2), size: s, side: side, depth: depth)
            let bottom = y + s.height
            levels[at].bottom = bottom
            levels[at].y = bottom + gap
            if nodes[k]?.folded == true { l.families[k] = "indent" }
            let under = kids(k)
            if !under.isEmpty {
                l.families[k] = "indent"
                let nx = side == .left ? x - Self.indent : x + Self.indent
                levels.append(Level(ids: under, x: nx, depth: depth + 1, y: bottom + gap, bottom: bottom + gap))
            }
        }
    }

    // MARK: Timeline

    /// How far past the root's centre a wrapped timeline's rows reach before the next event
    /// starts a new row: with the root, a row fits a document window at 100% (OPN-60).
    static let wrapWidth: CGFloat = 1000
    /// Room between the bottom of a wrapped timeline's row and the next row's events.
    static let rowGap: CGFloat = 36

    /// Events ride a horizontal axis from the root; details hang beneath each event. With
    /// `wrap`, an event that would end more than `wrap` past the root's centre starts a new
    /// row under the last, its first event in line with the first row's (`timeline.wrapped`:
    /// a rail drops from the root's centre to each row's axis).
    func timeline(_ top: NodeID, depth: Int, side: Side, wrap: CGFloat? = nil, into l: inout LocalLayout) {
        let root = l.frames[top]!.rect
        let dir: CGFloat = side == .left ? -1 : 1
        l.families[top] = wrap == nil ? "timeline" : "timelineWrap"
        let start = dir > 0 ? root.maxX + 36 : root.minX - 36
        let events = kids(top)
        let half = (events.map { size($0).height }.max() ?? 0) / 2
        var cursor = start
        var axis: CGFloat = 0
        // The bottom of the row so far: its events and the details under them.
        var bottom = max(root.maxY, half)
        for e in events {
            let s = size(e)
            if let wrap, cursor != start, dir * cursor + eventExtent(e) > wrap {
                axis = bottom + Self.rowGap + half
                cursor = start
                bottom = axis + half
            }
            let cx = cursor + dir * s.width / 2
            l.frames[e] = NodeFrame(center: CGPoint(x: cx, y: axis), size: s, side: side, depth: depth + 1)
            bottom = max(bottom, axis + s.height / 2)
            var extent = s.width
            if !kids(e).isEmpty {
                l.families[e] = "indent"
                let er = l.frames[e]!.rect
                let x = dir > 0 ? er.minX + 14 : er.maxX - 14
                bottom = max(bottom, stack(kids(e), x: x, top: er.maxY + 16, depth: depth + 2, side: side, into: &l))
                for d in subtree(e) where d != e {
                    if let f = l.frames[d] {
                        extent = max(extent, dir > 0 ? f.rect.maxX - er.minX : er.maxX - f.rect.minX)
                    }
                }
            }
            cursor += dir * (extent + 28)
        }
    }

    /// An event's width along a horizontal timeline: the event, or its details if they
    /// reach further (they stack 14 pt in from its near edge, indented a level at a time).
    func eventExtent(_ e: NodeID) -> CGFloat {
        var extent = size(e).width
        var waiting: [(id: NodeID, inset: CGFloat)] = [(e, 14)]
        while let (id, inset) = waiting.popLast() {
            for k in kids(id) {
                extent = max(extent, inset + size(k).width)
                waiting.append((k, inset + Self.indent))
            }
        }
        return extent
    }

    /// Vertical axis: events go down; details stack to the right of each event.
    func timelineVertical(_ top: NodeID, depth: Int, into l: inout LocalLayout) {
        let root = l.frames[top]!.rect
        l.families[top] = "timelineV"
        var y = root.maxY + 30
        for e in kids(top) {
            let s = size(e)
            l.frames[e] = NodeFrame(center: CGPoint(x: 0, y: y + s.height / 2), size: s, side: .down, depth: depth + 1)
            var bottom = y + s.height
            if !kids(e).isEmpty {
                l.families[e] = "indent"
                let er = l.frames[e]!.rect
                bottom = max(
                    bottom, stack(kids(e), x: er.maxX + 30, top: er.minY, depth: depth + 2, side: .right, into: &l))
                l.families[e] = "logic"
            }
            y = bottom + 24
        }
    }

    // MARK: Alternating timeline

    /// Room between an event and the stack of topics on its stem.
    static let stemGap: CGFloat = 18
    /// How far a stem's topics sit beside it.
    static let stemInset: CGFloat = 14
    /// Room between two branches on the same side of the axis.
    static let branchGap: CGFloat = 24

    /// Whether the `i`th event's branch rises above the axis (the first does).
    static func branchAbove(_ i: Int) -> Bool { i % 2 == 0 }

    /// Xmind's horizontal timeline (D248). Events ride the axis as in `timeline`; each
    /// event's branch leaves from a stem at its centre, above the axis and below it in
    /// turn, its topics stacked beside the stem (the first at the top) and growing away
    /// from the root as logic charts. Events are as close as the axis allows, and a stem
    /// waits until the last branch on its side has ended.
    func timelineAlternating(_ top: NodeID, depth: Int, side: Side, into l: inout LocalLayout) {
        let root = l.frames[top]!.rect
        let dir: CGFloat = side == .left ? -1 : 1
        let events = kids(top)
        l.families[top] = "timelineAlt"
        // Branches clear the tallest event, so none reaches into a neighbour on the axis.
        let half = (events.map { size($0).height }.max() ?? 0) / 2
        var cursor = dir > 0 ? root.maxX + 36 : root.minX - 36
        // Where the last branch above (true) and below (false) the axis ends.
        var reach: [Bool: CGFloat] = [:]
        for (i, e) in events.enumerated() {
            let s = size(e)
            var cx = cursor + dir * s.width / 2
            let above = Self.branchAbove(i)
            let column = branchColumn(e, depth: depth + 2, side: side)
            if !column.frames.isEmpty, let r = reach[above] {
                cx = dir > 0 ? max(cx, r + Self.branchGap) : min(cx, r - Self.branchGap)
            }
            l.frames[e] = NodeFrame(center: CGPoint(x: cx, y: 0), size: s, side: side, depth: depth + 1)
            cursor = cx + dir * (s.width / 2 + 28)
            guard !column.frames.isEmpty else { continue }
            l.families[e] = above ? "timelineUp" : "timelineDown"
            let y = above ? -half - Self.stemGap - column.bbox.height : half + Self.stemGap
            let placed = column.translated(by: CGPoint(x: cx + dir * Self.stemInset, y: y))
            l.frames.merge(placed.frames) { a, _ in a }
            l.families.merge(placed.families) { a, _ in a }
            let b = placed.bbox
            reach[above] = dir > 0 ? b.maxX : b.minX
        }
    }

    /// `id`'s children stacked as logic charts, the first at the top: their near edges
    /// at x = 0, the stack's top at y = 0, growing toward `side`.
    func branchColumn(_ id: NodeID, depth: Int, side: Side) -> LocalLayout {
        var l = LocalLayout()
        var y: CGFloat = 0
        for k in kids(id) {
            let chart = logicChart(k, depth: depth, side: side)
            let b = chart.bbox
            let w = size(k).width / 2
            let placed = chart.translated(by: CGPoint(x: side == .left ? -w : w, y: y - b.minY))
            l.frames.merge(placed.frames) { a, _ in a }
            l.families.merge(placed.families) { a, _ in a }
            y += b.height + Self.stackGap
        }
        return l
    }

    /// A logic chart of `id`'s subtree, `id` at the origin and its children's charts
    /// stacked beside it toward `side`, centred on it.
    func logicChart(_ id: NodeID, depth: Int, side: Side) -> LocalLayout {
        // From the deepest up: a topic's children have their charts when its own is made.
        var charts: [NodeID: LocalLayout] = [:]
        for (id, down) in levels(from: id).reversed() {
            let mine = kids(id).map { charts.removeValue(forKey: $0) ?? LocalLayout() }
            charts[id] = logicChart(id, over: mine, depth: depth + down, side: side)
        }
        return charts[id] ?? LocalLayout()
    }

    /// The logic chart of `id` over its children's, `charts`.
    func logicChart(_ id: NodeID, over charts: [LocalLayout], depth: Int, side: Side) -> LocalLayout {
        var l = LocalLayout()
        let s = size(id)
        l.frames[id] = NodeFrame(center: .zero, size: s, side: side, depth: depth)
        let ks = kids(id)
        guard !ks.isEmpty else { return l }
        l.families[id] = "logic"
        let dir: CGFloat = side == .left ? -1 : 1
        let gap = spacing.siblingGap(depth + 1)
        let total = charts.reduce(0) { $0 + $1.bbox.height } + gap * CGFloat(ks.count - 1)
        let edge = dir * (s.width / 2 + spacing.levelGap)
        var y = -total / 2
        for (k, chart) in zip(ks, charts) {
            let b = chart.bbox
            let placed = chart.translated(by: CGPoint(x: edge + dir * size(k).width / 2, y: y - b.minY))
            l.frames.merge(placed.frames) { a, _ in a }
            l.families.merge(placed.families) { a, _ in a }
            y += b.height + gap
        }
        return l
    }

    // MARK: Fishbone

    static let boneSlope: CGFloat = 0.5
    /// Room between a cause's block (the cause and the sub-causes under it) and the next
    /// cause, the bone's label or the spine.
    static let causeGap: CGFloat = 6
    /// How far in from its parent's end nearest the bone a sub-cause's small bone leaves
    /// the parent's rib (D268).
    static let ribInset: CGFloat = 10

    /// How far a topic's end nearest its bone sits from the bone at the height of its rib,
    /// 2 pt above its bottom: 6 pt at the top corner, where a bone leaning toward the topic
    /// as it rises comes closest (D269).
    static func boneOffset(_ height: CGFloat) -> CGFloat { 6 + boneSlope * max(0, height - 2) }

    /// The head is the top node; bones alternate above and below a spine; causes hang
    /// off each bone. `bodyLeft` grows the spine to the left of the head.
    func fishbone(_ top: NodeID, depth: Int, bodyLeft: Bool, into l: inout LocalLayout) {
        let head = l.frames[top]!.rect
        let side: Side = bodyLeft ? .left : .right
        // `lean` is +1 when bones lean right toward a head on the right.
        let lean: CGFloat = bodyLeft ? 1 : -1
        let slope = Self.boneSlope
        l.families[top] = "fishbone"
        l.frames[top]?.side = side
        let bones = kids(top)
        var cursor = bodyLeft ? head.minX - 40 : head.maxX + 40
        var j = 0
        while j < bones.count {
            let pair = Array(bones[j..<min(j + 2, bones.count)])
            var reach: CGFloat = 0
            var placed: [(NodeID, Bone, Bool)] = []
            for (k, b) in pair.enumerated() {
                let topBone = k == 0
                let bone = self.bone(b, topBone: topBone, depth: depth, side: side)
                placed.append((b, bone, topBone))
                let maxCause = kids(b).map { size($0).width }.max() ?? 0
                reach = max(reach, bone.length * slope + max(size(b).width / 2, maxCause + 20))
            }
            // The spine point for this pair sits at `cursor`.
            for (b, bone, topBone) in placed {
                let s = size(b)
                let L = bone.length
                let cx = cursor - lean * L * slope
                let cy = topBone ? -(L + s.height / 2) : L + s.height / 2
                l.frames[b] = NodeFrame(center: CGPoint(x: cx, y: cy), size: s, side: side, depth: depth + 1)
                if !bone.causes.isEmpty { l.families[b] = "fishboneCause" }
                // `u` runs along the bone from its label end toward the spine.
                func boneX(_ u: CGFloat) -> CGFloat { cx + lean * u * slope }
                for (c, u, subs) in bone.causes {
                    let cs = size(c)
                    // The cause's rib, 2 pt above its bottom, meets the bone at `y`.
                    let y = topBone ? u - L : L - u
                    let end = boneX(u) - lean * Self.boneOffset(cs.height)
                    l.frames[c] = NodeFrame(
                        center: CGPoint(x: end - lean * cs.width / 2, y: y - cs.height / 2 + 2), size: cs,
                        side: side, depth: depth + 2)
                    guard let subs else { continue }
                    // Its sub-causes hang off a small bone that leaves the rib under the cause.
                    l.families[c] = "fishboneSub"
                    let moved = subs.translated(by: CGPoint(x: end - lean * Self.ribInset, y: y))
                    l.frames.merge(moved.frames) { a, _ in a }
                    l.families.merge(moved.families) { a, _ in a }
                }
            }
            // Clear whatever reaches furthest from the spine, sub-causes included.
            for (b, _, _) in placed {
                for d in subtree(b) {
                    guard let r = l.frames[d]?.rect else { continue }
                    reach = max(reach, bodyLeft ? cursor - r.minX : r.maxX - cursor)
                }
            }
            cursor -= lean * (reach + 24)
            j += 2
        }
    }

    /// A bone's length and where its causes' ribs meet it (from the label end toward the
    /// spine), with each cause's sub-causes laid out from the point where their small bone
    /// leaves the cause's rib, at the origin.
    struct Bone {
        var length: CGFloat
        var causes: [(NodeID, CGFloat, LocalLayout?)]
    }

    /// Causes keep the even spacing of a bone sized to their count, and move apart only
    /// where a cause and the sub-causes under it would come within `causeGap` of the next
    /// cause, the label or the spine; the bone grows by as much.
    func bone(_ b: NodeID, topBone: Bool, depth: Int, side: Side) -> Bone {
        let causes = kids(b)
        let even = max(64, 40 + CGFloat(causes.count) * 30)
        let step = even / CGFloat(causes.count + 1)
        let gap = Self.causeGap
        // Small bones run parallel to the bone: toward the head going down an upper bone,
        // away from it going down a lower one.
        let lean: CGFloat = side == .left ? 1 : -1
        let drift = (topBone ? lean : -lean) * Self.boneSlope
        var out: [(NodeID, CGFloat, LocalLayout?)] = []
        var shift: CGFloat = 0
        var end: CGFloat = 0
        for (i, c) in causes.enumerated() {
            var subs: LocalLayout?
            // The rib runs 2 pt above the cause's bottom; sub-causes hang below it.
            var below: CGFloat = 2
            if !kids(c).isEmpty {
                var sl = LocalLayout()
                below = max(below, ribs(c, drift: drift, depth: depth + 3, side: side, into: &sl))
                subs = sl
            }
            let above = size(c).height - 2
            let (before, after) = topBone ? (above, below) : (below, above)
            let u = max(CGFloat(i + 1) * step + shift, end + gap + before)
            shift = u - CGFloat(i + 1) * step
            end = u + after
            out.append((c, u, subs))
        }
        return Bone(length: max(even + shift, end + gap), causes: out)
    }

    /// `parent`'s sub-causes (D268), each on its own rib: a line under it from its far end
    /// to a small bone that leaves `parent`'s rib at the origin and runs down parallel to
    /// the main bone, `drift` across per point down. They stack downward 6 pt apart, and
    /// one with sub-causes of its own hangs them from its rib the same way. Returns the
    /// bottom of the lowest.
    func ribs(_ parent: NodeID, drift: CGFloat, depth: Int, side: Side, into l: inout LocalLayout) -> CGFloat {
        // From the deepest up: what hangs from a sub-cause is laid out when its parent's are.
        var hung: [NodeID: Ribs] = [:]
        for (id, down) in levels(from: parent).reversed() where !kids(id).isEmpty {
            var sl = LocalLayout()
            let bottom = ribs(id, over: &hung, drift: drift, depth: depth + down, side: side, into: &sl)
            hung[id] = Ribs(layout: sl, bottom: bottom)
        }
        guard let all = hung[parent] else { return 0 }
        l.frames.merge(all.layout.frames) { _, b in b }
        l.families.merge(all.layout.families) { _, b in b }
        return all.bottom
    }

    /// The sub-causes under one topic, from the point where their small bone leaves its rib, and
    /// the bottom of the lowest.
    struct Ribs {
        var layout: LocalLayout
        var bottom: CGFloat
    }

    /// `parent`'s own sub-causes, over what hangs from each of them (`hung`).
    func ribs(
        _ parent: NodeID, over hung: inout [NodeID: Ribs], drift: CGFloat, depth: Int, side: Side,
        into l: inout LocalLayout
    ) -> CGFloat {
        let lean: CGFloat = side == .left ? 1 : -1
        // The parent's rib is 2 pt above its bottom: the first sub-cause starts 6 pt below that.
        var top: CGFloat = 2 + Self.causeGap
        var bottom: CGFloat = 0
        for k in kids(parent) {
            let s = size(k)
            let rib = top + s.height - 2
            let end = drift * rib - lean * Self.boneOffset(s.height)
            l.frames[k] = NodeFrame(
                center: CGPoint(x: end - lean * s.width / 2, y: top + s.height / 2), size: s, side: side, depth: depth)
            bottom = top + s.height
            if let under = hung.removeValue(forKey: k) {
                l.families[k] = "fishboneSub"
                let moved = under.layout.translated(by: CGPoint(x: end - lean * Self.ribInset, y: rib))
                l.frames.merge(moved.frames) { a, _ in a }
                l.families.merge(moved.families) { a, _ in a }
                bottom = max(bottom, rib + under.bottom)
            }
            top = bottom + Self.causeGap
        }
        return bottom
    }

    // MARK: Matrix

    /// A grid of cells under a header bar; each first-level topic titles a cell and its
    /// children stack inside.
    func matrix(_ top: NodeID, depth: Int, into l: inout LocalLayout) {
        let cells = kids(top)
        l.families[top] = "none"
        guard !cells.isEmpty else { return }
        let n = cells.count
        let cols = n <= 4 ? min(n, 2) : Int(ceil(sqrt(Double(n))))
        let pad: CGFloat = 16
        let gap: CGFloat = 12
        // Lay out each cell's content locally (title at its own centre).
        var contents: [NodeID: LocalLayout] = [:]
        var cellW: CGFloat = 180
        var rowH = [CGFloat](repeating: 120, count: (n + cols - 1) / cols)
        for (i, c) in cells.enumerated() {
            var cl = LocalLayout()
            let s = size(c)
            cl.frames[c] = NodeFrame(center: .zero, size: s, side: .right, depth: depth + 1)
            cl.families[c] = "none"
            let r = cl.frames[c]!.rect
            stack(kids(c), x: r.minX, top: r.maxY + 10, depth: depth + 2, side: .right, gap: 8, into: &cl)
            cl.families[c] = "none"
            let b = cl.bbox
            contents[c] = cl
            cellW = max(cellW, b.width + 2 * pad)
            rowH[i / cols] = max(rowH[i / cols], b.height + 2 * pad)
        }
        let width = CGFloat(cols) * cellW + CGFloat(cols - 1) * gap
        // The header bar spans the grid.
        var header = l.frames[top]!
        header.size.width = max(header.size.width, width)
        l.frames[top] = header
        let left = -width / 2
        var y = header.rect.maxY + 14
        for row in 0..<rowH.count {
            for col in 0..<cols {
                let i = row * cols + col
                guard i < n, let cl = contents[cells[i]] else { continue }
                let c = cells[i]
                let b = cl.bbox
                let cellRect = CGRect(x: left + CGFloat(col) * (cellW + gap), y: y, width: cellW, height: rowH[row])
                // Title at the cell's top-left.
                let d = CGPoint(x: cellRect.minX + pad - b.minX, y: cellRect.minY + pad - b.minY)
                let placed = cl.translated(by: d)
                l.frames.merge(placed.frames) { a, _ in a }
                l.families.merge(placed.families) { a, _ in a }
                let center = placed.frames[c]!.center
                l.cells[c] = LayoutCell(kind: .matrixCell, rect: cellRect.offsetBy(dx: -center.x, dy: -center.y))
            }
            y += rowH[row] + gap
        }
    }

    // MARK: Tree table

    /// Rows of nested cells: depth 1 in the first column, each deeper level in the next;
    /// a parent's cell spans its children's rows. The top node is a header bar.
    func treeTable(_ top: NodeID, depth: Int, into l: inout LocalLayout) {
        l.families[top] = "none"
        let rows = kids(top)
        guard !rows.isEmpty else { return }
        let pad: CGFloat = 16
        var colW: [CGFloat] = []
        // Every topic under the top one, a parent before its children.
        let topics = levels(from: top).dropFirst()
        for (id, down) in topics {
            let d = down - 1
            if colW.count <= d { colW.append(0) }
            colW[d] = max(colW[d], size(id).width + 2 * pad, d == 0 ? 130 : 160)
        }
        let width = colW.reduce(0, +)
        var header = l.frames[top]!
        header.size.width = max(header.size.width, width)
        l.frames[top] = header
        let left = -width / 2
        var colLeft: [CGFloat] = []
        var x = left
        for w in colW {
            colLeft.append(x)
            x += w
        }
        var extents: [NodeID: CGFloat] = [:]
        for (id, _) in topics.reversed() {
            let ks = kids(id)
            let own = max(44, size(id).height + 18)
            extents[id] = ks.isEmpty ? own : max(own, ks.reduce(0) { $0 + (extents[$1] ?? 0) })
        }
        var waiting: [(id: NodeID, column: Int, top: CGFloat)] = []
        var y = header.rect.maxY + 6
        for r in rows {
            waiting.append((r, 0, y))
            y += extents[r] ?? 0
        }
        while let (id, d, y0) = waiting.popLast() {
            let s = size(id)
            let e = extents[id] ?? 0
            let center = CGPoint(x: colLeft[d] + pad + s.width / 2, y: y0 + e / 2)
            l.frames[id] = NodeFrame(center: center, size: s, side: .right, depth: depth + 1 + d)
            l.families[id] = "none"
            let ks = kids(id)
            let cellWidth = ks.isEmpty ? width - (colLeft[d] - left) : colW[d]
            let rect = CGRect(x: colLeft[d], y: y0, width: cellWidth, height: e)
            l.cells[id] = LayoutCell(
                kind: d == 0 ? .tableRow : .tableCell, rect: rect.offsetBy(dx: -center.x, dy: -center.y))
            var y = y0
            for k in ks {
                waiting.append((k, d + 1, y))
                y += extents[k] ?? 0
            }
        }
    }

    /// `id` and everything under it, a parent before its children, with how far down each is.
    func levels(from id: NodeID) -> [(id: NodeID, down: Int)] {
        var out = [(id: id, down: 0)]
        var i = 0
        while i < out.count {
            let down = out[i].down + 1
            for k in kids(out[i].id) { out.append((k, down)) }
            i += 1
        }
        return out
    }

    func subtree(_ id: NodeID) -> [NodeID] {
        var out = [id]
        var i = 0
        while i < out.count {
            out.append(contentsOf: kids(out[i]))
            i += 1
        }
        return out
    }
}
