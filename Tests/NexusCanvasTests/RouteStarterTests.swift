import CoreGraphics
import Foundation
import NexusInterchange
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene
@testable import NexusTheme

/// Every starter laid out in ranks, with the sizes its scene measures, routes cleanly
/// (OPN-203, OPN-204). The types with starters don't draw their routes yet (S7): each graph is
/// taken from the scene, laid out again with links and checked. What the class, entity
/// relationship and state diagrams draw is `RouteSceneTests`'s.
@MainActor
@Suite(.serialized) struct RouteStarterTests {
    /// The types that have no starters yet (OPN-143 brings them), as Mermaid.
    static let samples: [(type: String, text: String)] = [
        (
            "classDiagram",
            """
            classDiagram
                class Vehicle {
                    +speed: int
                    +move()
                }
                class Car {
                    +doors: int
                }
                class Engine
                class Owner {
                    +name: String
                    +buy(car)
                }
                class Garage
                Vehicle <|-- Car
                Car *-- Engine
                Owner --> Car : drives
                Garage o-- Car
                Garage --> Owner
                Engine ..> Vehicle
                Owner --> Owner : knows
            """
        ),
        (
            "erDiagram",
            """
            erDiagram
                CUSTOMER {
                    int id PK
                    string name
                }
                ORDER {
                    int id PK
                    int customer_id FK
                }
                LINE_ITEM {
                    int order_id FK
                    int product_id FK
                }
                PRODUCT {
                    int id PK
                }
                ADDRESS {
                    int id PK
                }
                CUSTOMER ||--o{ ORDER : places
                ORDER ||--|{ LINE_ITEM : contains
                PRODUCT ||--o{ LINE_ITEM : in
                CUSTOMER ||--o{ ADDRESS : has
                ADDRESS ||--o{ ORDER : "ships to"
                PRODUCT ||--o{ CUSTOMER : wanted
            """
        ),
        (
            "stateDiagram",
            """
            stateDiagram-v2
                [*] --> Idle
                Idle --> Loading : open
                Loading --> Ready : loaded
                Loading --> Failed : error
                Failed --> Loading : retry
                Ready --> Idle : close
                Ready --> Ready : refresh
                Failed --> [*]
                Ready --> [*]
            """
        ),
    ]

    /// A canvas's graph as its scene laid it out, and the scene's frames of what is in it.
    static func graph(_ model: DocumentModel) -> (graph: SceneBuilder.TechGraph, frames: [NodeID: NodeFrame]) {
        let h = CanvasHarness(model: model, width: 880, height: 560)
        let canvas = h.canvas
        let owners = canvas.compartmentOwners()
        let title = DiagramCatalog.rootIsTitle(canvas.type) ? canvas.root : nil
        let all = h.controller.scene.nodes.mapValues(\.frame)
        let order = canvas.tops.filter { $0 == canvas.root || canvas.floating.contains($0) }
            .flatMap { canvas.subtree($0, includeFolded: false) }
            .filter { all[$0] != nil && $0 != title && owners[$0] == nil }
        let inGraph = Set(order)
        let frames = all.filter { inGraph.contains($0.key) }
        let g = SceneBuilder.techGraph(
            canvas, sizes: frames.mapValues(\.size), order: order, owners: owners, parents: canvas.parentMap())
        return (g, frames)
    }

    /// The graph laid out from what the scene itself hands the layout, with its real links.
    static func scenesLayout(_ model: DocumentModel) -> GraphLayout.Result {
        let h = CanvasHarness(model: model, width: 880, height: 560)
        let canvas = h.canvas
        let scene = h.controller.scene
        var sizes = scene.nodes.mapValues(\.frame.size)
        // A box's topic is its header to the layout, which makes the box round it.
        for case .compartments(let box, let dividers, _, _, _, _, _) in scene.decor {
            if let header = dividers.first { sizes[box]?.height = header }
        }
        let title = DiagramCatalog.rootIsTitle(canvas.type) ? canvas.root : nil
        let included = canvas.tops.filter { $0 == canvas.root || canvas.floating.contains($0) }
            .flatMap { canvas.subtree($0, includeFolded: false) }.filter { sizes[$0] != nil && $0 != title }
        let input = SceneBuilder(measurer: NodeMeasurer()).techInput(
            canvas, sizes: sizes, included: included, parents: canvas.parentMap(),
            env: StyleEnvironment(theme: .classic, canvasStyle: canvas.style), types: scene.nodeTypes)
        return GraphLayout.layout(
            nodes: input.graph.sizes, order: input.graph.order, edges: input.graph.edges, links: input.links,
            options: input.graph.options)
    }

    /// The routing gate on what ships: every starter of a routed type, and the Mermaid samples
    /// above (OPN-147). There are no such starters until OPN-143; a new one is taken in here.
    @Test func routedStartersMeetTheGate() throws {
        var checked = 0
        for s in StarterLibrary.templates where DiagramDescriptor[s.type].relationships.router != nil {
            let model = s.document()
            for id in model.canvasOrder { RouteSceneTests.expectGate("\(s.id) \(id)", model.canvases[id]!) }
            checked += 1
        }
        for (type, text) in Self.samples {
            RouteSceneTests.expectGate(
                type, try #require(try Interchange.importFile(name: "s.mmd", data: Data(text.utf8)).canvases.first))
        }
        print("routing gate: \(checked) starters of routed types, \(Self.samples.count) Mermaid samples")
    }

    /// Lays the graph out again with a link for each edge, and checks what comes out.
    static func check(_ name: String, _ model: DocumentModel) {
        var (g, frames) = graph(model)
        #expect(g.order.count > 2 && !g.edges.isEmpty, "\(name) has a graph")
        // A line from a topic to itself is drawn as a loop, not routed.
        let links = g.edges.filter { $0.0 != $0.1 }.enumerated()
            .map { RankRouter.Link(id: "\($0)", from: $1.0, to: $1.1) }
        let plain = GraphLayout.layout(nodes: g.sizes, order: g.order, edges: g.edges, options: g.options)
        if DiagramDescriptor[model.canvases[model.canvasOrder[0]]!.type].relationships.router == nil {
            #expect(plain.frames == frames, "\(name): the graph is the one the scene laid out")
        } else {
            // A routed type's gaps are as wide as its lines, labels and loops need, so it is laid
            // out with the scene's own (OPN-146, OPN-147).
            let real = scenesLayout(model)
            #expect(real.frames == frames, "\(name): the graph is the one the scene laid out")
            #expect(!real.routes.isEmpty, "\(name): with its lines")
            // What is drawn, labels included.
            for id in model.canvasOrder { RouteSceneTests.expectGate("\(name) \(id)", model.canvases[id]!) }
        }

        for feedback in [RankRouter.Feedback.direct, .loop] {
            g.options.feedback = feedback
            let r = GraphLayout.layout(
                nodes: g.sizes, order: g.order, edges: g.edges, links: links, options: g.options)
            // An edge without a route would be drawn as today's elbow (D779): there are none.
            #expect(r.routes.count == links.count, "\(name) \(feedback): every edge has a route")
            let report = RouteAudit.check(
                routes: links.compactMap { l in r.routes[l.id].map { (l.id, $0, nil) } },
                ends: Dictionary(uniqueKeysWithValues: links.map { ($0.id, [$0.from, $0.to]) }),
                nodes: g.order.compactMap { id in r.frames[id].map { (id, $0.rect) } })
            #expect(report.throughNodes.isEmpty && report.shared.isEmpty, "\(name) \(feedback): \(report)")
            #expect(
                r.routes.values.allSatisfy { route in
                    zip(route.points, route.points.dropFirst()).allSatisfy { $0.x == $1.x || $0.y == $1.y }
                }, "\(name) \(feedback): right angles")
            let width = r.frames == plain.frames ? "no gap wider" : "gaps wider"
            print("routes: \(name) \(feedback), \(links.count) lines, \(report.crossings) crossings, \(width)")
        }
    }

    @Test func everyRankedStarterRoutesCleanly() {
        var checked: [String: Int] = [:]
        for s in StarterLibrary.templates
        where DiagramCatalog.isTechnical(s.type) && !DiagramDescriptor[s.type].drawsLifelines {
            Self.check(s.id, s.document())
            checked[s.type.rawValue, default: 0] += 1
        }
        print("routed starters: \(checked.sorted { $0.key < $1.key })")
        for type in ["flowchart", "swimlane", "architecture", "dfd", "threatModel"] {
            #expect(checked[type, default: 0] >= 3, "\(type)")
        }
    }

    /// Class, entity relationship and state diagrams, the first types that will draw routes.
    @Test func theNewTypesRouteCleanly() throws {
        for (type, text) in Self.samples {
            let made = try #require(
                try Interchange.importFile(name: "s.mmd", data: Data(text.utf8)).canvases.first, "\(type)")
            #expect(made.type.rawValue == type)
            Self.check(type, DocumentModel(canvases: [made]))
        }
    }
}
