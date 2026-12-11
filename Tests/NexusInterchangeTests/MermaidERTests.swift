import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange

/// OPN-139: Mermaid `erDiagram` imports as the entity relationship type and exports from it.
/// See `docs/plans/0.6-er-diagram.md`, "Mermaid".
@Suite struct MermaidERTests {
    static let type = DiagramType(rawValue: "erDiagram")

    func load(_ text: String) throws -> (Canvas, ImportReport) {
        let imported = try Interchange.importFile(name: "e.mmd", data: Data(text.utf8))
        return (try #require(imported.canvases.first), imported.report)
    }

    func id(_ c: Canvas, _ text: String) throws -> NodeID {
        try #require(c.nodes.first { $0.value.text == text }?.key, "no topic \(text)")
    }

    func kind(_ c: Canvas, _ text: String) throws -> String? {
        DiagramCatalog.effectiveType(try id(c, text), in: c, parents: c.parentMap())?.rawValue
    }

    func columns(_ c: Canvas, _ text: String) throws -> [String] {
        try c.nodes[id(c, text)]?.children.map { c.nodes[$0]?.text ?? "" } ?? []
    }

    func rels(_ c: Canvas) -> [String] {
        c.relationships.map { r in
            let (a, b) = r.topics!
            return "\(c.nodes[a]!.text) \(r.ends[0]) \(r.dash) \(r.ends[1]) \(c.nodes[b]!.text) [\(r.label)]"
        }
    }

    /// Mermaid's own example: entities, attributes with keys and comments, every marker, both
    /// lines, a front-matter title.
    @Test func mermaidsExample() throws {
        let (c, report) = try load(
            """
            ---
            title: Order example
            ---
            erDiagram
                CUSTOMER ||--o{ ORDER : places
                ORDER ||--|{ LINE-ITEM : contains
                CUSTOMER }|..|{ DELIVERY-ADDRESS : uses
                CUSTOMER {
                    string name
                    string custNumber PK "the customer's number"
                    string sector
                }
                ORDER {
                    int orderNumber PK
                    string deliveryAddress FK
                }
                LINE-ITEM {
                    string productCode PK,FK
                    int quantity
                    float pricePerUnit
                }
            """)
        #expect(c.type == Self.type)
        #expect(c.nodes[c.root]?.text == "Order example")
        #expect(
            c.compartmentTops.map { c.nodes[$0]?.text ?? "" } == ["CUSTOMER", "ORDER", "LINE-ITEM", "DELIVERY-ADDRESS"])
        #expect(
            try columns(c, "CUSTOMER") == [
                "string name", "string custNumber PK \"the customer's number\"", "string sector",
            ])
        #expect(try columns(c, "LINE-ITEM") == ["string productCode PK, FK", "int quantity", "float pricePerUnit"])
        #expect(try kind(c, "CUSTOMER") == "entity")
        #expect(try kind(c, "int orderNumber PK") == "key" && kind(c, "string deliveryAddress FK") == "column")
        #expect(try kind(c, "string productCode PK, FK") == "key")
        #expect(
            rels(c) == [
                "CUSTOMER exactly-one solid zero-or-more ORDER [places]",
                "ORDER exactly-one solid one-or-more LINE-ITEM [contains]",
                "CUSTOMER one-or-more dashed one-or-more DELIVERY-ADDRESS [uses]",
            ])
        #expect(
            c.relationships.map { $0.kind ?? "-" } == [
                "exactlyOneToZeroOrMore", "exactlyOneToOneOrMore", "oneOrMoreToOneOrMore",
            ])
        #expect(c.relationships.allSatisfy { $0.line == "straight" && $0.width == 1.5 && $0.labelStyle == "plain" })
        #expect(report.notConverted == 0 && report.approximations == 0)
    }

    /// Every marker on either side of the line, Mermaid's words, quoted labels, an empty one.
    @Test func everyCardinality() throws {
        let (c, _) = try load(
            """
            erDiagram
                A |o--o| B : "zero or one"
                A ||--|| B : one
                A }o--o{ B : many
                A }|--|{ B : "one or more"
                A o|..|o B : x
                A |{-.}| B : y
                A }o.-o{ B : z
                A 1 to zero or more B : words
                A only one optionally to 1+ B : "optional words"
                A many(0) to many(1) B : ""
            """)
        #expect(
            rels(c) == [
                "A zero-or-one solid zero-or-one B [zero or one]",
                "A exactly-one solid exactly-one B [one]",
                "A zero-or-more solid zero-or-more B [many]",
                "A one-or-more solid one-or-more B [one or more]",
                "A zero-or-one dashed zero-or-one B [x]",
                "A one-or-more dashed one-or-more B [y]",
                "A zero-or-more dashed zero-or-more B [z]",
                "A exactly-one solid zero-or-more B [words]",
                "A exactly-one dashed one-or-more B [optional words]",
                "A zero-or-more solid one-or-more B []",
            ])
        #expect(c.relationships.allSatisfy { $0.kind != nil })
    }

    /// Entity aliases name the entity's topic; quoted names and Unicode names are read; an
    /// entity named on its own, or with empty braces, has no columns.
    @Test func aliasesAndNames() throws {
        let (c, _) = try load(
            """
            erDiagram
                p[Person] {
                    string firstName
                }
                a["Customer Account"] {
                    string email UK
                }
                p ||--o| a : has
                "Gift card" }o--|| a : "paid with"
                Café
                EMPTY {}
            """)
        #expect(
            c.compartmentTops.map { c.nodes[$0]?.text ?? "" } == [
                "Person", "Customer Account", "Gift card", "Café", "EMPTY",
            ])
        #expect(
            rels(c) == [
                "Person exactly-one solid zero-or-one Customer Account [has]",
                "Gift card zero-or-more solid exactly-one Customer Account [paid with]",
            ])
        #expect(try columns(c, "EMPTY") == [] && columns(c, "Café") == [])
    }

    /// Styling, direction and statements an entity relationship diagram doesn't have are
    /// reported, not kept.
    @Test func whatIsNotKeptIsReported() throws {
        let (c, report) = try load(
            """
            erDiagram
                direction LR
                CUSTOMER:::vip {
                    string name
                }
                classDef vip fill:#f96
                style CUSTOMER fill:#f9f
                accTitle: Customers
                CUSTOMER <--> ORDER
            """)
        #expect(c.compartmentTops.map { c.nodes[$0]?.text ?? "" } == ["CUSTOMER"])
        #expect(try columns(c, "CUSTOMER") == ["string name"])
        #expect(
            report.skipped.map(\.0) == [
                "Mermaid styling and direction", "Mermaid accessibility title and description", "ER diagram statement",
            ])
        #expect(report.skipped.first?.1 == 4)
    }

    /// Exported: names Mermaid can't read get an alias, columns that aren't Mermaid's are kept
    /// as a comment, labels are quoted when they're more than a word, caps that aren't
    /// cardinalities read as one to many, and a dashed line as non-identifying.
    @Test func exportsWhatItCanAndKeepsTheRest() throws {
        var e = CanvasEditor(Canvas(id: "c1", title: "Orders: 2026", type: Self.type))
        e.update(e.canvas.root) { $0.text = "Orders: 2026" }
        let root = e.canvas.root
        let order = try e.addChild(of: root, text: "Order line")
        _ = try e.addChild(of: order, text: "decimal(10,2) total")
        _ = try e.addChild(of: order, text: "notes")
        let other = try e.addChild(of: root, text: "Order line")
        let rid = e.connect(order, to: other, label: #"has "many""#)
        e.updateRelationship(rid) {
            $0.ends = ["none", "arrow"]
            $0.dash = "dashed"
        }
        let text = MermaidFormat.export(e.canvas)
        let o = order.rawValue.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        let t = other.rawValue.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        #expect(
            text == """
                ---
                title: "Orders: 2026"
                ---
                erDiagram
                    E\(String(o))["Order line"] {
                        string decimal_10_2__total "decimal(10,2) total"
                        string notes "notes"
                    }
                    E\(String(t))["Order line"]
                    E\(String(o)) ||..o{ E\(String(t)) : "has #quot;many#quot;"

                """)
        let (back, _) = try load(text)
        #expect(back.nodes[back.root]?.text == "Orders: 2026")
        #expect(back.compartmentTops.map { back.nodes[$0]?.text ?? "" } == ["Order line", "Order line"])
        #expect(back.relationships.first?.label == #"has "many""#)
    }

    /// Any canvas exports as `erDiagram` when asked: main topics as entities.
    @Test func otherTypesExportAsEntities() throws {
        var e = CanvasEditor(Canvas(id: "c1", title: "Map", type: .mindmap))
        let a = try e.addChild(of: e.canvas.root, text: "Users")
        _ = try e.addChild(of: a, text: "int id PK")
        let text = MermaidFormat.export(e.canvas, flavour: .er)
        #expect(text.contains("erDiagram\n    Users {\n        int id PK\n    }\n"))
    }
}
