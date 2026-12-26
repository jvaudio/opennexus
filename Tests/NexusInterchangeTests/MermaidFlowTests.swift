import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange

/// OPN-404: whatever a person types, a flowchart, a swimlane, an architecture or data flow diagram, a
/// threat model and a mind map export to text Mermaid's parser accepts, and import back the same.
/// See `docs/plans/0.6-mermaid-flow-names.md`. Every text here that is an export was run through the
/// parsers of Mermaid 10.9.8, 11.12.0, 11.17.2 and 13.0.0, and so was every text of
/// `anyNameAndLabelSurvives`, whose count and hash are pinned.
@Suite struct MermaidFlowTests {
    /// The types that export as a plain flowchart.
    static let types = ["flowchart", "swimlane", "architecture", "dfd", "threatModel"]

    func load(_ text: String) throws -> (canvas: Canvas, report: ImportReport) {
        let imported = try Interchange.importFile(name: "f.mmd", data: Data(text.utf8))
        return (try #require(imported.canvases.first), imported.report)
    }

    func blank(_ type: String, _ root: String = "") -> CanvasEditor {
        var e = CanvasEditor(Canvas(id: "c1", title: "", type: DiagramType(rawValue: type)))
        e.update(e.canvas.root) { $0.text = root }
        return e
    }

    /// What a flowchart's text says of a canvas, independent of ids, order and layout. Its shapes tell
    /// apart a start or end, a decision, an input or output and any other step.
    struct Flow: Equatable {
        var steps: [String]
        /// The lines that join steps as the tree does, and those a relationship draws.
        var lines: [String]
        var groups: [String]

        /// `title`: a root that is no step: a diagram's title, or one made up to hold several steps.
        init(_ c: Canvas, title: NodeID?, untitled: String = "") {
            let parents = c.parentMap()
            func text(_ id: NodeID) -> String { c.nodes[id]?.text ?? "∅" }
            func end(_ e: RelationshipEnd) -> String {
                switch e {
                case .topic(let id): text(id)
                case .boundary(let id): "[\(c.boundaries.first { $0.id == id }.map { name($0.title) } ?? "∅")]"
                case .zone(let id): "[\(c.zones.first { $0.id == id }?.title ?? "∅")]"
                case .summary(let id): "summary \(id)"
                }
            }
            func name(_ s: String) -> String { s.isEmpty ? untitled : s }
            let ids = c.tops.flatMap { c.subtree($0) }.filter { $0 != title }
            steps = ids.map { id in
                let kind =
                    switch DiagramCatalog.effectiveType(id, in: c, parents: parents) {
                    case .start?, .end?: "start or end"
                    case .decision?: "decision"
                    case .io?: "io"
                    default: "step"
                    }
                return "\(text(id)) (\(kind))"
            }.sorted()
            let tree = ids.compactMap { id in
                parents[id].flatMap { $0 == title ? nil : "\(text($0)) → \(text(id)): \(c.nodes[id]?.edgeLabel ?? "")" }
            }
            let drawn = c.relationships.filter { r in title.map { ![r.from, r.to].contains(.topic($0)) } ?? true }
            lines = tree.sorted() + drawn.map { "\(end($0.from)) ⇢ \(end($0.to)): \($0.label)" }.sorted()
            func members(_ ids: [NodeID]) -> String {
                Set(ids.flatMap { c.subtree($0) }).map(text).sorted().joined(separator: " | ")
            }
            let ended = Set(c.relationships.flatMap { [$0.from.boundary, $0.to.boundary] }.compactMap(\.self))
            groups =
                (c.zones.map { "[\($0.title)] \(members($0.members))" }
                + c.boundaries.filter { title != nil || ended.contains($0.id) || untitled.isEmpty }
                .map { "[\(name($0.title))] \(members($0.nodes))" }).sorted()
        }
    }

    /// Exports `c`, reads it back, and expects the same diagram and nothing in the report.
    func roundTrip(_ c: Canvas, _ location: SourceLocation = #_sourceLocation) throws {
        let text = MermaidFormat.export(c)
        var report = ImportReport(source: "f.mmd", format: "Mermaid")
        let read = try MermaidFormat.parse(text, title: "f", report: &report)
        let back = CanvasBuilder.build(read, id: "c1", report: &report)
        let titled = DiagramCatalog.hasTitle(c.type)
        // An untitled boundary of a flowchart is written with the name D182 gives it.
        #expect(
            Flow(back, title: read.synthesizedRoot ? back.root : nil)
                == Flow(c, title: titled ? c.root : nil, untitled: titled ? "" : "Boundary"),
            "\(text)", sourceLocation: location)
        if titled, let title = c.nodes[c.root]?.text, !title.isEmpty {
            #expect(back.title == title, sourceLocation: location)
        }
        #expect(report.notConverted == 0 && report.approximations == 0, "\(report.lines)\n\(text)")
    }

    // MARK: Labels

    @Test func flowchartText() {
        var c = Canvas(id: "c1", title: "Reset", type: .flowchart, rootText: "Forgot password")
        var undo = UndoStack()
        c.edit("Seed", undo: &undo) { e in
            let q = try! e.addChild(of: e.canvas.root, text: "Account exists?")
            let y = try! e.addChild(of: q, text: "Create \"reset\" token")
            e.update(y) { $0.edgeLabel = "Yes" }
        }
        #expect(
            Mermaid.flowchart(c) == """
                flowchart TD
                    n1(["Forgot password"])
                    n2{"Account exists?"}
                    n3["Create #quot;reset#quot; token"]
                    n1 --> n2
                    n2 -->|Yes| n3

                """)
    }

    /// The ticket's labels: brackets, braces and quotes on a line, and a topic with no name. Ordinary
    /// labels are as they were.
    @Test func bracketsAndQuotesOnALine() throws {
        var e = blank("flowchart", "Start")
        let labels = ["Yes", "[x]", "{y}", "a \"q\"", "a|b", "a@b", "R&D v1.2", "one\ntwo", " x ", "a;b", "&lt b"]
        var ids: [NodeID] = []
        for l in labels {
            let id = try e.addChild(of: e.canvas.root, text: ids.isEmpty ? "" : "S\(ids.count)")
            e.update(id) { $0.edgeLabel = l }
            ids.append(id)
        }
        e.connect(ids[1], to: ids[2], label: "(z)")
        e.connect(ids[1], to: ids[1], label: "again")
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                flowchart TD
                    n1(["Start"])
                    n2["#32;"]
                    n3["S1"]
                    n4["S2"]
                    n5["S3"]
                    n6["S4"]
                    n7["S5"]
                    n8["S6"]
                    n9["S7"]
                    n10["S8"]
                    n11["S9"]
                    n12["S10"]
                    n1 -->|Yes| n2
                    n1 -->|"[x]"| n3
                    n1 -->|"{y}"| n4
                    n1 -->|"a #quot;q#quot;"| n5
                    n1 -->|"a|b"| n6
                    n1 -->|"a@b"| n7
                    n1 -->|R&D v1.2| n8
                    n1 -->|"one<br/>two"| n9
                    n1 -->|" x "| n10
                    n1 -->|"a;b"| n11
                    n1 -->|"#38;lt b"| n12
                    n3 -.->|"(z)"| n4
                    n3 -.->|again| n3

                """)
        try roundTrip(e.canvas)
    }

    /// A topic's id is its name in the text, a co-editor's too, unless Mermaid reads the id as a word of
    /// its own.
    @Test func idsAreNames() throws {
        var c = Canvas(id: "c1", title: "", type: .flowchart, rootText: "Start")
        let ids: [NodeID] = ["n2-k3x9qa", "end", "class-1", "n3--x", "N"]
        for id in ids { c.nodes[id] = Node(text: "to \(id.rawValue)", kind: .topic) }
        c.nodes[c.root]?.children = ids
        let text = MermaidFormat.export(c)
        #expect(
            text.hasSuffix(
                """
                    n1 --> n2-k3x9qa
                    n1 --> Nend
                    n1 --> Nclass_1
                    n1 --> Nn3__x
                    n1 --> N

                """))
        try roundTrip(c)
    }

    /// A relationship ends on what it says it does, a topic or a zone, when the topic's id is what a zone
    /// is called in the text.
    @Test func aTopicCalledAsAZoneIsATopic() throws {
        var e = blank("flowchart", "Start")
        let inside = try e.addChild(of: e.canvas.root, text: "Inside")
        try e.detach(inside, at: CanvasPoint(x: 500, y: 0))
        let zone = e.addZone(title: "Area", origin: CanvasPoint(x: 420, y: -80), members: [inside])
        var c = e.canvas
        let topic = NodeID("zone_\(zone)")
        c.nodes[topic] = Node(text: "Topic", kind: .topic)
        c.nodes[c.root]?.children = [topic]
        c.relationships = [
            Relationship(id: "r1", from: .topic(c.root), to: .topic(topic), label: "to the topic"),
            Relationship(id: "r2", from: .topic(c.root), to: .zone(zone), label: "to the zone"),
            Relationship(id: "r3", from: .zone(zone), to: .topic(topic), label: "both"),
        ]
        let text = MermaidFormat.export(c)
        #expect(
            text.hasSuffix(
                """
                    n1 -.->|to the topic| zone_\(zone)
                    n1 -.->|to the zone| Gzone_\(zone)
                    Gzone_\(zone) -.->|both| zone_\(zone)

                """), "\(text)")
        try roundTrip(c)
    }

    /// Mermaid's words and brackets in a mind map, whose ordinary names stand alone.
    @Test func mindMapNames() throws {
        var e = blank("mindmap", "Say \"hi\" (now)")
        let texts = [
            "Plan", "mindmap", "Mindmap of us", "mindmaps", "", "a\nb", "say \"hi\"", "(x)", "&copy", "R&D", " p ",
        ]
        for t in texts { _ = try e.addChild(of: e.canvas.root, text: t) }
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                mindmap
                  n1(("Say #quot;hi#quot; (now)"))
                    Plan
                    n3["mindmap"]
                    n4["Mindmap of us"]
                    mindmaps
                    n6["#32;"]
                    n7["a<br/>b"]
                    n8["say #quot;hi#quot;"]
                    n9["(x)"]
                    n10["#38;copy"]
                    R&D
                    n12[" p "]

                """)
        let (back, report) = try load(text)
        #expect(Self.tree(back) == Self.tree(e.canvas) && report.notConverted == 0)
        // `-)` is a shape's edge to Mermaid.
        #expect(MermaidFormat.export(blank("mindmap", "-").canvas) == "mindmap\n  n1((\"-\"))\n")
    }

    // MARK: Characters

    /// `&lt` and `&copy` are characters to a browser without their `;`, so Mermaid drew them. They are
    /// codes in every kind of diagram, and come back as typed. `R&D` stays as it is.
    @Test(arguments: types + ["mindmap", "networkDiagram", "classDiagram", "erDiagram", "stateDiagram", "c4Diagram"])
    func charactersNamedWithoutASemicolon(_ type: String) throws {
        let texts = ["a &lt b", "&copy 2026", "x&ltimes", "&#60 b", "&#x3C b", "&notit", "&amp", "&AMP;"]
        let codes = [
            "a #38;lt b", "#38;copy 2026", "x#38;ltimes", "#38;#60 b", "#38;#x3C b", "#38;notit", "#38;amp", "#38;AMP;",
        ]
        var e = blank(type)
        for t in texts + ["R&D", "a & b", "&hellip"] { _ = try e.addChild(of: e.canvas.root, text: t) }
        let text = MermaidFormat.export(e.canvas)
        // A state's text codes every `#` and `&`.
        if type != "stateDiagram" {
            for code in codes { #expect(text.contains("\"\(code)\""), "\(code): \(text)") }
            #expect(text.contains("R&D") && text.contains("a & b") && text.contains("&hellip"), "\(text)")
        }
        let (back, report) = try load(text)
        let read = Set(back.nodes.values.map(\.text))
        #expect(read.isSuperset(of: texts + ["R&D", "a & b", "&hellip"]), "\(text)")
        #expect(report.notConverted == 0)
    }

    // MARK: Entity relationship columns

    /// A column whose type or name isn't a word to Mermaid is written with the nearest words, its own
    /// at the start of its comment: 10.9.8 and 11.12.0 refuse a word in backticks.
    @Test func columnsNamedWithKeys() throws {
        let columns = [
            "int pk PK", "int pk PK \"who\"", "PK fk", "List<int> 2nd FK, UK \"a \"b\"\"", "int `t`", "int x \"`x`\"",
            "int a%b \"\"",
        ]
        var e = blank("erDiagram")
        let a = try e.addChild(of: e.canvas.root, text: "A")
        for c in columns { _ = try e.addChild(of: a, text: c) }
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                erDiagram
                    A {
                        int _pk PK "#96;int pk#96;"
                        int _pk PK "#96;int pk#96; who"
                        _PK _fk "#96;PK fk#96;"
                        List_int_ _2nd FK, UK "#96;List#60;int> 2nd#96; a #quot;b#quot;"
                        int _t_ "#96;int #96;t#96;#96;"
                        int x "#96;x`"
                        int a_b "#96;int a#37;b#96; "
                    }

                """)
        func rows(_ c: Canvas) throws -> [String] {
            let top = try #require(c.nodes[c.root]?.children.first)
            return c.nodes[top]?.children.compactMap { c.nodes[$0]?.text } ?? []
        }
        let (back, report) = try load(text)
        #expect(try rows(back) == columns && report.notConverted == 0)
        // Words in backticks, as 11.17 and later write them, are still read, and a comment that only
        // looks like ours is a comment.
        let (typed, _) = try load(
            "erDiagram\n    A {\n        int `pk` PK\n        int id \"#96;int pk#96; x\"\n    }\n")
        #expect(try rows(typed) == ["int pk PK", "int id \"`int pk` x\""])
    }

    // MARK: Import

    /// A label in quotes and backticks is Markdown to Mermaid, which doesn't draw the backticks.
    @Test func markdownLabelsLoseTheirBackticks() throws {
        let (c, report) = try load(
            """
            flowchart TD
                A["`The **core** app`"] -->|"`calls`"| B("`one
            two`")
                B -- "`or`" --> C["a `b` c"]
                subgraph S ["`Zone`"]
                    C
                end
            """)
        #expect(
            Flow(c, title: nil).lines == ["The **core** app → one\ntwo: calls", "one\ntwo → a `b` c: or"])
        #expect(c.boundaries.map(\.title) == ["Zone"] && report.notConverted == 0)
        let (m, _) = try load("mindmap\n  root((\"`Our **plan**`\"))\n    a[\"`first`\"]\n    b[a `b` c]\n")
        #expect(Self.tree(m) == ["0 Our **plan**", "1 first", "1 a `b` c"])
    }

    /// A label's own `-->`, `;`, `&` or full stop is text, subgraphs hold what is in the ones inside
    /// them, a line may end on one, and what isn't Mermaid's is reported and makes no topic.
    @Test func labelsAndSubgraphsAreReadWhole() throws {
        let (c, report) = try load(
            """
            flowchart LR
                A["a --> b; c & d"] -->|v1.2| B{"end"}
                subgraph outer [Outer]
                    subgraph inner ["In; ner"]
                        B
                    end
                end
                A -.-> outer
                B --> B
                styles --> A
                this is no statement
                classDef red fill:#f00
            """)
        #expect(c.nodes.values.map(\.text).sorted() == ["a --> b; c & d", "end", "styles"])
        #expect(
            Flow(c, title: nil).lines == [
                "a --> b; c & d → end: v1.2", "styles → a --> b; c & d: ", "a --> b; c & d ⇢ [Outer]: ", "end ⇢ end: ",
            ])
        #expect(Flow(c, title: nil).groups == ["[In; ner] end", "[Outer] end"])
        #expect(report.lines == ["Flowchart statement: this is no statement", "Mermaid styling and click handlers"])
    }

    /// A statement that isn't read is left out by itself: what shares its line is kept, before it, after
    /// it and on both sides (D907).
    @Test(
        arguments: [
            "style A fill:red", "style A fill:#f00,stroke:#333", "linkStyle 0 stroke:red", "classDef red fill:#f00",
            "class A red", "click A href \"https://example.com/?a;b\" \"a; tip\"", "click A callback", "direction LR",
            "this is no statement", "A[\"x\" y]", "A[open", "A -. no end", "a #35; b",
        ])
    func whatSharesALineIsKept(_ other: String) throws {
        for text in [
            "A-->B; \(other); B-->C", "\(other); A-->B; B-->C", "A-->B; B-->C; \(other)",
            "A-->B;\(other);\n\(other);B-->C;",
        ] {
            let (c, report) = try load("flowchart TD\n    \(text)\n")
            #expect(Flow(c, title: nil).steps == ["A (step)", "B (step)", "C (step)"], "\(text)")
            #expect(Flow(c, title: nil).lines == ["A → B: ", "B → C: "], "\(text)")
            let isText = report.lines.first?.hasPrefix("Flowchart statement: \(other)") == true
            let isStyle = report.lines.first?.hasPrefix("Mermaid styling and click handlers") == true
            #expect(report.skipped.count == 1 && isText != isStyle, "\(text): \(report.lines)")
        }
    }

    /// A `;` in quotes or in brackets is text and splits nothing, and statements may begin on the
    /// header's line.
    @Test func aSemicolonInALabelSplitsNothing() throws {
        let (c, report) = try load(
            "graph TD; A[\"a; b\"] -->|\"c; d\"| B[e; f]; style B fill:red; B -- \"g; h\" --> C{\"#35;1\"}\n")
        #expect(Flow(c, title: nil).steps == ["#1 (decision)", "a; b (step)", "e; f (step)"])
        #expect(Flow(c, title: nil).lines == ["a; b → e; f: c; d", "e; f → #1: g; h"])
        #expect(report.lines == ["Mermaid styling and click handlers"])
        let (net, netReport) = try load(
            "flowchart TD\n    classDef openNexusNetwork stroke-width:1px; A---B; style A fill:red; B---C\n")
        #expect(net.type == "networkDiagram" && net.relationships.count == 2)
        #expect(netReport.lines == ["Mermaid styling and click handlers"])
    }

    /// Statements may begin on the header's line, but not in its comment.
    @Test func aHeadersCommentHoldsNoStatement() throws {
        for (header, steps) in [
            ("graph TD %% note; A-->B", ["C"]), ("graph TD; A-->B", ["A", "B", "C"]),
            ("graph TD; A-->B %% note; D-->E", ["A", "B", "C"]),
        ] {
            let c = try load("\(header)\nC\n").canvas
            let texts = c.tops.flatMap { c.subtree($0) }.compactMap { c.nodes[$0]?.text }
            // Without the root made to hold several steps, which has the file's name.
            #expect(texts.filter { $0 != "f" }.sorted() == steps, "\(header)")
        }
    }

    /// A flowchart keeps no style classes: one given on the step is reported as `class A red` is, and
    /// the step and its line stay.
    @Test func aStepsStyleClassIsReported() throws {
        let plain = try load("flowchart TD\nA[\"Start\"] --> B\n").canvas
        for text in ["A[\"Start\"]:::red --> B", "A[\"Start\"] --> B\nclass A red"] {
            let r = try load("flowchart TD\n\(text)\n")
            #expect(Flow(r.canvas, title: nil) == Flow(plain, title: nil))
            #expect(r.report.lines == ["Mermaid styling and click handlers"], "\(text)")
        }
    }

    /// The report names the first statements it can't read, cut short, and counts the rest.
    @Test func unreadableStatementsAreNamed() throws {
        let long = "no " + String(repeating: "x", count: 100)
        let (_, report) = try load(
            "flowchart TD\n    A\n    \(long)\n" + (1...25).map { "    not one \($0)\n" }.joined())
        #expect(report.lines.first == "Flowchart statement: \(long.prefix(60))…")
        #expect(report.lines.count == 21 && report.lines.last == "Flowchart statement ×6")
        #expect(report.notConverted == 26)
    }

    /// Subgraphs a hundred deep are read, and a file with more is refused whole: so is one that asks for
    /// billions of lines in a few words.
    @Test(arguments: ["", "    classDef openNexusNetwork stroke-width:1px\n"])
    func aFileTooLargeIsRefused(_ mark: String) throws {
        func nested(_ n: Int) -> String {
            "flowchart TD\n\(mark)" + (1...n).map { "subgraph s\($0)\n" }.joined() + "A --> B\n"
                + String(repeating: "end\n", count: n)
        }
        let (c, report) = try load(nested(100))
        #expect(c.boundaries.count == 100 && c.boundaries.allSatisfy { $0.nodes.count == 2 })
        #expect(report.skipped.isEmpty)
        #expect(throws: ImportError.invalid("f", "its subgraphs are more than 100 deep")) { try load(nested(101)) }
        // By the file's name, not the title it gives itself.
        #expect(throws: ImportError.invalid("f", "its subgraphs are more than 100 deep")) {
            try load("---\ntitle: Mine\n---\n" + nested(101))
        }
        let many = (1...300).map { "n\($0)" }.joined(separator: " & ")
        #expect(throws: ImportError.invalid("f", "it has more than 50000 lines")) {
            try load("flowchart TD\n\(mark)\(many) --> \(many)\n")
        }
    }

    /// One group opened in itself `n` times over, around A, as each kind of diagram writes it.
    static func reopened(_ kind: String, _ n: Int) -> String {
        let (header, opening, topic, closing) =
            switch kind {
            case "c4": ("C4Context\n", "Boundary(s, \"s\") {\n", "Person(A, \"A\")\n", "}\n")
            case "state": ("stateDiagram-v2\n", "state s {\n", "A\n", "}\n")
            case "network":
                ("flowchart TD\nclassDef openNexusNetwork stroke-width:1px\n", "subgraph s\n", "A\n", "end\n")
            default: ("flowchart TD\n", "subgraph s\n", "A\n", "end\n")
            }
        return header + String(repeating: opening, count: n) + topic + String(repeating: closing, count: n)
    }

    static let nesting = [
        ("flowchart", "subgraphs"), ("network", "subgraphs"), ("c4", "boundaries"), ("state", "composite states"),
    ]

    /// A group opened again counts each time it is open, not only when its name is new (D908). It is still
    /// one group, and may be opened any number of times one after another.
    @Test(arguments: nesting) func aGroupOpenedInItselfIsCounted(_ kind: String, _ what: String) throws {
        let (c, report) = try load(Self.reopened(kind, 100))
        #expect(c.boundaries.map(\.title) == ["s"] && report.skipped.isEmpty, "\(report.lines)")
        #expect(c.boundaries.first?.nodes.compactMap { c.nodes[$0]?.text } == ["A"])
        #expect(throws: ImportError.invalid("f", "its \(what) are more than 100 deep")) {
            try load(Self.reopened(kind, 101))
        }
        let once = Self.reopened(kind, 1).components(separatedBy: "\n")
        let header = once.first ?? ""
        let one = once.dropFirst(kind == "network" ? 2 : 1).joined(separator: "\n")
        let mark = kind == "network" ? once[1] + "\n" : ""
        let (many, _) = try load("\(header)\n\(mark)" + String(repeating: one, count: 150))
        #expect(many.boundaries.count == 1)
    }

    // MARK: Any name

    /// The names every flavour is tried with, a network's, and a flowchart's.
    static let names =
        MermaidNetworkTests.names + [
            "[x]", "{y}", "a \"q\"", "a|b|c", "a@b", "@", "mindmap", "Mindmap plan", "a &lt b", "&copy", "R&D", "&#60",
            "x --> y", "-.->", "|", "a ~~~ b", "`x`", "\"`x`\"", "1. Submit", "- item", "style end", "title: x",
            "((x))",
            "Boundary", "N", "n1", "zone_z1",
        ]

    /// A canvas's topics in order, each with its depth.
    static func tree(_ c: Canvas) -> [String] {
        var out: [String] = []
        c.walk { _, n, depth in out.append("\(depth) \(n.text)") }
        return out
    }

    /// Fifty diagrams of the type, six names each: a tree of steps of any kind with labels on its
    /// lines, relationships, one from a step to itself, a boundary in a boundary and a zone, all as
    /// awkward.
    func diagrams(_ type: String, _ count: Int = 50, seed: UInt64 = 404) throws -> [Canvas] {
        // Each type its own names, though two have the same kinds of step.
        var rng = MermaidNamesTests.Seeded(state: seed + UInt64(Self.types.firstIndex(of: type) ?? 9))
        let kinds = DiagramCatalog.nodeTypes(for: DiagramType(rawValue: type)).map(\.id)
        return try (0..<count).map { _ in
            var e = blank(type, rng.pick(Self.names))
            let isTitled = DiagramCatalog.hasTitle(e.canvas.type)
            var ids = isTitled ? [] : [e.canvas.root]
            while ids.count < 6 {
                // Under any step, or the title.
                let parent = isTitled && rng.next() % 3 == 0 ? nil : ids.isEmpty ? nil : rng.pick(ids)
                let id = try e.addChild(of: parent ?? e.canvas.root, text: rng.pick(Self.names))
                if parent != nil, rng.next() % 2 == 0 {
                    let label = rng.pick(Self.names)
                    e.update(id) { $0.edgeLabel = label }
                }
                ids.append(id)
            }
            if type == "mindmap" { return e.canvas }
            for id in ids where rng.next() % 2 == 0 {
                let kind = rng.pick(kinds)
                e.update(id) { $0.nodeType = kind }
            }
            let last = ids[5]
            if e.canvas.nodes[last]?.children.isEmpty == true {
                try e.detach(last, at: CanvasPoint(x: 900, y: 0))
                e.update(last) { $0.edgeLabel = nil }
                _ = e.addZone(title: rng.pick(Self.names), origin: CanvasPoint(x: 800, y: -80), members: [last])
            }
            // The step before is in no other's branch but its parents'.
            let inner = try e.addBoundary(around: [ids[4]], title: rng.pick(Self.names))
            let around = e.canvas.parentMap()[ids[4]] ?? ids[4]
            let outer = try e.addBoundary(
                around: [around == e.canvas.root ? ids[4] : around], title: rng.pick(Self.names))
            for _ in 0..<3 { e.connect(rng.pick(ids), to: rng.pick(ids), label: rng.pick(Self.names)) }
            e.connect(ids[1], to: ids[1], label: rng.pick(Self.names))
            e.connect(.topic(ids[0]), to: .boundary(inner), label: rng.pick(Self.names))
            e.connect(.boundary(outer), to: .topic(ids[2]), label: rng.pick(Self.names))
            return e.canvas
        }
    }

    /// The texts are the ones Mermaid's parsers accepted. When an export changes on purpose, run the
    /// new texts through them as the plan says ("How it was checked"), then change the hash.
    static let accepted = [
        "flowchart": "f73e17f9995b42d2", "swimlane": "cfbdf395ac0fd7c8", "architecture": "474d4291f1cb0ac4",
        "dfd": "f437486131449738", "threatModel": "f879d8e7015d5bf2", "mindmap": "ef1a9c616fcd55ee",
    ]

    /// 300 names a type, seeded: each diagram comes back the same with nothing reported.
    @Test(arguments: types + ["mindmap"]) func anyNameAndLabelSurvives(_ type: String) throws {
        var texts: [String] = []
        var names = 0
        for c in try diagrams(type) {
            texts.append(MermaidFormat.export(c))
            names += c.tops.flatMap { c.subtree($0) }.count - (DiagramCatalog.hasTitle(c.type) ? 1 : 0)
            if type == "mindmap" {
                let (back, report) = try load(texts[texts.count - 1])
                #expect(Self.tree(back) == Self.tree(c) && report.notConverted == 0, "\(texts[texts.count - 1])")
            } else {
                try roundTrip(c)
            }
        }
        #expect(texts.count == 50 && names == 300)
        #expect(MermaidNamesTests.hash(texts.joined()) == Self.accepted[type])
    }
}
