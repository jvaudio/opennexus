import NexusCore

/// Branches too deep for one tree, which an import continues in a tree of its own (D912), and an export writes as
/// the one branch they are: the text comes back as it was, however often it goes round (OPN-491).
extension Relationship {
    /// On a relationship that stands for the line to a topic further down the same branch.
    static let continuesKey = "continues"
    /// Beside it, where among its siblings the branch was.
    static let continuesAtKey = "continuesAt"

    var isContinuation: Bool { extra[Self.continuesKey] == true }
}

extension Canvas {
    /// The canvas with each continued branch under the topic it goes on from, however deep that is. For writing
    /// only: a document isn't opened with it.
    var rejoined: Canvas {
        let marked = relationships.filter(\.isContinuation)
        guard !marked.isEmpty else { return self }
        var c = self
        // The top of the tree each topic is in, and where a tree that is joined has gone.
        var tops: [NodeID: NodeID] = [:]
        for top in self.tops { for id in subtree(top) { tops[id] = top } }
        var above: [NodeID: NodeID] = [:]
        /// The top over `id` as it stands, the way there made shorter.
        func top(over id: NodeID) -> NodeID {
            var at = tops[id] ?? id
            while let next = above[at] {
                if let further = above[next] { above[at] = further }
                at = next
            }
            return at
        }
        var floats = Set(floating)
        var joined = Set<String>()
        for r in marked {
            // One that has been moved, or is no longer the only tree there, is a relationship like any other.
            guard let (from, to) = r.topics, floats.contains(to), c.nodes[from] != nil else { continue }
            let top = top(over: from)
            guard top != to else { continue }
            floats.remove(to)
            above[to] = top
            joined.insert(r.id)
            // Those that go on from one topic come in the order they had, so each finds its place. Without one, as
            // with siblings that have gone since, it is the last.
            let count = c.nodes[from]?.children.count ?? 0
            let at = r.extra[Relationship.continuesAtKey]?.doubleValue.flatMap { Int(exactly: $0) } ?? count
            c.nodes[from]?.children.insert(to, at: (0...count).contains(at) ? at : count)
            c.nodes[to]?.kind = .topic
            c.nodes[to]?.position = nil
            c.nodes[to]?.edgeLabel = r.label.isEmpty ? nil : r.label
        }
        c.floating.removeAll { !floats.contains($0) }
        c.relationships.removeAll { joined.contains($0.id) }
        return c
    }
}
