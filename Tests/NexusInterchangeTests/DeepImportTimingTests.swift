import Foundation
import Testing
import TimingBudget

@testable import NexusCore
@testable import NexusInterchange

/// OPN-459: how long the long imports take, on a 512 KB stack. In `TIMED`; the budgets are in
/// `docs/plans/0.6-import-deep.md`. The first and the third are refused for their length (D914, D916), once
/// they are read and their canvas is made, which is what takes the time.
@Suite(.serialized) struct DeepImportTimingTests {
    static func chain(_ n: Int) -> String {
        "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
    }

    static let texts: [(name: String, limit: Double, isRefused: Bool, text: @Sendable () -> String)] = [
        ("a chain ten times the limit", 1_500, true, { chain(LongestChain.limit * 10) }),
        ("a star of 20,000", 6_000, false, { "flowchart TD\n" + (1...20_000).map { "c --> a\($0)\n" }.joined() }),
        (
            "a mind map four times the limit deep", 1_500, true,
            {
                "mindmap\n"
                    + (1...LongestChain.limit * 4).map { String(repeating: " ", count: $0) + "t\($0)\n" }.joined()
            }
        ),
        (
            "500 C4 boundaries", 3_000, false,
            {
                "C4Context\n"
                    + (1...500).map { "Boundary(b\($0), \"b\") {\nPerson(p\($0), \"p\")\n}\n" }.joined()
            }
        ),
        (
            "500 composite states", 3_000, false,
            { "stateDiagram-v2\n" + (1...500).map { "state b\($0) {\np\($0)\n}\n" }.joined() }
        ),
    ]

    @Test(arguments: texts.map(\.name)) func importTakesNoLongerThanItsText(_ name: String) throws {
        let (_, limit, isRefused, text) = try #require(Self.texts.first { $0.name == name })
        let data = Data(text().utf8)
        let result = SmallStack.run { () -> (Duration, (any Error)?) in
            var refusal: (any Error)?
            let took = ContinuousClock().measure {
                do { _ = try Interchange.importFile(name: "f.mmd", data: data) } catch { refusal = error }
            }
            return (took, refusal)
        }
        let (took, refusal) = try #require(result, "\(name) never ended").get()
        // Refused for its length and nothing else, or the canvas wasn't made in that time.
        #expect(refusal.map { "\($0)" } == (isRefused ? "f: \(LongestChain.reason)" : nil), "\(name)")
        let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
        let measured = timed(name, ms, under: limit)
        #expect(ms < limit, "\(measured)")
    }
}
