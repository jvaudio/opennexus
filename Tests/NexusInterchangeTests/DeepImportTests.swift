import Foundation
import NexusLayout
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
        /// Each topic from the root down and then each floating one's, a parent before its children: its
        /// depth, id and text.
        var topics: [String] = []
        /// Each connection, a tree's and then a relationship's: from, to and label.
        var connections: [String] = []
        var relationships = 0
        /// What opening the canvas from a file would put right.
        var repairs: [String] = []
        var boundaries: [String] = []
        var report = ""

        mutating func read(_ c: Canvas) {
            func text(_ id: NodeID?) -> String { id.flatMap { c.nodes[$0]?.text } ?? "∅" }
            for top in c.tops {
                c.walk(from: top) { id, n, depth in
                    topics.append("\(depth) \(id.rawValue) \(n.text)")
                    for ch in n.children { connections.append("\(n.text) \(text(ch)) \(c.nodes[ch]?.edgeLabel ?? "")") }
                }
            }
            for r in c.relationships { connections.append("\(text(r.from.topic)) \(text(r.to.topic)) \(r.label)") }
        }
    }

    /// What the report says of `n` branches cut at the deepest a document is opened with.
    static func continued(_ n: Int) -> String {
        "\(n) approximated\n~ Branches over 256 levels deep, continued in new trees (every connection is kept)"
            + (n > 1 ? " ×\(n)" : "") + "\n"
    }

    static func made(_ name: String, _ text: String) throws -> Made {
        let data = Data(text.utf8)
        let result = SmallStack.run { () -> Made in
            let im = try Interchange.importFile(name: name, data: data)
            var out = Made()
            var c = im.canvases[0]
            out.read(c)
            out.repairs = c.repair()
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

    /// How many trees hold a chain of `n` when each has `levels`.
    static func trees(_ n: Int, _ levels: Int = Canvas.maxDepth) -> Int { (n + levels - 1) / levels }

    /// `a1 --> a2 --> …` up to the limit, in one statement and in one for each line: each step under the last.
    static func chain() throws {
        let n = LongestChain.limit
        // 256 levels, and the next step starts again at the top (D912).
        let expected = (1...n).map { "\(($0 - 1) % 256) n\($0) a\($0)" }
        let one = "flowchart TD\n" + (1...n).map { "a\($0)" }.joined(separator: " --> ") + "\n"
        let many = "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
        for text in [one, many] {
            let made = try made("f.mmd", text)
            #expect(made.topics == expected && made.relationships == trees(n) - 1 && made.repairs.isEmpty)
            #expect(
                Set(made.connections) == Set((1..<n).map { "a\($0) a\($0 + 1) " }) && made.connections.count == n - 1)
            #expect(
                made.report.hasSuffix("\(n) topics, 0 markers, 0 notes\n0 not converted\n" + continued(trees(n) - 1)))
        }
    }

    @Test func aChainAtTheLimit() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.chain() }
        #else
        try Self.chain()
        #endif
    }

    /// The layout of a chain at the limit, on the same small stack. The scene itself can't be built there:
    /// `SceneBuilder` is bound to the main actor. `LongImportTests` shows one, hosted in the iPad's simulator.
    /// An outline's layout isn't tried: `TreeLayout` runs out of 512 KB well before 256 levels (OPN-481).
    static func laidOut() throws {
        let n = LongestChain.limit
        let text = "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
        let result = SmallStack.run { () -> [Double] in
            let c = try Interchange.importFile(name: "f.mmd", data: Data(text.utf8)).canvases[0]
            let order = c.tops.flatMap { c.subtree($0) }
            let sizes = Dictionary(uniqueKeysWithValues: order.map { ($0, CGSize(width: 120, height: 40)) })
            let edges =
                order.flatMap { id in (c.nodes[id]?.children ?? []).map { (id, $0) } }
                + c.relationships.compactMap(\.topics).map { ($0.from, $0.to) }
            let links = edges.enumerated().map { RankRouter.Link(id: "l\($0)", from: $1.0, to: $1.1) }
            let frames = GraphLayout.layout(nodes: sizes, order: order, edges: edges, links: links).frames
            return order.compactMap { frames[$0].map { Double($0.center.y) } }
        }
        let down = try #require(result, "never ended").get()
        #expect(down.count == n && zip(down, down.dropFirst()).allSatisfy { $0 < $1 }, "each step below the last")
    }

    @Test func aChainAtTheLimitIsLaidOut() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.laidOut() }
        #else
        try Self.laidOut()
        #endif
    }

    /// Ten times the limit as a paste reads it, before it is refused, and a chain at the limit that ends where
    /// it began.
    static func pastedAndRing() throws {
        let n = LongestChain.limit * 10
        let text = "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
        let result = SmallStack.run { () -> Int in
            guard let (canvas, _) = Interchange.parsePasted(text) else { return -1 }
            var report = ImportReport(source: "", format: "")
            var copy = canvas
            copy.root.text = "b"
            guard copy != canvas, copy.root.children == canvas.root.children else { return -2 }
            // A paste under a topic three deep: every tree of it comes, and none is too deep there.
            let f = CanvasBuilder.fragment(canvas, id: "c1", levels: Canvas.maxDepth - 4)
            // Only the first is under it; the others are joined to the step they go on from (OPN-490).
            let under = f.nodes[f.root]?.children ?? []
            let trees = under + f.floating
            guard under.count == 1 else { return -5 }
            guard trees.count == Self.trees(n, Canvas.maxDepth - 4),
                trees.allSatisfy({ f.height(of: $0) < Canvas.maxDepth - 4 })
            else { return -3 }
            guard f.relationships.count == trees.count - 1, f.nodes.count == n + 1 else { return -4 }
            return canvas.topicCount + CanvasBuilder.build(copy, id: "c1", report: &report).nodes.count
        }
        let count = try #require(result, "never ended").get()
        #expect(count == 2 * n)
        let m = LongestChain.limit
        let round = "flowchart TD\n" + (1..<m).map { "a\($0) --> a\($0 + 1)\n" }.joined() + "a\(m) -->|again| a1\n"
        let ring = try made("f.mmd", round)
        #expect(ring.topics.count == m && ring.topics.last == "\((m - 1) % 256) n\(m) a\(m)")
        #expect(ring.relationships == Self.trees(m) && ring.connections.contains("a\(m) a1 again"))
    }

    @Test func aPastedChainAndARing() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.pastedAndRing() }
        #else
        try Self.pastedAndRing()
        #endif
    }

    /// Five thousand steps from one, and as many as a chain may have in the kinds of diagram whose topics are
    /// all on one level.
    static func wide() throws {
        let star = try made("f.mmd", "flowchart TD\n" + (1...5_000).map { "c --> a\($0)\n" }.joined())
        #expect(star.topics == ["0 n1 c"] + (1...5_000).map { "1 n\($0 + 1) a\($0)" })
        let n = LongestChain.limit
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

    /// A chain imported, saved, closed and opened again is the chain it was (D912): every topic and
    /// connection, the labels too, and no tree deeper than a document is opened with.
    static func reopened() throws {
        let n = LongestChain.limit
        let text = "flowchart TD\n" + (1..<n).map { "a\($0) -->|to \($0 + 1)| a\($0 + 1)\n" }.joined()
        let result = SmallStack.run { () -> (Made, Made, [String], Int) in
            let im = try Interchange.importFile(name: "f.mmd", data: Data(text.utf8))
            let doc = try NexusPackage.read(files: NexusPackage.files(for: im.document))
            var (before, after) = (Made(), Made())
            before.read(im.canvases[0])
            let c = doc.orderedCanvases[0]
            after.read(c)
            return (before, after, c.validate(), c.tops.map { c.height(of: $0) }.max() ?? 0)
        }
        let (before, after, problems, height) = try #require(result, "never ended").get()
        #expect(after.topics == before.topics && after.topics.count == n)
        #expect(after.connections == before.connections)
        #expect(Set(after.connections) == Set((1..<n).map { "a\($0) a\($0 + 1) to \($0 + 1)" }))
        #expect(after.connections.count == n - 1 && problems.isEmpty && height == Canvas.maxDepth - 1)
    }

    @Test func aChainSurvivesSavingAndReopening() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.reopened() }
        #else
        try Self.reopened()
        #endif
    }

    // MARK: Too long

    /// A chain over the limit (D914, D916) is refused by the file's name, whatever draws it: a flowchart's steps,
    /// a ring, an outline, and one far longer. The limit itself imports, as `chain`, `pastedAndRing`, `reopened`
    /// and `mindMaps` show. Not OPML: OPN-482.
    static func tooLong() throws {
        let n = LongestChain.limit + 1
        let words = "it has a chain of more than \(LongestChain.limit) topics, each joined to the next"
        let refusal = ImportError.invalid("f", words)
        #expect("\(refusal)" == "f: \(words)")
        func steps(_ n: Int) -> String {
            "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
        }
        for (name, text) in [
            ("f.mmd", steps(n)), ("f.mmd", steps(n) + "a\(n) --> a1\n"), ("f.mmd", steps(n) + "b\n"),
            ("f.txt", indented(n, "")), ("f.md", indented(n, "- ")),
            ("f.mmd", steps(LongestChain.limit * 10)), ("f.txt", indented(LongestChain.limit * 4, "")),
        ] {
            #expect(throws: refusal, "\(name)") { try Self.made(name, text) }
        }
        // A title is no step: two first steps under one, the longer chain at the limit.
        #expect(try made("f.mmd", steps(LongestChain.limit) + "b\n").topics.count == LongestChain.limit + 2)
    }

    @Test func aChainOverTheLimitIsRefused() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.tooLong() }
        #else
        try Self.tooLong()
        #endif
    }

    /// The other tests follow the limit wherever it goes, so this one holds it down. What the iPad's main thread
    /// can draw is why it is 500 (D916): a flowchart's chain of 1,200 was drawn with 1 MB in debug on Linux, and
    /// 1,400 crashed. When building a scene no longer uses stack in step with the chain (OPN-489), this goes.
    @Test func theLimitIsWhatAnIPadCanDraw() {
        #expect(LongestChain.limit <= 1_000)
    }

    /// The longest way is along children and relationships; a ring counts each topic once, a line to itself
    /// nothing, and of two ways to a topic the longer counts.
    @Test func howLongAChainIs() throws {
        func length(_ text: String) throws -> Int {
            LongestChain.length(try Interchange.importFile(name: "f.mmd", data: Data(text.utf8)).canvases[0])
        }
        #expect(try length("flowchart TD\na\n") == 1)
        #expect(try length("flowchart TD\na --> b --> c\na --> c\nc --> c\n") == 3)
        #expect(try length("flowchart TD\na --> c\na --> b --> c --> d\n") == 4)
        #expect(try length("flowchart TD\na --> b --> c --> a\n") == 3)
        let ring = try length("flowchart TD\n" + (1..<400).map { "a\($0) --> a\($0 + 1)\n" }.joined() + "a400 --> a1\n")
        #expect(ring == 400)
    }

    /// Rings on the way don't make a chain shorter, whichever of their topics the canvas lists first.
    @Test func aChainThroughRingsIsCountedWhole() {
        /// A canvas of topics named by `order`, joined by `lines` alone.
        func length(_ order: [String], _ lines: [(String, String)]) -> Int {
            var c = Canvas(id: "c1", title: "", rootText: "")
            for id in order {
                c.nodes[NodeID(id)] = Node(text: id, kind: .floating)
                c.floating.append(NodeID(id))
            }
            for (i, (a, b)) in lines.enumerated() {
                c.relationships.append(
                    Relationship(id: "r\(i)", from: .topic(NodeID(a)), to: .topic(NodeID(b))))
            }
            return LongestChain.length(c)
        }
        // Listed backwards, with a line from its last to its second.
        let back = (1..<501).map { ("n\($0 + 1)", "n\($0)") } + [("n1", "n500")]
        #expect(length((1...501).map { "n\($0)" }, back) == 501)
        // Forty chains of ten, each ending in a ring of two that the next starts from; the rings are listed first,
        // the topic the way leaves by before the one it comes in by.
        var (rings, steps, lines): ([String], [String], [(String, String)]) = ([], [], [])
        for k in 0..<40 {
            let chain = (1...10).map { "c\(k)-\($0)" }
            rings += ["out\(k)", "in\(k)"]
            steps += chain
            lines += zip(chain, chain.dropFirst()).map { ($0, $1) }
            lines += [("c\(k)-10", "in\(k)"), ("in\(k)", "out\(k)"), ("out\(k)", "in\(k)")]
            if k > 0 { lines.append(("out\(k - 1)", "c\(k)-1")) }
        }
        #expect(length(rings + steps, lines) == 480)
        // Every line both ways: the way along is as long as the chain, and no topic counts twice.
        let both = (1..<300).flatMap { [("n\($0)", "n\($0 + 1)"), ("n\($0 + 1)", "n\($0)")] }
        #expect(length((1...300).map { "n\($0)" }, both) == 300)
        // Lines both ways between a hub and its topics make them one ring, which counts at its full size though no
        // way through it has more than three topics: the safe side (D916).
        let hub = (1...600).flatMap { [("hub", "n\($0)"), ("n\($0)", "hub")] }
        #expect(length(["hub"] + (1...600).map { "n\($0)" }, hub) == 601)
    }

    /// A canvas of floating topics named by `order`, joined by `lines` alone. Its root, `n1`, is by itself.
    static func canvas(_ order: [String], _ lines: [(String, String)], type: DiagramType = .mindmap) -> Canvas {
        var c = Canvas(id: "c1", title: "", type: type, rootText: "")
        for id in order {
            c.nodes[NodeID(id)] = Node(text: id, kind: .floating)
            c.floating.append(NodeID(id))
        }
        for (i, (a, b)) in lines.enumerated() {
            c.relationships.append(Relationship(id: "r\(i)", from: .topic(NodeID(a)), to: .topic(NodeID(b))))
        }
        return c
    }

    /// `n` topics named `name` and a number, and the lines from each to the next.
    static func row(_ name: String, _ n: Int) -> (topics: [String], lines: [(String, String)]) {
        ((1...n).map { "\(name)\($0)" }, (1..<n).map { ("\(name)\($0)", "\(name)\($0 + 1)") })
    }

    /// A chain can't be made to look shorter by putting it in a ring, or by the order its topics are listed in.
    @Test func aRingIsCountedAtItsFullSize() throws {
        // The whole chain in one ring, with lines that skip ahead from its first topic to every other.
        let n = LongestChain.limit + 1
        let (topics, lines) = Self.row("a", n)
        let skips = [("a\(n)", "a1"), ("a\(n - 1)", "a2")] + (3...n).map { ("a1", "a\($0)") }
        #expect(LongestChain.length(Self.canvas(topics, lines + skips)) == n)
        // A chain that a ring of two leads into, listed from three quarters of the way, then half, then a quarter.
        let (path, steps) = Self.row("p", 1_000)
        let first = ["p750", "p500", "p250"]
        let fed = Self.canvas(
            first + path.filter { !first.contains($0) } + ["q1", "q2"],
            steps + [("q1", "q2"), ("q2", "q1"), ("q2", "p1")])
        #expect(LongestChain.length(fed) == 1_002)
        // A ring at the limit is let in, one over it isn't, and a topic before or after the ring counts too.
        func ring(_ n: Int, _ more: [(String, String)] = []) -> Canvas {
            let (topics, lines) = Self.row("a", n)
            return Self.canvas(topics + ["x"], lines + [("a\(n)", "a1")] + more)
        }
        let limit = LongestChain.limit
        try LongestChain.check(ring(limit), name: "f")
        let refusal = ImportError.invalid("f", LongestChain.reason)
        for over in [ring(limit + 1), ring(limit, [("x", "a7")]), ring(limit, [("a7", "x")])] {
            #expect(throws: refusal) { try LongestChain.check(over, name: "f") }
        }
    }

    /// The topics on the longest way by trying every one. For small canvases only.
    static func longestByTrying(_ ids: [NodeID], _ lines: [(NodeID, NodeID)]) -> Int {
        var longest = 0
        var ways = ids.map { [$0] }
        while let way = ways.popLast() {
            longest = max(longest, way.count)
            for (a, b) in lines where a == way.last && !way.contains(b) { ways.append(way + [b]) }
        }
        return longest
    }

    /// Small seeded canvases, of children and relationships, against every way tried: never counted short, and
    /// exactly where no lines go round. A title, or a root made up to hold several, is no step.
    @Test func noChainIsCountedShort() {
        var rng = MermaidNamesTests.Seeded(state: 459)
        var (exact, rings) = (0, 0)
        for round in 0..<600 {
            let type: DiagramType = round % 3 == 0 ? .architecture : .mindmap
            let rootIsStep = round % 3 != 1
            var c = Canvas(id: "c1", title: "", type: type, rootText: "root")
            var ids = [c.root]
            for i in 0..<Int.random(in: 1...7, using: &rng) {
                let id = NodeID("t\(i)")
                if Int.random(in: 0..<3, using: &rng) > 0 {
                    c.nodes[id] = Node(text: "\(i)")
                    c.nodes[ids.randomElement(using: &rng)!]?.children.append(id)
                } else {
                    c.nodes[id] = Node(text: "\(i)", kind: .floating)
                    c.floating.append(id)
                }
                ids.append(id)
            }
            // Listed in any order. In half of them each line goes from an earlier topic to a later one, as
            // children do, so none can go round.
            c.floating.shuffle(using: &rng)
            for i in 0..<Int.random(in: 0...9, using: &rng) {
                var (a, b) = (Int.random(in: 0..<ids.count, using: &rng), Int.random(in: 0..<ids.count, using: &rng))
                if round % 2 == 0, a > b { swap(&a, &b) }
                c.relationships.append(Relationship(id: "r\(i)", from: .topic(ids[a]), to: .topic(ids[b])))
            }
            let hasRoot = type == .mindmap && rootIsStep
            let steps = hasRoot ? ids : ids.filter { $0 != c.root }
            var lines: [(NodeID, NodeID)] = []
            for id in ids { for ch in c.nodes[id]?.children ?? [] { lines.append((id, ch)) } }
            for r in c.relationships { if let (a, b) = r.topics, a != b { lines.append((a, b)) } }
            if !hasRoot { lines.removeAll { $0.0 == c.root || $0.1 == c.root } }
            let (real, counted) = (
                Self.longestByTrying(steps, lines), LongestChain.length(c, rootIsStep: rootIsStep)
            )
            if round % 2 == 0 {
                #expect(counted == real, "round \(round)")
                exact += 1
            } else {
                #expect(counted >= real && counted <= steps.count, "round \(round)")
                if counted > real { rings += 1 }
            }
        }
        #expect(exact == 300 && rings > 0, "some have rings that count for more than the way through them")
    }

    /// A chain of a hundred thousand topics, and a ring of as many, are counted on a small stack.
    static func hundredThousand() throws {
        let n = 100_000
        let result = SmallStack.run { () -> [Int] in
            let (topics, lines) = row("a", n)
            return [lines, lines + [("a\(n)", "a1")]].map { LongestChain.length(canvas(topics, $0)) }
        }
        let counted = try #require(result, "never ended").get()
        #expect(counted == [n, n])
    }

    @Test func aHundredThousandTopicsAreCounted() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.hundredThousand() }
        #else
        try Self.hundredThousand()
        #endif
    }

    /// Pasting is refused in the same words when the canvas gets a chain over the limit, not when it had one.
    @Test func aPasteThatMakesTooLongAChainIsRefused() throws {
        func canvas(_ n: Int) -> Canvas {
            var c = Canvas(id: "c1", title: "", rootText: "1")
            var last = c.root
            for i in 1..<n {
                let id = NodeID("x\(i)")
                c.nodes[id] = Node(text: "\(i + 1)")
                if i % 200 == 0 {
                    c.floating.append(id)
                    c.relationships.append(Relationship(id: "r\(i)", from: .topic(last), to: .topic(id)))
                } else {
                    c.nodes[last]?.children.append(id)
                }
                last = id
            }
            return c
        }
        let (short, whole, over) = (
            canvas(3), canvas(LongestChain.limit), canvas(LongestChain.limit + 1)
        )
        #expect(LongestChain.length(over) == LongestChain.limit + 1)
        try LongestChain.checkPaste(from: short, to: whole)
        try LongestChain.checkPaste(from: over, to: over)
        let refusal = ImportError.invalid(
            "Clipboard", "it has a chain of more than \(LongestChain.limit) topics, each joined to the next")
        #expect(throws: refusal) { try LongestChain.checkPaste(from: whole, to: over) }
    }

    /// What a paste is part of is what counts: all that is joined to a pasted topic, whichever way the lines go,
    /// and nothing else on the canvas.
    @Test func aPasteIsMeasuredWithWhatItIsJoinedTo() throws {
        let limit = LongestChain.limit
        let refusal = ImportError.invalid("Clipboard", LongestChain.reason)
        let (chain, steps) = Self.row("a", limit)
        let (ring, round) = Self.row("o", limit + 1)
        // A chain at the limit, a ring over it that nothing else is joined to, and a topic by itself.
        for type in [DiagramType.mindmap, .architecture] {
            let before = Self.canvas(chain + ring + ["s"], steps + round + [("o\(limit + 1)", "o1")], type: type)
            /// `before` with a topic pasted, under `parent` or floating with `line`.
            func pasted(under parent: String? = nil, line: (String, String)? = nil) -> Canvas {
                var c = before
                c.nodes["x"] = Node(text: "x", kind: parent == nil ? .floating : .topic)
                if let parent { c.nodes[NodeID(parent)]?.children.append("x") } else { c.floating.append("x") }
                if let (a, b) = line {
                    c.relationships.append(Relationship(id: "rx", from: .topic(NodeID(a)), to: .topic(NodeID(b))))
                }
                return c
            }
            // One topic makes the chain one longer, at either end. The ring counted for as much before.
            for longer in [
                pasted(under: "a\(limit)"), pasted(line: ("a\(limit)", "x")), pasted(line: ("x", "a1")),
                pasted(under: "o3"),
            ] {
                #expect(throws: refusal, "\(type)") { try LongestChain.checkPaste(from: before, to: longer) }
            }
            // Beside what was over the limit, or on the chain without making it longer.
            for fine in [pasted(), pasted(under: "s"), pasted(under: before.root.rawValue), pasted(under: "a3")] {
                try LongestChain.checkPaste(from: before, to: fine)
            }
        }
        // A chain that is too long by itself, on an empty canvas, and one that isn't.
        let empty = Self.canvas([], [])
        try LongestChain.checkPaste(from: empty, to: Self.canvas(chain, steps))
        let (long, all) = Self.row("a", limit + 1)
        #expect(throws: refusal) { try LongestChain.checkPaste(from: empty, to: Self.canvas(long, all)) }
    }

    // MARK: Outlines

    /// An outline `n` levels deep, `t1` at the top, in indented text or Markdown.
    static func indented(_ n: Int, _ mark: String) -> String {
        (1...n).map { String(repeating: "  ", count: $0 - 1) + mark + "t\($0)\n" }.joined()
    }

    /// The outline formats go on past 256 levels in the same way (D912): what makes their canvas is shared with
    /// every other format. Each of these is an outline 300 deep.
    static func outlines() throws {
        let n = 300
        let expected = (1...n).map { "\(($0 - 1) % 256) t\($0)" }
        for (name, text) in [("f.txt", indented(n, "")), ("f.md", indented(n, "- "))] {
            let made = try made(name, text)
            #expect(made.topics.map { $0.replacing(#/ [^ ]+ /#, with: " ", maxReplacements: 1) } == expected, "\(name)")
            #expect(made.connections.count == n - 1 && made.connections.last == "t256 t257 ", "\(name)")
            #expect(made.relationships == 1 && made.repairs.isEmpty, "\(name)")
            #expect(made.report.hasSuffix(continued(1)), "\(name): \(made.report)")
        }
    }

    @Test func anOutline300Deep() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepImportTests.outlines() }
        #else
        try Self.outlines()
        #endif
    }

    /// Exactly as deep as a document may be, nothing changes. One more step, under a title too, starts the
    /// second tree; so does each branch of a step that deep, and a stadium with steps after it is no end.
    @Test func whereAChainIsContinued() throws {
        func chain(_ n: Int) -> String { (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined() }
        let whole = try Self.made("f.mmd", "flowchart TD\n" + chain(256))
        #expect(whole.relationships == 0 && whole.report.hasSuffix("0 not converted\n"))
        #expect(whole.topics.last == "255 n256 a256" && whole.repairs.isEmpty)
        let branches = try Self.made("f.mmd", "flowchart TD\n" + chain(255) + "a255 --> x([X])\nx -->|l| y\nx --> z\n")
        #expect(branches.topics.suffix(3) == ["255 n256 X", "0 n257 y", "0 n258 z"])
        #expect(branches.connections.suffix(2) == ["X y l", "X z "] && branches.repairs.isEmpty)
        #expect(branches.report.hasSuffix(Self.continued(2)))
        // Two first steps are under the title, a level down.
        let titled = try Self.made("f.mmd", "flowchart TD\nb\n" + chain(256))
        #expect(titled.relationships == 1 && titled.topics.last == "0 n258 a256" && titled.repairs.isEmpty)
    }

    /// A summary is drawn over topics that are children of its one parent. So where such topics would be too deep,
    /// their parent starts the new tree and takes them along, and so on up when that one is in a summary's range too.
    @Test func aSummaryKeepsItsRangeWhereABranchIsContinued() throws {
        /// `t1` over `t2` and so on, the last over `a` and `b`, with a summary over those and one over each of `over`.
        func canvas(_ n: Int, over: [Int] = [], levels: Int) -> Canvas {
            var topic = ITopic("t\(n)", ref: "t\(n)", children: [ITopic("a", ref: "a"), ITopic("b", ref: "b")])
            for i in (1..<n).reversed() { topic = ITopic("t\(i)", ref: "t\(i)", children: [topic]) }
            var ic = ICanvas(title: "", root: topic)
            ic.summaries = [.init(parent: "t\(n)", from: "a", to: "b", topic: ITopic("both"))]
            ic.summaries += over.map {
                .init(parent: "t\($0 - 1)", from: "t\($0)", to: "t\($0)", topic: ITopic("over"))
            }
            var report = ImportReport(source: "", format: "")
            return CanvasBuilder.build(ic, id: "c1", levels: levels, report: &report)
        }
        func check(_ c: Canvas, _ levels: Int, starts: [String], _ comment: Comment) {
            #expect(c.floating.compactMap { c.nodes[$0]?.text } == starts, comment)
            #expect((c.tops.map { c.height(of: $0) }.max() ?? 0) < levels && c.validate().isEmpty, comment)
            for s in c.summaries {
                let kids = c.nodes[s.parent]?.children ?? []
                #expect(kids.contains(s.from) && kids.contains(s.to), comment)
            }
        }
        // The last level a document is opened with, and the first past it.
        check(canvas(255, levels: 256), 256, starts: [], "in one tree")
        check(canvas(256, levels: 256), 256, starts: ["t256"], "a and b would be too deep")
        check(canvas(7, levels: 8), 8, starts: [], "in one tree")
        check(canvas(8, over: [8], levels: 8), 8, starts: ["t7"], "t8 is in a range too")
        check(canvas(8, over: [8, 7], levels: 8), 8, starts: ["t6"], "and t7")
        check(canvas(9, levels: 8), 8, starts: ["t9"], "t9 is too deep itself")
        // Ranges all the way down can't all be kept; no tree is too deep for that.
        let all = canvas(12, over: Array(2...12), levels: 4)
        #expect((all.tops.map { all.height(of: $0) }.max() ?? 0) < 4 && all.validate().isEmpty)
    }

    // MARK: Deep

    /// Mind maps as deep as a chain may be long, in Mermaid's indents and PlantUML's stars.
    static func mindMaps() throws {
        let n = LongestChain.limit
        let expected = (1...n).map { "\(($0 - 1) % 256) n\($0) t\($0)" }
        let mermaid = "mindmap\n" + (1...n).map { String(repeating: " ", count: $0) + "t\($0)\n" }.joined()
        let stars = (1...n).map { String(repeating: "*", count: $0) + " t\($0)\n" }.joined()
        let deep = try made("m.mmd", mermaid)
        #expect(deep.topics == expected && deep.connections.count == n - 1 && deep.repairs.isEmpty)
        #expect(deep.report.hasSuffix(continued(trees(n) - 1)))
        #expect(try made("m.puml", "@startmindmap\n\(stars)@endmindmap\n").topics == expected)
        #expect(try made("w.puml", "@startwbs\n\(stars)@endwbs\n").topics == expected)
    }

    @Test func aMindMapAtTheLimit() async throws {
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
