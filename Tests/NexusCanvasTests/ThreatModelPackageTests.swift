import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// OPN-136 stage C, batch 4: the threat model runs from its package (`Types/threatModel`). Its
/// kinds are the data flow diagram's three, copied with their STRIDE letters, and its threat,
/// mitigation and asset, each carrying the layer its look drew it with; its inference is the
/// data flow words; its rules name the same provider as the data flow diagram's and see only the
/// data flow kinds; its flows are still its drawing's code. It no longer borrows anything from
/// the data flow package.
@MainActor
@Suite struct ThreatModelPackageTests {
    /// The threat model's kinds as `DiagramCatalog.threatPalette` built them before its package:
    /// the data flow diagram's (with their STRIDE letters), then its own three, drawn by look.
    static let kindsBefore: [NodeTypeInfo] = [
        NodeTypeInfo(
            id: .entity, name: "External entity", caption: "EXTERNAL ENTITY", slug: "entity", shape: "rectangle",
            look: .entity, icon: nil, category: "Data flow", stride: [.spoofing, .repudiation]),
        NodeTypeInfo(
            id: .process, name: "Process", caption: "PROCESS", slug: "process", shape: "stadium", look: .process,
            icon: nil, category: "Data flow", stride: Stride.allCases),
        NodeTypeInfo(
            id: .store, name: "Data store", caption: "DATA STORE", slug: "store", shape: "rectangle", look: .store,
            icon: nil, category: "Data flow", stride: [.tampering, .repudiation, .infoDisclosure, .denialOfService]),
        NodeTypeInfo(
            id: .threat, name: "Threat", caption: "THREAT", slug: "threat", shape: "rounded", look: .threat,
            icon: "threat", category: "Threats"),
        NodeTypeInfo(
            id: .mitigation, name: "Mitigation", caption: "MITIGATION", slug: "mitigation", shape: "rounded",
            look: .mitigation, icon: "mitigation", category: "Threats"),
        NodeTypeInfo(
            id: .asset, name: "Asset", caption: "ASSET", slug: "asset", shape: "rounded", look: .asset, icon: "asset",
            category: "Threats"),
    ]

    /// The data flow words the threat model inferred by before its package
    /// (`DiagramKitTests.storeWords`, `entityWords`).
    static let wordsBefore: [(NodeType, [String])] = [
        (
            .store,
            [
                "db", "database", "store", "table", "tables", "repository", "ledger", "tokens", "bucket", "storage",
                "warehouse", "orders db", "log", "logs", "cache", "queue",
            ]
        ),
        (
            .entity,
            [
                "customer", "customers", "user", "users", "client", "provider", "bank", "partner", "vendor", "admin",
                "external", "merchant", "supplier", "visitor", "browser", "regulator", "courier",
            ]
        ),
    ]

    /// Each kind is the old palette entry; each carries the layer the look switch drew it with
    /// on a threat model, and the STRIDE letters the old per-element table gave it. The first
    /// three are the data flow diagram's kinds, field for field.
    @Test func threatKindsAreThePaletteAndDrawAsBefore() throws {
        let kinds = DiagramCatalog.nodeTypes(for: .threatModel)
        #expect(kinds.count == Self.kindsBefore.count)
        for (info, row) in zip(kinds, Self.kindsBefore) {
            var named = info
            named.style = nil
            #expect(named == row, "\(row.id.rawValue)")
            #expect(info.style != nil, "\(row.id.rawValue) carries its style")
            #expect(
                SceneBuilder.typeLayer(info, diagram: .threatModel) == KitLookupTests.layerBefore(row, .threatModel),
                "\(row.id.rawValue)")
            #expect(Stride.applicable(to: row.id, in: .threatModel) == KitLookupTests.strideBefore(row.id))
        }
        #expect(Array(kinds.prefix(3)) == DiagramCatalog.nodeTypes(for: .dfd), "a copy of the DFD's kinds")
        #expect(DiagramCatalog.threatTypes == kinds)
    }

    /// The threat model's inference is the data flow words, the root left as the title, and
    /// every kind it gives any topic of any sample or starter is one of its kinds.
    @Test func threatModelInferenceIsTheDataFlowWords() throws {
        let d = DiagramDescriptor[.threatModel]
        let i = try #require(d.inferenceTable)
        #expect(i.byText.map(\.kind) == Self.wordsBefore.map(\.0))
        #expect(i.byText.map(\.words) == Self.wordsBefore.map(\.1))
        #expect(i.otherwise == .process && i.root == nil && i.provider == nil && i.imported == nil)
        #expect(d.inferenceProvider == nil && d.importKind == nil)
        let kinds = Set(DiagramCatalog.nodeTypes(for: .threatModel).map(\.id))
        let corpus = KitLookupTests.samples + StarterLibrary.all.flatMap { $0.document().canvases.values }
        var returned: Set<NodeType> = []
        for sample in corpus {
            var c = sample
            c.type = .threatModel
            for id in c.nodes.keys { c.nodes[id]?.nodeType = nil }
            let parents = c.parentMap()
            for id in c.nodes.keys {
                if let k = DiagramCatalog.effectiveType(id, in: c, parents: parents) { returned.insert(k) }
            }
        }
        #expect(!returned.isEmpty && returned.isSubset(of: kinds), "\(returned.subtracting(kinds))")
    }

    /// The data flow rules see only the kinds their package lists (`rules.kinds`, else all of
    /// its kinds), which hold every kind the provider's code names: run over every sample and
    /// starter as each type naming the provider, every flagged flow joins two of those kinds,
    /// every flagged element is one, and a fix inserts one. The loader refuses rules that would
    /// see a kind the type doesn't have, or miss one the provider names.
    @Test func dataFlowRulesSeeOnlyTheirKinds() throws {
        let users = DiagramDescriptor.all.filter { $0.ruleSource?.rules?.provider == DFDRules.id }
        // These two, in this order, whatever types name the rules after them.
        #expect(users.map(\.type).prefix(2) == [.dfd, .threatModel])
        #expect(DFDRules.kinds == [.process, .store])
        let corpus = KitLookupTests.samples + StarterLibrary.all.flatMap { $0.document().canvases.values }
        for d in users {
            let p = try #require(d.ruleSource)
            let seen = Set(p.rules?.kinds ?? p.nodeKinds.map(\.id))
            #expect(Set(DFDRules.kinds).isSubset(of: seen), "\(d.type.rawValue)")
            #expect(seen.isSubset(of: p.nodeKinds.map(\.id)), "\(d.type.rawValue)")
            var flagged = 0
            for sample in corpus {
                var c = sample
                c.type = d.type
                let g = FlowGraph(c)
                for v in DFDRules.check(c, graph: g) {
                    flagged += 1
                    switch v.subject {
                    case .node(let id):
                        #expect(g.types[id].map(seen.contains) == true, "\(d.type.rawValue) \(v.id)")
                    case .flow(let id):
                        let f = try #require(g.flows.first { $0.id == id })
                        #expect(g.types[f.from].map(seen.contains) == true, "\(d.type.rawValue) \(v.id)")
                        #expect(g.types[f.to].map(seen.contains) == true, "\(d.type.rawValue) \(v.id)")
                    }
                }
            }
            #expect(flagged > 0, "\(d.type.rawValue): the corpus flags something")
        }
        #expect(Self.refusals { _ in } == [], "the threat model as shipped")
        let unknown = Self.refusals { $0["kinds"] = ["entity", "process", "store", "queue"] }
        #expect(unknown == ["rules.kinds names “queue”, which isn’t one of the type’s node kinds"])
        let missing = Self.refusals { $0["kinds"] = ["entity", "process"] }
        #expect(
            missing == [
                "rule provider “dfd” checks “store”, which isn’t among the kinds its rules see",
                "a refused connection names “store”, which isn’t among the kinds the rules see, so it would never be flagged",
            ])
        #expect(Self.refusals { $0["kinds"] = [] }.first == "rules.kinds lists at least one kind")
        let schema = try DiagramKitPackageTests.validator("diagram-type.schema.json")
        let manifest = try CanonicalJSON.parse(
            Data(contentsOf: ArchitectureSequencePackageTests.types.appending(path: "threatModel/type.json")))
        func valid(_ kinds: JSONValue) -> Bool {
            var m = manifest.objectValue ?? [:]
            var rules = m["rules"]?.objectValue ?? [:]
            rules["kinds"] = kinds
            m["rules"] = .object(rules)
            return schema.validate(.object(m)).isEmpty
        }
        #expect(valid(["entity", "process", "store"]) && !valid([]) && !valid(["process", "process"]))
    }

    /// What the loader refuses the threat model's manifest for, its rules changed by `change`.
    static func refusals(_ change: (inout [String: JSONValue]) -> Void) -> [String] {
        let found = try? ArchitectureSequencePackageTests.problems("threatModel") { m in
            var rules = m["rules"]?.objectValue ?? [:]
            change(&rules)
            m["rules"] = .object(rules)
        }
        return found ?? ["the manifest can’t be read"]
    }

    /// The threat model keeps its drawing's flow code and its place in `flowDrawingIDs`: a
    /// threat points back at its element, dashed and curved in the critical colour; a
    /// mitigation and an asset hang off theirs on straight lines. No one edge kind can say
    /// that, so its package has none and says `drawingDrawsFlows`; without that it is refused for
    /// want of one.
    @Test func threatModelFlowsAreItsDrawings() throws {
        let d = DiagramDescriptor[.threatModel]
        #expect(d.kit?.edgeKinds.isEmpty == true && d.drawing == "threatModel")
        #expect(DiagramKit.flowDrawingIDs.contains("threatModel"))
        #expect(try ArchitectureSequencePackageTests.problems("threatModel") { _ in } == [])
        let edge = "a technical type needs an edge kind for its flows"
        let withoutKey = try ArchitectureSequencePackageTests.problems("threatModel") {
            $0.removeValue(forKey: "drawingDrawsFlows")
        }
        #expect(withoutKey == [edge])
        let c = TechSamples.threatModel()
        let theme = Theme.classic
        let scene = SceneBuilder(measurer: NodeMeasurer()).build(
            c, env: StyleEnvironment(theme: theme, canvasStyle: c.style))
        let flows = scene.relationships.filter(\.isVirtual)
        // Each threat's own link (into it from its element, drawn back at the element).
        let links = Set(Stride.threats(c).map { FlowGraph.treeFlowID($0.node) })
        let toThreats = flows.filter { links.contains($0.relationship.id) }
        #expect(toThreats.count == links.count && links.count == 3)
        #expect(toThreats.allSatisfy { $0.relationship.dash == "dashed" && $0.relationship.line == "curved" })
        #expect(toThreats.allSatisfy { $0.color == theme.critical })
        let threatNodes = Set(Stride.threats(c).map(\.node))
        #expect(toThreats.allSatisfy { $0.relationship.from.topic.map(threatNodes.contains) == true }, "reversed")
        #expect(flows.contains { $0.relationship.line == "straight" && $0.relationship.dash == "dotted" }, "an asset")
    }

    /// What a missing data flow package does to a threat model document: nothing. The threat
    /// model's package loads on its own, and every trait its canvases use (kinds, inference,
    /// rules, connections, STRIDE) is its own package's, never the data flow package's. A copy
    /// of it under another id, beside the built-ins, infers and checks a document exactly as the
    /// threat model does.
    @Test func theThreatModelStandsWithoutTheDataFlowPackage() throws {
        let builtIn = try #require(DiagramKit.builtInFolder)
        let root = FileManager.default.temporaryDirectory.appending(path: "kit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: builtIn.appending(path: "threatModel"), to: root.appending(path: "threatModel"))
        let alone = DiagramKit.loadAll(in: root)
        #expect(alone.errors.isEmpty && alone.packages.map(\.id) == ["threatModel"], "\(alone.errors)")

        let threat = try #require(DiagramKit.package("threatModel"))
        let dfd = try #require(DiagramKit.package("dfd"))
        let d = DiagramDescriptor[.threatModel]
        #expect(d.kit === threat && d.ruleSource === threat && d.ruleSource !== dfd)
        #expect(d.nodeTypes == threat.nodeTypes && d.inferenceTable == threat.inference)
        #expect(threat.connections == dfd.connections, "the same allowed connections, copied")

        // A copy under another id: what the threat model's own package gives, nothing else.
        let data = try Data(contentsOf: builtIn.appending(path: "threatModel/type.json"))
        var m = try JSONDecoder().decode(JSONValue.self, from: data).objectValue ?? [:]
        for key in ["guide", "starters", "convert", "home", "colorModeRow"] { m.removeValue(forKey: key) }
        m["id"] = "threatModelAlone"
        m["order"] = 95
        let copy = try DiagramKit.decode(manifest: JSONEncoder().encode(JSONValue.object(m)), files: [:], source: "x")
        let sample = TechSamples.threatModel()
        var untyped = sample
        for id in sample.nodes.keys where sample.nodes[id]?.nodeType != .threat { untyped.nodes[id]?.nodeType = nil }
        try DiagramKit.withTypes([copy]) {
            for c in [sample, untyped, checkout()] {
                var other = c
                other.type = copy.type
                #expect(DFDRules.check(other).map(\.id) == DFDRules.check(c).map(\.id))
                #expect(DFDRules.numbers(other) == DFDRules.numbers(c))
                #expect(Stride.threats(other).map(\.id) == Stride.threats(c).map(\.id))
                for id in c.nodes.keys {
                    #expect(DiagramCatalog.effectiveType(id, in: other) == DiagramCatalog.effectiveType(id, in: c))
                }
            }
        }
    }

    /// A threat model with a flow that skips a process and a threat, mitigation and asset.
    func checkout() -> NexusCore.Canvas {
        var c = TechSamples.threatModel()
        var undo = UndoStack()
        c.edit("x", undo: &undo) { e in
            let provider = e.canvas.nodes.first { $0.value.text == "Payment provider" }!.key
            let tokens = e.canvas.nodes.first { $0.value.text == "Card tokens" }!.key
            e.connect(provider, to: tokens)
        }
        return c
    }

    /// The colour-mode rows are as before in every combination: the shared "DFD · Architecture"
    /// row (keyed by the data flow diagram, setting it and architecture) and the threat model's
    /// own, for every mode a theme can hold for each type; and with the data flow package, or the
    /// threat model's, missing, the other row is unchanged.
    @Test func colourModeRowsAreAsBeforeInEveryCombination() throws {
        func describe(_ rows: [ThemeBuilder.ColorModeRow]) -> [String] {
            rows.map { "\($0.label)|\($0.key)|\($0.types)|\($0.modes)|\($0.fallback)" }
        }
        let dfdRow = "DFD · Architecture|dfd|[\"dfd\", \"architecture\"]|[\"type\", \"branch\"]|type"
        let threatRow = "Threat model|threatModel|[\"threatModel\"]|[\"risk\", \"type\"]|risk"
        let rows = ThemeBuilder.colorModeRows()
        // The rows there were, in order. A row a later type brings is the inventory's to pin
        // (`KitChromeTests.interfaceMatches`).
        func first(_ rows: [ThemeBuilder.ColorModeRow]) -> [ThemeBuilder.ColorModeRow] {
            rows.filter { ["mindmap", "dfd", "threatModel"].contains($0.key) }
        }
        #expect(describe(first(rows)) == ["Mind maps|mindmap|[\"mindmap\"]|[\"branch\"]|branch", dfdRow, threatRow])
        let dfd = try #require(rows.first { $0.key == "dfd" })
        let threat = try #require(rows.first { $0.key == "threatModel" })
        // Every mode each type can hold in a theme, or none: the row shows its key type's.
        let held: [String?] = [nil] + DiagramKit.colorModes.map { Optional($0) }
        for dfdMode in held {
            for architectureMode in held {
                for threatMode in held {
                    var modes: [String: String] = [:]
                    modes["dfd"] = dfdMode
                    modes["architecture"] = architectureMode
                    modes["threatModel"] = threatMode
                    let what = "\(modes)"
                    #expect(ThemeBuilder.shownMode(dfd, in: modes) == (dfdMode ?? "type"), "\(what)")
                    #expect(ThemeBuilder.shownMode(threat, in: modes) == (threatMode ?? "risk"), "\(what)")
                }
            }
        }
        #expect(ThemeBuilder.shownMode(dfd, in: Theme.classic.colorModes) == "type")
        #expect(ThemeBuilder.shownMode(threat, in: Theme.classic.colorModes) == "risk")
        // Without the data flow package the threat model's row is unchanged (and the shared row
        // is keyed by architecture, `KitChromeTests.withoutTheDataFlowPackageItsInterfaceGoes`).
        let withoutDFD = ThemeBuilder.colorModeRows(DiagramDescriptor.builtIn.filter { $0.type != .dfd })
        #expect(describe(withoutDFD).contains(threatRow))
        // Without the threat model's, the shared row is unchanged and there is no threat row.
        let withoutThreat = ThemeBuilder.colorModeRows(DiagramDescriptor.builtIn.filter { $0.type != .threatModel })
        #expect(describe(first(withoutThreat)) == ["Mind maps|mindmap|[\"mindmap\"]|[\"branch\"]|branch", dfdRow])
    }
}
