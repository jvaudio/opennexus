import AppKit
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// Temporary: prints the samples' pictures into the log, for the pull request's contact sheet.
@MainActor
@Suite struct ZZSheet {
    @Test func sheet() throws {
        for (name, c) in RouteSamples.all + [("erColumns", RouteSamples.erColumns())] {
            var o = ImageExporter.Options()
            o.scale = 1
            let image = try #require(ImageExporter.image(DocumentModel(canvases: [c]), canvas: c.id, o))
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            var rest = Substring(data.base64EncodedString())
            while !rest.isEmpty {
                print("SHEET \(name) \(rest.prefix(2_000))")
                rest = rest.dropFirst(2_000)
            }
        }
    }
}
