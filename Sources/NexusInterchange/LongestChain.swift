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

    /// The topics on the longest way along children and relationships. Each is counted once: a ring is as long
    /// as the way round it from where it is first met.
    static func length(_ c: Canvas, rootIsStep: Bool = true) -> Int {
        let skipped = rootIsStep && !DiagramCatalog.hasTitle(c.type) ? nil : c.root
        let order = c.tops.flatMap { c.subtree($0) }.filter { $0 != skipped }
        var after: [NodeID: [NodeID]] = [:]
        var waiting: [NodeID: Int] = [:]
        func join(_ a: NodeID, _ b: NodeID) {
            guard a != b, a != skipped, b != skipped else { return }
            after[a, default: []].append(b)
            waiting[b, default: 0] += 1
        }
        for id in order { for ch in c.nodes[id]?.children ?? [] { join(id, ch) } }
        for r in c.relationships { if let (a, b) = r.topics { join(a, b) } }
        var place: [NodeID: Int] = [:]
        var done = Set<NodeID>()
        var ready = Array(order.filter { waiting[$0] == nil }.reversed())
        var rest = order[...]
        var longest = 0
        while true {
            if ready.isEmpty {
                // What is left goes round: begin with the first of it.
                rest = rest.drop { done.contains($0) }
                guard let first = rest.first else { return longest }
                ready.append(first)
            }
            let id = ready.removeLast()
            guard done.insert(id).inserted else { continue }
            let at = place[id] ?? 1
            longest = max(longest, at)
            for next in after[id] ?? [] where !done.contains(next) {
                place[next] = max(place[next] ?? 1, at + 1)
                waiting[next, default: 1] -= 1
                if waiting[next] == 0 { ready.append(next) }
            }
        }
    }
}
