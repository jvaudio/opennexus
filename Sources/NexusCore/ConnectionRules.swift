#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// The connection table's own check (OPN-320): every flow whose kinds a type's package
/// refuses, with the package's reason, for any type and without code of the type's own. A
/// type whose rules name a provider that reports refused connections itself
/// (`DiagramRuleProvider.refusalCheck`, the data flow rules) is left to that provider, so a
/// flow is never flagged twice.
public enum ConnectionRules {
    public struct Refusal: Sendable, Equatable, Identifiable {
        /// Stable across edits, as a rule violation's is: what `diagram.ignoredRules` holds.
        public var id: String { Self.id(flow: flow) }
        /// The flow's id: `t:<child>` for a tree edge, the relationship's otherwise.
        public var flow: String
        public var from: NodeID
        public var to: NodeID
        /// The package's reason, localised.
        public var why: String

        public static func id(flow: String) -> String { "refused:\(flow)" }
    }

    /// The canvas's refused flows, in the order `FlowGraph` lists them. `types`: each topic's
    /// effective kind, when the caller has them (the scene does).
    public static func check(_ canvas: Canvas, types: [NodeID: NodeType]? = nil) -> [Refusal] {
        guard let kit = DiagramDescriptor[canvas.type].kit, kit.connections.contains(where: { !$0.allowed })
        else { return [] }
        if let provider = kit.rules?.provider,
            DiagramKit.ruleProviders.first(where: { $0.id == provider })?.refusalCheck != nil
        {
            return []
        }
        // The kinds the package's rules see (`rules.kinds`), else every kind it has.
        let seen = Set(kit.rules?.kinds ?? kit.nodeKinds.map(\.id))
        let ignored = Set(canvas.diagram.ignoredRules)
        let g = FlowGraph(canvas, types: types)
        return g.flows.compactMap { f in
            guard let a = g.types[f.from], let b = g.types[f.to], seen.contains(a), seen.contains(b),
                let why = kit.refusal(from: a, to: b), !ignored.contains(Refusal.id(flow: f.id))
            else { return nil }
            return Refusal(flow: f.id, from: f.from, to: f.to, why: CoreText.t(why))
        }
    }
}
