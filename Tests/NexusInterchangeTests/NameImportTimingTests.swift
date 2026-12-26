import Foundation
import Testing
import TimingBudget

@testable import NexusCore
@testable import NexusInterchange

/// OPN-482: the class, entity relationship and sequence imports look a name up and not through every one before
/// it, so 20,000 names take about four times as long as 5,000. In `TIMED`; the budgets are in
/// `docs/plans/0.6-import-readers.md`.
@Suite(.serialized) struct NameImportTimingTests {
    static let kinds: [(name: String, header: String, line: @Sendable (Int) -> String)] = [
        ("class", "classDiagram", { "a\($0) --> b\($0)\n" }),
        ("entity relationship", "erDiagram", { "a\($0) ||--o{ b\($0) : x\n" }),
        ("sequence", "sequenceDiagram", { "a\($0)->>b\($0): x\n" }),
    ]

    /// How long `count` names take, in milliseconds.
    static func time(_ kind: (name: String, header: String, line: @Sendable (Int) -> String), _ count: Int) throws
        -> Double
    {
        let data = Data((kind.header + "\n" + (1...count / 2).map(kind.line).joined()).utf8)
        var topics = 0
        let took = try ContinuousClock().measure {
            topics = try Interchange.importFile(name: "f.mmd", data: data).canvases[0].nodes.count
        }
        #expect(topics == count + 1)
        return Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
    }

    /// Four times the names took 6.6 to 8.4 times as long while each was looked for among the others.
    @Test(arguments: kinds.map(\.name)) func timeGrowsWithTheNumberOfNames(_ name: String) throws {
        let kind = try #require(Self.kinds.first { $0.name == name })
        let few = try min(Self.time(kind, 5_000), Self.time(kind, 5_000))
        let many = try Self.time(kind, 20_000)
        let measured = timed("20,000 names against 5,000, \(name)", many, under: 6 * few)
        #expect(many < 6 * few, "\(measured)")
    }
}
