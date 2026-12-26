import NexusCore

/// Topics in groups in groups, as the C4 and state readers find them, gone through without a function that
/// calls itself for each group (OPN-459): a hundred deep, that ran out of a background thread's stack.
enum MermaidNesting {
    /// The most groups one inside another that is read. A file with more is refused whole (D908).
    static let maxDepth = MermaidFlowReader.maxDepth

    /// What is in a group, or in none.
    struct Item {
        var ref: String
        var place: Int
        var isGroup = false
    }

    /// Where a group begins: its place among the groups, and its first topic's among the topics.
    struct Mark {
        var group: Int
        var first: Int
    }

    private enum Step {
        case item(Item)
        case leave(String, Mark)
    }

    /// Whether any of `groups` is in `maxDepth` others or more.
    static func isTooDeep(_ groups: some Sequence<String>, parent: (String) -> String?) -> Bool {
        groups.contains { ref in
            var at = parent(ref)
            var depth = 1
            while let here = at, depth <= maxDepth {
                depth += 1
                at = parent(here)
            }
            return depth > maxDepth
        }
    }

    /// Goes through what `items` says is in no group (nil), and in each group where that is. `enter` is
    /// called before what is in a group, and `leave` after it with what `enter` gave.
    static func walk(
        items: (String?) -> [Item], visit: (String) -> Void, enter: (String) -> Mark, leave: (String, Mark) -> Void
    ) {
        var left: [Step] = items(nil).reversed().map(Step.item)
        while let step = left.popLast() {
            switch step {
            case .item(let item) where item.isGroup:
                left.append(.leave(item.ref, enter(item.ref)))
                left += items(item.ref).reversed().map(Step.item)
            case .item(let item): visit(item.ref)
            case .leave(let ref, let mark): leave(ref, mark)
            }
        }
    }
}
