import CryptoKit
import Foundation
import NexusCore
import NexusFormat

// MARK: Intermediate model

/// A topic as an importer sees it, before ids exist. `ref` is the source format's id, used to
/// resolve relationships, boundaries, summaries and links.
public struct ITopic: Sendable, Equatable {
    public var text: String
    public var ref: String?
    public var note: String?
    public var markers: [String] = []
    public var labels: [String] = []
    public var link: String?
    public var image: AssetRef?
    public var attachments: [AssetRef] = []
    public var todo: Bool?
    /// Task planning data (M11); wins over `todo` when both are set.
    public var task: ITask?
    /// Review comments, oldest first (M14).
    public var comments: [TopicComment] = []
    public var nodeType: NodeType?
    /// math for a topic that is one display formula (M48).
    public var textFormat: String?
    public var edgeLabel: String?
    public var structure: LayoutStructure?
    /// The topic's own style (Xmind's style properties, M18).
    public var style: TopicStyle?
    /// A built-in quick style the source names (OpenNexus's record in Xmind, D218).
    public var quickStyle: String?
    public var folded = false
    public var position: CanvasPoint?
    /// Source data OpenNexus doesn't use, kept on the node to be written back (D242).
    public var extra: [String: JSONValue] = [:]
    public var children: [ITopic] {
        get { branch?.topics ?? [] }
        _modify {
            if branch == nil {
                branch = Branch([])
            } else if !isKnownUniquelyReferenced(&branch) {
                branch = Branch(branch?.topics ?? [])
            }
            // One with nothing in it is none, so that two topics without children are the same.
            defer { if branch?.topics.isEmpty == true { branch = nil } }
            // Made just above when there was none.
            yield &branch!.topics
        }
    }
    /// Nil for a topic with no children.
    private var branch: Branch?

    /// A topic's children, held where letting go of them can be done one topic at a time. A tree of plain
    /// values is let go of by a function that calls itself for each level, and a chain of a few
    /// thousand steps ran out of a small stack there (OPN-459). Only `children` changes one, and only one
    /// nothing else holds, so it is as safe to share as a value.
    private final class Branch: @unchecked Sendable, Equatable {
        var topics: [ITopic]
        init(_ topics: [ITopic]) { self.topics = topics }

        deinit {
            guard topics.contains(where: { $0.branch != nil }) else { return }
            var left: [ITopic] = []
            swap(&left, &topics)
            while var t = left.popLast() {
                var inner = t.branch
                t.branch = nil
                if isKnownUniquelyReferenced(&inner), let inner {
                    left += inner.topics
                    inner.topics = []
                }
            }
        }

        /// Level by level, for the same reason.
        static func == (a: Branch, b: Branch) -> Bool {
            var left = [(a, b)]
            while let (a, b) = left.popLast() {
                if a === b { continue }
                guard a.topics.count == b.topics.count else { return false }
                for (x, y) in zip(a.topics, b.topics) {
                    guard x.isAlike(y), (x.branch == nil) == (y.branch == nil) else { return false }
                    if let p = x.branch, let q = y.branch { left.append((p, q)) }
                }
            }
            return true
        }
    }

    /// Whether two topics are the same but for their children.
    private func isAlike(_ other: ITopic) -> Bool {
        var (a, b) = (self, other)
        a.branch = nil
        b.branch = nil
        return a == b
    }

    public init(_ text: String, ref: String? = nil, children: [ITopic] = []) {
        self.text = text
        self.ref = ref
        self.children = children
    }

    /// It and every topic under it.
    public var count: Int {
        var n = 0
        var left = [self]
        while let t = left.popLast() {
            n += 1
            left += t.children
        }
        return n
    }
}

/// A task as an importer sees it: dependencies name other topics by `ref`.
public struct ITask: Sendable, Equatable {
    public struct Dependency: Sendable, Equatable {
        public var ref: String
        public var type: DependencyType
        public var lag: Int
        public init(ref: String, type: DependencyType = .finishToStart, lag: Int = 0) {
            self.ref = ref
            self.type = type
            self.lag = lag
        }
    }
    public var done = false
    public var start: TaskDate?
    public var due: TaskDate?
    public var owner: String?
    public var progress: Int?
    public var priority: Int?
    public var after: [Dependency] = []

    public init() {}

    public var isEmpty: Bool { self == ITask() }
}

/// A canvas as an importer sees it.
public struct ICanvas: Sendable, Equatable {
    public struct Link: Sendable, Equatable {
        public var from: String
        public var to: String
        public var label: String
        public var kind: String?
        /// Line, caps, dash, width and colour when the source sets them (nil: defaults).
        public var line: String?
        public var ends: [String]?
        public var dash: String?
        public var width: Double?
        public var color: String?
        /// pill, plain or boxed, when the source sets it.
        public var labelStyle: String?
        /// The source's id for the relationship, which kept data can name (D242).
        public var ref: String?
        public init(from: String, to: String, label: String = "", kind: String? = nil) {
            self.from = from
            self.to = to
            self.label = label
            self.kind = kind
        }
    }
    public struct Group: Sendable, Equatable {
        public var refs: [String]
        public var title: String
        /// The source's id for the boundary itself, which relationships can name.
        public var ref: String?
        /// Colour (hex), fill opacity, dash, line width and shape when the source sets
        /// them (nil: defaults).
        public var color: String?
        public var fillOpacity: Double?
        public var dash: String?
        public var width: Double?
        public var shape: String?
        /// What the boundary means (`Boundary.meaning`), when the source says.
        public var meaning: String?
        public init(refs: [String], title: String = "", ref: String? = nil) {
            self.refs = refs
            self.title = title
            self.ref = ref
        }
    }
    public struct Brace: Sendable, Equatable {
        public var parent: String
        public var from: String
        public var to: String
        public var topic: ITopic
        /// The source's id for the summary itself, which relationships can name.
        public var ref: String?
        /// Colour (hex), line width and bracket when the source sets them (nil: defaults).
        public var color: String?
        public var width: Double?
        public var bracket: String?
        public init(parent: String, from: String, to: String, topic: ITopic, ref: String? = nil) {
            self.parent = parent
            self.from = from
            self.to = to
            self.topic = topic
            self.ref = ref
        }
    }
    public struct Bubble: Sendable, Equatable {
        public var host: String
        public var topic: ITopic
        public init(host: String, topic: ITopic) {
            self.host = host
            self.topic = topic
        }
    }

    public var title: String
    public var type: DiagramType = .mindmap
    public var structure: LayoutStructure?
    public var root: ITopic
    public var floating: [ITopic] = []
    public var links: [Link] = []
    public var groups: [Group] = []
    public var summaries: [Brace] = []
    public var callouts: [Bubble] = []
    /// The marker legend (M14).
    public var legend: Legend?
    /// Theme and canvas-wide style, when the source has them (M18).
    public var style: CanvasStyle?
    /// The root was made up to hold several top-level topics (pasting drops it).
    public var synthesizedRoot = false
    /// Source data OpenNexus doesn't use, kept on the canvas (D242). An object
    /// `{"sourceRef": id}` anywhere in it becomes the element that id names in this file
    /// (`{"topic": "n5"}`, `{"relationship": "r1"}`, `{"boundary": "b1"}`,
    /// `{"summary": "s1"}`); the array entry holding one that names a missing element is
    /// dropped.
    public var extra: [String: JSONValue] = [:]

    public init(title: String, root: ITopic) {
        self.title = title
        self.root = root
    }

    /// Whether it has no topic of the source's: only a root made up for a title.
    var isEmpty: Bool {
        root.children.isEmpty && floating.isEmpty && (synthesizedRoot || DiagramCatalog.hasTitle(type))
    }

    public var topicCount: Int {
        root.count + floating.reduce(0) { $0 + $1.count } + summaries.reduce(0) { $0 + $1.topic.count }
            + callouts.reduce(0) { $0 + $1.topic.count }
    }
}

// MARK: Report

/// What an import produced and what it couldn't convert (artboard 33, "Import report").
public struct ImportReport: Sendable, Equatable {
    public var source: String
    public var format: String
    /// Sheets, pages or diagrams in the source.
    public var sheets = 0
    public var canvases = 0
    public var topics = 0
    public var markers = 0
    public var notes = 0
    /// Topics with task data, and the dependencies between them (M11).
    public var tasks = 0
    public var dependencies = 0
    /// Comments on topics (M14).
    public var comments = 0
    /// The rest of what converted (OPN-56), for the report's "Converted" line. Not in
    /// `text`, which golden files hold.
    public var labels = 0
    public var links = 0
    public var images = 0
    public var attachments = 0
    public var relationships = 0
    public var boundaries = 0
    public var summaries = 0
    public var callouts = 0
    /// Things not converted, in first-seen order, with how often each occurred.
    public private(set) var skipped: [(String, Int)] = []
    /// Things converted to the nearest OpenNexus equivalent rather than as they were (a
    /// purple flag that becomes a blue one), in first-seen order, with how often each
    /// occurred. They count as converted.
    public private(set) var approximated: [(String, Int)] = []

    public init(source: String, format: String) {
        self.source = source
        self.format = format
    }

    public mutating func skip(_ what: String, _ n: Int = 1) {
        if let i = skipped.firstIndex(where: { $0.0 == what }) {
            skipped[i].1 += n
        } else {
            skipped.append((what, n))
        }
    }

    public mutating func approximate(_ what: String, _ n: Int = 1) {
        if let i = approximated.firstIndex(where: { $0.0 == what }) {
            approximated[i].1 += n
        } else {
            approximated.append((what, n))
        }
    }

    /// One report for files merged together (OPN-360): their counts added up, and each line after
    /// the name of the file it's about. One file's is its own report; none, nil.
    public static func merged(_ reports: [ImportReport]) -> ImportReport? {
        guard let first = reports.first, reports.count > 1 else { return reports.first }
        let sameFormat = reports.allSatisfy { $0.format == first.format }
        var out = ImportReport(
            source: reports.map(\.source).joined(separator: ", "), format: sameFormat ? first.format : "")
        for r in reports {
            for count in Self.counters { out[keyPath: count] += r[keyPath: count] }
            for (what, n) in r.skipped { out.skip("\(r.source): \(what)", n) }
            for (what, n) in r.approximated { out.approximate("\(r.source): \(what)", n) }
        }
        return out
    }

    /// The counters, in declaration order.
    static var counters: [WritableKeyPath<ImportReport, Int>] {
        [
            \.sheets, \.canvases, \.topics, \.markers, \.notes, \.tasks, \.dependencies, \.comments, \.labels, \.links,
            \.images, \.attachments, \.relationships, \.boundaries, \.summaries, \.callouts,
        ]
    }

    public var notConverted: Int { skipped.reduce(0) { $0 + $1.1 } }
    public var approximations: Int { approximated.reduce(0) { $0 + $1.1 } }

    /// "· Audio note on “Kickoff” (not imported)", one line per kind.
    public var lines: [String] { skipped.map { $0.1 > 1 ? "\($0.0) ×\($0.1)" : $0.0 } }

    /// "Marker “flag-purple” → blue flag ×2", one line per kind.
    public var approximationLines: [String] { approximated.map { $0.1 > 1 ? "\($0.0) ×\($0.1)" : $0.0 } }

    /// Every counter, in declaration order; `==` compares them all, and a test checks a new
    /// stored counter can't be left out.
    public var counts: [Int] { Self.counters.map { self[keyPath: $0] } }

    public static func == (a: ImportReport, b: ImportReport) -> Bool {
        a.source == b.source && a.format == b.format && a.counts == b.counts
            && a.skipped.map(\.0) == b.skipped.map(\.0) && a.skipped.map(\.1) == b.skipped.map(\.1)
            && a.approximated.map(\.0) == b.approximated.map(\.0) && a.approximated.map(\.1) == b.approximated.map(\.1)
    }

    /// Plain-text form (golden files, the CLI).
    public var text: String {
        var s = "\(source) · \(format)\n"
        s += "\(sheets) sheets → \(canvases) canvases · \(topics) topics, \(markers) markers, \(notes) notes"
        if tasks > 0 { s += ", \(tasks) tasks, \(dependencies) dependencies" }
        if comments > 0 { s += ", \(comments) comments" }
        s += "\n"
        s += "\(notConverted) not converted\n"
        for l in lines { s += "· \(l)\n" }
        // Only when there are some, so reports without any read as before.
        if !approximated.isEmpty {
            s += "\(approximations) approximated\n"
            for l in approximationLines { s += "~ \(l)\n" }
        }
        return s
    }
}

/// An import's result: canvases (ids `c1`, `c2`, … unless the caller re-ids them),
/// their assets, and the report.
public struct Imported: Sendable {
    public var canvases: [Canvas]
    public var assets: [String: Data]
    public var report: ImportReport
    /// The file is a document of ours that keeps AI on the device.
    public var isLocked = false

    public init(canvases: [Canvas], assets: [String: Data] = [:], report: ImportReport) {
        self.canvases = canvases
        self.assets = assets
        self.report = report
    }

    public var document: DocumentModel {
        var doc = DocumentModel(canvases: canvases, assets: assets)
        if isLocked { doc.aiLocalOnly = true }
        return doc
    }
}

public enum ImportError: Error, Equatable, CustomStringConvertible {
    case unrecognised(String)
    case empty(String)
    case invalid(String, String)
    case encrypted(String)

    public var description: String {
        switch self {
        case .unrecognised(let n): "\(n): not a format OpenNexus can import"
        case .empty(let n): "\(n) is empty (if it lives in cloud storage, download it first)"
        case .invalid(let n, let why): "\(n): \(why)"
        case .encrypted(let n): "\(n) is password-protected; remove the password in its app first"
        }
    }
}

// MARK: Building canvases

public enum CanvasBuilder {
    /// Content-hashed asset names, as the app stores them.
    public static func assetName(_ data: Data, ext: String) -> String {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined().prefix(20)
        return "\(digest).\(ext.lowercased())"
    }

    /// Builds a canvas, resolving refs. Unresolved references are reported.
    ///
    /// No tree is deeper than `levels`. A canvas is opened with no more than `Canvas.maxDepth`, and what is
    /// deeper is cut off then, its connection lost (`Canvas.repair`). So a topic further down starts a tree of
    /// its own here, floating, with a relationship from the topic it was under (D912).
    public static func build(
        _ ic: ICanvas, id: CanvasID, levels: Int = Canvas.maxDepth, report: inout ImportReport
    ) -> Canvas {
        var c = Canvas(id: id, title: ic.title, type: ic.type, rootText: ic.root.text)
        if let s = ic.structure { c.layout.structure = s }
        if let s = ic.style { c.style = s }
        c.legend = ic.legend
        var refs: [String: NodeID] = [:]
        /// Source ids of boundaries and summaries, for relationships that end on them.
        var elementRefs: [String: RelationshipEnd] = [:]
        // Successors and the predecessors they name, resolved once every ref is known (a
        // successor needs no ref of its own).
        var waiting: [(NodeID, [ITask.Dependency])] = []
        func apply(_ t: ITopic, to id: NodeID) {
            var n = c.nodes[id] ?? Node(text: t.text)
            n.text = t.text
            if let note = t.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                n.note = Note(text: note)
                report.notes += 1
            }
            n.markers = t.markers
            report.markers += t.markers.count
            n.labels = t.labels
            report.labels += t.labels.count
            n.link = t.link
            n.image = t.image
            n.attachments = t.attachments
            if t.link != nil { report.links += 1 }
            if t.image != nil { report.images += 1 }
            report.attachments += t.attachments.count
            n.todo = t.todo.map { Todo(done: $0) }
            if let task = t.task {
                var todo = Todo(done: task.done)
                todo.start = task.start
                todo.due = task.due.map { d in task.start.map { max($0, d) } ?? d }
                todo.owner = task.owner
                todo.progress = task.progress.map { max(0, min(100, $0)) }
                if todo.progress == 100 { todo.done = true }
                n.todo = todo
                if let p = task.priority, (1...9).contains(p), n.priority == nil { n.priority = p }
                if !task.after.isEmpty { waiting.append((id, task.after)) }
                report.tasks += 1
            }
            n.comments = t.comments
            report.comments += t.comments.count
            n.nodeType = t.nodeType
            if let f = t.textFormat { n.textFormat = f }
            n.edgeLabel = t.edgeLabel
            n.structure = t.structure
            n.style = t.style
            n.quickStyle = t.quickStyle
            n.folded = t.folded && !t.children.isEmpty
            for (k, v) in t.extra { n.extra[k] = v }
            c.nodes[id] = n
            if let r = t.ref { refs[r] = id }
            report.topics += 1
        }
        let ranges = rangeLevels(ic)
        /// The connections of the topics that start a tree of their own.
        var continued: [(from: NodeID, to: NodeID, label: String)] = []
        /// Where among its siblings each topic is in the source.
        var places: [NodeID: Int] = [:]
        /// Each topic and then what is under it, before the next: that is the order of their ids.
        func add(_ topics: [ITopic], under parent: NodeID) {
            var left = topics.enumerated().reversed().map { (topic: $1, parent: parent, depth: 1, at: $0) }
            while let (t, parent, depth, at) = left.popLast() {
                let id = c.makeNodeID()
                places[id] = at
                // A summary's range stays under its parent, or it isn't drawn: the parent starts the tree then.
                let range = t.ref.flatMap { ranges[$0] } ?? 0
                let isTooDeep = depth >= max(levels, 1) || (range > 0 && range < levels && depth + range >= levels)
                c.nodes[id] = Node(text: t.text, kind: isTooDeep ? .floating : .topic)
                apply(t, to: id)
                if isTooDeep {
                    c.nodes[id]!.position = CanvasPoint(x: 0, y: 260 + Double(c.floating.count) * 80)
                    c.nodes[id]!.edgeLabel = nil
                    c.floating.append(id)
                    continued.append((parent, id, t.edgeLabel ?? ""))
                } else {
                    c.nodes[parent]!.children.append(id)
                }
                for (i, ch) in t.children.enumerated().reversed() {
                    left.append((ch, id, isTooDeep ? 1 : depth + 1, i))
                }
            }
        }
        apply(ic.root, to: c.root)
        c.nodes[c.root]!.kind = .root
        add(ic.root.children, under: c.root)
        for f in ic.floating {
            let id = c.makeNodeID()
            var n = Node(text: f.text, kind: .floating)
            n.position = f.position ?? CanvasPoint(x: 0, y: 260 + Double(c.floating.count) * 80)
            c.nodes[id] = n
            c.floating.append(id)
            apply(f, to: id)
            c.nodes[id]!.kind = .floating
            c.nodes[id]!.position = n.position
            add(f.children, under: id)
        }
        for s in ic.summaries {
            guard let parent = refs[s.parent], let from = refs[s.from], let to = refs[s.to] else {
                report.skip("Summary with a missing range")
                continue
            }
            let tid = c.makeNodeID()
            c.nodes[tid] = Node(text: s.topic.text, kind: .summary)
            apply(s.topic, to: tid)
            c.nodes[tid]!.kind = .summary
            add(s.topic.children, under: tid)
            let sid = "s\(c.summaries.count + 1)"
            var sm = Summary(id: sid, parent: parent, from: from, to: to, topic: tid)
            // The canvas's defaults under the summary's own (D245).
            sm.adopt(c.style.elements.summary)
            if let v = s.color { sm.color = v }
            if let v = s.width { sm.width = v }
            if let v = s.bracket { sm.bracket = v }
            c.summaries.append(sm)
            if let ref = s.ref { elementRefs[ref] = .summary(sid) }
        }
        for b in ic.callouts {
            guard let host = refs[b.host] else {
                report.skip("Callout on a missing topic")
                continue
            }
            let tid = c.makeNodeID()
            c.nodes[tid] = Node(text: b.topic.text, kind: .callout)
            apply(b.topic, to: tid)
            c.nodes[tid]!.kind = .callout
            c.callouts.append(Callout(id: "k\(c.callouts.count + 1)", host: host, topic: tid))
        }
        // Relationships may end on a boundary or a summary, which they name by id (D183).
        for g in ic.groups {
            let ids = g.refs.compactMap { refs[$0] }
            guard !ids.isEmpty else {
                report.skip("Boundary around missing topics")
                continue
            }
            let bid = "b\(c.boundaries.count + 1)"
            var b = Boundary(id: bid, nodes: ids, title: g.title)
            b.adopt(c.style.elements.boundary)
            if let v = g.color { b.color = v }
            if let v = g.fillOpacity { b.fillOpacity = v }
            if let v = g.dash { b.dash = v }
            if let v = g.width { b.width = v }
            if let v = g.shape { b.shape = v }
            if let v = g.meaning { b.meaning = v }
            c.boundaries.append(b)
            if let ref = g.ref, elementRefs[ref] == nil { elementRefs[ref] = .boundary(bid) }
        }
        func end(_ ref: String) -> RelationshipEnd? { refs[ref].map(RelationshipEnd.topic) ?? elementRefs[ref] }
        var linkRefs: [String: String] = [:]
        for l in ic.links {
            guard let from = end(l.from), let to = end(l.to) else {
                report.skip("Relationship to a missing topic")
                continue
            }
            var r = Relationship(id: "r\(c.relationships.count + 1)", from: from, to: to, label: l.label)
            r.adopt(c.style.elements.relationship, on: c.type)
            r.kind = l.kind
            if let v = l.line { r.line = v }
            if let v = l.ends, v.count == 2 { r.ends = v }
            if let v = l.dash { r.dash = v }
            if let v = l.width { r.width = v }
            if let v = l.color { r.color = v }
            if let v = l.labelStyle { r.labelStyle = v }
            c.relationships.append(r)
            if let ref = l.ref { linkRefs[ref] = r.id }
        }
        for l in continued {
            var r = Relationship(
                id: "r\(c.relationships.count + 1)", from: .topic(l.from), to: .topic(l.to), label: l.label)
            r.adopt(c.style.elements.relationship, on: c.type)
            r.extra[Relationship.continuesKey] = true
            c.relationships.append(r)
        }
        for (from, branches) in Dictionary(grouping: continued, by: \.from) {
            // Alone, or with others that all go on, a branch needs no place: they come in their order.
            guard let stayed = c.nodes[from]?.children, !stayed.isEmpty else { continue }
            for id in stayed + branches.map(\.to) {
                c.nodes[id]?.extra[Node.placeKey] = places[id].map { .number(Double($0)) }
            }
        }
        if !continued.isEmpty {
            report.approximate(
                CoreText.f("Branches over %lld levels deep, continued in new trees (every connection is kept)", levels),
                continued.count)
        }
        // Task dependencies name their predecessors by ref.
        for (id, after) in waiting {
            for d in after {
                guard let p = refs[d.ref], p != id else {
                    report.skip("Task dependency on a missing topic")
                    continue
                }
                guard !(c.nodes[id]?.todo?.after.contains { $0.task == p } ?? false) else { continue }
                if c.predecessors(of: p).contains(id) {
                    report.skip("Task dependency that would make a loop")
                    continue
                }
                if c.nodes[p]?.todo == nil { c.nodes[p]?.todo = Todo(done: false) }
                c.nodes[id]?.todo?.after.append(TaskDependency(task: p, type: d.type, lag: d.lag))
                report.dependencies += 1
            }
        }
        // Internal links ("xmind:#id", "#id") point at topics in this canvas.
        for (id, n) in c.nodes {
            guard let link = n.link else { continue }
            let target =
                link.hasPrefix("xmind:#")
                ? String(link.dropFirst(7)) : link.hasPrefix("#") ? String(link.dropFirst()) : nil
            if let target {
                c.nodes[id]!.link = refs[target].map { TopicLink.make(canvas: c.id, node: $0) }
                if refs[target] == nil { report.skip("Link to a topic in another file") }
            }
        }
        // Kept source data naming elements by the source's ids (D242).
        func resolve(_ v: JSONValue) -> JSONValue? {
            switch v {
            case .object(let o):
                if o.count == 1, let id = o["sourceRef"]?.stringValue {
                    if let n = refs[id] { return ["topic": .string(n.rawValue)] }
                    if let r = linkRefs[id] { return ["relationship": .string(r)] }
                    switch elementRefs[id] {
                    case .boundary(let b)?: return ["boundary": .string(b)]
                    case .summary(let s)?: return ["summary": .string(s)]
                    default: return nil
                    }
                }
                var out: [String: JSONValue] = [:]
                for (k, x) in o {
                    guard let r = resolve(x) else { return nil }
                    out[k] = r
                }
                return .object(out)
            case .array(let a): return .array(a.compactMap(resolve))
            default: return v
            }
        }
        for (k, v) in ic.extra { if let r = resolve(v) { c.extra[k] = r } }
        if ic.synthesizedRoot { LongestChain.noteMadeUpRoot(&c) }
        report.relationships += c.relationships.count
        report.boundaries += c.boundaries.count
        report.summaries += c.summaries.count
        report.callouts += c.callouts.count
        report.canvases += 1
        return c
    }

    /// For each topic with a summary over children of its, by ref: how many levels under it are to stay in its
    /// tree. That is one, and more when a child of its has a summary over its own.
    private static func rangeLevels(_ ic: ICanvas) -> [String: Int] {
        let parents = Set(ic.summaries.map(\.parent))
        guard !parents.isEmpty else { return [:] }
        var topics = [ic.root] + ic.floating + ic.summaries.map(\.topic)
        var i = 0
        while i < topics.count {
            topics += topics[i].children
            i += 1
        }
        var out: [String: Int] = [:]
        // Children come after their parents in the list, so backwards each finds its own done.
        for t in topics.reversed() {
            guard let ref = t.ref, parents.contains(ref) else { continue }
            out[ref] = 1 + (t.children.compactMap { $0.ref.flatMap { out[$0] } }.max() ?? 0)
        }
        return out
    }

    /// `ic` as a fragment to paste where a topic may have `levels` under it, itself among them: every tree of
    /// it, but not a root made up to hold them. The trees that go on with a branch float: they aren't joined to the
    /// topic it is pasted under, only to the one they go on from (OPN-490). A made-up root isn't pasted, so what it
    /// holds may be a level deeper here.
    public static func fragment(_ ic: ICanvas, id: CanvasID, levels: Int = Canvas.maxDepth) -> Canvas {
        var report = ImportReport(source: "Clipboard", format: "")
        let held = min(max(levels, 1), Canvas.maxDepth - 1) + 1
        let c = build(ic, id: id, levels: ic.synthesizedRoot ? held : levels, report: &report)
        var tops: [NodeID] = [c.root]
        if ic.synthesizedRoot { tops = c.nodes[c.root]?.children ?? [] }
        var f = c.fragment(tops + c.floating)
        let continued = c.relationships.filter(\.isContinuation).compactMap(\.to.topic)
        let floats = Set(continued)
        f.nodes[f.root]?.children.removeAll { floats.contains($0) }
        f.floating = continued
        return f
    }

    /// Builds several canvases with ids `c1…cN` and fills the report's counts.
    public static func build(_ list: [ICanvas], report: inout ImportReport) -> [Canvas] {
        list.enumerated().map { build($1, id: CanvasID("c\($0 + 1)"), report: &report) }
    }
}

// MARK: Shared helpers

enum XML {
    static func escape(_ s: String, attribute: Bool = true) -> String {
        var out = s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        if attribute {
            out = out.replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "\n", with: "&#10;")
        }
        return out
    }

    /// The root element of a file's XML (no network: external entities off).
    static func parse(_ data: Data, name: String) throws -> MiniXMLElement {
        do {
            return try MiniXML.read(data)
        } catch let refusal as MiniXML.Refusal {
            throw ImportError.invalid(name, refusal.why)
        }
    }
}

extension MiniXMLElement {
    func attr(_ name: String) -> String? { attribute(forName: name)?.stringValue }

    /// Direct child elements, optionally by local name (namespace prefixes ignored).
    func kids(_ local: String? = nil) -> [MiniXMLElement] {
        (children ?? []).compactMap { $0 as? MiniXMLElement }.filter {
            local == nil || $0.localName == local || $0.name == local
        }
    }

    func kid(_ local: String) -> MiniXMLElement? { kids(local).first }

    /// All descendants with this local name, in document order.
    func descendants(_ local: String) -> [MiniXMLElement] {
        var out: [MiniXMLElement] = []
        var left = Array(kids().reversed())
        while let e = left.popLast() {
            if e.localName == local || e.name == local { out.append(e) }
            left += e.kids().reversed()
        }
        return out
    }
}

extension StringProtocol {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
