import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene

/// What draws and follows a routed line (OPN-204): the canvas's layers, hit testing, the label
/// and its editor, dragging and dropping, SVG and VoiceOver. The routes are `RouteSceneTests`'s.
@MainActor
@Suite(.serialized) struct RouteDrawingTests {
    static func harness(_ c: NexusCore.Canvas) -> CanvasHarness {
        CanvasHarness(model: DocumentModel(canvases: [c]), width: 1400, height: 800)
    }

    /// The canvas's layers, hit area and caps are the scene's one geometry, and the SVG holds the
    /// same line and the same caps, both ends' (its start caps pointed the wrong way, OPN-363).
    @Test func canvasAndSVGDrawTheSameRoute() throws {
        for (name, c) in RouteSamples.all {
            let h = Self.harness(c)
            let scene = h.controller.scene
            let svg = SVGExporter.export(h.store.model, canvas: c.id, ImageExporter.Options())
            for r in scene.relationships {
                let id = r.relationship.id
                let l = try #require(h.host.canvasView.elements.relLayers[id], "\(name) \(id)")
                let g = RouteSceneTests.drawn(scene, r)
                let path = try #require(l.line.path)
                #expect(path == g.path, "\(name) \(id): the canvas's line")
                #expect(svg.contains("<path d=\"\(SVGExporter.d(path))\" fill=\"none\""), "\(name) \(id): the SVG's")
                for (cap, kind) in zip([l.startCap, l.endCap], r.relationship.ends) where kind != "none" {
                    let drawn = try #require(cap.path, "\(name) \(id) \(kind)")
                    #expect(svg.contains("<path d=\"\(SVGExporter.d(drawn))\""), "\(name) \(id): the SVG's \(kind)")
                }
            }
        }
    }

    /// An aggregation's diamond lies on its line, not in the class, on a straight line too.
    @Test func aStartCapPointsAwayFromItsTopicInSVG() throws {
        for line in ["straight", "elbow"] {
            var c = RouteSamples.build(
                "Two", RouteSamples.classType, [("A", []), ("B", [])], [("A", "B", "aggregation", "")])
            let id = c.relationships[0].id
            c = RouteSceneTests.edit(c) { e in e.updateRelationship(id) { $0.line = line } }
            let h = Self.harness(c)
            let scene = h.controller.scene
            let r = try #require(scene.relationships.first)
            let g = RouteSceneTests.drawn(scene, r)
            let (cap, _) = RelationshipGeometry.cap("diamond", at: g.start, angle: g.startAngle, width: 1.5)
            let drawn = try #require(cap)
            let a = scene.rect(of: r.relationship.from)!
            #expect(!drawn.boundingBoxOfPath.intersects(a) && drawn.boundingBoxOfPath.maxX > g.start.x, "\(line)")
            let svg = SVGExporter.export(h.store.model, canvas: c.id, ImageExporter.Options())
            #expect(svg.contains("<path d=\"\(SVGExporter.d(drawn))\""), "\(line)")
        }
    }

    /// A click anywhere along a route is on its line, and its label's editor opens on its label.
    @Test func aRouteIsHitWhereItIsDrawn() throws {
        for (name, c) in RouteSamples.all {
            let h = Self.harness(c)
            let elements = h.host.canvasView.elements
            let scene = h.controller.scene
            for r in scene.relationships where r.route != nil {
                let id = r.relationship.id
                let l = try #require(elements.relLayers[id])
                let p = RouteSceneTests.corners(RouteSceneTests.drawn(scene, r).path)
                for (a, b) in zip(p, p.dropFirst()) {
                    let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                    #expect(l.hitPath?.contains(middle) == true, "\(name) \(id)")
                    // Another line's label may lie over it.
                    guard case .relationship? = elements.hitTest(middle) else {
                        Issue.record("\(name) \(id): nothing at \(middle)")
                        continue
                    }
                }
                guard !r.relationship.label.isEmpty else { continue }
                let chip = scene.labelRect(
                    of: r, RouteSceneTests.drawn(scene, r), size: Scene.labelSize(r.relationship))
                let editor = try #require(elements.editorRect(for: .relationship(id)))
                #expect(abs(editor.midX - chip.midX) < 1 && abs(editor.midY - chip.midY) < 1, "\(name) \(id)")
            }
        }
        // Where a straight line between two classes would have run through a third, there is none.
        let c = RouteSamples.build(
            "Row", RouteSamples.classType, [("A", []), ("B", []), ("C", [])],
            [("A", "B", "association", ""), ("B", "C", "association", ""), ("A", "C", "association", "")])
        let h = Self.harness(c)
        let b = h.controller.scene.nodes[RouteSceneTests.node(c, "B")]!.frame.rect
        #expect(h.host.canvasView.elements.hitTest(CGPoint(x: b.midX, y: b.midY)) == nil)
        #expect(h.controller.scene.relationships.last?.route?.points.count ?? 0 > 2)
    }

    /// While a topic moves its lines keep their right angles and its end follows it; settled
    /// again they are the scene's routes, and an edit that moves topics brings new ones.
    @Test func linesFollowADraggedTopicAndAreRoutedOnDrop() throws {
        let c = RouteSamples.classDiagram()
        let h = Self.harness(c)
        let v = h.host.canvasView
        let item = RouteSceneTests.node(c, "Item")
        let before = h.controller.scene
        func lines() -> [String: [CGPoint]] {
            v.elements.relLayers.mapValues { RouteSceneTests.corners($0.line.path!) }
        }
        let still = lines()
        let at = before.nodes[item]!.frame.center
        v.renderer.drag(item, to: CGPoint(x: at.x + 60, y: at.y - 90))
        v.elements.updateGeometry(selected: nil, connect: nil) { v.renderer.animatedFrame($0)?.rect }
        let moved = lines()
        for r in before.relationships {
            let id = r.relationship.id
            let p = moved[id]!
            #expect(
                zip(p, p.dropFirst()).allSatisfy { abs($0.x - $1.x) < 0.01 || abs($0.y - $1.y) < 0.01 }, "\(id): \(p)")
            let isItems = r.relationship.from == .topic(item) || r.relationship.to == .topic(item)
            #expect((p == still[id]) == !isItems, "\(id)")
            if r.relationship.to == .topic(item) {
                #expect(abs(p.last!.y - still[id]!.last!.y + 90) < 0.01 && p.first == still[id]!.first, "\(id)")
            }
        }
        v.renderer.drag(item, to: at)
        v.elements.updateGeometry(selected: nil, connect: nil) { v.renderer.animatedFrame($0)?.rect }
        #expect(lines() == still, "back where it was")

        // A drop changes the canvas, and the scene built for it routes every line again.
        let library = RouteSceneTests.node(c, "Library")
        h.controller.perform("Remove") { _ = try? $0.delete([library]) }
        v.renderer.settle()
        v.elements.updateGeometry(selected: nil, connect: nil) { v.renderer.animatedFrame($0)?.rect }
        let after = h.controller.scene
        #expect(!after.relationships.isEmpty && after.relationships.count < before.relationships.count)
        for r in after.relationships {
            #expect(r.route != nil)
            #expect(lines()[r.relationship.id] == RouteSceneTests.corners(RouteSceneTests.drawn(after, r).path))
        }
    }

    /// VoiceOver's frame for a relationship holds its line, which may go round past both ends.
    @Test func voiceOverFramesHoldTheRoute() throws {
        let c = RouteSamples.stateDiagram()
        let h = Self.harness(c)
        let items = h.host.canvasView.accessibilityTree.edgeItems()
        let routed = h.controller.scene.relationships.filter { !$0.isVirtual }
        #expect(items.count == routed.count)
        for (item, r) in zip(items, routed) {
            if let b = r.route?.bounds { #expect(item.world.insetBy(dx: -0.01, dy: -0.01).contains(b)) }
        }
    }
}
