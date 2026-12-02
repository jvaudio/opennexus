import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// OPN-136 stage C, batch 3: the sequence runs from its package (`Types/sequence`). Its
/// participants, classes and the four icons it draws as participants are its own kinds, each
/// carrying the participant layer the lifeline look gave it; its messages are relationships
/// laid out by the lifeline engine, so it has no edge kind; its inference is still the
/// `participants` provider.
@MainActor
@Suite struct ArchitectureSequencePackageTests {
    static let types = KitLookupTests.repo.appending(path: "Sources/NexusCore/Types")

    /// The sequence's kinds as `DiagramCatalog.sequencePalette` listed them before its package:
    /// its participant and class, then the client, user, service and database icons.
    static let sequenceBefore: [NodeTypeInfo] = [
        NodeTypeInfo(
            id: .participant, name: "Participant", caption: "PARTICIPANT", slug: "participant", shape: "rounded",
            look: .participant, icon: nil, category: "Sequence"),
        NodeTypeInfo(
            id: .umlClass, name: "Class", caption: "CLASS", slug: "class", shape: "rectangle", look: .participant,
            icon: nil, category: "Sequence"),
        NodeTypeInfo(
            id: "client", name: "Client", caption: "CLIENT", slug: "client", shape: "rounded", look: .icon,
            icon: "client", category: "Clients", edgeProtocol: "HTTPS"),
        NodeTypeInfo(
            id: "actor", name: "User", caption: "USER", slug: "actor", shape: "rounded", look: .icon, icon: "actor",
            category: "Clients", edgeProtocol: "HTTPS"),
        NodeTypeInfo(
            id: "service", name: "Service", caption: "SERVICE", slug: "service", shape: "rounded", look: .icon,
            icon: "service", category: "Compute", edgeProtocol: "gRPC"),
        NodeTypeInfo(
            id: "db", name: "Database", caption: "DATABASE", slug: "db", shape: "rounded", look: .icon, icon: "db",
            category: "Data", edgeProtocol: "SQL · 5432"),
    ]

    /// Each kind is the old palette entry and carries the layer a lifeline diagram drew it with
    /// (`KitLookupTests.layerBefore`: an icon on a sequence draws as a participant); the icons
    /// keep their icon look, so the sequence drawing still puts the icon on them.
    @Test func sequenceKindsAreThePaletteAndDrawAsBefore() throws {
        let kinds = DiagramCatalog.nodeTypes(for: .sequence)
        #expect(kinds.count == Self.sequenceBefore.count)
        for (info, row) in zip(kinds, Self.sequenceBefore) {
            var named = info
            named.style = nil
            #expect(named == row, "\(row.id.rawValue)")
            #expect(info.style != nil, "\(row.id.rawValue) carries its style")
            #expect(
                SceneBuilder.typeLayer(info, diagram: .sequence) == KitLookupTests.layerBefore(row, .sequence),
                "\(row.id.rawValue)")
        }
        let theme = Theme.classic
        for info in kinds {
            let decor = SceneBuilder.techDecor(
                "n1", info: info, canvas: TechSamples.sequence(), numbers: [:], threats: [:],
                env: StyleEnvironment(theme: theme, canvasStyle: CanvasStyle()))
            #expect(decor.icon == info.icon, "\(info.id.rawValue)")
        }
    }

    /// The sequence has no edge kind: laid out as lifelines it draws no tree edges, and its
    /// messages are relationships. The loader and the schema let a lifeline layout leave edge
    /// kinds out, and only that: as a graph it is refused for want of one.
    @Test func lifelinesNeedNoEdgeKind() throws {
        let d = DiagramDescriptor[.sequence]
        #expect(d.kit?.edgeKinds.isEmpty == true && d.drawsLifelines)
        #expect(d.kit?.drawing.map(DiagramKit.flowDrawingIDs.contains) == false)
        let edge = "a technical type needs an edge kind for its flows"
        #expect(try Self.problems("sequence") { _ in } == [], "the sequence as shipped")
        #expect(try Self.problems("sequence") { $0.removeValue(forKey: "drawing") } == [])
        let graph = try Self.problems("sequence") { $0["layout"] = ["structure": "graph.right"] }
        #expect(graph == [edge])
        let schema = try KitLookupTests.schema()
        let rule = schema["allOf"]?.arrayValue?.first { $0["then"]?["required"] == JSONValue.array(["edgeKinds"]) }
        let pattern = rule?["if"]?["properties"]?["layout"]?["properties"]?["structure"]?["not"]?["pattern"]
        #expect(pattern?.stringValue == "^\(DiagramDescriptor.lifelineFamily)\\.", "the schema's rule says the same")

        // Messages still draw as the lifeline engine lays them out; no tree edge is a flow.
        let c = TechSamples.sequence()
        let scene = SceneBuilder(measurer: NodeMeasurer()).build(
            c, env: StyleEnvironment(theme: .classic, canvasStyle: c.style))
        #expect(!scene.relationships.contains { $0.isVirtual })
    }

    /// Every inference provider returns only kinds it lists, run over every sample and every
    /// starter, typed and untyped, read as each type that names it.
    @Test func inferenceProvidersReturnOnlyTheirKinds() {
        let corpus = KitLookupTests.samples + StarterLibrary.all.flatMap { $0.document().canvases.values }
        for provider in DiagramKit.inferenceProviders {
            let users = DiagramDescriptor.all.filter { $0.inferenceProvider?.id == provider.id }
            #expect(!users.isEmpty, "\(provider.id)")
            var returned: Set<NodeType> = []
            for sample in corpus {
                var c = sample
                for id in c.nodes.keys { c.nodes[id]?.nodeType = nil }
                let parents = c.parentMap()
                for d in users {
                    c.type = d.type
                    for (id, node) in c.nodes {
                        if let k = provider.kind(id, node, c, parents) { returned.insert(k) }
                    }
                }
            }
            #expect(returned.isSubset(of: provider.kinds), "\(provider.id): \(returned)")
            for d in users {
                #expect(Set(provider.kinds).isSubset(of: d.nodeTypes.map(\.id)), "\(d.type.rawValue)")
            }
        }
        #expect(Set(DiagramKit.inferenceProviders.map(\.id)) == ["flow", "participants"])
    }

    /// A package's manifest with `change` made, without its guide and starters (files the test
    /// doesn't pass): what `DiagramKit` refuses it for.
    static func problems(_ id: String, _ change: (inout [String: JSONValue]) -> Void) throws -> [String] {
        let data = try Data(contentsOf: types.appending(path: "\(id)/type.json"))
        var m = try JSONDecoder().decode(JSONValue.self, from: data).objectValue ?? [:]
        m.removeValue(forKey: "guide")
        m.removeValue(forKey: "starters")
        change(&m)
        do {
            _ = try DiagramKit.decode(manifest: JSONEncoder().encode(JSONValue.object(m)), files: [:], source: id)
            return []
        } catch let e as DiagramKitError {
            return e.problems
        }
    }
}
