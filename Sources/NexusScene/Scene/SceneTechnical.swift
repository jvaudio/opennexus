import CoreGraphics
import Foundation
import NexusCore
import NexusLayout
import NexusTheme

/// Technical canvases (artboards 19–23): node-type looks, graph and sequence layouts,
/// tree edges as flows, and structure decor.
extension SceneBuilder {
    /// The style layer a node type adds under the topic's own style: its package's
    /// `nodeKinds[].style`. One case is drawn by look instead: an icon kind on a lifeline diagram
    /// that doesn't list it (one the icon library or Convert brought, carrying architecture's
    /// style), which draws as a participant over a base of its shape (artboard 23).
    package static func typeLayer(_ info: NodeTypeInfo, diagram: DiagramType) -> TopicStyle {
        let d = DiagramDescriptor[diagram]
        // A lifeline diagram draws every participant alike, an icon kind only adding its icon.
        // Its own icon kinds carry that in their styles (the sequence's four).
        let lifelineIcon = d.drawsLifelines && info.look == .icon && !d.nodeTypes.contains { $0.id == info.id }
        if let style = info.style, !lifelineIcon { return style }
        var t = TopicStyle()
        t.shape = info.shape
        t.fill = "solid"
        t.borderWidth = 1.5
        t.border = "solid"
        t.shadow = "none"
        t.fontWeight = "medium"
        if lifelineIcon { t = participantLayer.merged(over: t) }
        return t
    }

    /// What the participant look adds over a kind's base layer: an icon kind on a lifeline
    /// diagram that doesn't list it.
    package nonisolated static let participantLayer: TopicStyle = {
        var t = TopicStyle()
        t.fillColor = "canvas"
        t.textColor = "ink"
        t.borderColor = "ink"
        t.cornerRadius = 8
        t.borderWidth = 2
        t.fontWeight = "semibold"
        return t
    }()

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

    /// Decorations for one typed node: the type's drawing code's (`DiagramDescriptor.drawing`).
    package static func techDecor(
        _ id: NodeID, info: NodeTypeInfo, canvas: Canvas, numbers: [NodeID: String],
        threats: [NodeID: Stride.Threat], env: StyleEnvironment
    ) -> TechDecor {
        guard let name = DiagramDescriptor[canvas.type].drawing, let drawing = drawings[name] else {
            return TechDecor()
        }
        return drawing.decor(id, info, numbers, threats, env.theme)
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
        let traits = DiagramDescriptor[type]
        let titleRoot = DiagramCatalog.rootIsTitle(type)
        let included = order.filter { !(titleRoot && $0 == canvas.root) && sizes[$0] != nil }
        let set = Set(included)

        if traits.drawsLifelines {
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
            // The type's direction and spacing, for the structure the canvas is laid out as.
            let spacing = traits.spacing(for: canvas.layout.structure)
            o.direction = spacing.direction == "down" ? .down : .right
            o.rankGap = CGFloat(spacing.rankGap)
            o.nodeGap = CGFloat(spacing.nodeGap)
            for (i, b) in canvas.boundaries.enumerated() {
                for n in b.nodes where set.contains(n) { o.groups[n] = i }
            }
            if traits.lanes != nil {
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
        r.line = "elbow"
        if let name = DiagramDescriptor[canvas.type].drawing, let flow = Self.drawings[name]?.flow {
            flow(&r, &color, parent, child, canvas, types, t)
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
