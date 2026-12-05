import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange

/// OPN-138: Mermaid `classDiagram` imports as the class diagram type and exports from it.
/// See `docs/plans/0.6-uml-class.md`, "Mermaid".
@Suite struct MermaidClassTests {
    static let type = DiagramType(rawValue: "classDiagram")

    func load(_ text: String) throws -> (Canvas, ImportReport) {
        let imported = try Interchange.importFile(name: "c.mmd", data: Data(text.utf8))
        return (try #require(imported.canvases.first), imported.report)
    }

    func id(_ c: Canvas, _ text: String) throws -> NodeID {
        try #require(c.nodes.first { $0.value.text == text }?.key, "no topic \(text)")
    }

    func kind(_ c: Canvas, _ text: String) throws -> String? {
        DiagramCatalog.effectiveType(try id(c, text), in: c, parents: c.parentMap())?.rawValue
    }

    func members(_ c: Canvas, _ text: String) throws -> [String] {
        try c.nodes[id(c, text)]?.children.map { c.nodes[$0]?.text ?? "" } ?? []
    }

    func rels(_ c: Canvas) -> [String] {
        c.relationships.map { r in
            let (a, b) = r.topics!
            return "\(c.nodes[a]!.text) \(r.kind ?? "-") \(c.nodes[b]!.text) [\(r.label)]"
        }
    }

    /// Members in a body and after `:`, visibility, static and abstract markers, return types,
    /// generics in names and members.
    @Test func membersAndGenerics() throws {
        let (c, _) = try load(
            """
            classDiagram
                class Animal {
                    +String name
                    -int age$
                    +eat(food) bool
                    +sleep()*
                }
                class Box~T~ {
                    +List~T~ items
                    +put(item T) void
                }
                Animal : +breathe()
                Dog : +bark()
                Box : +size() int
            """)
        #expect(c.type == Self.type)
        #expect(
            try members(c, "Animal") == ["+String name", "-int age$", "+eat(food) bool", "+sleep()*", "+breathe()"])
        #expect(try kind(c, "+String name") == "attribute" && kind(c, "-int age$") == "attribute")
        #expect(try kind(c, "+eat(food) bool") == "method" && kind(c, "+breathe()") == "method")
        #expect(try members(c, "Box<T>") == ["+List<T> items", "+put(item T) void", "+size() int"])
        #expect(try members(c, "Dog") == ["+bark()"], "a member after `:`, not a relationship `D o g`")
        #expect(c.relationships.isEmpty)
        #expect(try kind(c, "Box<T>") == "class")
        let out = MermaidFormat.export(c)
        #expect(out.contains("    class Box~T~ {\n        +List~T~ items\n"))
        #expect(out.contains("        +breathe()\n"))
    }

    /// Every arrow, either way round, stored from its source; plain links read as an
    /// association or a dependency and are reported.
    @Test func arrowsBothWays() throws {
        let (c, report) = try load(
            """
            classDiagram
                Animal <|-- Dog
                Cat --|> Animal
                Shape <|.. Circle
                Square ..|> Shape
                Car *-- Wheel
                Engine --* Car
                Pond o-- Duck
                Fish --o Pond
                Owner --> Dog
                Dog <-- Vet
                Dog ..> Food
                Water <.. Duck
                Dog -- Cat
                Cat .. Mouse
            """)
        #expect(
            rels(c) == [
                "Dog inheritance Animal []", "Cat inheritance Animal []", "Circle realization Shape []",
                "Square realization Shape []", "Car composition Wheel []", "Car composition Engine []",
                "Pond aggregation Duck []", "Pond aggregation Fish []", "Owner association Dog []",
                "Vet association Dog []", "Dog dependency Food []", "Duck dependency Water []",
                "Dog association Cat []", "Cat dependency Mouse []",
            ])
        #expect(report.text.contains("Plain links"))
        let kinds = DiagramDescriptor[Self.type].kit?.edgeKinds ?? []
        for r in c.relationships {
            let k = try #require(kinds.first { $0.id == r.kind })
            #expect(r.ends == k.ends && r.dash == k.dash && r.line == k.line)
        }
    }

    /// Cardinality has no field: it folds into the label, and exports back as label text.
    @Test func cardinalityFoldsIntoTheLabel() throws {
        let (c, _) = try load(
            """
            classDiagram
                Customer "1" --> "*" Order : places
                Order "1" *-- "1..*" LineItem
                Student "0..*" <-- Course : enrolls
            """)
        #expect(
            rels(c) == [
                "Customer association Order [1 places *]", "Order composition LineItem [1 → 1..*]",
                "Course association Student [enrolls 0..*]",
            ])
        #expect(MermaidFormat.export(c).contains("    Customer --> Order : 1 places *\n"))
    }

    /// Annotations in the body or before the name set the class's kind; others are reported.
    /// Notes go on their class or on the title.
    @Test func annotationsAndNotes() throws {
        let (c, report) = try load(
            """
            ---
            title: Shapes
            ---
            classDiagram
                class Shape {
                    <<interface>>
                    +area() double
                }
                <<abstract>> Base
                class Color {
                    <<enumeration>>
                    RED
                    GREEN
                }
                class Level {
                    <<enum>>
                }
                class Repo {
                    <<service>>
                }
                note for Shape "Anything with an area"
                note "Drawn from the spec"
            """)
        #expect(c.nodes[c.root]?.text == "Shapes")
        #expect(try kind(c, "Shape") == "interface")
        #expect(try kind(c, "Base") == "abstract")
        #expect(try kind(c, "Color") == "enum" && kind(c, "Level") == "enum")
        #expect(try kind(c, "Repo") == "class")
        #expect(try members(c, "Color") == ["RED", "GREEN"])
        #expect(try c.nodes[id(c, "Shape")]?.note?.text == "Anything with an area")
        #expect(c.nodes[c.root]?.note?.text == "Drawn from the spec")
        #expect(report.text.contains("Class annotations other than"))
        let out = MermaidFormat.export(c)
        #expect(out.hasPrefix("---\ntitle: Shapes\n---\nclassDiagram\n"))
        #expect(out.contains("    class Color {\n        <<enumeration>>\n        RED\n        GREEN\n    }\n"))
        #expect(out.contains("    note for Shape \"Anything with an area\"\n"))
        #expect(out.contains("    note \"Drawn from the spec\"\n"))
    }

    /// Labels, namespaces, styling and the arrows a class diagram doesn't have: classes are
    /// kept, the rest is reported.
    @Test func unsupportedIsReported() throws {
        let (c, report) = try load(
            """
            classDiagram
                direction RL
                namespace Shapes {
                    class Triangle
                    class Square["Square shape"]
                }
                class Pen:::highlight
                Triangle <|--|> Square
                Pen ()-- Triangle
                style Pen fill:#f9f
                classDef highlight fill:#ff0
                click Pen href "https://example.com"
            """)
        #expect(c.compartmentTops.map { c.nodes[$0]?.text ?? "" } == ["Triangle", "Square shape", "Pen"])
        #expect(c.relationships.isEmpty)
        for line in [
            "Mermaid class namespaces", "Mermaid styling and click handlers", "Two-way relationships",
            "Lollipop interfaces",
        ] {
            #expect(report.text.contains(line), "\(line)")
        }
        // A label that isn't an identifier exports under a generated name with the label.
        let square = try id(c, "Square shape")
        #expect(MermaidFormat.export(c).contains("    class C\(square.rawValue)[\"Square shape\"]\n"))
    }
}
