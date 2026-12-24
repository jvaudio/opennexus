#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// A swimlane (artboard 19: CUSTOMER · SUPPORT · FINANCE).
public struct Lane: Hashable, Sendable, JSONRepresentable {
    public var id: String
    public var title: String
    public var extra: [String: JSONValue] = [:]

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    public init(json: JSONValue, path: String) throws {
        var r = try ObjectReader(json, path: path)
        id = try r.string("id")
        title = try r.optionalString("title") ?? ""
        extra = r.leftovers
    }

    public var json: JSONValue {
        var w = ObjectWriter(extra: extra)
        w.set("id", id)
        w.set("title", title)
        return w.value
    }
}

/// Where a DFD level was drilled from (⌘.).
public struct LevelLink: Hashable, Sendable, JSONRepresentable {
    public var canvas: CanvasID
    public var node: NodeID
    public var extra: [String: JSONValue] = [:]

    public init(canvas: CanvasID, node: NodeID) {
        self.canvas = canvas
        self.node = node
    }

    public init(json: JSONValue, path: String) throws {
        var r = try ObjectReader(json, path: path)
        canvas = CanvasID(try r.string("canvas"))
        node = NodeID(try r.string("node"))
        extra = r.leftovers
    }

    public var json: JSONValue {
        var w = ObjectWriter(extra: extra)
        w.set("canvas", canvas.rawValue)
        w.set("node", node.rawValue)
        return w.value
    }
}

/// Canvas-level technical-diagram state. Per-node facts (type, edge label, lane) live on
/// the nodes so they travel with copy, move and delete.
public struct DiagramData: Hashable, Sendable, JSONRepresentable {
    public var lanes: [Lane] = []
    /// Rule-check violations the user chose to ignore (`DFDRules.Violation.id`).
    public var ignoredRules: [String] = []
    /// For a drilled DFD level: the process it details, and that process's number
    /// (sub-processes number 2.1, 2.2 …).
    public var parent: LevelLink?
    public var levelNumber: String?
    /// DFD view: `level` (default) or `context` (Level 0).
    public var view: String = "level"
    /// Threat model: tint elements by their highest open risk.
    public var colorByRisk: Bool = false
    /// The hierarchy structure in use before converting to a technical type, restored
    /// when converting back.
    public var previousStructure: LayoutStructure?
    /// A swimlane's lanes when they aren't rows (`swimlane.columns`), kept while the canvas
    /// is another type and restored when it's a swimlane again (OPN-289). Nothing else reads it.
    public var swimlaneStructure: LayoutStructure?
    public var extra: [String: JSONValue] = [:]

    public init() {}

    public var isEmpty: Bool {
        lanes.isEmpty && ignoredRules.isEmpty && parent == nil && levelNumber == nil && view == "level" && !colorByRisk
            && previousStructure == nil && swimlaneStructure == nil && extra.isEmpty
    }

    public init(json: JSONValue, path: String) throws {
        var r = try ObjectReader(json, path: path)
        lanes = try r.array("lanes").enumerated().map { try Lane(json: $1, path: "\(path).lanes[\($0)]") }
        ignoredRules = try r.strings("ignoredRules")
        if let p = r.raw("parent"), p != .null { parent = try LevelLink(json: p, path: "\(path).parent") }
        levelNumber = try r.optionalString("levelNumber")
        view = try r.optionalString("view") ?? "level"
        colorByRisk = try r.bool("colorByRisk", default: false)
        previousStructure = try r.optionalString("previousStructure").map(LayoutStructure.init(rawValue:))
        swimlaneStructure = try r.optionalString("swimlaneStructure").map(LayoutStructure.init(rawValue:))
        extra = r.leftovers
    }

    public var json: JSONValue {
        var w = ObjectWriter(extra: extra)
        if !lanes.isEmpty { w.set("lanes", .array(lanes.map(\.json))) }
        w.set("ignoredRules", ignoredRules, omitEmpty: true)
        if let parent { w.set("parent", parent.json) }
        w.set("levelNumber", levelNumber)
        if view != "level" { w.set("view", view) }
        w.set("colorByRisk", colorByRisk, omitting: false)
        w.set("previousStructure", previousStructure?.rawValue)
        w.set("swimlaneStructure", swimlaneStructure?.rawValue)
        return w.value
    }
}

// MARK: Node types

extension NodeType {
    // Flowchart (S5)
    public static let start: NodeType = "start"
    public static let end: NodeType = "end"
    public static let process: NodeType = "process"
    public static let decision: NodeType = "decision"
    public static let io: NodeType = "io"
    public static let document: NodeType = "document"
    // DFD (S6)
    public static let entity: NodeType = "entity"
    public static let store: NodeType = "store"
    // Threat model (S7)
    public static let threat: NodeType = "threat"
    public static let mitigation: NodeType = "mitigation"
    public static let asset: NodeType = "asset"
    // Sequence (S9)
    public static let participant: NodeType = "participant"
    public static let umlClass: NodeType = "class"
    // Class diagram (OPN-138)
    public static let attribute: NodeType = "attribute"
    public static let method: NodeType = "method"
    // Entity relationship diagram (OPN-139); its entities are `entity`, as a DFD's are.
    public static let primaryKey: NodeType = "key"
    public static let column: NodeType = "column"
    // State machine (OPN-140); its start and end are `start` and `end`, as a flowchart's are.
    public static let state: NodeType = "state"
}

/// What a node type looks like and how it is named (artboards 13, 19–23).
public struct NodeTypeInfo: Sendable, Equatable {
    public var id: NodeType
    public var name: String
    /// Small caps label: outside the node in flowcharts and DFDs, inside (as a kicker)
    /// on architecture nodes.
    public var caption: String
    /// The slash-menu slug (`/db`).
    public var slug: String
    /// A shape from `ShapeLibrary`.
    public var shape: String
    /// Look family the renderer maps to theme colours.
    public var look: Look
    /// Icon from the technical icon set, if any.
    public var icon: String?
    public var category: String
    /// The style layer a kit type's kind adds under a topic's own style (its package's
    /// `nodeKinds[].style`); nil draws the kind by its look.
    public var style: TopicStyle?
    /// The protocol an edge into a node of the kind is labelled with by default (artboard 22).
    public var edgeProtocol: String?
    /// The STRIDE categories that apply to the kind (STRIDE per element, artboard 21).
    public var stride: [Stride] = []

    public enum Look: String, Sendable {
        case terminal, step, decision, io, entity, process, store, threat, mitigation, asset, icon, participant
    }
}

public enum DiagramCatalog {
    /// The 32 technical icons (artboard 13): the architecture diagram's kinds, from its package
    /// (OPN-136 stage C), with their slugs, categories, styles and protocols. The icon library and
    /// the slash menu offer them on every type, and an icon kind on a canvas of a type that
    /// doesn't offer it draws as architecture's. The sequence's four icons are its own kinds.
    public static let icons: [NodeTypeInfo] = DiagramKit.package("architecture")?.nodeTypes ?? []

    /// The flowchart's kinds, from its package (OPN-136 stage C): a flow kind on a canvas of a
    /// type that doesn't offer it draws as the flowchart's.
    static let flowTypes: [NodeTypeInfo] = DiagramKit.package("flowchart")?.nodeTypes ?? []

    /// The threat model's kinds, from its package (OPN-136 stage C): a data flow, threat,
    /// mitigation or asset kind on a canvas of a type that doesn't offer it draws as the threat
    /// model's.
    static let threatTypes: [NodeTypeInfo] = DiagramKit.package("threatModel")?.nodeTypes ?? []

    /// Node types a diagram offers in pickers and the slash menu: its descriptor's.
    public static func nodeTypes(for type: DiagramType) -> [NodeTypeInfo] { DiagramDescriptor[type].nodeTypes }

    public static func info(_ t: NodeType, in type: DiagramType) -> NodeTypeInfo? {
        nodeTypes(for: type).first { $0.id == t } ?? icons.first { $0.id == t }
            ?? (flowTypes + threatTypes).first { $0.id == t }
    }

    // MARK: Diagram traits

    /// Hierarchy types convert losslessly with no questions; technical ones carry node
    /// types and graph layouts.
    public static func isTechnical(_ t: DiagramType) -> Bool { DiagramDescriptor[t].technical }

    /// Converting to these asks the user to confirm first-level node types (artboard 10).
    public static func asksForNodeTypes(_ t: DiagramType) -> Bool { DiagramDescriptor[t].asksForNodeTypes }

    /// In these the central topic is the diagram's title, not a node in the graph.
    public static func rootIsTitle(_ t: DiagramType) -> Bool { DiagramDescriptor[t].rootIsTitle }

    /// Whether an export writes the central topic as the title, joined to nothing (OPN-388).
    public static func hasTitle(_ t: DiagramType) -> Bool { isTechnical(t) && rootIsTitle(t) }

    /// The structure a type lays out with.
    public static func structure(for t: DiagramType) -> LayoutStructure { t.defaultStructure }

    /// The type a node has in this diagram: explicit, else inferred.
    public static func effectiveType(_ id: NodeID, in canvas: Canvas, parents: [NodeID: NodeID]? = nil) -> NodeType? {
        guard let node = canvas.nodes[id] else { return nil }
        if let t = node.nodeType { return t }
        let d = DiagramDescriptor[canvas.type]
        if let provider = d.inferenceProvider { return provider.kind(id, node, canvas, parents) }
        guard let inference = d.inferenceTable else { return nil }
        return id == canvas.root ? inference.root : inference.kind(for: node.text)
    }
}

/// Inference that is code (OPN-136), named by a package's `inference.provider` as rule checks
/// are by `rules.provider`: what can't be said as words to match, such as a question being a
/// decision or a participant being the root's child. Data-only packs can name these and no other.
public struct DiagramInferenceProvider: Sendable {
    public let id: String
    /// Every kind it can return. A package naming it must have each among its node kinds
    /// (`DiagramKit.problems`), so an inferred kind always draws as the package says.
    public let kinds: [NodeType]
    /// The kind of the untyped topic `id` (`node`) on `canvas`; `parents` when the caller has them.
    let kind: @Sendable (_ id: NodeID, _ node: Node, _ canvas: Canvas, _ parents: [NodeID: NodeID]?) -> NodeType?

    /// Flowcharts and swimlanes: the root starts, a question decides, a leaf that reads as an
    /// ending ends, the rest are steps.
    public static let flow = DiagramInferenceProvider(id: "flow", kinds: [.start, .decision, .end, .process]) {
        id, node, canvas, _ in
        if id == canvas.root { return .start }
        let text = node.text.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("?") { return .decision }
        if node.children.isEmpty, NodeTypeSuggester.looksTerminal(text) { return .end }
        return .process
    }

    /// Sequences: the root's children are the participants; nothing else is typed.
    public static let participants = DiagramInferenceProvider(id: "participants", kinds: [.participant]) {
        id, _, canvas, parents in
        guard id != canvas.root else { return nil }
        let p = parents ?? canvas.parentMap()
        return p[id] == canvas.root ? .participant : nil
    }

    /// Class diagrams (OPN-138): the root's children and floating topics are classes, and every
    /// topic under one is a member of it: a method when its text has a parenthesis, as Mermaid
    /// tells them apart, else an attribute.
    public static let classes = DiagramInferenceProvider(id: "classes", kinds: [.umlClass, .attribute, .method]) {
        id, node, canvas, parents in
        guard id != canvas.root else { return nil }
        let p = parents ?? canvas.parentMap()
        guard let parent = p[id], parent != canvas.root else { return .umlClass }
        return node.text.contains("(") ? .method : .attribute
    }

    /// Entity relationship diagrams (OPN-139): the root's children and floating topics are
    /// entities, and every topic under one is a column of it: a key when it is written as a
    /// primary key (`int id PK`), else a column.
    public static let entities = DiagramInferenceProvider(id: "entities", kinds: [.entity, .primaryKey, .column]) {
        id, node, canvas, parents in
        guard id != canvas.root else { return nil }
        let p = parents ?? canvas.parentMap()
        guard let parent = p[id], parent != canvas.root else { return .entity }
        return ERColumn(node.text)?.isPrimaryKey == true ? .primaryKey : .column
    }

    /// C4 diagrams (OPN-141): by the last word of the name, the first line. The lines under it are
    /// the description, whose words say what it does and not what it is ("Lets customers pay"). A
    /// technology in brackets on the second line makes it a container; anything else is a system.
    public static let systems = DiagramInferenceProvider(
        id: "systems", kinds: ["person", "db", "queue", "container", "system"]
    ) { id, node, canvas, _ in
        guard id != canvas.root else { return nil }
        let lines = node.text.split(separator: "\n", omittingEmptySubsequences: false)
        let words = (lines.first ?? "").lowercased().split { !$0.isLetter && !$0.isNumber }
        let word = words.last.map(String.init) ?? ""
        if systemWords.db.contains(word) { return "db" }
        if systemWords.queue.contains(word) { return "queue" }
        if lines.count > 1, lines[1].hasPrefix("["), lines[1].hasSuffix("]") { return "container" }
        return systemWords.person.contains(word) ? "person" : "system"
    }

    private static let systemWords: (person: Set<String>, db: Set<String>, queue: Set<String>) = (
        [
            "person", "people", "user", "users", "customer", "customers", "admin", "admins", "administrator",
            "administrators", "staff", "employee", "employees", "operator", "operators", "visitor", "visitors",
        ],
        ["database", "db", "datastore", "postgres", "postgresql", "mysql", "mongodb"], ["queue", "queues", "broker"]
    )
}

/// Heuristic node-type suggestions (✦). Deterministic and local; M6 swaps in the
/// on-device model and keeps these as the fallback.
public enum NodeTypeSuggester {
    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    static func matches(_ text: String, _ keys: [String]) -> Bool {
        let lower = text.lowercased()
        let w = words(text)
        return keys.contains { k in k.contains(" ") ? lower.contains(k) : w.contains(k) }
    }

    static func looksTerminal(_ text: String) -> Bool {
        matches(text, ["done", "end", "finish", "finished", "stop", "complete", "completed", "refunded", "exit"])
    }

    /// External entity, process or data store: the data flow package's inference (OPN-135).
    public static func dfd(_ text: String) -> NodeType {
        dfdInference?.kind(for: text) ?? .process
    }

    static let dfdInference = DiagramKit.package("dfd")?.inference

    /// One of the 32 architecture icons: the architecture package's inference (OPN-136 stage C),
    /// the first icon whose words the text has, else a service.
    public static func architecture(_ text: String) -> NodeType {
        architectureInference?.kind(for: text) ?? "service"
    }

    static let architectureInference = DiagramKit.package("architecture")?.inference

    /// A suggestion for the Convert dialog's "Confirm node types" step: the type's words,
    /// else the data flow diagram's.
    public static func suggest(_ text: String, for type: DiagramType) -> NodeType {
        DiagramDescriptor[type].inferenceTable?.kind(for: text) ?? dfd(text)
    }
}

// MARK: Convert (⌥⌘T)

extension CanvasEditor {
    /// Changes the diagram type in one step. Content (nodes, text, hierarchy,
    /// relationships, elements) is never touched; confirmed node types are set only
    /// where given. Converting back to a hierarchy type restores the structure in use
    /// before the first technical conversion, and back to a swimlane, its lanes' direction
    /// (OPN-289).
    public mutating func convert(to type: DiagramType, nodeTypes: [NodeID: NodeType] = [:]) {
        let from = canvas.type
        guard from != type || !nodeTypes.isEmpty else { return }
        for (id, t) in nodeTypes where self[id] != nil && self[id]?.nodeType != t {
            update(id) { $0.nodeType = t }
        }
        updateMeta { c in
            let wasTechnical = DiagramCatalog.isTechnical(c.type)
            let toTechnical = DiagramCatalog.isTechnical(type)
            if !wasTechnical && toTechnical {
                c.diagram.previousStructure = c.layout.structure
            }
            // Lanes in columns: kept aside while the canvas is another type.
            if DiagramDescriptor[c.type].lanes != nil && c.layout.structure != c.type.defaultStructure {
                c.diagram.swimlaneStructure = c.layout.structure
            }
            c.type = type
            let defaultLanes = DiagramDescriptor[type].lanes
            if defaultLanes != nil, let lanes = c.diagram.swimlaneStructure {
                c.layout.structure = lanes.family == type.defaultStructure.family ? lanes : type.defaultStructure
                c.diagram.swimlaneStructure = nil
            } else if toTechnical {
                c.layout.structure = type.defaultStructure
            } else if let previous = c.diagram.previousStructure, previous.family == type.defaultStructure.family {
                c.layout.structure = previous
                c.diagram.previousStructure = nil
            } else {
                c.layout.structure = type.defaultStructure
                c.diagram.previousStructure = nil
            }
            if let defaultLanes, c.diagram.lanes.isEmpty { c.diagram.lanes = defaultLanes }
        }
    }
}

// MARK: Protocol labels (architecture, artboard 22)

extension DiagramCatalog {
    /// The protocol an edge into a node of this type defaults to: the icon's.
    public static func defaultProtocol(for t: NodeType?) -> String? {
        guard let t else { return nil }
        return icons.first { $0.id == t }?.edgeProtocol
    }

    /// The protocol an edge into a node of kind `t` defaults to on a `diagram`: the kind's own
    /// among the type's kinds (`nodeKinds[].protocol`; on an architecture diagram, the icon's).
    public static func defaultProtocol(for t: NodeType?, in diagram: DiagramType) -> String? {
        guard let t else { return nil }
        return nodeTypes(for: diagram).first { $0.id == t }?.edgeProtocol
    }

    /// Suggestions while editing an architecture edge label, best first for the target.
    public static func protocolSuggestions(for t: NodeType?) -> [String] {
        protocolList(first: defaultProtocol(for: t))
    }

    /// Suggestions while editing an edge label on a `diagram`, its kind's protocol first.
    public static func protocolSuggestions(for t: NodeType?, in diagram: DiagramType) -> [String] {
        protocolList(first: defaultProtocol(for: t, in: diagram))
    }

    static func protocolList(first d: String?) -> [String] {
        let all = ["HTTPS", "gRPC", "SQL · 5432", "RESP", "AMQP", "Kafka", "WebSocket", "GraphQL", "SMTP", "SSH"]
        guard let d else { return all }
        return [d] + all.filter { $0 != d }
    }
}

extension Canvas {
    /// On a type whose kinds draw in compartments (`DiagramDescriptor.compartments`, a class
    /// diagram's attributes and methods; OPN-138): every topic under a top-level topic (one of
    /// the root's children, or a floating topic), mapped to that topic, the box it draws in.
    /// Empty on every other type.
    public func compartmentOwners(parents: [NodeID: NodeID]? = nil) -> [NodeID: NodeID] {
        guard !DiagramDescriptor[type].compartments.isEmpty else { return [:] }
        var out: [NodeID: NodeID] = [:]
        for top in (nodes[root]?.children ?? []) + floating {
            for id in subtree(top) where id != top { out[id] = top }
        }
        return out
    }

    /// The topics a class diagram draws as boxes: the root's children and floating topics,
    /// in that order; empty on a type without compartments.
    public var compartmentTops: [NodeID] {
        DiagramDescriptor[type].compartments.isEmpty ? [] : (nodes[root]?.children ?? []) + floating
    }
}
