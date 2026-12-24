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

        /// Whether a diagram whose first line is `header`, in lower case, is this kind.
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
        /// Notes what `write` leaves out of a canvas; nil for a flavour that doesn't say.
        let losses: (@Sendable (Canvas, inout ExportReport) -> Void)?

        init(
            _ rawValue: String, opens: @escaping @Sendable (String) -> Bool,
            claims: (@Sendable ([String]) -> Bool)? = nil, note: String? = nil,
            write: @escaping @Sendable (Canvas) -> String,
            read: @escaping @Sendable ([String], String, inout ImportReport) -> ICanvas?,
            plantUML: (@Sendable (Canvas) -> String)? = nil,
            losses: (@Sendable (Canvas, inout ExportReport) -> Void)? = nil
        ) {
            self.rawValue = rawValue
            self.opens = opens
            self.claims = claims
            self.note = note
            self.write = write
            self.read = read
            self.plantUML = plantUML
            self.losses = losses
        }

        /// The registered flavour of that name.
        public init?(rawValue: String) {
            guard let f = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
            self = f
        }

        /// The registered flavours, in the order the export sheet and Settings list them.
        public static let allCases: [Flavour] = [.mindmap, .flowchart, .sequence, .class, .er, .state, .network, .c4]

        public static func == (a: Flavour, b: Flavour) -> Bool { a.rawValue == b.rawValue }
        public func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }
    }
}

extension MermaidFormat.Flavour {
    public static let mindmap = MermaidFormat.Flavour(
        "mindmap", opens: { $0 == "mindmap" }, write: { MermaidFormat.mindmap($0) },
        read: { MermaidFormat.mindmapParse($0, title: $1, report: &$2) })

    public static let flowchart = MermaidFormat.Flavour(
        "flowchart", opens: { $0.hasPrefix("flowchart") || $0.hasPrefix("graph") }, write: { Mermaid.flowchart($0) },
        read: { MermaidFormat.flowParse($0, title: $1, report: &$2) }, plantUML: { PlantUMLFormat.graph($0) })

    public static let sequence = MermaidFormat.Flavour(
        "sequence", opens: { $0.hasPrefix("sequencediagram") }, write: { Mermaid.sequence($0) },
        read: { MermaidFormat.sequenceParse($0, title: $1, report: &$2) }, plantUML: { PlantUMLFormat.sequence($0) })
}
