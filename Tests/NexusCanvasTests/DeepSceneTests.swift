import CoreGraphics
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene
@testable import NexusTheme

/// OPN-481, OPN-489: building and drawing a scene doesn't use stack in step with a tree's depth or a
/// chain's length. `SceneBuilder` is bound to the main actor, so it can't run on a thread with a small
/// stack as the layouts do in `DeepLayoutTests`: `StackGauge` measures the main thread's instead.
@MainActor
@Suite(.serialized) struct DeepSceneTests {
    /// Half an iPad's main thread, which has 1 MB: the rest is the system's, above the map.
    static let budget = 512 << 10
    /// What two measures of the same thing may differ by.
    static let noise = 64 << 10

    /// A chain of `steps` topics as an import keeps it (D912): a tree goes no deeper than a document
    /// may, and the next step starts another, joined by a relationship.
    static func chain(
        _ steps: Int, _ type: DiagramType = .mindmap, _ structure: LayoutStructure = .mindmapBalanced
    ) -> Canvas {
        var nodes: [NodeID: Node] = [:]
        var c = Canvas(id: "c1", title: "Chain", type: type)
        for i in 0..<steps {
            let starts = i % Canvas.maxDepth == 0
            var n = Node(text: "Step \(i)", kind: i == 0 ? .root : starts ? .floating : .topic)
            if i + 1 < steps, (i + 1) % Canvas.maxDepth != 0 { n.children = [NodeID("n\(i + 2)")] }
            if starts, i > 0 {
                c.floating.append(NodeID("n\(i + 1)"))
                c.relationships.append(
                    Relationship(id: "r\(i)", from: .topic(NodeID("n\(i)")), to: .topic(NodeID("n\(i + 1)"))))
            }
            nodes[NodeID("n\(i + 1)")] = n
        }
        c.layout.structure = structure
        c.nodes = nodes
        c.nextSequence = steps + 1
        return c
    }

    /// The stack used in building `c`'s scene, which has every topic in it.
    static func used(_ c: Canvas) -> Int {
        var count = 0
        let used = StackGauge.used {
            let s = SceneBuilder(measurer: NodeMeasurer())
                .build(c, env: StyleEnvironment(theme: .classic, canvasStyle: c.style))
            count = s.nodes.count
            _ = s.bounds
        }
        #expect(count == c.nodes.count, "every topic is in the scene")
        return used
    }

    static func kb(_ bytes: Int) -> String { "\(bytes >> 10) KB" }

    /// The gauge sees a function that calls itself.
    @Test func theGaugeMeasures() {
        func down(_ n: Int) -> Int {
            guard n > 0 else { return 0 }
            return withUnsafeTemporaryAllocation(of: Int.self, capacity: 100) { b in
                b.initialize(repeating: n)
                return 1 + down(n - 1) + b[7] - n
            }
        }
        let shallow = StackGauge.used { #expect(down(1) == 1) }
        let deep = StackGauge.used { #expect(down(1_000) == 1_000) }
        #expect(deep > shallow + 700_000, "a thousand calls with 800 bytes each: \(deep) after \(shallow)")
    }

    /// The deepest tree a document may have, in every structure.
    @Test(arguments: DeepSceneTests.structures) func theDeepestTreesSceneIsBuilt(_ structure: LayoutStructure) {
        let shallow = Self.used(Self.chain(8, .mindmap, structure))
        let deep = Self.used(Self.chain(Canvas.maxDepth, .mindmap, structure))
        print("STACK \(structure.rawValue): 8 levels \(Self.kb(shallow)), \(Canvas.maxDepth) levels \(Self.kb(deep))")
        #expect(deep < Self.budget, "\(Self.kb(deep)) of stack")
        #expect(deep < shallow + Self.noise, "\(Self.kb(deep)), and \(Self.kb(shallow)) for 8 levels")
    }

    nonisolated static let structures: [LayoutStructure] = [
        .mindmapBalanced, .mindmapRight, .mindmapLeft, .logicRight, .logicLeft, .braceRight, .braceLeft, .orgDown,
        .treeDown, .treeIndented, .timelineHorizontal, .timelineVertical, .timelineAlternating, .timelineWrapped,
        .fishboneLeft, .fishboneRight, .matrix, .treeTable,
    ]

    /// A flowchart's chain, 5,000 steps and the 20,000 the scene once crashed at with 8 MB (OPN-489).
    /// In a process of its own: it would hold this one's main actor for half a minute, and other
    /// tests wait on that.
    static func buildChain(_ steps: Int) {
        let short = used(chain(8, .flowchart, .flowDown))
        let clock = SuspendingClock()
        let start = clock.now
        let long = used(chain(steps, .flowchart, .flowDown))
        print("STACK flowchart: 8 steps \(kb(short)), \(steps) steps \(kb(long)) in \(clock.now - start)")
        #expect(long < budget, "\(kb(long)) of stack")
        #expect(long < short + noise, "\(kb(long)), and \(kb(short)) for 8 steps")
    }

    @Test func aLongChainsSceneIsBuilt() async {
        let ended = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) {
            await DeepSceneTests.buildChain(5_000)
            await DeepSceneTests.buildChain(20_000)
        }
        let said = String(decoding: ended?.standardOutputContent ?? [], as: UTF8.self)
        for line in said.split(separator: "\n") where line.hasPrefix("STACK") { print(line) }
    }

    /// The whole of what shows a map: the window's canvas drawn, both outlines' rows, and an exported SVG.
    @Test func theDeepestMapIsShownAndExported() {
        func show(_ levels: Int) -> Int {
            let model = DocumentModel(canvases: [Self.chain(levels)])
            return StackGauge.used {
                let h = CanvasHarness(model: model)
                #expect(h.controller.scene.nodes.count == levels)
                h.host.canvasView.display()
                #expect(h.controller.outlineOrder == (1...levels).map { NodeID("n\($0)") })
                #expect(OutlineTab(controller: h.controller).rows(h.canvas).map(\.1) == Array(0..<levels))
                #expect(SVGExporter.export(model, canvas: "c1", ImageExporter.Options()).contains("Step \(levels - 1)"))
            }
        }
        let shallow = show(8)
        let deep = show(Canvas.maxDepth)
        print("STACK window and SVG: 8 levels \(Self.kb(shallow)), \(Canvas.maxDepth) levels \(Self.kb(deep))")
        #expect(deep < shallow + Self.noise, "\(Self.kb(deep)), and \(Self.kb(shallow)) for 8 levels")
    }
}
