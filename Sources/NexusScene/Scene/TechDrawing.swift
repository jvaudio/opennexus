import CoreGraphics
import Foundation
import NexusCore
import NexusTheme

/// Drawing code a technical type names by id (`DiagramDescriptor.drawing`, a package's
/// `drawing`; OPN-136): the decorations on its typed nodes and, for a type without an edge
/// kind, how its tree edges draw as flows. The scene looks the code up by name and never by
/// type, so a new type picks existing code in its package, and new code is added here and
/// named in `DiagramKit.drawingIDs` (a test holds the two lists together).
package struct TechDrawing {
    /// Decorations for one typed node: its id, its kind, the canvas's process and store
    /// numbers and its threats, by node.
    package typealias Decor =
        @MainActor (
            _ id: NodeID, _ info: NodeTypeInfo, _ numbers: [NodeID: String], _ threats: [NodeID: Stride.Threat],
            _ theme: Theme
        ) -> TechDecor
    /// Draws the tree edge from `parent` to `child` as a flow, over the default (elbow,
    /// solid, filled arrow, plain label, the theme's arrow colour).
    package typealias Flow =
        @MainActor (
            _ r: inout Relationship, _ color: inout RGBA, _ parent: NodeID, _ child: NodeID, _ canvas: Canvas,
            _ types: [NodeID: NodeType], _ theme: Theme
        ) -> Void

    package var decor: Decor
    package var flow: Flow?
}

extension SceneBuilder {
    /// The drawing code by name. Its keys are `DiagramKit.drawingIDs`.
    @MainActor package static let drawings: [String: TechDrawing] = [
        "flowchart": TechDrawing(decor: SceneBuilder.flowchartDecor, flow: SceneBuilder.flowchartFlow),
        "swimlane": TechDrawing(decor: SceneBuilder.swimlaneDecor, flow: SceneBuilder.swimlaneFlow),
        "dataFlow": TechDrawing(decor: SceneBuilder.dataFlowDecor, flow: nil),
        "threatModel": TechDrawing(decor: SceneBuilder.dataFlowDecor, flow: SceneBuilder.threatModelFlow),
        "architecture": TechDrawing(decor: SceneBuilder.architectureDecor, flow: SceneBuilder.architectureFlow),
        "sequence": TechDrawing(decor: SceneBuilder.sequenceDecor, flow: nil),
        "classDiagram": TechDrawing(decor: SceneBuilder.classDiagramDecor, flow: nil),
    ]

    // MARK: Decorations

    /// Captions keep clear of the arriving flow: END under the terminal, I/O and DOCUMENT
    /// beside the slanted shape (artboard 19).
    static func flowchartDecor(
        _ id: NodeID, _ info: NodeTypeInfo, _ numbers: [NodeID: String], _ threats: [NodeID: Stride.Threat],
        _ t: Theme
    ) -> TechDecor {
        var d = TechDecor()
        d.caption = Loc.t(info.caption)
        d.captionPlacement = info.id == .end ? .below : info.look == .io ? .trailing : .above
        d.tint = t.ink2
        return d
    }

    /// Swimlane steps have no captions.
    static func swimlaneDecor(
        _ id: NodeID, _ info: NodeTypeInfo, _ numbers: [NodeID: String], _ threats: [NodeID: Stride.Threat],
        _ t: Theme
    ) -> TechDecor {
        var d = TechDecor()
        d.tint = t.ink2
        return d
    }

    /// Data flow elements (numbered processes and stores) and, on a threat model, threats with
    /// their risk, mitigations and assets (artboards 20, 21).
    static func dataFlowDecor(
        _ id: NodeID, _ info: NodeTypeInfo, _ numbers: [NodeID: String], _ threats: [NodeID: Stride.Threat],
        _ t: Theme
    ) -> TechDecor {
        var d = TechDecor()
        switch info.look {
        case .process:
            d.caption = Loc.t("PROCESS")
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
        return d
    }

    /// The icon, and the caption as a kicker inside the node (artboard 22).
    static func architectureDecor(
        _ id: NodeID, _ info: NodeTypeInfo, _ numbers: [NodeID: String], _ threats: [NodeID: Stride.Threat],
        _ t: Theme
    ) -> TechDecor {
        var d = TechDecor()
        d.icon = info.icon
        d.kicker = Loc.t(info.caption)
        d.tint = t.entityLine
        return d
    }

    /// Participants drawn from icons keep their icon (artboard 23).
    static func sequenceDecor(
        _ id: NodeID, _ info: NodeTypeInfo, _ numbers: [NodeID: String], _ threats: [NodeID: Stride.Threat],
        _ t: Theme
    ) -> TechDecor {
        var d = TechDecor()
        if let icon = info.icon, info.look == .icon {
            d.icon = icon
            d.tint = icon == "db" ? t.storeLine : t.entityLine
        }
        return d
    }

    /// A class's stereotype over its name: «interface», «abstract», «enumeration» (OPN-138).
    /// UML keywords, not translated. A plain class and its members have none.
    static func classDiagramDecor(
        _ id: NodeID, _ info: NodeTypeInfo, _ numbers: [NodeID: String], _ threats: [NodeID: Stride.Threat],
        _ t: Theme
    ) -> TechDecor {
        var d = TechDecor()
        d.kicker = classStereotypes[info.id.rawValue]
        d.tint = t.ink2
        return d
    }

    /// The class diagram's stereotypes by kind.
    package static let classStereotypes = [
        "interface": "«interface»", "abstract": "«abstract»", "enum": "«enumeration»",
    ]

    // MARK: Flows

    /// A decision's branches leave sideways, labelled at their start.
    static func flowchartFlow(
        _ r: inout Relationship, _ color: inout RGBA, _ parent: NodeID, _ child: NodeID, _ canvas: Canvas,
        _ types: [NodeID: NodeType], _ t: Theme
    ) {
        r.line = types[parent] == .decision ? "flow-hv" : "flow-vh"
        if types[parent] == .decision { r.labelPosition = "start" }
    }

    /// A flow between lanes is a hand-off.
    static func swimlaneFlow(
        _ r: inout Relationship, _ color: inout RGBA, _ parent: NodeID, _ child: NodeID, _ canvas: Canvas,
        _ types: [NodeID: NodeType], _ t: Theme
    ) {
        let lane: (NodeID) -> String? = { canvas.nodes[$0]?.lane }
        if r.label.isEmpty, let a = lane(parent), let b = lane(child), a != b { r.label = "HAND-OFF" }
    }

    /// Boxed protocol labels; calls leaving the system for a third-party service are dashed
    /// (artboard 22).
    static func architectureFlow(
        _ r: inout Relationship, _ color: inout RGBA, _ parent: NodeID, _ child: NodeID, _ canvas: Canvas,
        _ types: [NodeID: NodeType], _ t: Theme
    ) {
        r.labelStyle = "boxed"
        if types[child] == "saas" { r.dash = "dashed" }
    }

    /// Threats, mitigations and assets hang off their element in their own lines (artboard 21).
    static func threatModelFlow(
        _ r: inout Relationship, _ color: inout RGBA, _ parent: NodeID, _ child: NodeID, _ canvas: Canvas,
        _ types: [NodeID: NodeType], _ t: Theme
    ) {
        switch types[child] {
        case .threat?:
            // A threat points at the element it threatens.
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
    }
}
