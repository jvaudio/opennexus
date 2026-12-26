import Foundation
import NexusFormat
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

    /// How long `body` takes, in milliseconds.
    static func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let took = try ContinuousClock().measure(body)
        return Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
    }

    /// Five thousand summaries on one XMind 8 topic. Each looked through all the others' topics.
    @Test func summariesOnOneTopic() throws {
        let n = 5_000
        func topics(_ prefix: String) -> String {
            (0..<n).map { "<topic id=\"\(prefix)\($0)\"><title>t</title></topic>" }.joined()
        }
        let summaries = (0..<n).map { "<summary id=\"y\($0)\" range=\"(\($0),\($0))\" topic-id=\"s\($0)\"/>" }
        var zip = ZipWriter()
        zip.add(
            "content.xml",
            "<xmap-content><sheet id=\"s\"><topic id=\"r\"><title>r</title><children><topics type=\"attached\">"
                + topics("a") + "</topics><topics type=\"summary\">" + topics("s") + "</topics></children><summaries>"
                + summaries.joined() + "</summaries></topic></sheet></xmap-content>")
        let data = zip.finish()
        var made = 0
        let ms = try Self.milliseconds {
            made = try Interchange.importFile(name: "f.xmind", data: data).canvases[0].summaries.count
        }
        #expect(made == n)
        let measured = timed("\(n) summaries on one topic", ms, under: 3_000)
        #expect(ms < 3_000, "\(measured)")
    }

    /// A branch in eight thousand trees more, put together to be written.
    @Test func aBranchInManyTrees() {
        let n = 8_000
        var c = Canvas(id: "c1", title: "", rootText: "0")
        var last = c.root
        for i in 1...n {
            let id = NodeID("x\(i)")
            c.nodes[id] = Node(text: "\(i)", kind: .floating)
            c.floating.append(id)
            var r = Relationship(id: "r\(i)", from: .topic(last), to: .topic(id))
            r.extra["continues"] = true
            c.relationships.append(r)
            last = id
        }
        var whole = c
        let ms = Self.milliseconds { whole = c.rejoined }
        #expect(whole.relationships.isEmpty && whole.subtree(whole.root).count == n + 1)
        let measured = timed("\(n) trees joined", ms, under: 1_000)
        #expect(ms < 1_000, "\(measured)")
    }
}
