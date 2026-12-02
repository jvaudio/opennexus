import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// OPN-136 stage C, batch 2: the flowchart runs from its package (`Types/flowchart`). Its
/// kinds carry the style layers their looks drew with, its flows are still its drawing's code
/// (decision branches leave sideways, labelled at their start), and its inference is still the
/// `flow` provider, now checked to return only the package's kinds.
@MainActor
@Suite struct FlowPackageTests {
    static let types = KitLookupTests.repo.appending(path: "Sources/NexusCore/Types")

    /// The flowchart's kinds as `DiagramCatalog.flowTypes` listed them before the package.
    static let kindsBefore: [NodeTypeInfo] = [
        NodeTypeInfo(
            id: .start, name: "Start", caption: "START", slug: "start", shape: "stadium", look: .terminal, icon: nil,
            category: "Flow"),
        NodeTypeInfo(
            id: .process, name: "Process", caption: "PROCESS", slug: "step", shape: "rounded", look: .step,
            icon: nil, category: "Flow"),
        NodeTypeInfo(
            id: .decision, name: "Decision", caption: "DECISION", slug: "decision", shape: "diamond",
            look: .decision, icon: nil, category: "Flow"),
        NodeTypeInfo(
            id: .io, name: "Input / output", caption: "I/O", slug: "io", shape: "parallelogram", look: .io,
            icon: nil, category: "Flow"),
        NodeTypeInfo(
            id: .document, name: "Document", caption: "DOCUMENT", slug: "document", shape: "document", look: .io,
            icon: nil, category: "Flow"),
        NodeTypeInfo(
            id: .end, name: "End", caption: "END", slug: "end", shape: "stadium", look: .terminal, icon: nil,
            category: "Flow"),
    ]

    /// Each kind is the old row, and adds the layer its look added: the old look switch
    /// (`KitLookupTests.layerBefore`, written out field by field) over the same base.
    @Test func flowchartKindsAreTheRowsAndDrawAsBefore() throws {
        let kinds = DiagramCatalog.nodeTypes(for: .flowchart)
        #expect(kinds.count == Self.kindsBefore.count)
        for (info, row) in zip(kinds, Self.kindsBefore) {
            var named = info
            named.style = nil
            #expect(named == row, "\(row.id.rawValue)")
            #expect(info.style != nil, "\(row.id.rawValue) carries its style")
            #expect(
                SceneBuilder.typeLayer(info, diagram: .flowchart) == KitLookupTests.layerBefore(info, .flowchart),
                "\(row.id.rawValue)")
        }
        // A flow kind on a canvas whose type doesn't offer it still draws as the flowchart's.
        let start = try #require(DiagramCatalog.info(.start, in: .dfd))
        #expect(SceneBuilder.typeLayer(start, diagram: .dfd) == KitLookupTests.layerBefore(start, .dfd))
    }

    /// A technical type without an edge kind is refused unless the drawing it names draws its
    /// flows; the loader, the scene's drawings and the schema name the same drawings.
    @Test func onlyAFlowDrawingStandsInForAnEdgeKind() throws {
        let flowing = SceneBuilder.drawings.filter { $0.value.flow != nil }.keys
        #expect(Set(flowing) == Set(DiagramKit.flowDrawingIDs))
        #expect(Set(DiagramKit.flowDrawingIDs).isSubset(of: DiagramKit.drawingIDs))
        let schema = try KitLookupTests.schema()
        let rule = schema["allOf"]?.arrayValue?.first { $0["then"]?["required"] == JSONValue.array(["edgeKinds"]) }
        let named = rule?["if"]?["properties"]?["drawing"]?["not"]?["enum"]?.arrayValue?.compactMap(\.stringValue)
        #expect(named == DiagramKit.flowDrawingIDs, "the schema's rule names the same drawings")

        let edge = "a technical type needs an edge kind for its flows"
        #expect(try Self.problems { _ in } == [], "the flowchart as shipped")
        #expect(try Self.problems { $0.removeValue(forKey: "drawing") } == [edge])
        #expect(try Self.problems { $0["drawing"] = "dataFlow" } == [edge], "the DFD's drawing draws no flows")
        #expect(try Self.problems { $0["drawing"] = "swimlane" } == [], "another flow drawing will do")
    }

    /// The flowchart's flows are its drawing's: a decision's branches leave sideways labelled
    /// at their start, every other flow runs down then across; no edge kind overrides them.
    @Test func flowchartFlowsAreItsDrawings() throws {
        #expect(DiagramDescriptor[.flowchart].kit?.edgeKinds.isEmpty == true)
        let c = TechSamples.flowchart()
        let env = StyleEnvironment(theme: .classic, canvasStyle: c.style)
        let scene = SceneBuilder(measurer: NodeMeasurer()).build(c, env: env)
        let id = { (text: String) in c.nodes.first { $0.value.text == text }?.key }
        let flow = { (text: String) in
            scene.relationships.first { $0.isVirtual && $0.relationship.id == FlowGraph.treeFlowID(id(text)!) }
        }
        for branch in ["Create reset token", "Show neutral message"] {
            let r = try #require(flow(branch)).relationship
            #expect(r.line == "flow-hv" && r.labelPosition == "start", "\(branch)")
        }
        let step = try #require(flow("Account exists?")).relationship
        #expect(step.line == "flow-vh" && step.labelPosition != "start")
        #expect(step.dash == "solid" && step.width == 1.5 && step.ends == ["none", "filled-arrow"])
        #expect(DiagramDescriptor[.flowchart].relationships.routedLine == "flow-vh")
    }

    /// An inference provider's kinds must be the package's: the flowchart without its End kind
    /// is refused, naming the kind `flow` would infer.
    @Test func inferenceProvidersReturnOnlyThePackagesKinds() throws {
        #expect(DiagramInferenceProvider.flow.kinds == [.start, .decision, .end, .process])
        #expect(DiagramInferenceProvider.participants.kinds == [.participant])
        let withoutEnd = try Self.problems { m in
            m["nodeKinds"] = .array((m["nodeKinds"]?.arrayValue ?? []).filter { $0["id"]?.stringValue != "end" })
        }
        #expect(withoutEnd == ["inference provider “flow” returns “end”, which isn’t one of the type’s kinds"])
    }

    /// The flowchart's manifest with `change` made, without its guide and starters (files the
    /// test doesn't pass): what `DiagramKit` refuses it for.
    static func problems(_ change: (inout [String: JSONValue]) -> Void) throws -> [String] {
        let data = try Data(contentsOf: types.appending(path: "flowchart/type.json"))
        var m = try JSONDecoder().decode(JSONValue.self, from: data).objectValue ?? [:]
        m.removeValue(forKey: "guide")
        m.removeValue(forKey: "starters")
        change(&m)
        do {
            _ = try DiagramKit.decode(manifest: JSONEncoder().encode(JSONValue.object(m)), files: [:], source: "flow")
            return []
        } catch let e as DiagramKitError {
            return e.problems
        }
    }
}
