import AppKit
import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange
@testable import NexusKeys
@testable import NexusScene

/// OPN-139: the entity relationship diagram, built with keys only. As `ClassDiagramTests`,
/// this drives the canvas through the key handling the app's window uses (`CanvasHarness`:
/// real key events into the canvas view and its editor); CI has no Automation permission for
/// an XCUITest (OPN-44).
@MainActor
@Suite(.serialized) struct ERDiagramTests {
    static let type = DiagramType(rawValue: "erDiagram")

    func node(_ h: CanvasHarness, _ text: String) throws -> NodeID {
        try #require(h.canvas.nodes.first { $0.value.text == text }?.key, "no topic \(text)")
    }

    func kind(_ h: CanvasHarness, _ text: String) throws -> NodeType? {
        let c = h.canvas
        return DiagramCatalog.effectiveType(try node(h, text), in: c, parents: c.parentMap())
    }

    func relationships(_ c: Canvas) -> [String] {
        c.relationships.map { r in
            let (a, b) = r.topics!
            return "\(c.nodes[a]!.text) \(r.kind ?? "-") \(r.dash) \(c.nodes[b]!.text) [\(r.label)]"
        }
    }

    /// The type's answers, from its package.
    @Test func theTypeAnswersAsItsPackageSays() {
        let t = Self.type
        #expect(t.defaultStructure == .graphRight)
        #expect(t.displayName == "Entity Relationship")
        #expect(DiagramDescriptor[t].rootText == "Entities")
        #expect(DiagramDescriptor[t].compartments == [.primaryKey, .column])
        #expect(DiagramDescriptor[t].export.mermaid == "er")
        #expect(defaultTopicText(type: t, depth: 1) == "Entity")
        #expect(DiagramCatalog.isTechnical(t) && !DiagramCatalog.asksForNodeTypes(t) && DiagramCatalog.rootIsTitle(t))
        // Every cardinality at each end is a kind, its ends the caps that draw it.
        let kinds = DiagramDescriptor[t].kit?.edgeKinds ?? []
        #expect(kinds.count == 16)
        #expect(Set(kinds.compactMap(\.ends)).count == 16)
        #expect(kinds.allSatisfy { $0.dash == nil && $0.name != nil })
        #expect(kinds.first?.ends == ["exactly-one", "zero-or-more"], "Connect draws one to many first")
    }

    /// Tab, Return and Connect mode: four entities with typed columns and keys, then four
    /// relationships, their cardinalities typed as Mermaid writes them, picked from the
    /// suggestions, and left as drawn.
    func build() throws -> CanvasHarness {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Shop"), width: 1400, height: 900)
        #expect(h.canvas.type == Self.type)
        h.controller.beginEditing(replacingWith: "")
        h.type("Shop")
        h.press("return")

        // Tab on the title: an entity; Tab while naming it: its first column; Tab while typing
        // a column: the next column.
        h.press("tab")
        h.type("CUSTOMER")
        h.press("tab")
        h.type("int id PK")
        h.press("tab")
        h.type("string name")
        h.press("return")
        // Tab on a selected column adds the next column, not a column of the column.
        h.press("tab")
        h.type("string email UK")
        h.press("return")
        h.press("up")
        h.press("up")
        h.press("up")
        #expect(h.text(h.controller.selection.primary) == "CUSTOMER")
        // Connect mode to a name nothing has: a new entity, and the relationship's label.
        h.press("shift+cmd+l")
        h.type("ADDRESS")
        h.press("return")
        #expect(h.controller.mode == .edit)
        h.type("lives at")
        h.press("return")
        #expect(h.controller.mode == .select)
        // The relationship stays selected (↩ would edit its label again); Esc goes back to
        // the entity.
        h.press("esc")
        #expect(h.controller.selectedElement == nil)
        #expect(h.text(h.controller.selection.primary) == "CUSTOMER")

        // Return on an entity: the next entity.
        h.press("return")
        h.type("ORDER")
        h.press("tab")
        h.type("int id PK")
        h.press("tab")
        h.type("int customer_id FK")
        // Return on a column: the next column.
        h.press("return")
        h.press("return")
        h.type("date placed")
        h.press("return")
        h.press("up")
        h.press("up")
        h.press("up")
        #expect(h.text(h.controller.selection.primary) == "ORDER")
        // A cardinality typed as Mermaid writes it, non-identifying (`..`), and a label. The
        // entity is found before ORDER's own `customer_id` column.
        h.press("shift+cmd+l")
        h.type("customer")
        h.press("return")
        h.type("}o..|| placed by")
        h.press("return")
        #expect(h.controller.mode == .select)
        h.press("esc")

        h.press("return")
        h.type("PRODUCT")
        h.press("tab")
        h.type("string sku PK")
        h.press("tab")
        h.type("decimal price")
        h.press("return")
        h.press("up")
        h.press("up")
        #expect(h.text(h.controller.selection.primary) == "PRODUCT")

        h.press("return")
        h.type("LINE-ITEM")
        h.press("tab")
        h.type("int order_id PK, FK")
        h.press("tab")
        h.type("string sku PK, FK")
        h.press("tab")
        h.type("int quantity")
        h.press("return")
        h.press("up")
        h.press("up")
        h.press("up")
        #expect(h.text(h.controller.selection.primary) == "LINE-ITEM")
        // Mermaid's markers alone: the kind, no label.
        h.press("shift+cmd+l")
        h.type("order")
        h.press("return")
        h.type("}|--||")
        h.press("return")
        // Picked from the suggestions: typing filters them, ↓ ↩ picks.
        h.press("shift+cmd+l")
        h.type("product")
        h.press("return")
        h.type("zero or more to e")
        #expect(h.controller.protocolSuggestions == [Loc.t("Zero or more to exactly one")])
        h.press("down")
        h.press("return")
        #expect(h.controller.mode == .select)
        return h
    }

    @Test func buildsAnERDiagramWithKeysOnly() throws {
        let h = try build()
        let c = h.canvas
        let tops = c.compartmentTops.map { c.nodes[$0]?.text ?? "" }
        #expect(tops == ["CUSTOMER", "ORDER", "PRODUCT", "LINE-ITEM", "ADDRESS"])
        for e in tops { #expect(try kind(h, e) == .entity, "\(e)") }
        // Columns are the entity's children, in typed order; a primary key is a key.
        func columns(_ entity: String) throws -> [String] {
            let parents = c.parentMap()
            return (c.nodes[try node(h, entity)]?.children ?? []).map { id in
                let k = DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue ?? "-"
                return "\(c.nodes[id]?.text ?? "") (\(k))"
            }
        }
        #expect(try columns("CUSTOMER") == ["int id PK (key)", "string name (column)", "string email UK (column)"])
        #expect(try columns("ORDER") == ["int id PK (key)", "int customer_id FK (column)", "date placed (column)"])
        #expect(try columns("PRODUCT") == ["string sku PK (key)", "decimal price (column)"])
        #expect(
            try columns("LINE-ITEM") == [
                "int order_id PK, FK (key)", "string sku PK, FK (key)", "int quantity (column)",
            ])
        #expect(try columns("ADDRESS") == [])
        #expect(c.nodes.values.filter { !$0.children.isEmpty }.count == 5)  // the title and four entities

        #expect(
            relationships(c) == [
                "CUSTOMER exactlyOneToZeroOrMore solid ADDRESS [lives at]",
                "ORDER zeroOrMoreToExactlyOne dashed CUSTOMER [placed by]",
                "LINE-ITEM oneOrMoreToExactlyOne solid ORDER []",
                "LINE-ITEM zeroOrMoreToExactlyOne solid PRODUCT []",
            ])
        let kinds = DiagramDescriptor[Self.type].kit?.edgeKinds ?? []
        for r in c.relationships {
            let k = try #require(kinds.first { $0.id == r.kind })
            #expect(r.ends == k.ends && r.line == k.line && r.width == k.width, "\(k.id) carries its look")
        }

        // Drawn as boxes: one compartments decor per entity (header | keys | columns), keys
        // above the other columns, no tree edge from an entity to its columns, and the
        // relationships' caps in crow's-foot notation.
        let scene = h.controller.scene
        let boxes = scene.decor.compactMap { d -> (NodeID, [CGFloat])? in
            if case .compartments(let n, let dividers, _, _, _, _, _) = d { return (n, dividers) }
            return nil
        }
        #expect(Set(boxes.map(\.0)) == Set(c.compartmentTops))
        #expect(boxes.allSatisfy { $0.1.count == 2 })
        let owners = c.compartmentOwners(parents: c.parentMap())
        #expect(!owners.isEmpty && scene.edges.allSatisfy { owners[$0.child] == nil })
        for (column, owner) in owners {
            let m = try #require(scene.nodes[column]?.frame.rect)
            let o = try #require(scene.nodes[owner]?.frame.rect)
            #expect(o.contains(CGPoint(x: m.midX, y: m.midY)), "\(c.nodes[column]!.text) is inside its entity")
        }
        let key = try #require(scene.nodes[try node(h, "int quantity")]?.frame.rect)
        for k in ["int order_id PK, FK", "string sku PK, FK"] {
            #expect(try #require(scene.nodes[try node(h, k)]?.frame.rect).maxY <= key.minY, "\(k) is above")
        }
        for cap in ["exactly-one", "zero-or-one", "one-or-more", "zero-or-more"] {
            let (path, _) = RelationshipGeometry.cap(cap, at: .zero, angle: 0, width: 1.5)
            #expect(path != nil, "\(cap) draws")
        }

        // The offscreen render (attached to the pull request), nothing selected.
        h.press("esc")
        h.press("shift+cmd+0")
        let rep = try #require(h.renderOffscreen(scale: 2))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let out =
            ProcessInfo.processInfo.environment["OPENNEXUS_ER_RENDER"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory.appending(path: "opn-139-er-diagram.png")
        try png.write(to: out)
    }

    /// The built diagram exports to Mermaid `erDiagram`, imports back, and the two models are
    /// the same: entities, their columns and keys in order, relationships with their
    /// cardinality, identifying line, kind and label; then exports again to the same text.
    @Test func roundTripsThroughMermaid() throws {
        let h = try build()
        let text = MermaidFormat.export(h.canvas)
        #expect(
            text == """
                ---
                title: Shop
                ---
                erDiagram
                    CUSTOMER {
                        int id PK
                        string name
                        string email UK
                    }
                    ORDER {
                        int id PK
                        int customer_id FK
                        date placed
                    }
                    PRODUCT {
                        string sku PK
                        decimal price
                    }
                    LINE-ITEM {
                        int order_id PK, FK
                        string sku PK, FK
                        int quantity
                    }
                    ADDRESS
                    CUSTOMER ||--o{ ADDRESS : "lives at"
                    ORDER }o..|| CUSTOMER : "placed by"
                    LINE-ITEM }|--|| ORDER : ""
                    LINE-ITEM }o--|| PRODUCT : ""

                """)
        let back = try #require(try Interchange.importFile(name: "s.mmd", data: Data(text.utf8)).canvases.first)
        #expect(back.type == Self.type)
        #expect(ERModel(back) == ERModel(h.canvas))
        #expect(MermaidFormat.export(back) == text)
    }

    /// Tab while a column is typed adds the next column; Tab while naming the entity adds its
    /// first, as on the class diagram.
    @Test func tabWhileTypingAColumnAddsTheNextColumn() throws {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Library"), width: 1200, height: 800)
        h.press("tab")
        h.type("BOOK")
        h.press("tab")
        h.type("string isbn PK")
        h.press("tab")
        h.type("string title")
        h.press("return")
        let book = try node(h, "BOOK")
        #expect(h.canvas.nodes[book]?.children.map { h.text($0) } == ["string isbn PK", "string title"])
        #expect(h.canvas.nodes[try node(h, "string isbn PK")]?.children.isEmpty == true)
        #expect(try kind(h, "string isbn PK") == .primaryKey && kind(h, "string title") == .column)
    }

    /// Changing a relationship's cardinality by name keeps whether it is identifying; typing
    /// Mermaid's line sets it. Reset Style keeps both (they're meaning, not style).
    @Test func cardinalityChangesKeepTheLine() throws {
        let h = try build()
        let id = try #require(h.canvas.relationships.first { $0.label == "placed by" }?.id)
        func r() throws -> Relationship { try #require(h.canvas.relationships.first { $0.id == id }) }
        h.controller.commitElementText(.relationship(id), Loc.t("One or more to zero or one"))
        #expect(try r().kind == "oneOrMoreToZeroOrOne" && r().dash == "dashed" && r().label == "placed by")
        #expect(try r().ends == ["one-or-more", "zero-or-one"])
        h.controller.commitElementText(.relationship(id), "|o--o{")
        #expect(try r().kind == "zeroOrOneToZeroOrMore" && r().dash == "solid")
        h.controller.commitElementText(.relationship(id), "only one optionally to 1+ : owns")
        #expect(try r().kind == "exactlyOneToOneOrMore" && r().dash == "dashed" && r().label == "owns")
        h.controller.perform("Style") {
            $0.updateRelationship(id) {
                $0.ends = ["none", "arrow"]
                $0.color = "#D0021B"
            }
        }
        h.controller.resetElementStyle(.relationship(id))
        #expect(try r().ends == ["exactly-one", "one-or-more"] && r().dash == "dashed" && r().color != "#D0021B")
    }

    /// Connect mode finds an entity before the columns inside the source, however near they
    /// are or however alike their names.
    @Test func connectFindsTheEntityBeforeAColumn() throws {
        let h = try build()
        h.controller.select(try node(h, "ORDER"))
        h.controller.startConnect()
        let first = try #require(h.controller.connect?.candidates.first?.end.topic)
        #expect(h.canvas.compartmentTops.contains(first))
    }

    /// A relationship may end on a column (D780): Connect draws it without a refusal, Mermaid
    /// writes it to the entity, and the export sheet, the copy and the save say how many columns
    /// weren't kept.
    @Test func aRelationshipToAColumnExportsToItsEntity() throws {
        let h = try build()
        let entity = MermaidFormat.export(h.canvas)
        #expect(MermaidFormat.report(h.canvas).lines.isEmpty)
        let key = try node(h, "int customer_id FK")
        h.controller.select(key)
        h.controller.startConnect()
        let customer = try #require(h.canvas.nodes[node(h, "CUSTOMER")]?.children.first)
        #expect(h.controller.connect?.candidates.contains { $0.end == .topic(customer) } == true)
        h.controller.cancelConnect()
        let result = h.controller.perform("Relationship") { e in e.connect(key, to: customer) }
        let id = try #require(result)
        let line = try #require(h.controller.scene.relationships.first { $0.relationship.id == id })
        #expect(line.route != nil && !line.flagged && h.controller.scene.refusals.isEmpty)

        // One more line, between the entities; the rest is as it was.
        let text = MermaidFormat.export(h.canvas)
        let added = Set(text.split(separator: "\n")).subtracting(entity.split(separator: "\n"))
        #expect(added.count == 1 && added.first!.hasPrefix("    ORDER ") && added.first!.contains(" CUSTOMER : "))
        let report = MermaidFormat.report(h.canvas)
        #expect(report.lines == ["Column a relationship ends on (it ends on the entity) ×2"])
        // Another flavour says nothing: it has nothing to say it with.
        #expect(MermaidFormat.report(h.canvas, flavour: .mindmap).lines.isEmpty)

        h.controller.pasteboard = MemoryPasteboard()
        h.controller.copyMermaid()
        #expect(h.controller.toast?.text == "Copied as Mermaid · 2 items not carried over")
        var state = ExportState()
        state.format = .mermaid
        #expect(h.controller.mermaidReport(state) == report)
        h.controller.runExport(state)
        #expect(h.controller.toast?.text == "Saved as Mermaid · 2 items not carried over")
    }

    /// A relationship's cardinality from text: a kind's name, Mermaid's markers or words, with
    /// a label after them. Other text is a label.
    @Test func relationshipKindFromText() {
        let kinds = DiagramDescriptor[Self.type].kit?.edgeKinds ?? []
        func k(_ s: String) -> String? {
            CanvasController.relationshipKind(s, among: kinds).map {
                "\($0.kind.id)|\($0.label ?? "")|\($0.dash ?? "-")"
            }
        }
        #expect(k("Exactly one to zero or more") == "exactlyOneToZeroOrMore||-")
        #expect(k("||--o{") == "exactlyOneToZeroOrMore||solid")
        #expect(k("||--o{ places") == "exactlyOneToZeroOrMore|places|solid")
        #expect(k("}|..|{ : uses") == "oneOrMoreToOneOrMore|uses|dashed")
        #expect(k("o|--|{") == "zeroOrOneToOneOrMore||solid")
        #expect(k("1 to zero or more") == "exactlyOneToZeroOrMore||solid")
        #expect(k("0+ optionally to many(1) has") == "zeroOrMoreToOneOrMore|has|dashed")
        #expect(k("places") == nil)
        #expect(k("1 to many") == nil)
        #expect(k("||-o{") == nil)
        // A class diagram's arrows aren't cardinalities.
        #expect(k("--|>") == nil)
    }

    /// Mermaid's column form: type, name, keys and a comment.
    @Test func columnsReadAsMermaidWritesThem() {
        #expect(ERColumn("int id PK") == ERColumn(type: "int", name: "id", keys: ["PK"]))
        #expect(ERColumn("string sku pk,fk") == ERColumn(type: "string", name: "sku", keys: ["PK", "FK"]))
        #expect(ERColumn("string sku PK FK")?.text == "string sku PK, FK")
        #expect(ERColumn(#"date placed "when it was placed""#)?.comment == "when it was placed")
        #expect(ERColumn(#"int id PK "the key""#)?.text == #"int id PK "the key""#)
        #expect(ERColumn("name") == nil)
        #expect(ERColumn("int id primary") == nil)
        #expect(ERColumn("int id PK")?.isPrimaryKey == true && ERColumn("int id FK")?.isPrimaryKey == false)
        // Tabs separate as spaces do; a comma still can't sit in the type or the name.
        #expect(ERColumn("int\tid\tPK, FK") == ERColumn(type: "int", name: "id", keys: ["PK", "FK"]))
        #expect(ERColumn("int\tid,x\tPK") == nil)
        #expect(ERColumn("int,x id PK") == nil)
        // A comment runs from its first quote to its last, so it may hold quotes.
        #expect(
            ERColumn(#"int id PK "the "real" key""#)
                == ERColumn(type: "int", name: "id", keys: ["PK"], comment: #"the "real" key"#))
    }

    /// In SVG, a zero-or cap's circle hides the line with what the export draws behind it: the
    /// canvas, or white when a dark canvas exports on white.
    @Test func hollowCapsFillWithTheExportsBackground() throws {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Dark"), width: 900, height: 600)
        let id = h.controller.canvasID
        h.store.commitDocument("Look", focus: id) { d in
            var e = CanvasEditor(d.canvases[id]!)
            let a = try! e.addChild(of: e.canvas.root, text: "A")
            let b = try! e.addChild(of: e.canvas.root, text: "B")
            let r = e.connect(a, to: b, label: "")
            e.updateRelationship(r) { $0.ends = ["zero-or-one", "zero-or-more"] }
            d.canvases[id] = e.canvas
            d.canvases[id]!.style.theme = "graphite"
        }
        let canvas = SVGExporter.hex(h.controller.scene.canvasColor)
        #expect(canvas != "#FFFFFF", "the theme is dark")
        func caps(_ background: ImageExporter.Background) -> [String] {
            var io = ImageExporter.Options()
            io.background = background
            let svg = SVGExporter.export(h.store.model, canvas: id, io)
            // The relationship's group: its line, then its two caps.
            let group = svg.components(separatedBy: "class=\"relationship\"")[1].components(separatedBy: "</g>")[0]
            return group.matches(of: /<path d="[^"]*" fill="(?<fill>[^"]*)"/).dropFirst().map { String($0.fill) }
        }
        #expect(caps(.theme) == [canvas, canvas])
        #expect(caps(.white) == ["#FFFFFF", "#FFFFFF"])
        #expect(caps(.transparent) == [canvas, canvas])
    }
}

/// What an entity relationship diagram says, independent of ids and layout.
struct ERModel: Equatable {
    var title: String
    var entities: [String]
    var relationships: [String]

    init(_ c: Canvas) {
        let parents = c.parentMap()
        title = c.nodes[c.root]?.text ?? ""
        entities = c.compartmentTops.map { top in
            let kind = DiagramCatalog.effectiveType(top, in: c, parents: parents)?.rawValue ?? "-"
            let columns = c.subtree(top).filter { $0 != top }.map { m in
                "\(c.nodes[m]?.text ?? ""):\(DiagramCatalog.effectiveType(m, in: c, parents: parents)?.rawValue ?? "-")"
            }
            return "\(c.nodes[top]?.text ?? "") \(kind) {\(columns.joined(separator: ", "))}"
        }
        relationships = c.relationships.map { r in
            let (a, b) = r.topics ?? (c.root, c.root)
            return
                "\(c.nodes[a]?.text ?? "") \(r.kind ?? "-") \(c.nodes[b]?.text ?? "") [\(r.label)] \(r.ends) \(r.dash) \(r.line) \(r.width)"
        }
    }
}
