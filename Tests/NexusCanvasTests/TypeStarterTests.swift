import CoreGraphics
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange
@testable import NexusLayout
@testable import NexusScene

/// The starters of the five types that came with the type kit (OPN-143): class, entity
/// relationship, state machine, network and C4. What a person opens has no line through a
/// topic or the canvas's title, no two lines on each other and no label over a topic, the title,
/// a label, a cap or a line; and its Mermaid reads back as the same diagram. The rules every
/// starter keeps are `StarterContentTests`'s.
@MainActor
@Suite struct TypeStarterTests {
    typealias Base = RouteSceneTests

    nonisolated static let types: [DiagramType] = [
        "classDiagram", "erDiagram", "stateDiagram", "networkDiagram", "c4Diagram",
    ]

    /// Three or more a type, or the test that asks says so.
    static func starters(_ type: DiagramType) throws -> [(id: String, canvas: Canvas)] {
        let all = StarterLibrary.templates.filter { $0.type == type }
        try #require(all.count >= 3, "\(type.rawValue) has \(all.count) starters")
        return all.map { ($0.id, $0.document().orderedCanvases[0]) }
    }

    /// The boxes lines go round, the canvas's title among them: every topic but the rows inside a box.
    static func boxes(_ s: Scene, _ c: Canvas) -> [(NodeID, CGRect)] {
        let owners = c.compartmentOwners()
        return s.order.filter { owners[$0] == nil }.map { ($0, s.nodes[$0]!.frame.rect) }
    }

    /// Whether the straight piece from `a` to `b` passes through `rect`.
    static func passes(_ a: CGPoint, _ b: CGPoint, _ rect: CGRect) -> Bool {
        (0...400).contains { i in
            let t = CGFloat(i) / 400
            return rect.contains(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
    }

    static func passes(_ s: Scene, _ r: SceneRelationship, _ rect: CGRect) -> Bool {
        let p = Base.corners(Base.drawn(s, r).path)
        return zip(p, p.dropFirst()).contains { passes($0, $1, rect) }
    }

    /// Each relationship names one of its type's kinds and is drawn as it: a composition has its
    /// filled diamond, a wireless link its dots.
    @Test(arguments: types) func relationshipsAreDrawnAsTheirKind(_ type: DiagramType) throws {
        let kinds = try #require(DiagramDescriptor[type].kit).edgeKinds
        for (id, c) in try Self.starters(type) {
            #expect(!c.relationships.isEmpty, "\(id)")
            for r in c.relationships {
                let kind = try #require(kinds.first { $0.id == r.kind }, "\(id) \(r.id): \(r.kind ?? "no kind")")
                var drawn = r
                kind.apply(to: &drawn)
                #expect(drawn == r, "\(id) \(r.id) isn't drawn as \(kind.id)")
                #expect(r.dash == kind.dash ?? "solid" && r.color == "theme", "\(id) \(r.id)")
            }
        }
    }

    /// The routing gate (D779) on the routed types: every line has a route, right-angled, through no
    /// topic and on no other line. A network's links are straight, and pass through no device.
    @Test(arguments: types) func linesAreClear(_ type: DiagramType) throws {
        for (id, c) in try Self.starters(type) {
            let s = Base.scene(c)
            let boxes = Self.boxes(s, c)
            let ends = Dictionary(
                uniqueKeysWithValues: try s.relationships.map { r in
                    let (a, b) = try #require(r.relationship.topics)
                    return (r.relationship.id, Set([a, b]))
                })
            guard DiagramDescriptor[type].relationships.router != nil else {
                for r in s.relationships {
                    for (n, box) in boxes where ends[r.relationship.id]?.contains(n) == false {
                        #expect(!Self.passes(s, r, box), "\(id) \(r.relationship.id) through \(c.nodes[n]!.text)")
                    }
                }
                continue
            }
            let routes = try s.relationships.map { r -> (id: String, route: Route, label: CGRect?) in
                let route = try #require(r.route, "\(id) \(r.relationship.id) has no route")
                let p = Base.corners(Base.drawn(s, r).path)
                #expect(Base.isRightAngled(p), "\(id) \(r.relationship.id): \(p)")
                return (r.relationship.id, Route(points: p, startSide: route.startSide, endSide: route.endSide), nil)
            }
            let report = RouteAudit.check(routes: routes, ends: ends, nodes: boxes)
            #expect(report.throughNodes.isEmpty && report.shared.isEmpty, "\(id): \(report)")
        }
    }

    /// No label covers a topic, another label, a cap or a line, its own aside.
    @Test(arguments: types) func labelsCoverNothing(_ type: DiagramType) throws {
        for (id, c) in try Self.starters(type) {
            let s = Base.scene(c)
            if DiagramDescriptor[type].relationships.router != nil {
                let covered = RouteLabelSceneTests.covered(s, c)
                #expect(covered.hard.isEmpty && covered.onLines == 0, "\(id): \(covered)")
                let title = try #require(s.nodes[c.root]).frame.rect
                for r in s.relationships {
                    let chip = RouteLabelSceneTests.chip(s, r)
                    #expect(chip?.intersects(title) != true, "\(id) “\(r.relationship.label)” on the title")
                }
                continue
            }
            let chips = s.relationships.compactMap { r in RouteLabelSceneTests.chip(s, r).map { (r, $0) } }
            for (i, (r, chip)) in chips.enumerated() {
                let label = "\(id) “\(r.relationship.label)”"
                for (n, box) in Self.boxes(s, c) { #expect(!box.intersects(chip), "\(label) on \(c.nodes[n]!.text)") }
                for (o, other) in chips[(i + 1)...] {
                    #expect(!other.intersects(chip), "\(label) on “\(o.relationship.label)”")
                }
                for o in s.relationships where o.relationship.id != r.relationship.id {
                    #expect(!Self.passes(s, o, chip), "\(label) on \(o.relationship.id)")
                }
            }
        }
    }

    /// A boundary holds its own topics and no other, no line crosses one it has no end in
    /// (OPN-400), and nothing lies over its title.
    @Test(arguments: types) func boundariesHoldOnlyTheirOwn(_ type: DiagramType) throws {
        for (id, c) in try Self.starters(type) {
            let s = Base.scene(c)
            for b in s.boundaries {
                let (text, technical) = b.title
                let width = TextEngines.current.lineWidth(
                    text, font: SceneBoundary.titleFont(technical: technical), kern: technical ? 1.2 : 0)
                #expect(width <= b.rect.width - 24, "\(id): “\(text)” is cut short")
                // Where the canvas draws it (`ElementLayers`).
                let title = CGRect(x: b.rect.minX + 12, y: b.rect.minY + 6, width: width, height: 16)
                let inside = Set(b.boundary.nodes)
                for (n, box) in Self.boxes(s, c) where !inside.contains(n) {
                    #expect(!box.intersects(b.rect), "\(id): \(c.nodes[n]!.text) in \(text)")
                }
                for r in s.relationships {
                    let (from, to) = try #require(r.relationship.topics)
                    let name = "\(id): \(c.nodes[from]!.text) to \(c.nodes[to]!.text)"
                    #expect(!Self.passes(s, r, title), "\(name) over the title \(text)")
                    let chip = RouteLabelSceneTests.chip(s, r)
                    #expect(chip?.intersects(title) != true, "\(name)'s label over the title \(text)")
                    guard !inside.contains(from), !inside.contains(to) else { continue }
                    #expect(!Self.passes(s, r, b.rect), "\(name) crosses \(text)")
                }
            }
        }
    }

    /// What a diagram says: its topics in order with their kinds and notes, its relationships
    /// with their looks, and its boundaries. `notes`: whether its Mermaid holds notes.
    static func said(_ c: Canvas, notes: Bool) -> [String] {
        let parents = c.parentMap()
        func text(_ id: NodeID) -> String { c.nodes[id]?.text ?? "" }
        var out = [c.type.rawValue, text(c.root)]
        for id in c.subtree(c.root) where id != c.root {
            let kind = DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue ?? "none"
            let note = notes ? c.nodes[id]?.note?.text ?? "" : ""
            out.append("\(parents[id].map(text) ?? "") > \(text(id)) (\(kind)) \(note)")
        }
        for r in c.relationships {
            let ends = [r.from, r.to].map { $0.topic.map(text) ?? "?" }
            out.append(
                "\(ends[0]) to \(ends[1]) “\(r.label)” \(r.kind ?? "none") \(r.line) \(r.ends) \(r.dash) \(r.width)")
        }
        out += c.boundaries.map { "[\($0.title)] \($0.meaning): \($0.nodes.map(text))" }
        if notes { out.append(c.nodes[c.root]?.note?.text ?? "") }
        return out
    }

    /// Exported as its type's Mermaid and read back, each is the same diagram, with nothing left
    /// out. Mermaid has notes in class and state diagrams; elsewhere the starter has only its
    /// title's, which says how to use it.
    @Test(arguments: types) func mermaidReadsBackTheSame(_ type: DiagramType) throws {
        let name = try #require(DiagramDescriptor[type].export.mermaid)
        let flavour = try #require(MermaidFormat.Flavour(rawValue: name))
        let notes = ["class", "state"].contains(name)
        for (id, c) in try Self.starters(type) {
            if !notes { #expect(c.nodes.allSatisfy { $0.key == c.root || $0.value.note == nil }, "\(id)") }
            let text = flavour.write(c)
            let read = try Interchange.importFile(name: "\(c.title).mmd", data: Data(text.utf8))
            #expect(read.report.notConverted == 0 && read.report.approximations == 0, "\(id): \(read.report.text)")
            let back = try #require(read.canvases.first, "\(id)")
            #expect(Self.said(back, notes: notes) == Self.said(c, notes: notes), "\(id)")
        }
    }
}
