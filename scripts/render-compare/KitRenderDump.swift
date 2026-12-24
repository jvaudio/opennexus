import AppKit
import Foundation
import NexusInterchange
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// Copied into NexusCanvasTests by scripts/render-compare.sh in both commits it compares, and
/// part of no test run otherwise. For every starter (every diagram type has at least its
/// blank) and the technical samples, it writes the exported image (raw RGBA), the SVG and the
/// Mermaid, PlantUML and CSV text of each canvas; and the live canvas drawn offscreen for
/// every technical document and every blank (OPN-135, widened to every type for OPN-136).
/// `interface` writes what the interface lists for each type, which no drawing shows:
/// Convert's tiles, Home's New cards and each type's card drawing, recents' detail lines,
/// the slash menu, lane moves and the assistant's "convert into" words (OPN-136 stage B), and
/// the key hint bar in each mode, as written and pseudo-localised (OPN-326).
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["OPENNEXUS_KIT_RENDER_DUMP"] != nil))
struct KitRenderDump {
    nonisolated static let out = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["OPENNEXUS_KIT_RENDER_DUMP"] ?? "/")

    static func write(_ name: String, _ data: Data) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try? data.write(to: out.appendingPathComponent(name))
    }

    @Test func dump() throws {
        var docs: [(String, DocumentModel, Bool)] = []
        for s in StarterLibrary.all {
            let live = DiagramCatalog.isTechnical(s.type) || s.id.hasPrefix("blank.")
            docs.append(("starter-\(s.id)", s.document(), live))
        }
        let samples: [(String, NexusCore.Canvas)] = [
            ("sample-flowchart", TechSamples.flowchart()), ("sample-swimlane", TechSamples.swimlane()),
            ("sample-dfd", TechSamples.dfd()), ("sample-threatModel", TechSamples.threatModel()),
            ("sample-architecture", TechSamples.architecture()), ("sample-sequence", TechSamples.sequence()),
        ]
        for (name, c) in samples { docs.append((name, DocumentModel(canvases: [c]), true)) }
        // The types without starters (OPN-143), read from Mermaid so that each commit draws them
        // with its own package's edge kinds.
        for (name, text) in Self.mermaid {
            let c = try #require(
                try Interchange.importFile(name: "s.mmd", data: Data(text.utf8)).canvases.first, "\(name)")
            docs.append((name, DocumentModel(canvases: [c]), true))
        }
        for (name, doc, live) in docs {
            for (i, id) in doc.canvasOrder.enumerated() {
                guard let c = doc.canvases[id] else { continue }
                var o = ImageExporter.Options()
                o.scale = 1
                if let img = ImageExporter.image(doc, canvas: c.id, o) {
                    Self.write("\(name)-c\(i)-image.rgba", RenderDump.pixels(img))
                }
                Self.write("\(name)-c\(i).svg", Data(SVGExporter.export(doc, canvas: c.id, o).utf8))
                let text = [MermaidFormat.export(c), PlantUMLFormat.export(c), CSVFormat.export(c)]
                Self.write("\(name)-c\(i).txt", Data(text.joined(separator: "\n----\n").utf8))
            }
            guard live else { continue }
            let h = CanvasHarness(model: doc, width: 1440, height: 900)
            h.host.canvasView.fitToWindow()
            let rep = try #require(h.renderOffscreen(scale: 2))
            Self.write("\(name)-canvas.rgba", RenderDump.pixels(try #require(rep.cgImage)))
        }
    }

    static let mermaid: [(String, String)] = [
        (
            "sample-classDiagram",
            """
            classDiagram
                class Vehicle {
                    +speed: int
                    +move()
                }
                class Engine
                class Garage
                Vehicle <|-- Car
                Car *-- Engine
                Owner --> Car : drives
                Garage o-- Car
                Garage --> Owner
                Engine ..> Vehicle
            """
        ),
        (
            "sample-erDiagram",
            """
            erDiagram
                CUSTOMER {
                    int id PK
                }
                CUSTOMER ||--o{ ORDER : places
                ORDER ||--|{ LINE_ITEM : contains
                PRODUCT ||--o{ LINE_ITEM : in
                CUSTOMER ||--o{ ADDRESS : has
                ADDRESS ||--o{ ORDER : "ships to"
            """
        ),
        (
            "sample-stateDiagram",
            """
            stateDiagram-v2
                [*] --> Idle
                Idle --> Loading : open
                Loading --> Ready : loaded
                Loading --> Failed : error
                Failed --> Loading : retry
                Ready --> Idle : close
                Ready --> Ready : refresh
                Ready --> [*]
            """
        ),
    ]

    /// The types the interface knew before OPN-136 stage B.
    static let types: [DiagramType] = [
        .mindmap, .logic, .brace, .org, .tree, .treeTable, .timeline, .fishbone, .matrix, .flowchart, .swimlane, .dfd,
        .threatModel, .architecture, .sequence, .whiteboard,
    ]

    @Test func interface() throws {
        var lines: [String] = []
        lines.append("featured: \(CanvasController.featuredTypes.map(\.rawValue))")
        lines.append("more: \(CanvasController.moreTypes.map(\.rawValue))")
        lines.append("home: \(HomeView.newTypes.map { "\($0.0.rawValue)=\($0.1)" })")
        let words = [
            "dfd", "data flow", "flowchart", "architecture", "sequence", "threat", "org chart", "timeline", "fishbone",
            "swimlane", "mind map", "logic", "poem",
        ]
        for a in words {
            for b in words {
                for text in ["convert into a \(a) \(b)", "make an \(a) of \(b)"] {
                    let t = CanvasController.conversionTarget(text)
                    lines.append("ai “\(text)”: \(t?.rawValue ?? "-")")
                }
            }
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "kit-interface-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for t in Self.types + [DiagramType(rawValue: "unknownType")] {
            let c = NexusCore.Canvas(id: "c1", title: "", type: t, rootText: "x")
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            let slash = h.controller.slashItems().map { "\($0.title)|\($0.slug)|\($0.section)" }
            lines.append("\(t.rawValue) slash: \(slash)")
            let lanes = CanvasController.laneMoves.keys.sorted { $0.rawValue < $1.rawValue }
                .map { "\($0.rawValue)=\(h.controller.canPerform($0))" }
            lines.append("\(t.rawValue) lanes: \(lanes)")
            let second = NexusCore.Canvas(id: "c2", title: "", type: t, rootText: "y")
            let url = folder.appending(path: "\(t.rawValue).nexus")
            try NexusPackage.write(DocumentModel(canvases: [c, second]), to: url)
            let home = HomeModel()
            home.load([url])
            lines.append("\(t.rawValue) recent: \(home.recents.map(\.detail))")
            // The key hint bar in each mode, as written and pseudo-localised (OPN-326).
            for mode in [CanvasMode.select, .edit, .connect] {
                h.controller.mode = mode
                let bar = CanvasStatusBar(controller: h.controller)
                for pseudo in [false, true] {
                    Loc.pseudo = pseudo
                    let hints = bar.hints.map { "\($0.key)=\($0.label)" }
                    lines.append("\(t.rawValue) hints \(mode)\(pseudo ? " pseudo" : ""): \(hints)")
                }
                Loc.pseudo = false
            }
            let glyph = ImageRenderer(content: TypeGlyph(type: t, color: .black).frame(width: 64, height: 44))
            glyph.scale = 2
            if let img = glyph.cgImage { Self.write("glyph-\(t.rawValue).rgba", RenderDump.pixels(img)) }
        }
        Self.write("interface.txt", Data(lines.joined(separator: "\n").utf8))
    }
}
