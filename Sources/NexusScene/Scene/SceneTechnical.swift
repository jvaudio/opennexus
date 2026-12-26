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
        techDecor(
            id, info: info, drawing: DiagramDescriptor[canvas.type].drawing.flatMap { drawings[$0] },
            numbers: numbers, threats: threats, theme: env.theme)
    }

    /// The same for a caller that has the type's drawing code, as the scene does for every topic.
    static func techDecor(
        _ id: NodeID, info: NodeTypeInfo, drawing: TechDrawing?, numbers: [NodeID: String],
        threats: [NodeID: Stride.Threat], theme: Theme
    ) -> TechDecor {
        drawing?.decor(id, info, numbers, threats, theme) ?? TechDecor()
    }

    // MARK: Layout

    package struct TechLayout {
        package var frames: [NodeID: NodeFrame] = [:]
        package var decor: [SceneDecor] = []
        /// Sequence message endpoints by relationship id.
        package var messagePoints: [String: [CGPoint]] = [:]
        /// A type with compartments (a class diagram): each box's lines between its header and
        /// compartments, as offsets from its top. The box's frame is its header's topic's.
        package var compartments: [NodeID: [CGFloat]] = [:]
        /// Each routed line by its flow's or relationship's id, on a type with a router.
        package var routes: [String: Route] = [:]
        /// On a type with a router and compartments, each row's box.
        package var owners: [NodeID: NodeID] = [:]
    }

    /// A compartment's padding above and below its rows, and the height of an empty one.
    package static let compartmentInset: CGFloat = 3
    package static let emptyCompartment: CGFloat = 10

    /// Lays out a technical canvas. `included` are the nodes in the graph, in tree order.
    /// `owners`: each row's box (`Canvas.compartmentOwners`), when the caller has them.
    package func techLayout(
        _ canvas: Canvas, sizes: [NodeID: CGSize], order: [NodeID], parents: [NodeID: NodeID], env: StyleEnvironment,
        types: [NodeID: NodeType] = [:], owners: [NodeID: NodeID]? = nil, boundaries: [BoundaryBox]? = nil
    ) -> TechLayout {
        var out = TechLayout()
        let type = canvas.type
        let traits = DiagramDescriptor[type]
        let titleRoot = DiagramCatalog.rootIsTitle(type)
        let included = order.filter { !(titleRoot && $0 == canvas.root) && sizes[$0] != nil }
        let set = Set(included)
        /// The top of the highest loop, label and all, on a type with a router.
        var loopTop = CGFloat.infinity

        if traits.drawsLifelines {
            let ps = (canvas.nodes[canvas.root]?.children ?? []).filter { set.contains($0) }
            let msgs = canvas.relationships.filter { $0.connects(within: Set(ps)) }
            let font = SceneFont.mono(12.5)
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
            let (boxes, g, links, sizes) = techInput(
                canvas, sizes: sizes, included: included, parents: parents, env: env, types: types,
                owners: owners, boundaries: boundaries)
            if traits.relationships.router != nil { out.owners = boxes.owners }
            let r = GraphLayout.layout(nodes: g.sizes, order: g.order, edges: g.edges, links: links, options: g.options)
            out.frames = r.frames
            out.routes = r.routes
            for (id, room) in g.options.clearance {
                guard let top = r.frames[id]?.rect.minY else { continue }
                loopTop = min(loopTop, top - (g.options.direction == .down ? g.options.overhang[id] ?? 0 : room.before))
            }
            Self.placeCompartments(boxes, sizes: sizes, into: &out)
            // Customer blue, support indigo, finance teal (artboard 19).
            let laneColors = [env.theme.entityLine, env.theme.processLine, env.theme.storeLine, env.theme.amber]
            for (i, band) in r.bands.enumerated() {
                let title = i < canvas.diagram.lanes.count ? canvas.diagram.lanes[i].title : Loc.f("Lane %lld", i + 1)
                out.decor.append(.band(rect: band, title: title.uppercased(), color: laneColors[i % laneColors.count]))
            }
        }
        // The title sits above the diagram's top-left corner, lines round its outside included.
        if titleRoot, let s = sizes[canvas.root] {
            let b = CGRect.enclosing(out.frames.values.map(\.rect) + out.routes.values.map(\.bounds))
            // Clear of what loops over the top row reach, too, and of a boundary under it, whose edge
            // is further out the more boundaries it is round.
            var bottom = min(b.minY - 56, loopTop - 12)
            for box in boundaries ?? [] {
                let topics = CGRect.enclosing(box.topics.lazy.compactMap { out.frames[$0]?.rect })
                guard !topics.isNull, topics.minX - box.pad < b.minX + s.width else { continue }
                if topics.minY - box.top < bottom { bottom = topics.minY - box.top - 12 }
            }
            let origin = b.isNull ? CGPoint.zero : CGPoint(x: b.minX, y: bottom)
            out.frames[canvas.root] = NodeFrame(
                center: CGPoint(x: origin.x + s.width / 2, y: origin.y - s.height / 2), size: s, side: .right,
                depth: 0)
        }
        return out
    }

    /// What `techLayout` hands `GraphLayout`: each compartment type's boxes, the graph with a box
    /// standing for its members, the lines to route on a type with a router, and the sizes of
    /// boxes and topics alike. `included`: the topics in the diagram, in tree order.
    package func techInput(
        _ canvas: Canvas, sizes: [NodeID: CGSize], included: [NodeID], parents: [NodeID: NodeID],
        env: StyleEnvironment, types: [NodeID: NodeType], owners: [NodeID: NodeID]? = nil,
        boundaries: [BoundaryBox]? = nil
    ) -> (boxes: CompartmentBoxes, graph: TechGraph, links: [RankRouter.Link], sizes: [NodeID: CGSize]) {
        let traits = DiagramDescriptor[canvas.type]
        // A type with compartments lays out one box per top-level topic, its members inside.
        let boxes = Self.compartmentBoxes(
            canvas, kinds: traits.compartments, included: included, sizes: sizes, parents: parents, types: types,
            owners: owners)
        let boxed = !traits.compartments.isEmpty
        let graph = boxed ? included.filter { boxes.owners[$0] == nil } : included
        let sizes = boxed ? sizes.merging(boxes.sizes) { _, box in box } : sizes
        var g = Self.techGraph(
            canvas, sizes: sizes, order: graph, owners: boxes.owners, parents: parents, boundaries: boundaries)
        guard traits.relationships.router != nil else { return (boxes, g, [], sizes) }
        let links = routeLinks(
            canvas, boxes: boxes, sizes: sizes, order: graph, parents: parents, types: types, env: env)
        g.options.feedback = traits.relationships.feedback == "loop" ? .loop : .direct
        makeRoomForLoops(canvas, owners: boxes.owners, types: types, in: &g)
        return (boxes, g, links, sizes)
    }

    /// A boundary's topics in tree order, whole branches with what is folded away left out, and how many
    /// boundaries are inside it, which it is drawn that much further out for.
    package struct BoundaryBox {
        package var boundary: Boundary
        package var topics: [NodeID]
        package var level = 0

        /// How far its box is outside its topics, and above them with its title.
        package var pad: CGFloat { SceneBuilder.boundaryPad + CGFloat(level) * 12 }
        package var top: CGFloat { pad + (boundary.hasTitleBand ? SceneBuilder.boundaryTitle : 0) }
    }

    /// The boundaries with a topic on the canvas, in its order.
    package static func boundaryBoxes(_ canvas: Canvas, isShown: (NodeID) -> Bool) -> [BoundaryBox] {
        var out: [BoundaryBox] = []
        var sets: [Set<NodeID>] = []
        for b in canvas.boundaries {
            var inside = Set<NodeID>()
            var topics: [NodeID] = []
            inside.reserveCapacity(b.nodes.count)
            topics.reserveCapacity(b.nodes.count)
            for n in b.nodes {
                // Most have nothing under them.
                if canvas.nodes[n]?.children.isEmpty == true {
                    if inside.insert(n).inserted { topics.append(n) }
                    continue
                }
                for id in canvas.subtree(n, includeFolded: false) where inside.insert(id).inserted { topics.append(id) }
            }
            guard topics.contains(where: isShown) else { continue }
            out.append(BoundaryBox(boundary: b, topics: topics))
            sets.append(inside)
        }
        for i in out.indices {
            out[i].level = sets.indices.count {
                out[$0].boundary.id != out[i].boundary.id && sets[$0].count < sets[i].count
                    && sets[i].contains(out[$0].topics[0]) && sets[$0].isSubset(of: sets[i])
            }
        }
        return out
    }

    /// A technical canvas as `GraphLayout` takes it: what is laid out, and the edges that rank
    /// it, one for each line drawn between two of its nodes.
    package struct TechGraph {
        package var sizes: [NodeID: CGSize]
        package var order: [NodeID]
        /// Tree edges in tree order, then relationships in the canvas's.
        package var edges: [(NodeID, NodeID)] = []
        package var options = GraphLayout.Options()
    }

    /// `order`: the nodes laid out, in tree order, a box standing for its members; `owners`:
    /// each member's box.
    package static func techGraph(
        _ canvas: Canvas, sizes: [NodeID: CGSize], order: [NodeID], owners: [NodeID: NodeID],
        parents: [NodeID: NodeID], boundaries: [BoundaryBox]? = nil
    ) -> TechGraph {
        let traits = DiagramDescriptor[canvas.type]
        let inGraph = Set(order)
        var g = TechGraph(sizes: sizes, order: order)
        for id in order {
            if let p = parents[id], inGraph.contains(p) { g.edges.append((p, id)) }
        }
        for r in canvas.relationships {
            // Returns and feedback loops shouldn't pull ranks backwards.
            guard let (a, b) = r.topics else { continue }
            // An end inside a box ranks as its box.
            let from = owners[a] ?? a
            let to = owners[b] ?? b
            guard inGraph.contains(from) && inGraph.contains(to) else { continue }
            g.edges.append((from, to))
        }
        // The type's direction and spacing, for the structure the canvas is laid out as.
        let spacing = traits.spacing(for: canvas.layout.structure)
        g.options.direction = spacing.direction == "down" ? .down : .right
        g.options.rankGap = CGFloat(spacing.rankGap)
        g.options.nodeGap = CGFloat(spacing.nodeGap)
        for (i, b) in canvas.boundaries.enumerated() {
            for n in b.nodes where inGraph.contains(n) { g.options.groups[n] = i }
        }
        let down = g.options.direction == .down
        for b in boundaries ?? Self.boundaryBoxes(canvas, isShown: { sizes[$0] != nil }) {
            // Its title is over it: before its topics across a flow to the right, and before their
            // first rank in one that runs down.
            g.options.boundaries.append(
                GraphLayout.Boundary(
                    nodes: b.topics.filter(inGraph.contains), across: (down ? b.pad : b.top, b.pad),
                    along: (down ? b.top : b.pad, b.pad)))
        }
        if traits.lanes != nil {
            let lanes = canvas.diagram.lanes
            let index = Dictionary(uniqueKeysWithValues: lanes.enumerated().map { ($1.id, $0) })
            var laneOf: [NodeID: Int] = [:]
            for id in order {
                // A step without a lane inherits its parent's.
                var cur: NodeID? = id
                var lane: Int?
                while let c = cur, lane == nil {
                    lane = canvas.nodes[c]?.lane.flatMap { index[$0] }
                    cur = parents[c]
                }
                laneOf[id] = lane ?? 0
            }
            g.options.lanes = laneOf
            g.options.laneCount = max(lanes.count, 1)
        }
        return g
    }

    // MARK: Routing

    /// A relationship as its type draws it: a pill label in the type's own style, and the line
    /// the type draws elbows and curves with, where it has one. The router and the scene both
    /// take it from here, so they can't disagree.
    package static func drawn(_ r: Relationship, by traits: DiagramTypePackage.Relationships) -> Relationship {
        var out = r
        if r.labelStyle == "pill" { out.labelStyle = traits.pillLabel }
        if let routed = traits.routedLine, r.line == "elbow" || r.line == "curved" { out.line = routed }
        return out
    }

    /// Whether a type with a router routes this line (D865): elbows, which are such a type's
    /// default, and the flowchart's lines. A straight line, a zigzag or a curve is drawn as the
    /// person set it.
    package static func isRouted(_ r: Relationship) -> Bool {
        switch r.line {
        case "elbow", "flow-vh", "flow-hv": true
        default: false
        }
    }

    /// The lines a type with a router routes, `order` being the topics in its graph: its tree
    /// edges, and its relationships between two of those topics. An end on a row inside a box is
    /// its box's, at the row's middle where the package says so (`ports`, D780): which row is the
    /// relationship's own end, the row's topic. A line with an end on a zone, boundary or summary,
    /// or from a topic or box to itself, isn't one of them (D779).
    package func routeLinks(
        _ canvas: Canvas, boxes: CompartmentBoxes, sizes: [NodeID: CGSize], order: [NodeID],
        parents: [NodeID: NodeID], types: [NodeID: NodeType], env: StyleEnvironment
    ) -> [RankRouter.Link] {
        let traits = DiagramDescriptor[canvas.type]
        let endsOnRows = traits.relationships.ports == "rows"
        var middles: [NodeID: [NodeID: CGFloat]] = [:]
        /// Where a line ends on `row`, from its box's top; nil to spread it along the box. A row
        /// folded away ends where the topic it is folded into does.
        func port(_ row: NodeID) -> CGFloat? {
            guard endsOnRows, let box = boxes.owners[row] else { return nil }
            var row = row
            while sizes[row] == nil, let up = parents[row] { row = up }
            let rows = middles[box] ?? Self.rowMiddles(box, in: boxes, sizes: sizes)
            middles[box] = rows
            return rows[row]
        }
        let inGraph = Set(order)
        // The straight run each pair of caps needs: a type has a few.
        var stubs: [(ends: [String], width: Double, stub: CGFloat)] = []
        func stub(_ r: Relationship) -> CGFloat {
            if let known = stubs.first(where: { $0.width == r.width && $0.ends == r.ends }) { return known.stub }
            let stub = RelationshipGeometry.stub(r)
            stubs.append((r.ends, r.width, stub))
            return stub
        }
        let refuses = traits.kit?.connections.contains { !$0.allowed } ?? false
        func link(_ r: Relationship) -> RankRouter.Link? {
            guard Self.isRouted(r), let (a, b) = r.topics else { return nil }
            let from = boxes.owners[a] ?? a
            let to = boxes.owners[b] ?? b
            guard from != to, inGraph.contains(from), inGraph.contains(to) else { return nil }
            return RankRouter.Link(
                id: r.id, from: from, to: to, fromPort: port(a), toPort: port(b), stub: stub(r),
                label: r.label.isEmpty ? nil : chip(r, canvas, refuses ? types : [:]), labelAt: Scene.labelAt(r))
        }
        var out: [RankRouter.Link] = []
        for child in order {
            guard let parent = parents[child], inGraph.contains(parent) else { continue }
            let flow = virtualFlow(
                parent: parent, child: child, canvas: canvas, types: types, env: env, kind: traits.kit?.edgeKinds.first)
            if let l = link(flow.relationship) { out.append(l) }
        }
        for r in canvas.relationships { if let l = link(Self.drawn(r, by: traits.relationships)) { out.append(l) } }
        return out
    }

    /// The room a line's label takes, with the "!" of a line its type's package refuses, which is
    /// flagged once the scene is laid out.
    func chip(_ r: Relationship, _ canvas: Canvas, _ types: [NodeID: NodeType]) -> CGSize {
        var size = measurer.labelSize(r)
        if let (a, b) = r.topics, let from = types[a], let to = types[b],
            DiagramDescriptor[canvas.type].kit?.refusal(from: from, to: to) != nil,
            !canvas.diagram.ignoredRules.contains(ConnectionRules.Refusal.id(flow: r.id))
        {
            size.width += Scene.flagWidth
        }
        return size
    }

    /// Room for each topic's loops (relationships from it to itself, or between two rows of one
    /// box) and their labels: across the flow, for lines and neighbours to keep out of, and along
    /// it where a label is wider than its topic, so that it stays out of the gaps beside its rank.
    func makeRoomForLoops(
        _ canvas: Canvas, owners: [NodeID: NodeID], types: [NodeID: NodeType], in g: inout TechGraph
    ) {
        var loops: [NodeID: Int] = [:]
        for stored in canvas.relationships {
            guard let (from, to) = stored.topics else { continue }
            let a = owners[from] ?? from
            guard a == owners[to] ?? to, let size = g.sizes[a] else { continue }
            let r = Self.drawn(stored, by: DiagramDescriptor[canvas.type].relationships)
            let line = RelationshipGeometry.loop(
                r, on: CGRect(origin: .zero, size: size), place: loops[a, default: 0], clearsCaps: true)
            loops[a, default: 0] += 1
            var box = line.path.boundingBoxOfPath.insetBy(dx: -CGFloat(r.width) / 2, dy: -CGFloat(r.width) / 2)
            if !r.label.isEmpty, let p = line.label {
                let label = Scene.labelSize(r)
                box = box.union(
                    CGRect(
                        x: p.x - label.width / 2, y: p.y - label.height / 2, width: chip(r, canvas, types).width,
                        height: label.height))
            }
            let down = g.options.direction == .down
            let across = down ? (-box.minX, box.maxX - size.width) : (-box.minY, box.maxY - size.height)
            let along = down ? max(-box.minY, box.maxY - size.height) : max(-box.minX, box.maxX - size.width)
            let was = g.options.clearance[a] ?? (0, 0)
            g.options.clearance[a] = (max(was.before, across.0), max(was.after, across.1))
            if along > 0 { g.options.overhang[a] = max(g.options.overhang[a] ?? 0, along) }
        }
    }

    // MARK: Compartments

    /// Each top-level topic's box on a type with compartments (OPN-138): its members (every
    /// topic under it, in tree order) by compartment, a member's being its kind's place in
    /// `kinds` (the first when its kind isn't listed), and the box's size: as wide as its
    /// widest row, its header's height plus each compartment's.
    package struct CompartmentBoxes {
        /// Member → its box's topic.
        package var owners: [NodeID: NodeID] = [:]
        package var rows: [NodeID: [[NodeID]]] = [:]
        package var headers: [NodeID: CGSize] = [:]
        package var sizes: [NodeID: CGSize] = [:]
    }

    package static func compartmentBoxes(
        _ canvas: Canvas, kinds: [NodeType], included: [NodeID], sizes: [NodeID: CGSize], parents: [NodeID: NodeID],
        types: [NodeID: NodeType], owners: [NodeID: NodeID]? = nil
    ) -> CompartmentBoxes {
        var out = CompartmentBoxes()
        guard !kinds.isEmpty else { return out }
        out.owners = owners ?? canvas.compartmentOwners(parents: parents)
        let tops = canvas.compartmentTops
        out.rows.reserveCapacity(tops.count)
        out.headers.reserveCapacity(tops.count)
        out.sizes.reserveCapacity(tops.count)
        // Each member to its box, in one pass over the topics.
        let empty = Array(repeating: [NodeID](), count: kinds.count)
        let isIncluded = Set(included)
        for top in tops where isIncluded.contains(top) { out.rows[top] = empty }
        var place: [NodeType: Int] = [:]
        for (i, kind) in kinds.enumerated() where place[kind] == nil { place[kind] = i }
        for id in included {
            guard let top = out.owners[id] else { continue }
            out.rows[top]?[types[id].flatMap { place[$0] } ?? 0].append(id)
        }
        for top in tops {
            guard let rows = out.rows[top], let header = sizes[top] else {
                out.rows[top] = nil
                continue
            }
            var width = header.width
            var height = header.height
            for compartment in rows {
                for id in compartment { width = max(width, sizes[id]?.width ?? 0) }
                height += compartmentHeight(compartment, sizes: sizes)
            }
            out.headers[top] = header
            out.sizes[top] = CGSize(width: ceil(width), height: ceil(height))
        }
        return out
    }

    static func compartmentHeight(_ rows: [NodeID], sizes: [NodeID: CGSize]) -> CGFloat {
        rows.isEmpty
            ? emptyCompartment : rows.reduce(2 * compartmentInset) { $0 + (sizes[$1]?.height ?? 0) }
    }

    /// Sets each member's frame inside its box, rows left-aligned under the header, and the
    /// box's compartment lines.
    static func placeCompartments(_ boxes: CompartmentBoxes, sizes: [NodeID: CGSize], into out: inout TechLayout) {
        for (top, rows) in boxes.rows {
            guard let box = out.frames[top]?.rect, let header = boxes.headers[top] else { continue }
            let dividers = eachRow(rows, header: header, sizes: sizes) { id, y, s in
                out.frames[id] = NodeFrame(
                    center: CGPoint(x: box.minX + s.width / 2, y: box.minY + y + s.height / 2), size: s,
                    side: .right, depth: 2)
            }
            out.compartments[top] = dividers
        }
    }

    /// Calls `body` with each of a box's rows, how far its top is below the box's, and its size;
    /// returns how far down each compartment starts.
    static func eachRow(
        _ rows: [[NodeID]], header: CGSize, sizes: [NodeID: CGSize],
        _ body: (NodeID, CGFloat, CGSize) -> Void
    ) -> [CGFloat] {
        var y = header.height
        var dividers: [CGFloat] = []
        for compartment in rows {
            dividers.append(y)
            var rowY = y + (compartment.isEmpty ? 0 : compartmentInset)
            for id in compartment {
                guard let s = sizes[id] else { continue }
                body(id, rowY, s)
                rowY += s.height
            }
            y += compartmentHeight(compartment, sizes: sizes)
        }
        return dividers
    }

    /// How far below its box's top each row's middle is.
    static func rowMiddles(_ top: NodeID, in boxes: CompartmentBoxes, sizes: [NodeID: CGSize]) -> [NodeID: CGFloat] {
        guard let rows = boxes.rows[top], let header = boxes.headers[top] else { return [:] }
        var out: [NodeID: CGFloat] = [:]
        _ = eachRow(rows, header: header, sizes: sizes) { id, y, s in out[id] = y + s.height / 2 }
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
