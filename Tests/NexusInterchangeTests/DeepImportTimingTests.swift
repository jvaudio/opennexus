import Foundation
import Testing
import TimingBudget

@testable import NexusCore
@testable import NexusInterchange

/// OPN-459: how long the long imports take, on a 512 KB stack. In `TIMED`; the budgets are in
/// `docs/plans/0.6-import-deep.md`. A chain of 20,000 has about four times the budget of one of 5,000, so a
/// step that goes through all the others for each shows.
@Suite(.serialized) struct DeepImportTimingTests {
    static func chain(_ n: Int) -> String {
        "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
    }

    static let texts: [(name: String, limit: Double, text: @Sendable () -> String)] = [
        ("a chain of 5,000", 1_500, { chain(5_000) }),
        ("a chain of 20,000", 6_000, { chain(20_000) }),
        ("a star of 20,000", 6_000, { "flowchart TD\n" + (1...20_000).map { "c --> a\($0)\n" }.joined() }),
        (
            "a mind map 2,000 deep", 1_500,
            { "mindmap\n" + (1...2_000).map { String(repeating: " ", count: $0) + "t\($0)\n" }.joined() }
        ),
        (
            "500 C4 boundaries", 3_000,
            {
                "C4Context\n"
                    + (1...500).map { "Boundary(b\($0), \"b\") {\nPerson(p\($0), \"p\")\n}\n" }.joined()
            }
        ),
        (
            "500 composite states", 3_000,
            { "stateDiagram-v2\n" + (1...500).map { "state b\($0) {\np\($0)\n}\n" }.joined() }
        ),
    ]

    @Test(arguments: texts.map(\.name)) func importTakesNoLongerThanItsText(_ name: String) throws {
        let (_, limit, text) = try #require(Self.texts.first { $0.name == name })
        let data = Data(text().utf8)
        let result = SmallStack.run {
            try ContinuousClock().measure { _ = try Interchange.importFile(name: "f.mmd", data: data) }
        }
        let took = try #require(result, "\(name) never ended").get()
        let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
        let measured = timed(name, ms, under: limit)
        #expect(ms < limit, "\(measured)")
    }
}
