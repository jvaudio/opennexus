import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// OPN-327: what a package's code can return or check is held to what the package format
/// says. Inference providers return exactly the kinds they list; a type leaves out edge kinds
/// only by saying its drawing draws its flows (`drawingDrawsFlows`); a refused connection names
/// only kinds its rules see.
@MainActor @Suite struct KitKindCheckTests {
    // MARK: Inference providers return what they list

    /// Topic texts a provider might read differently: blank, a question, an ending, both,
    /// punctuation only, and text from other scripts.
    static let texts = [
        "", "   ", "?", "Done", "done", "Done?", "Is it done?", "Stop", "Exit", "Refunded", "Finish now",
        "Process the order", "End of line", "Ending", "Weekend?", "Ünïcødé ✓", "注文を処理する", "Client", "Database",
        "int id PK",  // an entity relationship diagram's primary key column (OPN-139)
        "Customer", "Payment queue", "Web app\n[React]",  // a C4 diagram's person, queue and container (OPN-141)
    ]

    /// Canvases made for the corpus: each text as the root, as a leaf under the root, as a
    /// branch under the root, as a leaf one level further down, and as a floating topic.
    static func generated() -> [Canvas] {
        texts.flatMap { text in
            [
                TechSamples.canvas("root", type: .mindmap, root: text) { _, _ in },
                TechSamples.canvas("leaf", type: .mindmap, root: "Start") { e, root in
                    try TechSamples.add(&e, root, text)
                },
                TechSamples.canvas("branch", type: .mindmap, root: "Start") { e, root in
                    let n = try TechSamples.add(&e, root, text)
                    try TechSamples.add(&e, n, "Next")
                },
                TechSamples.canvas("deep", type: .mindmap, root: "Start") { e, root in
                    let n = try TechSamples.add(&e, root, "Step")
                    try TechSamples.add(&e, n, text)
                },
                TechSamples.canvas("floating", type: .mindmap, root: "Start") { e, _ in
                    _ = e.addFloating(at: CanvasPoint(x: 400, y: 0), text: text)
                },
            ]
        }
    }

    /// Every built-in starter, every technical sample and the generated canvases.
    static func corpus() -> [Canvas] {
        KitLookupTests.samples + StarterLibrary.all.flatMap { $0.document().canvases.values } + generated()
    }

    /// Runs `provider` over every topic of `corpus`, untyped, read as every registered type:
    /// the kinds it returned that it doesn't list, and the kinds it lists but never returned.
    static func mismatch(
        _ provider: DiagramInferenceProvider, over corpus: [Canvas]
    ) -> (unlisted: Set<NodeType>, neverReturned: Set<NodeType>) {
        var returned: Set<NodeType> = []
        for sample in corpus {
            var c = sample
            for id in c.nodes.keys { c.nodes[id]?.nodeType = nil }
            let parents = c.parentMap()
            for d in DiagramDescriptor.all {
                c.type = d.type
                for (id, node) in c.nodes {
                    if let k = provider.kind(id, node, c, parents) { returned.insert(k) }
                    if let k = provider.kind(id, node, c, nil) { returned.insert(k) }
                }
            }
        }
        let listed = Set(provider.kinds)
        return (returned.subtracting(listed), listed.subtracting(returned))
    }

    /// Every registered provider, whether or not a built-in type names it, returns exactly the
    /// kinds it lists over the corpus: none it doesn't list (a package without that kind would
    /// load and then draw a kind it doesn't have), and every one it lists (else a package is
    /// made to carry a kind for nothing).
    @Test func everyInferenceProviderReturnsExactlyItsKinds() {
        let corpus = Self.corpus()
        #expect(!DiagramKit.inferenceProviders.isEmpty)
        for provider in DiagramKit.inferenceProviders {
            let m = Self.mismatch(provider, over: corpus)
            #expect(m.unlisted.isEmpty, "\(provider.id) returns kinds it doesn't list: \(m.unlisted)")
            #expect(m.neverReturned.isEmpty, "\(provider.id) lists kinds it never returns: \(m.neverReturned)")
        }
    }

    /// The check catches a provider whose list and code disagree either way.
    @Test func aProviderWhoseListIsWrongIsCaught() {
        let corpus = Self.corpus()
        let short = DiagramInferenceProvider(id: "short", kinds: [.start, .decision, .process]) {
            id, node, canvas, parents in DiagramInferenceProvider.flow.kind(id, node, canvas, parents)
        }
        #expect(Self.mismatch(short, over: corpus).unlisted == [.end])
        let long = DiagramInferenceProvider(id: "long", kinds: [.participant, .store]) {
            id, node, canvas, parents in DiagramInferenceProvider.participants.kind(id, node, canvas, parents)
        }
        #expect(Self.mismatch(long, over: corpus).neverReturned == [.store])
    }

    // MARK: A drawing draws a type's flows only when the package says so

    static let edge = "a technical type needs an edge kind for its flows"
    /// The built-in technical types with no edge kinds, lifelines aside: a type joins by its
    /// package (OPN-353).
    static let flowTypes = DiagramKit.builtIns.filter {
        $0.technical && $0.edgeKinds.isEmpty && $0.layout.structure.family != DiagramDescriptor.lifelineFamily
    }.map(\.id).sorted()

    /// The built-in types without edge kinds say their drawing draws their flows, and only
    /// they do; each still loads.
    @Test func theFlowTypesSayTheirDrawingDrawsTheirFlows() throws {
        let saying = DiagramKit.builtIns.filter(\.drawingDrawsFlows).map(\.id).sorted()
        #expect(saying == Self.flowTypes)
        // The first four draw with the drawing of their own name; a later type may name any that
        // draws flows.
        let first = ["architecture", "flowchart", "swimlane", "threatModel"]
        #expect(Set(first).isSubset(of: Self.flowTypes))
        for id in Self.flowTypes {
            let p = try #require(DiagramKit.package(id))
            #expect(p.edgeKinds.isEmpty && p.drawing.map(DiagramKit.flowDrawingIDs.contains) == true, "\(id)")
            if first.contains(id) { #expect(p.drawing == id, "\(id)") }
            #expect(try ArchitectureSequencePackageTests.problems(id) { _ in } == [], "\(id) as shipped")
        }
    }

    /// Naming a flow drawing no longer stands in for an edge kind: without the key the type is
    /// refused for want of one, as a pack naming the drawing only for its look would be.
    @Test func aFlowDrawingWithoutTheKeyNeedsAnEdgeKind() throws {
        for id in Self.flowTypes {
            let problems = try ArchitectureSequencePackageTests.problems(id) {
                $0.removeValue(forKey: "drawingDrawsFlows")
            }
            #expect(problems == [Self.edge], "\(id)")
        }
        // The data flow diagram names a drawing with no flow code and has its edge kind.
        let dfd = try ArchitectureSequencePackageTests.problems("dfd") { $0["drawing"] = "flowchart" }
        #expect(dfd == [], "a pack may name a flow drawing for its look and keep its edge kinds")
    }

    /// The key needs a technical type, a drawing that draws flows and no edge kinds.
    @Test func theKeyNeedsWhatItSays() throws {
        let drawing =
            "drawingDrawsFlows needs a drawing that draws flows (architecture, flowchart, swimlane or threatModel)"
        let flowchart = { change in try ArchitectureSequencePackageTests.problems("flowchart", change) }
        #expect(try flowchart { $0["drawing"] = "dataFlow" } == [drawing])
        #expect(try flowchart { $0.removeValue(forKey: "drawing") } == [drawing])
        let dfd = try ArchitectureSequencePackageTests.problems("dfd") {
            $0["drawing"] = "flowchart"
            $0["drawingDrawsFlows"] = true
        }
        #expect(dfd == ["a type whose drawing draws its flows has no edge kinds"])
        let notTechnical = try ArchitectureSequencePackageTests.problems("mindmap") {
            $0["drawing"] = "flowchart"
            $0["drawingDrawsFlows"] = true
        }
        #expect(notTechnical == ["only a technical type’s drawing draws its flows"])
        #expect(try flowchart { $0["drawingDrawsFlows"] = false } == [Self.edge])
        #expect(try flowchart { $0["drawingDrawsFlows"] = "yes" }.count == 1, "a boolean")
    }

    /// The schema says what the loader says.
    @Test func theSchemaAgrees() throws {
        let v = try DiagramKitPackageTests.validator("diagram-type.schema.json")
        func valid(_ id: String, _ change: (inout [String: JSONValue]) -> Void) throws -> Bool {
            let m = try CanonicalJSON.parse(
                Data(contentsOf: ArchitectureSequencePackageTests.types.appending(path: "\(id)/type.json")))
            var o = m.objectValue ?? [:]
            change(&o)
            return v.validate(.object(o)).isEmpty
        }
        for id in Self.flowTypes {
            #expect(try valid(id) { _ in }, "\(id) as shipped")
            #expect(try !valid(id) { $0.removeValue(forKey: "drawingDrawsFlows") }, "\(id) without the key")
            #expect(try !valid(id) { $0["drawing"] = "dataFlow" }, "\(id) with a drawing that draws no flows")
        }
        #expect(try valid("dfd") { $0["drawing"] = "flowchart" }, "a flow drawing for its look")
        #expect(
            try !valid("dfd") {
                $0["drawing"] = "flowchart"
                $0["drawingDrawsFlows"] = true
            }, "the key with edge kinds")
        #expect(
            try !valid("mindmap") {
                $0["drawing"] = "flowchart"
                $0["drawingDrawsFlows"] = true
            }, "the key on a type that isn't technical")
        #expect(try valid("sequence") { _ in }, "lifelines need neither")
    }

    // MARK: Refused connections name kinds the rules see

    /// The threat model without `entity` among the kinds its rules see would never flag a flow
    /// between an entity and a store: the loader refuses it and says which kind.
    @Test func aRefusalTheRulesCantSeeIsRefused() throws {
        let unseen = { (k: String) in
            "a refused connection names “\(k)”, which isn’t among the kinds the rules see, so it would never be flagged"
        }
        #expect(ThreatModelPackageTests.refusals { $0["kinds"] = ["process", "store"] } == [unseen("entity")])
        // A wildcard refusal names no kind; the data flow diagram's rules see every kind.
        #expect(try ArchitectureSequencePackageTests.problems("dfd") { _ in } == [])
        let wildcardOnly = try ArchitectureSequencePackageTests.problems("threatModel") { m in
            m["connections"] = [
                ["allowed": true, "from": "process"], ["allowed": true, "to": "process"],
                ["allowed": false, "why": "Entities exchange data through a process."],
            ]
            var rules = m["rules"]?.objectValue ?? [:]
            rules["kinds"] = ["process", "store"]
            m["rules"] = .object(rules)
        }
        #expect(wildcardOnly == [])
    }
}
