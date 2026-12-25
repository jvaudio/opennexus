#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
import Synchronization
#endif

/// A diagram type as one package (OPN-134): what the type is called, the node and edge kinds
/// it draws and their styles, how it lays out, which connections it allows, the rules it
/// checks, its guide, starters, key hints and export mapping. Read from a folder: `type.json`
/// (this manifest, described by `schema/diagram-type.schema.json`) and the files it names.
/// What can't be data stays code behind a protocol the manifest names by id
/// (`DiagramRuleProvider`). The built-ins are in NexusCore's `Types/`; a data-only pack (0.9)
/// uses the same format and loader. See `docs/plans/0.6-type-kit.md`.
public final class DiagramTypePackage: Sendable {
    /// The manifest format this build reads. A package written for a newer one is refused
    /// with a message saying so, before anything else in it is read.
    public static let formatVersion = 1

    /// The diagram type's id, as `.nexus` files write it (`DiagramType.rawValue`).
    public let id: String
    /// The manifest format the package was written for.
    public let format: Int
    /// The package's own version (`major.minor.patch`), for updating packs.
    public let version: String
    /// Where the type sorts in lists of every type (`DiagramDescriptor.all`).
    public let order: Int
    /// English; the UI looks it up in the string catalog.
    public let name: String
    public let summary: String
    public let category: StarterCategory
    /// Search terms for the picker, in English (not localised).
    public let aliases: [String]
    public let tint: String
    public let rootText: String
    public let rootIsTitle: Bool
    public let mainTopicText: String?
    public let subtopicText: String?
    public let technical: Bool
    public let asksForNodeTypes: Bool
    public let layout: Layout
    public let nodeKinds: [NodeKind]
    public let edgeKinds: [EdgeKind]
    public let inference: Inference?
    /// Which flows between node kinds are allowed: the first entry that covers a pair decides,
    /// and a pair no entry covers is allowed.
    public let connections: [Connection]
    public let rules: Rules?
    /// What Tab, Return and other keys mean on this type, for the hint bar.
    public let hints: [Hint]
    public let export: Export
    public let guide: Guide?
    /// Its starters. A built-in's are read the first time they're asked for (OPN-323, D746). One
    /// that can't be used is left out and the type stays, and the first call says so (D894): as any
    /// broken built-in (`DiagramKit.report`), or, in a package from elsewhere, in the log alone.
    /// `checkedStarters` throws instead.
    public var starters: [StarterFile] {
        let (contents, isNews) = starterStore.contents(saying: true)
        if isNews {
            let error = DiagramKitError(package: id, problems: contents.problems)
            if starterStore.isDeferred { DiagramKit.report([error]) } else { DiagramKit.say(error) }
        }
        return contents.files
    }
    let starterStore: StarterStore
    /// The drawing code the scene runs for the type's typed nodes and flows: an id from
    /// `DiagramKit.drawingIDs` (OPN-136). Nil draws them with no decorations.
    public let drawing: String?
    /// The drawing's code draws the type's tree edges as flows (`drawingDrawsFlows`, OPN-327),
    /// so a technical type may leave out `edgeKinds`. Only a drawing in
    /// `DiagramKit.flowDrawingIDs` can, and only for a technical type without edge kinds.
    public let drawingDrawsFlows: Bool
    /// How the theme colours the type by default: `branch`, `type` or `risk`.
    public let colorMode: String?
    /// How relationships (not flows) draw on the type.
    public let relationships: Relationships
    /// The lanes a new canvas of the type starts with; nil for a type without lanes.
    public let lanes: [Lane]?
    /// Its canvases list STRIDE threats: the threat table, risk badges, CSV as threats.
    public let threats: Bool
    /// A trust boundary marks risk: drawn red, implying medium trust (artboard 21).
    public let trustMarksRisk: Bool
    /// The node kinds as the catalogue's entries: pickers, the slash menu and the scene read these.
    public let nodeTypes: [NodeTypeInfo]
    /// The interface code the type turns on (its panels, cards and keys): an id from
    /// `DiagramKit.chromeIDs`, run by NexusCanvas's `DiagramChrome.providers` (OPN-136).
    public let chrome: String?
    /// The name of the drawing on the type's cards, from `DiagramKit.thumbnailIDs`: another
    /// type's, or the name the type lends its own `thumbnailLines` under. Nil with no lines
    /// draws a mind map's hub.
    public let thumbnail: String?
    /// The type's own drawing on its cards (Home, recents, the starter picker), as data
    /// (OPN-353, D776). Empty for a type that borrows one by name, or draws the hub.
    public let thumbnailLines: [ThumbnailLine]
    /// Its tile in Convert and the words the assistant converts by.
    public let convert: Convert
    /// Its card among Home's New cards; nil keeps it to the starter picker.
    public let home: Home?
    /// The row the theme editor sets its colour mode in; nil gives it none.
    public let colorModeRow: ColorModeRow?
    /// Node kinds drawn inside the top-level topic they're under, one compartment each, in
    /// this order (a class's attributes, then its methods; OPN-138). Empty: none are.
    public let compartments: [NodeType]

    public var type: DiagramType { DiagramType(rawValue: id) }

    // MARK: Parts

    public struct Layout: Sendable, Equatable {
        public var structure: LayoutStructure
        /// Graph layouts: which way the flow runs (`right` or `down`) and its spacing.
        public var direction: String?
        public var rankGap: Double?
        public var nodeGap: Double?
        /// Spacing for other structures of the type (a swimlane's columns run down).
        public var byStructure: [LayoutStructure: Spacing] = [:]
    }

    /// How a graph layout runs and is spaced.
    public struct Spacing: Sendable, Equatable {
        /// `right` or `down`.
        public var direction: String
        public var rankGap: Double
        public var nodeGap: Double

        /// Rightward, 120 between ranks and 56 between nodes: a graph type's spacing when its
        /// package gives none.
        public static let standard = Spacing(direction: "right", rankGap: 120, nodeGap: 56)
    }

    /// How relationships draw on a technical type.
    public struct Relationships: Sendable, Equatable {
        /// What a relationship's `pill` label draws as.
        public var pillLabel = "plain"
        /// The line elbow and curved relationships take instead; nil keeps theirs.
        public var routedLine: String?
        /// The code that routes the type's lines round its topics, by id
        /// (`DiagramKit.routerIDs`, D778); nil draws each between its ends whatever lies there.
        public var router: String?
        /// How a routed line against the flow is drawn, by id (`DiagramKit.feedbackIDs`, D781);
        /// nil is `direct`.
        public var feedback: String?
        /// Where a routed line ends on a row of a box, by id (`DiagramKit.portIDs`, D780): `rows`
        /// at that row; nil on the box, spread along its side with the others.
        public var ports: String?
        /// The line a relationship with no style of its own takes: an elbow, which is routed, on
        /// a type with a router (D865); nil elsewhere, where it is curved.
        public var defaultLine: String? { router == nil ? nil : "elbow" }
    }

    public struct NodeKind: Sendable, Equatable {
        public var id: NodeType
        public var name: String
        public var caption: String
        public var slug: String
        public var shape: String
        public var look: NodeTypeInfo.Look
        public var icon: String?
        public var category: String
        /// The style layer the kind adds under a topic's own style.
        public var style: TopicStyle
        /// The protocol an edge into the kind is labelled with by default.
        public var edgeProtocol: String?
        /// The STRIDE categories that apply to the kind (STRIDE per element).
        public var stride: [Stride] = []
    }

    /// How a flow is drawn: a tree edge on a technical canvas (`SceneBuilder.virtualFlow`).
    public struct EdgeKind: Sendable, Equatable {
        public var id: String
        /// English, looked up in the string catalog where kinds are listed (a class diagram's
        /// relationship kinds); nil where they aren't.
        public var name: String?
        public var line: String
        public var dash: String?
        public var width: Double?
        public var ends: [String]?
        public var labelStyle: String?

        public func apply(to r: inout Relationship) {
            r.line = line
            if let dash { r.dash = dash }
            if let width { r.width = width }
            if let ends { r.ends = ends }
            if let labelStyle { r.labelStyle = labelStyle }
        }
    }

    /// How an untyped topic gets a kind: the first entry whose words its text has, else
    /// `otherwise`. The root takes `root`, or stays untyped.
    public struct Inference: Sendable, Equatable {
        public struct ByText: Sendable, Equatable {
            public var kind: NodeType
            /// Whole words, or phrases (with a space) found anywhere, case ignored.
            public var words: [String]
        }

        public var root: NodeType?
        public var byText: [ByText]
        public var otherwise: NodeType?
        /// Inference that is code: an id from `DiagramKit.inferenceProviders`, which then
        /// types every topic; `byText` still gives Convert's suggestions.
        public var provider: String?
        /// The kind an importer writes onto a node whose shape names none (a Mermaid `A[x]`
        /// imported as a flowchart: process). Not `otherwise`: that is only inference's
        /// fallback, and an untyped node keeps being inferred. Nil leaves such nodes untyped.
        public var imported: NodeType?

        public func kind(for text: String) -> NodeType? {
            for rule in byText where NodeTypeSuggester.matches(text, rule.words) { return rule.kind }
            return otherwise
        }
    }

    public struct Connection: Sendable, Equatable {
        /// Nil covers every kind.
        public var from: NodeType?
        public var to: NodeType?
        public var allowed: Bool
        /// Why a refused flow is refused (English, looked up in the string catalog).
        public var why: String?

        public func covers(from a: NodeType, to b: NodeType) -> Bool {
            (from == nil || from == a) && (to == nil || to == b)
        }
    }

    /// The checks a canvas runs: code from the provider the manifest names, switched on and
    /// given a severity here.
    public struct Rules: Sendable, Equatable {
        public enum Severity: String, Sendable, CaseIterable { case error, warning }

        public struct Check: Sendable, Equatable {
            public var id: String
            public var severity: Severity
        }

        /// A `DiagramRuleProvider`'s id.
        public var provider: String
        public var checks: [Check]
        /// The node kinds the checks treat as the diagram's elements; flows to or from any other
        /// kind aren't checked (the threat model's threats, mitigations and assets). Nil: every
        /// kind the package has.
        public var kinds: [NodeType]?

        /// Nil when the package doesn't switch the check on.
        public func severity(of check: String) -> Severity? { checks.first { $0.id == check }?.severity }
    }

    public struct Hint: Sendable, Equatable {
        /// A command id, drawn as the active profile's keys.
        public var command: String
        /// English; the UI looks it up in the string catalog.
        public var label: String
    }

    public struct Export: Sendable, Equatable {
        /// The Mermaid flavour that suits the type (`DiagramKit.mermaidFlavours`).
        public var mermaid: String?
        /// The PlantUML element a node declares as when its kind names none (`rectangle`).
        public var plantuml: String?
    }

    /// Where the type is offered in Convert (⌥⌘T, artboard 10), and the words that name it
    /// when the assistant is asked to convert a map "into a …".
    public struct Convert: Sendable, Equatable {
        public enum Tile: String, Sendable, CaseIterable {
            /// The numbered tiles at the top.
            case featured
            /// The tiles under them.
            case more
        }

        /// Nil keeps the type out of Convert.
        public var tile: Tile?
        /// Its place among its tiles; given with `tile`.
        public var order: Int?
        /// Lower case; the first type, by `wordOrder`, with a word in the request is chosen.
        public var words: [String] = []
        /// Given with `words`.
        public var wordOrder: Int?

        public init(tile: Tile? = nil, order: Int? = nil, words: [String] = [], wordOrder: Int? = nil) {
            self.tile = tile
            self.order = order
            self.words = words
            self.wordOrder = wordOrder
        }
    }

    /// A card among Home's New cards.
    public struct Home: Sendable, Equatable {
        /// Its place among them.
        public var order: Int

        public init(order: Int) { self.order = order }
    }

    /// A row of the theme editor's colour modes. Types whose rows have the same label share
    /// one row, set together.
    public struct ColorModeRow: Sendable, Equatable {
        /// English; the UI looks it up in the string catalog.
        public var label: String
        /// The modes it offers, from `DiagramKit.colorModes`.
        public var modes: [String]

        public init(label: String, modes: [String]) {
            self.label = label
            self.modes = modes
        }
    }

    /// A starter file the package carries, read by the starter library (NexusCanvas).
    public struct StarterFile: Sendable, Equatable {
        public var id: String
        public var path: String
        public var data: Data
    }

    /// The starters, or everything that's wrong with them.
    public func checkedStarters() throws -> [StarterFile] {
        let contents = starterStore.contents().contents
        guard contents.problems.isEmpty else { throw DiagramKitError(package: id, problems: contents.problems) }
        return contents.files
    }

    /// Why a flow from `a` to `b` isn't allowed, or nil when it is.
    public func refusal(from a: NodeType, to b: NodeType) -> String? {
        guard let c = connections.first(where: { $0.covers(from: a, to: b) }), !c.allowed else { return nil }
        return c.why ?? ""
    }

    // MARK: Reading

    /// Reads a manifest. `files` holds the package's other files by path relative to its
    /// folder (`guide.json`, `starters/dfd.json`). Throws `ModelDecodingError`, with the path
    /// of what's wrong, on a manifest whose shape is wrong: a missing or mistyped field, an
    /// unknown key (a typo), or a file it names that isn't there. Whether the parts fit
    /// together is `DiagramKit.problems(_:)`'s job.
    public convenience init(manifest: JSONValue, files: [String: Data] = [:]) throws {
        try self.init(manifest: manifest, starters: .checked) { files[$0] }
    }

    /// When a package's starters are read, and what a bad one does.
    enum StarterReading {
        /// At once, and one that can't be used refuses the package.
        case checked
        /// At once, and one that can't be used is left out and said on first use (D894).
        case kept
        /// When `starters` is first asked for, and as `kept` then (D746).
        case deferred
    }

    /// The same, asking `file` for each of the package's other files by its path.
    init(manifest: JSONValue, starters: StarterReading, file: @escaping @Sendable (String) -> Data?) throws {
        var r = try ObjectReader(manifest, path: "type.json")
        // The format first: a newer package fails on that, not on a key this build doesn't know.
        guard let format = try r.optionalInt("format", in: 0...1_000_000) else {
            throw DiagramTypePackage.missing(r, "format")
        }
        guard format <= DiagramTypePackage.formatVersion else {
            throw ModelDecodingError(
                path: "type.json.format",
                "format \(format) needs a newer OpenNexus; this one reads format \(DiagramTypePackage.formatVersion)")
        }
        let id = try r.required("id")
        let version = try r.required("version")
        guard let order = try r.optionalInt("order", in: 1...100_000) else {
            throw DiagramTypePackage.missing(r, "order")
        }
        let name = try r.required("name")
        let summary = try r.required("summary")
        let categoryName = try r.required("category")
        guard let category = StarterCategory(rawValue: categoryName) else {
            let known = StarterCategory.allCases.map(\.rawValue).joined(separator: ", ")
            throw ModelDecodingError(path: "type.json.category", "“\(categoryName)” isn’t a category (\(known))")
        }
        let aliases = try r.strings("aliases")
        let tint = try r.required("tint")

        var root = try r.part("root")
        let rootText = try root.required("text")
        let rootIsTitle = try root.bool("isTitle", default: false)
        try root.finish()

        var mainTopicText: String?
        var subtopicText: String?
        if var t = try r.optionalPart("topicText") {
            mainTopicText = try t.optionalString("main")
            subtopicText = try t.optionalString("sub")
            try t.finish()
        }
        let technical = try r.bool("technical", default: false)
        let asksForNodeTypes = try r.bool("asksForNodeTypes", default: false)

        var l = try r.part("layout")
        var layout = Layout(
            structure: LayoutStructure(rawValue: try l.required("structure")),
            direction: try l.optionalString("direction"), rankGap: try l.optionalDouble("rankGap"),
            nodeGap: try l.optionalDouble("nodeGap"))
        let layoutPath = l.path
        for (key, v) in try l.object("byStructure") ?? [:] {
            var sp = try ObjectReader(v, path: "\(layoutPath).byStructure.\(key)")
            let spacing = Spacing(
                direction: try sp.required("direction"), rankGap: try sp.requiredDouble("rankGap"),
                nodeGap: try sp.requiredDouble("nodeGap"))
            try sp.finish()
            layout.byStructure[LayoutStructure(rawValue: key)] = spacing
        }
        try l.finish()

        let nodeKinds: [NodeKind] = try r.array("nodeKinds").enumerated().map { i, v in
            var k = try ObjectReader(v, path: "type.json.nodeKinds[\(i)]")
            let lookName = try k.required("look")
            guard let look = NodeTypeInfo.Look(rawValue: lookName) else {
                throw ModelDecodingError(path: "\(k.path).look", "“\(lookName)” isn’t a look")
            }
            guard let styleJSON = k.raw("style"), styleJSON != .null else {
                throw DiagramTypePackage.missing(k, "style")
            }
            let style = try TopicStyle(json: styleJSON, path: "\(k.path).style")
            if let unknown = style.extra.keys.sorted().first {
                throw ModelDecodingError(path: "\(k.path).style.\(unknown)", "isn’t a style key")
            }
            let kindID = try k.required("id")
            let kindName = try k.required("name")
            let caption = try k.required("caption")
            let slug = try k.required("slug")
            let shape = try k.required("shape")
            let icon = try k.optionalString("icon")
            let kindCategory = try k.required("category")
            let edgeProtocol = try k.optionalString("protocol")
            let strideLetters = try k.strings("stride")
            let stride: [Stride] = try strideLetters.map { letter in
                guard let s = Stride(rawValue: letter) else {
                    throw ModelDecodingError(
                        path: "\(k.path).stride", "“\(letter)” isn’t a STRIDE letter (S, T, R, I, D, E)")
                }
                return s
            }
            try k.finish()
            return NodeKind(
                id: NodeType(rawValue: kindID), name: kindName, caption: caption, slug: slug, shape: shape, look: look,
                icon: icon, category: kindCategory, style: style, edgeProtocol: edgeProtocol, stride: stride)
        }

        let edgeKinds: [EdgeKind] = try r.array("edgeKinds").enumerated().map { i, v in
            var e = try ObjectReader(v, path: "type.json.edgeKinds[\(i)]")
            let edgeID = try e.required("id")
            let edgeName = try e.optionalString("name")
            let line = try e.required("line")
            let dash = try e.optionalString("dash")
            let width = try e.optionalDouble("width")
            let ends: [String]? = try e.has("ends") ? e.strings("ends") : nil
            let labelStyle = try e.optionalString("labelStyle")
            try e.finish()
            return EdgeKind(
                id: edgeID, name: edgeName, line: line, dash: dash, width: width, ends: ends, labelStyle: labelStyle)
        }

        var inference: Inference?
        if var inf = try r.optionalPart("inference") {
            let base = inf.path
            let byText: [Inference.ByText] = try inf.array("byText").enumerated().map { i, v in
                var b = try ObjectReader(v, path: "\(base).byText[\(i)]")
                let kind = NodeType(rawValue: try b.required("kind"))
                let words = try b.strings("words")
                try b.finish()
                return Inference.ByText(kind: kind, words: words)
            }
            inference = Inference(
                root: try inf.optionalString("root").map(NodeType.init(rawValue:)), byText: byText,
                otherwise: try inf.optionalString("otherwise").map(NodeType.init(rawValue:)),
                provider: try inf.optionalString("provider"),
                imported: try inf.optionalString("imported").map(NodeType.init(rawValue:)))
            try inf.finish()
        }

        let connections: [Connection] = try r.array("connections").enumerated().map { i, v in
            var c = try ObjectReader(v, path: "type.json.connections[\(i)]")
            let from = try c.optionalString("from").map(NodeType.init(rawValue:))
            let to = try c.optionalString("to").map(NodeType.init(rawValue:))
            guard let allowed = try c.optionalBool("allowed") else { throw DiagramTypePackage.missing(c, "allowed") }
            let why = try c.optionalString("why")
            try c.finish()
            return Connection(from: from, to: to, allowed: allowed, why: why)
        }

        var rules: Rules?
        if var ru = try r.optionalPart("rules") {
            let provider = try ru.required("provider")
            let base = ru.path
            let checks: [Rules.Check] = try ru.array("checks").enumerated().map { i, v in
                var c = try ObjectReader(v, path: "\(base).checks[\(i)]")
                let checkID = try c.required("id")
                let severityName = try c.required("severity")
                guard let severity = Rules.Severity(rawValue: severityName) else {
                    throw ModelDecodingError(
                        path: "\(c.path).severity", "“\(severityName)” isn’t error or warning")
                }
                try c.finish()
                return Rules.Check(id: checkID, severity: severity)
            }
            let kinds: [NodeType]? = try ru.has("kinds") ? ru.strings("kinds").map(NodeType.init(rawValue:)) : nil
            try ru.finish()
            rules = Rules(provider: provider, checks: checks, kinds: kinds)
        }

        let hints: [Hint] = try r.array("hints").enumerated().map { i, v in
            var h = try ObjectReader(v, path: "type.json.hints[\(i)]")
            let hint = Hint(command: try h.required("command"), label: try h.required("label"))
            try h.finish()
            return hint
        }

        var export = Export()
        if var x = try r.optionalPart("export") {
            export.mermaid = try x.optionalString("mermaid")
            export.plantuml = try x.optionalString("plantuml")
            try x.finish()
        }

        var relationships = Relationships()
        if var rel = try r.optionalPart("relationships") {
            relationships.pillLabel = try rel.optionalString("pillLabel") ?? "plain"
            relationships.routedLine = try rel.optionalString("routedLine")
            relationships.router = try rel.optionalString("router")
            relationships.feedback = try rel.optionalString("feedback")
            relationships.ports = try rel.optionalString("ports")
            try rel.finish()
        }

        var lanes: [Lane]?
        if r.has("lanes") {
            lanes = try r.array("lanes").enumerated().map { i, v in
                var ln = try ObjectReader(v, path: "type.json.lanes[\(i)]")
                let lane = Lane(id: try ln.required("id"), title: try ln.required("title"))
                try ln.finish()
                return lane
            }
        }
        let drawing = try r.optionalString("drawing")
        let drawingDrawsFlows = try r.bool("drawingDrawsFlows", default: false)
        let colorMode = try r.optionalString("colorMode")
        let chrome = try r.optionalString("chrome")
        let thumbnail = try r.optionalString("thumbnail")
        let thumbnailLines = try r.strings("thumbnailLines").enumerated().map { i, text in
            guard let line = ThumbnailLine(text) else {
                throw ModelDecodingError(
                    path: "type.json.thumbnailLines[\(i)]",
                    "“\(text)” isn’t a stroke (such as “line 0 0.5 1 0.5”, each number from 0 to 1)")
            }
            return line
        }

        var convert = Convert()
        if var cv = try r.optionalPart("convert") {
            if let name = try cv.optionalString("tile") {
                guard let tile = Convert.Tile(rawValue: name) else {
                    throw ModelDecodingError(path: "\(cv.path).tile", "“\(name)” isn’t featured or more")
                }
                convert.tile = tile
            }
            convert.order = try cv.optionalInt("order", in: 1...100_000)
            convert.words = try cv.strings("words")
            convert.wordOrder = try cv.optionalInt("wordOrder", in: 1...100_000)
            try cv.finish()
        }

        var home: Home?
        if var h = try r.optionalPart("home") {
            guard let place = try h.optionalInt("order", in: 1...100_000) else {
                throw DiagramTypePackage.missing(h, "order")
            }
            try h.finish()
            home = Home(order: place)
        }

        var colorModeRow: ColorModeRow?
        if var row = try r.optionalPart("colorModeRow") {
            colorModeRow = ColorModeRow(label: try row.required("label"), modes: try row.strings("modes"))
            try row.finish()
        }
        let compartments = try r.strings("compartments").map(NodeType.init(rawValue:))
        let threats = try r.bool("threats", default: false)
        let trustMarksRisk = try r.bool("trustMarksRisk", default: false)

        var guide: Guide?
        if let path = try r.optionalString("guide") {
            let json = try DiagramTypePackage.json(file(path), at: path, named: "type.json.guide")
            guide = try Guide(json: json, path: path)
        }

        let starterPaths = try r.strings("starters")
        let read: @Sendable (Int) throws -> StarterFile = { i in
            try DiagramTypePackage.starter(starterPaths[i], at: "type.json.starters[\(i)]", of: id, file: file)
        }
        switch starters {
        case .checked: starterStore = StarterStore(.init(files: try starterPaths.indices.map(read)))
        case .kept: starterStore = StarterStore(StarterStore.readAll(starterPaths.count, read))
        case .deferred: starterStore = StarterStore(count: starterPaths.count, read: read)
        }
        try r.finish()

        self.id = id
        self.format = format
        self.version = version
        self.order = order
        self.name = name
        self.summary = summary
        self.category = category
        self.aliases = aliases
        self.tint = tint
        self.rootText = rootText
        self.rootIsTitle = rootIsTitle
        self.mainTopicText = mainTopicText
        self.subtopicText = subtopicText
        self.technical = technical
        self.asksForNodeTypes = asksForNodeTypes
        self.layout = layout
        self.nodeKinds = nodeKinds
        self.edgeKinds = edgeKinds
        self.inference = inference
        self.connections = connections
        self.rules = rules
        self.hints = hints
        self.export = export
        self.guide = guide
        self.drawing = drawing
        self.drawingDrawsFlows = drawingDrawsFlows
        self.colorMode = colorMode
        self.relationships = relationships
        self.lanes = lanes
        self.threats = threats
        self.trustMarksRisk = trustMarksRisk
        self.chrome = chrome
        self.thumbnail = thumbnail
        self.thumbnailLines = thumbnailLines
        self.convert = convert
        self.home = home
        self.colorModeRow = colorModeRow
        self.compartments = compartments
        self.nodeTypes = nodeKinds.map {
            NodeTypeInfo(
                id: $0.id, name: $0.name, caption: $0.caption, slug: $0.slug, shape: $0.shape, look: $0.look,
                icon: $0.icon, category: $0.category, style: $0.style, edgeProtocol: $0.edgeProtocol, stride: $0.stride)
        }
    }

    static func missing(_ r: ObjectReader, _ key: String) -> ModelDecodingError {
        ModelDecodingError(path: "\(r.path).\(key)", "is missing")
    }

    /// The starter at `path`, which the manifest names in `field`: it must be there, have an id and
    /// be one of the type `id`.
    static func starter(
        _ path: String, at field: String, of id: String, file: @Sendable (String) -> Data?
    ) throws -> StarterFile {
        let data = file(path)
        let json = try json(data, at: path, named: field)
        guard let starterID = json["id"]?.stringValue, let starterType = json["type"]?.stringValue else {
            throw ModelDecodingError(path: path, "a starter needs an id and a type")
        }
        guard starterType == id else {
            throw ModelDecodingError(path: path, "is a “\(starterType)” starter, not a “\(id)” one")
        }
        return StarterFile(id: starterID, path: path, data: data ?? Data())
    }

    /// A JSON file the manifest names; `data` is nil when it isn't in the package.
    static func json(_ data: Data?, at path: String, named field: String) throws -> JSONValue {
        guard let data else {
            throw ModelDecodingError(path: field, "names “\(path)”, which isn’t in the package")
        }
        return try json(data, path: path)
    }

    static func json(_ data: Data, path: String) throws -> JSONValue {
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ModelDecodingError(path: path, "isn’t JSON")
        }
    }
}

/// A package's starters, read the first time they're asked for and then kept (OPN-323, D746).
/// Finding the diagram types so reads no starter, which Quick Look, Spotlight and the widgets, each
/// a process of its own, never show. Whichever thread asks first reads them; the others wait.
final class StarterStore: Sendable {
    struct Contents: Sendable {
        /// Those that can be used, in the manifest's order.
        var files: [DiagramTypePackage.StarterFile]
        /// What's wrong with the others.
        var problems: [String] = []
    }

    /// Reads `count` starters by `read`. One that throws, or repeats an earlier one's id, is a problem.
    static func readAll(
        _ count: Int, _ read: (Int) throws -> DiagramTypePackage.StarterFile
    ) -> Contents {
        var out = Contents(files: [])
        for i in 0..<count {
            do {
                let file = try read(i)
                if out.files.contains(where: { $0.id == file.id }) {
                    out.problems.append("\(file.path): starter ids repeat")
                } else {
                    out.files.append(file)
                }
            } catch {
                out.problems.append("\(error)")
            }
        }
        return out
    }

    #if canImport(FoundationEssentials)
    // The web's core has no bundle, so no built-ins to put off, and no lock to do it with: its
    // starters are read at once.
    private let contents: Contents
    let isDeferred: Bool

    init(_ contents: Contents) {
        self.contents = contents
        isDeferred = false
    }

    init(count: Int, read: @escaping @Sendable (Int) throws -> DiagramTypePackage.StarterFile) {
        contents = Self.readAll(count, read)
        isDeferred = true
    }

    var isRead: Bool { true }

    func contents(saying: Bool = false) -> (contents: Contents, isNews: Bool) {
        (contents, saying && !contents.problems.isEmpty)
    }
    #else
    private struct State {
        var contents: Contents?
        /// The problems have been reported.
        var isSaid = false
    }

    private let state: Mutex<State>
    private let read: @Sendable () -> Contents
    /// Read when asked for, as the app's own are, not with the package.
    let isDeferred: Bool

    /// Starters already read.
    init(_ contents: Contents) {
        state = Mutex(State(contents: contents))
        read = { contents }
        isDeferred = false
    }

    /// Starters `read` gives when they're asked for.
    init(count: Int, read: @escaping @Sendable (Int) throws -> DiagramTypePackage.StarterFile) {
        state = Mutex(State())
        self.read = { Self.readAll(count, read) }
        isDeferred = true
    }

    /// Whether they have been read.
    var isRead: Bool { state.withLock { $0.contents != nil } }

    /// The starters, read now if they haven't been. `isNews`: there are problems, and this is the
    /// first call that says them.
    func contents(saying: Bool = false) -> (contents: Contents, isNews: Bool) {
        state.withLock { s in
            let contents = s.contents ?? read()
            s.contents = contents
            let isNews = saying && !s.isSaid && !contents.problems.isEmpty
            if isNews { s.isSaid = true }
            return (contents, isNews)
        }
    }
    #endif
}

extension ObjectReader {
    /// A string that must be there.
    fileprivate mutating func required(_ key: String) throws -> String {
        guard has(key) else { throw DiagramTypePackage.missing(self, key) }
        return try string(key)
    }

    /// A number that must be there.
    fileprivate mutating func requiredDouble(_ key: String) throws -> Double {
        guard let d = try optionalDouble(key) else { throw DiagramTypePackage.missing(self, key) }
        return d
    }

    fileprivate mutating func has(_ key: String) -> Bool {
        if let v = raw(key), v != .null { return true }
        return false
    }

    /// An object that must be there, read in turn.
    fileprivate mutating func part(_ key: String) throws -> ObjectReader {
        guard let s = try optionalPart(key) else { throw DiagramTypePackage.missing(self, key) }
        return s
    }

    fileprivate mutating func optionalPart(_ key: String) throws -> ObjectReader? {
        guard let o = try object(key) else { return nil }
        return try ObjectReader(.object(o), path: "\(path).\(key)")
    }

    /// Refuses a key the format doesn't have: in a hand-written package it's a typo.
    fileprivate func finish() throws {
        if let key = leftovers.keys.sorted().first {
            throw ModelDecodingError(path: "\(path).\(key)", "isn’t a key this format has")
        }
    }
}
