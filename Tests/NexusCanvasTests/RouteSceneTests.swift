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
    /// other line. Two lines that end on one row meet there, as they must.
    static func expectGate(_ name: String, _ c: Canvas, sourceLocation: SourceLocation = #_sourceLocation) {
        let s = scene(c)
        let isLoop: (SceneRelationship) -> Bool = { Self.isLoop($0) || $0.loopBox != nil }
        let lines = s.relationships.filter { !isLoop($0) }
        #expect(!lines.isEmpty, "\(name) has lines", sourceLocation: sourceLocation)
        let unrouted = lines.filter { $0.route == nil }.map(\.relationship.id)
        #expect(unrouted.isEmpty, "\(name): lines without a route: \(unrouted)", sourceLocation: sourceLocation)
        #expect(
            s.relationships.filter(isLoop).allSatisfy { $0.route == nil }, "\(name): loops",
            sourceLocation: sourceLocation)
        let owners = c.compartmentOwners()
        let title = DiagramCatalog.rootIsTitle(c.type) ? c.root : nil
        let boxes = s.order.filter { $0 != title && owners[$0] == nil }.map { ($0, s.nodes[$0]!.frame.rect) }
        var routes: [(id: String, route: Route, label: CGRect?)] = []
        var ends: [String: Set<NodeID>] = [:]
        var rows: [String: Set<NodeID>] = [:]
        for r in lines {
            let id = r.relationship.id
            let p = corners(drawn(s, r).path)
            #expect(isRightAngled(p), "\(name) \(id): \(p)", sourceLocation: sourceLocation)
            guard let route = r.route else { continue }
            routes.append((id, Route(points: p, startSide: route.startSide, endSide: route.endSide), nil))
            let topics = [r.relationship.from.topic!, r.relationship.to.topic!]
            ends[id] = Set(topics.map { owners[$0] ?? $0 })
            rows[id] = Set(topics.filter { owners[$0] != nil })
        }
        let report = RouteAudit.check(routes: routes, ends: ends, nodes: boxes)
        #expect(report.throughNodes.isEmpty, "\(name): \(report.throughNodes)", sourceLocation: sourceLocation)
        let shared = report.shared.filter { pair in
            let ids = pair.components(separatedBy: " + ")
            return rows[ids[0]]!.isDisjoint(with: rows[ids[1]]!)
        }
        #expect(shared.isEmpty, "\(name): \(shared)", sourceLocation: sourceLocation)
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
