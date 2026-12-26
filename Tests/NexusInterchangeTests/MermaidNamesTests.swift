import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange

/// OPN-351, OPN-352, OPN-370: any name or label a person can type exports to text Mermaid's parser
/// accepts, and imports back the same, for the class, ER and state flavours alike. See
/// `docs/plans/0.6-mermaid-names.md`. The texts pinned here were run through the parsers of
/// Mermaid 11.17.2 and 13.0.0, and so was every text of `awkwardNames`, whose hashes are pinned.
@Suite struct MermaidNamesTests {
    func load(_ text: String) throws -> (canvas: Canvas, report: ImportReport) {
        let imported = try Interchange.importFile(name: "n.mmd", data: Data(text.utf8))
        return (try #require(imported.canvases.first), imported.report)
    }

    func blank(_ type: String) -> CanvasEditor {
        var e = CanvasEditor(Canvas(id: "c1", title: "", type: DiagramType(rawValue: type)))
        e.update(e.canvas.root) { $0.text = "" }
        return e
    }

    /// What a class or ER diagram says, independent of ids and layout.
    struct Boxes: Equatable {
        /// Each box's text and note, then its rows with their kinds.
        var boxes: [[String]]
        var links: [String]

        init(_ c: Canvas) {
            let parents = c.parentMap()
            func text(_ id: NodeID) -> String { c.nodes[id]?.text ?? "∅" }
            boxes = c.compartmentTops.map { top in
                [text(top), c.nodes[top]?.note?.text ?? ""]
                    + (c.nodes[top]?.children ?? []).map {
                        "\(text($0)) (\(DiagramCatalog.effectiveType($0, in: c, parents: parents)?.rawValue ?? "-"))"
                    }
            }
            links = c.relationships.map { r in
                let (a, b) = r.topics!
                return "\(text(a)) → \(text(b)): \(r.label)"
            }
        }
    }

    /// Names every JavaScript object has: Mermaid 11 parses them and then can't draw the diagram, so
    /// they are labels, for every flavour (OPN-397). Checked as drawn, in a browser.
    @Test(arguments: ["classDiagram", "erDiagram", "stateDiagram", "networkDiagram", "c4Diagram"])
    func namesOfJavaScriptObjects(_ type: String) throws {
        let words = [
            "constructor", "__proto__", "toString", "hasOwnProperty", "valueOf", "isPrototypeOf",
            "propertyIsEnumerable", "toLocaleString", "__defineGetter__", "__defineSetter__", "__lookupGetter__",
            "__lookupSetter__",
        ]
        var e = blank(type)
        var ids: [NodeID] = []
        for w in words { ids.append(try e.addChild(of: e.canvas.root, text: w)) }
        for (a, b) in zip(ids, ids.dropFirst()) { e.connect(a, to: b, label: "x") }
        if type != "classDiagram", type != "erDiagram" { _ = try e.addBoundary(around: [ids[0]], title: "valueOf") }
        let text = MermaidFormat.export(e.canvas)
        let quoted = text.replacing(/"[^"]*"/, with: "\"\"")
        for w in words { #expect(!quoted.contains(try Regex("\\b\(w)\\b")), "\(w): \(text)") }
        let (back, report) = try load(text)
        #expect(Set(back.nodes.values.map(\.text)).isSuperset(of: words) && back.relationships.count == 11, "\(text)")
        #expect(report.notConverted == 0, "\(report.lines)")
        if type != "classDiagram", type != "erDiagram" { #expect(back.boundaries.map(\.title) == ["valueOf"]) }
    }

    // MARK: Entity relationship

    /// Mermaid's own words, alone or before a hyphen, are aliased as an entity's name and
    /// quoted as a label; so is an entity with no name.
    @Test func entitiesNamedWithMermaidsWords() throws {
        let texts = [
            "Class", "Style", "End", "ONE", "to", "many", "class-room", "to-do", "u-turn", "accDescr", "direction", "",
            "50% off \\ more", "LINE-ITEM", "classroom",
        ]
        var e = blank("erDiagram")
        var ids: [NodeID] = []
        for t in texts { ids.append(try e.addChild(of: e.canvas.root, text: t)) }
        for (i, t) in texts.enumerated().dropLast() { e.connect(ids[i], to: ids[i + 1], label: t) }
        let n = ids.map { "E\($0.rawValue)" }
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                erDiagram
                    \(n[0])["Class"]
                    \(n[1])["Style"]
                    \(n[2])["End"]
                    \(n[3])["ONE"]
                    \(n[4])["to"]
                    \(n[5])["many"]
                    \(n[6])["class-room"]
                    \(n[7])["to-do"]
                    \(n[8])["u-turn"]
                    \(n[9])["accDescr"]
                    \(n[10])["direction"]
                    \(n[11])["#32;"]
                    \(n[12])["50#37; off #92; more"]
                    LINE-ITEM
                    classroom
                    \(n[0]) ||..o{ \(n[1]) : "Class"
                    \(n[1]) ||..o{ \(n[2]) : "Style"
                    \(n[2]) ||..o{ \(n[3]) : "End"
                    \(n[3]) ||..o{ \(n[4]) : "ONE"
                    \(n[4]) ||..o{ \(n[5]) : "to"
                    \(n[5]) ||..o{ \(n[6]) : "many"
                    \(n[6]) ||..o{ \(n[7]) : "class-room"
                    \(n[7]) ||..o{ \(n[8]) : "to-do"
                    \(n[8]) ||..o{ \(n[9]) : "u-turn"
                    \(n[9]) ||..o{ \(n[10]) : "accDescr"
                    \(n[10]) ||..o{ \(n[11]) : "direction"
                    \(n[11]) ||..o{ \(n[12]) : ""
                    \(n[12]) ||..o{ LINE-ITEM : "50#37; off #92; more"
                    LINE-ITEM ||..o{ classroom : LINE-ITEM

                """)
        let (back, report) = try load(text)
        #expect(Boxes(back) == Boxes(e.canvas))
        #expect(report.notConverted == 0)
    }

    /// Columns keep their type, name and keys when Mermaid reads the words as they are, and at the
    /// start of their comment when it doesn't: names that are its keys, and other punctuation.
    @Test func columnsKeepTheirKeysAndTypes() throws {
        let columns = [
            "int numéro PK", "int user.id PK", "decimal(10,2) total", "string? name", "List~int~ ids FK", "int pk PK",
            "id PK", "List<int> items UK", "int 2nd PK, FK \"which `one` ~ 50%\"",
        ]
        var e = blank("erDiagram")
        let a = try e.addChild(of: e.canvas.root, text: "A")
        for c in columns { _ = try e.addChild(of: a, text: c) }
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                erDiagram
                    A {
                        int numéro PK
                        int user.id PK
                        decimal(10,2) total
                        string? name
                        List~int~ ids FK
                        int _pk PK "#96;int pk#96;"
                        id _PK "#96;id PK#96;"
                        List_int_ items UK "#96;List#60;int> items#96;"
                        int _2nd PK, FK "#96;int 2nd#96; which `one` #126; 50#37;"
                    }

                """)
        let (back, report) = try load(text)
        #expect(Boxes(back) == Boxes(e.canvas))
        #expect(report.notConverted == 0)
        // An untitled diagram takes the file's name, before the same text.
        #expect(MermaidFormat.export(back).hasSuffix(text))
    }

    /// A row set to Primary key in the Type picker exports as one, `PK` in its text or not.
    @Test func aRowPickedAsAPrimaryKeyExportsAsOne() throws {
        var e = blank("erDiagram")
        let a = try e.addChild(of: e.canvas.root, text: "A")
        for text in ["int id", "string sku FK", "int number PK", "serial"] {
            let row = try e.addChild(of: a, text: text)
            e.update(row) { $0.nodeType = .primaryKey }
        }
        _ = try e.addChild(of: a, text: "int other")
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                erDiagram
                    A {
                        int id PK
                        string sku PK, FK
                        int number PK
                        string serial PK "serial"
                        int other
                    }

                """)
        let kinds = try Boxes(load(text).canvas).boxes.first?.dropFirst(2).map { $0.suffix(9).contains("(key)") }
        #expect(kinds == [true, true, true, true, false])
    }

    /// Text that looks like Mermaid's codes and markup stays as typed, and line breaks stay.
    @Test func codesMarkupAndLineBreaksStay() throws {
        var e = blank("erDiagram")
        let a = try e.addChild(of: e.canvas.root, text: "a #quot;b#quot;")
        let b = try e.addChild(of: e.canvas.root, text: "one<br/>two")
        _ = try e.addChild(of: b, text: "int id \"first\nsecond\"")
        e.connect(a, to: b, label: "over\ntwo lines")
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                erDiagram
                    E\(a.rawValue)["a #35;quot;b#35;quot;"]
                    E\(b.rawValue)["one#60;br/>two"] {
                        int id "first<br/>second"
                    }
                    E\(a.rawValue) ||..o{ E\(b.rawValue) : "over<br/>two lines"

                """)
        #expect(try Boxes(load(text).canvas) == Boxes(e.canvas))
    }

    /// A `subgraph` is reported and its entities kept; neither it, its `end` nor a
    /// relationship to it becomes a topic.
    @Test func subgraphsInventNoEntities() throws {
        let (c, report) = try load(
            """
            erDiagram
                subgraph sales [Sales team]
                    ORDER {
                        int id PK
                    }
                    subgraph inner
                        LINE
                    end
                    ORDER ||--o{ LINE : has
                    CUSTOMER end
                sales ||--o{ REGION : covers
                CUSTOMER ||--o{ ORDER : places
            """)
        #expect(Boxes(c).boxes.map { $0[0] } == ["ORDER", "LINE", "CUSTOMER", "REGION"])
        #expect(
            c.relationships.map(\.label) == ["has", "places"], "a relationship to a subgraph has nothing to end on")
        #expect(
            report.skipped.map(\.0) == ["ER diagram subgraphs (their entities are kept)", "ER diagram statement"])
        #expect(report.skipped.map(\.1) == [2, 1])
        // Not Mermaid's: an `end` that closes nothing.
        let (stray, strayReport) = try load("erDiagram\n    A\n    end\n")
        #expect(Boxes(stray).boxes.map { $0[0] } == ["A"])
        #expect(strayReport.skipped.map(\.0) == ["ER diagram statement"])
    }

    /// An entity's name may have dots, as Mermaid's lexer reads it.
    @Test func dottedEntityNames() throws {
        let (c, report) = try load("erDiagram\n    shop.orders ||--o{ B : x\n    shop.items {\n        int id\n    }\n")
        #expect(Boxes(c).boxes.map { $0[0] } == ["shop.orders", "B", "shop.items"])
        #expect(Boxes(c).links == ["shop.orders → B: x"])
        #expect(report.notConverted == 0)
        #expect(try Boxes(load(MermaidFormat.export(c)).canvas) == Boxes(c))
    }

    // MARK: State machine

    /// `as`, in any case, isn't a composite state's name to Mermaid, and a note on the diagram
    /// may not begin with it.
    @Test func statesAndNotesThatBeginWithAs() throws {
        for title in ["as", "As", "AS"] {
            var e = blank("stateDiagram")
            let a = try e.addChild(of: e.canvas.root, text: "A")
            _ = try e.addBoundary(around: [a], title: title)
            let name = title == "as" ? "As2" : "\(title)2"
            let text = MermaidFormat.export(e.canvas)
            #expect(text == "stateDiagram-v2\n    state \"\(title)\" as \(name) {\n        A\n    }\n")
            #expect(try load(text).canvas.boundaries.map(\.title) == [title])
        }
        for (note, written) in [
            ("Assign an owner", "#65;ssign an owner"), ("ASAP", "#65;SAP"), ("as is", "#97;s is"), ("Basic", "Basic"),
        ] {
            var e = blank("stateDiagram")
            _ = try e.addChild(of: e.canvas.root, text: "A")
            e.update(e.canvas.root) { $0.note = Note(text: note) }
            let text = MermaidFormat.export(e.canvas)
            #expect(text == "stateDiagram-v2\n    A\n    note \"\(written)\" as DiagramNote\n")
            let back = try load(text).canvas
            #expect(back.nodes[back.root]?.note?.text == note)
        }
    }

    /// `[*]` has no name here to give its text to, so the text is reported.
    @Test func textOnAStartIsReported() throws {
        let (c, report) = try load("stateDiagram-v2\n    [*] : begins here\n    [*] --> A\n")
        #expect(MermaidStateTests.Machine(c).states == ["Start (start)", "A (state)"])
        #expect(report.lines == ["State diagram statement"])
    }

    /// Mermaid reads `direction` and, on the next line, `LR` as a statement.
    @Test func aNameOrLabelEndingInDirection() throws {
        var e = blank("stateDiagram")
        let a = try e.addChild(of: e.canvas.root, text: "direction")
        let b = try e.addChild(of: e.canvas.root, text: "LR")
        e.connect(a, to: b, label: "change direction")
        e.connect(b, to: a)
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                stateDiagram-v2
                    state "direction" as Direction2
                    Direction2 --> LR : change directio#110;
                    LR --> Direction2

                """)
        #expect(MermaidStateTests.Machine(try load(text).canvas).states == ["direction (state)", "LR (state)"])
    }

    // MARK: Class diagram

    /// Mermaid's words are labelled, and labels and members keep what it would read as its own.
    @Test func classesNamedWithMermaidsWords() throws {
        var e = blank("classDiagram")
        var ids: [NodeID] = []
        for t in ["class", "note", "o", "Class", "link<T>", ""] {
            ids.append(try e.addChild(of: e.canvas.root, text: t))
        }
        for m in ["+put(Map<K, V> all) {x}", "~List<int> x", "(no name)", "%% 5"] {
            _ = try e.addChild(of: ids[3], text: m)
        }
        e.connect(ids[0], to: ids[1], label: "a: b; c")
        e.connect(ids[1], to: ids[2], label: "in this direction")
        let n = ids.map { "C\($0.rawValue)" }
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                classDiagram
                    class \(n[0])["class"]
                    class \(n[1])["note"]
                    class \(n[2])["o"]
                    class Class {
                        +put(Map~K, V~ all) #123;x#125;
                        ~List~int~ x
                        (no name#41;
                        #37;#37; 5
                    }
                    class \(n[4])["link#60;T>"]
                    class \(n[5])["#32;"]
                    \(n[0]) --> \(n[1]) : a#58; b#59; c
                    \(n[1]) --> \(n[2]) : in this directio#110;

                """)
        let (back, report) = try load(text)
        #expect(Boxes(back) == Boxes(e.canvas))
        #expect(report.notConverted == 0)
    }

    // MARK: Any name

    /// SplitMix64: seeded, so every run writes the same diagrams.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func pick<T>(_ list: [T]) -> T { list[Int(next() % UInt64(list.count))] }
    }

    /// Names, labels, notes and members Mermaid would misread as they are.
    static let awkwardNames = [
        "Class", "class", "Style", "End", "ONE", "to", "many", "as", "AS", "ASAP", "Assign an owner", "note",
        "Note", "o", "u", "x", "root", "state", "call", "link", "click", "href", "default", "namespace",
        "_self", "accTitle", "accDescr", "direction", "TB", "LR", "go direction LR now", "my direction",
        "class-room", "to-do", "u-turn", "end-user", "one-time", "x_start", "only one", "optionally to",
        "note for A", "", "Order line", "v1.2", "shop.orders", "a: b", "a::b:::c", "10:30", "say \"hi\"",
        "\"q\" x", "a\"", "'q'", "a[b]", "]\"]", "[*]", "[*] x", "(p) {q}", "+(x)", "()", ")", "a(b", "}", "{",
        "+x: int = {}", "Café", "é", "注文", "عربي", "🎉 yay", "❤️ ok", "e\u{301}", "\u{301}odd", "a\u{200B}",
        "\u{A0}n", "\u{2028}u", "-->", "--", "-", "-x", "A----x", "<<fork>>", "<<x<y>>>", "%% c",
        "%%{init: {}}%%", "50% off", "style a:#fff;", "classDef x:\"y\"", "#35;", "#32;", "#quot;", "#",
        "&amp;", "&lt", "\\n", "C:\\new", "line1\nline2", "\nx", "x\n", "a\tb", "\u{7}", "---", "`b`", "`",
        "$$x$$", "<b>x</b>", "<br/>", "a < b", "a<b", " padded ", "2nd", "1", "0+", "*", "a,b", "a;b", "a|b",
        "~foo()", "~List<int> x", "a~b~c", "List<int>", "Map<K, List<int>>", "constructor", "__proto__", "pk",
        "PK", "_", "A", "B", "TB", "n2", "En2", "Cn2", "State2", "Group",
    ]

    /// FNV-1a, the same on every machine.
    static func hash(_ s: String) -> String {
        String(s.utf8.reduce(0xcbf2_9ce4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }, radix: 16)
    }

    /// Fifty diagrams of six names each per flavour, with labels, members, columns and notes as
    /// awkward: each comes back the same with nothing reported.
    @Test(arguments: ["classDiagram", "erDiagram", "stateDiagram"])
    func awkwardNames(_ type: String) throws {
        var rng = Seeded(state: 351)
        var texts: [String] = []
        for _ in 0..<50 {
            var e = blank(type)
            var ids: [NodeID] = []
            for _ in 0..<6 {
                let id = try e.addChild(of: e.canvas.root, text: rng.pick(Self.awkwardNames))
                ids.append(id)
                let note = rng.pick(Self.awkwardNames).trimmingCharacters(in: .whitespacesAndNewlines)
                if type != "erDiagram", !note.isEmpty, rng.next() % 3 == 0 {
                    e.update(id) { $0.note = Note(text: note) }
                }
                if type == "stateDiagram" { continue }
                for _ in 0..<(rng.next() % 3) {
                    let row = type == "erDiagram" ? Self.column(&rng) : rng.pick(Self.awkwardNames)
                    _ = try e.addChild(of: id, text: row)
                }
            }
            for _ in 0..<5 { e.connect(rng.pick(ids), to: rng.pick(ids), label: rng.pick(Self.awkwardNames)) }
            if type == "stateDiagram" {
                _ = try e.addBoundary(around: [ids[4], ids[5]], title: rng.pick(Self.awkwardNames))
                e.update(e.canvas.root) { $0.note = Note(text: rng.pick(["Assign", "as is", "ASAP: now", "Any"])) }
            }
            let text = MermaidFormat.export(e.canvas)
            texts.append(text)
            let (back, report) = try load(text)
            #expect(report.notConverted == 0 && report.approximations == 0, "\(report.lines)\n\(text)")
            if type == "stateDiagram" {
                var (a, b) = (MermaidStateTests.Machine(e.canvas), MermaidStateTests.Machine(back))
                a.title = b.title
                // Transitions inside a composite state are written in it, before the others.
                a.transitions.sort()
                b.transitions.sort()
                #expect(a == b, "\(text)")
            } else {
                #expect(Boxes(back) == Boxes(e.canvas), "\(text)")
            }
        }
        check(type, texts)
    }

    /// The texts are the ones Mermaid's parsers accepted. When an export changes on purpose, run
    /// the new texts through them as the plan says ("How it was checked"), then change the hash.
    func check(_ type: String, _ texts: [String]) {
        let accepted = [
            "classDiagram": "b6263d9fdf60af3e", "erDiagram": "fad69378d3bfa955", "stateDiagram": "f231f547f410eb49",
        ]
        #expect(Self.hash(texts.joined()) == accepted[type])
    }

    /// A column in Mermaid's form, of words it reads as they are and words it doesn't.
    static func column(_ rng: inout Seeded) -> String {
        let types = ["int", "string?", "decimal(10,2)", "List~T~", "List<int>", "PK", "2x", "a#35;b", "型", "a}b"]
        let names = ["id", "numéro", "user.id", "pk", "FK", "a-b", "PK-x", "名前", "x?", "a/b", "`t`", "#1;", "😀", "a{b"]
        let keys = [[], ["PK"], ["PK", "FK"], ["UK"]]
        let comments = [nil, nil, "who", "a } b", "say \"hi\" 50%", "a~b~c d", "one\ntwo", "#quot; <br/>", " x\\n "]
        let (type, name) = (rng.pick(types), rng.pick(names))
        return ERColumn(type: type, name: name, keys: rng.pick(keys), comment: rng.pick(comments)).text
    }
}
