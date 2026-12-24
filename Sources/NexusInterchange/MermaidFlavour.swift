import Foundation
import NexusCore

extension MermaidFormat {
    /// One of Mermaid's diagram kinds, with the code that writes and reads it. Each is a
    /// `static let` beside its own code (`MermaidER.swift` holds `er`) and is registered by one
    /// entry in `allCases`: the exporter, the importer, the export sheet and Settings go through
    /// that list and switch on none of them (D776). `DiagramKit.mermaidFlavours` and the
    /// package schema list the same names (a test holds the three together).
    public struct Flavour: RawRepresentable, Hashable, CaseIterable, Sendable {
        /// What a package's `export.mermaid` and Settings › Export call it.
        public let rawValue: String
        public var title: String { rawValue }

        /// The words that begin such a diagram, exactly as Mermaid spells them. Pasted text is Mermaid
        /// when its first line is one of them (`isHeader`).
        let headers: [String]
        /// Whether pasted text needs a direction after the word (`graph LR`), for words that ordinary
        /// text begins with.
        let needsDirection: Bool
        /// Whether an imported file whose first line is `header`, in lower case, is this kind.
        let opens: @Sendable (_ header: String) -> Bool
        /// For a kind that shares its header with another: whether the lines after the header are
        /// this one's. It is asked before the kinds that have none (a network is a flowchart
        /// with our mark, OPN-142).
        let claims: (@Sendable (_ lines: [String]) -> Bool)?
        /// What a comment of ours begins with, for a kind that writes there what Mermaid can't draw
        /// and reads it back (a C4 relationship to a boundary, OPN-141). Other comments are never
        /// read.
        let note: String?
        /// The canvas as this kind of diagram.
        let write: @Sendable (Canvas) -> String
        /// Reads the lines after the header. Nil when the type it reads as isn't loaded.
        let read: @Sendable (_ lines: [String], _ title: String, inout ImportReport) -> ICanvas?
        /// The PlantUML of a type that exports in this flavour; nil writes a mind map.
        let plantUML: (@Sendable (Canvas) -> String)?

        init(
            _ rawValue: String, headers: [String], needsDirection: Bool = false,
            opens: @escaping @Sendable (String) -> Bool,
            claims: (@Sendable ([String]) -> Bool)? = nil,
            note: String? = nil,
            write: @escaping @Sendable (Canvas) -> String,
            read: @escaping @Sendable ([String], String, inout ImportReport) -> ICanvas?,
            plantUML: (@Sendable (Canvas) -> String)? = nil
        ) {
            self.rawValue = rawValue
            self.headers = headers
            self.needsDirection = needsDirection
            self.opens = opens
            self.claims = claims
            self.note = note
            self.write = write
            self.read = read
            self.plantUML = plantUML
        }

        /// The registered flavour of that name.
        public init?(rawValue: String) {
            guard let f = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
            self = f
        }

        /// Whether a line is the whole of a registered flavour's header (OPN-383, D883): so a file called
        /// `sequenceDiagram.png` isn't one.
        static func isHeader(_ line: String) -> Bool {
            let whole = /([\w\-]+)(?:[ \t]+((?i:TB|TD|BT|LR|RL)|[<>^v]))?[ \t]*(?:(?:;|%%).*)?/
            guard let m = line.wholeMatch(of: whole) else { return false }
            return allCases.contains { $0.headers.contains(String(m.1)) && $0.needsDirection == (m.2 != nil) }
        }

        /// The registered flavours, in the order the export sheet and Settings list them.
        public static let allCases: [Flavour] = [.mindmap, .flowchart, .sequence, .class, .er, .state, .network, .c4]

        public static func == (a: Flavour, b: Flavour) -> Bool { a.rawValue == b.rawValue }
        public func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }
    }
}

extension MermaidFormat.Flavour {
    public static let mindmap = MermaidFormat.Flavour(
        "mindmap", headers: ["mindmap"], opens: { $0 == "mindmap" }, write: { MermaidFormat.mindmap($0) },
        read: { MermaidFormat.mindmapParse($0, title: $1, report: &$2) })

    public static let flowchart = MermaidFormat.Flavour(
        "flowchart", headers: MermaidFormat.flowHeaders, needsDirection: true,
        opens: { $0.hasPrefix("flowchart") || $0.hasPrefix("graph") }, write: { MermaidFormat.flowchart($0) },
        read: { MermaidFormat.flowParse($0, title: $1, report: &$2) }, plantUML: { PlantUMLFormat.graph($0) })

    public static let sequence = MermaidFormat.Flavour(
        "sequence", headers: ["sequenceDiagram"], opens: { $0.hasPrefix("sequencediagram") },
        write: { Mermaid.sequence($0) },
        read: { MermaidFormat.sequenceParse($0, title: $1, report: &$2) }, plantUML: { PlantUMLFormat.sequence($0) })
}

extension MermaidFormat {
    /// The words a flowchart begins with; a network is one with our mark.
    static let flowHeaders = ["flowchart", "flowchart-elk", "graph"]

    /// Any canvas as a flowchart. The title of a type that has one is the text's.
    static func flowchart(_ c: Canvas) -> String {
        let title = DiagramCatalog.hasTitle(c.type) ? c.nodes[c.root]?.text ?? "" : ""
        return (title.isEmpty ? "" : "---\ntitle: \(yamlScalar(title))\n---\n") + Mermaid.flowchart(c)
    }

    /// What a canvas's text in a flavour (the type's own unless one is given) leaves out that a
    /// person would look for: a relationship to the title, which is no part of the diagram there.
    public static func report(_ c: Canvas, flavour: Flavour? = nil) -> ExportReport {
        var report = ExportReport(format: InterchangeFormat.mermaid.title)
        // A mind map has no relationships at all.
        guard DiagramCatalog.hasTitle(c.type), (flavour ?? self.flavour(for: c)) != .mindmap else { return report }
        let n = c.relationships.count { $0.from == .topic(c.root) || $0.to == .topic(c.root) }
        if n > 0 { report.skip(CoreText.t("Relationships to the diagram’s title"), n) }
        return report
    }
}
