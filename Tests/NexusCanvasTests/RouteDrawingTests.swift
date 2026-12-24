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
                    // Filled as on the canvas: a hollow cap hides the line under it.
                    let fill = Self.fill(kind, r, scene)
                    #expect((cap.fillColor == nil) == (fill == "none"), "\(name) \(id): the canvas's \(kind)")
                    #expect(
                        svg.contains("<path d=\"\(SVGExporter.d(drawn))\" fill=\"\(fill)\""),
                        "\(name) \(id): the SVG's \(kind), filled \(fill)")
                }
            }
        }
    }

    /// What a cap is filled with: its line's colour, the canvas's under a hollow one, or nothing.
    static func fill(_ kind: String, _ r: SceneRelationship, _ scene: NexusScene.Scene) -> String {
        if RelationshipGeometry.cap(kind, at: .zero, angle: 0, width: 1.5).filled { return SVGExporter.hex(r.color) }
        return RelationshipGeometry.hollowCaps.contains(kind) ? SVGExporter.hex(scene.canvasColor) : "none"
    }

    /// Every cap in SVG is filled as the canvas fills it, on any type; on a white export a hollow
    /// one is white.
    @Test func svgFillsEveryCapAsTheCanvasDoes() throws {
        for kind in RouteSceneTests.caps where kind != "none" {
            for type in [DiagramType.mindmap, RouteSamples.classType] {
                var c = NexusCore.Canvas(id: "c1", title: "Two", type: type, rootText: "Two")
                c = RouteSceneTests.edit(c) { e in
                    let a = try! e.addChild(of: e.canvas.root, text: "A")
                    let b = try! e.addChild(of: e.canvas.root, text: "B")
                    let r = e.connect(a, to: b)
                    e.updateRelationship(r) { $0.ends = [kind, kind] }
                }
                let h = Self.harness(c)
                let scene = h.controller.scene
                let r = try #require(scene.relationships.first)
                let g = RouteSceneTests.drawn(scene, r)
                for white in [false, true] {
                    var o = ImageExporter.Options()
                    if white { o.background = .white }
                    let svg = SVGExporter.export(h.store.model, canvas: c.id, o)
                    let isHollow = RelationshipGeometry.hollowCaps.contains(kind)
                    let fill = white && isHollow ? "#FFFFFF" : Self.fill(kind, r, scene)
                    for (tip, angle) in [(g.start, g.startAngle), (g.end, g.endAngle)] {
                        let width = CGFloat(r.relationship.width)
                        let cap = try #require(RelationshipGeometry.cap(kind, at: tip, angle: angle, width: width).0)
                        #expect(
                            svg.contains("<path d=\"\(SVGExporter.d(cap))\" fill=\"\(fill)\""),
                            "\(kind) on \(type.rawValue), white \(white): \(fill)")
                    }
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

    /// A click anywhere along a route is on that line, and its label's editor opens on its label.
    @Test func aRouteIsHitWhereItIsDrawn() throws {
        for (name, c) in RouteSamples.all {
            let h = Self.harness(c)
            let elements = h.host.canvasView.elements
            let scene = h.controller.scene
            for r in scene.relationships where r.route != nil {
                let id = r.relationship.id
                let l = try #require(elements.relLayers[id])
                let p = RouteSceneTests.corners(RouteSceneTests.drawn(scene, r).path)
                var clicked = 0
                for (a, b) in zip(p, p.dropFirst()) {
                    for t in [0.2, 0.5, 0.8] as [CGFloat] {
                        let at = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                        #expect(l.hitPath?.contains(at) == true, "\(name) \(id)")
                        // Another line's label may lie over it, and a click there is on that, and
                        // where two lines cross either will do.
                        let others = scene.relationships.filter { $0.relationship.id != id }
                        let isCovered = others.contains { o in
                            guard let other = elements.relLayers[o.relationship.id] else { return false }
                            return (other.distance(to: at) ?? .infinity) < 0.5
                        }
                        if isCovered { continue }
                        clicked += 1
                        #expect(elements.hitTest(at) == .relationship(id), "\(name) \(id) at \(at)")
                    }
                }
                #expect(clicked >= p.count - 1, "\(name) \(id): \(clicked) places clicked")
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

    /// Two lines on tracks 8 points apart: a click on either is on that one, wherever along it and
    /// whichever was made first, though each is within the other's reach.
    @Test func aClickTakesTheNearerOfTwoTracks() throws {
        for type in [RouteSamples.classType, RouteSamples.stateType] {
            let kind = DiagramDescriptor[type].kit!.edgeKinds[0].id
            let c = RouteSamples.build(
                "Tracks", type, [("A", []), ("X", []), ("B", []), ("C", [])],
                [("A", "B", kind, ""), ("A", "C", kind, ""), ("X", "B", kind, ""), ("X", "C", kind, "")])
            let h = Self.harness(c)
            let elements = h.host.canvasView.elements
            let scene = h.controller.scene
            // Every line's upright run, and the pairs of them 8 apart that run side by side.
            let runs = scene.relationships.compactMap { r -> (id: String, x: CGFloat, y: ClosedRange<CGFloat>)? in
                let p = RouteSceneTests.corners(RouteSceneTests.drawn(scene, r).path)
                guard p.count == 4 else { return nil }
                return (r.relationship.id, p[1].x, min(p[1].y, p[2].y)...max(p[1].y, p[2].y))
            }
            var pairs = 0
            for a in runs {
                for b in runs where abs(b.x - a.x - 8) < 0.01 && a.y.overlaps(b.y) {
                    pairs += 1
                    let y = a.y.clamped(to: b.y)
                    for t in [0.25, 0.5, 0.75] as [CGFloat] {
                        let at = y.lowerBound + (y.upperBound - y.lowerBound) * t
                        // Clear of any line crossing there.
                        let crossed = scene.relationships.contains { r in
                            guard r.relationship.id != a.id, r.relationship.id != b.id else { return false }
                            return elements.relLayers[r.relationship.id]?.distance(to: CGPoint(x: a.x + 4, y: at))
                                != nil
                        }
                        if crossed { continue }
                        for (line, x) in [(a, a.x), (a, a.x + 3), (b, b.x), (b, b.x - 3)] {
                            let hit = elements.hitTest(CGPoint(x: x, y: at))
                            #expect(hit == .relationship(line.id), "\(type.rawValue) \(line.id) at \(x), \(at)")
                        }
                    }
                }
            }
            #expect(pairs > 0, "\(type.rawValue): two tracks side by side")
        }
    }

    /// A line without a label is hit only near it; one with a label on the label too.
    @Test func onlyALabelIsHitAwayFromItsLine() throws {
        for label in ["", "drives"] {
            let c = RouteSamples.build(
                "Two", RouteSamples.classType, [("A", []), ("B", [])], [("A", "B", "association", label)])
            let h = Self.harness(c)
            let scene = h.controller.scene
            let r = try #require(scene.relationships.first)
            let g = RouteSceneTests.drawn(scene, r)
            let middle = g.point(at: 0.5)
            let elements = h.host.canvasView.elements
            #expect(elements.hitTest(middle) == .relationship(r.relationship.id))
            let above = elements.hitTest(CGPoint(x: middle.x, y: middle.y - 9))
            #expect(above == (label.isEmpty ? nil : .relationship(r.relationship.id)), "“\(label)”")
            // Selected, a line without a label still has nothing there to click.
            h.controller.selectElement(.relationship(r.relationship.id))
            #expect(elements.hitTest(CGPoint(x: middle.x, y: middle.y - 9)) == above)
        }
    }

    /// A finger is on a line anywhere within 22 points of it, whatever the zoom, and takes the
    /// nearest; the pointer isn't, and a topic, or anything else right under the finger, still
    /// comes first (OPN-204, the review of pull request 102).
    @Test func aFingerTakesTheNearestLine() throws {
        let c = RouteSamples.build(
            "Two", RouteSamples.classType,
            [("A", ["+ one", "+ two", "+ three"]), ("B", ["+ one", "+ two", "+ three"])],
            [("A", "B", "association", ""), ("A", "B", "association", "")])
        let h = Self.harness(c)
        let scene = h.controller.scene
        let view = h.host.canvasView
        let slop = CanvasPointer.touchLineSlop
        #expect(slop == 22)
        let lines = try scene.relationships.map { r in
            (id: r.relationship.id, y: try #require(r.route?.points.first?.y))
        }.sorted { $0.y < $1.y }
        #expect(lines.count == 2 && lines[1].y - lines[0].y == 24)
        let x = (try #require(scene.relationships[0].route).bounds.midX)
        func hit(_ y: CGFloat, _ slop: CGFloat) -> ElementRef? {
            view.elements.hitTest(CGPoint(x: x, y: y), slop: slop)
        }
        #expect(hit(lines[0].y - 21, 0) == nil && hit(lines[0].y - 21, 22) == .relationship(lines[0].id))
        #expect(hit(lines[0].y - 23, 22) == nil)
        #expect(hit(lines[0].y + 11, 22) == .relationship(lines[0].id))
        #expect(hit(lines[0].y + 13, 22) == .relationship(lines[1].id))
        #expect(hit(lines[1].y + 21, 22) == .relationship(lines[1].id))

        // Through the pointer, for a tap and a long press's menu: 22 points of the view, and never
        // more than 22 of the canvas (D881).
        let pointer = try #require(view.pointer)
        for zoom in [0.3, 1, 2] as [CGFloat] {
            view.setZoom(zoom)
            #expect(abs(view.camera.zoom - zoom) < 0.001)
            let reach = 22 / max(zoom, 1)
            for (away, near) in [(reach - 1, true), (reach + 1, false)] {
                let w = CGPoint(x: x, y: lines[1].y + away)
                let p = view.camera.toView(w)
                h.controller.selectedElement = nil
                pointer.down(
                    at: p, clickCount: 1, modifiers: [], emptyDrag: CanvasPointer.EmptyDrag.none, lineSlop: slop)
                pointer.up(at: p, modifiers: [])
                let line = ElementRef.relationship(lines[1].id)
                #expect(h.controller.selectedElement == (near ? line : nil), "\(zoom) \(away)")
                let menu = pointer.menuTarget(at: p, lineSlop: slop)
                if near { #expect(menu == .element(line)) } else { #expect(menu != .element(line)) }
            }
        }
        view.setZoom(1)

        // A double tap beside a line adds a topic, as anywhere on the canvas; on the line it opens
        // the line's label.
        func doubleTap(_ y: CGFloat) {
            let p = view.camera.toView(CGPoint(x: x, y: y))
            for count in [1, 2] {
                pointer.down(
                    at: p, clickCount: count, modifiers: [], emptyDrag: CanvasPointer.EmptyDrag.none, lineSlop: slop)
                pointer.up(at: p, modifiers: [])
            }
        }
        let floating = h.canvas.floating.count
        doubleTap(lines[1].y)
        #expect(h.controller.edit?.element == .relationship(lines[1].id) && h.canvas.floating.count == floating)
        h.controller.commitEdit()
        // On a topic's edge the line is nearer than 22 points, and the topic is taken.
        let a = scene.nodes[RouteSceneTests.node(c, "A")]!.frame.rect
        let on = view.camera.toView(CGPoint(x: a.maxX - 3, y: a.minY + 4))
        #expect(pointer.menuTarget(at: on, lineSlop: slop) == .topic(RouteSceneTests.node(c, "A")))
        doubleTap(lines[1].y + 15)
        #expect(h.canvas.floating.count == floating + 1, "15 points from the line")
    }

    // MARK: The format panel

    /// A line from a topic to itself, or between two columns of one entity, is a loop whatever its
    /// line shape says, so the panel offers none and says why.
    @Test func thePanelSaysALoopIsALoop() throws {
        for (c, label, isLoop) in [
            (RouteSamples.stateDiagram(), "add item", true), (RouteSamples.stateDiagram(), "submit", false),
            (RouteSamples.erColumns(), "manages", true), (RouteSamples.erColumns(), "wears", false),
        ] {
            let h = Self.harness(c)
            let rel = try #require(h.canvas.relationships.first { $0.label == label })
            let section = RelationshipSection(controller: h.controller, rel: rel)
            #expect(rel.line == "elbow" && section.shownShape == (isLoop ? nil : "elbow"), "\(label)")
        }
        #expect(RelationshipSection.loopNote == "This line starts and ends in the same place, so it’s drawn as a loop.")
    }

    /// The four line shapes in the format panel are what is drawn, on each routed type: a line
    /// starts as an elbow and is routed; Straight, Curved and Zigzag draw as such; Elbow and
    /// Reset Style route it again (D865).
    @Test func thePanelsLineShapesAreWhatIsDrawn() throws {
        for (name, sample) in RouteSamples.all {
            let h = Self.harness(sample)
            let id = try #require(sample.relationships.first { $0.from != $0.to }?.id)
            func shown() throws -> [String] {
                let rel = try #require(h.canvas.relationships.first { $0.id == id })
                let section = RelationshipSection(controller: h.controller, rel: rel)
                return RelationshipSection.shapes.map(\.0).filter { section.rel.line == $0 }
            }
            func choose(_ shape: String) throws {
                let rel = try #require(h.canvas.relationships.first { $0.id == id })
                RelationshipSection(controller: h.controller, rel: rel).set { $0.line = shape }
            }
            /// What the canvas's layer draws, by the parts of its path.
            func drawn() throws -> String {
                let r = try #require(h.controller.scene.relationships.first { $0.relationship.id == id })
                let path = try #require(h.host.canvasView.elements.relLayers[id]?.line.path)
                #expect(path == RouteSceneTests.drawn(h.controller.scene, r).path)
                var curves = 0
                path.applyWithBlock { if $0.pointee.type == .addQuadCurveToPoint { curves += 1 } }
                if curves > 0 { return "curved" }
                let p = RouteSceneTests.corners(path)
                if r.route != nil { return RouteSceneTests.isRightAngled(p) ? "elbow" : "a crooked route" }
                return p.count == 2 ? "straight" : "zigzag"
            }
            #expect(try shown() == ["elbow"] && drawn() == "elbow", "\(name): as it is made")
            for shape in ["straight", "curved", "zigzag", "elbow", "curved"] {
                try choose(shape)
                #expect(try shown() == [shape], "\(name)")
                #expect(try drawn() == shape, "\(name): \(shape)")
            }
            h.controller.resetElementStyle(.relationship(id))
            #expect(try shown() == ["elbow"] && drawn() == "elbow", "\(name): reset")
        }
    }

    // MARK: Moving topics

    /// While a topic moves its lines keep their right angles and its end follows it; back
    /// where it was they are the scene's routes.
    @Test func linesFollowADraggedTopic() throws {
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
    }

    /// Two classes one after another, both of the same first one: the second dragged with the
    /// mouse above the first and dropped there.
    static func siblings() -> NexusCore.Canvas {
        RouteSamples.build(
            "Drop", RouteSamples.classType, [("Shop", []), ("Order", []), ("Basket", []), ("Till", [])],
            [
                ("Shop", "Order", "association", ""), ("Shop", "Basket", "association", "fills"),
                ("Order", "Till", "association", ""), ("Basket", "Till", "association", ""),
                ("Shop", "Till", "association", ""),
            ])
    }

    /// Every line's layer holds its scene's route, which ends on its topics where they stand.
    static func expectRoutesOfTheScene(_ h: CanvasHarness, _ what: String) {
        let v = h.host.canvasView
        v.renderer.settle()
        v.elements.updateGeometry(selected: nil, connect: nil) { v.renderer.animatedFrame($0)?.rect }
        let scene = h.controller.scene
        #expect(scene.relationships.count == h.canvas.relationships.count, "\(what)")
        for r in scene.relationships {
            let id = r.relationship.id
            #expect(v.elements.relLayers[id]?.line.path == RouteSceneTests.drawn(scene, r).path, "\(what): \(id)")
            guard let p = r.route?.points, let a = scene.rect(of: r.relationship.from),
                let b = scene.rect(of: r.relationship.to)
            else {
                Issue.record("\(what): \(id) has no route")
                continue
            }
            #expect(p[0].x == a.maxX || p[0].x == a.minX, "\(what): \(id) leaves its topic")
            #expect(a.minY...a.maxY ~= p[0].y && b.minY...b.maxY ~= p[p.count - 1].y, "\(what): \(id)")
        }
    }

    @Test func aDropRoutesEveryLineAgain() throws {
        let c = Self.siblings()
        let h = Self.harness(c)
        let v = h.host.canvasView
        let mouse = ZoneSelectionTests()
        let basket = RouteSceneTests.node(c, "Basket")
        let order = RouteSceneTests.node(c, "Order")
        let before = h.controller.scene
        let (from, over) = (before.nodes[basket]!.frame, before.nodes[order]!.frame.rect)
        #expect(from.center.y > over.midY, "it starts below")
        let start = from.center
        let end = CGPoint(x: over.midX, y: over.minY + over.height * 0.1)
        v.mouseDown(with: mouse.event(h, .leftMouseDown, at: start))
        v.mouseDragged(with: mouse.event(h, .leftMouseDragged, at: end))
        // On the way: its line's end is at the box in hand, still at right angles.
        let into = try RouteSceneTests.line(before, c, "Shop", "Basket").relationship.id
        let p = RouteSceneTests.corners(try #require(v.elements.relLayers[into]?.line.path))
        #expect(zip(p, p.dropFirst()).allSatisfy { abs($0.x - $1.x) < 0.01 || abs($0.y - $1.y) < 0.01 }, "\(p)")
        let held = try #require(v.renderer.animatedFrame(basket)?.rect)
        #expect(held.midY != from.center.y && held.minY...held.maxY ~= p[p.count - 1].y)

        v.mouseUp(with: mouse.event(h, .leftMouseUp, at: end))
        let kids = h.canvas.nodes[c.root]!.children
        #expect(kids.firstIndex(of: basket)! < kids.firstIndex(of: order)!, "dropped before it")
        let after = h.controller.scene
        #expect(after.nodes[basket]!.frame.center.y < after.nodes[order]!.frame.center.y, "and stands above it")
        Self.expectRoutesOfTheScene(h, "dropped")
        #expect(after.relationships.map(\.route) != before.relationships.map(\.route))
    }

    @Test func routesFollowUndoAndRedoOfAMove() throws {
        let c = Self.siblings()
        let h = Self.harness(c)
        let basket = RouteSceneTests.node(c, "Basket")
        let before = h.controller.scene
        h.controller.moveTopic(basket, toParent: c.root, at: 0)
        let moved = h.controller.scene
        #expect(moved.relationships.map(\.route) != before.relationships.map(\.route), "the move changes routes")
        Self.expectRoutesOfTheScene(h, "moved")
        h.undo.undo(h.store)
        #expect(h.controller.scene.relationships == before.relationships)
        Self.expectRoutesOfTheScene(h, "undone")
        h.undo.redo(h.store)
        #expect(h.controller.scene.relationships == moved.relationships)
        Self.expectRoutesOfTheScene(h, "redone")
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
