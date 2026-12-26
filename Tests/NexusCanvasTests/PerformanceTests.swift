import AppKit
import Foundation
import NexusFormat
import Testing
import TimingBudget

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene
@testable import NexusTheme

/// A map with `mains × subs × leaves` topics under one root.
func bigDocument(mains: Int, subs: Int, leaves: Int) -> DocumentModel {
    var c = Canvas(id: "c1", title: "Big", rootText: "Benchmark")
    var undo = UndoStack()
    c.edit("Build", undo: &undo) { e in
        for m in 0..<mains {
            let mid = try! e.addChild(of: e.canvas.root, text: "Main topic \(m)")
            for s in 0..<subs {
                let sid = try! e.addChild(of: mid, text: "Subtopic \(m).\(s) with words")
                for l in 0..<leaves { try! e.addChild(of: sid, text: "Leaf \(m).\(s).\(l)") }
            }
        }
    }
    return DocumentModel(canvases: [c])
}

func median(_ xs: [Duration]) -> Duration { xs.sorted()[xs.count / 2] }

func ms(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

@MainActor
@Suite(.serialized) struct PerformanceTests {
    /// Key press to a new node with a live caret: under 16 ms (one frame at 60 Hz).
    @Test func keyToCaretUnder16ms() throws {
        let h = CanvasHarness(model: bigDocument(mains: 8, subs: 5, leaves: 4))  // 209 topics
        let clock = SuspendingClock()
        var samples: [Duration] = []
        for i in 0..<30 {
            let main = h.canvas.nodes[h.canvas.root]!.children[i % 8]
            h.controller.select(main)
            let d = clock.measure { h.press("tab") }
            #expect(h.controller.mode == .edit)
            #expect(h.window.firstResponder === h.host.canvasView.editor)
            #expect(!h.host.canvasView.editor.isHidden)
            samples.append(d)
            h.press("return")
        }
        let m = median(samples)
        print("key→caret median \(ms(m)) ms, max \(ms(samples.max()!)) ms")
        let note = timed("key→caret median", ms(m), under: 16)
        #expect(ms(m) < 16, "\(note)")
    }

    /// Key press to caret with the guide open (M41): still under 16 ms. Matching waits for
    /// the next run-loop turn.
    @Test func keyToCaretUnder16msWithTheGuideOpen() throws {
        let h = CanvasHarness(model: bigDocument(mains: 8, subs: 5, leaves: 4))
        h.controller.guideVisible = true
        let clock = SuspendingClock()
        var samples: [Duration] = []
        for i in 0..<30 {
            let main = h.canvas.nodes[h.canvas.root]!.children[i % 8]
            h.controller.select(main)
            h.controller.updateGuide()
            let d = clock.measure { h.press("tab") }
            #expect(h.controller.mode == .edit && h.controller.guideUpdatePending)
            samples.append(d)
            h.press("return")
            h.controller.updateGuide()
        }
        let m = median(samples)
        let note = timed("key→caret median with the guide open", ms(m), under: 16)
        #expect(ms(m) < 16, "\(note)")
    }

    /// Layout reflow on a 1,000-node map: under 50 ms.
    @Test func reflow1000NodesUnder50ms() {
        let doc = bigDocument(mains: 10, subs: 10, leaves: 9)  // 1,011 topics
        let store = DocumentStore(model: doc)
        let controller = CanvasController(store: store)
        #expect(controller.scene.nodes.count == 1011)
        let clock = SuspendingClock()
        let target = controller.canvas.nodes[controller.canvas.root]!.children[3]
        var samples: [Duration] = []
        for i in 0..<20 {
            controller.select(target)
            let d = clock.measure {
                controller.perform("Typing") { $0.setText(target, "Renamed \(i)") }
            }
            samples.append(d)
        }
        let m = median(samples)
        print("1k reflow median \(ms(m)) ms")
        let note = timed("1k reflow median", ms(m), under: 50)
        #expect(ms(m) < 50, "\(note)")
    }

    /// The same for a technical canvas whose lines are routed (OPN-147): 1,000 classes, entities
    /// or states, 1,200 relationships, each with a label, and one topic renamed. The bar counts
    /// topics, rows among them (D890), so entities with columns are 200 with four each, and their
    /// 240 relationships, as many to an entity as above, end on rows.
    @Test func reflow1000ClassesUnder50ms() { reflowTechnical("classes", Self.classes) }
    @Test func reflow1000EntitiesUnder50ms() { reflowTechnical("entities", Self.entities()) }
    @Test func reflow200EntitiesWithColumnsUnder50ms() {
        reflowTechnical("topics of entities with columns", Self.columned(lines: 240), lines: 240)
    }
    @Test func reflow1000StatesUnder50ms() { reflowTechnical("states", Self.states) }

    static var classes: Canvas { RouteSamples.large(boxes: 1_000, lines: 1_200) }
    static func entities(columns: Int = 0) -> Canvas {
        RouteSamples.large(
            boxes: 1_000, lines: 1_200, RouteSamples.erType, tree: "exactlyOneToZeroOrMore",
            more: "zeroOrOneToZeroOrMore", rows: columns)
    }
    /// 200 entities of four columns, 1,001 topics with the title, joined from row to row.
    static func columned(lines: Int) -> Canvas {
        RouteSamples.large(
            boxes: 200, lines: lines, RouteSamples.erType, tree: "exactlyOneToZeroOrMore",
            more: "zeroOrOneToZeroOrMore", rows: 4, onRows: true)
    }
    static var states: Canvas {
        RouteSamples.large(
            boxes: 1_000, lines: 1_200, RouteSamples.stateType, tree: "transition", more: "transition")
    }

    /// The same with 40 boundaries to keep apart (OPN-400), some inside others; and what keeping
    /// them apart costs, printed. Not under the product's 50 ms yet: this canvas took 54.7 on the CI Mac
    /// before they were kept apart (the run is in `docs/plans/0.6-boundaries-1.md`). 58 holds the
    /// line until a ticket of its own brings it under 50 (D911).
    @Test func reflow1000WithBoundariesUnder58ms() {
        let c = RouteSamples.largeWithBoundaries()
        #expect(c.boundaries.count == 40)
        reflowTechnical("containers in 40 boundaries", c, under: 58)
        let s = RouteSceneTests.scene(c)
        #expect(BoundaryLayoutTests.faults(s, c).isEmpty)
        let input = SceneBuilder(measurer: NodeMeasurer()).techInput(
            c, sizes: s.nodes.mapValues(\.frame.size), included: s.order.filter { $0 != c.root },
            parents: c.parentMap(), env: StyleEnvironment(theme: .classic, canvasStyle: c.style), types: s.nodeTypes)
        let clock = SuspendingClock()
        func time(_ boundaries: [GraphLayout.Boundary], routed: Bool) -> Double {
            var options = input.graph.options
            options.boundaries = boundaries
            return ms(
                median(
                    (0..<15).map { _ in
                        clock.measure {
                            _ = GraphLayout.layout(
                                nodes: input.graph.sizes, order: input.graph.order, edges: input.graph.edges,
                                links: routed ? input.links : [], options: options)
                        }
                    }))
        }
        let boundaries = input.graph.options.boundaries
        print(
            "40 boundaries, 1k containers: layout \(time(boundaries, routed: false)) ms, "
                + "\(time([], routed: false)) without them; routed \(time(boundaries, routed: true)), "
                + "\(time([], routed: true)) without them")
    }

    /// Placing 40 boundaries' titles clear of 1,200 lines: once for each scene (OPN-416), so part of a
    /// change, never of a pan. Unoptimised on Linux it takes 12 to 20 ms for C4 and about 25 for a network.
    @Test(arguments: [("c4Diagram", "relationship"), ("networkDiagram", "link")])
    func titlesOf1000TopicsUnder30ms(_ type: String, _ kind: String) {
        let s = RouteSceneTests.scene(RouteSamples.largeWithBoundaries(DiagramType(rawValue: type), kind: kind))
        #expect(s.boundaries.count == 40)
        let clock = SuspendingClock()
        let samples = (0..<15).map { _ in
            var scene = s
            scene.placeTitlesAgain()
            return clock.measure { _ = scene.boundaryTitles() }
        }
        let m = ms(median(samples))
        print("40 titles, 1k topics, \(type): median \(m) ms")
        let note = timed("40 titles, 1k topics, \(type)", m, under: 30)
        #expect(m < 30, "\(note)")
    }

    func reflowTechnical(
        _ what: String, _ c: Canvas, lines: Int = 1_200, under limit: Double = 50, test: String = #function
    ) {
        let controller = CanvasController(store: DocumentStore(model: DocumentModel(canvases: [c])))
        #expect(controller.scene.nodes.count == 1_001)
        // Every line but a topic's own loops, which these have none of, is routed.
        #expect(controller.scene.relationships.filter { $0.route != nil }.count == lines)
        #expect(controller.scene.relationships.allSatisfy { !$0.relationship.label.isEmpty })
        let target = c.nodes[c.root]!.children[3]
        let clock = SuspendingClock()
        var samples: [Duration] = []
        for i in 0..<20 {
            controller.select(target)
            samples.append(
                clock.measure { controller.perform("Typing") { $0.setText(target, "Renamed \(i)") } })
        }
        let m = ms(median(samples))
        print("1k \(what) reflow median \(m) ms")
        let note = timed("1k \(what) reflow median", m, under: limit, test: test)
        #expect(m < limit, "\(note)")
    }

    /// Where that time goes, for each, for the 200 entities with 1,200 relationships, and for 1,000
    /// entities with four columns (5,001 topics, which no bar covers: D890), and with the canvas's
    /// view drawing it. Printed only.
    @Test func technicalReflowIsBrokenDown() {
        for (what, c) in [
            ("classes", Self.classes), ("entities", Self.entities()), ("states", Self.states),
            ("topics of entities with columns", Self.columned(lines: 240)),
            ("topics of entities with columns, 1,200 lines", Self.columned(lines: 1_200)),
            ("entities of 4 columns", Self.entities(columns: 4)),
        ] {
            let clock = SuspendingClock()
            func time(_ body: () -> Void) -> Double {
                body()
                return ms(median((0..<7).map { _ in clock.measure(body) }))
            }
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            let bare = CanvasController(store: DocumentStore(model: DocumentModel(canvases: [c])))
            let target = c.nodes[c.root]!.children[3]
            var i = 0
            func rename(_ controller: CanvasController) {
                i += 1
                controller.perform("Typing") { $0.setText(target, "Renamed \(i)") }
            }
            bare.select(target)
            h.controller.select(target)
            let reflow = time { rename(bare) }
            let drawn = time { rename(h.controller) }
            let builder = SceneBuilder(measurer: NodeMeasurer())
            let env = StyleEnvironment(theme: .classic, canvasStyle: c.style)
            let scene = time { _ = builder.build(c, env: env) }
            // What is laid out, and its lines, as the scene hands them over.
            let (g, _) = RouteStarterTests.graph(DocumentModel(canvases: [c]))
            let links = g.edges.enumerated().map { RankRouter.Link(id: "\($0)", from: $1.0, to: $1.1) }
            let layout = time {
                _ = GraphLayout.layout(nodes: g.sizes, order: g.order, edges: g.edges, options: g.options)
            }
            let routed = time {
                _ = GraphLayout.layout(
                    nodes: g.sizes, order: g.order, edges: g.edges, links: links, options: g.options)
            }
            print(
                "breakdown, 1k \(what): with its view \(drawn) ms; reflow \(reflow); of it the scene \(scene); of "
                    + "that the layout \(layout) and routing \(routed - layout)")
        }
    }

    /// Pure layout cost for 1,000 and 5,000 nodes (reported, and bounded).
    @Test func pureLayoutScales() {
        for (mains, subs, leaves) in [(10, 10, 9), (20, 25, 9)] {
            var nodes: [NodeID: LayoutNode] = [:]
            var rootKids: [NodeID] = []
            var n = 2
            for _ in 0..<mains {
                let m = NodeID("n\(n)"); n += 1
                var sk: [NodeID] = []
                for _ in 0..<subs {
                    let s = NodeID("n\(n)"); n += 1
                    var lk: [NodeID] = []
                    for _ in 0..<leaves {
                        let l = NodeID("n\(n)"); n += 1
                        nodes[l] = LayoutNode(size: CGSize(width: 90, height: 32), children: [])
                        lk.append(l)
                    }
                    nodes[s] = LayoutNode(size: CGSize(width: 120, height: 32), children: lk)
                    sk.append(s)
                }
                nodes[m] = LayoutNode(size: CGSize(width: 140, height: 38), children: sk)
                rootKids.append(m)
            }
            nodes["n1"] = LayoutNode(size: CGSize(width: 160, height: 52), children: rootKids)
            let d = SuspendingClock().measure {
                _ = TreeLayout.layout(root: "n1", nodes: nodes, structure: .mindmapBalanced)
            }
            print("pure layout \(nodes.count) nodes: \(ms(d)) ms")
            let note = timed("pure layout of \(nodes.count) nodes", ms(d), under: 50)
            #expect(ms(d) < 50, "\(note)")
        }
    }

    /// Renders the P0 sample map (for visual review; written to the scratch folder).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_SNAPSHOT_DIR"] != nil))
    func snapshotSampleMap() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NEXUS_SNAPSHOT_DIR"]!)
        var c = Canvas(id: "c1", title: "Launch plan", rootText: "Launch plan")
        var undo = UndoStack()
        c.edit("Sample", undo: &undo) { e in
            let tree: [(String, [String])] = [
                ("Positioning", ["Developers", "Teams"]), ("Pricing", ["Free tier", "Pro", "Annual discount"]),
                ("Channels", ["Product Hunt", "Newsletter"]), ("Timeline", ["Beta · Nov", "GA · Jan"]),
                ("Risks", ["Competitor response"]),
            ]
            for (m, subs) in tree {
                let id = try! e.addChild(of: e.canvas.root, text: m)
                for s in subs { try! e.addChild(of: id, text: s) }
            }
        }
        let h = CanvasHarness(model: DocumentModel(canvases: [c]))
        h.host.canvasView.centerScene()
        h.controller.select(h.canvas.nodes[h.canvas.root]!.children[1])
        h.snapshot(to: dir.appendingPathComponent("sample-select.png"))
        h.press("tab")
        h.type("Enterprise")
        h.snapshot(to: dir.appendingPathComponent("sample-edit.png"))
        h.press("return")
        h.controller.select(h.canvas.nodes[h.canvas.root]!.children[4])
        h.press("cmd+/")
        h.press("ctrl+1")
        h.press("cmd+home")
        h.press("opt+cmd+2")
        h.snapshot(to: dir.appendingPathComponent("sample-logic.png"))
        h.controller.cheatSheetVisible = true
        h.snapshot(to: dir.appendingPathComponent("cheat-sheet.png"))
    }
}

/// M10: README §12 rows not covered above.
@MainActor
@Suite(.serialized) struct ScalePerformanceTests {
    /// 5,000 topics: each pan or zoom step's main-thread work (camera, culling, text
    /// scale, layer commit) fits a 120 Hz frame (8.3 ms).
    @Test func panAndZoom5000NodesAt120fps() {
        let h = CanvasHarness(model: bigDocument(mains: 20, subs: 25, leaves: 9))  // 5,021 topics
        #expect(h.controller.scene.nodes.count == 5_021)
        let v = h.host.canvasView
        v.reduceMotionOverride = true
        h.window.orderFrontRegardless()
        CATransaction.flush()
        let clock = SuspendingClock()
        var pan: [Duration] = []
        var zoom: [Duration] = []
        for i in 0..<60 {
            var c = v.camera
            c.offset.x += i % 2 == 0 ? 14 : -9
            c.offset.y += 6
            pan.append(
                clock.measure {
                    v.setCamera(c, animated: false)
                    CATransaction.flush()
                })
        }
        for i in 0..<40 {
            zoom.append(
                clock.measure {
                    v.zoom(by: i < 20 ? 0.94 : 1.06)
                    CATransaction.flush()
                })
        }
        h.window.orderOut(nil)
        print(
            "5k pan median \(ms(median(pan))) ms, max \(ms(pan.max()!)) ms; zoom median \(ms(median(zoom))) ms, max \(ms(zoom.max()!)) ms"
        )
        let panned = timed("5k pan median", ms(median(pan)), under: 8.3)
        #expect(ms(median(pan)) < 8.3, "\(panned)")
        let zoomed = timed("5k zoom median", ms(median(zoom)), under: 8.3)
        #expect(ms(median(zoom)) < 8.3, "\(zoomed)")
    }

    /// Opening a 1,000-topic document: read the package from disk, validate, lay out and
    /// build the window's canvas, under 1 s.
    @Test func open1000NodeDocumentUnder1s() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "open-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "Benchmark 1k.nexus")
        try NexusPackage.write(bigDocument(mains: 10, subs: 10, leaves: 9), to: url)
        let d = SuspendingClock().measure {
            let doc = try! NexusPackage.read(from: url)
            let h = CanvasHarness(model: doc)
            h.host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            #expect(h.controller.scene.nodes.count == 1_011)
        }
        print("open 1k \(ms(d)) ms")
        let note = timed("open 1k", ms(d), under: 1_000)
        #expect(ms(d) < 1_000, "\(note)")
    }
}

/// Writes the benchmark maps to `Benchmarks/` (README §12):
/// `NEXUS_WRITE_BENCHMARKS=1 swift test --filter writeBenchmarkMaps`.
@MainActor
@Suite struct BenchmarkFiles {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_WRITE_BENCHMARKS"] != nil))
    func writeBenchmarkMaps() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Benchmarks")
        for (name, doc) in [
            ("Benchmark 1k.nexus", bigDocument(mains: 10, subs: 10, leaves: 9)),
            ("Benchmark 5k.nexus", bigDocument(mains: 20, subs: 25, leaves: 9)),
        ] {
            let url = dir.appending(path: name)
            try? FileManager.default.removeItem(at: url)
            try NexusPackage.write(doc, to: url)
            #expect(try NexusPackage.read(from: url).topicCount == doc.topicCount)
        }
    }
}
