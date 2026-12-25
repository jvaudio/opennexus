import CoreGraphics
import Foundation
import Testing

@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene
@testable import NexusTheme

/// OPN-204: on a type whose package names a router (class, entity relationship and state
/// diagrams, D778) the scene draws its lines along routes round the topics. The canvas, SVG
/// and drags are `RouteDrawingTests`'s.
@MainActor
@Suite struct RouteSceneTests {
    static func scene(_ c: Canvas, view: SceneViewState = SceneViewState()) -> Scene {
        SceneBuilder(measurer: NodeMeasurer())
            .build(c, env: StyleEnvironment(theme: .classic, canvasStyle: c.style), view: view)
    }

    static func edit(_ c: Canvas, _ body: (inout CanvasEditor) -> Void) -> Canvas {
        var c = c
        var undo = UndoStack()
        c.edit("Test", undo: &undo) { body(&$0) }
        return c
    }

    static func node(_ c: Canvas, _ text: String) -> NodeID { c.nodes.first { $0.value.text == text }!.key }

    /// The relationship between two topics, by their texts.
    static func line(_ s: Scene, _ c: Canvas, _ from: String, _ to: String) throws -> SceneRelationship {
        try #require(
            s.relationships.first {
                $0.relationship.from == .topic(node(c, from)) && $0.relationship.to == .topic(node(c, to))
            }, "\(from) to \(to)")
    }

    static func drawn(_ s: Scene, _ r: SceneRelationship) -> RelationshipGeometry.Result {
        s.geometry(of: r, from: s.rect(of: r.relationship.from)!, to: s.rect(of: r.relationship.to)!)
    }

    static func corners(_ path: CGPath) -> [CGPoint] {
        var out: [CGPoint] = []
        path.applyWithBlock { e in
            switch e.pointee.type {
            case .moveToPoint, .addLineToPoint: out.append(e.pointee.points[0])
            default: break
            }
        }
        return out
    }

    static func isRightAngled(_ p: [CGPoint]) -> Bool {
        p.count >= 2 && zip(p, p.dropFirst()).allSatisfy { ($0.x == $1.x) != ($0.y == $1.y) }
    }

    /// A line from a topic to itself, which is drawn as a loop and not routed.
    static func isLoop(_ r: SceneRelationship) -> Bool { r.relationship.from == r.relationship.to }

    // MARK: Every line

    /// The routing gate (OPN-147): every line but a loop has a route (D779: one without would be
    /// drawn as an elbow; there are none), and what is drawn goes through no box and on top of no
    /// other line. A label covers no box, label or cap, and is on its line (D881).
    static func expectGate(_ name: String, _ c: Canvas, sourceLocation: SourceLocation = #_sourceLocation) {
        let faults = gateFaults(scene(c), c)
        #expect(faults.isEmpty, "\(name): \(faults)", sourceLocation: sourceLocation)
    }

    /// What the gate has against a scene of `c`. Two exceptions, both for ends on rows: the
    /// stretch where two lines meet at one row (`shareMoreThanARow`), and a line from a box to
    /// itself through its rows, which is a loop.
    static func gateFaults(_ s: Scene, _ c: Canvas) -> [String] {
        var faults: [String] = []
        let isLoop: (SceneRelationship) -> Bool = { Self.isLoop($0) || $0.loopBox != nil }
        let lines = s.relationships.filter { !isLoop($0) }
        if lines.isEmpty { faults.append("it has no lines") }
        for r in s.relationships where isLoop(r) == (r.route != nil) {
            faults.append("\(r.relationship.id) is \(isLoop(r) ? "a loop with" : "without") a route")
        }
        let owners = c.compartmentOwners()
        let title = DiagramCatalog.rootIsTitle(c.type) ? c.root : nil
        let boxes = s.order.filter { $0 != title && owners[$0] == nil }.map { ($0, s.nodes[$0]!.frame.rect) }
        var routes: [(id: String, route: Route, label: CGRect?)] = []
        var ends: [String: Set<NodeID>] = [:]
        var drawn: [String: RowedLine] = [:]
        for r in lines {
            let id = r.relationship.id
            let p = corners(Self.drawn(s, r).path)
            if !isRightAngled(p) { faults.append("\(id) isn't right-angled: \(p)") }
            guard let route = r.route else { continue }
            routes.append((id, Route(points: p, startSide: route.startSide, endSide: route.endSide), nil))
            let (from, to) = (r.relationship.from.topic!, r.relationship.to.topic!)
            ends[id] = [owners[from] ?? from, owners[to] ?? to]
            drawn[id] = RowedLine(
                points: p, fromRow: owners[from] == nil ? nil : from, toRow: owners[to] == nil ? nil : to)
        }
        let report = RouteAudit.check(routes: routes, ends: ends, nodes: boxes)
        faults += report.throughNodes.map { "through a box: \($0)" }
        faults += Set(report.shared).sorted().filter { pair in
            let ids = pair.components(separatedBy: " + ")
            return shareMoreThanARow(drawn[ids[0]]!, drawn[ids[1]]!)
        }.map { "on one another: \($0)" }
        faults += RouteLabelSceneTests.covered(s, c).hard.map { "label \($0)" }
        return faults
    }

    /// A line as drawn, and the rows it ends on.
    struct RowedLine {
        var points: [CGPoint]
        var fromRow: NodeID?
        var toRow: NodeID?

        /// The rows segment `i` leads to: the first one's, the last one's, both of a straight line.
        func rows(_ i: Int) -> Set<NodeID> {
            Set([i == 0 ? fromRow : nil, i == points.count - 2 ? toRow : nil].compactMap(\.self))
        }
    }

    /// Whether two lines lie on each other anywhere but on the segments that end on a row they
    /// have in common, where they must meet. As close, and for as long, as `RouteAudit` counts.
    static func shareMoreThanARow(_ a: RowedLine, _ b: RowedLine) -> Bool {
        for (i, (a0, a1)) in zip(a.points, a.points.dropFirst()).enumerated() {
            for (j, (b0, b1)) in zip(b.points, b.points.dropFirst()).enumerated() {
                guard (a0.y == a1.y) == (b0.y == b1.y), a.rows(i).isDisjoint(with: b.rows(j)) else { continue }
                let across = a0.y == a1.y
                func at(_ p: CGPoint) -> CGFloat { across ? p.y : p.x }
                func along(_ p: CGPoint) -> CGFloat { across ? p.x : p.y }
                let overlap =
                    min(max(along(a0), along(a1)), max(along(b0), along(b1)))
                    - max(min(along(a0), along(a1)), min(along(b0), along(b1)))
                if abs(at(a0) - at(b0)) <= 0.25 && overlap > 0.5 { return true }
            }
        }
        return false
    }

    /// Two lines from one row meet on it and part: on one track after that, they fail the gate.
    @Test func theGateRefusesOneTrackForTwoLinesOfARow() throws {
        let c = RouteSamples.erColumns()
        var s = Self.scene(c)
        #expect(Self.gateFaults(s, c).isEmpty)
        func at(_ label: String) throws -> Int {
            try #require(s.relationships.firstIndex { $0.relationship.label == label })
        }
        let (wears, paid) = (try at("wears"), try at("is paid by"))
        #expect(s.relationships[wears].relationship.from == s.relationships[paid].relationship.from, "one row")
        // Both out of the row by 20, then 200 along one track, then on 20 and 40 more.
        let row = try #require(s.relationships[wears].route?.points.first)
        func points(_ on: CGFloat, _ down: CGFloat) -> [CGPoint] {
            let x = row.x + 20
            return [
                row, CGPoint(x: x, y: row.y), CGPoint(x: x, y: row.y + down), CGPoint(x: x + on, y: row.y + down),
            ]
        }
        func shared() -> [String] { Self.gateFaults(s, c).filter { $0.hasPrefix("on one another") } }
        s.relationships[wears].route?.points = points(20, 200)
        s.relationships[paid].route?.points = points(40, 230)
        #expect(shared().count == 1, "a track in common: \(shared())")
        // Up and down from the row they share its own stretch only.
        s.relationships[paid].route?.points = points(40, -230)
        #expect(shared().isEmpty, "\(shared())")
        // Which two lines that end on different rows may not.
        s.relationships[paid].relationship.from = .topic(Self.node(c, "string name"))
        #expect(shared().count == 1, "\(shared())")
    }

    /// A label over a box, another label or a cap fails the gate, on every routed type.
    @Test func theGateRefusesALabelOverSomething() throws {
        for (name, c) in RouteLabelSceneTests.samples + [("c4Diagram", RouteSamples.c4())] {
            let s = Self.scene(c)
            #expect(Self.gateFaults(s, c).isEmpty, "\(name)")
            let labelled = s.relationships.indices.filter { s.relationships[$0].route?.label != nil }
            let (i, j) = (labelled[0], labelled[1])
            let box = try #require(c.nodes[c.root]!.children.first.flatMap { s.nodes[$0]?.frame.rect })
            let other = try #require(s.relationships[j].route?.label)
            let cap = try #require(RouteLabelSceneTests.caps(s, s.relationships[j]).first)
            for (what, at, says) in [
                ("a box", CGPoint(x: box.midX, y: box.midY), " on \(c.nodes[c.nodes[c.root]!.children[0]]!.text)"),
                ("a label", other, " on “\(s.relationships[j].relationship.label)”"),
                ("a cap", CGPoint(x: cap.midX, y: cap.midY), " on a cap of \(s.relationships[j].relationship.id)"),
            ] {
                var moved = s
                moved.relationships[i].route?.label = at
                let faults = Self.gateFaults(moved, c)
                #expect(faults.contains { $0.hasPrefix("label ") && $0.hasSuffix(says) }, "\(name), \(what): \(faults)")
            }
        }
    }

    /// The gate on a sample of every routed type, and one with ends on rows.
    @Test func aRoutedTypesLinesAvoidItsTopics() {
        let samples = RouteSamples.all + [("erColumns", RouteSamples.erColumns()), ("c4Diagram", RouteSamples.c4())]
        for (name, c) in samples { Self.expectGate(name, c) }
        let routed = Set(DiagramDescriptor.all.filter { $0.relationships.router != nil }.map(\.type))
        #expect(routed == Set(samples.map(\.canvas.type)), "a type with a router needs a sample here")
    }

    /// Lines stop short of their topics' edges, 4 points at the start and 6 at the end, as an
    /// elbow does, and meet them head on. A diamond's edge is inside its box
    /// (`RouteLabelSceneTests.aDiamondsLinesReachIt`).
    @Test func linesStopShortOfTheirEdges() throws {
        for (name, c) in RouteSamples.all {
            let s = Self.scene(c)
            for r in s.relationships {
                guard let route = r.route else { continue }
                let g = Self.drawn(s, r)
                let a = s.rect(of: r.relationship.from)!
                let b = s.rect(of: r.relationship.to)!
                let out: CGFloat = route.startSide == .right ? 1 : -1
                #expect(route.startSide == .right || route.startSide == .left, "\(name)")
                #expect(
                    abs(g.start.x - ((out > 0 ? a.maxX : a.minX) + (4 - route.startInset) * out)) < 0.01, "\(name)")
                let back: CGFloat = route.endSide == .right ? 1 : -1
                #expect(
                    abs(g.end.x - ((back > 0 ? b.maxX : b.minX) + (6 - route.endInset) * back)) < 0.01, "\(name)")
                #expect(a.minY...a.maxY ~= g.start.y && b.minY...b.maxY ~= g.end.y, "\(name)")
            }
        }
    }

    /// Against the flow, a class diagram's line goes straight back and a state machine's loops
    /// round: out ahead of its state and in from behind (D781).
    @Test func thePackageSaysHowLinesGoBack() throws {
        let classes = RouteSamples.classDiagram()
        let back = try #require(try Self.line(Self.scene(classes), classes, "Book", "Item").route)
        #expect(back.startSide == .left && back.endSide == .right)
        let states = RouteSamples.stateDiagram()
        let round = try #require(try Self.line(Self.scene(states), states, "Paid?", "Cart").route)
        #expect(round.startSide == .right && round.endSide == .left)
    }

    // MARK: Which lines

    /// Straight, Zigzag and Curved are the person's choice on every routed type (D865).
    @Test func aStraightLineChosenByHandStaysStraight() throws {
        for (line, sample) in ["straight", "zigzag", "curved"].flatMap({ l in RouteSamples.all.map { (l, $0.canvas) } })
        {
            var c = sample
            let id = c.relationships[1].id
            c = Self.edit(c) { e in e.updateRelationship(id) { $0.line = line } }
            let s = Self.scene(c)
            let r = try #require(s.relationships.first { $0.relationship.id == id })
            #expect(r.route == nil && r.relationship.line == line)
            let (a, b) = (s.rect(of: r.relationship.from)!, s.rect(of: r.relationship.to)!)
            let obstacles = s.topicFrames.filter { !$0.intersects(a) && !$0.intersects(b) }
            #expect(
                Self.drawn(s, r).path
                    == RelationshipGeometry.make(r.relationship, from: a, to: b, obstacles: obstacles).path)
            let others = c.relationships.filter { $0.from != $0.to }.count - 1
            #expect(s.relationships.filter { $0.route != nil }.count == others, "\(line): the others are routed")
        }
    }

    /// A line nobody gave a style is its type's: an elbow, and so routed, on these types and a
    /// curve elsewhere; the canvas's own default comes before the type's (D865).
    @Test func aLineWithNoStyleTakesItsTypes() throws {
        func made(_ type: DiagramType, canvasLine: String? = nil) -> Canvas {
            var c = Canvas(id: "c1", title: "Two", type: type, rootText: "Two")
            c.style.elements.relationship.line = canvasLine
            return Self.edit(c) { e in
                let a = try! e.addChild(of: e.canvas.root, text: "A")
                let b = try! e.addChild(of: e.canvas.root, text: "B")
                e.connect(a, to: b)
            }
        }
        for type in [RouteSamples.classType, RouteSamples.erType, RouteSamples.stateType] {
            let c = made(type)
            #expect(c.relationships[0].line == "elbow", "\(type.rawValue)")
            #expect(Self.scene(c).relationships[0].route != nil, "\(type.rawValue)")
            #expect(made(type, canvasLine: "straight").relationships[0].line == "straight")
            // A file that leaves the line out.
            func reread(_ change: (inout [String: JSONValue]) -> Void) throws -> String {
                var o = try #require(c.json.objectValue)
                var r = try #require(o["relationships"]?.arrayValue?.first?.objectValue)
                change(&r)
                o["relationships"] = .array([.object(r)])
                return try Canvas(json: .object(o), path: "canvas").relationships[0].line
            }
            #expect(try reread { $0["line"] = nil } == "elbow", "\(type.rawValue)")
            #expect(try reread { $0["line"] = "curved" } == "curved", "\(type.rawValue)")
        }
        for type in [DiagramType.mindmap, .architecture, .flowchart] {
            #expect(made(type).relationships[0].line == "curved", "\(type.rawValue)")
        }
    }

    @Test func aBentCurveStaysCurved() throws {
        var c = RouteSamples.stateDiagram()
        let id = c.relationships[1].id
        #expect(Self.scene(c).relationships.first { $0.relationship.id == id }?.route != nil)
        c = Self.edit(c) { e in
            e.updateRelationship(id) {
                $0.line = "curved"
                $0.bend = CanvasPoint(x: 10, y: 40)
            }
        }
        let s = Self.scene(c)
        let r = try #require(s.relationships.first { $0.relationship.id == id })
        #expect(r.route == nil)
        #expect(Self.corners(Self.drawn(s, r).path).count == 1, "one curve from its start")
    }

    /// An end on a boundary or a zone, and a line from a topic to itself, are drawn as they were
    /// (D779).
    @Test func anEndOnAZoneKeepsTodaysLine() throws {
        var c = RouteSamples.stateDiagram()
        let paying = Self.node(c, "Paying")
        let packing = Self.node(c, "Packing")
        c = Self.edit(c) { e in
            let b = try! e.addBoundary(around: [packing], title: "Warehouse")
            let z = e.addZone(title: "Notes", origin: CanvasPoint(x: 0, y: 600))
            e.connect(.topic(paying), to: .boundary(b))
            e.connect(.zone(z), to: .topic(paying))
        }
        let s = Self.scene(c)
        for r in s.relationships.suffix(2) {
            #expect(r.route == nil)
            let (a, b) = (s.rect(of: r.relationship.from)!, s.rect(of: r.relationship.to)!)
            let obstacles = s.topicFrames.filter { !$0.intersects(a) && !$0.intersects(b) }
            #expect(
                Self.drawn(s, r).path
                    == RelationshipGeometry.make(r.relationship, from: a, to: b, obstacles: obstacles).path)
        }
        #expect(
            s.relationships.filter { $0.route != nil }.count == c.relationships.filter { $0.from != $0.to }.count - 2)
    }

    /// A line stored with an end on a member is its box's: ranked by it, and drawn to its edge.
    @Test func aMembersEdgeUsesItsBox() throws {
        var c = RouteSamples.classDiagram()
        let member = Self.node(c, "+ minutes: int")
        let film = Self.node(c, "Film")
        let loan = Self.node(c, "Loan")
        c = Self.edit(c) { e in
            let r = e.connect(member, to: loan)
            e.updateRelationship(r) { $0.line = "elbow" }
            // And one inside a box, which has nowhere to go round.
            let inside = e.connect(member, to: film)
            e.updateRelationship(inside) { $0.line = "elbow" }
        }
        let s = Self.scene(c)
        let r = try #require(s.relationships.first { $0.relationship.from == .topic(member) })
        let start = try #require(r.route?.points.first)
        let box = s.nodes[film]!.frame.rect
        #expect((start.x == box.minX || start.x == box.maxX) && box.minY...box.maxY ~= start.y)
        #expect(s.relationships.last?.route == nil)
    }

    /// No other type's lines change: none has a route, whatever its lines are.
    @Test func onlyATypeWithARouterIsRouted() {
        let routed = DiagramDescriptor.all.filter { $0.relationships.router != nil }.map(\.type)
        #expect(routed == [RouteSamples.classType, RouteSamples.erType, RouteSamples.stateType, "c4Diagram"])
        let others = [
            TechSamples.flowchart(), TechSamples.swimlane(), TechSamples.dfd(), TechSamples.threatModel(),
            TechSamples.architecture(), TechSamples.sequence(),
        ]
        for c in others {
            let s = Self.scene(c)
            #expect(!s.relationships.isEmpty && s.relationships.allSatisfy { $0.route == nil }, "\(c.type.rawValue)")
        }
        var map = RouteSamples.classDiagram()
        map.type = .mindmap
        #expect(Self.scene(map).relationships.allSatisfy { $0.route == nil }, "a mind map")
    }

    /// Without a route a line is today's elbow (D779).
    @Test func anEdgeWithNoRouteIsAnElbow() throws {
        let c = RouteSamples.classDiagram()
        let s = Self.scene(c)
        var r = try #require(s.relationships.first)
        r.route = nil
        let (a, b) = (s.rect(of: r.relationship.from)!, s.rect(of: r.relationship.to)!)
        #expect(r.relationship.line == "elbow")
        #expect(Self.drawn(s, r).path == RelationshipGeometry.make(r.relationship, from: a, to: b).path)
        #expect(Self.isRightAngled(Self.corners(Self.drawn(s, r).path)))
    }

    // MARK: Loops

    /// A transition from a state to itself is the same loop as before, and lines keep off it
    /// and its label.
    @Test func linesKeepOffLoops() throws {
        // Two loops on a state in the middle rank, and a line that passes it.
        var c = RouteSamples.build(
            "Loops", RouteSamples.stateType, [("A", []), ("B", []), ("C", [])],
            [
                ("A", "B", "transition", ""), ("B", "C", "transition", ""), ("A", "C", "transition", "skip"),
                ("C", "A", "transition", "again"),
            ])
        let b = Self.node(c, "B")
        let near = Self.scene(c)
        c = Self.edit(c) { e in
            for label in ["tick", "tock"] {
                let r = e.connect(b, to: b, label: label)
                e.updateRelationship(r) { $0.labelStyle = "plain" }
            }
        }
        let s = Self.scene(c)
        let box = s.nodes[b]!.frame.rect
        let loops = s.relationships.filter(Self.isLoop)
        #expect(loops.count == 2)
        for (i, l) in loops.enumerated() {
            let g = Self.drawn(s, l)
            #expect(g.path == RelationshipGeometry.loop(l.relationship, on: box, place: i).path)
            let chip = s.labelRect(of: l, g, size: Scene.labelSize(l.relationship))
            let taken = g.path.boundingBoxOfPath.union(chip)
            for r in s.relationships where !Self.isLoop(r) {
                let p = try #require(r.route?.points)
                for (a, b) in zip(p, p.dropFirst()) {
                    let segment = CGRect(
                        x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                    #expect(!taken.intersects(segment.insetBy(dx: -1, dy: -1)), "\(r.relationship.id) and loop \(i)")
                }
            }
        }
        #expect(near.nodes[b]?.frame == s.nodes[b]?.frame, "the loops move nothing")
    }

    /// Several loops on one state, over it and under it, and lines on the same sides of it:
    /// passing it both ways, and into and out of it.
    @Test func manyLoopsAndLinesShareAState() throws {
        for count in [3, 5] {
            var lines = [
                ("A", "B", "transition", "go"), ("B", "C", "transition", ""), ("A", "C", "transition", "skip"),
                ("C", "A", "transition", "again"), ("A", "C", "transition", ""), ("C", "B", "transition", "back"),
            ]
            for i in 0..<count { lines.append(("B", "B", "transition", "loop \(i)")) }
            let c = RouteSamples.build(
                "Loops", RouteSamples.stateType, [("A", []), ("B", []), ("C", [])], lines)
            let s = Self.scene(c)
            let loops = s.relationships.filter(Self.isLoop)
            let routed = s.relationships.filter { $0.route != nil }
            #expect(loops.count == count && routed.count == 6)
            for (i, l) in loops.enumerated() {
                let g = Self.drawn(s, l)
                let box = s.rect(of: l.relationship.from)!
                #expect(g.path == RelationshipGeometry.loop(l.relationship, on: box, place: i).path)
                let taken = g.path.boundingBoxOfPath
                for r in routed {
                    let p = try #require(r.route?.points)
                    for (a, b) in zip(p, p.dropFirst()) {
                        let segment = CGRect(
                            x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
                        #expect(
                            !taken.intersects(segment.insetBy(dx: -1, dy: -1)),
                            "\(count) loops: \(r.relationship.id) and loop \(i)")
                    }
                }
            }
            #expect(
                Set(loops.map { "\(Self.drawn(s, $0).path.boundingBoxOfPath)" }).count == count, "each its own loop")
        }
    }

    // MARK: Bounds, moves, exports

    @Test func boundsHoldEveryRoute() {
        for (name, c) in RouteSamples.all {
            let s = Self.scene(c)
            let bounds = s.bounds.insetBy(dx: -0.01, dy: -0.01)
            for r in s.relationships {
                let g = Self.drawn(s, r)
                #expect(bounds.contains(g.path.boundingBoxOfPath), "\(name) \(r.relationship.id)")
                guard !r.relationship.label.isEmpty else { continue }
                #expect(bounds.contains(s.labelRect(of: r, g, size: Scene.labelSize(r.relationship))), "\(name)")
            }
            let title = s.nodes[c.root]!.frame.rect
            for r in s.relationships { #expect((r.route?.bounds.minY ?? .infinity) > title.maxY, "\(name)") }
        }
    }

    /// While a topic is dragged its lines follow it at right angles, each end where its topic's
    /// edge is, and the far end where it was.
    @Test func aDraggedNodeKeepsRightAngles() {
        for (name, c) in RouteSamples.all {
            let s = Self.scene(c)
            for r in s.relationships where r.route != nil {
                let a = s.rect(of: r.relationship.from)!
                let b = s.rect(of: r.relationship.to)!
                let still = Self.drawn(s, r)
                for d in [CGVector(dx: 40, dy: 25), CGVector(dx: -300, dy: 0), CGVector(dx: 0, dy: -17.5)] {
                    let from = s.geometry(of: r, from: a.offsetBy(dx: d.dx, dy: d.dy), to: b)
                    let to = s.geometry(of: r, from: a, to: b.offsetBy(dx: d.dx, dy: d.dy))
                    for g in [from, to] {
                        let p = Self.corners(g.path)
                        #expect(
                            zip(p, p.dropFirst()).allSatisfy { abs($0.x - $1.x) < 0.01 || abs($0.y - $1.y) < 0.01 },
                            "\(name) \(r.relationship.id) \(d): \(p)")
                    }
                    #expect(abs(from.start.y - still.start.y - d.dy) < 0.01 && from.end.y == still.end.y, "\(name)")
                    #expect(abs(to.end.y - still.end.y - d.dy) < 0.01 && to.start.y == still.start.y, "\(name)")
                }
                let both = s.geometry(of: r, from: a.offsetBy(dx: 9, dy: 9), to: b.offsetBy(dx: 9, dy: 9))
                #expect(Self.corners(both.path).count == Self.corners(still.path).count, "moved whole")
            }
        }
    }

    @Test func aBranchExportKeepsTheFullLayoutsRoutes() throws {
        let c = RouteSamples.classDiagram()
        let full = Self.scene(c)
        var view = SceneViewState()
        view.isolate = Set(["Item", "Book", "Film"].flatMap { c.subtree(Self.node(c, $0)) })
        let part = Self.scene(c, view: view)
        #expect(part.relationships.count == 3)
        for r in part.relationships {
            let whole = try #require(full.relationships.first { $0.relationship.id == r.relationship.id })
            #expect(r.route != nil && r.route == whole.route)
            #expect(Self.drawn(part, r).path == Self.drawn(full, whole).path)
        }
    }

    @Test func twoBuildsGiveTheSameRoutes() {
        for (name, c) in RouteSamples.all {
            let (a, b) = (Self.scene(c), Self.scene(c))
            #expect(a.relationships == b.relationships, "\(name)")
            #expect(a.nodes.mapValues(\.frame) == b.nodes.mapValues(\.frame), "\(name)")
        }
    }

    // MARK: Caps and labels

    static let caps = [
        "none", "arrow", "filled-arrow", "triangle", "diamond", "filled-diamond", "dot", "open-dot", "bar",
        "crows-foot", "square", "exactly-one", "zero-or-one", "one-or-more", "zero-or-more",
    ]

    /// Each cap fits on the straight run its line keeps, with a little of the line beyond it:
    /// no track lies nearer a topic than that.
    @Test func capsFitInTheirStub() throws {
        for cap in Self.caps {
            for width in [1, 1.5, 3, 6] as [Double] {
                var r = Relationship(id: "r1", from: "a", to: "b")
                r.ends = [cap, cap]
                r.width = width
                let length = RelationshipGeometry.capLength(cap, width: CGFloat(width))
                if let path = RelationshipGeometry.cap(cap, at: .zero, angle: 0, width: CGFloat(width)).0 {
                    #expect(length + path.boundingBoxOfPath.minX >= CGFloat(width) / 2 - 0.01, "\(cap) \(width)")
                }
                #expect(RelationshipGeometry.stub(r) >= max(16, length + 10), "\(cap) \(width)")
            }
        }
        for (name, c) in RouteSamples.all {
            let s = Self.scene(c)
            for r in s.relationships {
                guard let p = r.route?.points else { continue }
                let need = RelationshipGeometry.stub(r.relationship)
                #expect(abs(p[0].x - p[1].x) >= need && abs(p[p.count - 1].x - p[p.count - 2].x) >= need, "\(name)")
            }
        }
    }

    /// Caps lie along the line's first and last segments, pointing at the topics.
    @Test func capsPointAlongTheLine() {
        for (name, c) in RouteSamples.all {
            let s = Self.scene(c)
            for r in s.relationships where r.route != nil {
                let g = Self.drawn(s, r)
                let p = Self.corners(g.path)
                for (tip, angle, next) in [(g.start, g.startAngle, p[1]), (g.end, g.endAngle, p[p.count - 2])] {
                    guard let cap = RelationshipGeometry.cap("filled-arrow", at: tip, angle: angle, width: 1.5).0 else {
                        continue
                    }
                    let box = cap.boundingBoxOfPath
                    // From the tip back along the segment, and centred on it.
                    #expect(abs(box.midY - tip.y) < 0.01, "\(name)")
                    #expect(next.x > tip.x ? abs(box.minX - tip.x) < 0.01 : abs(box.maxX - tip.x) < 0.01, "\(name)")
                }
            }
        }
    }

    /// A label with nothing in its way sits on its line, at the start, the middle or the end.
    @Test func labelsSitOnTheirLine() throws {
        for (position, t) in [("start", 0.22), ("middle", 0.5), ("end", 0.78)] as [(String, CGFloat)] {
            var c = RouteSamples.build(
                "Two", RouteSamples.classType, [("A", []), ("B", []), ("C", [])],
                [("A", "B", "association", "to"), ("A", "C", "association", "")])
            let id = c.relationships[0].id
            c = Self.edit(c) { e in e.updateRelationship(id) { $0.labelPosition = position } }
            let s = Self.scene(c)
            let r = try #require(s.relationships.first)
            let g = Self.drawn(s, r)
            let p = Self.corners(g.path)
            let chip = s.labelRect(of: r, g, size: Scene.labelSize(r.relationship))
            let middle = CGPoint(x: chip.midX, y: chip.midY)
            #expect(RelationshipGeometry.distance(from: middle, to: g.path) < 0.01, "\(position)")
            // Before the turn at the start, after it at the end, and clear of both ends.
            #expect(p.count == 4 && chip.minX > p[0].x + 10 && chip.maxX < p[3].x - 10, "\(position)")
            if t < 0.5 { #expect(middle.y == p[0].y && chip.maxX < p[1].x) }
            if t > 0.5 { #expect(middle.y == p[3].y && chip.minX > p[2].x) }
        }
    }
}
