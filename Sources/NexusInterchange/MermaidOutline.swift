import NexusCore

/// A canvas's topics as the Mermaid flavours that draw boxes in boxes write them (a network's
/// subgraphs, OPN-142; a C4 diagram's boundaries, OPN-141): each topic in the innermost boundary
/// or zone that holds it, a boundary where its first topic is.
struct MermaidOutline {
    /// What has a name in the text: a topic, or a boundary or zone by its group's reference.
    enum Item: Hashable {
        case topic(NodeID)
        case group(String)
    }

    /// The root's text where it is the diagram's title, else nil: it is then one of `topics`.
    let title: String?
    /// Every topic written, in the canvas's order.
    let topics: [NodeID]
    /// Each topic's place among them.
    let place: [NodeID: Int]
    /// The topics in no group.
    let loose: [NodeID]
    /// The outermost groups.
    let groups: [EndGroup]
    /// Whether a group around nothing is written, for a kind that has a place for one (a subgraph).
    /// Mermaid refuses a C4 boundary with nothing in it.
    let writesEmpty: Bool

    init(_ c: Canvas, writesEmpty: Bool = false) {
        self.writesEmpty = writesEmpty
        let titled = !DiagramCatalog.isTechnical(c.type) || DiagramCatalog.rootIsTitle(c.type)
        title = titled ? c.nodes[c.root]?.text ?? "" : nil
        let tops = (titled ? c.nodes[c.root]?.children ?? [] : [c.root]) + c.floating
        topics = tops.flatMap { c.subtree($0) }
        place = Dictionary(topics.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        groups = c.endGroups(all: true)
        func members(_ g: EndGroup) -> [NodeID] { g.nodes + g.groups.flatMap(members) }
        let grouped = Set(groups.flatMap(members))
        loose = topics.filter { !grouped.contains($0) }
    }

    /// The place of a group's first topic; nil for a group around none.
    private func first(_ g: EndGroup) -> Int? {
        (g.nodes.compactMap { place[$0] } + g.groups.compactMap(first)).min()
    }

    /// What a group holds, or the diagram, in the canvas's order: a group is where its first
    /// topic is, and one around none is last.
    func inside(_ nodes: [NodeID], _ groups: [EndGroup]) -> [(id: NodeID?, group: EndGroup?)] {
        var held: [(at: Int, id: NodeID?, group: EndGroup?)] = []
        for id in nodes { if let at = place[id] { held.append((at, id, nil)) } }
        for (i, g) in groups.enumerated() {
            if let at = first(g) ?? (writesEmpty ? topics.count + i : nil) { held.append((at, nil, g)) }
        }
        return held.sorted { $0.at < $1.at }.map { ($0.id, $0.group) }
    }

    /// Everything that needs a name, in the order it is written: its text where that is one, else
    /// a name made from it (`MermaidNames.names`). `topic` and `group` name what has no words in
    /// ASCII; `text` is what a topic is called.
    func items(
        topic: String, group: String, text: (NodeID) -> String
    ) -> [(key: Item, name: String?, base: String)] {
        var out: [(key: Item, name: String?, base: String)] = []
        func add(_ nodes: [NodeID], _ groups: [EndGroup]) {
            for x in inside(nodes, groups) {
                if let id = x.id {
                    let name = text(id)
                    out.append((.topic(id), name, MermaidNames.base(from: name, fallback: topic)))
                } else if let g = x.group {
                    out.append((.group(g.ref), g.title, MermaidNames.base(from: g.title, fallback: group)))
                    add(g.nodes, g.groups)
                }
            }
        }
        add(loose, groups)
        return out
    }
}
