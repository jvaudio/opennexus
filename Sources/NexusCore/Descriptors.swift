import Foundation

/// What a starter or diagram type is for, in the starter picker (M40).
public enum StarterCategory: String, CaseIterable, Sendable {
    case thinking, planning, process, architecture, security, software

    /// English; the UI looks it up in the string catalog.
    public var title: String {
        switch self {
        case .thinking: "Thinking"
        case .planning: "Planning"
        case .process: "Process"
        case .architecture: "Architecture"
        case .security: "Security"
        case .software: "Software"
        }
    }
}

/// Everything a diagram type says about itself, in one table (M39, D286). NexusCore,
/// NexusScene, NexusInterchange and NexusTheme read a type's traits from here and branch on
/// none of its ids (OPN-136); code a type needs is named by id (`inferenceProvider`,
/// `drawing`, rule providers). A type on the kit (OPN-134) is described by its package
/// (`kit`); the rest are `legacy` rows until OPN-136 stage C moves them.
public struct DiagramDescriptor: Sendable {
    /// Where `nodeTypes` came from. A label: nothing branches on it.
    public enum Palette: Sendable { case none, flow, threat, icons, sequence, kit }
    /// Where the type's inference came from. A label: nothing branches on it.
    public enum Inference: Sendable { case none, flow, dfd, architecture, sequence, kit }

    public var type: DiagramType
    /// English; the UI looks it up in the string catalog.
    public var name: String
    /// One line for the picker card.
    public var summary: String
    public var category: StarterCategory
    /// Search terms for the picker, in English (not localised).
    public var aliases: [String]
    public var structure: LayoutStructure
    /// The root topic of a new canvas.
    public var rootText: String
    /// A new topic's text at depth 1, and deeper; nil uses "Main Topic" and "Subtopic".
    public var mainTopicText: String?
    public var subtopicText: String?
    /// The type's colour on cards, recents and tabs (artboard 16).
    public var tint: String
    /// Technical types carry node types and graph layouts; hierarchy types convert
    /// losslessly with no questions.
    public var technical = false
    /// Converting to these asks the user to confirm first-level node types (artboard 10).
    public var asksForNodeTypes = false
    /// In these the central topic is the diagram's title, not a node in the graph.
    public var rootIsTitle = false
    public var palette = Palette.none
    public var inference = Inference.none
    /// Where the type sorts in `all`.
    public var order = 0
    /// The type's package, when it runs on the kit: node kinds and their styles, inference,
    /// connections, rules, layout options, hints and export mapping come from it.
    public var kit: DiagramTypePackage?
    /// The package whose rules and connections the type's canvases are checked against: a
    /// kit type's own, or for the threat model the data flow's, until it moves (OPN-136).
    public var ruleSource: DiagramTypePackage?

    // Traits the code used to switch on the type for (OPN-136). A kit type's come from its
    // package; each has the package key named.

    /// The node types it offers in pickers and the slash menu (`nodeKinds`).
    public var nodeTypes: [NodeTypeInfo] = []
    /// How an untyped topic gets a kind, as words (`inference`); also Convert's suggestions.
    public var inferenceTable: DiagramTypePackage.Inference?
    /// Inference that is code (`inference.provider`); when set it types every topic.
    public var inferenceProvider: DiagramInferenceProvider?
    /// The kind an importer writes onto a node whose shape names none, such as an imported
    /// Mermaid `A[x]` (`inference.imported`). Not inference's `otherwise`: a node left untyped
    /// is still inferred, and a stored kind would stop that.
    public var importKind: NodeType?
    /// Graph layouts: direction and spacing (`layout.direction`, `rankGap`, `nodeGap`), and
    /// per structure where another structure of the type runs differently (`layout.byStructure`).
    public var spacing = DiagramTypePackage.Spacing.standard
    public var spacingByStructure: [LayoutStructure: DiagramTypePackage.Spacing] = [:]
    /// The lanes a new canvas starts with; nil for a type without lanes (`lanes`).
    public var lanes: [Lane]?
    /// The scene's drawing code for typed nodes and flows, by id (`drawing`).
    public var drawing: String?
    /// How relationships draw (`relationships`).
    public var relationships = DiagramTypePackage.Relationships()
    /// Its canvases list STRIDE threats (`threats`).
    public var threats = false
    /// A trust boundary marks risk, drawn red and implying medium trust (`trustMarksRisk`).
    public var trustMarksRisk = false
    /// Export mappings: Mermaid flavour, PlantUML element (`export`).
    public var export = DiagramTypePackage.Export()
    /// The theme's default colouring of the type: branch, type or risk (`colorMode`).
    public var colorMode: String?

    // The interface's lists and code, by id (OPN-136 stage B): NexusCanvas reads these and
    // names no type.

    /// Its panels, cards and keys: NexusCanvas's `DiagramChrome` by id (`chrome`).
    public var chrome: String?
    /// The line drawing on its cards, by id (`thumbnail`); nil draws a mind map's hub.
    public var thumbnail: String?
    /// Its tile in Convert, and the words the assistant converts to it by (`convert`).
    public var convert = DiagramTypePackage.Convert()
    /// Its place among Home's New cards; nil leaves it to the starter picker (`home.order`).
    public var homeOrder: Int?
    /// The theme editor's colour-mode row it is set in (`colorModeRow`).
    public var colorModeRow: DiagramTypePackage.ColorModeRow?

    /// Laid out as lifelines (participants across, messages down), chosen by its structure's
    /// family, as every layout engine is: no tree flows, participants only, one slide per message.
    public var drawsLifelines: Bool { structure.family == "sequence" }

    /// The graph layout's direction and spacing for a canvas laid out as `structure`.
    public func spacing(for structure: LayoutStructure) -> DiagramTypePackage.Spacing {
        spacingByStructure[structure] ?? spacing
    }

    /// A new topic's text at `depth`. A floating topic (depth 0) takes the subtopic text
    /// where the type names one, else "Main Topic".
    public func topicText(depth: Int) -> String {
        switch depth {
        case 1: mainTopicText ?? "Main Topic"
        case 2...: subtopicText ?? "Subtopic"
        default: subtopicText ?? "Main Topic"
        }
    }

    static let teal = "#0F9F9A"
    static let violet = "#9B51E0"
    static let gold = "#E0A300"

    /// Every type, by `order`: the kit's packages and the legacy table, and inside
    /// `DiagramKit.withTypes` the packages it adds.
    public static var all: [DiagramDescriptor] { DiagramKit.added?.all ?? builtIn }

    /// The built-in types: the kit's packages and the legacy table, by `order`; never the
    /// types `withTypes` adds. Lists kept for the life of the process (the blank starters,
    /// the agent's tool schemas) read this, so a scope can't leave its types in them.
    public static let builtIn: [DiagramDescriptor] = {
        let admitted = DiagramKit.admit(DiagramKit.builtIns, beside: legacy.map { (type: $0.type, order: $0.order) })
        let placed = DiagramKit.place(admitted.packages, beside: legacy)
        DiagramKit.report(admitted.errors + placed.errors)
        return (legacy + placed.packages.map(DiagramDescriptor.init(package:))).sorted { $0.order < $1.order }
    }()

    /// Each built-in type's default colour mode, by id: the theme's `colorModes` start from it.
    public static let colorModes = defaultColorModes(of: builtIn)

    /// The colour modes `descriptors` name. The data flow diagram's stays "type" when its
    /// package didn't load, as the theme's table always had it.
    static func defaultColorModes(of descriptors: [DiagramDescriptor]) -> [String: String] {
        var modes = Dictionary(
            descriptors.compactMap { d in d.colorMode.map { (d.type.rawValue, $0) } },
            uniquingKeysWith: { first, _ in first })
        if modes[DiagramType.dfd.rawValue] == nil { modes[DiagramType.dfd.rawValue] = "type" }
        return modes
    }

    /// The types not yet on the kit (OPN-136 moves them), with their places in `all` and their
    /// interface (the tables below). The data flow diagram is a package (`Types/dfd`, OPN-135).
    static let legacy: [DiagramDescriptor] = legacyRows.map { row in
        var d = row
        d.chrome = legacyChrome[d.type]
        d.thumbnail = legacyThumbnails[d.type]
        d.convert = legacyConvert[d.type] ?? DiagramTypePackage.Convert()
        d.homeOrder = legacyHome[d.type]
        d.colorModeRow = legacyColorModeRows[d.type]
        return d
    }

    // The legacy types' interface, as NexusCanvas's lists and switches had it (OPN-136 stage
    // B), until their packages carry it (stage C). The data flow diagram's is in its package.

    /// The panels, cards and keys each turns on.
    static let legacyChrome: [DiagramType: String] = [
        .flowchart: "flow", .swimlane: "flow", .threatModel: "threatModel", .architecture: "architecture",
        .sequence: "sequence",
    ]

    /// The line drawing on each one's cards.
    static let legacyThumbnails: [DiagramType: String] = [
        .mindmap: "mindmap", .logic: "logic", .brace: "brace", .org: "org", .tree: "tree", .treeTable: "treeTable",
        .timeline: "timeline", .fishbone: "fishbone", .matrix: "matrix", .flowchart: "flowchart",
        .swimlane: "swimlane", .threatModel: "threatModel", .architecture: "architecture", .sequence: "sequence",
        .whiteboard: "whiteboard",
    ]

    /// Convert's tiles, featured 1–8 then more 1–7 (the whiteboard has none), and the words
    /// the assistant converts by, in the order it tried them.
    static let legacyConvert: [DiagramType: DiagramTypePackage.Convert] = [
        .mindmap: .init(tile: .featured, order: 1, words: ["mind map"], wordOrder: 10),
        .logic: .init(tile: .featured, order: 2, words: ["logic"], wordOrder: 11),
        .org: .init(tile: .featured, order: 3, words: ["org chart"], wordOrder: 6),
        .timeline: .init(tile: .featured, order: 4, words: ["timeline"], wordOrder: 7),
        .flowchart: .init(tile: .featured, order: 5, words: ["flowchart"], wordOrder: 2),
        .architecture: .init(tile: .featured, order: 7, words: ["architecture"], wordOrder: 3),
        .sequence: .init(tile: .featured, order: 8, words: ["sequence"], wordOrder: 4),
        .brace: .init(tile: .more, order: 1),
        .tree: .init(tile: .more, order: 2),
        .fishbone: .init(tile: .more, order: 3, words: ["fishbone"], wordOrder: 8),
        .matrix: .init(tile: .more, order: 4),
        .treeTable: .init(tile: .more, order: 5),
        .swimlane: .init(tile: .more, order: 6, words: ["swimlane"], wordOrder: 9),
        .threatModel: .init(tile: .more, order: 7, words: ["threat"], wordOrder: 5),
    ]

    /// Home's New cards, in order.
    static let legacyHome: [DiagramType: Int] = [
        .mindmap: 1, .flowchart: 2, .architecture: 4, .threatModel: 5, .sequence: 6, .whiteboard: 7,
    ]

    /// The theme editor's colour-mode rows.
    static let legacyColorModeRows: [DiagramType: DiagramTypePackage.ColorModeRow] = [
        .mindmap: .init(label: "Mind maps", modes: ["branch"]),
        .architecture: .init(label: "DFD · Architecture", modes: ["type", "branch"]),
        .threatModel: .init(label: "Threat model", modes: ["risk", "type"]),
    ]

    static let legacyRows: [DiagramDescriptor] = [
        DiagramDescriptor(
            type: .mindmap, name: "Mind Map", summary: "Ideas branching out from one central topic",
            category: .thinking, aliases: ["mind map", "mindmap", "brainstorm"], structure: .mindmapBalanced,
            rootText: "Central Topic", tint: teal, order: 1, colorMode: "branch"),
        DiagramDescriptor(
            type: .logic, name: "Logic Chart", summary: "A hierarchy that reads from left to right",
            category: .thinking, aliases: ["logic chart", "logic", "outline"], structure: .logicRight,
            rootText: "Central Topic", tint: teal, order: 2),
        DiagramDescriptor(
            type: .brace, name: "Brace Map", summary: "A whole and its parts, grouped by braces", category: .thinking,
            aliases: ["brace map", "brace", "parts"], structure: .braceRight, rootText: "Central Topic", tint: teal,
            order: 3),
        DiagramDescriptor(
            type: .org, name: "Org Chart", summary: "Teams and who reports to whom, top down", category: .planning,
            aliases: ["org chart", "organisation", "organization", "reporting"], structure: .orgDown,
            rootText: "Central Topic", mainTopicText: "Lead", subtopicText: "Member", tint: teal, order: 4),
        DiagramDescriptor(
            type: .tree, name: "Tree Chart", summary: "An indented hierarchy, like folders in a file tree",
            category: .thinking, aliases: ["tree chart", "tree", "hierarchy"], structure: .treeIndented,
            rootText: "Central Topic", tint: teal, order: 5),
        DiagramDescriptor(
            type: .treeTable, name: "Tree Table", summary: "A hierarchy laid out as the rows of a table",
            category: .planning, aliases: ["tree table", "table", "wbs", "work breakdown"], structure: .treeTable,
            rootText: "Central Topic", tint: gold, order: 6),
        DiagramDescriptor(
            type: .timeline, name: "Timeline", summary: "Events in order along a line", category: .planning,
            aliases: ["timeline", "roadmap", "history"], structure: .timelineHorizontal, rootText: "Timeline",
            mainTopicText: "Event", tint: gold, order: 7),
        DiagramDescriptor(
            type: .fishbone, name: "Fishbone", summary: "The causes behind one effect", category: .process,
            aliases: ["fishbone", "ishikawa", "root cause", "cause and effect"], structure: .fishboneLeft,
            rootText: "Central Topic", tint: teal, order: 8),
        DiagramDescriptor(
            type: .matrix, name: "Matrix", summary: "Topics in a grid of rows and columns", category: .thinking,
            aliases: ["matrix", "grid", "2x2", "swot"], structure: .matrix, rootText: "Central Topic", tint: teal,
            order: 9),
        DiagramDescriptor(
            type: .flowchart, name: "Flowchart", summary: "Steps and decisions from start to finish",
            category: .process, aliases: ["flowchart", "flow", "process", "workflow"], structure: .flowDown,
            rootText: "Start", mainTopicText: "Step", subtopicText: "Step", tint: violet, technical: true,
            palette: .flow, inference: .flow, order: 10, nodeTypes: DiagramCatalog.flowTypes,
            inferenceProvider: .flow, importKind: .process,
            spacing: .init(direction: "down", rankGap: 64, nodeGap: 64), drawing: "flowchart",
            relationships: .init(routedLine: "flow-vh"), export: .init(mermaid: "flowchart")),
        DiagramDescriptor(
            type: .swimlane, name: "Swimlane", summary: "A process split into lanes by who does each step",
            category: .process, aliases: ["swimlane", "swim lane", "cross-functional", "lanes"], structure: .swimlanes,
            rootText: "Central Topic", mainTopicText: "Step", subtopicText: "Step", tint: violet, technical: true,
            palette: .flow, inference: .flow, order: 11, nodeTypes: DiagramCatalog.flowTypes, inferenceProvider: .flow,
            // Lanes in columns flow down them, spaced as a flowchart (OPN-60).
            spacingByStructure: [.swimlaneColumns: .init(direction: "down", rankGap: 64, nodeGap: 56)],
            lanes: [Lane(id: "l1", title: "Lane 1"), Lane(id: "l2", title: "Lane 2")], drawing: "swimlane",
            export: .init(mermaid: "flowchart")),
        DiagramDescriptor(
            type: .threatModel, name: "Threat Model", summary: "A data flow with STRIDE threats for each element",
            category: .security, aliases: ["threat model", "threat", "stride", "security"], structure: .graphRight,
            rootText: "System", tint: "#D93A3F", technical: true, asksForNodeTypes: true, rootIsTitle: true,
            palette: .threat, inference: .dfd, order: 13, ruleSource: DiagramKit.package("dfd"),
            nodeTypes: DiagramCatalog.threatTypes, inferenceTable: NodeTypeSuggester.threatModelInference,
            drawing: "threatModel", threats: true, trustMarksRisk: true, export: .init(mermaid: "flowchart"),
            colorMode: "risk"),
        DiagramDescriptor(
            type: .architecture, name: "Architecture", summary: "Services, data stores and networks, drawn as icons",
            category: .architecture, aliases: ["architecture", "system design", "c4", "cloud", "infrastructure"],
            structure: .graphRight, rootText: "Platform", tint: "#1E8BE0", technical: true, asksForNodeTypes: true,
            rootIsTitle: true, palette: .icons, inference: .architecture, order: 14, nodeTypes: DiagramCatalog.icons,
            inferenceTable: NodeTypeSuggester.architectureInference,
            spacing: .init(direction: "right", rankGap: 110, nodeGap: 56), drawing: "architecture",
            relationships: .init(pillLabel: "boxed"), export: .init(mermaid: "flowchart", plantuml: "component"),
            colorMode: "type"),
        DiagramDescriptor(
            type: .sequence, name: "Sequence", summary: "Messages between participants, in order",
            category: .software, aliases: ["sequence", "uml", "lifeline", "messages"], structure: .sequence,
            rootText: "Sequence", tint: teal, technical: true, rootIsTitle: true, palette: .sequence,
            inference: .sequence, order: 15, nodeTypes: DiagramCatalog.sequencePalette,
            inferenceProvider: .participants, drawing: "sequence", export: .init(mermaid: "sequence")),
        DiagramDescriptor(
            type: .whiteboard, name: "Whiteboard", summary: "A plain canvas for loose ideas", category: .thinking,
            aliases: ["whiteboard", "freeform", "sketch"], structure: .mindmapBalanced, rootText: "Central Topic",
            tint: teal, order: 16),
    ]

    static let byType: [DiagramType: DiagramDescriptor] = Dictionary(
        builtIn.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first })

    /// A type's descriptor. A type from a newer file reads as a mind map named after its id.
    public static subscript(_ type: DiagramType) -> DiagramDescriptor {
        if let added = DiagramKit.added, let d = added.byType[type] { return d }
        return byType[type]
            ?? DiagramDescriptor(
                type: type, name: type.rawValue, summary: "", category: .thinking, aliases: [],
                structure: .mindmapBalanced, rootText: "Central Topic", tint: teal)
    }

    /// The hierarchy type a structure family belongs to (⌥⌘1–9 names its structures by
    /// it): the first hierarchy type laid out in that family, else Mind Map.
    public static func hierarchyType(for structure: LayoutStructure) -> DiagramType {
        all.first { !$0.technical && $0.structure.family == structure.family }?.type ?? .mindmap
    }

    /// The type a structure is named after on a canvas of type `canvas` (OPN-288): its
    /// hierarchy type; for a technical structure (flow, graph, lanes, lifelines), which no
    /// hierarchy type lays out, the canvas's own type when it lays out that way (the graph
    /// is Data Flow, Threat Model or Architecture), else the first technical type that does.
    public static func namingType(for structure: LayoutStructure, on canvas: DiagramType) -> DiagramType {
        let family = structure.family
        if let h = all.first(where: { !$0.technical && $0.structure.family == family }) { return h.type }
        if self[canvas].technical && self[canvas].structure.family == family { return canvas }
        return all.first { $0.technical && $0.structure.family == family }?.type ?? .mindmap
    }
}

extension DiagramDescriptor {
    /// A kit type's descriptor: everything from its package.
    public init(package p: DiagramTypePackage) {
        self.init(
            type: p.type, name: p.name, summary: p.summary, category: p.category, aliases: p.aliases,
            structure: p.layout.structure, rootText: p.rootText, mainTopicText: p.mainTopicText,
            subtopicText: p.subtopicText, tint: p.tint, technical: p.technical, asksForNodeTypes: p.asksForNodeTypes,
            rootIsTitle: p.rootIsTitle, palette: p.nodeKinds.isEmpty ? .none : .kit,
            inference: p.inference == nil ? .none : .kit, order: p.order, kit: p, ruleSource: p.rules == nil ? nil : p)
        nodeTypes = p.nodeTypes
        inferenceTable = p.inference
        inferenceProvider = p.inference?.provider.flatMap(DiagramKit.inferenceProvider)
        importKind = p.inference?.imported
        let l = p.layout
        if let direction = l.direction, let rankGap = l.rankGap, let nodeGap = l.nodeGap {
            spacing = .init(direction: direction, rankGap: rankGap, nodeGap: nodeGap)
        }
        spacingByStructure = l.byStructure
        lanes = p.lanes
        drawing = p.drawing
        relationships = p.relationships
        threats = p.threats
        trustMarksRisk = p.trustMarksRisk
        export = p.export
        colorMode = p.colorMode
        chrome = p.chrome
        thumbnail = p.thumbnail
        convert = p.convert
        homeOrder = p.home?.order
        colorModeRow = p.colorModeRow
    }
}
