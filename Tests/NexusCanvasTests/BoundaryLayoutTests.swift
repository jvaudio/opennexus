import CoreGraphics
import Foundation
import Testing

@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene
@testable import NexusTheme

/// Boundaries in a layout by ranks (OPN-400, D886): each box holds its own topics only, and two boxes
/// meet only where one is inside the other.
@MainActor
@Suite struct BoundaryLayoutTests {
    typealias Base = RouteSceneTests

    /// Each boundary's topics, by its id.
    static func topics(_ c: Canvas) -> [String: Set<NodeID>] {
        Dictionary(
            uniqueKeysWithValues: c.boundaries.map { b in
                (b.id, Set(b.nodes.flatMap { c.subtree($0, includeFolded: false) }))
            })
    }

    /// Topics in a boundary they don't belong to, the canvas's title among them, and boundaries that
    /// meet, neither holding all of the other's topics.
    static func faults(_ s: Scene, _ c: Canvas) -> [String] {
        let inside = topics(c)
        var out: [String] = []
        for (i, b) in s.boundaries.enumerated() {
            let own = inside[b.boundary.id]!
            for id in s.order where !own.contains(id) && s.nodes[id]!.frame.rect.intersects(b.rect) {
                out.append("\(c.nodes[id]!.text) is in \(b.boundary.title)")
            }
            for o in s.boundaries[(i + 1)...] where o.rect.intersects(b.rect) {
                let others = inside[o.boundary.id]!
                if own.isSubset(of: others) || others.isSubset(of: own) { continue }
                out.append("\(b.boundary.title) meets \(o.boundary.title)")
            }
        }
        return out
    }

    /// Whether any of `path`, a line of straight pieces and curves, is inside `rect`.
    static func passes(_ path: CGPath, _ rect: CGRect) -> Bool {
        var at = CGPoint.zero
        var hit = false
        func piece(_ b: CGPoint) {
            // The part of the piece inside, by each side in turn.
            var (from, to) = (CGFloat(0), CGFloat(1))
            for (a, d, low, high) in [
                (at.x, b.x - at.x, rect.minX, rect.maxX), (at.y, b.y - at.y, rect.minY, rect.maxY),
            ] {
                if d == 0 {
                    if a <= low || a >= high { to = -1 }
                } else {
                    from = max(from, min((low - a) / d, (high - a) / d))
                    to = min(to, max((low - a) / d, (high - a) / d))
                }
            }
            if from < to { hit = true }
            at = b
        }
        path.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: at = q[0]
            case .addLineToPoint: piece(q[0])
            case .addQuadCurveToPoint, .addCurveToPoint:
                let isCubic = e.pointee.type == .addCurveToPoint
                let (a, b, d) = (at, q[0], isCubic ? q[2] : q[1])
                let c = isCubic ? q[1] : b
                for i in 1...40 {
                    let t = CGFloat(i) / 40
                    let u = 1 - t
                    let w: [CGFloat] =
                        isCubic ? [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t] : [u * u, 2 * u * t, 0, t * t]
                    let x = w[0] * a.x + w[1] * b.x + w[2] * c.x + w[3] * d.x
                    let y = w[0] * a.y + w[1] * b.y + w[2] * c.y + w[3] * d.y
                    piece(CGPoint(x: x, y: y))
                }
            default: break
            }
        }
        return hit
    }

    /// How many times a line passes through a boundary neither of its ends is in.
    static func crossings(_ s: Scene, _ c: Canvas) -> Int {
        let inside = topics(c)
        var count = 0
        for r in s.relationships {
            guard let (from, to) = r.relationship.topics, s.rect(of: r.relationship.from) != nil,
                s.rect(of: r.relationship.to) != nil
            else { continue }
            let path = Base.drawn(s, r).path
            for b in s.boundaries where !inside[b.boundary.id]!.contains(from) && !inside[b.boundary.id]!.contains(to) {
                if passes(path, b.rect) { count += 1 }
            }
        }
        return count
    }

    /// A canvas of `type` with random topics, a few of them under others, and links between any of
    /// them; boundaries round some, some with more inside them, and topics in none.
    nonisolated static func random(_ type: DiagramType, _ state: inout UInt64) -> Canvas {
        func next(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(n))
        }
        var c = Canvas(id: "c1", title: "Random", type: type, rootText: "Random")
        var undo = UndoStack()
        let kinds = DiagramDescriptor[type].kit?.edgeKinds ?? []
        try! c.edit("Sample", undo: &undo) { e in
            var tops: [NodeID] = []
            var all: [NodeID] = []
            for i in 0..<(6 + next(15)) {
                let under = !tops.isEmpty && next(6) == 0 ? all[next(all.count)] : e.canvas.root
                let id = try e.addChild(of: under, text: String(repeating: "Name", count: 1 + next(3)) + " \(i)")
                all.append(id)
                if under == e.canvas.root { tops.append(id) }
            }
            func link(_ a: NodeID, _ b: NodeID) {
                let r = e.connect(a, to: b, label: ["", "", "uses", "sends mail with"][next(4)])
                guard let kind = kinds.isEmpty ? nil : kinds[next(kinds.count)] else { return }
                e.updateRelationship(r) {
                    $0.kind = kind.id
                    kind.apply(to: &$0)
                }
            }
            for i in 1..<all.count where next(5) > 0 { link(all[next(i)], all[i]) }
            for _ in 0..<next(all.count / 2 + 1) {
                let (a, b) = (all[next(all.count)], all[next(all.count)])
                if a != b { link(a, b) }
            }
            var number = 0
            func surround(_ topics: [NodeID]) throws {
                number += 1
                let b = try e.addBoundary(around: topics, title: next(4) == 0 ? "" : "Boundary \(number)")
                let meaning = ["zone", "subnet", "group"][next(3)]
                e.updateBoundary(b) { $0.meaning = meaning }
                guard topics.count > 1, next(2) == 0 else { return }
                let some = topics.filter { _ in next(2) == 0 }
                if !some.isEmpty { try surround(some) }
            }
            // Which each is in, the first being none.
            let groups = 2 + next(4)
            var members: [[NodeID]] = Array(repeating: [], count: groups)
            for id in tops { members[next(groups)].append(id) }
            for topics in members.dropFirst() where !topics.isEmpty { try surround(topics) }
        }
        return c
    }

    /// Any diagram laid out in ranks but a swimlane, whose lanes place its topics.
    nonisolated static let types: [DiagramType] = [
        "c4Diagram", "networkDiagram", .architecture, .threatModel, .dfd, .flowchart, "stateDiagram", "classDiagram",
    ]

    /// 300 seeded C4 and network diagrams, and 60 of each other type.
    @Test(arguments: types) func aBoundaryHoldsOnlyItsOwn(_ type: DiagramType) {
        var state: UInt64 = 400
        let count = type == "c4Diagram" || type == "networkDiagram" ? 300 : 60
        var (nested, loose) = (0, 0)
        var wrong: [String] = []
        for i in 0..<count {
            let c = Self.random(type, &state)
            let s = Base.scene(c)
            let faults = Self.faults(s, c)
            if !faults.isEmpty { wrong.append("\(i): \(faults)") }
            if s.boundaries.contains(where: { $0.level > 0 }) { nested += 1 }
            let held = Self.topics(c).values.reduce(into: Set<NodeID>()) { $0.formUnion($1) }
            if c.nodes.count - 1 > held.count { loose += 1 }
        }
        print(
            "boundaries: \(type.rawValue), \(wrong.count) of \(count) wrong; \(nested) with one in another, "
                + "\(loose) with topics in none")
        #expect(wrong.count == 0, "\(type.rawValue), \(wrong.count) of \(count), the first: \(wrong.first ?? "")")
        #expect(nested > count / 3 && loose > count / 2)
    }

    /// A laptop beside a router isn't in the router's zone, though the zone's servers stand under it
    /// (OPN-415).
    @Test func aDeviceStandsOutsideAZoneItIsNotIn() throws {
        let c = RouteSamples.zonedNetwork()
        let s = Base.scene(c)
        let zone = try #require(s.boundaries.first).rect
        #expect(!s.nodes[Base.node(c, "Laptop")]!.frame.rect.intersects(zone))
        for name in ["Router", "Web server", "Mail server"] {
            #expect(zone.contains(s.nodes[Base.node(c, name)]!.frame.rect), "\(name)")
        }
        #expect(Self.faults(s, c).isEmpty)
    }

    /// A system inside an enterprise keeps its place in it, with the customer outside both.
    @Test func nestedBoundariesStayNested() throws {
        let c = RouteSamples.c4Boundaries()
        let s = Base.scene(c)
        #expect(Self.faults(s, c).isEmpty, "\(Self.faults(s, c))")
        let bank = try #require(s.boundaries.first { $0.boundary.title == "Big Bank" })
        let system = try #require(s.boundaries.first { $0.boundary.title == "Internet banking" })
        #expect(bank.level == 1 && system.level == 0 && bank.rect.contains(system.rect))
        #expect(!bank.rect.intersects(s.nodes[Base.node(c, "Customer")]!.frame.rect))
        #expect(!system.rect.intersects(s.nodes[Base.node(c, "Mainframe")]!.frame.rect))
    }

    /// A diagram whose boundaries are apart already is laid out as it is without them.
    @Test func whatIsApartStays() {
        for (name, c) in [("architecture", TechSamples.architecture()), ("data flow", TechSamples.dfd())] {
            let s = Base.scene(c)
            #expect(Self.faults(s, c).isEmpty, "\(name)")
            let input = SceneBuilder(measurer: NodeMeasurer()).techInput(
                c, sizes: s.nodes.mapValues(\.frame.size), included: s.order.filter { $0 != c.root },
                parents: c.parentMap(), env: StyleEnvironment(theme: .classic, canvasStyle: c.style),
                types: s.nodeTypes)
            var without = input.graph.options
            #expect(without.boundaries.count == c.boundaries.count, "\(name)")
            without.boundaries = []
            let plain = GraphLayout.layout(
                nodes: input.graph.sizes, order: input.graph.order, edges: input.graph.edges, options: without)
            #expect(plain.frames.allSatisfy { s.nodes[$0.key]?.frame.rect == $0.value.rect }, "\(name)")
        }
    }

    /// Two boundaries that share a topic, neither holding the other's, can't both be kept apart: the
    /// larger is, and nothing goes wrong.
    @Test func boundariesThatShareATopicAreLaidOut() {
        var c = RouteSamples.c4()
        c = Base.edit(c) { e in
            for names in [["API", "Database", "Mainframe"], ["API", "Mail system"]] {
                _ = try! e.addBoundary(around: names.map { Base.node(e.canvas, $0) }, title: names[1])
            }
        }
        let s = Base.scene(c)
        #expect(s.boundaries.count == 2)
        #expect(Self.faults(s, c).allSatisfy { $0.contains("Mail system") }, "\(Self.faults(s, c))")
    }
}
