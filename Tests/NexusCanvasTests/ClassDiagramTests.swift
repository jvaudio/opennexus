import AppKit
import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange
@testable import NexusKeys
@testable import NexusScene

/// OPN-138: the UML class diagram, built with keys only. CI has no Automation permission for an
/// XCUITest (OPN-44), so this drives the canvas through the same key handling the app's window
/// uses (`CanvasHarness`: real key events into the canvas view and its editor).
@MainActor
@Suite(.serialized) struct ClassDiagramTests {
    static let type = DiagramType(rawValue: "classDiagram")

    func node(_ h: CanvasHarness, _ text: String) throws -> NodeID {
        try #require(h.canvas.nodes.first { $0.value.text == text }?.key, "no topic \(text)")
    }

    func kind(_ h: CanvasHarness, _ text: String) throws -> NodeType? {
        let c = h.canvas
        return DiagramCatalog.effectiveType(try node(h, text), in: c, parents: c.parentMap())
    }

    /// The type's answers, from its package: they were a row of `DescriptorTests`' table until
    /// OPN-330 kept that table to the sixteen code-era types.
    @Test func theTypeAnswersAsItsPackageSays() {
        let t = Self.type
        #expect(t.defaultStructure == .graphRight)
        #expect(t.displayName == "Class Diagram")
        #expect(DiagramDescriptor[t].rootText == "Classes")
        #expect((0...2).map { defaultTopicText(type: t, depth: $0) } == ["attribute", "Class", "attribute"])
        #expect(DiagramCatalog.isTechnical(t) && !DiagramCatalog.asksForNodeTypes(t) && DiagramCatalog.rootIsTitle(t))
    }

    /// Tab, Return, `/` and Connect mode: three classes and an interface with their attributes
    /// and methods, then an inheritance, a realization and a composition from Car.
    func build() throws -> CanvasHarness {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Vehicles"), width: 1200, height: 800)
        #expect(h.canvas.type == Self.type)
        h.controller.beginEditing(replacingWith: "")
        h.type("Vehicles")
        h.press("return")

        // Tab on the title: a class; Tab while naming it: its first member.
        h.press("tab")
        h.type("Vehicle")
        h.press("tab")
        h.type("+speed: int")
        h.press("return")
        // Members are written in UML's spacing as they're committed (Preferences ▸ Editing).
        #expect(h.text(h.controller.selection.primary) == "+ speed: int")
        // Tab on a member adds the next member, not a member of the member.
        h.press("tab")
        h.type("+move()")
        h.press("return")
        h.press("up")
        h.press("up")
        #expect(h.text(h.controller.selection.primary) == "Vehicle")

        // Return on a class: the next class.
        h.press("return")
        h.type("Wheel")
        h.press("tab")
        h.type("-size: int")
        h.press("return")
        h.press("up")
        #expect(h.text(h.controller.selection.primary) == "Wheel")

        h.press("return")
        h.type("Drivable")
        h.press("return")
        // `/interface` makes it an interface.
        h.press("/")
        h.type("interface")
        h.press("return")
        h.press("tab")
        h.type("+start()")
        h.press("return")
        h.press("up")
        #expect(h.text(h.controller.selection.primary) == "Drivable")

        h.press("return")
        h.type("Car")
        h.press("tab")
        h.type("-owner: String")
        h.press("return")
        // Return on a member: the next member.
        h.press("return")
        h.type("+drive()")
        h.press("return")
        h.press("up")
        h.press("up")
        #expect(h.text(h.controller.selection.primary) == "Car")

        // Connect mode, then the relationship's kind: picked from the suggestions…
        h.press("shift+cmd+l")
        h.type("vehicle")
        h.press("return")
        #expect(h.controller.mode == .edit)
        h.type("inh")
        #expect(h.controller.protocolSuggestions == [Loc.t("Inheritance")])
        h.press("down")
        h.press("return")
        #expect(h.controller.mode == .select)
        // …typed as a Mermaid arrow…
        h.press("shift+cmd+l")
        h.type("drivable")
        h.press("return")
        h.type("..|>")
        h.press("return")
        // …or an arrow and a label.
        h.press("shift+cmd+l")
        h.type("wheel")
        h.press("return")
        h.type("*-- wheels")
        h.press("return")
        #expect(h.controller.mode == .select)
        return h
    }

    @Test func buildsAClassDiagramWithKeysOnly() throws {
        let h = try build()
        let c = h.canvas
        let tops = c.compartmentTops.map { c.nodes[$0]?.text ?? "" }
        #expect(tops == ["Vehicle", "Wheel", "Drivable", "Car"])
        #expect(try kind(h, "Vehicle") == .umlClass && kind(h, "Car") == .umlClass && kind(h, "Wheel") == .umlClass)
        #expect(try kind(h, "Drivable") == "interface")
        for a in ["+ speed: int", "- size: int", "- owner: String"] { #expect(try kind(h, a) == .attribute, "\(a)") }
        for m in ["+move()", "+start()", "+drive()"] { #expect(try kind(h, m) == .method, "\(m)") }
        // Members are the class's children, in typed order; none has members of its own.
        let car = try node(h, "Car")
        #expect(c.nodes[car]?.children.map { c.nodes[$0]?.text ?? "" } == ["- owner: String", "+drive()"])
        let vehicle = try node(h, "Vehicle")
        #expect(c.nodes[vehicle]?.children.map { c.nodes[$0]?.text ?? "" } == ["+ speed: int", "+move()"])
        #expect(c.nodes.values.filter { $0.children.isEmpty == false }.count == 5)  // title + four classes

        let rels = c.relationships.map { r -> String in
            let (a, b) = r.topics!
            return "\(c.nodes[a]!.text) \(r.kind ?? "-") \(c.nodes[b]!.text) [\(r.label)]"
        }
        #expect(
            rels == [
                "Car inheritance Vehicle []", "Car realization Drivable []", "Car composition Wheel [wheels]",
            ])
        let kinds = DiagramDescriptor[Self.type].kit?.edgeKinds ?? []
        for r in c.relationships {
            let k = try #require(kinds.first { $0.id == r.kind })
            #expect(r.ends == k.ends && r.dash == k.dash && r.line == k.line, "\(k.id) carries its look")
        }

        // Drawn as UML boxes: one compartments decor per class (header | attributes | methods),
        // no tree edge from a class to its members, «interface» over the interface.
        let scene = h.controller.scene
        let boxes = scene.decor.compactMap { d -> (NodeID, [CGFloat])? in
            if case .compartments(let n, let dividers, _, _, _, _, _) = d { return (n, dividers) }
            return nil
        }
        #expect(Set(boxes.map(\.0)) == Set(c.compartmentTops))
        #expect(boxes.allSatisfy { $0.1.count == 2 })
        #expect(scene.nodes[try node(h, "Drivable")]?.tech.kicker == "«interface»")
        let members = Set(c.compartmentOwners(parents: c.parentMap()).keys)
        #expect(!members.isEmpty && scene.edges.allSatisfy { !members.contains($0.child) })

        // Every member sits inside its class's box.
        let owners = c.compartmentOwners(parents: c.parentMap())
        for (member, owner) in owners {
            let m = try #require(scene.nodes[member]?.frame.rect)
            let o = try #require(scene.nodes[owner]?.frame.rect)
            #expect(o.contains(CGPoint(x: m.midX, y: m.midY)), "\(c.nodes[member]!.text) is inside its class")
        }

        // The offscreen render (attached to the pull request).
        h.press("shift+cmd+0")
        let rep = try #require(h.renderOffscreen(scale: 2))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let out =
            ProcessInfo.processInfo.environment["OPENNEXUS_CLASS_RENDER"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory.appending(path: "opn-138-class-diagram.png")
        try png.write(to: out)
    }

    /// The built diagram exports to Mermaid `classDiagram`, imports back, and the two models
    /// are the same: classes and their kinds, members in order, relationships with their kind,
    /// look and label, the title.
    @Test func roundTripsThroughMermaid() throws {
        let h = try build()
        let text = MermaidFormat.export(h.canvas)
        #expect(text.hasPrefix("---\ntitle: Vehicles\n---\nclassDiagram\n"))
        #expect(text.contains("    class Drivable {\n        <<interface>>\n        +start()\n    }\n"))
        #expect(text.contains("    Car --|> Vehicle\n"))
        #expect(text.contains("    Car ..|> Drivable\n"))
        #expect(text.contains("    Car *-- Wheel : wheels\n"))
        let back = try #require(try Interchange.importFile(name: "c.mmd", data: Data(text.utf8)).canvases.first)
        #expect(back.type == Self.type)
        #expect(ClassModel(back) == ClassModel(h.canvas))
        #expect(MermaidFormat.export(back) == text)
    }

    /// A relationship that ends on a member (a file made elsewhere: the package refuses it) is
    /// written to its class in Mermaid, and the report says so (D881).
    @Test func aMembersEndIsReportedOnExport() throws {
        var c = RouteSamples.classDiagram()
        #expect(MermaidFormat.report(c).lines.isEmpty)
        let film = RouteSceneTests.node(c, "+ minutes: int")
        let loan = RouteSceneTests.node(c, "+ due: Date")
        c = RouteSceneTests.edit(c) { e in e.connect(film, to: loan) }
        #expect(MermaidFormat.export(c).contains("    Film --> Loan\n"))
        #expect(MermaidFormat.report(c).lines == ["Member a relationship ends on (it ends on the class) ×2"])
        // A mind map written as classes has no members to lose.
        c.type = .mindmap
        #expect(MermaidFormat.report(c, flavour: .class).lines.isEmpty)
    }

    /// Tab while a member is being typed adds the next member to the class, as Tab does when
    /// the member is only selected; Tab while naming the class adds its first (review of #71).
    @Test func tabWhileTypingAMemberAddsTheNextMember() throws {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Shop"), width: 1200, height: 800)
        h.press("tab")
        h.type("Order")
        h.press("tab")
        h.type("+id: int")
        h.press("tab")
        h.type("+total()")
        h.press("return")
        let order = try node(h, "Order")
        #expect(h.canvas.nodes[order]?.children.map { h.text($0) } == ["+ id: int", "+total()"])
        #expect(h.canvas.nodes[try node(h, "+ id: int")]?.children.isEmpty == true)
    }

    /// ↑ from a class's first member reaches the class, however wide a long method makes the
    /// box; ↓ steps back down the rows (review of #71).
    @Test func upFromTheFirstMemberReachesItsClassInAWideBox() throws {
        let h = try build()
        let vehicle = try node(h, "Vehicle")
        h.controller.select(try node(h, "+move()"))
        h.press("return")
        h.type("+recalculateTheRouteAvoidingTollsAndFerries(origin: Point, destination: Point) Route")
        h.press("return")
        let speed = try node(h, "+ speed: int")
        let box = try #require(h.controller.scene.nodes[vehicle]?.frame.rect)
        let row = try #require(h.controller.scene.nodes[speed]?.frame.rect)
        #expect(box.width > row.width * 2, "the long method widens the box well past the first row")
        h.controller.select(speed)
        h.press("up")
        #expect(h.controller.selection.primary == vehicle)
        h.press("down")
        #expect(h.controller.selection.primary == speed)
        h.press("down")
        #expect(h.text(h.controller.selection.primary) == "+move()")
    }

    /// Changing a relationship's kind keeps the colour it was given (review of #71).
    @Test func kindChangeKeepsTheRelationshipsColour() throws {
        let h = try build()
        let id = try #require(h.canvas.relationships.first { $0.kind == "composition" }?.id)
        h.controller.perform("Colour") { $0.updateRelationship(id) { $0.color = "#D0021B" } }
        h.controller.commitElementText(.relationship(id), "Dependency")
        let r = try #require(h.canvas.relationships.first { $0.id == id })
        #expect(r.kind == "dependency" && r.dash == "dashed")
        #expect(r.color == "#D0021B")
    }

    /// A label that reads like a kind, committed unchanged, stays a label: the relationship
    /// keeps its kind (review of #71).
    @Test func unchangedLabelIsNotAKindCommand() throws {
        let h = try build()
        h.controller.select(try node(h, "Wheel"))
        h.press("shift+cmd+l")
        h.type("vehicle")
        h.press("return")
        h.type("*-- Inheritance")
        h.press("return")
        let r = try #require(h.canvas.relationships.last)
        #expect(r.kind == "composition" && r.label == "Inheritance")
        h.controller.beginEditingElement(.relationship(r.id))
        #expect(h.controller.mode == .edit)
        h.press("return")
        let after = try #require(h.canvas.relationships.first { $0.id == r.id })
        #expect(after.kind == "composition" && after.label == "Inheritance")
        // A new kind typed over it still sets the kind.
        h.controller.commitElementText(.relationship(r.id), "--|>")
        #expect(h.canvas.relationships.first { $0.id == r.id }?.kind == "inheritance")
    }

    /// A kind picked from the suggestions is applied even when its name is the label already
    /// (review of #71). As when it's typed, a kind's name alone leaves the label as it was.
    @Test func pickedKindAppliesEvenWhenItIsTheLabel() throws {
        let h = try build()
        let id = try #require(h.canvas.relationships.first { $0.kind == "composition" }?.id)
        h.controller.perform("Label") { $0.updateRelationship(id) { $0.label = Loc.t("Inheritance") } }
        h.controller.beginEditingElement(.relationship(id))
        #expect(h.controller.protocolSuggestions == [Loc.t("Inheritance")])
        h.press("down")
        h.press("return")
        let r = try #require(h.canvas.relationships.first { $0.id == id })
        #expect(r.kind == "inheritance" && r.label == Loc.t("Inheritance"), "a kind's name sets the kind only")
    }

    /// A suggestion highlighted in an edit that ended (Esc) isn't picked by a later edit's ↩:
    /// the label stays a label and the kind stays (review of #71). ↓ then ↩ in one edit still
    /// picks.
    @Test func aSuggestionDoesntOutliveItsEdit() throws {
        let h = try build()
        let id = try #require(h.canvas.relationships.first { $0.kind == "composition" }?.id)
        h.controller.perform("Label") { $0.updateRelationship(id) { $0.label = Loc.t("Inheritance") } }
        h.controller.beginEditingElement(.relationship(id))
        h.press("down")
        #expect(h.controller.suggestionIndex == 0)
        h.press("esc")
        #expect(h.controller.edit == nil)
        #expect(h.controller.suggestionIndex == nil)
        h.controller.beginEditingElement(.relationship(id))
        #expect(h.controller.suggestionIndex == nil)
        h.press("return")
        var r = try #require(h.canvas.relationships.first { $0.id == id })
        #expect(r.kind == "composition" && r.label == Loc.t("Inheritance"), "an unchanged label, not a pick")
        // Within one edit, ↓ then ↩ still picks.
        h.controller.beginEditingElement(.relationship(id))
        h.press("down")
        h.press("return")
        r = try #require(h.canvas.relationships.first { $0.id == id })
        #expect(r.kind == "inheritance")
    }

    /// All six kinds can be seen while choosing one: five on show, and the list follows ↓ to
    /// the sixth (review of #71).
    @Test func everyKindSuggestionCanBeSeen() throws {
        let h = try build()
        let id = try #require(h.canvas.relationships.first { $0.label.isEmpty }?.id)
        h.controller.beginEditingElement(.relationship(id))
        let all = h.controller.protocolSuggestions
        #expect(all.count == 6)
        #expect(h.controller.visibleSuggestions.map(\.index) == [0, 1, 2, 3, 4])
        for _ in 0..<6 { h.press("down") }
        #expect(h.controller.suggestionIndex == 5)
        #expect(h.controller.visibleSuggestions.map(\.index) == [1, 2, 3, 4, 5])
        #expect(h.controller.visibleSuggestions.last?.text == all[5])
        h.press("up")
        h.press("up")
        h.press("up")
        h.press("up")
        h.press("up")
        #expect(h.controller.visibleSuggestions.map(\.index) == [0, 1, 2, 3, 4])
    }

    /// Reset Style keeps a relationship's kind, with its kind's look (review of #71).
    @Test func resetStyleKeepsTheKind() throws {
        let h = try build()
        let id = try #require(h.canvas.relationships.first { $0.kind == "composition" }?.id)
        let before = try #require(h.canvas.relationships.first { $0.id == id })
        h.controller.perform("Style") {
            $0.updateRelationship(id) {
                $0.ends = ["none", "none"]
                $0.dash = "dotted"
                $0.color = "#D0021B"
            }
        }
        h.controller.resetElementStyle(.relationship(id))
        let r = try #require(h.canvas.relationships.first { $0.id == id })
        #expect(r.kind == "composition")
        #expect(r.ends == before.ends && r.dash == before.dash && r.line == before.line)
        #expect(r.color != "#D0021B")
    }

    /// A class's box draws its border pattern, fades with its class, and stays with its class
    /// in an export of part of the map (review of #71).
    @Test func classBoxFollowsItsClass() throws {
        let h = try build()
        let car = try node(h, "Car")
        h.controller.perform("Border") { e in
            e.update(car) {
                var st = $0.style ?? TopicStyle()
                st.border = "dashed"
                $0.style = st
            }
        }
        func box(_ s: Scene, _ id: NodeID) -> SceneDecor? {
            s.decor.first { if case .compartments(let n, _, _, _, _, _, _) = $0 { n == id } else { false } }
        }
        var scene = h.controller.scene
        let carBox = try #require(box(scene, car))
        let paint = DecorRenderer.paint(carBox, scene: scene)
        #expect(paint.dash != nil && paint.stroke != nil, "dashed, as the class's border is")
        #expect(DecorRenderer.paint(try #require(box(scene, try node(h, "Wheel"))), scene: scene).dash == nil)
        #expect(paint.opacity == 1)
        scene.nodes[car]?.opacity = 0.05
        #expect(DecorRenderer.paint(carBox, scene: scene).opacity == 0.05, "a filtered class's box fades with it")
        // Car and its members alone, without the diagram's title: Car's box stays, the
        // others go with their classes.
        let keep = Set(h.canvas.subtree(car))
        SceneBuilder.isolate(keep, root: h.canvas.root, in: &scene)
        #expect(box(scene, car) != nil)
        #expect(scene.decor.count == 1)
    }

    /// A class's gradient fill and its shadow are its box's: the gradient fills the box under
    /// its lines and the shadow is cast by its outline alone, on the canvas and in an SVG
    /// export. A solid box with no shadow draws as before (review of #71).
    @Test func classBoxDrawsItsGradientAndShadow() throws {
        let h = try build()
        let car = try node(h, "Car")
        let wheel = try node(h, "Wheel")
        func box(_ s: Scene, _ id: NodeID) throws -> SceneDecor {
            try #require(
                s.decor.first { if case .compartments(let n, _, _, _, _, _, _) = $0 { n == id } else { false } })
        }
        func svg() -> String { SVGExporter.export(h.controller.store.model, canvas: h.controller.canvasID, .init()) }
        let plain = svg()
        #expect(!plain.contains("decor box") && !plain.contains("linearGradient"))
        let wheelBefore = try box(h.controller.scene, wheel)

        h.controller.perform("Style") { e in
            e.update(car) {
                var st = $0.style ?? TopicStyle()
                st.fill = "gradient"
                st.shadow = "hard"
                $0.style = st
            }
        }
        let scene = h.controller.scene
        guard case .compartments(_, _, let fill, _, _, _, let shadow) = try box(scene, car) else { return }
        guard case .gradient = fill else { Issue.record("\(fill)"); return }
        #expect(shadow != nil)
        // The header topic draws neither: the box does.
        #expect(
            scene.nodes[car]?.appearance.fill == NodeAppearance.Fill.none && scene.nodes[car]?.appearance.shadow == nil)
        let paint = DecorRenderer.paint(try box(scene, car), scene: scene)
        #expect(paint.fill == nil && paint.gradient != nil && paint.shadow == shadow)
        // Wheel, solid with no shadow, is as it was.
        #expect(try box(scene, wheel) == wheelBefore)
        let solid = DecorRenderer.paint(wheelBefore, scene: scene)
        #expect(solid.fill != nil && solid.gradient == nil && solid.shadow == nil)

        // On the canvas: one box layer casts a shadow, by the box's outline; one gradient fills it.
        let renderer = DecorRenderer()
        renderer.update(scene: scene) { scene.nodes[$0]?.frame.rect }
        let carFrame = try #require(scene.nodes[car]?.frame.rect)
        let shapes = renderer.layer.sublayers?.compactMap { $0 as? CAShapeLayer } ?? []
        let casting = shapes.filter { $0.shadowOpacity > 0 }
        #expect(casting.count == 1)
        #expect(casting.first?.shadowPath?.boundingBoxOfPath == carFrame)
        #expect(casting.first.map { $0.zPosition < 0 } == true, "under the lines")
        let gradients = shapes.flatMap { $0.sublayers ?? [] }.compactMap { $0 as? CAGradientLayer }.filter {
            !$0.isHidden
        }
        #expect(gradients.count == 1 && gradients.first?.frame == carFrame)
        #expect(gradients.first?.colors?.count == 2)

        // In an SVG: Car's shadow, then its box filled with its gradient, its lines unfilled over it.
        let out = svg()
        #expect(try XMLDocument(data: Data(out.utf8)).rootElement() != nil)
        let lines = out.components(separatedBy: "\n")
        let boxes = lines.filter { $0.contains("class=\"decor box\"") }
        #expect(boxes.count == 1)
        #expect(boxes.first.map { $0.contains("fill=\"url(#") && !$0.contains("filter=") } == true, "\(boxes)")
        let shadows = lines.filter { $0.contains("class=\"decor box-shadow\"") }
        #expect(shadows.count == 1 && shadows.first?.contains("filter=\"url(#") == true, "\(shadows)")
        #expect(out.contains("<linearGradient") && out.contains("<feGaussianBlur in=\"SourceAlpha\""))
        #expect(!out.contains("stop-opacity"), "an opaque gradient's stops are as they were")
    }

    /// A class box's shadow in an SVG export is cast by its outline whatever its fill and
    /// border, and leaves a dashed border dashed; a translucent gradient keeps its alpha
    /// (review of #71 at 7f09f25).
    @Test func classBoxSVGShadowAndTranslucentGradient() throws {
        let h = try build()
        let car = try node(h, "Car")
        func style(_ change: @escaping (inout TopicStyle) -> Void) {
            h.controller.perform("Style") { e in
                e.update(car) {
                    var st = $0.style ?? TopicStyle()
                    change(&st)
                    $0.style = st
                }
            }
        }
        func svg() throws -> [String] {
            let out = SVGExporter.export(h.controller.store.model, canvas: h.controller.canvasID, .init())
            #expect(try XMLDocument(data: Data(out.utf8)).rootElement() != nil)
            return out.components(separatedBy: "\n")
        }
        func filter(_ line: String, in lines: [String]) -> String? {
            guard let r = line.range(of: "filter=\"url(#"), let end = line[r.upperBound...].firstIndex(of: ")")
            else { return nil }
            let id = line[r.upperBound..<end]
            return lines.first { $0.contains("<filter id=\"\(id)\"") }
        }

        // A translucent gradient: each stop keeps its alpha.
        style {
            $0.fill = "gradient"
            $0.fillColor = "#3366CC80"
        }
        var lines = try svg()
        let gradient = try #require(lines.first { $0.contains("<linearGradient") })
        #expect(gradient.components(separatedBy: "stop-opacity=").count == 3, "\(gradient)")
        #expect(gradient.contains("stop-opacity=\"0.5\""), "\(gradient)")

        // No fill, a dashed border and a hard shadow: the shadow comes from a painted outline
        // drawn with no stroke, and the border stays dashed.
        style {
            $0.fill = "none"
            $0.fillColor = nil
            $0.border = "dashed"
            $0.shadow = "hard"
        }
        lines = try svg()
        #expect(!lines.contains { $0.contains("class=\"decor box\"") }, "nothing to fill")
        var shadow = try #require(lines.first { $0.contains("class=\"decor box-shadow\"") })
        #expect(shadow.contains("fill=\"#000000\"") && !shadow.contains("stroke"), "\(shadow)")
        var only = try #require(filter(shadow, in: lines))
        #expect(only.contains("<feGaussianBlur in=\"SourceAlpha\"") && !only.contains("feDropShadow"), "\(only)")
        let border = try #require(
            lines.first { $0.contains("class=\"decor\"") && $0.contains("stroke-dasharray") })
        #expect(!border.contains("filter="), "\(border)")
        #expect(lines.firstIndex(of: shadow)! < lines.firstIndex(of: border)!, "the shadow is under the border")

        // No fill, no border and a hard shadow: the shadow still has a painted source.
        style { $0.border = "none" }
        lines = try svg()
        shadow = try #require(lines.first { $0.contains("class=\"decor box-shadow\"") })
        #expect(shadow.contains("fill=\"#000000\""), "\(shadow)")
        only = try #require(filter(shadow, in: lines))
        #expect(only.contains("feFlood") && only.contains("operator=\"in\""), "\(only)")
    }

    /// A relationship's kind: its name (as shown or its id), or a Mermaid arrow, with a label
    /// after the arrow. Other text is a label.
    @Test func relationshipKindFromText() {
        let kinds = DiagramDescriptor[Self.type].kit?.edgeKinds ?? []
        #expect(
            kinds.map(\.id) == [
                "association", "inheritance", "realization", "dependency", "aggregation", "composition",
            ])
        func k(_ s: String) -> String? {
            CanvasController.relationshipKind(s, among: kinds).map { "\($0.kind.id)|\($0.label ?? "")" }
        }
        #expect(k("Inheritance") == "inheritance|")
        #expect(k("composition") == "composition|")
        #expect(k("--|>") == "inheritance|")
        #expect(k("o-- parts") == "aggregation|parts")
        #expect(k("..>") == "dependency|")
        #expect(k("owns") == nil)
        #expect(CanvasController.relationshipKind("Inheritance", among: []) == nil)
    }
}

/// What a class diagram says, independent of ids and layout.
struct ClassModel: Equatable {
    var title: String
    var classes: [String]
    var relationships: [String]

    init(_ c: Canvas) {
        let parents = c.parentMap()
        title = c.nodes[c.root]?.text ?? ""
        classes = c.compartmentTops.map { top in
            let kind = DiagramCatalog.effectiveType(top, in: c, parents: parents)?.rawValue ?? "-"
            let members = c.subtree(top).filter { $0 != top }.map { m in
                "\(c.nodes[m]?.text ?? ""):\(DiagramCatalog.effectiveType(m, in: c, parents: parents)?.rawValue ?? "-")"
            }
            return
                "\(c.nodes[top]?.text ?? "") \(kind) {\(members.joined(separator: ", "))} note=\(c.nodes[top]?.note?.text ?? "")"
        }
        relationships = c.relationships.map { r in
            let (a, b) = r.topics ?? (c.root, c.root)
            return
                "\(c.nodes[a]?.text ?? "") \(r.kind ?? "-") \(c.nodes[b]?.text ?? "") [\(r.label)] \(r.ends) \(r.dash) \(r.line) \(r.width)"
        }
    }
}
