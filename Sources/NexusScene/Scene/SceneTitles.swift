import CoreGraphics
import NexusCore
import NexusLayout
import NexusTheme

/// Where boundaries' titles are drawn on a diagram laid out in ranks, clear of what is drawn over them
/// (OPN-416, D913).
///
/// A title starts at the top left of its box. Where a line, its cap or label, or a boundary inside
/// would be drawn over it there, it slides along the top to the nearest place where nothing is. Where
/// there is none it is drawn over the lines, with the canvas's colour behind it, as a label's chip is:
/// off labels and caps if it can be, else off labels. A label it can't stay off shows through it, whole
/// (`labels`). No document stores any of it: it follows from the scene, and is worked out once for each.
public struct BoundaryTitle: Equatable, Sendable {
    /// What the title's text covers.
    public var rect: CGRect
    /// It is drawn over lines, on a backing (`backing`) in the canvas's colour.
    public var isBacked = false
    /// The labels it can't stay off, when backed: they are drawn over it.
    public var labels: [Label] = []

    /// A line's label, by the chip it is drawn on.
    public struct Label: Equatable, Sendable {
        public var rect: CGRect
        public var cornerRadius: CGFloat
    }

    public var backing: CGRect { rect.insetBy(dx: -4, dy: 0) }
    package static let cornerRadius: CGFloat = 3
}

/// Where a scene's titles are, once something has asked. Every copy of a scene shares it, so drawing one
/// again (a selection, a drag's frames, a zoom, an export) finds them placed. Building a scene starts a new
/// one: that is what a change to the layout, a label or a title does.
package final class TitleStore {
    private var titles: [String: BoundaryTitle]?
    /// How often they have been worked out: once at most.
    package private(set) var placings = 0

    fileprivate func titles(placing: () -> [String: BoundaryTitle]) -> [String: BoundaryTitle] {
        if let titles { return titles }
        placings += 1
        let placed = placing()
        titles = placed
        return placed
    }
}

extension Scene {
    /// The place of every boundary's title that has one, by the boundary's id.
    public func boundaryTitles() -> [String: BoundaryTitle] { titleStore.titles(placing: placeTitles) }

    /// Forgets where the titles are: a scene changed after it was built must say so.
    package mutating func placeTitlesAgain() { titleStore = TitleStore() }

    /// The strip a title can be in, along the top of its box, and what is drawn over it.
    private struct Strip {
        var id: String
        var rect: CGRect
        var over: [(rect: CGRect, isLine: Bool)]
        var labels: [BoundaryTitle.Label] = []
    }

    private func placeTitles() -> [String: BoundaryTitle] {
        var out: [String: BoundaryTitle] = [:]
        var strips: [Strip] = []
        let boxes = Edges(boundaries.map(\.rect))
        for b in boundaries {
            let (text, technical) = b.title
            if text.isEmpty { continue }
            let room = max(10, b.rect.width - 24)
            var rect = CGRect(x: b.rect.minX + 12, y: b.rect.minY + 6, width: room, height: 16)
            let width = TextEngines.current.lineWidth(
                text, font: SceneBoundary.titleFont(technical: technical), kern: technical ? 1.2 : 0)
            rect.size.width = min(ceil(width), room)
            out[b.boundary.id] = BoundaryTitle(rect: rect)
            guard slidesTitles else { continue }
            // Boundaries inside are drawn after the ones round them.
            let strip = CGRect(x: rect.minX, y: rect.minY, width: room, height: rect.height)
            let inner = boxes.touching(strip).map { boundaries[$0] }.filter { $0.level < b.level }
            strips.append(Strip(id: b.boundary.id, rect: strip, over: inner.map { ($0.rect, true) }))
        }
        guard !strips.isEmpty else { return out }
        // From the highest down: what a piece of a line can touch is then a short run of them.
        strips.sort { ($0.rect.minY, $0.rect.minX, $0.id) < ($1.rect.minY, $1.rect.minX, $1.id) }
        let edges = Edges(strips.map(\.rect))
        var topics: TopicIndex?
        for r in relationships {
            guard let a = rect(of: r.relationship.from), let b = rect(of: r.relationship.to) else { continue }
            if isNear(r, a, b, edges) { addWhatCovers(&strips, edges, r, a, b, &topics) }
        }

        for s in strips where !(s.over.isEmpty && s.labels.isEmpty) {
            guard var title = out[s.id] else { continue }
            func place(among over: [CGRect], gap: CGFloat) -> CGFloat? {
                Self.clear(title.rect.minX, width: title.rect.width, in: s.rect, off: over, gap: gap)
            }
            // As far as a line glows when Present follows it.
            let labels = s.labels.map(\.rect)
            if let x = place(among: s.over.map(\.rect) + labels, gap: 6) {
                title.rect.origin.x = x
            } else {
                title.isBacked = true
                let caps = s.over.filter { !$0.isLine }.map(\.rect)
                // The backing reaches 4 past the title.
                title.rect.origin.x =
                    place(among: caps + labels, gap: 6) ?? place(among: labels, gap: 5)
                    ?? Self.leastCovered(title.rect.minX, width: title.rect.width, in: s.rect, by: labels)
                title.labels = s.labels.filter { $0.rect.intersects(title.backing) }
            }
            out[s.id] = title
        }
        return out
    }

    /// No letter of a label's font is wider than its size, and measuring is what takes time.
    private static func mostLabelWidth(_ r: SceneRelationship) -> CGFloat {
        r.relationship.label.isEmpty ? 0 : 14 * CGFloat(r.relationship.label.utf16.count) + 18 + flagWidth
    }

    /// How far a line without a route reaches past its own path: its caps, and its label, which moves off
    /// topics by at most 54.
    private static func room(_ r: SceneRelationship) -> (x: CGFloat, y: CGFloat) {
        let caps = 12 + 4 * CGFloat(r.relationship.width)
        if r.relationship.label.isEmpty { return (caps, caps) }
        return (max(caps, 56 + mostLabelWidth(r) / 2), max(caps, 56 + labelHeight / 2))
    }

    /// Whether `r` may draw something over one of the strips. Most lines on a large canvas are nowhere
    /// near one, and finding out how each is drawn takes far longer than this.
    private func isNear(_ r: SceneRelationship, _ a: CGRect, _ b: CGRect, _ strips: Edges) -> Bool {
        guard let route = r.route else {
            // A loop, or a line to the box round its own end: where it goes is quickly found out.
            if r.loopBox != nil || a.contains(b) || b.contains(a) { return true }
            let room = Self.room(r)
            if r.relationship.line == "straight" {
                return strips.touch(
                    from: CGPoint(x: a.midX, y: a.midY), to: CGPoint(x: b.midX, y: b.midY), within: room)
            }
            let t = Self.labelAt(r.relationship)
            let curve = RelationshipGeometry.reach(r.relationship, from: a, to: b, t: t)?.line
            return strips.touch((curve ?? a.union(b).insetBy(dx: -8, dy: -8)).insetBy(dx: -room.x, dy: -room.y))
        }
        // A cap and half a line reach no further from the line than this, and nor does a label the router
        // kept no place for: one being typed on a line that had none.
        var past = (x: 12 + 4 * r.relationship.width, y: 12 + 4 * r.relationship.width)
        if route.label == nil, !r.relationship.label.isEmpty {
            let room = Self.room(r)
            past = (Double(room.x), Double(room.y))
        }
        if let label = route.label {
            let (x, y) = (Double(label.x), Double(label.y))
            let w = Double(Self.mostLabelWidth(r)) / 2 + Double(Self.flagWidth)
            let h = Double(Self.labelHeight) / 2
            if strips.touch(x - w, y - h, x + w, y + h) { return true }
        }
        return route.points.withUnsafeBufferPointer { buffer in
            guard let p = buffer.baseAddress else { return false }
            let n = buffer.count
            var i = 1
            while i < n {
                let (x0, y0) = (p[i - 1].x.native, p[i - 1].y.native)
                let (x1, y1) = (p[i].x.native, p[i].y.native)
                if strips.touch(
                    (x0 < x1 ? x0 : x1) - past.x, (y0 < y1 ? y0 : y1) - past.y, (x0 < x1 ? x1 : x0) + past.x,
                    (y0 < y1 ? y1 : y0) + past.y)
                {
                    return true
                }
                i += 1
            }
            return false
        }
    }

    /// Adds what `r`, from `a` to `b`, draws over any of `strips`: its line, its caps and its label's
    /// chip.
    private func addWhatCovers(
        _ strips: inout [Strip], _ edges: Edges, _ r: SceneRelationship, _ a: CGRect, _ b: CGRect,
        _ topics: inout TopicIndex?
    ) {
        /// The topics that touch `box`: only they matter to a curve or a label in it.
        func beside(_ box: CGRect) -> [CGRect] {
            let index = topics ?? TopicIndex(topicFrames)
            topics = index
            return index.touching(box)
        }
        // Only a curve bows away from topics.
        let curve =
            r.route == nil && r.loopBox == nil
            ? RelationshipGeometry.reach(r.relationship, from: a, to: b, t: Self.labelAt(r.relationship))?.line : nil
        let g = geometry(of: r, from: a, to: b, frames: curve.map(beside) ?? [])
        let width = CGFloat(r.relationship.width)
        let near = width / 2 + 2
        // The line's own box, with its caps and wherever its label may be, before any of it is measured.
        let path = g.path.boundingBoxOfPath
        let room = Self.room(r)
        let nearby = edges.touching(path.insetBy(dx: -room.x, dy: -room.y))
        if nearby.isEmpty { return }
        var caps: [CGRect] = []
        for (kind, tip, angle) in [
            (r.relationship.ends.first ?? "none", g.start, g.startAngle),
            (r.relationship.ends.last ?? "none", g.end, g.endAngle),
        ] {
            if let cap = RelationshipGeometry.cap(kind, at: tip, angle: angle, width: width).0 {
                caps.append(cap.boundingBoxOfPath.insetBy(dx: -2, dy: -2))
            }
        }
        let at = g.label ?? g.point(at: Self.labelAt(r.relationship))
        // The router's place for a label is where it is drawn; any other may be moved off topics.
        let label = CGRect(origin: at, size: .zero).insetBy(
            dx: -room.x, dy: g.route == nil || g.label == nil ? -room.y : -Self.labelHeight / 2)
        if !r.relationship.label.isEmpty, nearby.contains(where: { strips[$0].rect.intersects(label) }) {
            let size = Self.labelSize(r.relationship)
            var chip = labelRect(of: r, g, size: size, frames: g.route == nil || g.label == nil ? beside(label) : [])
            if r.flagged { chip.size.width += Self.flagWidth }
            let radius: CGFloat = r.flagged ? 5 : r.relationship.labelStyle == "boxed" ? 4 : 11
            for i in nearby where chip.intersects(strips[i].rect) {
                strips[i].labels.append(BoundaryTitle.Label(rect: chip, cornerRadius: radius))
            }
        }
        let line = path.insetBy(dx: -near, dy: -near)
        for i in nearby {
            let strip = strips[i].rect
            for cap in caps where cap.intersects(strip) { strips[i].over.append((cap, false)) }
            guard line.intersects(strip) else { continue }
            for part in Self.parts(of: g.path, in: strip.insetBy(dx: -near, dy: -near)) {
                strips[i].over.append((part.insetBy(dx: -near, dy: 0), true))
            }
        }
    }

    /// The nearest place to `x` for something `width` wide in `strip`, `gap` clear of all of `over`.
    static func clear(
        _ x: CGFloat, width: CGFloat, in strip: CGRect, off over: [CGRect], gap: CGFloat
    ) -> CGFloat? {
        var at = x
        // It starts at the left, so the nearest is the first to the right that is clear.
        for r in over.sorted(by: { $0.minX < $1.minX }) where r.maxX + gap > at {
            if r.minX - gap >= at + width { break }
            at = r.maxX + gap
        }
        return at + width <= strip.maxX ? at : nil
    }

    /// Where the least of something `width` wide in `strip` is behind `labels`, when it can't stay off them:
    /// the first such place from the left, `x` being the furthest left.
    static func leastCovered(_ x: CGFloat, width: CGFloat, in strip: CGRect, by labels: [CGRect]) -> CGFloat {
        let last = max(x, strip.maxX - width)
        let sorted = labels.sorted { $0.minX < $1.minX }
        func covered(_ x: CGFloat) -> CGFloat {
            // What two labels cover counts once.
            var (sum, reached) = (CGFloat(0), x)
            for r in sorted {
                let (start, end) = (max(r.minX, reached), min(r.maxX, x + width))
                if end > start {
                    sum += end - start
                    reached = end
                }
            }
            return sum
        }
        // How much is covered changes evenly between places where an end meets a label's.
        let ends = labels.flatMap { [$0.minX - width, $0.maxX, $0.minX, $0.maxX - width] }
        var best = (x: x, covered: covered(x))
        for place in (ends + [last]).filter({ $0 > x && $0 <= last }).sorted() {
            let over = covered(place)
            if over < best.covered - 0.5 { best = (place, over) }
        }
        return best.x
    }

    /// What of `path` is in `rect`, as the box of each piece's part there.
    static func parts(of path: CGPath, in rect: CGRect) -> [CGRect] {
        var out: [CGRect] = []
        var at = CGPoint.zero
        func piece(_ b: CGPoint) {
            var (from, to) = (CGFloat(0), CGFloat(1))
            let (dx, dy) = (b.x - at.x, b.y - at.y)
            for (p, d, low, high) in [(at.x, dx, rect.minX, rect.maxX), (at.y, dy, rect.minY, rect.maxY)] {
                if d == 0 {
                    if p <= low || p >= high { to = -1 }
                } else {
                    from = max(from, min((low - p) / d, (high - p) / d))
                    to = min(to, max((low - p) / d, (high - p) / d))
                }
            }
            if from < to {
                let (x0, x1) = (at.x + dx * from, at.x + dx * to)
                let (y0, y1) = (at.y + dy * from, at.y + dy * to)
                out.append(CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0)))
            }
            at = b
        }
        path.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: at = q[0]
            case .addLineToPoint: piece(q[0])
            case .addQuadCurveToPoint, .addCurveToPoint:
                let isCubic = e.pointee.type == .addCurveToPoint
                let start = at
                let (one, end) = (q[0], isCubic ? q[2] : q[1])
                let other = isCubic ? q[1] : q[0]
                for i in 1...32 {
                    let t = CGFloat(i) / 32
                    let u = 1 - t
                    let (a, b, c, d) =
                        isCubic
                        ? (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t) : (u * u, 2 * u * t, CGFloat(0), t * t)
                    let x = a * start.x + b * one.x + c * other.x + d * end.x
                    let y = a * start.y + b * one.y + c * other.y + d * end.y
                    piece(CGPoint(x: x, y: y))
                }
            default: break
            }
        }
        return out
    }
}

/// The sides of boxes, read through pointers: a large canvas asks about each piece of each line, and an
/// unoptimised build calls a function for every step of an array.
private final class Edges {
    private let count: Int
    private let tops, bottoms, lefts, rights: UnsafeMutablePointer<Double>

    init(_ boxes: [CGRect]) {
        count = boxes.count
        tops = .allocate(capacity: count)
        bottoms = .allocate(capacity: count)
        lefts = .allocate(capacity: count)
        rights = .allocate(capacity: count)
        for (i, r) in boxes.enumerated() {
            tops[i] = Double(r.minY)
            bottoms[i] = Double(r.maxY)
            lefts[i] = Double(r.minX)
            rights[i] = Double(r.maxX)
        }
    }

    deinit { for p in [tops, bottoms, lefts, rights] { p.deallocate() } }

    /// The boxes that touch `box`, by their place in the list.
    func touching(_ box: CGRect) -> [Int] {
        let (tops, bottoms, lefts, rights) = (tops, bottoms, lefts, rights)
        let (x0, y0, x1, y1) = (Double(box.minX), Double(box.minY), Double(box.maxX), Double(box.maxY))
        var out: [Int] = []
        var i = 0
        while i < count {
            if tops[i] < y1 && bottoms[i] > y0 && lefts[i] < x1 && rights[i] > x0 { out.append(i) }
            i += 1
        }
        return out
    }

    // What follows is for strips, which are all as high and in order from the highest down.

    /// The first strip that reaches below `y`.
    private func first(below y: Double) -> Int {
        let bottoms = bottoms
        var low = 0
        var high = count
        while low < high {
            let m = (low + high) / 2
            if bottoms[m] > y { high = m } else { low = m + 1 }
        }
        return low
    }

    func touch(_ box: CGRect) -> Bool {
        touch(Double(box.minX), Double(box.minY), Double(box.maxX), Double(box.maxY))
    }

    /// Whether a box, given by its sides, touches a strip.
    func touch(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool {
        let (tops, lefts, rights) = (tops, lefts, rights)
        var i = first(below: y0)
        while i < count && tops[i] < y1 {
            if lefts[i] < x1 && rights[i] > x0 { return true }
            i += 1
        }
        return false
    }

    /// Whether a straight line comes within `room` of a strip, across and down.
    func touch(from a: CGPoint, to b: CGPoint, within room: (x: CGFloat, y: CGFloat)) -> Bool {
        let (tops, bottoms, lefts, rights) = (tops, bottoms, lefts, rights)
        let isDown = a.y <= b.y
        let (x0, y0) = (Double(isDown ? a.x : b.x), Double(isDown ? a.y : b.y))
        let (x1, y1) = (Double(isDown ? b.x : a.x), Double(isDown ? b.y : a.y))
        let (dx, dy) = (Double(room.x), Double(room.y))
        let slope = y1 > y0 ? (x1 - x0) / (y1 - y0) : 0
        var i = first(below: y0 - dy)
        while i < count && tops[i] < y1 + dy {
            // Where the line is while it is as high as the strip, `room` added.
            let from = tops[i] - dy > y0 ? tops[i] - dy : y0
            let to = bottoms[i] + dy < y1 ? bottoms[i] + dy : y1
            var (p, q) = y1 > y0 ? (x0 + (from - y0) * slope, x0 + (to - y0) * slope) : (x0, x1)
            if p > q { swap(&p, &q) }
            if p - dx < rights[i] && q + dx > lefts[i] { return true }
            i += 1
        }
        return false
    }
}

/// The topics' boxes by where they are, so that what is beside a line or a label is found without going
/// through every topic for each.
private final class TopicIndex {
    private let boxes: [CGRect]
    private var cells: [[Int32]]
    private let columns, rows: Int
    private let origin: CGPoint
    private let step: CGSize
    /// The widest and highest topic: each is kept by its top left corner alone.
    private let most: CGSize

    init(_ boxes: [CGRect]) {
        self.boxes = boxes
        var (x0, y0, x1, y1) = (CGFloat.infinity, CGFloat.infinity, -CGFloat.infinity, -CGFloat.infinity)
        var (w, h) = (CGFloat(0), CGFloat(0))
        for b in boxes {
            (x0, y0, x1, y1) = (min(x0, b.minX), min(y0, b.minY), max(x1, b.minX), max(y1, b.minY))
            (w, h) = (max(w, b.width), max(h, b.height))
        }
        most = CGSize(width: w, height: h)
        origin = boxes.isEmpty ? .zero : CGPoint(x: x0, y: y0)
        // About one topic to a cell, however they are spread.
        let side = max(1, min(256, Int(Double(boxes.count).squareRoot())))
        columns = side
        rows = side
        step = CGSize(width: max(1, (x1 - x0) / CGFloat(side)), height: max(1, (y1 - y0) / CGFloat(side)))
        cells = Array(repeating: [], count: side * side)
        for (i, b) in boxes.enumerated() {
            cells[row(b.minY) * columns + column(b.minX)].append(Int32(i))
        }
    }

    private func column(_ x: CGFloat) -> Int { Self.cell(x - origin.x, step.width, columns) }
    private func row(_ y: CGFloat) -> Int { Self.cell(y - origin.y, step.height, rows) }
    private static func cell(_ d: CGFloat, _ step: CGFloat, _ count: Int) -> Int {
        Int(max(0, min(CGFloat(count - 1), d / step)))
    }

    func touching(_ box: CGRect) -> [CGRect] {
        var out: [CGRect] = []
        let (left, right) = (column(box.minX - most.width), column(box.maxX))
        for y in row(box.minY - most.height)...row(box.maxY) {
            for x in left...right {
                for i in cells[y * columns + x] where boxes[Int(i)].intersects(box) { out.append(boxes[Int(i)]) }
            }
        }
        return out
    }
}
