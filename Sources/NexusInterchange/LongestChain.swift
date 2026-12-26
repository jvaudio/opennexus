import NexusCore

/// How long a chain of topics an import or a paste may make (D914, D916).
public enum LongestChain {
    /// The most topics in a row, each joined to the next, on both apps: a map made on one is opened on the other.
    ///
    /// Building a scene uses stack in step with the chain, and it is built on the main thread, which has 8 MB on
    /// the Mac and, as Apple documents it, 1 MB on the iPad. With 1 MB on Linux, in debug, a flowchart's chain was
    /// drawn at 1,200 and crashed at 1,400 (3,500 and 4,000 in release). No iPad was measured, so this is well
    /// below that. It is the one place the limit is: raise it when OPN-489 is done.
    public static let limit = 500

    static var reason: String { "it has a chain of more than \(limit) topics, each joined to the next" }

    /// Throws, naming the file and the limit, when `c` has a longer chain. A title is no step of it, nor is a
    /// root that was made up to hold several, whether the caller says so or the canvas does (`noteMadeUpRoot`).
    public static func check(_ c: Canvas, rootIsStep: Bool = true, name: String) throws {
        let steps = length(c, rootIsStep: rootIsStep)
        guard steps > limit else { return }
        // One step more, and only the root's: a canvas can have been changed since, or say it untruly.
        if rootIsStep, steps == limit + 1, c.extra[madeUpRootKey] == true, length(c, rootIsStep: false) <= limit {
            return
        }
        throw ImportError.invalid(name, reason)
    }

    /// On a canvas whose root was made up to hold several topics, where that decides whether it can be pasted.
    static let madeUpRootKey = "madeUpRoot"

    /// Says on `c`, just made with such a root, that it was, if its chain is too long only with it. Nothing else in a
    /// document tells, and without it Paste Canvas refuses a copy of what the import let in.
    static func noteMadeUpRoot(_ c: inout Canvas) {
        guard c.nodes.count > limit, length(c) == limit + 1, length(c, rootIsStep: false) <= limit else { return }
        c.extra[madeUpRootKey] = true
    }

    /// The same for a paste, or for the file `name` merged into a canvas. What counts is all in `after` that is joined
    /// to a topic `before` didn't have, whichever way the lines go, so a chain on the canvas made longer counts and a
    /// part the paste doesn't touch doesn't, even one over the limit. Comparing the two canvases' lengths wouldn't do: a ring elsewhere can
    /// count for more than the new chain does, and hide it.
    public static func checkPaste(from before: Canvas, to after: Canvas, name: String = "Clipboard") throws {
        let joins = Joins(after)
        let part = joins.reached(from: joins.topics.filter { before.nodes[$0] == nil })
        if joins.longest(part) > limit { throw ImportError.invalid(name, reason) }
    }

    /// The topics on the longest way along children and relationships, each counted once, or more than that: never
    /// fewer.
    ///
    /// Where no lines go round, it is exact. A ring (topics that can all be reached from one another) counts at
    /// its full size, as if one way went through all of it. The longest way through a ring can't be searched for in
    /// any reasonable time, and a count that can come out short lets a file made on purpose past the limit, into a
    /// map that crashes the iPad on every opening. So a map with large rings can be refused though its chains are
    /// short, which is the safe side (D916).
    static func length(_ c: Canvas, rootIsStep: Bool = true) -> Int {
        let joins = Joins(c, rootIsStep: rootIsStep)
        return joins.longest(joins.topics)
    }
}

/// A canvas's topics and what joins them: children and relationships between topics. A title, or a root made up
/// to hold several, isn't among them. Nothing here calls itself, and all of it is in step with topics and lines.
private struct Joins {
    let topics: [NodeID]
    private var after: [NodeID: [NodeID]] = [:]
    private var before: [NodeID: [NodeID]] = [:]

    init(_ c: Canvas, rootIsStep: Bool = true) {
        let skipped = rootIsStep && !DiagramCatalog.hasTitle(c.type) ? nil : c.root
        topics = c.tops.flatMap { c.subtree($0) }.filter { $0 != skipped }
        for id in topics { for ch in c.nodes[id]?.children ?? [] { join(id, ch, but: skipped) } }
        for r in c.relationships { if let (a, b) = r.topics { join(a, b, but: skipped) } }
    }

    private mutating func join(_ a: NodeID, _ b: NodeID, but skipped: NodeID?) {
        guard a != b, a != skipped, b != skipped else { return }
        after[a, default: []].append(b)
        before[b, default: []].append(a)
    }

    /// `start` and every topic joined to one of them, however far and whichever way the lines go.
    func reached(from start: [NodeID]) -> [NodeID] {
        var out = start
        var seen = Set(start)
        var i = 0
        while i < out.count {
            for id in after[out[i]] ?? [] where seen.insert(id).inserted { out.append(id) }
            for id in before[out[i]] ?? [] where seen.insert(id).inserted { out.append(id) }
            i += 1
        }
        return out
    }

    /// The most topics on a way through `part`, a ring counted at its full size. No line may lead out of `part`
    /// or into it.
    func longest(_ part: [NodeID]) -> Int {
        let rings = rings(part)
        var ringOf: [NodeID: Int] = [:]
        for (i, ring) in rings.enumerated() { for id in ring { ringOf[id] = i } }
        // Each ring is before those its lines lead to, so the longest way to it is known when it is come to.
        var into = Array(repeating: 0, count: rings.count)
        var longest = 0
        for (i, ring) in rings.enumerated() {
            let through = into[i] + ring.count
            longest = max(longest, through)
            for id in ring {
                for next in after[id] ?? [] {
                    if let to = ringOf[next], to != i { into[to] = max(into[to], through) }
                }
            }
        }
        return longest
    }

    /// The topics in rings: those that can all be reached from one another are in one, and a topic that no line
    /// comes back to is one by itself. Each ring is before those its lines lead to.
    private func rings(_ part: [NodeID]) -> [[NodeID]] {
        // Kosaraju's way, with lists for the stack: a topic is finished after all that is first reached from it.
        var seen = Set<NodeID>()
        var finished: [NodeID] = []
        for start in part where seen.insert(start).inserted {
            var way = [(id: start, line: 0)]
            while let (id, line) = way.last {
                guard let lines = after[id], line < lines.count else {
                    finished.append(id)
                    way.removeLast()
                    continue
                }
                way[way.count - 1].line += 1
                if seen.insert(lines[line]).inserted { way.append((lines[line], 0)) }
            }
        }
        var out: [[NodeID]] = []
        var placed = Set<NodeID>()
        for start in finished.reversed() where placed.insert(start).inserted {
            var ring = [start]
            var i = 0
            while i < ring.count {
                for id in before[ring[i]] ?? [] where placed.insert(id).inserted { ring.append(id) }
                i += 1
            }
            out.append(ring)
        }
        return out
    }
}
