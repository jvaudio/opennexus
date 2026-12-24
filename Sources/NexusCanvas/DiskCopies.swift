import Foundation
import NexusCore
import NexusFormat
import NexusReplica
import NexusScene

/// Something the file held at one reading that the document would no longer hold once the
/// "(changed on disk)" canvas showing it is gone: some of a topic's fields (with the subtopics
/// that go with them), or some of the canvas's settings.
struct FileValue {
    /// The topic it belongs to, then the topics above it, nearest first. Empty for settings.
    var path: [NodeID] = []
    /// The topic as it's kept, and what's kept under it, by their ids in the file.
    var branch: [NodeID: Node] = [:]
    /// Each kept topic's fields that would be lost, as the document format writes them.
    var fields: [NodeID: [String: JSONValue]] = [:]
    var settings: [String: JSONValue] = [:]
    /// When the file was read.
    var readAt: Date

    func isSame(as other: FileValue) -> Bool {
        path.first == other.path.first && fields == other.fields && settings == other.settings
    }
}

/// A "(changed on disk)" canvas a clash with the file left, while the document is open
/// (OPN-306, OPN-337).
struct DiskCopy {
    var copy: CanvasID
    /// The canvas as it was left: one that differs now has been edited.
    var canvas: Canvas
    /// The file's own canvas at that reading: no headings, its own title, and its links as the
    /// file has them, not as they were rewritten for the copy (D783).
    var file: Canvas
    var readAt: Date
    /// Values from before that, under headings on this canvas.
    var values: [FileValue] = []
    /// Each reading of the file since that clashed: what it held, and the base it was merged
    /// against.
    var later: [(file: Canvas?, base: Canvas?)] = []

    /// What the file's side here holds that the document would lose if this canvas went and
    /// `new`, the latest file side, stayed beside the `window`'s canvas (D663, D726). Field by
    /// field: each stored field of each topic, and each canvas setting, as the document format
    /// writes them. A value isn't lost when `new` or `window` holds it, or when a later clash's
    /// base held exactly it and the file then held something else: the file itself replaced it,
    /// as a merge without any copy would have taken. An empty list or text is no value.
    func lost(to new: Canvas, window: Canvas?) -> [FileValue] {
        let old = file
        func missing(_ old: [String: JSONValue], _ part: (Canvas?) -> [String: JSONValue]) -> [String: JSONValue] {
            let (there, here) = (part(new), part(window))
            let readings = self.later.map { (file: part($0.file), base: part($0.base)) }
            return old.filter { field, v in
                v != .array([]) && v != .string("") && !Self.holds(there[field], v) && !Self.holds(here[field], v)
                    && !readings.contains { $0.base[field] == v && $0.file[field] != v }
            }
        }
        func gone(_ id: NodeID) -> [String: JSONValue] {
            guard let node = old.nodes[id], node != new.nodes[id], node != window?.nodes[id] else { return [:] }
            var lost = missing(Self.fields(node)) { Self.fields($0?.nodes[id]) }
            // Subtopics that are nowhere else are kept as topics. The list itself is lost only
            // when the ones that are left were moved.
            let left = node.children.filter { new.nodes[$0] != nil || window?.nodes[$0] != nil }
            let list = JSONValue.array(left.map { .string($0.rawValue) })
            if [new, window].contains(where: { Self.holds(Self.fields($0?.nodes[id])["children"], list) }) {
                lost["children"] = nil
            }
            return lost
        }
        var out: [FileValue] = []
        var parent: [NodeID: NodeID] = [:]
        for (p, n) in old.nodes { for c in n.children { parent[c] = p } }
        /// Kept already, whole, under a topic above.
        var kept = Set<NodeID>()
        var seen = Set<NodeID>()
        var stack = Array(old.tops.reversed())
        while let id = stack.popLast() {
            guard seen.insert(id).inserted, let node = old.nodes[id] else { continue }
            stack += node.children.reversed()
            guard !kept.contains(id) else { continue }
            let lost = gone(id)
            guard !lost.isEmpty else { continue }
            var value = FileValue(readAt: readAt)
            var up: NodeID? = id
            while let x = up, !value.path.contains(x) {
                value.path.append(x)
                up = parent[x]
            }
            value.fields[id] = lost
            let isGone = new.nodes[id] == nil
            value.branch[id] = Self.keeping(node, lost, whole: isGone)
            // Its subtopics, when the topic or its list of them is lost: whole where they're
            // nowhere else, by name where they are.
            var under = isGone || lost["children"] != nil ? [id] : []
            while let p = under.popLast() {
                for c in old.nodes[p]?.children ?? [] where value.branch[c] == nil {
                    guard let child = old.nodes[c] else { continue }
                    value.branch[p]?.children.append(c)
                    guard new.nodes[c] == nil, window?.nodes[c] == nil else {
                        value.branch[c] = Self.keeping(child, [:], whole: false)
                        continue
                    }
                    let lost = gone(c)
                    if !lost.isEmpty { value.fields[c] = lost }
                    value.branch[c] = Self.keeping(child, lost, whole: true)
                    kept.insert(c)
                    under.append(c)
                }
            }
            out.append(value)
        }
        let lost = missing(Self.settings(old)) { Self.settings($0) }
        if !lost.isEmpty { out.append(FileValue(settings: lost, readAt: readAt)) }
        return out
    }

    /// Whether `now` still has all of `v`: the same value, or a list with every one of its items
    /// in the same order (a subtopic or a marker added since loses nothing).
    static func holds(_ now: JSONValue?, _ v: JSONValue) -> Bool {
        if now == v { return true }
        guard let now = now?.arrayValue, let v = v.arrayValue else { return false }
        var rest = now[...]
        for item in v {
            guard let at = rest.firstIndex(of: item) else { return false }
            rest = rest[(at + 1)...]
        }
        return true
    }

    /// `canvas` with each value as a subtopic of its topic, or of the nearest topic above it that
    /// the canvas has, under a heading that says when the file was read (D726). Settings go under
    /// the central topic.
    static func placing(_ values: [FileValue], in canvas: Canvas) -> Canvas {
        var out = canvas
        var headings: [NodeID: [String: NodeID]] = [:]
        func add(_ node: Node, under parent: NodeID) -> NodeID {
            let id = out.makeNodeID()
            out.nodes[id] = node
            out.nodes[parent]?.children.append(id)
            return id
        }
        for value in values {
            let host = value.path.first { canvas.nodes[$0] != nil } ?? canvas.root
            let name = Loc.f("From the file at %@", value.readAt.formatted(date: .omitted, time: .shortened))
            let heading = headings[host]?[name] ?? add(Node(text: name), under: host)
            headings[host, default: [:]][name] = heading
            if !value.settings.isEmpty {
                var node = Node(text: Loc.t("Canvas settings"))
                node.metadata = written(value.settings)
                _ = add(node, under: heading)
            }
            var stack = value.path.first.map { [(id: $0, parent: heading)] } ?? []
            while let next = stack.popLast() {
                guard var node = value.branch[next.id] else { continue }
                let children = node.children
                node.children = []
                let id = add(node, under: next.parent)
                // Added in order: one level's subtopics are taken from the end.
                stack += children.reversed().map { (id: $0, parent: id) }
            }
        }
        return out
    }

    /// A topic as it's kept: all of it, or its text with the fields that would be lost. What only
    /// means something in its old place (its position, its level's canvas, the tasks it waits
    /// for) is written out as fields, so it can be read and nothing on the canvas depends on it.
    private static func keeping(_ node: Node, _ lost: [String: JSONValue], whole: Bool) -> Node {
        var out = node
        if !whole {
            // How the text reads goes with it.
            var o = fields(node).filter { ["text", "marks", "textFormat", "language"].contains($0.key) }
            for (field, v) in lost where field != "children" { o[field] = v }
            out = (try? Node(json: .object(o), path: "kept")) ?? Node(text: node.text)
        }
        out.kind = .topic
        out.children = []
        out.position = nil
        out.subCanvas = nil
        out.todo?.after = []
        let has = fields(out)
        out.metadata += written(lost.filter { $0.key != "children" && $0.key != "kind" && has[$0.key] != $0.value })
        return out
    }

    /// Values as a topic's fields (Data tab), by name.
    private static func written(_ values: [String: JSONValue]) -> [MetadataField] {
        values.sorted { $0.key < $1.key }.map {
            MetadataField(key: $0.key, value: $0.value.stringValue ?? CanonicalJSON.compact($0.value))
        }
    }

    /// `canvas` under an id no canvas of the document has had or will have, on any device: 122
    /// random bits, where `DocumentModel.add` counts up and takes the ids of deleted canvases
    /// again. An edit on its way to a copy that's gone then can't land on a newer one (D782).
    static func underNewID(_ canvas: Canvas) -> Canvas {
        var out = canvas
        out.id = CanvasID("disk-" + UUID().uuidString.lowercased())
        // Links the copy has to itself follow.
        for (id, n) in canvas.nodes {
            if let link = n.link, let t = TopicLink.parse(link), t.canvas == canvas.id {
                out.nodes[id]?.link = TopicLink.make(canvas: out.id, node: t.node)
            }
            if n.subCanvas == canvas.id { out.nodes[id]?.subCanvas = out.id }
        }
        let new = out.id
        if out.diagram.parent?.canvas == canvas.id { out.diagram.parent?.canvas = new }
        return out
    }

    private static func fields(_ node: Node?) -> [String: JSONValue] { node?.json.objectValue ?? [:] }

    /// The canvas's settings, its title among them: everything the format writes for it but its
    /// topics and id. Which topics float isn't one: each is kept as a topic.
    private static func settings(_ canvas: Canvas?) -> [String: JSONValue] {
        var o = canvas?.json.objectValue ?? [:]
        for k in ["nodes", "id", "floating"] { o[k] = nil }
        return o
    }
}

extension CollabSession {
    /// Nobody else is connected, as far as the relay has said, so a copy canvas can go without
    /// an edit to it being on its way (D727). The relay doesn't say who may only watch, so
    /// anyone counts. Not live: there's no telling, so no.
    var isAlone: Bool { client.status == .live && client.people.isEmpty && client.unnamed.isEmpty }

    /// One "(changed on disk)" canvas per canvas while the document is open (OPN-306, OPN-337): a
    /// new clash's copy, the file's latest side, takes the place of the ones earlier clashes
    /// left, and what the document would no longer hold is kept on it, under when the file was
    /// read (D726). Left as they are, beside the new one:
    /// - all of them while someone else is connected; they go at the first clash after that (D727),
    /// - one this window has open, until a clash when it isn't,
    /// - one someone has edited, for good.
    func foldingDiskCopies(_ r: Reopening, disk: DocumentModel, base: DocumentModel) -> DocumentModel {
        guard let store else { return r.model }
        var model = r.model
        let readAt = now()
        for (copy, source) in r.copiedFrom.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            guard let made = model.canvases.removeValue(forKey: copy) else { continue }
            let new = DiskCopy.underNewID(made)
            let copy = new.id
            model.canvases[copy] = new
            if let at = model.canvasOrder.firstIndex(of: made.id) { model.canvasOrder[at] = copy }
            let file = disk.canvases[source] ?? new
            // Edited or deleted since: the person's own, values and all.
            var earlier = (diskCopies[source] ?? []).filter {
                store.model.canvases[$0.copy] == $0.canvas && model.canvases[$0.copy] == $0.canvas
            }
            for i in earlier.indices {
                earlier[i].later.append((file: file, base: base.canvases[source]))
            }
            var entry = DiskCopy(copy: copy, canvas: new, file: file, readAt: readAt)
            let going = isAlone ? earlier.filter { !isOpen($0.copy) } : []
            if !going.isEmpty {
                var values: [FileValue] = []
                let window = model.canvases[source]
                let all = going.flatMap { $0.values + $0.lost(to: file, window: window) }
                for v in all where !values.contains(where: { $0.isSame(as: v) }) { values.append(v) }
                let folded = DiskCopy.placing(values, in: new)
                // Never a canvas the document couldn't be read back from.
                if folded.validate().count <= new.validate().count {
                    entry.canvas = folded
                    entry.values = values
                    model.canvases[copy] = folded
                    let gone = Set(going.map(\.copy))
                    model.canvasOrder.removeAll { $0 == copy }
                    let at = model.canvasOrder.firstIndex { gone.contains($0) } ?? model.canvasOrder.count
                    model.canvasOrder.insert(copy, at: at)
                    model.canvasOrder.removeAll { gone.contains($0) }
                    for id in gone {
                        model.canvases[id] = nil
                        folding[id] = copy
                    }
                    earlier.removeAll { gone.contains($0.copy) }
                }
            }
            diskCopies[source] = earlier + [entry]
        }
        return model
    }

    /// Whether someone in the session, or this window, is on that canvas now.
    func isOpen(_ canvas: CanvasID) -> Bool {
        myCanvas == canvas || people.contains { $0.presence?.canvas == canvas.rawValue }
    }
}
