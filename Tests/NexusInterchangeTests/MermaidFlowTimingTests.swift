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
}
