#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

// MARK: Fragments (copy, paste, merge into this canvas)

extension Canvas {
    /// The selected branches as a self-contained canvas: a placeholder root whose children
    /// are copies of each selected topic's subtree, plus the relationships, boundaries,
    /// summaries and callouts wholly inside them. Used for copy, cut and "Copy canvas".
    public func fragment(_ tops: [NodeID]) -> Canvas {
        let parents = parentMap()
        // A topic whose ancestor is also selected travels with that ancestor.
        let roots = tops.filter { t in
            nodes[t] != nil && !path(to: t, parents: parents).contains { tops.contains($0) }
        }
        var f = Canvas(id: id, title: title, type: type, rootText: "")
        f.layout = layout
        f.style = style
        // A summary over copied siblings comes with its own topic (which isn't their child),
        // and a callout on a copied topic comes with its bubble (D229).
        let keep = Set(travelling(roots.flatMap { subtree($0) }))
        for k in keep { f.nodes[k] = nodes[k] }
        for r in roots where r != root {
            f.nodes[r]?.kind = nodes[r]?.kind == .floating ? .topic : (nodes[r]?.kind ?? .topic)
            f.nodes[r]?.position = nil
        }
        // A copied root becomes an ordinary topic under the placeholder.
        let placeholder = NodeID("clip-root")
        f.root = placeholder
        f.nodes[placeholder] = Node(text: "", kind: .root, children: roots)
        if keep.contains(root) { f.nodes[root]?.kind = .topic }
        f.boundaries = boundaries.filter { !$0.nodes.isEmpty && Set($0.nodes).isSubset(of: keep) }
        f.summaries = summaries.filter { [$0.parent, $0.from, $0.to, $0.topic].allSatisfy(keep.contains) }
        f.callouts = callouts.filter { keep.contains($0.host) && keep.contains($0.topic) }
        // Relationships whose ends all travel: topics (bubbles and summary topics too),
        // boundaries and summaries (D181).
        f.relationships = relationships.filter { r in
            [r.from, r.to].allSatisfy { end in
                end.zone == nil && (end.topic.map { $0 != placeholder && f.nodes[$0] != nil } ?? f.has(end))
            }
        }
        f.nextSequence = Canvas.seed(for: f.nodes.keys)
        return f
    }

    /// `nodes` and everything that travels with them, `nodes` first and then in the order
    /// found: the branch of each summary whose parent and span travel and of each callout
    /// whose host travels (D229). It goes on until nothing more joins, so a summary or callout
    /// on a bubble or on a summary topic comes too, whatever order the canvas lists them in.
    /// Every copy path maps exactly these nodes, so `copyElements` never meets a summary or
    /// callout whose topic stayed behind.
    func travelling(_ nodes: [NodeID]) -> [NodeID] {
        var out: [NodeID] = []
        var inside = Set<NodeID>()
        func add(_ ids: [NodeID]) -> Bool {
            var grew = false
            for d in ids where inside.insert(d).inserted {
                out.append(d)
                grew = true
            }
            return grew
        }
        _ = add(nodes)
        var grew = true
        while grew {
            grew = false
            for s in summaries where [s.parent, s.from, s.to].allSatisfy(inside.contains) {
                if add(subtree(s.topic)) { grew = true }
            }
            for k in callouts where inside.contains(k.host) {
                if add(subtree(k.topic)) { grew = true }
            }
        }
        return out
    }
}

extension Canvas {
    /// Zones as a fragment (copy and cut on a selected zone, D196): each zone with its
    /// members' branches where they sit, plus the boundaries and summaries inside them and
    /// every relationship that touches the copy. A relationship with an end outside the copy
    /// travels too; only a paste back into this canvas keeps it. The placeholder root lists
    /// the members, so a build that predates zone paste pastes their branches as topics.
    public func zoneFragment(_ ids: [String]) -> Canvas {
        let picked = zones.filter { ids.contains($0.id) }.map { z in
            var x = z
            x.members = z.members.filter { nodes[$0] != nil }
            return x
        }
        let members = picked.flatMap(\.members)
        var f = fragment(members)
        // `fragment` attaches its tops; a zone copy keeps them floating where they are.
        for m in members { f.nodes[m] = nodes[m] }
        f.floating = members
        f.zones = picked
        let inside = Set(f.nodes.keys)
        let zoneIDs = Set(picked.map(\.id))
        func within(_ e: RelationshipEnd) -> Bool {
            e.topic.map(inside.contains) ?? e.zone.map(zoneIDs.contains) ?? false
        }
        f.relationships = relationships.filter { within($0.from) || within($0.to) }
        return f
    }
}

extension CanvasEditor {
    /// Copies `src`'s branch at `top` (with fresh ids) under `parent`. Relationships,
    /// boundaries, summaries and callouts inside the branch come along. A dependency on a
    /// topic outside it survives only when `sameCanvas` (a paste back into the canvas and
    /// document it came from, D230). Returns the new top.
    @discardableResult
    public mutating func graft(
        _ src: Canvas, top: NodeID, under parent: NodeID, at index: Int? = nil, sameCanvas: Bool = false
    ) throws -> NodeID {
        let copies = try graft(src, tops: [top], under: parent, at: index, sameCanvas: sameCanvas)
        guard let copy = copies.first else { throw TreeOperationRefusal.missingNode }
        return copy
    }

    /// Copies several of `src`'s branches as one, so what joins two of them comes along too: a
    /// relationship from one to another and a boundary around both (OPN-393). Those `floating` in `src` float
    /// here too, under the topics that already do, and not under `parent`. Returns the new tops, they the last.
    private mutating func graft(
        _ src: Canvas, tops: [NodeID], floating: [NodeID] = [], under parent: NodeID, at index: Int? = nil,
        sameCanvas: Bool
    ) throws -> [NodeID] {
        guard self[parent] != nil, (tops + floating).allSatisfy({ src.nodes[$0] != nil }) else {
            throw TreeOperationRefusal.missingNode
        }
        // One copy of a topic listed twice, or listed beside the topic it is under.
        var listed = Set<NodeID>()
        for top in tops + floating { listed.formUnion(src.subtree(top).dropFirst()) }
        let tops = tops.filter { listed.insert($0).inserted }
        let floating = floating.filter { listed.insert($0).inserted }
        var map: [NodeID: NodeID] = [:]
        var copied: [NodeID] = []
        for top in tops + floating { copied += src.subtree(top) }
        for id in src.travelling(copied) { map[id] = makeNodeID() }
        let topSet = Set(tops)
        let first = canvas.floating.count
        var row: [NodeID: Int] = [:]
        for (i, id) in floating.enumerated() { row[id] = first + i }
        insertCopies(of: src, map, sameCanvas: sameCanvas) { old, n in
            if let at = row[old] {
                n.kind = .floating
                n.position = CanvasPoint(x: 0, y: 260 + Double(at) * 80)
            }
            guard topSet.contains(old) else { return }
            n.kind = .topic
            n.position = nil
        }
        let copies = tops.compactMap { map[$0] }
        let floats = floating.compactMap { map[$0] }
        if !floats.isEmpty { updateMeta { $0.floating += floats } }
        if !copies.isEmpty {
            update(parent) {
                $0.folded = false
                if let index, index <= $0.children.count {
                    $0.children.insert(contentsOf: copies, at: index)
                } else {
                    $0.children.append(contentsOf: copies)
                }
            }
        }
        // A relationship comes along when every end does: a topic, boundary or summary of the
        // branches (D181). Zones stay behind, and so do relationships to them.
        copyElements(of: src, nodes: map, relationships: src.relationships, sameCanvas: false)
        return copies + floats
    }

    /// Pastes a zone fragment (`Canvas.zoneFragment`) moved by `dx`, `dy`: each zone gets a
    /// fresh id, its members land as floating topics at their copied positions plus the
    /// offset, and relationships follow the copy. One whose other end is outside the copy
    /// is kept only when `sameCanvas` and that end is still here, as `graft` does for
    /// dependencies (D196). Returns the new zones' ids.
    @discardableResult
    public mutating func pasteZones(_ f: Canvas, by dx: Double, _ dy: Double, sameCanvas: Bool) -> [String] {
        guard !f.zones.isEmpty else { return [] }
        let tops = f.zones.flatMap(\.members).filter { f.nodes[$0] != nil }
        var map: [NodeID: NodeID] = [:]
        for id in f.travelling(tops.flatMap { f.subtree($0) }) { map[id] = makeNodeID() }
        let topSet = Set(tops)
        insertCopies(of: f, map, sameCanvas: sameCanvas) { old, n in
            guard topSet.contains(old) else { return }
            let p = n.position ?? CanvasPoint(x: 0, y: 0)
            n.kind = .floating
            n.position = CanvasPoint(x: p.x + dx, y: p.y + dy)
        }
        var zones: [String: String] = [:]
        updateMeta { c in
            for z in f.zones {
                var x = z
                x.id = Self.fresh("z", c.zones.map(\.id), c.idSuffix)
                x.origin = CanvasPoint(x: z.origin.x + dx, y: z.origin.y + dy)
                x.members = z.members.compactMap { map[$0] }
                zones[z.id] = x.id
                c.zones.append(x)
            }
            c.floating.append(contentsOf: tops.compactMap { map[$0] })
        }
        copyElements(of: f, nodes: map, zones: zones, relationships: f.relationships, sameCanvas: sameCanvas)
        return f.zones.compactMap { zones[$0.id] }
    }

    /// Pastes a zone fragment with the top-left corner of its zones at `origin`.
    @discardableResult
    public mutating func pasteZones(_ f: Canvas, at origin: CanvasPoint, sameCanvas: Bool) -> [String] {
        guard let x = f.zones.map(\.origin.x).min(), let y = f.zones.map(\.origin.y).min() else { return [] }
        return pasteZones(f, by: origin.x - x, origin.y - y, sameCanvas: sameCanvas)
    }

    /// Inserts copies of `src`'s nodes under their new ids in `map`, with children, topic
    /// links and dependencies following the copy. A dependency on a topic outside it
    /// survives only when `sameCanvas` and that topic is here. `adjust` changes a copy
    /// before it's inserted (the tops).
    private mutating func insertCopies(
        of src: Canvas, _ map: [NodeID: NodeID], sameCanvas: Bool, adjust: (NodeID, inout Node) -> Void
    ) {
        for (old, new) in map {
            guard var n = src.nodes[old] else { continue }
            n.children = n.children.compactMap { map[$0] }
            adjust(old, &n)
            if let link = n.link, let t = TopicLink.parse(link), t.canvas == src.id, let m = map[t.node] {
                n.link = TopicLink.make(canvas: canvas.id, node: m)
            }
            if var t = n.todo, !t.after.isEmpty {
                t.after = t.after.compactMap { d in
                    if let m = map[d.task] {
                        var x = d
                        x.task = m
                        return x
                    }
                    return sameCanvas && canvas.nodes[d.task] != nil ? d : nil
                }
                n.todo = t
            }
            insert(n, as: new)
        }
    }

    /// Adds copies of `rels` and of the boundaries, summaries and callouts wholly inside
    /// `map`, with fresh ids. A relationship end the copy carries moves to its copy; any
    /// other end is kept only when `sameCanvas` and it's still here, or the relationship is
    /// dropped.
    private mutating func copyElements(
        of src: Canvas, nodes map: [NodeID: NodeID], zones: [String: String] = [:], relationships rels: [Relationship],
        sameCanvas: Bool
    ) {
        let bounds = src.boundaries.filter { !$0.nodes.isEmpty && $0.nodes.allSatisfy { map[$0] != nil } }
        let sums = src.summaries.filter { [$0.parent, $0.from, $0.to, $0.topic].allSatisfy { map[$0] != nil } }
        let calls = src.callouts.filter { map[$0.host] != nil && map[$0.topic] != nil }
        guard !rels.isEmpty || !bounds.isEmpty || !sums.isEmpty || !calls.isEmpty else { return }
        updateMeta { c in
            for k in calls {
                guard let host = map[k.host], let topic = map[k.topic] else { continue }
                var x = k
                x.id = Self.fresh("k", c.callouts.map(\.id), c.idSuffix)
                x.host = host
                x.topic = topic
                c.callouts.append(x)
            }
            // New ids by end kind, so an end of any kind can follow its element.
            var elements: [String: [String: String]] = ["zone": zones]
            for b in bounds {
                var x = b
                x.id = Self.fresh("b", c.boundaries.map(\.id), c.idSuffix)
                x.nodes = b.nodes.compactMap { map[$0] }
                elements["boundary", default: [:]][b.id] = x.id
                c.boundaries.append(x)
            }
            for s in sums {
                guard let parent = map[s.parent], let from = map[s.from], let to = map[s.to], let topic = map[s.topic]
                else { continue }
                var x = s
                x.id = Self.fresh("s", c.summaries.map(\.id), c.idSuffix)
                x.parent = parent
                x.from = from
                x.to = to
                x.topic = topic
                elements["summary", default: [:]][s.id] = x.id
                c.summaries.append(x)
            }
            for r in rels {
                let ends = [r.from, r.to].map { Self.remap($0, nodes: map, elements: elements, in: c, sameCanvas) }
                guard let from = ends[0], let to = ends[1] else { continue }
                var x = r
                x.id = Self.fresh("r", c.relationships.map(\.id), c.idSuffix)
                x.from = from
                x.to = to
                c.relationships.append(x)
            }
        }
    }

    /// One relationship end after a copy: the copied topic or element, else the original
    /// when `sameCanvas` and it's on `c`, else nil.
    static func remap(
        _ end: RelationshipEnd, nodes: [NodeID: NodeID], elements: [String: [String: String]], in c: Canvas,
        _ sameCanvas: Bool
    ) -> RelationshipEnd? {
        switch end {
        case .topic(let id):
            if let m = nodes[id] { return .topic(m) }
        case .zone(let id):
            if let m = elements["zone"]?[id] { return .zone(m) }
        case .boundary, .summary:
            if let m = elements[end.kind]?[end.rawValue] { return RelationshipEnd(kind: end.kind, id: m) }
        }
        return sameCanvas && c.has(end) ? end : nil
    }

    static func fresh(_ prefix: String, _ used: [String], _ suffix: String = "") -> String {
        var i = used.count + 1
        while used.contains("\(prefix)\(i)\(suffix)") { i += 1 }
        return "\(prefix)\(i)\(suffix)"
    }

    /// Pastes a fragment: each of its top-level topics becomes a child of `parent`, with the
    /// relationships and boundaries among them. What floats in the fragment floats here.
    /// `sameCanvas`: it was copied from this canvas in this document (D230).
    @discardableResult
    public mutating func paste(_ fragment: Canvas, under parent: NodeID, sameCanvas: Bool = false) throws -> [NodeID] {
        let tops = fragment.nodes[fragment.root]?.children ?? []
        // What the clipboard holds may name a topic that isn't there.
        let floating = fragment.floating.filter { fragment.nodes[$0] != nil }
        guard !tops.isEmpty || !floating.isEmpty else { return [] }
        return try graft(fragment, tops: tops, floating: floating, under: parent, sameCanvas: sameCanvas)
    }
}

// MARK: Adding canvases (merge as canvases, import, duplicate)

extension DocumentModel {
    /// Adds canvases with fresh ids (topic links and level references are rewritten),
    /// after `index` in the tab order (at the end by default). Returns the new ids.
    @discardableResult
    public mutating func add(_ incoming: [Canvas], assets: [String: Data] = [:], after index: Int? = nil) -> [CanvasID]
    {
        var map: [CanvasID: CanvasID] = [:]
        for c in incoming {
            var i = canvases.count + 1
            var id = CanvasID("c\(i)\(idSuffix)")
            while canvases[id] != nil || map.values.contains(id) {
                i += 1
                id = CanvasID("c\(i)\(idSuffix)")
            }
            map[c.id] = id
        }
        var at = index.map { min($0 + 1, canvasOrder.count) } ?? canvasOrder.count
        var out: [CanvasID] = []
        for var c in incoming {
            let id = map[c.id]!
            c.id = id
            for (nid, n) in c.nodes {
                if let link = n.link, let t = TopicLink.parse(link), let m = map[t.canvas] {
                    c.nodes[nid]?.link = TopicLink.make(canvas: m, node: t.node)
                }
                if let s = n.subCanvas { c.nodes[nid]?.subCanvas = map[s] ?? s }
            }
            if let p = c.diagram.parent, let m = map[p.canvas] { c.diagram.parent?.canvas = m }
            c.idSuffix = idSuffix
            canvases[id] = c
            canvasOrder.insert(id, at: at)
            at += 1
            out.append(id)
        }
        for (k, v) in assets where self.assets[k] == nil { self.assets[k] = v }
        return out
    }
}
