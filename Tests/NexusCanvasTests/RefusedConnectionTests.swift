import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusScene

/// OPN-320: a connection a type's package refuses is flagged on the canvas, with the
/// package's reason, for any type: not only one whose rule provider is code.
@MainActor
@Suite struct RefusedConnectionTests {
    /// The entity relationship type in `KitFixtures/testErd` is only its package: its
    /// connection table refuses lookup to lookup, and it names no rule provider.
    static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "KitFixtures/testErd")

    static let env = StyleEnvironment(theme: .classic, canvasStyle: CanvasStyle())

    /// Orders' two lookups point at each other twice: a relationship, and a tree edge.
    static func shop(_ type: DiagramType) -> Canvas {
        TechSamples.canvas("Shop", type: type, root: "Schema") { e, root in
            let customers = try TechSamples.add(&e, root, "Customers")
            let orders = try TechSamples.add(&e, customers, "Orders", label: "places")
            let status = try TechSamples.add(&e, orders, "Order status", label: "has")
            let payment = try TechSamples.add(&e, orders, "Payment type", label: "paid by")
            try TechSamples.add(&e, status, "Status category", label: "grouped by")
            TechSamples.link(&e, status, payment, "")
        }
    }

    @Test func aPackageOnlyTypesRefusedConnectionsAreFlagged() throws {
        let p = try DiagramKit.load(folder: Self.fixture)
        #expect(p.rules == nil, "no rule provider written in code")
        try DiagramKit.withTypes([p]) {
            let c = Self.shop(p.type)
            let byText = Dictionary(uniqueKeysWithValues: c.nodes.map { ($0.value.text, $0.key) })
            let link = try #require(c.relationships.first).id
            let edge = FlowGraph.treeFlowID(try #require(byText["Status category"]))
            let refused: Set = [link, edge]

            let scene = SceneBuilder(measurer: NodeMeasurer()).build(c, env: Self.env)
            // Flagged as the data flow diagram's are: red, dashed, the "!" chip.
            let flagged = scene.relationships.filter(\.flagged)
            #expect(Set(flagged.map(\.relationship.id)) == refused)
            for r in flagged {
                #expect(r.relationship.dash == "dashed")
                #expect(r.color == Self.env.theme.critical)
            }
            // The allowed flows (table to table, table to lookup) aren't.
            #expect(scene.relationships.filter(\.isVirtual).count == 4)
            #expect(scene.relationships.filter { !$0.flagged }.allSatisfy { $0.relationship.dash != "dashed" })
            // With the package's reason, and its ends.
            #expect(Set(scene.refusals.map(\.flow)) == refused)
            #expect(scene.refusals.allSatisfy { $0.why == "Lookups don’t point at each other." })
            let r = try #require(scene.refusals.first { $0.flow == link })
            #expect(r.from == byText["Order status"] && r.to == byText["Payment type"])
            #expect(scene.violations.isEmpty, "no rule provider ran")

            // A refusal the canvas ignores isn't flagged.
            var ignoring = c
            ignoring.diagram.ignoredRules = [ConnectionRules.Refusal.id(flow: link)]
            let quieter = SceneBuilder(measurer: NodeMeasurer()).build(ignoring, env: Self.env)
            #expect(quieter.relationships.filter(\.flagged).map(\.relationship.id) == [edge])
        }
    }

    /// A hierarchy type (`KitFixtures/testCrew`, not technical) whose package still lists
    /// kinds and refuses contractor to contractor. Its tree edges are branch lines, not flows.
    static let crewFixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "KitFixtures/testCrew")

    @Test func aHierarchyTypesRefusedConnectionsAreFlagged() throws {
        let p = try DiagramKit.load(folder: Self.crewFixture)
        #expect(!p.technical && p.rules == nil)
        try DiagramKit.withTypes([p]) {
            let c = TechSamples.canvas("Crew", type: p.type, root: "Crew") { e, root in
                let lead = try TechSamples.add(&e, root, "Studio lead")
                let agency = try TechSamples.add(&e, lead, "Agency contractor")
                try TechSamples.add(&e, agency, "Freelance contractor")
                let copy = try TechSamples.add(&e, root, "Copy contractor")
                TechSamples.link(&e, copy, agency, "")
                TechSamples.link(&e, lead, copy, "")
            }
            let byText = Dictionary(uniqueKeysWithValues: c.nodes.map { ($0.value.text, $0.key) })
            let refusedLink = try #require(c.relationships.first).id
            let freelance = try #require(byText["Freelance contractor"])
            let refused: Set = [refusedLink, FlowGraph.treeFlowID(freelance)]

            let scene = SceneBuilder(measurer: NodeMeasurer()).build(c, env: Self.env)
            #expect(Set(scene.refusals.map(\.flow)) == refused)
            #expect(scene.refusals.allSatisfy { $0.why == "Contractors don’t manage contractors." })
            // The refused relationship is flagged as on a technical type; the allowed one isn't.
            let flagged = scene.relationships.filter(\.flagged)
            #expect(flagged.map(\.relationship.id) == [refusedLink])
            #expect(flagged.allSatisfy { $0.color == Self.env.theme.critical && $0.relationship.dash == "dashed" })
            // The refused tree edge is a branch line here: red and dashed, the others not.
            let edge = try #require(scene.edges.first { $0.child == freelance })
            #expect(edge.line.color == Self.env.theme.critical && edge.line.dash == "dashed")
            #expect(scene.edges.filter { $0.child != freelance }.allSatisfy { $0.line.dash != "dashed" })

            // Under a tapered theme a branch is filled, not stroked, so it can't be dashed (the
            // renderer and the SVG export drop the dash): the refused one isn't tapered.
            var theme = Self.env.theme
            theme.lineTaper = true
            let tapered = SceneBuilder(measurer: NodeMeasurer())
                .build(c, env: StyleEnvironment(theme: theme, canvasStyle: CanvasStyle()))
            let refusedBranch = try #require(tapered.edges.first { $0.child == freelance })
            #expect(!refusedBranch.line.taper && refusedBranch.line.dash == "dashed")
            #expect(tapered.edges.filter { $0.child != freelance }.allSatisfy { $0.line.taper })
        }
    }

    /// The data flow rules report refused connections themselves (with their fixes), so the
    /// generic check leaves the DFD and the threat model alone: each flow is flagged once.
    @Test func theDataFlowDiagramIsFlaggedOnce() throws {
        #expect(DFDRules.refusalCheck.map(DFDRules.checkIDs.contains) == true)
        for c in [TechSamples.dfd(), TechSamples.threatModel()] {
            #expect(ConnectionRules.check(c).isEmpty, "\(c.type.rawValue)")
            let scene = SceneBuilder(measurer: NodeMeasurer()).build(c, env: Self.env)
            #expect(scene.refusals.isEmpty, "\(c.type.rawValue)")
            let errors = Set(
                scene.violations.filter { $0.severity == .error }.compactMap { v -> String? in
                    if case .flow(let f) = v.subject { f } else { nil }
                })
            #expect(Set(scene.relationships.filter(\.flagged).map(\.relationship.id)) == errors)
        }
        // The DFD sample's one refused flow (customer to orders) is the provider's, once.
        let dfd = SceneBuilder(measurer: NodeMeasurer()).build(TechSamples.dfd(), env: Self.env)
        let receipt = try #require(TechSamples.dfd().relationships.first { $0.label == "receipt" }).id
        #expect(dfd.violations.filter { $0.id == "touchesProcess:\(receipt)" }.count == 1)
    }

    /// Outside a technical type nothing is checked.
    @Test func typesWithoutAConnectionTableAreNotChecked() {
        #expect(ConnectionRules.check(TechSamples.architecture()).isEmpty)
        #expect(ConnectionRules.check(TechSamples.flowchart()).isEmpty)
    }
}
