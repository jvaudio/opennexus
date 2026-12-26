import CoreGraphics
import Foundation
import Testing

@testable import NexusCore
@testable import NexusLayout

/// OPN-481, OPN-489: no layout uses stack in step with a tree's depth or a chain's length.
///
/// An iPad gives its main thread 1 MB of stack and every other thread 512 KB; the Mac's main thread
/// has 8. Here each layout runs on a thread with 512 KB, in the debug build the tests are, whose
/// frames are the largest. A stack that runs out ends the process, and nothing in it can catch that:
/// so each has a process of its own (an exit test), and one that crashes fails its test, not the run.
/// The scene is bound to the main actor and can't run on such a thread: `DeepSceneTests`.
@Suite struct DeepLayoutTests {
    static let smallStack = 512 << 10

    /// Every structure `TreeLayout` has.
    static let structures: [String] = [
        LayoutStructure.mindmapBalanced, .mindmapRight, .mindmapLeft, .logicRight, .logicLeft, .braceRight,
        .braceLeft, .orgDown, .treeDown, .treeIndented, .timelineHorizontal, .timelineVertical,
        .timelineAlternating, .timelineWrapped, .fishboneLeft, .fishboneRight, .matrix, .treeTable,
    ].map(\.rawValue)

    private final class Box<T: Sendable>: @unchecked Sendable { var value: T? }

    /// What `body` gives on a thread with 512 KB of stack.
    static func onASmallStack<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T {
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.value = body()
            done.signal()
        }
        thread.stackSize = smallStack
        thread.start()
        done.wait()
        return box.value!
    }

    /// One topic on each of `levels` levels, each 80 by 32, but for a leaf beside every eighth.
    static func deepTree(_ levels: Int) -> [NodeID: LayoutNode] {
        let size = CGSize(width: 80, height: 32)
        var nodes: [NodeID: LayoutNode] = [:]
        for i in 0..<levels {
            var children = i + 1 < levels ? [NodeID("n\(i + 1)")] : []
            if i % 8 == 7, i + 1 < levels {
                children.append(NodeID("leaf\(i + 1)"))
                nodes[NodeID("leaf\(i + 1)")] = LayoutNode(size: size, children: [])
            }
            nodes[NodeID("n\(i)")] = LayoutNode(size: size, children: children)
        }
        return nodes
    }

    /// Lays out a tree `levels` deep on the small stack, and checks that every topic has its place.
    static func layOut(_ structure: String, levels: Int) {
        let nodes = deepTree(levels)
        let r = onASmallStack {
            TreeLayout.layout(root: "n0", nodes: nodes, structure: LayoutStructure(rawValue: structure))
        }
        #expect(r.frames.count == nodes.count, "\(structure): every topic is placed")
        #expect(
            (0..<levels).allSatisfy { r.frames[NodeID("n\($0)")]?.depth == $0 }, "\(structure): on its own level")
        let places = Set(r.frames.values.map { "\($0.center.x) \($0.center.y)" })
        #expect(places.count == nodes.count, "\(structure): no two in one place")
    }

    /// The deepest tree a document may have.
    @Test(arguments: structures) func theDeepestTreeIsLaidOut(_ structure: String) async {
        #if compiler(>=6.3)
        await #expect(processExitsWith: .success) { [structure] in
            DeepLayoutTests.layOut(structure, levels: Canvas.maxDepth)
        }
        #else
        Self.layOut(structure, levels: Canvas.maxDepth)
        #endif
    }

    /// Four times as deep, on the same stack: it isn't room to spare that lets the other pass.
    @Test(arguments: structures) func aDeeperTreeTakesNoMoreStack(_ structure: String) async {
        #if compiler(>=6.3)
        await #expect(processExitsWith: .success) { [structure] in
            DeepLayoutTests.layOut(structure, levels: 4 * Canvas.maxDepth)
        }
        #else
        Self.layOut(structure, levels: 4 * Canvas.maxDepth)
        #endif
    }

    /// A branch with a structure of its own, at every level down: the engine places each, and hands
    /// those that lay themselves out to `StructureLayouts`.
    static func layOutMixed() {
        let mix: [LayoutStructure] = [.logicRight, .orgDown, .braceRight, .logicLeft]
        var nodes = deepTree(Canvas.maxDepth)
        for i in 1..<(Canvas.maxDepth / 2) { nodes[NodeID("n\(i)")]?.structure = mix[i % mix.count] }
        nodes[NodeID("n\(Canvas.maxDepth / 2)")]?.structure = .fishboneRight
        let tree = nodes
        let r = onASmallStack { TreeLayout.layout(root: "n0", nodes: tree, structure: .mindmapBalanced) }
        #expect(r.frames.count == tree.count)
        #expect(r.families["n1"] == "org" && r.families["n128"] == "fishbone")
    }

    @Test func aDeepTreeOfMixedStructuresIsLaidOut() async {
        #if compiler(>=6.3)
        await #expect(processExitsWith: .success) { DeepLayoutTests.layOutMixed() }
        #else
        Self.layOutMixed()
        #endif
    }

    /// A tree of one topic to a level runs straight, so where each goes is known.
    static func layOutStraight() {
        let size = CGSize(width: 80, height: 32)
        var nodes: [NodeID: LayoutNode] = [:]
        for i in 0..<Canvas.maxDepth {
            nodes[NodeID("n\(i)")] = LayoutNode(
                size: size, children: i + 1 < Canvas.maxDepth ? [NodeID("n\(i + 1)")] : [])
        }
        let chain = nodes
        let r = onASmallStack { TreeLayout.layout(root: "n0", nodes: chain, structure: .logicRight) }
        let s = LayoutSpacing.standard
        for i in 0..<Canvas.maxDepth {
            let x = i == 0 ? 0 : 80 + s.rootLevelGap + CGFloat(i - 1) * (80 + s.levelGap)
            #expect(r.frames[NodeID("n\(i)")]?.center == CGPoint(x: x, y: 0))
        }
    }

    @Test func aDeepLogicChartIsWhereItAlwaysWas() async {
        #if compiler(>=6.3)
        await #expect(processExitsWith: .success) { DeepLayoutTests.layOutStraight() }
        #else
        Self.layOutStraight()
        #endif
    }

    /// A flowchart's chain, laid out by ranks and its lines routed.
    static func layOutChain(_ steps: Int) {
        let ids = (0..<steps).map { NodeID("n\($0)") }
        let r = onASmallStack {
            var o = GraphLayout.Options()
            o.direction = .down
            return GraphLayout.layout(
                nodes: Dictionary(uniqueKeysWithValues: ids.map { ($0, CGSize(width: 120, height: 40)) }), order: ids,
                edges: Array(zip(ids, ids.dropFirst())),
                links: zip(ids, ids.dropFirst()).map { RankRouter.Link(id: "\($0)>\($1)", from: $0, to: $1) },
                options: o)
        }
        #expect(r.frames.count == steps && r.routes.count == steps - 1)
        #expect(ids.indices.allSatisfy { r.frames[ids[$0]]?.depth == $0 }, "a rank for each step")
        #expect(r.frames.values.allSatisfy { $0.center.x == r.frames[ids[0]]!.center.x }, "in one line")
        #expect(r.routes.values.allSatisfy { $0.points.count == 2 }, "joined straight down")
    }

    /// The scene once crashed on a chain (OPN-489) because the search for cycles went down it by
    /// calling itself; it has kept a list since OPN-147, and this holds it there.
    @Test(arguments: [5_000, 20_000]) func aLongChainIsLaidOutAndRouted(_ steps: Int) async {
        #if compiler(>=6.3)
        await #expect(processExitsWith: .success) { [steps] in DeepLayoutTests.layOutChain(steps) }
        #else
        Self.layOutChain(steps)
        #endif
    }
}
