import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange

/// OPN-459: a long chain of steps, or topics nested deep, imports on a thread with a 512 KB stack, which
/// is what the iPad's import has. See `docs/plans/0.6-import-deep.md`.
///
/// A stack that runs out ends the process, and nothing in it can catch that. So on the Mac each import has a
/// process of its own (an exit test), and one that crashes or doesn't end fails its test, not the run.
@Suite struct DeepImportTests {
    /// What an import made, without what is as deep as the text.
    struct Made: Sendable {
        /// Each topic from the root down, a parent before its children: its depth, id and text.
        var topics: [String] = []
        var relationships = 0
        var boundaries: [String] = []
        var report = ""
    }

    static func made(_ name: String, _ text: String) throws -> Made {
        let data = Data(text.utf8)
        let result = SmallStack.run { () -> Made in
            let im = try Interchange.importFile(name: name, data: data)
            var out = Made()
            let c = im.canvases[0]
            c.walk { id, n, depth in out.topics.append("\(depth) \(id.rawValue) \(n.text)") }
            out.relationships = c.relationships.count
            out.boundaries = c.boundaries.map { b in
                "\(b.title): \(b.nodes.compactMap { c.nodes[$0]?.text }.joined(separator: " "))"
            }
            out.report = im.report.text
            return out
        }
        return try #require(result, "\(name) never ended").get()
    }

    // MARK: Long

    /// `a1 --> a2 --> …`, in one statement and in one for each line: each step under the last.
    static func chain() throws {
        let n = 5_000
        let expected = (1...n).map { "\($0 - 1) n\($0) a\($0)" }
        let one = "flowchart TD\n" + (1...n).map { "a\($0)" }.joined(separator: " --> ") + "\n"
        let many = "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
        for text in [one, many] {
            let made = try made("f.mmd", text)
            #expect(made.topics == expected && made.relationships == 0)
            #expect(made.report.hasSuffix("5000 topics, 0 markers, 0 notes\n0 not converted\n"))
        }
    }

    @Test func aChainOf5000Steps() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.chain() }
        #else
        try Self.chain()
        #endif
    }

    /// The same as a paste reads it, and a chain that ends where it began.
    static func pastedAndRing() throws {
        let text = "flowchart TD\n" + (1..<5_000).map { "a\($0) --> a\($0 + 1)\n" }.joined()
        let result = SmallStack.run { () -> Int in
            guard let (canvas, _) = Interchange.parsePasted(text) else { return -1 }
            var report = ImportReport(source: "", format: "")
            var copy = canvas
            copy.root.text = "b"
            guard copy != canvas, copy.root.children == canvas.root.children else { return -2 }
            return canvas.topicCount + CanvasBuilder.build(copy, id: "c1", report: &report).nodes.count
        }
        let count = try #require(result, "never ended").get()
        #expect(count == 10_000)
        let ring = try made("f.mmd", text + "a5000 -->|again| a1\n")
        #expect(ring.topics.count == 5_000 && ring.topics.last == "4999 n5000 a5000" && ring.relationships == 1)
    }

    @Test func aPastedChainAndARing() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.pastedAndRing() }
        #else
        try Self.pastedAndRing()
        #endif
    }

    /// Five thousand steps from one, and a thousand in the kinds of diagram whose topics are all on one
    /// level.
    static func wide() throws {
        let star = try made("f.mmd", "flowchart TD\n" + (1...5_000).map { "c --> a\($0)\n" }.joined())
        #expect(star.topics == ["0 n1 c"] + (1...5_000).map { "1 n\($0 + 1) a\($0)" })
        let n = 1_000
        let flat: [(name: String, text: String)] = [
            (
                "network.mmd",
                "flowchart TD\nclassDef openNexusNetwork stroke-width:1px\n"
                    + (1..<n).map { "a\($0) --- a\($0 + 1)\n" }.joined()
            ),
            ("c4.mmd", "C4Context\n" + (1...n).map { "Person(a\($0), \"a\($0)\")\n" }.joined()),
            ("state.mmd", "stateDiagram-v2\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()),
            ("class.mmd", "classDiagram\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()),
            ("er.mmd", "erDiagram\n" + (1..<n).map { "a\($0) ||--o{ a\($0 + 1) : x\n" }.joined()),
            ("sequence.mmd", "sequenceDiagram\n" + (1..<n).map { "a\($0)->>a\($0 + 1): x\n" }.joined()),
            ("sequence.puml", "@startuml\n" + (1..<n).map { "a\($0) -> a\($0 + 1) : x\n" }.joined() + "@enduml\n"),
        ]
        for (name, text) in flat {
            let made = try made(name, text)
            #expect(made.topics.dropFirst() == (1...n).map { "1 n\($0 + 1) a\($0)" }[...], "\(name)")
            #expect(made.relationships == (name == "c4.mmd" ? 0 : n - 1), "\(name)")
        }
    }

    @Test func manyOnOneLevel() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.wide() }
        #else
        try Self.wide()
        #endif
    }

    // MARK: Deep

    /// Mind maps two thousand topics deep, in Mermaid's indents and PlantUML's stars.
    static func mindMaps() throws {
        let n = 2_000
        let expected = (1...n).map { "\($0 - 1) n\($0) t\($0)" }
        let mermaid = "mindmap\n" + (1...n).map { String(repeating: " ", count: $0) + "t\($0)\n" }.joined()
        let stars = (1...n).map { String(repeating: "*", count: $0) + " t\($0)\n" }.joined()
        #expect(try made("m.mmd", mermaid).topics == expected)
        #expect(try made("m.puml", "@startmindmap\n\(stars)@endmindmap\n").topics == expected)
        #expect(try made("w.puml", "@startwbs\n\(stars)@endwbs\n").topics == expected)
    }

    @Test func aMindMap2000Deep() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.mindMaps() }
        #else
        try Self.mindMaps()
        #endif
    }

    /// `kind`'s text with `n` boundaries, composite states or subgraphs, one in another, around A.
    static func nested(_ kind: String, _ n: Int) -> String {
        switch kind {
        case "c4":
            "C4Context\n" + (1...n).map { "Boundary(b\($0), \"b\($0)\") {\n" }.joined() + "Person(A, \"A\")\n"
                + String(repeating: "}\n", count: n)
        case "state":
            "stateDiagram-v2\n" + (1...n).map { "state b\($0) {\n" }.joined() + "A\n"
                + String(repeating: "}\n", count: n)
        default:
            "flowchart TD\n" + (kind == "network" ? "classDef openNexusNetwork stroke-width:1px\n" : "")
                + (1...n).map { "subgraph b\($0)\n" }.joined() + "A\n" + String(repeating: "end\n", count: n)
        }
    }

    /// A hundred deep is read, every one around A. One more is refused whole, by the file's name (D908), and so
    /// is a depth no parser should follow.
    static func nesting() throws {
        for (kind, what) in [
            ("c4", "boundaries"), ("state", "composite states"), ("flowchart", "subgraphs"), ("network", "subgraphs"),
        ] {
            let made = try made("f.mmd", nested(kind, 100))
            #expect(made.boundaries == (1...100).map { "b\($0): A" }, "\(kind)")
            #expect(
                made.topics.count { $0.hasSuffix(" A") } == 1 && made.report.contains("\n0 not converted"), "\(kind)")
            for n in [101, 1_000] {
                #expect(throws: ImportError.invalid("f", "its \(what) are more than 100 deep"), "\(kind) \(n)") {
                    try Self.made("f.mmd", nested(kind, n))
                }
            }
        }
        // Put in one another by naming them again: each is only two deep where it is written.
        let again = (1...300).reversed().map { "state b\($0) {\nstate b\($0 + 1) {\nA\($0)\n}\n}\n" }.joined()
        #expect(throws: ImportError.invalid("f", "its composite states are more than 100 deep")) {
            try Self.made("f.mmd", "stateDiagram-v2\n" + again)
        }
    }

    @Test func aHundredDeepIsReadAndMoreIsRefused() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.nesting() }
        #else
        try Self.nesting()
        #endif
    }

    // MARK: The model between

    /// `ITopic` is a value: a copy changes by itself, and equality goes all the way down.
    @Test func aTopicsChildrenAreItsOwn() {
        let leaf = ITopic("c", ref: "3")
        let a = ITopic("a", ref: "1", children: [ITopic("b", ref: "2", children: [leaf])])
        var b = a
        #expect(a == b && a.count == 3)
        b.children[0].children[0].text = "changed"
        #expect(a.children[0].children[0].text == "c" && b.children[0].children[0].text == "changed" && a != b)
        b = a
        b.children[0].children.append(ITopic("d"))
        #expect(a.children[0].children == [leaf] && b.count == 4 && a != b)
        b.children = []
        #expect(b == ITopic("a", ref: "1") && a.count == 3)
        var c = a
        c.children[0].children[0].note = "n"
        #expect(c != a && ITopic("x") != ITopic("y"))
    }
}
