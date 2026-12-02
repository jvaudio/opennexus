import AppKit
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// Copied into NexusCanvasTests by scripts/render-compare.sh in both commits it compares, and
/// part of no test run otherwise. For every data flow and threat model starter and sample,
/// and the flowchart and architecture ones as a control, it writes the exported image
/// (raw RGBA), the SVG and the live canvas drawn offscreen.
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
        let types: Set<DiagramType> = [.dfd, .threatModel, .flowchart, .architecture]
        var docs: [(String, DocumentModel)] = []
        for s in StarterLibrary.all where types.contains(s.type) { docs.append(("starter-\(s.id)", s.document())) }
        let samples: [(String, Canvas)] = [
            ("sample-dfd", TechSamples.dfd()), ("sample-threatModel", TechSamples.threatModel()),
            ("sample-flowchart", TechSamples.flowchart()), ("sample-architecture", TechSamples.architecture()),
        ]
        for (name, c) in samples { docs.append((name, DocumentModel(canvases: [c]))) }
        for (name, doc) in docs {
            for (i, id) in doc.canvasOrder.enumerated() {
                guard let c = doc.canvases[id] else { continue }
                var o = ImageExporter.Options()
                o.scale = 1
                if let img = ImageExporter.image(doc, canvas: c.id, o) {
                    Self.write("\(name)-c\(i)-image.rgba", RenderDump.pixels(img))
                }
                Self.write("\(name)-c\(i).svg", Data(SVGExporter.export(doc, canvas: c.id, o).utf8))
            }
            let h = CanvasHarness(model: doc, width: 1440, height: 900)
            h.host.canvasView.fitToWindow()
            let rep = try #require(h.renderOffscreen(scale: 2))
            Self.write("\(name)-canvas.rgba", RenderDump.pixels(try #require(rep.cgImage)))
        }
    }
}
