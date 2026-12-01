import CoreGraphics
import Foundation
import NexusCore
import NexusLayout
import NexusTheme

/// Technical canvases (artboards 19–23): node-type looks, graph and sequence layouts,
/// tree edges as flows, and structure decor.
extension SceneBuilder {
    /// The style layer a node type adds under the topic's own style: a kit type's kind
    /// brings its own (its package's `nodeKinds[].style`), the rest are drawn by look.
    package static func typeLayer(_ info: NodeTypeInfo, diagram: DiagramType) -> TopicStyle {
        if let style = info.style { return style }
        var t = TopicStyle()
        t.shape = info.shape
        t.fill = "solid"
        t.borderWidth = 1.5
        t.border = "solid"
        t.shadow = "none"
        t.fontWeight = "medium"
        // A sequence draws every participant alike, an icon type only adding its icon
        // (artboard 23).
        let look: NodeTypeInfo.Look = diagram == .sequence && info.look == .icon ? .participant : info.look
        switch look {
        case .terminal:
            t.shape = "pill"
            t.fillColor = "ink"
            t.textColor = "canvas"
            t.border = "none"
            t.fontWeight = "semibold"
        case .step, .io:
            // Steps are rounded, outlined in the secondary ink (artboard 19).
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
            // A question wraps onto two lines in a compact diamond rather than one wide, flat
            // one ("Account / exists?", artboard 19), wide enough that no word breaks.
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
            // Violet, as artboard 21 draws assets: teal is the AI colour.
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
            // A third-party service sits outside the system: dashed (artboard 22).
            if info.id == "saas" { t.border = "dashed" }
        }
        return t
    }

    /// The root as the diagram's title (DFD, threat model, architecture, sequence).
    package static let titleLayer: TopicStyle = {
        var t = TopicStyle()
        t.shape = "text"
        t.fill = "none"
        t.border = "none"
        t.shadow = "none"
        t.fontSize = 20
        t.fontWeight = "bold"
        t.textColor = "ink"
        t.align = "left"
        return t
    }()

    /// Decorations for one typed node.
    package static func techDecor(
        _ id: NodeID, info: NodeTypeInfo, canvas: Canvas, numbers: [NodeID: String],
        threats: [NodeID: Stride.Threat], env: StyleEnvironment
    ) -> TechDecor {
        var d = TechDecor()
        let t = env.theme
        switch canvas.type {
        case .flowchart:
            // Captions keep clear of the arriving flow: END under the terminal, I/O and
            // DOCUMENT beside the slanted shape (artboard 19). Swimlane steps have none.
            d.caption = info.caption
            d.captionPlacement =
                info.id == .end ? .below : info.look == .io ? .trailing : .above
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

    // MARK: Layout

    package struct TechLayout {
        package var frames: [NodeID: NodeFrame] = [:]
        package var decor: [SceneDecor] = []
        /// Sequence message endpoints by relationship id.
        package var messagePoints: [String: [CGPoint]] = [:]
    }

    /// Lays out a technical canvas. `included` are the nodes in the graph, in tree order.
    package func techLayout(
        _ canvas: Canvas, sizes: [NodeID: CGSize], order: [NodeID], parents: [NodeID: NodeID], env: StyleEnvironment
    ) -> TechLayout {
        var out = TechLayout()
        let type = canvas.type
        let titleRoot = DiagramCatalog.rootIsTitle(type)
        let included = order.filter { !(titleRoot && $0 == canvas.root) && sizes[$0] != nil }
        let set = Set(included)

        if type == .sequence {
            let ps = (canvas.nodes[canvas.root]?.children ?? []).filter { set.contains($0) }
            let msgs = canvas.relationships.filter { $0.connects(within: Set(ps)) }
            let font = Fonts.mono(12.5)
            var numbered = 0
            let messages = msgs.enumerated().map { i, r -> SequenceLayout.Message in
                let isReturn = r.kind == "return"
                if !isReturn { numbered += 1 }
                let text = isReturn ? r.label : "\(i + 1) · \(r.label)"
                let w = ceil(text.width(in: font))
                return SequenceLayout.Message(from: r.from.topic!, to: r.to.topic!, isReturn: isReturn, labelWidth: w)
            }
            let r = SequenceLayout.layout(participants: ps, sizes: sizes, messages: messages)
            out.frames = r.frames
            for (i, m) in msgs.enumerated() {
                guard let (from, to) = m.topics, let a = r.frames[from], let b = r.frames[to] else { continue }
                let y = r.messageY[i]
                let half = SequenceLayout.activationWidth / 2
                if m.from == m.to {
                    out.messagePoints[m.id] = [
                        CGPoint(x: a.center.x + half, y: y), CGPoint(x: a.center.x + 46, y: y),
                        CGPoint(x: a.center.x + 46, y: y + 22), CGPoint(x: a.center.x + half, y: y + 22),
                    ]
                } else {
                    let dir: CGFloat = b.center.x > a.center.x ? 1 : -1
                    out.messagePoints[m.id] = [
                        CGPoint(x: a.center.x + dir * half, y: y), CGPoint(x: b.center.x - dir * half, y: y),
                    ]
                }
            }
            for p in ps {
                out.decor.append(.lifeline(node: p, bottom: r.lifelineBottom, color: env.theme.ink2))
                for a in r.activations[p] ?? [] {
                    out.decor.append(.activation(node: p, y0: a.lowerBound, y1: a.upperBound, color: env.theme.ring))
                }
            }
        } else {
            var edges: [(NodeID, NodeID)] = []
            for id in included {
                if let p = parents[id], set.contains(p) { edges.append((p, id)) }
            }
            for r in canvas.relationships {
                // Returns and feedback loops shouldn't pull ranks backwards.
                guard let (from, to) = r.topics, set.contains(from) && set.contains(to) else { continue }
                edges.append((from, to))
            }
            var o = GraphLayout.Options()
            if let k = DiagramDescriptor[type].kit?.layout, let rankGap = k.rankGap, let nodeGap = k.nodeGap {
                // A kit type's direction and spacing come from its package.
                o.direction = k.direction == "down" ? .down : .right
                o.rankGap = CGFloat(rankGap)
                o.nodeGap = CGFloat(nodeGap)
            } else {
                // Swimlanes in columns flow down them, spaced as a flowchart (OPN-60).
                let down = type == .flowchart || (type == .swimlane && canvas.layout.structure == .swimlaneColumns)
                o.direction = down ? .down : .right
                o.rankGap = down ? 64 : type == .architecture ? 110 : 120
                o.nodeGap = type == .flowchart ? 64 : 56
            }
            for (i, b) in canvas.boundaries.enumerated() {
                for n in b.nodes where set.contains(n) { o.groups[n] = i }
            }
            if type == .swimlane {
                let lanes = canvas.diagram.lanes
                let index = Dictionary(uniqueKeysWithValues: lanes.enumerated().map { ($1.id, $0) })
                var laneOf: [NodeID: Int] = [:]
                for id in included {
                    // A step without a lane inherits its parent's.
                    var cur: NodeID? = id
                    var lane: Int?
                    while let c = cur, lane == nil {
                        lane = canvas.nodes[c]?.lane.flatMap { index[$0] }
                        cur = parents[c]
                    }
                    laneOf[id] = lane ?? 0
                }
                o.lanes = laneOf
                o.laneCount = max(lanes.count, 1)
            }
            let r = GraphLayout.layout(nodes: sizes, order: included, edges: edges, options: o)
            out.frames = r.frames
            // Customer blue, support indigo, finance teal (artboard 19).
            let laneColors = [env.theme.entityLine, env.theme.processLine, env.theme.storeLine, env.theme.amber]
            for (i, band) in r.bands.enumerated() {
                let title = i < canvas.diagram.lanes.count ? canvas.diagram.lanes[i].title : Loc.f("Lane %lld", i + 1)
                out.decor.append(.band(rect: band, title: title.uppercased(), color: laneColors[i % laneColors.count]))
            }
        }
        // The title sits above the diagram's top-left corner.
        if titleRoot, let s = sizes[canvas.root] {
            let b = out.frames.values.reduce(CGRect.null) { $0.union($1.rect) }
            let origin = b.isNull ? CGPoint.zero : CGPoint(x: b.minX, y: b.minY - 56)
            out.frames[canvas.root] = NodeFrame(
                center: CGPoint(x: origin.x + s.width / 2, y: origin.y - s.height / 2), size: s, side: .right,
                depth: 0)
        }
        return out
    }

    // MARK: Flows

    /// A tree edge drawn as a flow. `kind`: a kit type's edge kind, which draws it instead
    /// of the per-type switch.
    package func virtualFlow(
        parent: NodeID, child: NodeID, canvas: Canvas, types: [NodeID: NodeType], env: StyleEnvironment,
        kind: DiagramTypePackage.EdgeKind? = nil
    ) -> SceneRelationship {
        let node = canvas.nodes[child]
        let t = env.theme
        var r = Relationship(
            id: FlowGraph.treeFlowID(child), from: parent, to: child, label: node?.edgeLabel ?? "")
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
            // Calls leaving the system for a third-party service are dashed (artboard 22).
            if types[child] == "saas" { r.dash = "dashed" }
        case .threatModel:
            r.line = "elbow"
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
        default:
            r.line = "elbow"
        }
        r.color = color.hex
        return SceneRelationship(relationship: r, color: color, isVirtual: true)
    }

    // MARK: Decor from structure layouts

    package static func structureDecor(
        families: [NodeID: String], cells: [NodeID: LayoutCell], canvas: Canvas, frames: [NodeID: NodeFrame],
        branch: (NodeID) -> RGBA, env: StyleEnvironment
    ) -> [SceneDecor] {
        var out: [SceneDecor] = []
        for (id, fam) in families.sorted(by: { $0.key < $1.key }) where fam == "brace" {
            let kids = (canvas.nodes[id]?.children ?? []).filter { frames[$0] != nil }
            guard !kids.isEmpty, canvas.nodes[id]?.folded != true else { continue }
            out.append(.brace(parent: id, children: kids, color: branch(kids[0]), width: 1.6))
        }
        for (id, c) in cells.sorted(by: { $0.key < $1.key }) where frames[id] != nil {
            out.append(.cell(node: id, rect: c.rect, kind: c.kind, color: branch(id)))
        }
        return out
    }
}
