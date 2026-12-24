import AppKit
import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange
@testable import NexusKeys
@testable import NexusScene

/// OPN-140: the state machine, built with keys only. As `ClassDiagramTests` and
/// `ERDiagramTests`, this drives the canvas through the key handling the app's window uses
/// (`CanvasHarness`: real key events into the canvas view and its editor), which stands in for
/// an XCUITest (D749).
@MainActor
@Suite(.serialized) struct StateDiagramTests {
    static let type = DiagramType(rawValue: "stateDiagram")

    /// "text (kind)" for each state, in order.
    func states(_ c: Canvas) -> [String] {
        let parents = c.parentMap()
        return c.subtree(c.root).filter { $0 != c.root }.map { id in
            "\(c.nodes[id]?.text ?? "") (\(DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue ?? "-"))"
        }
    }

    /// Each transition, with how it is drawn.
    func transitions(_ c: Canvas) -> [String] {
        c.relationships.map { r in
            let ends = [r.from, r.to].map { $0.topic.flatMap { c.nodes[$0]?.text } ?? "-" }
            let look = "\(r.kind ?? "-") \(r.line) \(r.dash) \(r.ends) \(r.width) \(r.labelStyle)"
            return "\(ends[0]) -> \(ends[1]) [\(r.label)] \(look)"
        }
    }

    func node(_ h: CanvasHarness, _ text: String) throws -> NodeID {
        try #require(h.canvas.nodes.first { $0.value.text == text }?.key, "no topic \(text)")
    }

    /// The type's answers, from its package.
    @Test func theTypeAnswersAsItsPackageSays() {
        let t = Self.type
        #expect(t.defaultStructure == .graphRight)
        #expect(t.displayName == "State Machine")
        #expect(DiagramDescriptor[t].rootText == "States")
        #expect(DiagramDescriptor[t].export.mermaid == "state")
        #expect(DiagramDescriptor[t].compartments.isEmpty)
        #expect(defaultTopicText(type: t, depth: 1) == "State" && defaultTopicText(type: t, depth: 2) == "State")
        #expect(DiagramCatalog.isTechnical(t) && !DiagramCatalog.asksForNodeTypes(t) && DiagramCatalog.rootIsTitle(t))
        #expect(
            DiagramCatalog.nodeTypes(for: t).map(\.slug) == ["state", "start", "end", "choice", "fork", "join"])
        #expect(DiagramDescriptor[t].kit?.edgeKinds.map(\.id) == ["transition"])
    }

    /// Tab, Return, `/` and Connect mode: a start and an end, four states, and transitions with
    /// an event, a guard and an action, one of them back to an earlier state.
    func build() -> CanvasHarness {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Order"), width: 1400, height: 900)
        #expect(h.canvas.type == Self.type)
        h.controller.beginEditing(replacingWith: "")
        h.type("Order")
        h.press("return")

        // Tab on the title: a state, made the start with `/start`.
        h.press("tab")
        h.type("Start")
        h.press("return")
        h.press("/")
        h.type("start")
        h.press("return")
        // Tab on a state: its transition's label, left empty here, then the next state's name.
        h.press("tab")
        #expect(h.controller.mode == .edit && h.controller.edit?.element != nil, "the label first")
        h.press("return")
        #expect(h.controller.mode == .edit && h.controller.edit?.element == nil, "then the name")
        h.type("Pending")
        h.press("return")
        #expect(h.controller.mode == .select && h.text(h.controller.selection.primary) == "Pending")

        // Connect mode to a name nothing has: a new state, and the transition's label.
        h.press("shift+cmd+l")
        h.type("Cancelled")
        h.press("return")
        h.type("cancel [not paid]")
        h.press("return")
        h.press("esc")
        #expect(h.text(h.controller.selection.primary) == "Pending")

        // An event, a guard and an action; Tab goes from the label to the name as Return does.
        h.press("tab")
        h.type("pay [amount ok] / send receipt")
        h.press("tab")
        h.type("Paid")
        h.press("return")
        #expect(h.text(h.controller.selection.primary) == "Paid")
        // Connect mode to a state there is.
        h.press("shift+cmd+l")
        h.type("cancelled")
        h.press("return")
        h.type("refund")
        h.press("return")
        h.press("esc")

        h.press("tab")
        h.type("ship")
        h.press("return")
        h.type("Shipped")
        h.press("return")
        // Back to an earlier state.
        h.press("shift+cmd+l")
        h.type("pending")
        h.press("return")
        h.type("reopen")
        h.press("return")
        h.press("esc")
        h.press("tab")
        h.press("return")
        h.type("End")
        h.press("return")
        h.press("/")
        h.type("end")
        h.press("return")
        return h
    }

    @Test func buildsAStateMachineWithKeysOnly() throws {
        let h = build()
        let c = h.canvas
        #expect(
            states(c) == [
                "Start (start)", "Pending (state)", "Cancelled (state)", "Paid (state)", "Shipped (state)", "End (end)",
            ])
        #expect(c.nodes[c.root]?.text == "Order")
        #expect(c.nodes[c.root]?.children.count == 6, "every state is under the title, none under another")
        let look = "transition curved solid [\"none\", \"filled-arrow\"] 1.5 plain"
        #expect(
            transitions(c) == [
                "Start -> Pending [] \(look)", "Pending -> Cancelled [cancel [not paid]] \(look)",
                "Pending -> Paid [pay [amount ok] / send receipt] \(look)", "Paid -> Cancelled [refund] \(look)",
                "Paid -> Shipped [ship] \(look)", "Shipped -> Pending [reopen] \(look)", "Shipped -> End [] \(look)",
            ])

        // Laid out left to right from the start; nothing overlaps and nothing is refused.
        let scene = h.controller.scene
        #expect(scene.refusals.isEmpty)
        let order = try ["Start", "Pending", "Paid", "Shipped", "End"].map {
            try #require(scene.nodes[try node(h, $0)]?.frame.rect)
        }
        for (a, b) in zip(order, order.dropFirst()) { #expect(a.maxX < b.minX) }
        let boxes = try c.subtree(c.root).map { try #require(scene.nodes[$0]?.frame.rect) }
        for (i, a) in boxes.enumerated() { for b in boxes.dropFirst(i + 1) { #expect(!a.intersects(b)) } }

        // The offscreen render, nothing selected.
        h.press("esc")
        h.press("shift+cmd+0")
        let rep = try #require(h.renderOffscreen(scale: 2))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let out =
            ProcessInfo.processInfo.environment["OPENNEXUS_STATE_RENDER"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory.appending(path: "opn-140-state-diagram.png")
        try png.write(to: out)
    }

    /// The built diagram exports to Mermaid, imports back as the same states and transitions,
    /// drawn the same, and exports again to the same text.
    @Test func roundTripsThroughMermaid() throws {
        let h = build()
        let text = MermaidFormat.export(h.canvas)
        #expect(
            text == """
                ---
                title: Order
                ---
                stateDiagram-v2
                    [*] --> Pending
                    Pending --> Cancelled : cancel [not paid]
                    Pending --> Paid : pay [amount ok] / send receipt
                    Paid --> Cancelled : refund
                    Paid --> Shipped : ship
                    Shipped --> Pending : reopen
                    Shipped --> [*]

                """)
        let imported = try Interchange.importFile(name: "s.mmd", data: Data(text.utf8))
        let back = try #require(imported.canvases.first)
        #expect(back.type == Self.type && back.nodes[back.root]?.text == "Order")
        #expect(states(back) == states(h.canvas))
        #expect(transitions(back) == transitions(h.canvas))
        #expect(imported.report.notConverted == 0)
        #expect(MermaidFormat.export(back) == text)
    }

    /// Tab while a state is being named adds the next one too; Return adds a state with no
    /// transition.
    @Test func tabWhileNamingAddsTheNextState() throws {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Door"), width: 1200, height: 800)
        h.press("tab")
        h.type("Open")
        h.press("tab")
        h.press("return")
        h.type("Closed")
        h.press("return")
        #expect(states(h.canvas) == ["Open (state)", "Closed (state)"])
        #expect(h.canvas.relationships.count == 1)
        h.press("return")
        h.type("Locked")
        h.press("return")
        #expect(states(h.canvas) == ["Open (state)", "Closed (state)", "Locked (state)"])
        #expect(h.canvas.relationships.count == 1)
    }

    /// A transition's label is a label, whatever it says: a kind's name, a class diagram's arrow
    /// or an entity relationship's cardinality typed there names no kind. Reset Style keeps it a
    /// transition.
    @Test func aLabelIsAlwaysALabel() throws {
        let h = build()
        let id = try #require(h.canvas.relationships.first { $0.label == "ship" }?.id)
        func r() throws -> Relationship { try #require(h.canvas.relationships.first { $0.id == id }) }
        for text in ["Transition", "--|> x", "||--o{", "1 to 0+"] {
            h.controller.beginEditingElement(.relationship(id))
            #expect(h.controller.protocolSuggestions.isEmpty)
            h.controller.commitEdit()
            h.controller.commitElementText(.relationship(id), text)
            #expect(try r().label == text && r().kind == "transition")
        }
        h.controller.perform("Style") {
            $0.updateRelationship(id) {
                $0.ends = ["dot", "none"]
                $0.dash = "dotted"
                $0.line = "zigzag"
            }
        }
        h.controller.resetElementStyle(.relationship(id))
        #expect(try r().kind == "transition" && r().line == "curved" && r().dash == "solid")
        #expect(try r().ends == ["none", "filled-arrow"])
    }

    /// Nothing leads into a start or out of an end: such a transition is flagged with its reason.
    @Test func startsAndEndsRefuseTheWrongWay() throws {
        var e = CanvasEditor(Canvas(id: "c1", title: "S", type: Self.type))
        let ids = try ["Start", "Idle", "End"].map { try e.addChild(of: e.canvas.root, text: $0) }
        e.update(ids[0]) { $0.nodeType = .start }
        e.update(ids[2]) { $0.nodeType = .end }
        e.connect(ids[0], to: ids[1])
        e.connect(ids[1], to: ids[2])
        #expect(ConnectionRules.check(e.canvas).isEmpty)
        e.connect(ids[1], to: ids[0])
        e.connect(ids[2], to: ids[1])
        #expect(
            ConnectionRules.check(e.canvas).map(\.why) == [
                "Nothing leads into the start.", "Nothing leads out of an end.",
            ])
    }

    /// A transition from a state to itself draws as a loop over it, its label clear of it.
    @Test func aTransitionToItselfIsALoop() {
        let box = CGRect(x: 100, y: 100, width: 120, height: 40)
        var r = Relationship(id: "r1", from: .topic("a"), to: .topic("a"), label: "tick")
        r.line = "curved"
        let g = RelationshipGeometry.make(r, from: box, to: box)
        #expect(g.start.y < box.minY && g.end.y < box.minY && g.start.x < box.midX && g.end.x > box.midX)
        #expect(!g.path.boundingBoxOfPath.intersects(box))
        #expect(g.path.boundingBoxOfPath.height > 20)
        #expect(g.endAngle > 0, "the arrow points down, into the state")
    }

    /// The type's Mermaid flavour can be chosen as the default in Settings › Export.
    @Test func theFlavourIsInSettings() throws {
        let row = try #require(SettingsSchema.allRows.first { $0.2.key == "export.flavour" }?.2)
        guard case .menu(let options) = row.kind else {
            Issue.record("the flavour is a menu")
            return
        }
        #expect(options.map(\.value).contains("state"))
        #expect(MermaidFormat.Flavour(rawValue: "state") != nil)
    }

    // MARK: Transitions to the same state, refusals and the panel (OPN-371)

    /// Connect mode offers the state it starts from, last: typing its name makes a transition to
    /// itself, which exports as one. Other types' Connect mode is as before.
    @Test func connectMakesATransitionToItself() throws {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Door"), width: 1200, height: 800)
        h.press("tab")
        h.type("Open")
        h.press("tab")
        h.press("return")
        h.type("Closed")
        h.press("return")
        let closed = try node(h, "Closed")
        h.press("shift+cmd+l")
        let state = try #require(h.controller.connect)
        #expect(state.candidates.last?.end == .topic(closed), "offered, after every other")
        #expect(state.target?.end != .topic(closed))
        h.type("closed")
        #expect(h.controller.connect?.target?.end == .topic(closed))
        h.press("return")
        h.type("knock")
        h.press("return")
        h.press("esc")
        #expect(
            transitions(h.canvas).last
                == "Closed -> Closed [knock] transition curved solid [\"none\", \"filled-arrow\"] 1.5 plain")
        #expect(MermaidFormat.export(h.canvas).contains("    Closed --> Closed : knock\n"))
        #expect(h.controller.toast == nil, "nothing refused")

        // Not from the title, and not on a type whose relationships aren't transitions.
        h.controller.select(h.canvas.root)
        h.press("shift+cmd+l")
        #expect(h.controller.connect?.candidates.contains { $0.end == .topic(h.canvas.root) } == false)
        h.press("esc")
        let map = CanvasHarness(model: launchPlanDocument())
        let main = try node(map, "Pricing")
        map.controller.select(main)
        map.press("shift+cmd+l")
        #expect(map.controller.connect?.candidates.contains { $0.end == .topic(main) } == false)
    }

    /// Several transitions from a state to itself are loops apart from each other: the first over
    /// the state, drawn as one alone is, the second under it, their labels clear of each other,
    /// and the third over the first.
    @Test func transitionsToItselfDontLieOnEachOther() throws {
        var c = Canvas(id: "c1", title: "S", type: Self.type)
        var undo = UndoStack()
        c.edit("Loops", undo: &undo) { e in
            let idle = try! e.addChild(of: e.canvas.root, text: "Idle")
            for label in ["tick", "retry", "wait"] { e.connect(idle, to: idle, label: label) }
        }
        let h = CanvasHarness(model: DocumentModel(canvases: [c]), width: 1200, height: 800)
        let scene = h.controller.scene
        let box = try #require(scene.nodes[try node(h, "Idle")]?.frame.rect)
        let drawn = scene.relationships.map { scene.geometry(of: $0, from: box, to: box) }
        #expect(drawn.count == 3)
        let alone = RelationshipGeometry.make(scene.relationships[0].relationship, from: box, to: box)
        #expect(drawn[0].path == alone.path)
        let boxes = drawn.map(\.path.boundingBoxOfPath)
        #expect(boxes[0].maxY < box.minY && boxes[1].minY > box.maxY && boxes[2].maxY < box.minY)
        #expect(boxes[2].minY < boxes[0].minY - 20)
        #expect(drawn[1].endAngle < 0, "the arrow under it points up, into the state")
        let labels = zip(scene.relationships, drawn).map { r, g in
            scene.labelRect(of: r, g, size: Scene.labelSize(r.relationship))
        }
        #expect(!labels[0].intersects(labels[1]) && !labels[0].intersects(box) && !labels[1].intersects(box))
    }

    /// Tab on an end, and Connect mode into a start or out of an end, draw a transition the type
    /// refuses: its reason, the package's own words, is said as it is drawn.
    @Test func aRefusedTransitionSaysWhy() throws {
        let h = build()
        h.controller.select(try node(h, "End"))
        #expect(h.controller.toast == nil)
        h.press("tab")
        #expect(h.controller.toast?.text == "Nothing leads out of an end.")
        #expect(h.controller.mode == .edit && h.controller.edit?.element != nil, "the transition is still added")
        h.press("esc")

        let other = build()
        other.controller.select(try node(other, "Paid"))
        other.press("tab")
        #expect(other.controller.toast == nil, "an allowed one says nothing")
        other.press("return")
        other.type("Refunded")
        other.press("return")
        other.controller.select(try node(other, "Paid"))
        other.press("shift+cmd+l")
        other.type("start")
        other.press("return")
        #expect(other.controller.toast?.text == "Nothing leads into the start.")
    }

    /// The format panel's "Technical type" lists the type's own relationship kinds, once each, so
    /// it shows what a class, ER or state relationship is, and choosing one draws it so.
    @Test func thePanelListsTheTypesKinds() throws {
        for id in ["classDiagram", "erDiagram", "stateDiagram"] {
            let type = DiagramType(rawValue: id)
            var c = Canvas(id: "c1", title: "", type: type)
            var undo = UndoStack()
            c.edit("Two", undo: &undo) { e in
                let a = try! e.addChild(of: e.canvas.root, text: "A")
                let b = try! e.addChild(of: e.canvas.root, text: "B")
                e.connect(a, to: b)
            }
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            let kinds = try #require(DiagramDescriptor[type].kit?.edgeKinds)
            func section() throws -> RelationshipSection {
                RelationshipSection(controller: h.controller, rel: try #require(h.canvas.relationships.first))
            }
            let options = try section().kindOptions
            #expect(Array(options.prefix(kinds.count).map(\.0)) == kinds.map(\.id), "\(id)")
            #expect(options.prefix(kinds.count).map(\.1) == kinds.map { $0.name ?? "" }, "\(id)")
            #expect(Set(options.map(\.0)).count == options.count, "\(id): each once")
            #expect(options.contains { $0.0 == "relationship" } && options.contains { $0.0 == "dataflow" })
            let last = try #require(kinds.last)
            try section().choose(last.id)
            let r = try #require(h.canvas.relationships.first)
            #expect(r.kind == last.id && r.line == last.line && r.ends == last.ends, "\(id): drawn as its kind")
            try section().choose("relationship")
            #expect(h.canvas.relationships.first?.kind == nil)
        }
        // On any other type the menu is as it was.
        let map = CanvasHarness(model: launchPlanDocument())
        let rel = Relationship(id: "r1", from: .topic("n1"), to: .topic("n2"))
        let plain = RelationshipSection(controller: map.controller, rel: rel).kindOptions
        #expect(plain.map(\.0) == RelationshipSection.kinds.map(\.0))
    }
}
