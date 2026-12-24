import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange
@testable import NexusScene

/// OPN-136 stage A: NexusCore, NexusScene, NexusInterchange and NexusTheme read a type's
/// traits from its descriptor (or its package) instead of switching on its id. A type that
/// exists only as a package in this test folder loads, joins every list of types, infers,
/// checks its connections, lays out, draws and exports; and every lookup gives each built-in
/// type the answer the switch it replaced gave, written out below as that switch was.
@MainActor
@Suite struct KitLookupTests {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "KitFixtures/testErd")

    static func schema() throws -> JSONValue {
        try CanonicalJSON.parse(Data(contentsOf: repo.appending(path: "schema/diagram-type.schema.json")))
    }

    // MARK: A type that is only its package

    /// The entity relationship package in `KitFixtures/testErd` is the whole type: no enum
    /// case, no table row, no switch. Inside `DiagramKit.withTypes` it is a type like any other.
    @Test func aTypeThatIsOnlyItsPackage() throws {
        // Loads and fits; its manifest matches the published schema and is canonical.
        let p = try DiagramKit.load(folder: Self.fixture)
        #expect(DiagramKit.problems(p).isEmpty, "\(DiagramKit.problems(p))")
        let data = try Data(contentsOf: Self.fixture.appending(path: "type.json"))
        let json = try CanonicalJSON.parse(data)
        let v = SchemaValidator(schema: try Self.schema())
        #expect(v.validate(json).isEmpty, "\(v.validate(json))")
        #expect(CanonicalJSON.data(json) == data, "canonical")
        let erd = p.type
        #expect(erd.rawValue == "testErd")

        // The same calls on a built-in first, outside the scope, so nothing the scope sees is
        // built for the first time inside it; and outside, the package isn't a type.
        let env = StyleEnvironment(theme: .classic, canvasStyle: CanvasStyle())
        _ = SceneBuilder(measurer: NodeMeasurer()).build(TechSamples.architecture(), env: env)
        _ = MermaidFormat.export(TechSamples.architecture())
        #expect(!DiagramDescriptor.all.contains { $0.type == erd })
        #expect(DiagramDescriptor[erd].kit == nil && DiagramDescriptor[erd].name == "testErd")

        try DiagramKit.withTypes([p]) {
            // Appears in every list of types, in its order, described by its package.
            let all = DiagramDescriptor.all
            #expect(all.count == DiagramDescriptor.builtIn.count + 1)
            #expect(all.contains { $0.type == erd } && all.map(\.order) == all.map(\.order).sorted(), "in its order")
            let d = DiagramDescriptor[erd]
            #expect(d.kit === p && d.name == "Entity Relationship" && erd.displayName == "Entity Relationship")
            #expect(erd.defaultStructure == .graphRight && DiagramCatalog.isTechnical(erd))
            #expect(DiagramCatalog.rootIsTitle(erd) && DiagramCatalog.asksForNodeTypes(erd))
            #expect(DiagramCatalog.nodeTypes(for: erd).map(\.id) == ["table", "lookup"])
            #expect(DiagramDescriptor.namingType(for: .graphRight, on: erd) == erd)

            // Infers node kinds, and suggests them in Convert.
            let c = TechSamples.canvas("Shop", type: erd, root: "Schema") { e, root in
                let customers = try TechSamples.add(&e, root, "Customers")
                let orders = try TechSamples.add(&e, customers, "Orders", label: "places")
                let status = try TechSamples.add(&e, orders, "Order status", label: "has")
                let payment = try TechSamples.add(&e, orders, "Payment type", label: "paid by")
                TechSamples.link(&e, status, payment, "")
            }
            let ids = c.tops.flatMap { c.subtree($0) }.filter { $0 != c.root }
            let byText = Dictionary(uniqueKeysWithValues: ids.map { (c.nodes[$0]!.text, $0) })
            #expect(DiagramCatalog.effectiveType(c.root, in: c) == nil, "the root is the title")
            #expect(
                ["Customers", "Orders", "Order status", "Payment type"].map {
                    DiagramCatalog.effectiveType(byText[$0]!, in: c)
                } == ["table", "table", "lookup", "lookup"])
            #expect(NodeTypeSuggester.suggest("Shipping category", for: erd) == "lookup")

            // Checks connections: the one lookup-to-lookup flow is refused, with the reason.
            let g = FlowGraph(c)
            let refused = g.flows.compactMap { f in
                p.refusal(from: g.types[f.from]!, to: g.types[f.to]!).map { (f.from, f.to, $0) }
            }
            #expect(refused.count == 1)
            #expect(refused.first?.0 == byText["Order status"] && refused.first?.1 == byText["Payment type"])
            #expect(refused.first?.2 == "Lookups don’t point at each other.")

            // Lays out and draws: down the page by its spacing, its kinds in their styles, its
            // flows as its edge kind, its decorations by the drawing code it names.
            let scene = SceneBuilder(measurer: NodeMeasurer()).build(c, env: env)
            let y = { (text: String) in scene.nodes[byText[text]!]!.frame.center.y }
            #expect(y("Customers") < y("Orders") && y("Orders") < y("Order status"), "the package's direction")
            let h = { (text: String) in scene.nodes[byText[text]!]!.frame.size.height }
            let gap = y("Orders") - y("Customers") - (h("Orders") + h("Customers")) / 2
            #expect(abs(gap - 80) < 0.5, "the package's rank gap: \(gap)")
            #expect(scene.nodes[byText["Customers"]!]?.appearance.shape == "rectangle")
            #expect(scene.nodes[byText["Order status"]!]?.appearance.shape == "hexagon")
            #expect(scene.nodes[byText["Orders"]!]?.tech.kicker == "TABLE", "the architecture drawing's kicker")
            let flows = scene.relationships.filter(\.isVirtual)
            #expect(flows.count == 3)
            for f in flows {
                #expect(f.relationship.line == "straight" && f.relationship.ends == ["none", "arrow"])
            }
            #expect(scene.nodes[c.root] != nil, "the title is drawn")

            // Exports to text: its Mermaid flavour, its PlantUML element, a task list as CSV.
            #expect(MermaidFormat.flavour(for: c) == .flowchart)
            let mermaid = MermaidFormat.export(c)
            #expect(mermaid.contains("\nflowchart TD\n") && mermaid.contains("Order status"), "\(mermaid)")
            let uml = PlantUMLFormat.export(c)
            #expect(uml.contains("entity \"Customers\""), "\(uml)")
            #expect(CSVFormat.export(c).hasPrefix("Topic,Path,"))
        }

        // Gone again after the call.
        #expect(!DiagramDescriptor.all.contains { $0.type == erd })
        #expect(DiagramDescriptor[erd].kit == nil)
    }

    /// A package can't be added over a type that exists, by id or by order.
    @Test func addedTypesCantTakeABuiltInsIDOrOrder() throws {
        let p = try DiagramKit.load(folder: Self.fixture)
        let error = #expect(throws: DiagramKitError.self) {
            try DiagramKit.withTypes([p, p]) {}
        }
        let twice = ["its id “testErd” is already “Entity Relationship”’s", "its order 90 is “testErd”’s"]
        #expect(error?.problems == twice)
        let dfd = try #require(DiagramKit.package("dfd"))
        let clash = #expect(throws: DiagramKitError.self) { try DiagramKit.withTypes([dfd]) {} }
        // …and its starters' ids, which the built-in dfd lists already (pull request 75's review).
        let starters = dfd.starters.map { "its starter id “\($0.id)” is already listed" }
        #expect(!starters.isEmpty)
        #expect(clash?.problems == ["its id “dfd” is already “Data Flow”’s", "its order 12 is “dfd”’s"] + starters)
    }

    /// The code a package names by id is the code there is: the scene's drawings, the
    /// inference providers and the colour modes, in NexusCore's lists and the schema alike.
    @Test func namedCodeMatchesItsLists() throws {
        #expect(Set(SceneBuilder.drawings.keys) == Set(DiagramKit.drawingIDs))
        let props = try Self.schema()["properties"]?.objectValue ?? [:]
        func list(_ v: JSONValue?) -> [String] { v?["enum"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        #expect(list(props["drawing"]) == DiagramKit.drawingIDs)
        #expect(list(props["colorMode"]) == DiagramKit.colorModes)
        let relationships = props["relationships"]?["properties"]
        #expect(list(relationships?["router"]) == DiagramKit.routerIDs)
        #expect(list(relationships?["feedback"]) == DiagramKit.feedbackIDs)
        #expect(list(relationships?["ports"]) == DiagramKit.portIDs)
        #expect(list(props["inference"]?["properties"]?["provider"]) == DiagramKit.inferenceProviders.map(\.id))
        for d in DiagramDescriptor.all {
            if let name = d.drawing { #expect(DiagramKit.drawingIDs.contains(name), "\(d.type.rawValue)") }
        }
    }

    /// Bad values for the new keys are refused by the loader and the schema.
    /// The fixture's manifest changed by `change`: the loader's refusal ("" when it loads) and
    /// whether the schema accepts it.
    static func refusal(_ change: (inout [String: JSONValue]) -> Void) throws -> (loader: String, schema: Bool) {
        let good = try CanonicalJSON.parse(Data(contentsOf: fixture.appending(path: "type.json")))
        let v = SchemaValidator(schema: try schema())
        var m = good.objectValue ?? [:]
        change(&m)
        let schemaOK = v.validate(.object(m)).isEmpty
        do {
            _ = try DiagramKit.decode(manifest: JSONEncoder().encode(JSONValue.object(m)), files: [:], source: "x")
            return ("", schemaOK)
        } catch let e as DiagramKitError {
            return (e.description, schemaOK)
        }
    }

    static func layout(_ m: inout [String: JSONValue], _ change: (inout [String: JSONValue]) -> Void) {
        var l = m["layout"]?.objectValue ?? [:]
        change(&l)
        m["layout"] = .object(l)
    }

    /// The loader and the schema agree: spacing only for the type's own structures, gaps of 1
    /// or more, structures as letters.letters, and one-line text where text is written out.
    @Test func smallLoaderChecksAgreeWithTheSchema() throws {
        func spacing(_ key: String, gap: Double = 10) -> [String: JSONValue] {
            [key: ["direction": "right", "rankGap": .number(gap), "nodeGap": 10]]
        }
        let otherFamily = try Self.refusal { Self.layout(&$0) { $0["byStructure"] = .object(spacing("flow.down")) } }
        #expect(otherFamily.loader.contains("layout byStructure “flow.down” isn’t a graph structure"))
        let own = try Self.refusal { Self.layout(&$0) { $0["byStructure"] = .object(spacing("graph.right")) } }
        #expect(own.loader.contains("layout byStructure “graph.right” is the type’s own structure"))
        let digits = try Self.refusal { Self.layout(&$0) { $0["byStructure"] = .object(spacing("graph.down2")) } }
        #expect(digits.loader.contains("“graph.down2” isn’t family.variant") && !digits.schema)
        let smallGap = try Self.refusal {
            Self.layout(&$0) { $0["byStructure"] = .object(spacing("graph.down", gap: 0.5)) }
        }
        #expect(smallGap.loader.contains("layout gaps must be 1 or more") && !smallGap.schema)
        let smallTopGap = try Self.refusal { Self.layout(&$0) { $0["rankGap"] = 0.5 } }
        #expect(smallTopGap.loader.contains("layout gaps must be 1 or more") && !smallTopGap.schema)
        let plantuml = try Self.refusal { $0["export"] = ["mermaid": "flowchart", "plantuml": "entity\nnote"] }
        #expect(plantuml.loader.contains("export.plantuml has a control character") && !plantuml.schema)
        let pill = try Self.refusal { $0["relationships"] = ["pillLabel": "boxed\t"] }
        #expect(pill.loader.contains("relationships.pillLabel has a control character") && !pill.schema)
        let routed = try Self.refusal { $0["relationships"] = ["routedLine": "flow\r\nvh"] }
        #expect(routed.loader.contains("relationships.routedLine has a control character") && !routed.schema)
        let fine = try Self.refusal { Self.layout(&$0) { $0["byStructure"] = .object(spacing("graph.wide", gap: 1)) } }
        #expect(fine.loader == "" && fine.schema, "\(fine.loader)")
    }

    @Test func newKeysAreChecked() throws {
        func refusal(_ change: (inout [String: JSONValue]) -> Void) throws -> (loader: String, schema: Bool) {
            try Self.refusal(change)
        }
        let fine = try refusal { _ in }
        #expect(fine.loader == "" && fine.schema)
        let drawing = try refusal { $0["drawing"] = "uml" }
        #expect(drawing.loader.contains("no drawing is called “uml”") && !drawing.schema)
        let mode = try refusal { $0["colorMode"] = "rainbow" }
        #expect(mode.loader.contains("“rainbow” isn’t a colour mode") && !mode.schema)
        let provider = try refusal {
            var i = $0["inference"]?.objectValue ?? [:]
            i["provider"] = "guess"
            $0["inference"] = .object(i)
        }
        #expect(provider.loader.contains("no inference provider is called “guess”") && !provider.schema)
        let stride = try refusal {
            var kinds = $0["nodeKinds"]?.arrayValue ?? []
            var k = kinds[0].objectValue ?? [:]
            k["stride"] = ["S", "X"]
            kinds[0] = .object(k)
            $0["nodeKinds"] = .array(kinds)
        }
        #expect(stride.loader.contains("“X” isn’t a STRIDE letter") && !stride.schema)
        let lanes = try refusal { $0["lanes"] = [["id": "a", "title": "A"], ["id": "a", "title": "B"]] }
        #expect(lanes.loader.contains("lane ids repeat"))
        let spacing = try refusal {
            var l = $0["layout"]?.objectValue ?? [:]
            l["byStructure"] = ["graph.down": ["direction": "up", "rankGap": 10, "nodeGap": 10]]
            $0["layout"] = .object(l)
        }
        #expect(spacing.loader.contains("layout direction must be right or down") && !spacing.schema)
        let typo = try refusal { $0["relationships"] = ["pillLabels": "boxed"] }
        #expect(typo.loader.contains("type.json.relationships.pillLabels: isn’t a key this format has") && !typo.schema)
        let ok = try refusal {
            $0["lanes"] = [["id": "a", "title": "A"]]
            $0["threats"] = true
            $0["trustMarksRisk"] = true
            $0["colorMode"] = "type"
            var l = $0["layout"]?.objectValue ?? [:]
            l["byStructure"] = ["graph.wide": ["direction": "right", "rankGap": 10, "nodeGap": 10]]
            $0["layout"] = .object(l)
        }
        #expect(ok.loader == "" && ok.schema, "\(ok.loader)")
    }

    /// A package turns routing on by naming a router, and may say how its lines go back
    /// (OPN-204, D778, D781). The loader and the schema refuse the same mistakes.
    @Test func aRouterIsChecked() throws {
        let on = try Self.refusal { $0["relationships"] = ["router": "ranks", "feedback": "loop"] }
        #expect(on.loader == "" && on.schema, "\(on.loader)")
        let plain = try Self.refusal { $0["relationships"] = ["router": "ranks"] }
        #expect(plain.loader == "" && plain.schema, "\(plain.loader)")
        let unknown = try Self.refusal { $0["relationships"] = ["router": "maze"] }
        #expect(unknown.loader.contains("no router is called “maze”") && !unknown.schema)
        let feedback = try Self.refusal { $0["relationships"] = ["router": "ranks", "feedback": "round"] }
        #expect(feedback.loader.contains("feedback is direct or loop, not “round”") && !feedback.schema)
        let alone = try Self.refusal { $0["relationships"] = ["feedback": "loop"] }
        #expect(alone.loader.contains("feedback says how a router draws lines; name a router") && !alone.schema)
        let lifelines = try Self.refusal {
            $0["relationships"] = ["router": "ranks"]
            $0["layout"] = ["structure": "sequence.lifelines"]
        }
        #expect(lifelines.loader.contains("a router needs a technical type laid out as a graph") && !lifelines.schema)
        let hierarchy = try Self.refusal {
            $0["relationships"] = ["router": "ranks"]
            $0["technical"] = false
        }
        #expect(hierarchy.loader.contains("a router needs a technical type laid out as a graph") && !hierarchy.schema)

        // Ends on rows (D780) need a router and rows.
        let ports = try Self.refusal { $0["relationships"] = ["router": "ranks", "ports": "corners"] }
        #expect(ports.loader.contains("ports is rows, not “corners”") && !ports.schema)
        let unrouted = try Self.refusal { $0["relationships"] = ["ports": "rows"] }
        #expect(unrouted.loader.contains("ports says where a router ends lines; name a router") && !unrouted.schema)
        let rowless = try Self.refusal { $0["relationships"] = ["router": "ranks", "ports": "rows"] }
        #expect(rowless.loader.contains("ports names rows, and this type has no compartments"))

        let feedbacks = DiagramKit.builtIns.filter { $0.relationships.feedback != nil }.map(\.id)
        #expect(feedbacks == ["stateDiagram"])
    }

    // MARK: When the data flow package didn't load

    /// What the theme is built from when `Types/dfd` fails to load (a release build, where it
    /// is logged, not asserted): the built-ins without the DFD.
    static let withoutDFD = DiagramDescriptor.builtIn.filter { $0.type != .dfd }

    /// Before OPN-136 none of these needed the package: the threat model typed every topic
    /// but the root by the data flow words, STRIDE per element came from a switch, and the
    /// theme's table had the DFD's colour mode as a literal. Since stage C batch 4 the threat
    /// model's kinds, inference and rules are its own package's, so a missing DFD package leaves
    /// it as it is (`ThreatModelPackageTests.theThreatModelStandsWithoutTheDataFlowPackage`).
    @Test func withoutTheDataFlowPackageTheThreatModelAndThemeAnswerAsBefore() throws {
        let broken = Self.withoutDFD
        let threat = try #require(DiagramKit.package("threatModel"))
        let d = try #require(broken.first { $0.type == .threatModel })
        #expect(d.kit === threat && d.ruleSource === threat && d.nodeTypes == threat.nodeTypes)
        #expect(d.inferenceTable == threat.inference && d.inferenceTable?.root == nil)
        let kinds: [NodeType] = [.process, .store, .entity, .threat, .mitigation, .asset, "db", "x"]
        for k in kinds {
            #expect(Stride.applicable(to: k, in: .threatModel) == Self.strideBefore(k), "\(k.rawValue)")
            #expect(Stride.applicable(to: k) == Self.strideBefore(k), "built: \(k.rawValue)")
        }
        let modes = KitInventory.checkedIn.colorModes  // OPN-330: mindmap, dfd, architecture, threatModel
        #expect(DiagramDescriptor.defaultColorModes(of: broken) == modes)
        #expect(DiagramDescriptor.defaultColorModes(of: DiagramDescriptor.builtIn) == modes)
    }

    // MARK: Scopes

    /// Lists kept for the process are the built-ins, read inside a scope or out; a nested
    /// scope adds to the outer one's types and gives them back when it ends.
    @Test func scopesLeaveNothingBehindAndNest() throws {
        let p = try DiagramKit.load(folder: Self.fixture)
        let data = try Data(contentsOf: Self.fixture.appending(path: "type.json"))
        var m = try JSONDecoder().decode(JSONValue.self, from: data).objectValue ?? [:]
        m["id"] = "testErdTwo"
        m["order"] = 91
        let q = try DiagramKit.decode(manifest: JSONEncoder().encode(JSONValue.object(m)), files: [:], source: "two")
        let builtIns = DiagramDescriptor.builtIn.map(\.type)
        try DiagramKit.withTypes([p]) {
            #expect(StarterLibrary.blanks.map(\.type) == builtIns, "read inside a scope")
            try DiagramKit.withTypes([q]) {
                #expect(DiagramDescriptor.all.map(\.type) == builtIns + [p.type, q.type], "the inner adds")
                #expect(DiagramDescriptor[p.type].kit === p && DiagramDescriptor[q.type].kit === q)
            }
            #expect(DiagramDescriptor.all.map(\.type) == builtIns + [p.type], "the outer's again")
            #expect(throws: DiagramKitError.self) { try DiagramKit.withTypes([p]) {} }
        }
        #expect(DiagramDescriptor.all.map(\.type) == builtIns)
        #expect(StarterLibrary.blanks.map(\.type) == builtIns, "and outside")
    }

    // MARK: Every lookup answers as its switch did

    /// The types the switches named.
    static let types: [DiagramType] = [
        .mindmap, .logic, .brace, .org, .tree, .treeTable, .timeline, .fishbone, .matrix, .flowchart, .swimlane, .dfd,
        .threatModel, .architecture, .sequence, .whiteboard,
    ]

    static let samples: [Canvas] = [
        TechSamples.flowchart(), TechSamples.swimlane(), TechSamples.dfd(), TechSamples.threatModel(),
        TechSamples.architecture(), TechSamples.sequence(),
    ]

    /// NexusCore: node kinds offered, inference, Convert's suggestions, STRIDE, protocols,
    /// lanes, one slide per message.
    @Test func coreLookupsAnswerAsTheSwitchesDid() {
        // The types the switches knew; a type added later is the package's business, not this test's.
        #expect(Set(Self.types).isSubset(of: DiagramDescriptor.all.map(\.type)))
        for t in Self.types {
            let ids = DiagramCatalog.nodeTypes(for: t).map(\.id.rawValue)
            let before: [String] =
                switch t {
                case .flowchart, .swimlane: ["start", "process", "decision", "io", "document", "end"]
                case .dfd: ["entity", "process", "store"]
                case .threatModel: ["entity", "process", "store", "threat", "mitigation", "asset"]
                case .architecture: DiagramCatalog.icons.map(\.id.rawValue)
                case .sequence: ["participant", "class", "client", "actor", "service", "db"]
                default: []
                }
            #expect(ids == before, "\(t.rawValue)")
            #expect(DiagramDescriptor[t].drawsLifelines == (t == .sequence), "\(t.rawValue)")
            #expect((DiagramDescriptor[t].lanes != nil) == (t == .swimlane), "\(t.rawValue)")
            #expect(DiagramDescriptor[t].threats == (t == .threatModel), "\(t.rawValue)")
            #expect(DiagramDescriptor[t].trustMarksRisk == (t == .threatModel), "\(t.rawValue)")
            for text in Self.texts {
                let suggested = NodeTypeSuggester.suggest(text, for: t)
                #expect(suggested == Self.suggestBefore(text, t), "\(t.rawValue) “\(text)”")
            }
        }
        let lanes = [Lane(id: "l1", title: "Lane 1"), Lane(id: "l2", title: "Lane 2")]
        #expect(DiagramDescriptor[.swimlane].lanes == lanes)
        // Every sample's topics, typed and untyped, read as every type.
        for sample in Self.samples {
            let parents = sample.parentMap()
            var untyped = sample
            for id in sample.nodes.keys { untyped.nodes[id]?.nodeType = nil }
            for var c in [sample, untyped] {
                for t in Self.types {
                    c.type = t
                    for id in c.nodes.keys {
                        #expect(
                            DiagramCatalog.effectiveType(id, in: c) == Self.effectiveBefore(id, c, parents),
                            "\(sample.type.rawValue) as \(t.rawValue): \(c.nodes[id]?.text ?? "")")
                    }
                }
            }
        }
        let kinds = Set(Self.types.flatMap { DiagramCatalog.nodeTypes(for: $0) }.map(\.id)).union(["x"])
        for k in kinds {
            #expect(Stride.applicable(to: k) == Self.strideBefore(k), "\(k.rawValue)")
            #expect(DiagramCatalog.defaultProtocol(for: k) == Self.protocolBefore(k), "\(k.rawValue)")
        }
        #expect(Stride.applicable(to: nil) == [] && DiagramCatalog.defaultProtocol(for: nil) == nil)
    }

    /// Import (Mermaid and draw.io build their canvases the same way): a shape the importer
    /// maps types its node on every type; a node whose shape names none is a process on a
    /// flowchart and untyped on every other type, so the type's inference still decides it
    /// (a data flow diagram's imported "Customer" stays untyped and reads as an entity).
    /// Expected values written out from the importer before OPN-136.
    @Test func importTypesNodesAsTheOldImporterDid() throws {
        var report = ImportReport(source: "x.mmd", format: "Mermaid")
        let text = """
            flowchart TD
              A([Start]) --> B[Customer]
              B --> C{Ok?}
              C -->|yes| D[(Orders DB)]
              C --> E[/Upload/]
              E --> F(Refund)
            """
        let ic = try MermaidFormat.parse(text, title: "t", report: &report)
        #expect(ic.type == .flowchart)
        let parsed = ["A": "start", "B": "process", "C": "decision", "D": "store", "E": "io", "F": "process"]
        #expect(Self.kinds(ic.root) == parsed)
        for t in Self.types {
            var g = MermaidFormat.Graph()
            g.node("A", "Start", "stadium")
            g.node("B", "Customer")
            g.node("C", "Ok?", "diamond")
            g.node("D", "Orders DB", "cylinder")
            g.node("E", "Upload", "parallelogram")
            g.edges = [("A", "B", "", false), ("B", "C", "", false), ("C", "D", "yes", false), ("C", "E", "", false)]
            let imported = MermaidFormat.graphCanvas(g, title: "t", type: t)
            let customer = t == .flowchart ? "process" : "-"
            let before = ["A": "start", "B": customer, "C": "decision", "D": "store", "E": "io"]
            #expect(Self.kinds(imported.root) == before, "\(t.rawValue)")
        }
        #expect(DiagramDescriptor[.dfd].importKind == nil && NodeTypeSuggester.dfd("Customer") == .entity)
    }

    /// Each topic's kind by its import ref ("-": untyped).
    static func kinds(_ t: ITopic) -> [String: String] {
        var out = [t.ref ?? t.text: t.nodeType?.rawValue ?? "-"]
        for c in t.children { out.merge(kinds(c)) { a, _ in a } }
        return out
    }

    /// NexusInterchange and NexusTheme: Mermaid flavour, PlantUML element, the imported
    /// kind, CSV as threats, an Xmind structure's type, boundary colours, colour modes.
    @Test func exportAndThemeLookupsAnswerAsTheSwitchesDid() {
        for t in Self.types {
            let c = Canvas(id: "c1", title: "", type: t, rootText: "x")
            let flavour: MermaidFormat.Flavour =
                switch t {
                case .sequence: .sequence
                case .flowchart, .architecture, .swimlane, .threatModel, .dfd: .flowchart
                default: .mindmap
                }
            #expect(MermaidFormat.flavour(for: c) == flavour, "\(t.rawValue)")
            let element = DiagramDescriptor[t].export.plantuml ?? "rectangle"
            #expect(element == (t == .architecture ? "component" : "rectangle"), "\(t.rawValue)")
            #expect(DiagramDescriptor[t].importKind == (t == .flowchart ? .process : nil), "\(t.rawValue)")
            for meaning in ["trust", "zone", "region", "group"] {
                var b = Boundary(id: "b1", nodes: [])
                b.meaning = meaning
                let theme = Theme.classic
                let before: RGBA =
                    switch meaning {
                    case "trust": t == .threatModel ? theme.critical : theme.processLine
                    case "zone": theme.critical
                    default: b.isNetwork ? theme.entityLine : theme.ring
                    }
                #expect(b.drawnColor(theme: theme, canvasType: t, canvasDefault: nil) == before, "\(t.rawValue)")
            }
        }
        let modes = KitInventory.checkedIn.colorModes  // OPN-330: mindmap, dfd, architecture, threatModel
        #expect(Theme.classic.colorModes == modes)
        let structures: [LayoutStructure?] = [
            nil, .mindmapBalanced, .mindmapRight, .mindmapLeft, .logicRight, .logicLeft, .braceRight, .braceLeft,
            .orgDown, .treeDown, .treeIndented, .timelineHorizontal, .timelineVertical, .timelineAlternating,
            .timelineWrapped, .fishboneLeft, .fishboneRight, .matrix, .treeTable, .flowDown, .graphRight, .swimlanes,
            .swimlaneColumns, .sequence, "nothing.here",
        ]
        for s in structures {
            let before: DiagramType =
                switch s {
                case .logicLeft?, .logicRight?: .logic
                case .orgDown?: .org
                case .treeIndented?, .treeDown?: .tree
                case .fishboneLeft?, .fishboneRight?: .fishbone
                case .timelineHorizontal?, .timelineVertical?, .timelineAlternating?, .timelineWrapped?: .timeline
                case .treeTable?: .treeTable
                case .braceLeft?, .braceRight?: .brace
                case .matrix?: .matrix
                default: .mindmap
                }
            #expect(XmindFormat.type(for: s) == before, "\(s?.rawValue ?? "nil")")
        }
        #expect(CSVFormat.export(TechSamples.threatModel()).hasPrefix(Stride.csv([]).prefix(20)))
    }

    /// NexusScene: each kind's style layer, decorations and flows on every technical sample,
    /// graph spacing, and how relationships draw.
    @Test func sceneLookupsAnswerAsTheSwitchesDid() {
        let theme = Theme.classic
        for t in Self.types {
            for info in DiagramCatalog.nodeTypes(for: t) + DiagramCatalog.icons where info.style == nil {
                let layer = SceneBuilder.typeLayer(info, diagram: t)
                #expect(layer == Self.layerBefore(info, t), "\(t.rawValue) \(info.id.rawValue)")
            }
            let d = DiagramDescriptor[t]
            #expect(d.relationships.pillLabel == (t == .architecture ? "boxed" : "plain"), "\(t.rawValue)")
            #expect(d.relationships.routedLine == (t == .flowchart ? "flow-vh" : nil), "\(t.rawValue)")
            for structure in [d.structure, .swimlaneColumns, .flowDown] {
                let s = d.spacing(for: structure)
                let down = t == .flowchart || (t == .swimlane && structure == .swimlaneColumns)
                #expect(s.direction == (down ? "down" : "right"), "\(t.rawValue) \(structure.rawValue)")
                #expect(s.rankGap == (down ? 64 : t == .architecture ? 110 : 120), "\(t.rawValue)")
                #expect(s.nodeGap == (t == .flowchart ? 64 : 56), "\(t.rawValue)")
            }
        }
        let builder = SceneBuilder(measurer: NodeMeasurer())
        for c in Self.samples {
            let parents = c.parentMap()
            let numbers = DFDRules.numbers(c)
            let threats = Dictionary(Stride.threats(c).map { ($0.node, $0) }, uniquingKeysWith: { a, _ in a })
            var types: [NodeID: NodeType] = [:]
            for id in c.nodes.keys { types[id] = DiagramCatalog.effectiveType(id, in: c, parents: parents) }
            let env = StyleEnvironment(theme: theme, canvasStyle: c.style)
            for (id, kind) in types {
                guard let info = DiagramCatalog.info(kind, in: c.type) else { continue }
                #expect(
                    SceneBuilder.techDecor(id, info: info, canvas: c, numbers: numbers, threats: threats, env: env)
                        == Self.decorBefore(id, info, c, numbers, threats, theme), "\(c.type.rawValue) \(id)")
            }
            let kind = DiagramDescriptor[c.type].kit?.edgeKinds.first
            for (child, parent) in parents {
                let flow = builder.virtualFlow(
                    parent: parent, child: child, canvas: c, types: types, env: env, kind: kind)
                #expect(
                    flow == Self.flowBefore(parent, child, c, types, theme, kind), "\(c.type.rawValue) \(child)")
            }
        }
    }

    // MARK: The switches, as they were

    static let texts = [
        "Orders DB", "Customer", "Fraud check", "Redis cache", "Kafka events", "Is it valid?", "Done", "Stripe",
        "web app", "S3 bucket", "", "Admin console", "lambda fn",
    ]

    static let architectureWords: [(String, [String])] = [
        ("db", ["db", "database", "postgres", "postgresql", "mysql", "sql", "mongo", "mongodb", "dynamo", "sqlite"]),
        ("cache", ["cache", "redis", "memcached", "sessions"]),
        ("stream", ["kafka", "kinesis", "stream", "streams"]),
        ("queue", ["queue", "rabbitmq", "sqs", "amqp", "events", "order-events"]),
        ("storage", ["s3", "bucket", "blob", "storage", "files"]),
        ("gateway", ["gateway", "gw", "edge-gw", "ingress", "api gateway"]),
        ("lb", ["lb", "alb", "nlb", "balancer", "load balancer"]),
        ("fn", ["lambda", "function", "fn", "functions"]),
        ("container", ["worker", "container", "pod", "docker", "job", "fulfil-worker"]),
        ("cluster", ["cluster", "k8s", "kubernetes"]),
        ("mobile", ["ios", "android", "mobile"]),
        ("client", ["web", "client", "browser", "frontend", "spa", "web app"]),
        ("actor", ["user", "users", "customer", "customers", "admin", "person", "people"]),
        ("saas", ["stripe", "twilio", "saas", "payments", "provider", "third-party", "paypal"]),
        ("monitor", ["monitor", "monitoring", "metrics", "grafana", "datadog", "logging"]),
        ("auth", ["auth", "login", "identity", "sso", "oauth"]),
        ("secret", ["secret", "secrets", "vault", "kms"]),
        ("firewall", ["firewall", "waf"]), ("router", ["router"]), ("switch", ["switch"]),
        ("region", ["region"]), ("cloud", ["cloud"]), ("doc", ["doc", "document", "pdf", "report"]),
        ("host", ["server", "host", "vm", "ec2"]),
    ]

    static func architectureBefore(_ text: String) -> NodeType {
        for (icon, keys) in architectureWords where NodeTypeSuggester.matches(text, keys) {
            return NodeType(rawValue: icon)
        }
        return "service"
    }

    static func suggestBefore(_ text: String, _ type: DiagramType) -> NodeType {
        if type == .architecture { return architectureBefore(text) }
        if let t = DiagramDescriptor[type].kit?.inference?.kind(for: text) { return t }
        return NodeTypeSuggester.dfd(text)
    }

    static func effectiveBefore(_ id: NodeID, _ canvas: Canvas, _ parents: [NodeID: NodeID]) -> NodeType? {
        guard let node = canvas.nodes[id] else { return nil }
        if let t = node.nodeType { return t }
        let isRoot = id == canvas.root
        switch canvas.type {
        case .flowchart, .swimlane:
            if isRoot { return .start }
            let text = node.text.trimmingCharacters(in: .whitespaces)
            if text.hasSuffix("?") { return .decision }
            if node.children.isEmpty, NodeTypeSuggester.looksTerminal(text) { return .end }
            return .process
        case .dfd:
            guard let inference = DiagramKit.package("dfd")?.inference else { return nil }
            return isRoot ? inference.root : inference.kind(for: node.text)
        case .threatModel:
            return isRoot ? nil : NodeTypeSuggester.dfd(node.text)
        case .architecture:
            return isRoot ? nil : architectureBefore(node.text)
        case .sequence:
            guard !isRoot else { return nil }
            return parents[id] == canvas.root ? .participant : nil
        default:
            return nil
        }
    }

    static func strideBefore(_ type: NodeType?) -> [Stride] {
        switch type {
        case .process?: Stride.allCases
        case .store?: [.tampering, .repudiation, .infoDisclosure, .denialOfService]
        case .entity?: [.spoofing, .repudiation]
        default: []
        }
    }

    static func protocolBefore(_ t: NodeType?) -> String? {
        switch t?.rawValue {
        case "db": "SQL · 5432"
        case "cache": "RESP"
        case "queue", "stream": "AMQP"
        case "saas", "client", "actor", "mobile", "gateway", "lb", "storage", "cloud": "HTTPS"
        case "service", "fn", "container", "cluster", "host", "auth", "monitor", "secret": "gRPC"
        default: nil
        }
    }

    static func layerBefore(_ info: NodeTypeInfo, _ diagram: DiagramType) -> TopicStyle {
        var t = TopicStyle()
        t.shape = info.shape
        t.fill = "solid"
        t.borderWidth = 1.5
        t.border = "solid"
        t.shadow = "none"
        t.fontWeight = "medium"
        let look: NodeTypeInfo.Look = diagram == .sequence && info.look == .icon ? .participant : info.look
        switch look {
        case .terminal:
            t.shape = "pill"
            t.fillColor = "ink"
            t.textColor = "canvas"
            t.border = "none"
            t.fontWeight = "semibold"
        case .step, .io:
            t.fillColor = "canvas"
            t.textColor = "ink"
            t.borderColor = "ink2"
            t.cornerRadius = 8
        case .participant:
            t.fillColor = "canvas"
            t.textColor = "ink"
            t.borderColor = "ink"
            t.cornerRadius = 8
            t.borderWidth = 2
            t.fontWeight = "semibold"
        case .decision:
            t.fillColor = "decision"
            t.border = "none"
            t.fontWeight = "semibold"
            t.width = 130
        case .entity:
            t.shape = "rectangle"
            t.fillColor = "entity"
            t.borderColor = "entityLine"
            t.borderWidth = 2
            t.shadow = "hard"
            t.shadowColor = "entityLine"
            t.fontWeight = "semibold"
        case .process:
            t.shape = "pill"
            t.fillColor = "process"
            t.borderColor = "processLine"
            t.borderWidth = 2
        case .store:
            t.shape = "rectangle"
            t.fillColor = "store"
            t.borderColor = "storeLine"
            t.border = "none"
            t.align = "left"
        case .threat:
            t.shape = "rounded"
            t.fillColor = "critical@0.1"
            t.borderColor = "critical"
            t.borderWidth = 2
            t.cornerRadius = 8
        case .mitigation:
            t.shape = "rounded"
            t.fillColor = "#2E8B57@0.1"
            t.borderColor = "#2E8B57"
            t.borderWidth = 2
            t.cornerRadius = 8
        case .asset:
            t.shape = "rounded"
            t.fillColor = "#9B51E0@0.08"
            t.borderColor = "#9B51E0"
            t.borderWidth = 2
            t.cornerRadius = 8
        case .icon:
            t.shape = "rounded"
            t.fillColor = "mainBg"
            t.borderColor = "ink2"
            t.cornerRadius = 4
            t.font = "mono"
            t.align = "left"
            if info.id == "saas" { t.border = "dashed" }
        }
        return t
    }

    static func decorBefore(
        _ id: NodeID, _ info: NodeTypeInfo, _ canvas: Canvas, _ numbers: [NodeID: String],
        _ threats: [NodeID: Stride.Threat], _ t: Theme
    ) -> TechDecor {
        var d = TechDecor()
        switch canvas.type {
        case .flowchart:
            d.caption = info.caption
            d.captionPlacement = info.id == .end ? .below : info.look == .io ? .trailing : .above
            d.tint = t.ink2
        case .swimlane:
            d.tint = t.ink2
        case .dfd, .threatModel:
            switch info.look {
            case .process:
                d.caption = "PROCESS"
                d.kicker = numbers[id]
                d.tint = t.processLine
            case .store:
                d.caption = Loc.t("DATA STORE")
                d.leadText = numbers[id]
                d.accent = t.storeLine
                d.tint = t.storeLine
            case .entity:
                d.caption = Loc.t("EXTERNAL ENTITY")
                d.tint = t.entityLine
            case .threat:
                d.icon = "threat"
                d.tint = t.critical
                if let th = threats[id] {
                    d.badge = String(th.risk.prefix(1))
                    d.badgeColor = th.risk == "High" ? t.critical : th.risk == "Low" ? t.ink2 : t.amber
                }
            case .mitigation:
                d.icon = "mitigation"
                d.tint = RGBA(hex: "#2E8B57")
            case .asset:
                d.icon = "asset"
                d.badge = "ASSET"
                d.tint = RGBA(hex: "#9B51E0")
                d.badgeColor = RGBA(hex: "#9B51E0")
            default:
                break
            }
        case .architecture:
            d.icon = info.icon
            d.kicker = info.caption
            d.tint = t.entityLine
        case .sequence:
            if let icon = info.icon, info.look == .icon {
                d.icon = icon
                d.tint = icon == "db" ? t.storeLine : t.entityLine
            }
        default:
            break
        }
        return d
    }

    static func flowBefore(
        _ parent: NodeID, _ child: NodeID, _ canvas: Canvas, _ types: [NodeID: NodeType], _ t: Theme,
        _ kind: DiagramTypePackage.EdgeKind?
    ) -> SceneRelationship {
        let node = canvas.nodes[child]
        var r = Relationship(id: FlowGraph.treeFlowID(child), from: parent, to: child, label: node?.edgeLabel ?? "")
        r.dash = "solid"
        r.width = 1.5
        r.ends = ["none", "filled-arrow"]
        r.labelStyle = "plain"
        var color = t.arrow
        if let kind {
            kind.apply(to: &r)
            r.color = color.hex
            return SceneRelationship(relationship: r, color: color, isVirtual: true)
        }
        switch canvas.type {
        case .flowchart:
            r.line = types[parent] == .decision ? "flow-hv" : "flow-vh"
            if types[parent] == .decision { r.labelPosition = "start" }
        case .swimlane:
            r.line = "elbow"
            let lane: (NodeID) -> String? = { canvas.nodes[$0]?.lane }
            if r.label.isEmpty, let a = lane(parent), let b = lane(child), a != b { r.label = "HAND-OFF" }
        case .architecture:
            r.line = "elbow"
            r.labelStyle = "boxed"
            if types[child] == "saas" { r.dash = "dashed" }
        case .threatModel:
            r.line = "elbow"
            switch types[child] {
            case .threat?:
                r.from = .topic(child)
                r.to = .topic(parent)
                r.dash = "dashed"
                color = t.critical
                r.line = "curved"
            case .mitigation?:
                r.ends = ["none", "none"]
                color = RGBA(hex: "#2E8B57")
                r.line = "straight"
            case .asset?:
                r.ends = ["none", "none"]
                r.dash = "dotted"
                color = RGBA(hex: "#9B51E0")
                r.line = "straight"
            default:
                break
            }
        default:
            r.line = "elbow"
        }
        r.color = color.hex
        return SceneRelationship(relationship: r, color: color, isVirtual: true)
    }
}
