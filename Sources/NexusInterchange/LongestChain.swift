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
    /// root that was made up to hold several.
    public static func check(_ c: Canvas, rootIsStep: Bool = true, name: String) throws {
        if length(c, rootIsStep: rootIsStep) > limit { throw ImportError.invalid(name, reason) }
    }

    /// The same for a paste. A canvas that was over the limit before can still be pasted into, if its longest
    /// chain gets no longer.
    public static func checkPaste(from before: Canvas, to after: Canvas) throws {
        let made = length(after)
        if made > limit, made > length(before) { throw ImportError.invalid("Clipboard", reason) }
    }

    /// The topics on the longest way along children and relationships, each counted once.
    ///
    /// Where no lines go round, it is exact. Through a ring (topics that can all be reached from one another) it
    /// is the length of a way that was found, not surely the longest, which can't be searched for in any
    /// reasonable time. A ring is come into where the way so far is longest, so what was counted before it is never lost.
    static func length(_ c: Canvas, rootIsStep: Bool = true) -> Int {
        let skipped = rootIsStep && !DiagramCatalog.hasTitle(c.type) ? nil : c.root
        let order = c.tops.flatMap { c.subtree($0) }.filter { $0 != skipped }
        var after: [NodeID: [NodeID]] = [:]
        var before: [NodeID: [NodeID]] = [:]
        func join(_ a: NodeID, _ b: NodeID) {
            guard a != b, a != skipped, b != skipped else { return }
            after[a, default: []].append(b)
            before[b, default: []].append(a)
        }
        for id in order { for ch in c.nodes[id]?.children ?? [] { join(id, ch) } }
        for r in c.relationships { if let (a, b) = r.topics { join(a, b) } }

        let rings = rings(order, after: after, before: before)
        var ringOf: [NodeID: Int] = [:]
        for (i, ring) in rings.enumerated() { for id in ring { ringOf[id] = i } }
        /// How far along the longest way found to it each topic is.
        var place: [NodeID: Int] = [:]
        var done = Set<NodeID>()
        var longest = 0
        for (i, ring) in rings.enumerated() {
            /// The lines from inside the ring that each of its topics still waits for.
            var waiting: [NodeID: Int] = [:]
            for id in ring { waiting[id] = (before[id] ?? []).count { ringOf[$0] == i } }
            // All in it wait for one another. Begin where the longest way comes in, then go on with what waits for
            // nothing more, or else with what was come to last.
            var first = ring[0]
            for id in ring where place[id] ?? 1 > place[first] ?? 1 { first = id }
            var (ready, reached) = ([first], [NodeID]())
            while let id = ready.popLast() ?? reached.popLast() {
                guard done.insert(id).inserted else { continue }
                let at = place[id] ?? 1
                longest = max(longest, at)
                for next in after[id] ?? [] where !done.contains(next) {
                    place[next] = max(place[next] ?? 1, at + 1)
                    guard ringOf[next] == i, let left = waiting[next] else { continue }
                    waiting[next] = left - 1
                    if left == 1 { ready.append(next) } else { reached.append(next) }
                }
            }
        }
        return longest
    }

    /// The topics in rings: those that can all be reached from one another are in one, and a topic that no line
    /// comes back to is one by itself. Each ring is before those its lines lead to.
    private static func rings(
        _ order: [NodeID], after: [NodeID: [NodeID]], before: [NodeID: [NodeID]]
    ) -> [[NodeID]] {
        // Kosaraju's way, with lists for the stack: a topic is finished after all that is first reached from it.
        var seen = Set<NodeID>()
        var finished: [NodeID] = []
        for start in order where seen.insert(start).inserted {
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
