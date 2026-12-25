import Foundation
import Testing
import TimingBudget

@testable import NexusCore
@testable import NexusInterchange

/// Text made to keep the flowchart import busy (OPN-404, the review of pull request 127): the time it
/// takes grows with the text and no faster. In `TIMED`; the budget is in
/// `docs/plans/0.6-mermaid-flow-names.md`.
@Suite(.serialized) struct MermaidFlowTimingTests {
    static let megabyte = 1_000_000
    static let limit = 5_000.0

    /// `piece` over and over, up to a megabyte.
    static func fill(_ piece: String) -> String { String(repeating: piece, count: megabyte / piece.utf8.count) }

    static let texts: [(name: String, text: String, isRefused: Bool)] = [
        (
            "2,000 nested subgraphs",
            (1...2_000).map { "subgraph s\($0)\nn\($0)\n" }.joined() + String(repeating: "end\n", count: 2_000), true
        ),
        (
            "100 nested subgraphs of 20",
            (1...100).map { s in "subgraph s\(s)\n" + (1...20).map { "n\(s)x\($0)\n" }.joined() }.joined()
                + String(repeating: "end\n", count: 100), false
        ),
        ("2,000 subgraphs", (1...2_000).map { "subgraph s\($0)\nn\($0)\nend\n" }.joined(), false),
        ("20,000 statements", (1...10_000).map { "a\($0)[\"Step \($0)\"]\na\($0) --> b\($0)\n" }.joined(), false),
        ("20,000 that can't be read", (1...20_000).map { "no statement \($0)\n" }.joined() + "A\n", false),
        ("200,000 one-letter lines", String(repeating: "a\nb\n", count: 100_000), false),
        ("a 1 MB line of statements", fill("A[x]-->B;style A fill:red;"), false),
        ("a 1 MB label", "A[\"" + fill("a; ") + "\"]", false),
        ("a 1 MB name", fill("a"), false),
        ("1 MB of open brackets", "A;" + fill("A[;"), false),
        ("1 MB of open labels", "A;" + fill("A-. x;"), false),
        ("1 MB of one chain", "A;" + fill("A -->|"), true),
        ("1 MB of open shapes", "A;" + fill("A@{;"), false),
        ("1 MB of open subgraphs", "A;" + fill("subgraph s [;end;"), false),
        ("1 MB of quotes", "A;" + fill("style \";"), false),
        ("1 MB of spaces", "A\nsubgraph s [" + fill(" ") + "x\nend\nA -- " + fill(" ") + "x", false),
    ]

    @Test(arguments: texts.map(\.name), ["flowchart", "network"])
    func importTakesNoLongerThanItsText(_ name: String, _ kind: String) throws {
        let (_, text, isRefused) = try #require(Self.texts.first { $0.name == name })
        let mark = kind == "network" ? "classDef openNexusNetwork stroke-width:1px\n" : ""
        let data = Data("flowchart TD\n\(mark)\(text)\n".utf8)
        var canvas: Canvas?
        let took = ContinuousClock().measure {
            canvas = try? Interchange.importFile(name: "f.mmd", data: data).canvases.first
        }
        #expect((canvas == nil) == isRefused, "\(name), \(kind)")
        let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
        let measured = timed("\(name), \(kind)", ms, under: Self.limit)
        #expect(ms < Self.limit, "\(measured)")
    }
    /// One group opened in itself 20,000 times is refused at the hundred and first: read to its end it took
    /// a C4 file 23 seconds and a state machine 28.
    @Test(arguments: MermaidFlowTests.nesting) func openedInItselfIsRefusedAtOnce(_ kind: String, _ what: String) throws
    {
        let data = Data(MermaidFlowTests.reopened(kind, 20_000).utf8)
        var refusal: ImportError?
        let took = ContinuousClock().measure {
            do { _ = try Interchange.importFile(name: "f.mmd", data: data) } catch { refusal = error as? ImportError }
        }
        #expect(refusal == .invalid("f", "its \(what) are more than 100 deep"))
        let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
        let measured = timed("20,000 reopened, \(kind)", ms, under: 1_000)
        #expect(ms < 1_000, "\(measured)")
    }

    // MARK: Names that are nothing

    /// What an import gives, or nil when it hasn't ended in twenty seconds. It has a thread of its own, so
    /// one that never ends fails its test and not the run.
    static func importedInTime(_ text: String) -> Result<Imported, any Error>? {
        final class Box: @unchecked Sendable { var result: Result<Imported, any Error>? }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.result = Result { try Interchange.importFile(name: "f.mmd", data: Data(text.utf8)) }
            done.signal()
        }
        thread.stackSize = 8 << 20
        thread.start()
        return done.wait(timeout: .now() + 20) == .success ? box.result : nil
    }

    /// After `subgraph`: blanks of every kind, nothing in quotes or brackets.
    static let blankTitles = [
        "", " ", " \u{2003}", " \u{A0}", " \u{200B}", " \u{FEFF}", "\t\t", " \"\"", " \" \"", " [ ]", " []", " a [ ]",
        " a [\"\"]",
    ]

    /// A subgraph whose title is blank was its own parent, and the network import never ended (the second
    /// review of pull request 127; the first text is its file). Each is read, with each topic once, in
    /// every kind of diagram that has subgraphs, boundaries or composite states.
    @Test(arguments: ["flowchart", "network", "er", "c4", "state"])
    func aBlankNameIsNobodysParent(_ kind: String) throws {
        /// A group of that name around `inside`, as the kind writes it.
        func group(_ name: String, _ inside: String) -> String {
            switch kind {
            case "c4":
                let alias = name.trimmingCharacters(in: CharacterSet(charactersIn: " []\""))
                return "Boundary(\(alias), \"\") {\n\(inside)}\n"
            case "state":
                let own = name.trimmingCharacters(in: CharacterSet(charactersIn: " []\""))
                return "state \"\" as \(own.isEmpty ? "s" : own) {\n\(inside)}\n"
            default: return "subgraph\(name)\n\(inside)end\n"
            }
        }
        func topic(_ name: String) -> String { kind == "c4" ? "Person(\(name), \"\(name)\")\n" : "\(name)\n" }
        let header =
            [
                "network": "flowchart TD\nclassDef openNexusNetwork stroke-width:1px\n", "er": "erDiagram\n",
                "c4": "C4Context\n", "state": "stateDiagram-v2\n",
            ][kind] ?? "flowchart TD\n"
        for name in Self.blankTitles {
            let texts = [
                group(name, "") + topic("A"),
                group(name, topic("B")) + group(name, topic("C")) + topic("A"),
                group(name, group(name, topic("B"))) + topic("A"),
                group(name, topic("B") + group(" s", topic("C") + group(name, topic("D")))) + topic("A"),
                group(" s", topic("s") + topic("B")) + topic("A"),
            ]
            for (i, text) in texts.enumerated() {
                let what = "\(kind) \(i), \(name.debugDescription)"
                let result = try #require(Self.importedInTime(header + text), "never ended: \(what)")
                let canvas = try #require(try result.get().canvases.first)
                let read = canvas.nodes.values.map(\.text)
                for letter in ["A", "B", "C", "D"] where text.contains(topic(letter)) {
                    #expect(read.count { $0 == letter } == 1, "\(letter) in \(what): \(read)")
                }
            }
        }
    }

    /// Two subgraphs with blank titles are two, each around its own.
    @Test(arguments: ["", "classDef openNexusNetwork stroke-width:1px\n"])
    func blankTitlesAreApart(_ mark: String) throws {
        for name in Self.blankTitles.prefix(9) {
            let text = "flowchart TD\n\(mark)subgraph\(name)\nB\nend\nsubgraph\(name)\nC\nend\nA\n"
            let result = try #require(Self.importedInTime(text), "never ended: \(name.debugDescription)")
            let canvas = try #require(try result.get().canvases.first)
            let held = canvas.boundaries.map { $0.nodes.compactMap { canvas.nodes[$0]?.text } }
            // U+200B and U+FEFF are characters to some and blanks to others: one name, or none.
            #expect(
                held == [["B"], ["C"]] || held == [["B", "C"]] && !name.allSatisfy(\.isWhitespace),
                "\(name.debugDescription)")
        }
    }
}
