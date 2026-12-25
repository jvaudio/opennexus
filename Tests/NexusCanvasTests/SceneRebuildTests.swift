import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusScene
@testable import NexusTheme

/// A canvas's scene after edits is the scene a fresh builder makes of the same canvas: nothing a
/// builder keeps from one build to the next (sizes, label widths) shows through (OPN-147).
@MainActor
@Suite struct SceneRebuildTests {
    static func expectFresh(_ h: CanvasHarness, _ what: String) {
        let kept = h.controller.scene
        let fresh = SceneBuilder(measurer: NodeMeasurer()).build(
            h.canvas, env: h.controller.styleEnvironment, view: h.controller.currentViewState())
        #expect(kept.nodes == fresh.nodes, "\(what): topics")
        #expect(kept.order == fresh.order, "\(what): order")
        #expect(kept.edges == fresh.edges, "\(what): branches")
        #expect(kept.relationships == fresh.relationships, "\(what): relationships")
        #expect(kept.boundaries == fresh.boundaries, "\(what): boundaries")
        #expect(kept.decor == fresh.decor, "\(what): decorations")
        #expect(kept.foldedRows == fresh.foldedRows, "\(what): folded rows")
        #expect(kept.bounds == fresh.bounds, "\(what): bounds")
    }

    @Test func anEditedCanvasIsAsIfBuiltAfresh() throws {
        // Rows and what they are folded into, a routed type's loops, and a type with no router.
        var map = RouteSamples.classDiagram()
        map.type = .mindmap
        map = RouteSceneTests.edit(map) { e in
            _ = try! e.addBoundary(around: [RouteSceneTests.node(e.canvas, "Loan")], title: "Desk")
        }
        let samples = [
            ("erColumns", RouteSamples.erColumns()), ("stateDiagram", RouteSamples.stateDiagram()), ("mindmap", map),
        ]
        for (name, c) in samples {
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            Self.expectFresh(h, "\(name) opened")
            let first = h.controller.scene
            // The topic with the most under it, but the root.
            let topic = try #require(
                c.nodes.keys.filter { $0 != c.root }.sorted().max { c.subtree($0).count < c.subtree($1).count })
            let line = try #require(c.relationships.first { !$0.label.isEmpty }?.id)

            h.controller.perform("Rename") { $0.setText(topic, "A name a good deal longer than it was before") }
            Self.expectFresh(h, "\(name) renamed")
            #expect(h.controller.scene.nodes[topic]?.frame.size != first.nodes[topic]?.frame.size, "\(name): it grew")
            h.controller.perform("Label") { e in
                e.updateRelationship(line) { $0.label = "a label a good deal longer than it was" }
            }
            Self.expectFresh(h, "\(name) relabelled")
            let open = h.controller.scene

            if c.nodes[topic]?.children.isEmpty == false {
                h.controller.perform("Fold") { try! $0.toggleFold(topic) }
                Self.expectFresh(h, "\(name) folded")
                #expect(h.controller.scene.nodes.count < open.nodes.count, "\(name): it folded")
                h.controller.perform("Unfold") { try! $0.toggleFold(topic) }
                Self.expectFresh(h, "\(name) unfolded")
                #expect(h.controller.scene.nodes == open.nodes)
                #expect(h.controller.scene.relationships == open.relationships)
                h.undo.undo(h.store)
                Self.expectFresh(h, "\(name), unfolding undone")
                h.undo.undo(h.store)
            }
            h.undo.undo(h.store)
            Self.expectFresh(h, "\(name), label undone")
            h.undo.undo(h.store)
            Self.expectFresh(h, "\(name), rename undone")
            #expect(h.controller.scene.nodes == first.nodes && h.controller.scene.relationships == first.relationships)
            h.undo.redo(h.store)
            Self.expectFresh(h, "\(name), rename redone")
            h.undo.redo(h.store)
            Self.expectFresh(h, "\(name), label redone")
            #expect(h.controller.scene.nodes == open.nodes && h.controller.scene.relationships == open.relationships)
        }
    }
}
