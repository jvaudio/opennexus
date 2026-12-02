import Foundation
import Testing

@testable import NexusCore

private func node(_ c: Canvas, _ text: String) -> NodeID { c.nodes.first { $0.value.text == text }!.key }

/// One rule provider, two packages (OPN-136 stage C, batch 4): the data flow rules, numbering
/// and levels serve the data flow diagram and the threat model, each from its own package. The
/// provider serves the package of the canvas's own type (`DiagramDescriptor[type].ruleSource`).
/// The expected values are the literals of `DFDRuleTests` and
/// `DiagramKitTests.dataFlowRulesComeFromThePackage` as they stood on `next/0.6` at 6f61477,
/// before the threat model had a package: written out, not taken from the code under test.
@Suite struct ThreatModelRuleTests {
    /// The artboard's violation, as `DFDRuleTests.artboardViolationIsFound` words it.
    static let receipt =
        "“receipt” goes from Customer straight to D1 Orders. " + "Entities can’t write to stores directly."

    /// The artboard's checkout flow, as a data flow diagram or as a threat model.
    static func checkout(_ type: DiagramType, threats: Bool = false) -> Canvas {
        var c = checkoutDFD()
        c.type = type
        guard threats else { return c }
        var undo = UndoStack()
        c.edit("Threats", undo: &undo) { e in
            let auth = node(e.canvas, "Authorize payment")
            let t = try! e.addThreat(on: auth, category: .spoofing, title: "Forged provider callback", risk: "High")
            let m = try! e.addChild(of: t, text: "Mutual TLS")
            e.update(m) { $0.nodeType = .mitigation }
            let asset = try! e.addChild(of: node(e.canvas, "Customer"), text: "Cardholder data")
            e.update(asset) { $0.nodeType = .asset }
        }
        return c
    }

    /// The same content gets the same rule results on both types, and the ones it got before.
    @Test func aThreatModelAndADataFlowWithTheSameContentGetTheSameResults() throws {
        let severities: [DiagramTypePackage.Rules.Severity?] = [.error, .error, .error, .warning, .error]
        for type in [DiagramType.dfd, .threatModel] {
            let rules = try #require(DiagramDescriptor[type].ruleSource?.rules)
            #expect(rules.provider == "dfd", "\(type.rawValue)")
            #expect(DFDRules.Rule.allCases.map { rules.severity(of: $0.rawValue) } == severities, "\(type.rawValue)")
            // Threats, mitigations and assets are drawn on a threat model, and never checked: on
            // either type they add no violation and take no number.
            for withThreats in [false, true] {
                let c = Self.checkout(type, threats: withThreats)
                let what = "\(type.rawValue)\(withThreats ? " with threats" : "")"
                let v = DFDRules.check(c)
                #expect(v.map(\.rule) == [.touchesProcess], "\(what)")
                let r = try #require(v.first)
                #expect(r.severity == .error && r.title == "A data flow must touch a process", "\(what)")
                #expect(r.detail == Self.receipt, "\(what)")
                #expect(r.fixes.first == .insertProcess(flow: c.relationships[2].id), "\(what)")
                #expect(
                    r.fixes.contains(.rerouteVia(flow: c.relationships[2].id, process: node(c, "Place order"))),
                    "\(what)")
                let summary = DFDRules.summary(v)
                #expect(summary[0].text == "1 flow skips a process" && !summary[0].ok, "\(what)")
                #expect(summary[1].text == "Stores all written" && summary[1].ok, "\(what)")
                let numbers = DFDRules.numbers(c)
                #expect(numbers[node(c, "Authorize payment")] == "2.0", "\(what)")
                #expect(numbers[node(c, "Orders")] == "D1", "\(what)")
                #expect(numbers[node(c, "Card tokens")] == "D2", "\(what)")
                #expect(numbers[node(c, "Fulfil order")] == "3.0", "\(what)")
                #expect(numbers.count == 5, "\(what): three processes and two stores")
            }
            // An unlabelled flow is a warning.
            var unlabelled = Self.checkout(type)
            var undo = UndoStack()
            unlabelled.edit("x", undo: &undo) { e in
                let r = e.canvas.relationships[0].id
                e.updateRelationship(r) { $0.label = "" }
            }
            #expect(
                DFDRules.check(unlabelled).filter { $0.rule == .labelled }.map(\.severity) == [.warning],
                "\(type.rawValue)")
        }
        // The other types run no data flow rules.
        for t in [DiagramType.mindmap, .flowchart, .architecture, .sequence] {
            #expect(DFDRules.check(Self.checkout(t)).isEmpty, "\(t.rawValue)")
        }
    }

    /// Levels balance on a threat model as on a data flow diagram (`DFDRuleTests.levelsBalance`).
    @Test func levelsBalanceOnBothTypes() {
        for type in [DiagramType.dfd, .threatModel] {
            var parent = Self.checkout(type)
            var child = Canvas(id: "c2", title: "2.0 Authorize payment", type: type, rootText: "Authorize payment")
            var undo = UndoStack()
            let auth = node(parent, "Authorize payment")
            parent.edit("Link", undo: &undo) { $0.update(auth) { $0.subCanvas = "c2" } }
            child.edit("Seed", undo: &undo) { e in
                let place = try! e.addChild(of: e.canvas.root, text: "Place order")
                e.update(place) { $0.nodeType = .entity }
                let check = try! e.addChild(of: place, text: "Check card")
                e.update(check) {
                    $0.nodeType = .process
                    $0.edgeLabel = "payment req"
                }
            }
            let unbalanced = DFDRules.check(parent) { $0 == "c2" ? child : nil }
            #expect(unbalanced.contains { $0.rule == .levelsBalanced }, "\(type.rawValue)")
        }
    }
}
