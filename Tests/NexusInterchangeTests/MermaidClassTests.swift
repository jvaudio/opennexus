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

    /// A class diagram whose title is `title`.
    func blank(_ title: String) -> Canvas {
        var e = CanvasEditor(Canvas(id: "c1", title: title, type: Self.type))
        e.update(e.canvas.root) { $0.text = title }
        return e.canvas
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

    /// An endpoint that starts with `o` isn't read as an aggregation's end (review of #71).
    @Test func endpointsStartingWithOAreNames() throws {
        let (c, _) = try load(
            """
            classDiagram
                A -->order
                Car --owner
                Fish --o Pond
                Lake --oPond
            """)
        #expect(
            rels(c) == [
                "A association order []", "Car association owner []", "Pond aggregation Fish []",
                "Lake association oPond []",
            ])
    }

    /// Plain links are kept, as the nearest kind: approximated, not "not converted"
    /// (review of #71). Arrows a class diagram doesn't have are still not converted.
    @Test func plainLinksAreApproximations() throws {
        let (_, report) = try load(
            """
            classDiagram
                Dog -- Cat
                Cat .. Mouse
                Dog <|--|> Cat
            """)
        #expect(report.approximated.map(\.0) == ["Plain links (kept as an association or a dependency)"])
        #expect(report.approximated.first?.1 == 2)
        #expect(report.skipped.map(\.0) == ["Two-way relationships and arrows a class diagram doesn’t have"])
    }

    /// A title YAML would misread is quoted, and quoted titles read back without their quotes
    /// (review of #71). A plain title stays plain.
    @Test func titlesAreYAMLScalars() throws {
        for title in ["Orders: pending", "Vehicles #1", "\"Quoted\" \\ slash", "- list", "Plain title"] {
            let canvas = blank(title)
            let out = MermaidFormat.export(canvas)
            let back = try load(out).0
            #expect(back.nodes[back.root]?.text == title, "\(title) → \(out)")
        }
        #expect(MermaidFormat.export(blank("Plain title")).hasPrefix("---\ntitle: Plain title\n"))
        #expect(MermaidFormat.export(blank("Orders: pending")).hasPrefix("---\ntitle: \"Orders: pending\"\n"))
        for (written, title) in [
            ("\"Shapes\"", "Shapes"), ("'It''s'", "It's"), ("\"Tab\\there\"", "Tab\there"), ("Plain", "Plain"),
            ("\"\\u0053hapes\"", "Shapes"), ("\"\\x41\\U0001F600\\/\"", "A😀/"), ("\"a\\qb\"", "a\\qb"),
            ("Shapes # draft", "Shapes"),
        ] {
            let back = try load("---\ntitle: \(written)\n---\nclassDiagram\n    class A\n").0
            #expect(back.nodes[back.root]?.text == title, "\(written)")
        }
    }

    /// A title YAML would read as null, a boolean, a number or a date is quoted, so it stays
    /// a string in any YAML reader, Mermaid's included (review of #71).
    @Test func titlesThatReadAsOtherTypesAreQuoted() throws {
        for title in [
            "null", "Null", "~", "true", "False", "yes", "No", "on", "OFF", "y", "123", "-4", "+5", "1.5e3",
            "0x1F", "0o17", ".5", ".inf", "-.Inf", ".NaN", "2024-01-01", "12:30", "2024 roadmap",
        ] {
            let out = MermaidFormat.export(blank(title))
            #expect(out.hasPrefix("---\ntitle: \"\(title)\"\n"), "\(title) → \(out)")
            let back = try load(out).0
            #expect(back.nodes[back.root]?.text == title, "\(title)")
        }
        for title in ["nullable", "Truth", "Yesterday", "Shapes 2", "Version-1", "inf"] {
            #expect(MermaidFormat.export(blank(title)).hasPrefix("---\ntitle: \(title)\n"), "\(title)")
        }
    }

    /// A title's line breaks and control characters survive export and import, escaped in
    /// double quotes on one line (review of #71).
    @Test func titleLineBreaksRoundTrip() throws {
        let out = MermaidFormat.export(blank("First\nSecond\u{2028}Third\u{07}"))
        #expect(out.hasPrefix("---\ntitle: \"First\\nSecond\\u2028Third\\u0007\"\n---\n"), "\(out)")
        let back = try load(out).0
        #expect(back.nodes[back.root]?.text == "First\nSecond\u{2028}Third\u{07}")
        let read = try load("---\ntitle: \"First\\nSecond\"\n---\nclassDiagram\n    class A\n").0
        #expect(MermaidFormat.export(read).hasPrefix("---\ntitle: \"First\\nSecond\"\n"))
    }

    /// A combining mark right after a quote or an escape joins it into one Swift `Character`;
    /// quotes and escapes are still read (review of #71).
    @Test func combiningMarksAfterEscapesRoundTrip() throws {
        let mark = "\u{0301}"
        for title in [
            "A\n\(mark)B",  // after `\n`
            "Say \"\(mark)hi\" \\\(mark)x",  // after `\"` and `\\`
            "Bell\u{07}\(mark)",  // after `\u0007`'s last digit
            "\(mark): x",  // starts with a mark, quoted for `: `: after the opening `"`
            "\(mark)\t\(mark)",  // after the opening `"` and after `\t`
        ] {
            let written = MermaidFormat.yamlScalar(title)
            #expect(written.unicodeScalars.first == "\"", "\(title.debugDescription) is quoted")
            #expect(MermaidFormat.yamlValue(written) == title, "\(title.debugDescription) → \(written)")
            let back = try load(MermaidFormat.export(blank(title))).0
            #expect(back.nodes[back.root]?.text == title, "\(title.debugDescription) through a file")
        }
        // Single quotes too: `'` and `''` before a mark.
        #expect(MermaidFormat.yamlValue("'\(mark)x'") == "\(mark)x")
        #expect(MermaidFormat.yamlValue("'It''\(mark)s'") == "It'\(mark)s")
    }

    /// A title is checked for YAML's indicators as scalars, not characters: `[`, `#`, `: `
    /// and ` #` with a combining mark on them are one Swift character each but still YAML's,
    /// so the title is quoted and comes back whole (review of #71).
    @Test func indicatorsWithCombiningMarksAreQuoted() throws {
        let mark = "\u{0301}"
        for title in [
            "[\(mark)Title",  // a flow sequence
            "#\(mark)Title",  // a comment: the title would be lost
            "a #\(mark)b",  // a comment after a space
            "a: \(mark)b",  // a mapping
            "a:\(mark) b",  // `:` with a mark on it: plain would do, but it's quoted all the same
            "Title:\(mark)",  // ends in `:` with a mark on it
            "-\(mark)1",  // a sequence entry
            "#\u{FE0F}\u{20E3} Tags",  // the keycap emoji: `#` and two marks
        ] {
            let written = MermaidFormat.yamlScalar(title)
            #expect(written.unicodeScalars.first == "\"", "\(title.debugDescription) is quoted: \(written)")
            #expect(MermaidFormat.yamlValue(written) == title, "\(title.debugDescription) → \(written)")
            let back = try load(MermaidFormat.export(blank(title))).0
            #expect(back.nodes[back.root]?.text == title, "\(title.debugDescription) through a file")
        }
        // A mark elsewhere changes nothing.
        #expect(MermaidFormat.yamlScalar("Caf\(mark)e") == "Caf\(mark)e")
    }

    /// A co-editing replica's id (`n12-k3x9qa`) makes a fallback name with `_`, which reads
    /// back whole: the hyphen would end the name (review of #71).
    @Test func fallbackNamesAreIdentifiers() throws {
        var c = blank("Names")
        c.idSuffix = "-k3x9qa"
        var e = CanvasEditor(c)
        let a = try e.addChild(of: e.canvas.root, text: "Order Item")
        let b = try e.addChild(of: e.canvas.root, text: "Line Item")
        #expect(a.rawValue.contains("-") && b.rawValue.contains("-"))
        let out = MermaidFormat.export(e.canvas)
        #expect(!out.contains("class C\(a.rawValue)"), "\(out)")
        let back = try load(out).0
        #expect(back.compartmentTops.map { back.nodes[$0]?.text ?? "" } == ["Order Item", "Line Item"], "\(out)")
    }

    /// A class that falls back to `C` and its id never takes another class's name, whichever
    /// comes first; each comes back as its own class (review of #71).
    @Test func fallbackNamesNeverCollide() throws {
        var c = blank("Names")
        var e = CanvasEditor(c)
        let spaced = try e.addChild(of: c.root, text: "Order Item")
        _ = try e.addChild(of: c.root, text: "C\(spaced.rawValue)")
        _ = try e.addChild(of: c.root, text: "Order Item")
        c = e.canvas
        let out = MermaidFormat.export(c)
        let back = try load(out).0
        #expect(
            back.compartmentTops.map { back.nodes[$0]?.text ?? "" } == [
                "Order Item", "C\(spaced.rawValue)", "Order Item",
            ], "\(out)")
    }
}
