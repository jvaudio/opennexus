#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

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
/// `drawing`, rule providers). Every built-in type is described by its package (`kit`,
/// OPN-134): `Types/<id>/` in NexusCore's bundle.
public struct DiagramDescriptor: Sendable {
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
    /// Where the type sorts in `all`.
    public var order = 0
    /// The type's package, when it runs on the kit: node kinds and their styles, inference,
    /// connections, rules, layout options, hints and export mapping come from it.
    public var kit: DiagramTypePackage?
    /// The package whose rules and connections the type's canvases are checked against: its
    /// own, when it has rules. A rule provider serving several types (the data flow rules serve
    /// the data flow diagram and the threat model) reads each canvas's own type's package here.
    public var ruleSource: DiagramTypePackage? { kit?.rules == nil ? nil : kit }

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
    /// The name of the drawing on its cards (`thumbnail`), where it borrows or lends one; its
    /// own is its package's `thumbnailLines`. Nil with no lines draws a mind map's hub.
    public var thumbnail: String?
    /// Its tile in Convert, and the words the assistant converts to it by (`convert`).
    public var convert = DiagramTypePackage.Convert()
    /// Its place among Home's New cards; nil leaves it to the starter picker (`home.order`).
    public var homeOrder: Int?
    /// The theme editor's colour-mode row it is set in (`colorModeRow`).
    public var colorModeRow: DiagramTypePackage.ColorModeRow?
    /// Kinds drawn inside the top-level topic they're under, one compartment each, in order
    /// (`compartments`; a class's attributes and methods). Empty for every other type.
    public var compartments: [NodeType] = []

    /// Laid out as lifelines (participants across, messages down), chosen by its structure's
    /// family, as every layout engine is: no tree flows, participants only, one slide per message.
    public var drawsLifelines: Bool { structure.family == Self.lifelineFamily }

    /// Whether the type's lines are links, with no direction: every edge kind has a plain line at
    /// both ends (a network's, OPN-142). The draw.io export then draws each line as it looks here,
    /// every boundary, and the title apart from the devices.
    public var drawsLinks: Bool {
        guard let kinds = kit?.edgeKinds, !kinds.isEmpty else { return false }
        return kinds.allSatisfy { $0.ends == ["none", "none"] }
    }

    /// The structure family laid out as lifelines (`sequence.*`). A package laid out so draws
    /// no tree edges as flows, so it needs no edge kind (`DiagramKit.problems`).
    public static let lifelineFamily = "sequence"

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

    /// Every type, by `order`: the kit's packages, and inside `DiagramKit.withTypes` the
    /// packages it adds.
    public static var all: [DiagramDescriptor] {
        let all = DiagramKit.added?.all ?? builtIn
        guard let failed = DiagramKit.failed else { return all }
        return all.filter { failed[$0.type] == nil }
    }

    /// The built-in types: the kit's packages, by `order`; never the types `withTypes` adds.
    /// Lists kept for the life of the process (the blank starters, the agent's tool schemas)
    /// read this, so a scope can't leave its types in them.
    public static let builtIn: [DiagramDescriptor] = placedBuiltIns.packages.map(DiagramDescriptor.init(package:))
        .sorted { $0.order < $1.order }

    /// The built-in packages that took their interface places, and why any didn't.
    static let placedBuiltIns: (packages: [DiagramTypePackage], errors: [DiagramKitError]) = {
        let placed = DiagramKit.place(DiagramKit.builtIns)
        DiagramKit.report(placed.errors)
        return placed
    }()

    /// Each type's default colour mode, by id, as its package names it: the built-ins', and
    /// inside `DiagramKit.withTypes` the types it adds (OPN-321). `Theme.colorMode(for:)` falls
    /// back to it for a type the theme names no mode for.
    public static var colorModes: [String: String] {
        guard let added = DiagramKit.added else { return builtInColorModes }
        return defaultColorModes(of: added.all)
    }

    /// The built-in types' default colour modes, by id: what every theme stores in its
    /// `colorModes`. Built once, so a theme first made inside a scope stores no added type's.
    public static let builtInColorModes = defaultColorModes(of: builtIn)

    /// The colour modes `descriptors` name. The data flow diagram's stays "type" when its
    /// package didn't load, as the theme's table always had it.
    static func defaultColorModes(of descriptors: [DiagramDescriptor]) -> [String: String] {
        var modes = Dictionary(
            descriptors.compactMap { d in d.colorMode.map { (d.type.rawValue, $0) } },
            uniquingKeysWith: { first, _ in first })
        if modes[DiagramType.dfd.rawValue] == nil { modes[DiagramType.dfd.rawValue] = "type" }
        return modes
    }

    static let byType: [DiagramType: DiagramDescriptor] = Dictionary(
        builtIn.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first })

    /// A type's descriptor. A type from a newer file reads as a mind map named after its id.
    /// So does a built-in whose package didn't load (`DiagramKit.failure`), for code that
    /// needs some descriptor; its documents open read-only and its canvases aren't drawn
    /// (OPN-297).
    public static subscript(_ type: DiagramType) -> DiagramDescriptor {
        let failed = DiagramKit.failed?[type] != nil
        if !failed, let added = DiagramKit.added, let d = added.byType[type] { return d }
        return (failed ? nil : byType[type])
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
            rootIsTitle: p.rootIsTitle, order: p.order, kit: p)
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
        compartments = p.compartments
    }
}
