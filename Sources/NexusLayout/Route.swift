import CoreGraphics
import NexusCore

/// A right-angled line between two nodes, from the source's edge to the target's.
///
/// `RankRouter` makes them. They are values of the scene and never stored in a document: the
/// same canvas gives the same routes (D777).
public struct Route: Sendable, Equatable {
    public enum Side: Sendable { case left, right, top, bottom }

    /// From the source's edge, through each corner, to the target's edge.
    public var points: [CGPoint]
    /// The side of the source the line leaves from, and of the target it arrives at.
    public var startSide: Side
    public var endSide: Side
    /// The label's centre, when the router placed one.
    public var label: CGPoint?
    /// The label is in a gap that would have to be wider than it may be to keep its labels apart
    /// (D781), so it may cover another.
    public var labelIsCrowded = false
    /// How much farther than its ends the line runs to meet a shape narrower than its box there
    /// (a diamond away from its corner). The scene sets them; the route itself ends on the box.
    public var startInset: CGFloat = 0
    public var endInset: CGFloat = 0

    public init(points: [CGPoint], startSide: Side, endSide: Side, label: CGPoint? = nil) {
        self.points = points
        self.startSide = startSide
        self.endSide = endSide
        self.label = label
    }

    /// The smallest box holding the line; `.null` when it has no points.
    public var bounds: CGRect {
        guard let first = points.first else { return .null }
        var (minX, minY, maxX, maxY) = (first.x, first.y, first.x, first.y)
        for p in points {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The point a fraction of the way along, by length, and whether the line runs across
    /// there rather than up or down.
    public func point(at t: CGFloat) -> (point: CGPoint, horizontal: Bool) {
        guard let first = points.first else { return (.zero, true) }
        guard points.count > 1 else { return (first, true) }
        var total: CGFloat = 0
        for (a, b) in zip(points, points.dropFirst()) { total += Self.length(a, b) }
        var left = total * min(max(t, 0), 1)
        for (i, (a, b)) in zip(points, points.dropFirst()).enumerated() {
            let part = Self.length(a, b)
            if left <= part || i == points.count - 2 {
                let f = part > 0 ? min(left / part, 1) : 0
                return (CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f), Self.isHorizontal(a, b))
            }
            left -= part
        }
        return (first, true)
    }

    /// The route after its ends moved, still right-angled: each end takes its neighbouring
    /// corner with it. Nothing is rerouted, so the line may pass over a node until the next
    /// layout.
    public func moved(start: CGVector, end: CGVector) -> Route {
        guard start != .zero || end != .zero, points.count > 1 else { return self }
        var out = self
        var p = points
        let last = p.count - 1
        let startsAcross = Self.isHorizontal(p[0], p[1])
        let endsAcross = Self.isHorizontal(p[last - 1], p[last])
        p[0] = CGPoint(x: p[0].x + start.dx, y: p[0].y + start.dy)
        p[last] = CGPoint(x: p[last].x + end.dx, y: p[last].y + end.dy)
        if last == 1 {
            // One segment: its ends may no longer face each other, so it turns halfway.
            let (a, b) = (p[0], p[1])
            if startsAcross && a.y != b.y {
                let x = (a.x + b.x) / 2
                p = [a, CGPoint(x: x, y: a.y), CGPoint(x: x, y: b.y), b]
            } else if !startsAcross && a.x != b.x {
                let y = (a.y + b.y) / 2
                p = [a, CGPoint(x: a.x, y: y), CGPoint(x: b.x, y: y), b]
            }
        } else {
            if startsAcross { p[1].y = p[0].y } else { p[1].x = p[0].x }
            if endsAcross { p[last - 1].y = p[last].y } else { p[last - 1].x = p[last].x }
        }
        out.points = p
        // The label stays on its line, as far along its segment and as far off it as it was.
        if let label {
            let (i, f) = place(of: label)
            func at(_ p: [CGPoint]) -> CGPoint {
                CGPoint(x: p[i].x + (p[i + 1].x - p[i].x) * f, y: p[i].y + (p[i + 1].y - p[i].y) * f)
            }
            let was = at(points)
            let now = p.count == points.count ? at(p) : out.point(at: f).point
            out.label = CGPoint(x: now.x + label.x - was.x, y: now.y + label.y - was.y)
        }
        return out
    }

    /// The segment nearest `q`, and how far along it `q` is.
    func place(of q: CGPoint) -> (segment: Int, fraction: CGFloat) {
        var best = (segment: 0, fraction: CGFloat(0.5))
        var nearest = CGFloat.infinity
        for i in 0..<max(points.count - 1, 0) {
            let (a, b) = (points[i], points[i + 1])
            let x = min(max(q.x, min(a.x, b.x)), max(a.x, b.x))
            let y = min(max(q.y, min(a.y, b.y)), max(a.y, b.y))
            let d = abs(q.x - x) + abs(q.y - y)
            if d < nearest {
                nearest = d
                let length = Self.length(a, b)
                best = (i, length > 0 ? (abs(x - a.x) + abs(y - a.y)) / length : 0)
            }
        }
        return best
    }

    static func isHorizontal(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.y - b.y) <= abs(a.x - b.x) }
    /// A right-angled segment's length.
    static func length(_ a: CGPoint, _ b: CGPoint) -> CGFloat { abs(b.x - a.x) + abs(b.y - a.y) }
}

/// What the routing exit gate forbids, measured on finished routes. Tests use it; the app
/// doesn't.
public enum RouteAudit {
    public struct Report: Sendable, Equatable {
        /// "link → node": a line running through a node's inside.
        public var throughNodes: [String] = []
        /// "link + link": two lines on top of each other for more than half a point.
        public var shared: [String] = []
        public var labelsOnNodes: [String] = []
        public var labelsOnLabels: [String] = []
        public var labelsOnLines: [String] = []
        /// Lines crossing at a point: reported, not forbidden.
        public var crossings = 0

        public init() {}

        public var isClean: Bool {
            throughNodes.isEmpty && shared.isEmpty && labelsOnNodes.isEmpty && labelsOnLabels.isEmpty
                && labelsOnLines.isEmpty
        }
    }

    struct Segment {
        var link: Int
        var horizontal: Bool
        /// The coordinate it keeps, and its extent along the other.
        var at: CGFloat
        var lo: CGFloat
        var hi: CGFloat
        /// The first or last of its line.
        var isEnd: Bool
    }

    /// `ends` are each link's own nodes. Its first and last segments may enter those (a line
    /// runs on to a shape narrower than its box), its others may not.
    public static func check(
        routes: [(id: String, route: Route, label: CGRect?)], ends: [String: Set<NodeID>], nodes: [(NodeID, CGRect)]
    ) -> Report {
        var report = Report()
        var across: [Segment] = []
        var upright: [Segment] = []
        for (i, r) in routes.enumerated() {
            let p = r.route.points
            for k in 0..<max(p.count - 1, 0) {
                let (a, b) = (p[k], p[k + 1])
                let isEnd = k == 0 || k == p.count - 2
                if Route.isHorizontal(a, b) {
                    across.append(
                        Segment(link: i, horizontal: true, at: a.y, lo: min(a.x, b.x), hi: max(a.x, b.x), isEnd: isEnd))
                } else {
                    upright.append(
                        Segment(link: i, horizontal: false, at: a.x, lo: min(a.y, b.y), hi: max(a.y, b.y), isEnd: isEnd)
                    )
                }
            }
        }
        across.sort { ($0.at, $0.lo, $0.link) < ($1.at, $1.lo, $1.link) }
        upright.sort { ($0.at, $0.lo, $0.link) < ($1.at, $1.lo, $1.link) }

        // The segments of `list` whose fixed coordinate is strictly inside `lo..<hi`.
        func inside(_ list: [Segment], _ lo: CGFloat, _ hi: CGFloat) -> ArraySlice<Segment> {
            var a = 0
            var b = list.count
            while a < b {
                let m = (a + b) / 2
                if list[m].at > lo { b = m } else { a = m + 1 }
            }
            var end = a
            while end < list.count, list[end].at < hi { end += 1 }
            return list[a..<end]
        }

        // Half a point of slack: a line that touches an edge isn't through the node.
        let slack: CGFloat = 0.5
        var through: [(Int, Int)] = []
        for (n, node) in nodes.enumerated() {
            let box = node.1
            for (list, at, along) in [
                (across, (box.minY, box.maxY), (box.minX, box.maxX)),
                (upright, (box.minX, box.maxX), (box.minY, box.maxY)),
            ] {
                for s in inside(list, at.0 + slack, at.1 - slack)
                where min(s.hi, along.1) - max(s.lo, along.0) > slack {
                    if s.isEnd && ends[routes[s.link].id]?.contains(node.0) == true { continue }
                    through.append((s.link, n))
                }
            }
        }
        report.throughNodes = through.sorted { $0 < $1 }.map { "\(routes[$0.0].id) → \(nodes[$0.1].0)" }

        for list in [across, upright] {
            for i in list.indices {
                var j = i + 1
                while j < list.count, list[j].at - list[i].at <= slack / 2 {
                    let overlap = min(list[i].hi, list[j].hi) - max(list[i].lo, list[j].lo)
                    if overlap > slack && list[i].link != list[j].link {
                        report.shared.append("\(routes[list[i].link].id) + \(routes[list[j].link].id)")
                    }
                    j += 1
                }
            }
        }
        for s in across {
            for u in inside(upright, s.lo, s.hi) where u.link != s.link && u.lo < s.at && u.hi > s.at {
                report.crossings += 1
            }
        }

        for (i, r) in routes.enumerated() {
            guard let label = r.label else { continue }
            for (id, box) in nodes where label.intersects(box) { report.labelsOnNodes.append("\(r.id) → \(id)") }
            for other in routes[(i + 1)...] where other.label?.intersects(label) == true {
                report.labelsOnLabels.append("\(r.id) + \(other.id)")
            }
            for s in across where s.link != i && s.at > label.minY && s.at < label.maxY {
                if min(s.hi, label.maxX) - max(s.lo, label.minX) > 0 {
                    report.labelsOnLines.append("\(r.id) + \(routes[s.link].id)")
                }
            }
            for s in upright where s.link != i && s.at > label.minX && s.at < label.maxX {
                if min(s.hi, label.maxY) - max(s.lo, label.minY) > 0 {
                    report.labelsOnLines.append("\(r.id) + \(routes[s.link].id)")
                }
            }
        }
        return report
    }
}
