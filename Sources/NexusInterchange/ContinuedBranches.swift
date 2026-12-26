import NexusCore

/// Branches too deep for one tree, which an import continues in a tree of its own (D912), and an export writes as
/// the one branch they are: the text comes back as it was, however often it goes round (OPN-491).
extension Relationship {
    /// On a relationship that stands for the line to a topic further down the same branch.
    static let continuesKey = "continues"

    var isContinuation: Bool { extra[Self.continuesKey] == true }
}

extension Node {
    /// On a branch that is continued and the siblings that stayed: its place among them all in the source. It is on
    /// each, and not a place in the list as it was then, so it holds when some are deleted, moved or copied.
    static let placeKey = "sourcePlace"

    var sourcePlace: Double? { extra[Self.placeKey]?.doubleValue }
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
        // What each topic had under it before, and what goes on from it.
        var stayed: [NodeID: [NodeID]] = [:]
        var goesOn: [NodeID: [NodeID]] = [:]
        for r in marked {
            // One that has been moved, or is no longer the only tree there, is a relationship like any other.
            guard let (from, to) = r.topics, floats.contains(to), c.nodes[from] != nil else { continue }
            let top = top(over: from)
            guard top != to else { continue }
            floats.remove(to)
            above[to] = top
            joined.insert(r.id)
            if stayed[from] == nil { stayed[from] = c.nodes[from]?.children ?? [] }
            goesOn[from, default: []].append(to)
            c.nodes[to]?.kind = .topic
            c.nodes[to]?.position = nil
            c.nodes[to]?.edgeLabel = r.label.isEmpty ? nil : r.label
        }
        for (from, branches) in goesOn {
            let children = Self.inPlace(branches, among: stayed[from] ?? [], of: c)
            c.nodes[from]?.children = children
        }
        c.floating.removeAll { !floats.contains($0) }
        c.relationships.removeAll { joined.contains($0.id) }
        return c
    }

    /// `stayed` in the order they have now, each of `branches` before the first of them that was after it. A branch
    /// without a place is one of the last.
    private static func inPlace(_ branches: [NodeID], among stayed: [NodeID], of c: Canvas) -> [NodeID] {
        func place(_ id: NodeID) -> Double? { c.nodes[id]?.sourcePlace }
        // By their number where two have one place, so the order is always the same.
        let sorted = branches.enumerated().sorted {
            (place($0.element) ?? .infinity, $0.offset) < (place($1.element) ?? .infinity, $1.offset)
        }.map(\.element)
        var out: [NodeID] = []
        var next = 0
        for id in stayed {
            if let at = place(id) {
                while next < sorted.count, let before = place(sorted[next]), before < at {
                    out.append(sorted[next])
                    next += 1
                }
            }
            out.append(id)
        }
        return out + sorted[next...]
    }
}
