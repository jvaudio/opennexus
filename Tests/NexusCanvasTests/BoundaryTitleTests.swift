import AppKit
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusScene
@testable import NexusTheme

/// Boundaries' titles as the canvas and each export draw them, clear of the lines (OPN-416, D913).
@MainActor
@Suite struct BoundaryTitleTests {
    /// A canvas whose one title has a line under it, in a theme and a topic style.
    static func document(style: NodeStyle = .outline) -> DocumentModel {
        var c = RouteSamples.titleUnderALine()
        c.style.nodeStyle = style.rawValue
        return DocumentModel(canvases: [c])
    }

    static func layers(_ s: Scene) -> SceneRenderer {
        let r = SceneRenderer()
        r.update(s, state: SceneRenderer.State(), animated: false)
        return r
    }

    /// Whether two boxes have the same sides, to a thousandth of a point. A layer works its frame out from
    /// its position and size, so it can be a rounding error from the one it was given.
    static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 && abs(a.maxX - b.maxX) < 0.001
            && abs(a.maxY - b.maxY) < 0.001
    }

    /// The top of `title`'s backing, above its letters, is all `color`, though a line runs under it.
    static func isBacked(_ image: CGImage, _ title: BoundaryTitle, in rect: CGRect, by color: RGBA) -> Bool {
        let bytes = [UInt8](RenderDump.pixels(image).dropFirst(8))
        let k = CGFloat(image.width) / rect.width
        let back = title.backing
        let expected = [color.r, color.g, color.b].map { Int(($0 * 255).rounded()) }
        let row = Int((back.minY + 1 - rect.minY) * k)
        for x in Int((back.minX + 4 - rect.minX) * k)..<Int((back.maxX - 4 - rect.minX) * k) {
            let at = (row * image.width + x) * 4
            for i in 0..<3 where abs(Int(bytes[at + i]) - expected[i]) > 3 { return false }
        }
        return true
    }

    @Test func aBackedTitleIsDrawnOverTheLines() throws {
        let s = RouteSceneTests.scene(RouteSamples.titleUnderALine())
        let id = try #require(s.boundaries.first).boundary.id
        let place = try #require(s.boundaryTitles()[id])
        let r = Self.layers(s)
        let order = try #require(r.elements.titlesLayer.superlayer?.sublayers)
        let titles = try #require(order.firstIndex { $0 === r.elements.titlesLayer })
        let lines = try #require(order.firstIndex { $0 === r.elements.relationshipsLayer })
        let topics = try #require(order.firstIndex { $0 === r.nodesLayer })
        #expect(lines < titles && titles < topics)
        let group = try #require(r.elements.titlesLayer.sublayers?.first)
        let back = try #require(group.sublayers?.first as? CAShapeLayer)
        let drawn = try #require(back.path).boundingBoxOfPath
        #expect(abs(drawn.minX - place.backing.minX) < 0.01 && abs(drawn.width - place.backing.width) < 0.01)
        let text = try #require(group.sublayers?[1] as? TextLayer)
        var drawnAt = place.rect
        drawnAt.size.width += 1
        #expect(Self.isSame(text.frame, drawnAt))
        // Not drawn twice.
        let own = try #require(r.elements.boundariesLayer.sublayers?.first?.sublayers?[1] as? TextLayer)
        #expect(own.isHidden && own.attributed.isEqual(to: text.attributed))
    }

    /// It is gone, and the title back in its box, once no line runs under it.
    @Test func theBackingGoesWithTheLine() throws {
        var c = RouteSamples.titleUnderALine()
        let r = Self.layers(RouteSceneTests.scene(c))
        #expect(r.elements.titlesLayer.sublayers?.count == 1)
        c.relationships = []
        r.update(RouteSceneTests.scene(c), state: SceneRenderer.State(), animated: false)
        #expect(r.elements.titlesLayer.sublayers?.isEmpty != false)
        let own = try #require(r.elements.boundariesLayer.sublayers?.first?.sublayers?[1] as? TextLayer)
        #expect(!own.isHidden)
    }

    /// Every starter and sample: each title's layer is where the scene has the title, in its box.
    @Test func titlesAreDrawnInTheirPlace() throws {
        for (name, c) in BoundaryStarterTests.diagrams() {
            let s = RouteSceneTests.scene(c)
            let places = s.boundaryTitles()
            let r = Self.layers(s)
            let groups = try #require(r.elements.boundariesLayer.sublayers)
            var (slid, backed) = (0, 0)
            for (b, group) in zip(s.boundaries, groups) {
                guard let place = places[b.boundary.id] else { continue }
                let title = try #require(group.sublayers?[1] as? TextLayer)
                #expect(title.isHidden == place.isBacked, "\(name): \(b.title.text)")
                if place.isBacked { backed += 1 } else if place.rect.minX != b.rect.minX + 12 { slid += 1 }
                if !place.isBacked {
                    // Its layer reaches on to the end of the box's edge: from where the title is, as high.
                    let edge = CGRect(
                        x: place.rect.minX, y: place.rect.minY, width: b.rect.maxX - 12 - place.rect.minX,
                        height: place.rect.height)
                    #expect(Self.isSame(title.frame, edge), "\(name): \(b.title.text)")
                }
                #expect(b.rect.minX <= place.rect.minX && place.rect.maxX <= b.rect.maxX, "\(name): \(b.title.text)")
            }
            #expect((r.elements.titlesLayer.sublayers?.count ?? 0) == backed, "\(name)")
            #expect(BoundaryLayoutTests.overTitles(s).isEmpty, "\(name): \(BoundaryLayoutTests.overTitles(s))")
            print("titles: \(name), \(places.count); \(slid) slid, \(backed) backed")
        }
    }

    /// The backing has the colour of the background that is drawn, the canvas's on a transparent one, and
    /// hides the line, in every theme: in SVG and PNG, and so PDF and Present, which draw the same layers.
    @Test(arguments: Theme.builtIn.map(\.id)) func theBackingIsTheBackgroundInEveryTheme(_ theme: String) throws {
        let doc = Self.document()
        var o = ImageExporter.Options()
        o.theme = theme
        let scene = ImageExporter.controller(doc, canvas: doc.canvasOrder[0], o).scene
        let title = try #require(scene.boundaryTitles().values.first)
        #expect(title.isBacked)
        let rect = ImageExporter.contentRect(doc, canvas: doc.canvasOrder[0], o)
        for background in ImageExporter.Background.allCases {
            o.background = background
            let color = background == .white ? RGBA(r: 1, g: 1, b: 1, a: 1) : scene.canvasColor
            let image = try #require(ImageExporter.image(doc, canvas: doc.canvasOrder[0], o))
            #expect(Self.isBacked(image, title, in: rect, by: color), "PNG: \(theme), \(background)")
            let svg = SVGExporter.export(doc, canvas: doc.canvasOrder[0], o)
            let group = try #require(svg.components(separatedBy: "<g class=\"boundary-title\">").dropFirst().first)
            #expect(
                group.components(separatedBy: "</g>")[0].contains("fill=\"\(SVGExporter.hex(color))\""),
                "SVG: \(theme), \(background)")
        }
    }

    @Test(arguments: [NodeStyle.outline, .sketch, .glow]) func theBackingIsTheCanvasInEachStyle(
        _ style: NodeStyle
    ) throws {
        let doc = Self.document(style: style)
        let o = ImageExporter.Options()
        let scene = ImageExporter.controller(doc, canvas: doc.canvasOrder[0], o).scene
        let title = try #require(scene.boundaryTitles().values.first { $0.isBacked })
        let image = try #require(ImageExporter.image(doc, canvas: doc.canvasOrder[0], o))
        let rect = ImageExporter.contentRect(doc, canvas: doc.canvasOrder[0], o)
        #expect(Self.isBacked(image, title, in: rect, by: scene.canvasColor), "\(style.rawValue)")
    }

    /// In SVG a backed title comes once, after the lines, on white when the export is.
    @Test func svgDrawsABackedTitleOnceAfterTheLines() throws {
        let doc = Self.document()
        var o = ImageExporter.Options()
        o.background = .white
        let svg = SVGExporter.export(doc, canvas: doc.canvasOrder[0], o)
        let parts = svg.components(separatedBy: "<g class=\"boundary-title\">")
        #expect(parts.count == 2)
        #expect(parts[0].contains("class=\"relationship\"") && !parts[1].contains("class=\"relationship\""))
        #expect(parts[1].components(separatedBy: "</g>")[0].contains("fill=\"#FFFFFF\""))
        #expect(!parts[0].contains("The systems that the shop") && parts[1].contains("The systems that the shop"))
    }

    /// A label a title can't stay off is drawn over it, whole: the title is cut out round it.
    @Test func aLabelShowsThroughATitle() throws {
        var state: UInt64 = 416
        var seen = 0
        for _ in 0..<60 {
            let c = BoundaryLayoutTests.random(.flowchart, &state)
            let s = RouteSceneTests.scene(c)
            let onLabels = s.boundaryTitles().filter { !$0.value.labels.isEmpty }
            guard !onLabels.isEmpty else { continue }
            let groups = Self.layers(s).elements.titlesLayer.sublayers ?? []
            let masks = groups.compactMap { ($0.mask as? CAShapeLayer)?.path }
            #expect(masks.count == onLabels.count)
            for label in onLabels.values.flatMap(\.labels) {
                let middle = CGPoint(x: label.rect.midX, y: label.rect.midY)
                #expect(!masks.contains { $0.contains(middle) })
            }
            let svg = SVGExporter.export(
                DocumentModel(canvases: [c]), canvas: c.id, ImageExporter.Options())
            #expect(svg.components(separatedBy: "class=\"boundary-title\" clip-path=").count == onLabels.count + 1)
            seen += 1
        }
        #expect(seen > 0)
    }

    /// A title that can't stay off the labels is where the least of it is hidden: labels that lie over each
    /// other hide what one of them does.
    @Test func labelsOverEachOtherCountOnce() {
        func label(_ from: CGFloat, _ to: CGFloat) -> CGRect { CGRect(x: from, y: 0, width: to - from, height: 16) }
        let strip = label(0, 140)
        let labels = [label(0, 20), label(40, 60), label(40, 60), label(40, 60), label(80, 140)]
        // From 20 to 80 it is behind 20 of them, from 60 to 120 behind 40.
        #expect(Scene.leastCovered(0, width: 60, in: strip, by: labels) == 20)
        #expect(Scene.leastCovered(0, width: 60, in: strip, by: labels.reversed()) == 20)
        // One it doesn't reach doesn't count: from 0 to 60 it is behind 30, from 30 to 90 behind 10.
        #expect(Scene.leastCovered(0, width: 60, in: strip, by: [label(10, 40), label(90, 140)]) == 30)
    }

    /// A label being typed on a line that had none, so that the router kept no place for it: titles make way
    /// for it as for any other.
    @Test(arguments: ["c4Diagram", "stateDiagram", "classDiagram"])
    func titlesMakeWayForALabelBeingTyped(_ type: DiagramType) {
        var state: UInt64 = 416
        var (typed, met) = (0, 0)
        var over: [String] = []
        for i in 0..<25 {
            let s = RouteSceneTests.scene(BoundaryLayoutTests.random(type, &state))
            for (at, r) in s.relationships.enumerated() where r.route != nil && r.relationship.label.isEmpty {
                var live = s
                live.relationships[at].relationship.label = "sends the news to"
                live.placeTitlesAgain()
                typed += 1
                let labels = BoundaryLayoutTests.backedTitlesOnLabels(live)
                met += labels.count
                over += (BoundaryLayoutTests.overTitles(live) + labels.faults).map { "\(i): \($0)" }
            }
        }
        print("titles: \(type.rawValue), \(typed) labels typed, \(met) backed titles over a label")
        #expect(typed > 50 && over.isEmpty, "\(over.count): \(over.prefix(4))")
    }

    /// What changes no layout places no title again: another selection, a pan, a zoom, another update.
    /// Another name does, once.
    @Test func onlyAChangedSceneHasItsTitlesPlacedAgain() throws {
        let c = RouteSamples.c4Boundaries()
        let h = CanvasHarness(model: DocumentModel(canvases: [c]))
        let v = h.host.canvasView
        v.update(animated: false)
        let store = h.controller.scene.titleStore
        #expect(store.placings == 1)
        for name in ["API", "Database", "Web app"] {
            h.controller.select(RouteSceneTests.node(c, name))
            v.update(animated: false)
        }
        var camera = v.camera
        camera.offset.x += 40
        v.setCamera(camera, animated: false)
        v.zoom(by: 1.2)
        #expect(h.controller.scene.titleStore === store && store.placings == 1)
        h.controller.perform("Typing") { $0.setText(RouteSceneTests.node(c, "API"), "A longer name for it") }
        v.update(animated: false)
        v.update(animated: false)
        #expect(h.controller.scene.titleStore !== store && h.controller.scene.titleStore.placings == 1)
    }

    /// VoiceOver reads the boundaries in the document's order, wherever their titles are drawn.
    @Test func voiceOverReadsThemInTheSameOrder() throws {
        let c = RouteSamples.c4Boundaries()
        let h = CanvasHarness(model: DocumentModel(canvases: [c]))
        let items = h.host.canvasView.accessibilityTree.boundaryItems()
        #expect(items.map(\.ref) == h.controller.scene.boundaries.map { .boundary($0.boundary.id) })
        #expect(items.map(\.world) == h.controller.scene.boundaries.map(\.rect))
        #expect(items.contains { $0.text.hasPrefix("Internet banking. Boundary around") })
    }
}
