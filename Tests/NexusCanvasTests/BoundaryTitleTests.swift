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
        #expect(text.frame.origin == place.rect.origin)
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
                if !place.isBacked { #expect(title.frame.minX == place.rect.minX, "\(name): \(b.title.text)") }
                #expect(b.rect.minX <= place.rect.minX && place.rect.maxX <= b.rect.maxX, "\(name): \(b.title.text)")
            }
            #expect((r.elements.titlesLayer.sublayers?.count ?? 0) == backed, "\(name)")
            #expect(BoundaryLayoutTests.overTitles(s).isEmpty, "\(name): \(BoundaryLayoutTests.overTitles(s))")
            print("titles: \(name), \(places.count); \(slid) slid, \(backed) backed")
        }
    }

    /// The backing has the canvas's colour, and hides the line, in every theme (PNG, and so PDF and
    /// Present, which draw the same layers).
    @Test(arguments: Theme.builtIn.map(\.id)) func theBackingIsTheCanvasInEveryTheme(_ theme: String) throws {
        let doc = Self.document()
        var o = ImageExporter.Options()
        o.theme = theme
        let scene = ImageExporter.controller(doc, canvas: doc.canvasOrder[0], o).scene
        let title = try #require(scene.boundaryTitles().values.first)
        #expect(title.isBacked)
        let rect = ImageExporter.contentRect(doc, canvas: doc.canvasOrder[0], o)
        for background in [ImageExporter.Background.theme, .white, .transparent] {
            o.background = background
            let image = try #require(ImageExporter.image(doc, canvas: doc.canvasOrder[0], o))
            #expect(Self.isBacked(image, title, in: rect, by: scene.canvasColor), "\(theme), \(background)")
        }
        o.background = .theme
        let svg = SVGExporter.export(doc, canvas: doc.canvasOrder[0], o)
        let group = try #require(svg.components(separatedBy: "<g class=\"boundary-title\">").dropFirst().first)
        #expect(group.components(separatedBy: "</g>")[0].contains("fill=\"\(SVGExporter.hex(scene.canvasColor))\""))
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
