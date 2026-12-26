import NexusCore

/// Topics while a file is read, each by its place in one list. A reader goes through a file with a list of what is
/// left and not with a function that calls itself for each level, so how deep a file is costs it no stack: the iPad's
/// import has 512 KB, and an Xmind map 24 deep ran out of it in debug (OPN-482).
struct TopicTree {
    private var made: [(topic: ITopic, parent: Int?)] = []

    /// A place for a topic, after those its parent has already; under nothing, it is the top of a tree.
    mutating func place(under parent: Int?) -> Int {
        made.append((ITopic(""), parent))
        return made.count - 1
    }

    /// The topic at a place, without those under it.
    subscript(place: Int) -> ITopic {
        get { made[place].topic }
        set { made[place].topic = newValue }
    }

    /// The trees, whole, by the places of their tops.
    consuming func trees() -> [Int: ITopic] {
        // Every topic is after the one it is under. So from the last back, each one's own are whole before it is
        // put under its parent, the last of them first.
        var under: [Int: [ITopic]] = [:]
        var tops: [Int: ITopic] = [:]
        while let (topic, parent) = made.popLast() {
            var topic = topic
            topic.children = (under.removeValue(forKey: made.count) ?? []).reversed()
            if let parent { under[parent, default: []].append(topic) } else { tops[made.count] = topic }
        }
        return tops
    }

    /// `tops` and all that is under them. `topic` makes one without those under it, before `under` is asked for
    /// them; `leave` comes after them all.
    static func read<Source>(
        _ tops: [Source], under: (Source) -> [Source], topic: (Source) -> ITopic, leave: (Source) -> Void = { _ in }
    ) -> [ITopic] {
        var tree = TopicTree()
        let places = tops.map { ($0, tree.place(under: nil)) }
        var left = places.reversed().map { (source: $0.0, at: $0.1, isLeft: false) }
        while let (source, at, isLeft) = left.popLast() {
            if isLeft {
                leave(source)
                continue
            }
            tree[at] = topic(source)
            left.append((source, at, true))
            left += under(source).map { ($0, tree.place(under: at), false) }.reversed()
        }
        let trees = tree.trees()
        return places.compactMap { trees[$0.1] }
    }
}

extension ITopic {
    /// Changes the first topic, itself and then those under it in outline order, that `match` accepts; false when
    /// there's none.
    mutating func change(where match: (ITopic) -> Bool, _ body: (inout ITopic) -> Void) -> Bool {
        if match(self) {
            body(&self)
            return true
        }
        // The way to it: which child at each level, looked for in the children at that level.
        var levels = [(topics: children, at: 0)]
        while let (topics, at) = levels.last {
            guard at < topics.count else {
                levels.removeLast()
                if !levels.isEmpty { levels[levels.count - 1].at += 1 }
                continue
            }
            if match(topics[at]) { break }
            levels.append((topics[at].children, 0))
        }
        guard !levels.isEmpty else { return false }
        let way = levels.map(\.at)
        levels = []
        // Taken apart down to it and put together again, since a change in place would call itself for each level.
        var above: [ITopic] = []
        var topic = self
        self = ITopic("")
        for i in way {
            let next = topic.children[i]
            topic.children[i] = ITopic("")
            above.append(topic)
            topic = next
        }
        body(&topic)
        for i in way.reversed() {
            var parent = above.removeLast()
            parent.children[i] = topic
            topic = parent
        }
        self = topic
        return true
    }
}
