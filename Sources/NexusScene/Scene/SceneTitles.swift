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
/// (`labels`). Nothing here is stored: it follows from the scene.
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

extension Scene {
    /// The strip a title can be in, along the top of its box, and what is drawn over it.
    private struct Strip {
        var id: String
        var rect: CGRect
        var over: [(rect: CGRect, isLine: Bool)]
        var labels: [BoundaryTitle.Label] = []
    }

    /// The place of every boundary's title that has one, by the boundary's id.
    public func boundaryTitles() -> [String: BoundaryTitle] {
        var out: [String: BoundaryTitle] = [:]
        var strips: [Strip] = []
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
            let inner = boundaries.filter { $0.level < b.level && $0.rect.intersects(strip) }
            strips.append(Strip(id: b.boundary.id, rect: strip, over: inner.map { ($0.rect, true) }))
        }
        guard !strips.isEmpty else { return out }
        // From the highest down: what a piece of a line can touch is then a short run of them.
        strips.sort { ($0.rect.minY, $0.rect.minX, $0.id) < ($1.rect.minY, $1.rect.minX, $1.id) }
        let edges = Edges(strips.map(\.rect))
        let frames = Edges(topicFrames)
        for r in relationships {
            guard let a = rect(of: r.relationship.from), let b = rect(of: r.relationship.to) else { continue }
            if isNear(r, a, b, edges) {
                addWhatCovers(&strips, r, a, b, r.route == nil ? frames.touching(reach(of: r, a, b)) : [])
            }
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

    /// The box nothing of a line without a route is drawn outside, and no topic outside changes how it is
    /// drawn: a curve bows out by at most 170, and its label moves off topics by at most 54 more.
    private func reach(of r: SceneRelationship, _ a: CGRect, _ b: CGRect) -> CGRect {
        a.union(b).insetBy(dx: -250 - Self.mostLabelWidth(r) / 2, dy: -250)
    }

    /// No letter of a label's font is wider than its size, and measuring is what takes time.
    private static func mostLabelWidth(_ r: SceneRelationship) -> CGFloat {
        r.relationship.label.isEmpty ? 0 : 14 * CGFloat(r.relationship.label.utf16.count) + 18 + flagWidth
    }

    /// Whether `r` may draw something over one of the strips. Most lines on a large canvas are nowhere
    /// near one, and finding out how each is drawn takes far longer than this.
    private func isNear(_ r: SceneRelationship, _ a: CGRect, _ b: CGRect, _ strips: Edges) -> Bool {
        guard let route = r.route else {
            let box = reach(of: r, a, b)
            return strips.touch(Double(box.minX), Double(box.minY), Double(box.maxX), Double(box.maxY))
        }
        // A cap and half a line reach no further from the line than this.
        let past = 12 + 4 * r.relationship.width
        if let label = route.label {
            let (x, y) = (Double(label.x), Double(label.y))
            let w = Double(Self.mostLabelWidth(r))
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
                    (x0 < x1 ? x0 : x1) - past, (y0 < y1 ? y0 : y1) - past, (x0 < x1 ? x1 : x0) + past,
                    (y0 < y1 ? y1 : y0) + past)
                {
                    return true
                }
                i += 1
            }
            return false
        }
    }

    /// Adds what `r`, from `a` to `b`, draws over any of `strips`: its line, its caps and its label's
    /// chip. `frames` are the topics near enough to matter to it.
    private func addWhatCovers(
        _ strips: inout [Strip], _ r: SceneRelationship, _ a: CGRect, _ b: CGRect, _ frames: [CGRect]
    ) {
        let g = geometry(of: r, from: a, to: b, frames: frames)
        let width = CGFloat(r.relationship.width)
        let near = width / 2 + 2
        // The line's own box, with its caps and wherever its label may be, before any of it is measured.
        let path = g.path.boundingBoxOfPath
        let label = Self.mostLabelWidth(r) / 2
        let reach = path.insetBy(dx: -70 - 4 * width - label, dy: -70 - 4 * width)
        let nearby = strips.indices.filter { strips[$0].rect.intersects(reach) }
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
        if !r.relationship.label.isEmpty {
            var chip = labelRect(of: r, g, size: Self.labelSize(r.relationship), frames: frames)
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
        func covered(_ x: CGFloat) -> CGFloat {
            labels.reduce(0) { $0 + max(0, min($1.maxX, x + width) - max($1.minX, x)) }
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
    private let boxes: [CGRect]
    private let count: Int
    private let tops, bottoms, lefts, rights: UnsafeMutablePointer<Double>

    init(_ boxes: [CGRect]) {
        self.boxes = boxes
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

    /// The boxes that touch `box`.
    func touching(_ box: CGRect) -> [CGRect] {
        let (tops, bottoms, lefts, rights) = (tops, bottoms, lefts, rights)
        let (x0, y0, x1, y1) = (Double(box.minX), Double(box.minY), Double(box.maxX), Double(box.maxY))
        var out: [CGRect] = []
        var i = 0
        while i < count {
            if tops[i] < y1 && bottoms[i] > y0 && lefts[i] < x1 && rights[i] > x0 { out.append(boxes[i]) }
            i += 1
        }
        return out
    }

    /// Whether a box, given by its sides, touches one of these, which are all as high and in order from
    /// the highest down.
    func touch(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Bool {
        let (tops, bottoms, lefts, rights) = (tops, bottoms, lefts, rights)
        var low = 0
        var high = count
        while low < high {
            let m = (low + high) / 2
            if bottoms[m] > y0 { high = m } else { low = m + 1 }
        }
        while low < count && tops[low] < y1 {
            if lefts[low] < x1 && rights[low] > x0 { return true }
            low += 1
        }
        return false
    }
}
