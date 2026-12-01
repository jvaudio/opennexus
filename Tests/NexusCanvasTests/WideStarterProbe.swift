import AppKit
import Foundation
import NexusCore
import Testing

@testable import NexusCanvas
@testable import NexusScene

/// Temporary probe for OPN-60: prints the wide starters' sizes, thumbnails and goldens.
/// Removed before review.
@MainActor
@Suite(.serialized) struct WideStarterProbe {
    @Test func probe() throws {
        for id in StarterGalleryTests.wide {
            let s = try #require(StarterLibrary.starter(id))
            let doc = s.document(today: StarterContentTests.today)
            let b = ImageExporter.controller(doc, canvas: doc.canvasOrder[0], ImageExporter.Options()).scene.bounds
            let h = CanvasHarness(model: doc)
            let cam = h.host.canvasView.camera
            print("PROBE \(id) after \(Int(b.width))x\(Int(b.height)) aspect \(b.width / b.height) camera \(cam)")
            if let img = StarterThumbnails.image(s, prefs: .isolated(), dark: false, scale: 2),
                let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
            {
                print("PROBE THUMB \(id) \(img.width)x\(img.height) \(png.base64EncodedString())")
            }
            if let rep = StarterContentTests.render(s), let png = rep.representation(using: .png, properties: [:]) {
                print("PROBE GOLDEN \(id) \(png.base64EncodedString())")
            }
        }
    }
}
