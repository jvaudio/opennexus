import AppKit
import Foundation
import NexusInterchange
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
        let samples: [(String, Canvas)] = [
            ("sample-flowchart", TechSamples.flowchart()), ("sample-swimlane", TechSamples.swimlane()),
            ("sample-dfd", TechSamples.dfd()), ("sample-threatModel", TechSamples.threatModel()),
            ("sample-architecture", TechSamples.architecture()), ("sample-sequence", TechSamples.sequence()),
        ]
        for (name, c) in samples { docs.append((name, DocumentModel(canvases: [c]), true)) }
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
}
