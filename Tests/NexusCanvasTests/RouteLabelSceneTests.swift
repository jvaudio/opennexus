import CoreGraphics
import Foundation
import Testing

@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene
@testable import NexusTheme

/// Labels and line ends as a class, entity relationship or state diagram draws them: labels
/// cover no topic, label or cap (OPN-146); lines end on the shape's outline, and on the row they
/// name (OPN-145).
@MainActor
@Suite struct RouteLabelSceneTests {
    typealias Base = RouteSceneTests

    static var samples: [(name: String, canvas: Canvas)] {
        RouteSamples.all + [("erColumns", RouteSamples.erColumns())]
    }

    /// The whole chip a label is drawn in, the "!" of a flagged line included.
    static func chip(_ s: Scene, _ r: SceneRelationship) -> CGRect? {
        guard !r.relationship.label.isEmpty else { return nil }
        let rect = s.labelRect(of: r, Base.drawn(s, r), size: Scene.labelSize(r.relationship))
        return r.flagged ? rect.union(rect.offsetBy(dx: Scene.flagWidth, dy: 0)) : rect
    }

    static func caps(_ s: Scene, _ r: SceneRelationship) -> [CGRect] {
        let g = Base.drawn(s, r)
        let w = CGFloat(r.relationship.width)
        return [
            RelationshipGeometry.cap(r.relationship.ends[0], at: g.start, angle: g.startAngle, width: w).0,
            RelationshipGeometry.cap(r.relationship.ends[1], at: g.end, angle: g.endAngle, width: w).0,
        ].compactMap { $0?.boundingBoxOfPath }
    }

    /// What labels cover: what they may not, and each time one lies over another line, by why.
    struct Covered: CustomStringConvertible {
        var hard: [String] = []
        var labels = 0
        /// Over a line on its way into or out of a topic, near another's end there.
        var atEnds = 0
        /// Over a line between its ends: past a rank, or where it turns.
        var between = 0
        /// Over the curve of a loop.
        var onLoops = 0
        /// A loop's own label over a line that goes to or from its topic, or past it.
        var loopsLabels = 0
        /// Any of those by a label in a gap at its widest (D781), and how many such labels.
        var crowded = 0
        var crowdedLabels = 0

        var onLines: Int { atEnds + between + onLoops + loopsLabels }
        var description: String {
            "\(labels) labels, \(onLines) times on another line: \(atEnds) at its ends, \(between) between them, "
                + "\(onLoops) on a loop, \(loopsLabels) by a loop's label; \(crowded) of them, and \(crowdedLabels) "
                + "labels, in gaps at their limit\(hard.isEmpty ? "" : "; \(hard)")"
        }
        static func += (a: inout Covered, b: Covered) {
            a.hard += b.hard
            a.labels += b.labels
            a.atEnds += b.atEnds
            a.between += b.between
            a.onLoops += b.onLoops
            a.loopsLabels += b.loopsLabels
            a.crowded += b.crowded
            a.crowdedLabels += b.crowdedLabels
        }
    }

    /// Whether a curved line passes through `rect`.
    static func crosses(_ path: CGPath, _ rect: CGRect) -> Bool {
        var at = CGPoint.zero
        var hit = false
        path.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint, .addLineToPoint: at = q[0]
            case .addCurveToPoint:
                let (a, b, c, d) = (at, q[0], q[1], q[2])
                for i in 0...200 {
                    let t = CGFloat(i) / 200
                    let u = 1 - t
                    let (w0, w1, w2, w3) = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
                    let x = w0 * a.x + w1 * b.x + w2 * c.x + w3 * d.x
                    let y = w0 * a.y + w1 * b.y + w2 * c.y + w3 * d.y
                    if rect.contains(CGPoint(x: x, y: y)) { hit = true }
                }
                at = d
            default: break
            }
        }
        return hit
    }

    static func covered(_ s: Scene, _ c: Canvas) -> Covered {
        var out = Covered()
        let owners = c.compartmentOwners()
        let title = DiagramCatalog.rootIsTitle(c.type) ? c.root : nil
        let boxes = s.order.filter { $0 != title && owners[$0] == nil }.map { ($0, s.nodes[$0]!.frame.rect) }
        let caps = s.relationships.map { ($0.relationship.id, Self.caps(s, $0)) }
        let chips = s.relationships.compactMap { r in chip(s, r).map { (r, $0) } }
        var hard: [String] = []
        for (i, (r, rect)) in chips.enumerated() {
            let isCrowded = r.route?.labelIsCrowded == true
            let before = out.onLines
            if isCrowded { out.crowdedLabels += 1 }
            let id = "\(r.relationship.id) “\(r.relationship.label)”"
            for (n, b) in boxes where b.intersects(rect) { hard.append("\(id) on \(c.nodes[n]!.text)") }
            for (o, other) in chips[(i + 1)...] where other.intersects(rect) {
                hard.append("\(id) on “\(o.relationship.label)”")
            }
            for (o, those) in caps where those.contains(where: { $0.intersects(rect) }) {
                hard.append("\(id) on a cap of \(o)")
            }
            let own = RelationshipGeometry.distance(
                from: CGPoint(x: rect.midX, y: rect.midY), to: Base.drawn(s, r).path)
            // Through its middle, or, where the flow runs down, at least 9 points inside its sides.
            let down = r.route?.startSide == .top || r.route?.startSide == .bottom
            if r.route == nil {
                // A loop's curve runs through its label.
                if !crosses(Base.drawn(s, r).path, rect) { hard.append("\(id) is off its loop") }
            } else if own > (down ? rect.width / 2 - 9 : 0.01) {
                hard.append("\(id) is \(own) off its line")
            }
            for o in s.relationships where o.relationship.id != r.relationship.id {
                guard let p = o.route?.points else {
                    if crosses(Base.drawn(s, o).path, rect) { out.onLoops += 1 }
                    continue
                }
                for (k, (a, b)) in zip(p, p.dropFirst()).enumerated()
                where max(a.x, b.x) > rect.minX && min(a.x, b.x) < rect.maxX && max(a.y, b.y) > rect.minY
                    && min(a.y, b.y) < rect.maxY
                {
                    if r.route == nil {
                        out.loopsLabels += 1
                    } else if k == 0 || k == p.count - 2 {
                        out.atEnds += 1
                    } else {
                        out.between += 1
                    }
                }
            }
            if isCrowded { out.crowded += out.onLines - before }
        }
        out.hard = hard
        out.labels = chips.count
        return out
    }

    // MARK: Labels

    @Test func labelsCoverNothingOnTheSamples() {
        for (name, c) in Self.samples {
            let found = Self.covered(Base.scene(c), c)
            #expect(found.labels > 3 && found.hard.isEmpty && found.onLines == 0, "\(name): \(found)")
        }
    }

    /// A canvas of `type` with random lines and labels, loops and ends on rows among them.
    static func random(_ type: DiagramType, _ state: inout UInt64) -> Canvas {
        func next(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(n))
        }
        let kinds = DiagramDescriptor[type].kit?.edgeKinds.map(\.id) ?? []
        let rows = !DiagramDescriptor[type].compartments.isEmpty
        let n = 3 + next(12)
        let boxes = (0..<n).map { i in
            (String(repeating: "Name", count: 1 + next(3)) + " \(i)", rows ? (0..<next(5)).map { "row \($0)" } : [])
        }
        let words = ["", "", "has", "is part of", "places", "is sent to the warehouse by"]
        /// A box, or one time in three one of its rows.
        func end(_ i: Int) -> String {
            let (name, rows) = boxes[i]
            return rows.isEmpty || next(3) > 0 ? name : "\(name).\(rows[next(rows.count)])"
        }
        func line(_ a: Int, _ b: Int) -> (String, String, String, String) {
            (end(a), end(b), kinds[next(kinds.count)], words[next(words.count)])
        }
        var lines = (1..<n).map { line(next($0), $0) }
        for _ in 0..<next(n) { lines.append(line(next(n), next(n))) }
        return RouteSamples.build("Random", type, boxes, lines) { e, _ in
            for r in e.canvas.relationships where next(3) == 0 {
                e.updateRelationship(r.id) { $0.labelPosition = ["start", "end"][next(2)] }
            }
        }
    }

    /// 320 seeded diagrams of the four routed types. No label covers a topic, a label or a cap. Over
    /// another line one can still lie, never because a gap is at its widest; how often, and where,
    /// is printed. The ceilings are what the CI Mac measured when they were written (D881).
    @Test func labelsCoverNothingOnRandomDiagrams() {
        var state: UInt64 = 146
        let ceilings: [(DiagramType, Int)] = [
            (RouteSamples.classType, 11), (RouteSamples.erType, 5), (RouteSamples.stateType, 19), ("c4Diagram", 48),
        ]
        for (type, most) in ceilings {
            var all = Covered()
            for i in 0..<80 {
                let c = Self.random(type, &state)
                let found = Self.covered(Base.scene(c), c)
                #expect(found.hard.isEmpty, "\(type.rawValue) \(i): \(found.hard)")
                all += found
            }
            print("\(type.rawValue): \(all)")
            #expect(all.labels > 300 && all.onLines <= most, "\(type.rawValue): \(all)")
            #expect(all.crowdedLabels == 0, "\(type.rawValue): \(all)")
        }
    }

    // MARK: Loops

    /// On a type that isn't routed a loop's label is where it was before labels were routed (D778,
    /// D881): along the quadratic through the loop, the caps not looked at.
    @Test func anUnroutedLoopsLabelStays() throws {
        let box = CGRect(x: -60, y: 0, width: 120, height: 40)
        for (position, x, y) in [("start", -12.0, -25.5), ("middle", 0, -35.75), ("end", 12, -26.7)] {
            var c = Canvas(id: "c1", title: "Retry", type: .flowchart, rootText: "A")
            c = Base.edit(c) { e in
                let r = e.connect(e.canvas.root, to: e.canvas.root, label: "retry")
                e.updateRelationship(r) {
                    $0.labelPosition = position
                    $0.ends = ["none", "filled-arrow"]
                }
            }
            let s = Base.scene(c)
            let r = try #require(s.relationships.first)
            #expect(!s.hasRouter && r.route == nil)
            let topic = s.rect(of: r.relationship.from)!
            let chip = try #require(Self.chip(s, r))
            let g = RelationshipGeometry.loop(r.relationship, on: topic)
            let at = g.point(at: Scene.labelAt(r.relationship))
            #expect(abs(chip.midX - at.x) < 0.01 && abs(chip.midY - at.y) < 0.01, "\(position)")
            #expect(g.label == nil)
            // The numbers themselves, on a box of a known size.
            let p = RelationshipGeometry.loop(r.relationship, on: box).point(at: Scene.labelAt(r.relationship))
            #expect(abs(p.x - x) < 0.5 && abs(p.y - y) < 0.1, "\(position): \(p)")
        }
    }

    /// Start, middle and end are three places on a routed type's loop too, whatever its caps.
    @Test func aLoopsLabelHasThreePlaces() throws {
        for (type, kind) in [(RouteSamples.stateType, "transition"), (RouteSamples.erType, "zeroOrMoreToZeroOrMore")] {
            var places: [CGFloat] = []
            for position in ["start", "middle", "end"] {
                var c = RouteSamples.build(
                    "Loop", type, [("A", []), ("B", [])], [("A", "B", kind, ""), ("A", "A", kind, "again")])
                c = Base.edit(c) { e in
                    e.updateRelationship(e.canvas.relationships[1].id) { $0.labelPosition = position }
                }
                let s = Base.scene(c)
                #expect(Self.covered(s, c).hard.isEmpty, "\(type.rawValue) \(position)")
                places.append(try #require(Self.chip(s, s.relationships[1])).midX)
            }
            #expect(places[0] < places[1] - 5 && places[1] < places[2] - 5, "\(type.rawValue): \(places)")
        }
    }

    /// A loop's label much wider than its state makes the state's rank wider, so it stays out of
    /// the gaps beside it, where other lines and their labels are.
    @Test func aLoopsLongLabelKeepsToItsRank() throws {
        let long = "retry after waiting for the payment provider"
        let c = RouteSamples.build(
            "Loop", RouteSamples.stateType, [("A", []), ("B", []), ("C", []), ("D", [])],
            [
                ("A", "B", "transition", "go"), ("B", "C", "transition", "stop"), ("B", "B", "transition", long),
                ("A", "D", "transition", "skip"), ("D", "C", "transition", ""), ("D", "D", "transition", "wait"),
            ])
        let s = Base.scene(c)
        let found = Self.covered(s, c)
        #expect(found.hard.isEmpty && found.onLines == 0, "\(found)")
        let loop = try #require(s.relationships.first { $0.relationship.label == long })
        let label = try #require(Self.chip(s, loop))
        let b = s.nodes[Base.node(c, "B")]!.frame.rect
        #expect(label.width > b.width + 100)
        for r in s.relationships where r.route != nil {
            let p = r.route!.points
            for (a, b) in zip(p, p.dropFirst()) where a.x == b.x { #expect(a.x < label.minX || a.x > label.maxX) }
        }
    }

    /// While a label is typed the scene isn't built again: the chip grows round its middle.
    @Test func aLabelBeingTypedStaysCentred() throws {
        let c = RouteSamples.erDiagram()
        var s = Base.scene(c)
        let i = try #require(s.relationships.firstIndex { $0.relationship.label == "ships to" })
        let was = try #require(Self.chip(s, s.relationships[i]))
        s.relationships[i].relationship.label = "ships its orders to"
        let now = try #require(Self.chip(s, s.relationships[i]))
        #expect(now.width > was.width && now.midX == was.midX && now.midY == was.midY)
    }

    /// A line its type refuses has a "!" at its label's right, with room of its own.
    @Test func aFlaggedLabelsBadgeIsClearToo() throws {
        var c = RouteSamples.classDiagram()
        let from = Base.node(c, "+ name: String")
        c = Base.edit(c) { e in
            let r = e.connect(from, to: Base.node(e.canvas, "Loan"), label: "a rather long reason")
            e.updateRelationship(r) { $0.line = "elbow" }
        }
        let s = Base.scene(c)
        let r = try #require(s.relationships.last)
        let label = try #require(r.route?.label)
        #expect(r.flagged && Self.chip(s, r)?.midX == label.x)
        let found = Self.covered(s, c)
        #expect(found.hard.isEmpty, "\(found)")
    }

    // MARK: Outlines

    /// Every shape with an outline, on each side, from corner to corner: the point `inset` in
    /// from the box is on the outline, with nothing of the shape before it.
    @Test func linesTouchEveryShape() {
        let size = CGSize(width: 160, height: 90)
        let box = CGRect(origin: .zero, size: size)
        for shape in ShapeLibrary.all.map(\.id) where !ShapeLibrary.openShapes.contains(shape) {
            let path = ShapeLibrary.path(shape, in: box, radius: 12)
            for side in [ShapeLibrary.Edge.left, .right, .top, .bottom] {
                let isSide = side == .left || side == .right
                let length = isSide ? size.height : size.width
                for part in stride(from: 0.06, through: 0.95, by: 0.085) as StrideThrough<CGFloat> {
                    let at = length * part
                    let inset = ShapeLibrary.inset(for: shape, size: size, radius: 12, side: side, offset: at)
                    let p =
                        switch side {
                        case .left: CGPoint(x: inset, y: at)
                        case .right: CGPoint(x: size.width - inset, y: at)
                        case .top: CGPoint(x: at, y: inset)
                        case .bottom: CGPoint(x: at, y: size.height - inset)
                        }
                    let off = RelationshipGeometry.distance(from: p, to: path)
                    // A flag's pole and a speech bubble's tail leave places with nothing across.
                    #expect(off <= 0.6 || inset == 0, "\(shape) \(side) \(part): \(off) off at \(inset)")
                }
            }
        }
        func inset(_ shape: String, _ side: ShapeLibrary.Edge, _ at: CGFloat) -> CGFloat {
            ShapeLibrary.inset(for: shape, size: size, radius: 12, side: side, offset: at)
        }
        #expect(inset("diamond", .left, 45) == 0 && abs(inset("diamond", .right, 22.5) - 40) < 0.01)
        #expect(abs(inset("circle", .top, 40) - 45 * (1 - 0.75.squareRoot())) < 0.01)
        #expect(inset("rectangle", .left, 3) == 0 && inset("rounded", .left, 45) == 0 && inset("rounded", .left, 2) > 4)
    }

    /// In a state diagram lines into and out of a choice, a start and an end stop the same way
    /// from the shape as from a state's box: 4 points off at the start and 6 at the end.
    @Test func aDiamondsLinesReachIt() throws {
        let c = RouteSamples.stateDiagram()
        let s = Base.scene(c)
        var sloped = 0
        for r in s.relationships where r.route != nil {
            let g = Base.drawn(s, r)
            for (end, p, gap) in [(r.relationship.from, g.start, 4), (r.relationship.to, g.end, 6)]
                as [(RelationshipEnd, CGPoint, CGFloat)]
            {
                let n = s.nodes[end.topic!]!
                let box = n.frame.rect
                let outline = ShapeLibrary.path(
                    n.appearance.shape, in: box, radius: CGFloat(n.appearance.cornerRadius))
                // Straight on from the line's end by the gap is the outline.
                let q = CGPoint(x: p.x + (p.x > box.midX ? -gap : gap), y: p.y)
                #expect(RelationshipGeometry.distance(from: q, to: outline) < 0.1, "\(n.appearance.shape) at \(q)")
                if q.x > box.minX + 2 && q.x < box.maxX - 2 { sloped += 1 }
            }
        }
        #expect(sloped >= 2, "the choice's two ways out leave its slopes")
    }

    // MARK: Rows

    /// A relationship to a column ends at that column's row, on the entity's edge; which row is
    /// the relationship's own end, and nothing else is stored.
    @Test func aColumnsLineMeetsItsRow() throws {
        let c = RouteSamples.erColumns()
        let s = Base.scene(c)
        #expect(s.refusals.isEmpty && s.relationships.allSatisfy { !$0.flagged }, "the package allows them")
        let owners = c.compartmentOwners()
        var rows = 0
        for r in s.relationships {
            guard let route = r.route else { continue }
            for (end, p) in [
                (r.relationship.from.topic!, route.points.first!), (r.relationship.to.topic!, route.points.last!),
            ] {
                let box = s.nodes[owners[end] ?? end]!.frame.rect
                #expect(p.x == box.minX || p.x == box.maxX)
                guard owners[end] != nil else { continue }
                rows += 1
                #expect(abs(p.y - s.nodes[end]!.frame.rect.midY) <= 0.25, "\(c.nodes[end]!.text)")
            }
        }
        #expect(rows == 9)
        // It follows its row when the row moves down the entity.
        let site = Base.node(c, "int site_id FK")
        let moved = Base.edit(c) { e in
            try! e.reorder(site, by: -1)
        }
        let t = Base.scene(moved)
        let line = try #require(t.relationships.first { $0.relationship.to == .topic(site) })
        #expect(abs(line.route!.points.last!.y - t.nodes[site]!.frame.rect.midY) <= 0.25)
    }

    /// Two columns of one entity: the entity's own loop, drawn as one from it to itself would be,
    /// with room kept for it.
    @Test func twoRowsOfOneBoxDrawItsLoop() throws {
        let c = RouteSamples.erColumns()
        let s = Base.scene(c)
        let r = try #require(s.relationships.first { $0.relationship.label == "manages" })
        let box = Base.node(c, "EMPLOYEE")
        #expect(r.route == nil && r.loopBox == box)
        #expect(
            Base.drawn(s, r).path == RelationshipGeometry.loop(r.relationship, on: s.nodes[box]!.frame.rect).path)
        // And follows it while it is dragged.
        let (a, b) = (s.rect(of: r.relationship.from)!, s.rect(of: r.relationship.to)!)
        let g = s.geometry(of: r, from: a.offsetBy(dx: 30, dy: 9), to: b.offsetBy(dx: 30, dy: 9))
        #expect(g.start.x == Base.drawn(s, r).start.x + 30 && g.start.y == Base.drawn(s, r).start.y + 9)
    }

    /// Folding an entity hides its columns, not their relationships: they are drawn to the entity,
    /// from the same end as before, and to their rows again when it is unfolded (D881).
    @Test func aFoldedEntityKeepsItsColumnsLines() throws {
        let c = RouteSamples.erColumns()
        let open = Base.scene(c)
        let employee = Base.node(c, "EMPLOYEE")
        let folded = Base.edit(c) { e in try! e.toggleFold(employee) }
        let s = Base.scene(folded)
        #expect(s.nodes[Base.node(c, "int manager_id FK")] == nil, "its columns are hidden")
        #expect(s.relationships.map(\.relationship.id) == open.relationships.map(\.relationship.id))
        #expect(s.relationships.map(\.relationship.to) == open.relationships.map(\.relationship.to))
        let box = s.nodes[employee]!.frame.rect
        for r in s.relationships {
            let ends = [r.relationship.from.topic!, r.relationship.to.topic!]
            let inside = ends.map { folded.compartmentOwners()[$0] == employee || $0 == employee }
            if inside == [true, true] {
                #expect(r.loopBox == employee)
                #expect(Base.drawn(s, r).path == RelationshipGeometry.loop(r.relationship, on: box).path)
            } else {
                let p = try #require(r.route?.points)
                for (isIn, at) in zip(inside, [p.first!, p.last!]) where isIn {
                    #expect((at.x == box.minX || at.x == box.maxX) && box.minY...box.maxY ~= at.y)
                }
            }
        }
        #expect(Self.covered(s, folded).hard.isEmpty)
        #expect(Base.scene(Base.edit(folded) { e in try! e.toggleFold(employee) }).relationships == open.relationships)
        // Elsewhere a folded topic still hides the lines to what is under it.
        var map = c
        map.type = .mindmap
        #expect(
            Base.scene(Base.edit(map) { e in try! e.toggleFold(employee) }).relationships.count < c.relationships.count)
    }

    /// Only a package that says so ends lines on rows.
    @Test func onlyRowTypesEndOnRows() {
        #expect(
            DiagramDescriptor.all.filter { $0.relationships.ports != nil }.map(\.type)
                == [RouteSamples.classType, RouteSamples.erType])
    }
}
