import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// OPN-136 stage C, batch 3: the architecture diagram and the sequence run from their packages
/// (`Types/architecture`, `Types/sequence`). Architecture's kinds are the 32 icons, with their
/// styles, protocols and words, and the one icon set every other reader takes them from; its
/// flows are still its drawing's code. The sequence's participants, classes and the four icons
/// it draws as participants are its own kinds, each carrying the participant layer the
/// lifeline look gave it; its messages are relationships laid out by the lifeline engine, so it
/// has no edge kind; its inference is still the `participants` provider.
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
        #expect(
            Set(DiagramKit.inferenceProviders.map(\.id)) == ["flow", "participants", "classes", "entities", "systems"])
    }

    // MARK: Architecture and the icon set

    /// The icon ids, in their order: what every reader of the icon set must offer.
    static let iconIDs: [NodeType] = [
        "client", "mobile", "actor", "service", "gateway", "lb", "fn", "container", "cluster", "host", "db", "cache",
        "queue", "stream", "storage", "doc", "cloud", "region", "saas", "router", "switch", "firewall", "auth",
        "secret", "threat", "mitigation", "asset", "monitor", "process", "entity", "store", "decision",
    ]

    /// The 32 icons as `DiagramCatalog.icons` built them before the architecture package: its
    /// rows, captions and protocols, copied.
    static let iconsBefore: [NodeTypeInfo] = {
        let rows: [(String, String, String, String)] = [
            ("client", "Client", "client", "Clients"), ("mobile", "Mobile", "mobile", "Clients"),
            ("actor", "User", "actor", "Clients"), ("service", "Service", "service", "Compute"),
            ("gateway", "API Gateway", "gateway", "Compute"), ("lb", "Load Balancer", "lb", "Network"),
            ("fn", "Function", "fn", "Compute"), ("container", "Container", "container", "Compute"),
            ("cluster", "Cluster", "cluster", "Compute"), ("host", "Server", "host", "Compute"),
            ("db", "Database", "db", "Data"), ("cache", "Cache", "cache", "Data"), ("queue", "Queue", "queue", "Data"),
            ("stream", "Event Stream", "stream", "Data"), ("storage", "Object Storage", "storage", "Data"),
            ("doc", "Document", "doc", "Data"), ("cloud", "Cloud", "cloud", "Network"),
            ("region", "Region", "region", "Network"), ("saas", "External SaaS", "saas", "Network"),
            ("router", "Router", "router", "Network"), ("switch", "Switch", "switch", "Network"),
            ("firewall", "Firewall", "firewall", "Network"), ("auth", "Lock · Auth", "auth", "Security"),
            ("secret", "Secret", "secret", "Security"), ("threat", "Threat", "threat", "Security"),
            ("mitigation", "Mitigation", "mitigation", "Security"), ("asset", "Asset", "asset", "Security"),
            ("monitor", "Monitoring", "monitor", "Compute"), ("process", "Process", "process", "Diagram"),
            ("entity", "External Entity", "entity", "Diagram"), ("store", "Data Store", "store", "Diagram"),
            ("decision", "Decision", "decision", "Diagram"),
        ]
        let captions: [String: String] = [
            "gateway": "API GATEWAY", "saas": "EXT. SAAS", "db": "DATABASE", "fn": "FUNCTION", "lb": "LOAD BALANCER",
            "host": "SERVER", "actor": "USER", "doc": "DOCUMENT", "stream": "STREAM", "storage": "STORAGE",
            "monitor": "MONITORING", "auth": "AUTH", "entity": "EXTERNAL ENTITY", "store": "DATA STORE",
        ]
        return rows.map { id, name, icon, cat in
            NodeTypeInfo(
                id: NodeType(rawValue: id), name: name, caption: captions[id] ?? name.uppercased(), slug: id,
                shape: "rounded", look: .icon, icon: icon, category: cat,
                edgeProtocol: KitLookupTests.protocolBefore(NodeType(rawValue: id)))
        }
    }()

    /// Architecture's kinds are the old icons, each carrying the layer the icon look drew it with
    /// (dashed for a third-party service), and its protocol.
    @Test func architectureKindsAreTheIconsAndDrawAsBefore() throws {
        let kinds = DiagramCatalog.nodeTypes(for: .architecture)
        #expect(kinds.map(\.id) == Self.iconIDs)
        #expect(kinds.count == Self.iconsBefore.count)
        for (info, row) in zip(kinds, Self.iconsBefore) {
            var named = info
            named.style = nil
            #expect(named == row, "\(row.id.rawValue)")
            #expect(info.style != nil, "\(row.id.rawValue) carries its style")
            #expect(
                SceneBuilder.typeLayer(info, diagram: .architecture) == KitLookupTests.layerBefore(row, .architecture),
                "\(row.id.rawValue)")
            #expect(DiagramCatalog.defaultProtocol(for: row.id, in: .architecture) == row.edgeProtocol)
        }
    }

    /// Icon styles differ by type: on a lifeline diagram an icon draws as a participant, on any
    /// other as an icon. Every kind any type offers, on every type, draws with the layer the old
    /// look switch gave it, as the scene finds it (`DiagramCatalog.info`): the sequence's own
    /// icons and an icon the sequence doesn't list (from the icon library, or kept by Convert)
    /// as participants, the same icon elsewhere as architecture's.
    @Test func everyKindDrawsAsBeforeOnEveryType() throws {
        let kinds = Set(KitLookupTests.types.flatMap { DiagramCatalog.nodeTypes(for: $0) }.map(\.id) + Self.iconIDs)
        var lifelineIcons = 0
        for t in KitLookupTests.types {
            for k in kinds.sorted(by: { $0.rawValue < $1.rawValue }) {
                guard let info = DiagramCatalog.info(k, in: t) else { continue }
                #expect(
                    SceneBuilder.typeLayer(info, diagram: t) == KitLookupTests.layerBefore(info, t),
                    "\(t.rawValue) \(k.rawValue)")
                if t == .sequence && info.look == .icon { lifelineIcons += 1 }
            }
        }
        #expect(lifelineIcons == Self.iconIDs.count, "every icon was drawn on the sequence")
        let cache = try #require(DiagramCatalog.info("cache", in: .sequence))
        #expect(cache.style == DiagramCatalog.icons.first { $0.id == "cache" }?.style, "architecture's own")
        #expect(SceneBuilder.typeLayer(cache, diagram: .sequence).borderWidth == 2, "drawn as a participant")
    }

    /// The icon set lives in one place, architecture's package, and every reader takes it from
    /// there: `DiagramCatalog.icons` (the icon library's tiles and drops, the slash menu's icons
    /// on every type, the scene's fallback), and the sequence's four icon kinds, which are its
    /// own copies with the participant layer. An icon lost from any of them fails here.
    @Test func oneIconSetForEveryReader() throws {
        let architecture = try #require(DiagramKit.package("architecture"))
        #expect(architecture.nodeKinds.map(\.id) == Self.iconIDs)
        #expect(DiagramCatalog.icons == architecture.nodeTypes)
        // The icon library (⇧⌘Y): its tiles, grouped by category, and what a dragged tile inserts.
        let categories: Set<String> = ["Clients", "Compute", "Network", "Data", "Security", "Diagram"]
        #expect(Set(DiagramCatalog.icons.map(\.category)) == categories)
        for id in Self.iconIDs {
            let dragged = CanvasController.draggedIcon(CanvasController.iconDragPrefix + id.rawValue)
            #expect(dragged?.id == id && dragged?.style != nil, "\(id.rawValue)")
        }
        // The sequence's palette: four icons, as architecture's but drawn as participants.
        let sequence = DiagramCatalog.nodeTypes(for: .sequence).filter { $0.look == .icon }
        #expect(sequence.map(\.id) == ["client", "actor", "service", "db"])
        for info in sequence {
            var mine = info
            mine.style = nil
            var theirs = try #require(DiagramCatalog.icons.first { $0.id == info.id })
            theirs.style = nil
            #expect(mine == theirs, "\(info.id.rawValue)")
        }
        // The slash menu: every icon on every type, under the type's own kinds or as Icons.
        for t in KitLookupTests.types {
            let c = NexusCore.Canvas(id: "c1", title: "", type: t, rootText: "x")
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            let offered = Set(
                h.controller.slashItems().compactMap { item -> NodeType? in
                    if case .nodeType(let k) = item.action { return k }
                    return nil
                })
            #expect(Set(Self.iconIDs).isSubset(of: offered), "\(t.rawValue)")
        }
    }

    /// Architecture's inference is its words, as the old table had them, and every kind it gives
    /// any topic of any sample or starter read as an architecture diagram is one of its kinds.
    @Test func architectureInferenceIsItsWords() throws {
        let i = try #require(DiagramDescriptor[.architecture].inferenceTable)
        #expect(i.byText.map(\.kind.rawValue) == KitLookupTests.architectureWords.map(\.0))
        #expect(i.byText.map(\.words) == KitLookupTests.architectureWords.map(\.1))
        #expect(i.otherwise == "service" && i.root == nil && i.provider == nil && i.imported == nil)
        #expect(DiagramDescriptor[.architecture].inferenceProvider == nil)
        let kinds = Set(DiagramCatalog.nodeTypes(for: .architecture).map(\.id))
        let corpus = KitLookupTests.samples + StarterLibrary.all.flatMap { $0.document().canvases.values }
        var returned: Set<NodeType> = []
        for sample in corpus {
            var c = sample
            c.type = .architecture
            for id in c.nodes.keys { c.nodes[id]?.nodeType = nil }
            let parents = c.parentMap()
            for id in c.nodes.keys {
                if let k = DiagramCatalog.effectiveType(id, in: c, parents: parents) { returned.insert(k) }
            }
        }
        #expect(!returned.isEmpty && returned.isSubset(of: kinds), "\(returned.subtracting(kinds))")
    }

    /// Architecture keeps its flows in its drawing's code: a call to a third-party service is
    /// dashed, which no one edge kind can say. Without saying so (`drawingDrawsFlows`) it is refused
    /// for want of an edge kind.
    @Test func architectureFlowsAreItsDrawings() throws {
        #expect(DiagramDescriptor[.architecture].kit?.edgeKinds.isEmpty == true)
        #expect(DiagramKit.flowDrawingIDs.contains("architecture"))
        #expect(try Self.problems("architecture") { _ in } == [], "the architecture diagram as shipped")
        let edge = "a technical type needs an edge kind for its flows"
        #expect(try Self.problems("architecture") { $0.removeValue(forKey: "drawingDrawsFlows") } == [edge])
        let c = TechSamples.architecture()
        let scene = SceneBuilder(measurer: NodeMeasurer()).build(
            c, env: StyleEnvironment(theme: .classic, canvasStyle: c.style))
        let flows = scene.relationships.filter(\.isVirtual).map(\.relationship)
        #expect(!flows.isEmpty && flows.allSatisfy { $0.labelStyle == "boxed" && $0.line == "elbow" })
        let payments = try #require(c.nodes.first { $0.value.text == "payments" }?.key)
        #expect(flows.filter { $0.dash == "dashed" }.map(\.id) == [FlowGraph.treeFlowID(payments)])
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
