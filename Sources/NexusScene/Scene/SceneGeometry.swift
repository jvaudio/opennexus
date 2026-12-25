import CoreGraphics
import Foundation
import NexusCore
import NexusLayout
import NexusTheme

/// Relationship geometry: a curve between two topics or zones, clipped to their edges.
package enum RelationshipGeometry {
    package struct Result {
        package var path: CGPath
        package var start: CGPoint
        package var end: CGPoint
        /// Direction of travel at each end (radians): start points away from the source,
        /// end points into the target.
        package var startAngle: CGFloat
        package var endAngle: CGFloat
        package var control: CGPoint
        /// The line itself, when it was routed: a label is placed along it, not along the
        /// quadratic the other lines are measured by.
        package var route: Route?
        /// Where its label's centre is, on a line that says: a loop, and a routed line whose
        /// label the router placed (OPN-146).
        package var label: CGPoint?

        package func point(at t: CGFloat) -> CGPoint {
            if let route { return route.point(at: t).point }
            let u = 1 - t
            return CGPoint(
                x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
        }
    }

    package static func clip(_ center: CGPoint, _ rect: CGRect, toward q: CGPoint, pad: CGFloat = 6) -> CGPoint {
        let vx = q.x - center.x
        let vy = q.y - center.y
        let t = min(
            (rect.width / 2 + pad) / max(abs(vx), 1e-6), (rect.height / 2 + pad) / max(abs(vy), 1e-6))
        return CGPoint(x: center.x + vx * min(t, 1), y: center.y + vy * min(t, 1))
    }

    /// `obstacles` are other topics: a curve bows to whichever side crosses fewer of them.
    /// `place` is which of the topic's loops it is, when both ends are one topic.
    package static func make(
        _ r: Relationship, from a: CGRect, to b: CGRect, obstacles: [CGRect] = [], loop place: Int = 0
    ) -> Result {
        if a == b { return loop(r, on: a, place: place) }
        if b.contains(a) || a.contains(b) { return nested(r, from: a, to: b) }
        let ca = CGPoint(x: a.midX, y: a.midY)
        let cb = CGPoint(x: b.midX, y: b.midY)
        let p = CGMutablePath()
        switch r.line {
        case "straight", "zigzag":
            let s = clip(ca, a, toward: cb)
            let e = clip(cb, b, toward: ca)
            p.move(to: s)
            if r.line == "zigzag" {
                let n = 5
                let dx = e.x - s.x
                let dy = e.y - s.y
                let len = max(hypot(dx, dy), 1)
                let nx = -dy / len * 5
                let ny = dx / len * 5
                for i in 1...n {
                    let t = CGFloat(i) / CGFloat(n)
                    let sign: CGFloat = i == n ? 0 : (i % 2 == 0 ? -1 : 1)
                    p.addLine(to: CGPoint(x: s.x + dx * t + nx * sign, y: s.y + dy * t + ny * sign))
                }
            } else {
                p.addLine(to: e)
            }
            let ang = atan2(e.y - s.y, e.x - s.x)
            return Result(
                path: p, start: s, end: e, startAngle: ang + .pi, endAngle: ang,
                control: CGPoint(x: (s.x + e.x) / 2, y: (s.y + e.y) / 2))
        case "flow-vh", "flow-hv":
            // Flowcharts (S5): a decision exits sideways then drops into its branch
            // (hv); a step drops then turns into a merge's side (vh).
            let below = b.minY > a.maxY - 4
            guard below else { return make(withLine(r, "elbow"), from: a, to: b, obstacles: obstacles) }
            if abs(cb.x - ca.x) < min(a.width, b.width) / 2 - 4 {
                return polyline([CGPoint(x: cb.x, y: a.maxY), CGPoint(x: cb.x, y: b.minY - 2)])
            }
            let right = cb.x > ca.x
            if r.line == "flow-hv" {
                return polyline([
                    CGPoint(x: right ? a.maxX : a.minX, y: ca.y), CGPoint(x: cb.x, y: ca.y),
                    CGPoint(x: cb.x, y: b.minY - 2),
                ])
            }
            return polyline([
                CGPoint(x: ca.x, y: a.maxY), CGPoint(x: ca.x, y: cb.y),
                CGPoint(x: right ? b.minX - 2 : b.maxX + 2, y: cb.y),
            ])
        case "elbow":
            // Stacked boxes connect top-to-bottom; otherwise side-to-side.
            let overlapX = b.minX < a.maxX - 8 && b.maxX > a.minX + 8
            if overlapX && (b.minY > a.maxY || b.maxY < a.minY) {
                let down = b.minY > a.maxY
                let s = CGPoint(x: ca.x, y: down ? a.maxY + 4 : a.minY - 4)
                let e = CGPoint(x: cb.x, y: down ? b.minY - 6 : b.maxY + 6)
                if abs(s.x - e.x) < 1 { return polyline([s, e]) }
                let my = (s.y + e.y) / 2
                return polyline([s, CGPoint(x: s.x, y: my), CGPoint(x: e.x, y: my), e])
            }
            let right = cb.x >= ca.x
            let s = CGPoint(x: right ? a.maxX + 4 : a.minX - 4, y: ca.y)
            let e = CGPoint(x: right ? b.minX - 6 : b.maxX + 6, y: cb.y)
            let mx = (s.x + e.x) / 2
            p.move(to: s)
            p.addLine(to: CGPoint(x: mx, y: s.y))
            p.addLine(to: CGPoint(x: mx, y: e.y))
            p.addLine(to: e)
            return Result(
                path: p, start: s, end: e, startAngle: right ? .pi : 0, endAngle: right ? 0 : .pi,
                control: CGPoint(x: mx, y: (s.y + e.y) / 2))
        default:  // curved
            var (c, flipped) = bows(ca, cb)
            if r.bend == nil, !obstacles.isEmpty {
                if crossings(ca, c, cb, obstacles) > crossings(ca, flipped, cb, obstacles) { c = flipped }
            }
            if let bend = r.bend {
                c.x += bend.x
                c.y += bend.y
            }
            let s = clip(ca, a, toward: c)
            let e = clip(cb, b, toward: c)
            p.move(to: s)
            p.addQuadCurve(to: e, control: c)
            return Result(
                path: p, start: s, end: e, startAngle: atan2(s.y - c.y, s.x - c.x),
                endAngle: atan2(e.y - c.y, e.x - c.x), control: c)
        }
    }

    /// A curve's control point bowing to one side of the line between its ends' centres,
    /// then to the other.
    package static func bows(_ ca: CGPoint, _ cb: CGPoint) -> (CGPoint, CGPoint) {
        let mid = CGPoint(x: (ca.x + cb.x) / 2, y: (ca.y + cb.y) / 2)
        let dx = cb.x - ca.x
        let dy = cb.y - ca.y
        let len = max(hypot(dx, dy), 1)
        let off = min(140, len * 0.35) + 30
        return (
            CGPoint(x: mid.x - dy / len * off, y: mid.y + dx / len * off),
            CGPoint(x: mid.x + dy / len * off, y: mid.y - dx / len * off)
        )
    }

    /// Where a curve can go whichever side it bows to, found without routing it: the hull
    /// of its ends' centres and control points, and the box of the points `t` along it
    /// where its label can anchor. Nil for the other lines, which are cheap to route.
    package static func reach(
        _ r: Relationship, from a: CGRect, to b: CGRect, t: CGFloat
    ) -> (line: CGRect, anchor: CGRect)? {
        guard !b.contains(a), !a.contains(b),
            !["straight", "zigzag", "flow-vh", "flow-hv", "elbow"].contains(r.line)
        else { return nil }
        let ca = CGPoint(x: a.midX, y: a.midY)
        let cb = CGPoint(x: b.midX, y: b.midY)
        var (c, flipped) = bows(ca, cb)
        if let bend = r.bend {
            c.x += bend.x
            c.y += bend.y
            flipped = c
        }
        func box(_ pts: [CGPoint]) -> CGRect { pts.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) } }
        let anchors = [c, flipped].map { c in
            let s = clip(ca, a, toward: c)
            let e = clip(cb, b, toward: c)
            let u = 1 - t
            return CGPoint(
                x: u * u * s.x + 2 * u * t * c.x + t * t * e.x, y: u * u * s.y + 2 * u * t * c.y + t * t * e.y)
        }
        return (box([ca, cb, c, flipped]), box(anchors))
    }

    /// A topic's relationship with itself (a state machine's `Idle --> Idle : tick`, OPN-140): a
    /// loop over its top edge, bowed by any hand-dragged bend, its label at the top of the loop.
    /// The topic's second loop (`place` 1) is the same under its bottom edge, and each pair after
    /// that is taller, so no two lie on each other.
    ///
    /// `clearsCaps`: its label stands far enough out to clear its caps, as on a type with a router
    /// (D881). On the others it is where it was, at its place along the quadratic.
    package static func loop(
        _ r: Relationship, on a: CGRect, place: Int = 0, clearsCaps: Bool = false
    ) -> Result {
        let half = min(22, a.width / 4)
        let under = !place.isMultiple(of: 2)
        let edge = under ? a.maxY : a.minY
        let out: CGFloat = under ? 1 : -1
        let s = CGPoint(x: a.midX - half, y: edge + out * 4)
        let e = CGPoint(x: a.midX + half, y: edge + out * 6)
        let reach = 46 + 36 * CGFloat(place / 2)
        let top = CGPoint(x: a.midX + (r.bend?.x ?? 0), y: edge + out * reach + (r.bend?.y ?? 0))
        let c1 = CGPoint(x: top.x - half * 1.8, y: top.y)
        let c2 = CGPoint(x: top.x + half * 1.8, y: top.y)
        let p = CGMutablePath()
        p.move(to: s)
        p.addCurve(to: e, control1: c1, control2: c2)
        // `Result` places a label along a quadratic: the one through this curve's middle.
        let mid = CGPoint(x: (s.x + 3 * c1.x + 3 * c2.x + e.x) / 8, y: (s.y + 3 * c1.y + 3 * c2.y + e.y) / 8)
        var g = Result(
            path: p, start: s, end: e, startAngle: atan2(s.y - c1.y, s.x - c1.x),
            endAngle: atan2(e.y - c2.y, e.x - c2.x),
            control: CGPoint(x: 2 * mid.x - (s.x + e.x) / 2, y: 2 * mid.y - (s.y + e.y) / 2))
        guard clearsCaps else { return g }
        var at = g.point(at: Scene.labelAt(r))
        if r.bend == nil {
            // Start, middle and end are each at their own place across the loop, as far out as
            // the caps make them: a crow's foot is long.
            let caps = [
                cap(r.ends.first ?? "none", at: s, angle: g.startAngle, width: CGFloat(r.width)).0,
                cap(r.ends.last ?? "none", at: e, angle: g.endAngle, width: CGFloat(r.width)).0,
            ].compactMap { $0?.boundingBoxOfPath }
            let reached = caps.map { under ? $0.maxY - edge : edge - $0.minY }.max() ?? 0
            let clear = reached + CGFloat(r.width) / 2 + 2 + Scene.labelHeight / 2
            at.y = edge + out * max(out * (at.y - edge), clear)
        }
        g.label = at
        return g
    }

    /// A topic and the zone around it: a short line from the topic to the zone's nearest
    /// edge, bowed by any hand-dragged bend.
    package static func nested(_ r: Relationship, from a: CGRect, to b: CGRect) -> Result {
        let outerIsEnd = b.contains(a)
        let inner = outerIsEnd ? a : b
        let outer = outerIsEnd ? b : a
        let ci = CGPoint(x: inner.midX, y: inner.midY)
        let gaps = [ci.x - outer.minX, outer.maxX - ci.x, ci.y - outer.minY, outer.maxY - ci.y]
        let side = gaps.indices.min { gaps[$0] < gaps[$1] }!
        let edge: CGPoint =
            switch side {
            case 0: CGPoint(x: outer.minX, y: ci.y)
            case 1: CGPoint(x: outer.maxX, y: ci.y)
            case 2: CGPoint(x: ci.x, y: outer.minY)
            default: CGPoint(x: ci.x, y: outer.maxY)
            }
        let near = clip(ci, inner, toward: edge)
        let (s, e) = outerIsEnd ? (near, edge) : (edge, near)
        var c = CGPoint(x: (s.x + e.x) / 2, y: (s.y + e.y) / 2)
        if let bend = r.bend {
            c.x += bend.x
            c.y += bend.y
        }
        let p = CGMutablePath()
        p.move(to: s)
        p.addQuadCurve(to: e, control: c)
        return Result(
            path: p, start: s, end: e, startAngle: atan2(s.y - c.y, s.x - c.x),
            endAngle: atan2(e.y - c.y, e.x - c.x), control: c)
    }

    /// How many obstacles a quadratic curve passes through (sampled).
    package static func crossings(_ s: CGPoint, _ c: CGPoint, _ e: CGPoint, _ obstacles: [CGRect]) -> Int {
        let samples = (1..<24).map { i in
            let t = CGFloat(i) / 24
            let u = 1 - t
            return CGPoint(
                x: u * u * s.x + 2 * u * t * c.x + t * t * e.x, y: u * u * s.y + 2 * u * t * c.y + t * t * e.y)
        }
        // Only obstacles that reach the samples' box can hold one (on a big map, most can't).
        let box = samples.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }.insetBy(dx: -1, dy: -1)
        var count = 0
        for o in obstacles where o.intersects(box) && samples.contains(where: { o.contains($0) }) { count += 1 }
        return count
    }

    /// The distance from a point to a path, its curves taken as 24 straight pieces each.
    package static func distance(from p: CGPoint, to path: CGPath) -> CGFloat {
        var best = CGFloat.infinity
        var at = CGPoint.zero
        var start = CGPoint.zero
        func line(to q: CGPoint) {
            let dx = q.x - at.x
            let dy = q.y - at.y
            let length = dx * dx + dy * dy
            let t = length > 0 ? min(max(((p.x - at.x) * dx + (p.y - at.y) * dy) / length, 0), 1) : 0
            best = min(best, hypot(at.x + dx * t - p.x, at.y + dy * t - p.y))
            at = q
        }
        /// The cubic from `a` to `d`, which a quadratic is raised to.
        func curve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) {
            for i in 1...24 {
                let t = CGFloat(i) / 24
                let u = 1 - t
                let (w0, w1, w2, w3) = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
                let x = w0 * a.x + w1 * b.x
                let y = w0 * a.y + w1 * b.y
                line(to: CGPoint(x: x + w2 * c.x + w3 * d.x, y: y + w2 * c.y + w3 * d.y))
            }
        }
        path.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint:
                at = q[0]
                start = q[0]
            case .addLineToPoint: line(to: q[0])
            case .addQuadCurveToPoint:
                let (a, c, d) = (at, q[0], q[1])
                func third(_ end: CGPoint) -> CGPoint {
                    CGPoint(x: (end.x + 2 * c.x) / 3, y: (end.y + 2 * c.y) / 3)
                }
                curve(a, third(a), third(d), d)
            case .addCurveToPoint: curve(at, q[0], q[1], q[2])
            case .closeSubpath: line(to: start)
            @unknown default: break
            }
        }
        return best
    }

    package static func withLine(_ r: Relationship, _ line: String) -> Relationship {
        var x = r
        x.line = line
        return x
    }

    /// A polyline through `pts`; the label anchors at the middle segment.
    package static func polyline(_ pts: [CGPoint]) -> Result {
        let p = CGMutablePath()
        guard let first = pts.first, let last = pts.last, pts.count >= 2 else {
            return Result(path: p, start: .zero, end: .zero, startAngle: 0, endAngle: 0, control: .zero)
        }
        p.move(to: first)
        for q in pts.dropFirst() { p.addLine(to: q) }
        let a = pts[1]
        let b = pts[pts.count - 2]
        let m = pts.count / 2
        let mid = CGPoint(x: (pts[m - 1].x + pts[m].x) / 2, y: (pts[m - 1].y + pts[m].y) / 2)
        // A quadratic through the midpoint with this control passes near it, so labels sit on the line.
        let control = CGPoint(x: 2 * mid.x - (first.x + last.x) / 2, y: 2 * mid.y - (first.y + last.y) / 2)
        return Result(
            path: p, start: first, end: last, startAngle: atan2(first.y - a.y, first.x - a.x),
            endAngle: atan2(last.y - b.y, last.x - b.x), control: pts.count == 2 ? mid : control)
    }

    /// The space between a line's start and its topic's edge, and between its end and the edge.
    static let startGap: CGFloat = 4
    static let endGap: CGFloat = 6

    /// A route as it's drawn: its ends stop short of the edges they meet, as an elbow's do. The
    /// edge is the shape's own outline, so a line into a diamond's slope runs on past its box.
    package static func routed(_ route: Route) -> Result {
        var line = route
        let last = line.points.count - 1
        guard last >= 1 else { return polyline(route.points) }
        /// `p` moved towards `q` by `gap`, or by a third of the way when that is less.
        func toward(_ p: CGPoint, _ q: CGPoint, _ gap: CGFloat) -> CGPoint {
            let length = abs(q.x - p.x) + abs(q.y - p.y)
            guard length > 0 else { return p }
            let f = max(min(gap, length / 3), gap < 0 ? gap : 0) / length
            return CGPoint(x: p.x + (q.x - p.x) * f, y: p.y + (q.y - p.y) * f)
        }
        line.points[0] = toward(route.points[0], route.points[1], startGap - route.startInset)
        line.points[last] = toward(route.points[last], route.points[last - 1], endGap - route.endInset)
        var out = polyline(line.points)
        out.route = line
        out.label = line.label
        return out
    }

    /// How far back along the line a cap reaches from its tip.
    package static func capLength(_ kind: String, width: CGFloat) -> CGFloat {
        guard let path = cap(kind, at: .zero, angle: 0, width: width).0 else { return 0 }
        return max(0, -path.boundingBoxOfPath.minX) + width / 2
    }

    /// The straight run a routed line keeps at each end: its longer cap, the space before the
    /// topic's edge, and a little line beyond.
    static func stub(_ r: Relationship) -> CGFloat { max(16, longerCap(r) + endGap + 4) }

    /// How far back the longer of a line's two caps reaches.
    static func longerCap(_ r: Relationship) -> CGFloat {
        max(
            capLength(r.ends.first ?? "none", width: CGFloat(r.width)),
            capLength(r.ends.last ?? "none", width: CGFloat(r.width)))
    }

    /// The caps filled with the canvas's colour, so the line doesn't show through them.
    package static let hollowCaps: Set<String> = ["triangle", "diamond", "open-dot", "zero-or-one", "zero-or-more"]

    /// The 15 end caps (FMT-2): none, arrow, filled-arrow, triangle, diamond,
    /// filled-diamond, dot, open-dot, bar, crows-foot, square; and an entity relationship
    /// diagram's cardinalities in crow's-foot notation (OPN-139): exactly-one, zero-or-one,
    /// one-or-more, zero-or-more. Their circles are hollow (`hollowCaps`).
    package static func cap(_ kind: String, at tip: CGPoint, angle: CGFloat, width w: CGFloat) -> (
        CGPath?, filled: Bool
    ) {
        guard kind != "none" else { return (nil, false) }
        let len = w * 3 + 6
        let half = w * 1.8 + 3
        func pt(_ back: CGFloat, _ side: CGFloat) -> CGPoint {
            CGPoint(x: tip.x - back * cos(angle) - side * sin(angle), y: tip.y - back * sin(angle) + side * cos(angle))
        }
        let p = CGMutablePath()
        switch kind {
        case "arrow":
            p.move(to: pt(len, half))
            p.addLine(to: tip)
            p.addLine(to: pt(len, -half))
            return (p, false)
        case "filled-arrow", "triangle":
            p.move(to: tip)
            p.addLine(to: pt(len, half))
            p.addLine(to: pt(len, -half))
            p.closeSubpath()
            return (p, kind == "filled-arrow")
        case "diamond", "filled-diamond":
            p.move(to: tip)
            p.addLine(to: pt(len * 0.8, half * 0.8))
            p.addLine(to: pt(len * 1.6, 0))
            p.addLine(to: pt(len * 0.8, -half * 0.8))
            p.closeSubpath()
            return (p, kind == "filled-diamond")
        case "dot", "open-dot":
            let r = w * 1.4 + 2
            let c = pt(r, 0)
            p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            return (p, kind == "dot")
        case "bar":
            p.move(to: pt(w, half * 1.2))
            p.addLine(to: pt(w, -half * 1.2))
            return (p, false)
        case "crows-foot":
            for side in [-half * 1.3, 0, half * 1.3] {
                p.move(to: pt(len, 0))
                p.addLine(to: CGPoint(x: tip.x - side * sin(angle), y: tip.y + side * cos(angle)))
            }
            return (p, false)
        case "exactly-one", "zero-or-one", "one-or-more", "zero-or-more":
            // The entity's side first: a crow's foot for many or a bar for one; then a bar
            // for at least one or a circle for zero, further along the line.
            let many = kind.hasSuffix("more")
            let gap = w + 3
            let r = w * 1.2 + 2.5
            func bar(_ back: CGFloat) {
                p.move(to: pt(back, half * 1.1))
                p.addLine(to: pt(back, -half * 1.1))
            }
            let inner: CGFloat
            if many {
                for side in [-half * 1.3, 0, half * 1.3] {
                    p.move(to: pt(len, 0))
                    p.addLine(to: pt(0, side))
                }
                inner = len
            } else {
                inner = len * 0.55
                bar(inner)
            }
            if kind.hasPrefix("zero") {
                let c = pt(inner + gap * 0.5 + r, 0)
                p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            } else {
                bar(inner + gap * (many ? 0.6 : 1))
            }
            return (p, false)
        case "square":
            let s = w * 1.4 + 3
            let c = pt(s, 0)
            p.addRect(CGRect(x: c.x - s, y: c.y - s, width: 2 * s, height: 2 * s))
            return (p, true)
        default:
            return (nil, false)
        }
    }
}

/// A relationship as it's drawn: the canvas, SVG export and `Scene.bounds` all place it
/// from here.
extension Scene {
    /// Every topic's frame: what curves bow away from and labels move off. Placing many
    /// relationships, take it once and pass it in.
    package var topicFrames: [CGRect] { nodes.values.map(\.frame.rect) }

    /// The line between its ends' rectangles: along its route, moved with them while they are
    /// away from their places in this scene (dragged, or on their way there); through its
    /// fixed points (sequence messages); else bowing to whichever side crosses fewer other topics.
    package func geometry(
        of r: SceneRelationship, from a: CGRect, to b: CGRect, frames: [CGRect]? = nil
    ) -> RelationshipGeometry.Result {
        if let route = r.route, let from = rect(of: r.relationship.from), let to = rect(of: r.relationship.to) {
            return RelationshipGeometry.routed(
                route.moved(
                    start: Self.shift(of: route.startSide, from: from, to: a),
                    end: Self.shift(of: route.endSide, from: to, to: b)))
        }
        if let pts = r.points { return RelationshipGeometry.polyline(pts) }
        if let box = r.loopBox, let from = rect(of: r.relationship.from), let on = rect(of: .topic(box)) {
            return RelationshipGeometry.loop(
                r.relationship, on: on.offsetBy(dx: a.midX - from.midX, dy: a.midY - from.midY), place: r.loop,
                clearsCaps: true)
        }
        if hasRouter, a == b {
            return RelationshipGeometry.loop(r.relationship, on: a, place: r.loop, clearsCaps: true)
        }
        let obstacles = (frames ?? topicFrames).filter { !$0.intersects(a) && !$0.intersects(b) }
        return RelationshipGeometry.make(r.relationship, from: a, to: b, obstacles: obstacles, loop: r.loop)
    }

    /// How far the middle of a rectangle's side went when the rectangle did.
    static func shift(of side: Route.Side, from: CGRect, to: CGRect) -> CGVector {
        func middle(_ r: CGRect) -> CGPoint {
            switch side {
            case .left: CGPoint(x: r.minX, y: r.midY)
            case .right: CGPoint(x: r.maxX, y: r.midY)
            case .top: CGPoint(x: r.midX, y: r.minY)
            case .bottom: CGPoint(x: r.midX, y: r.maxY)
            }
        }
        let (a, b) = (middle(from), middle(to))
        return CGVector(dx: b.x - a.x, dy: b.y - a.y)
    }

    /// How far inside its box topic `id`'s outline is where a line meets the box at `p`.
    func outlineInset(_ id: NodeID, _ p: CGPoint?, _ side: Route.Side) -> CGFloat {
        // Most boxes are plain rectangles.
        guard let p, let shape = nodes[id]?.appearance.shape, shape != "rectangle", let n = nodes[id] else { return 0 }
        let box = n.frame.rect
        let edge: ShapeLibrary.Edge =
            switch side {
            case .left: .left
            case .right: .right
            case .top: .top
            case .bottom: .bottom
            }
        return ShapeLibrary.inset(
            for: n.appearance.shape, size: box.size, radius: CGFloat(n.appearance.cornerRadius), side: edge,
            offset: edge == .left || edge == .right ? p.y - box.minY : p.x - box.minX)
    }

    /// How far along its line a label sits.
    package static func labelAt(_ r: Relationship) -> CGFloat {
        r.labelPosition == "start" ? 0.22 : r.labelPosition == "end" ? 0.78 : 0.5
    }

    /// Edge labels are set in mono (design tokens: "mono · code, keys, metadata, ports, edge
    /// labels"), as every artboard draws them; the sequence layout measures them in it too.
    package static func labelFont(_ r: Relationship) -> SceneFont {
        .mono(12, r.labelStyle == "plain" ? .medium : .semibold)
    }

    /// The label chip at its place along the line (above a sequence message), nudged
    /// along the normal off any topic it would cover. The router's place is used as it is: it
    /// is clear, and a label being typed grows round it.
    package func labelRect(
        of r: SceneRelationship, _ g: RelationshipGeometry.Result, size: CGSize, frames: [CGRect]? = nil
    ) -> CGRect {
        let rel = r.relationship
        let t = Self.labelAt(rel)
        if g.route != nil, let at = g.label {
            return CGRect(
                x: at.x - size.width / 2 - (r.flagged ? Self.flagWidth / 2 : 0), y: at.y - size.height / 2,
                width: size.width, height: size.height)
        }
        var center = g.label ?? g.point(at: t)
        // Sequence messages read like UML: the label sits above the arrow.
        if r.points != nil { center.y -= 13 }
        let tangent = CGPoint(
            x: g.point(at: min(1, t + 0.01)).x - g.point(at: max(0, t - 0.01)).x,
            y: g.point(at: min(1, t + 0.01)).y - g.point(at: max(0, t - 0.01)).y)
        let tl = max(hypot(tangent.x, tangent.y), 1e-3)
        var normal = CGPoint(x: -tangent.y / tl, y: tangent.x / tl)
        // Off a routed line, straight to one side of the segment it sits on.
        if let route = g.route { normal = route.point(at: t).horizontal ? CGPoint(x: 0, y: 1) : CGPoint(x: 1, y: 0) }
        let blockers = (frames ?? topicFrames).map { $0.insetBy(dx: -4, dy: -4) }
        for k in [0, 1, -1, 2, -2, 3, -3] as [CGFloat] {
            let c = CGPoint(x: center.x + normal.x * 18 * k, y: center.y + normal.y * 18 * k)
            let rect = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
            if !blockers.contains(where: { $0.intersects(rect) }) {
                center = c
                break
            }
        }
        return CGRect(
            x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    /// The chip for a label's text: the text in the label's font, plus its margins.
    package static func labelSize(_ r: Relationship) -> CGSize {
        labelSize(textWidth: r.label.width(in: labelFont(r)))
    }

    static func labelSize(textWidth: CGFloat) -> CGSize {
        CGSize(width: ceil(textWidth) + 18, height: labelHeight)
    }

    package static let labelHeight: CGFloat = 22
    /// What a rule check's "!" adds to the right of a label.
    package static let flagWidth: CGFloat = 18
}

extension NodeAppearance.BorderPattern {
    /// The dash pattern a topic's border draws with (as `NodeLayer` strokes it): nil when solid.
    package func dash(width: CGFloat) -> [CGFloat]? {
        switch self {
        case .dashed: [width * 3, width * 2]
        case .dotted: [0.01, width * 2.2]
        default: nil
        }
    }
}
