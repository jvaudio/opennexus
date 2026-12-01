import AppKit
import Foundation
import NexusCore
import Testing

@testable import NexusCanvas
@testable import NexusScene

/// Temporary probe for OPN-60: prints the wide starters' laid-out sizes. Removed before review.
@MainActor
@Suite(.serialized) struct WideStarterProbe {
    static let ids = [
        "gitBranching", "onboardingSwimlane", "purchaseApproval", "storyMap", "workshopAgenda", "studySchedule",
        "valueStream", "killChain",
    ]
    static let today = TaskDate(year: 2026, month: 1, day: 5)!

    func scene(_ doc: DocumentModel) -> Scene {
        ImageExporter.controller(doc, canvas: doc.canvasOrder[0], ImageExporter.Options()).scene
    }

    @Test func probe() throws {
        for id in Self.ids {
            let s = try #require(StarterLibrary.starter(id))
            let doc = s.document(today: Self.today)
            let c = doc.orderedCanvases[0]
            let sc = scene(doc)
            let b = sc.bounds
            print("PROBE \(id) default \(Int(b.width))x\(Int(b.height)) aspect \(b.width / b.height)")
            var variants: [LayoutStructure] = []
            if c.type == .timeline { variants = [.timelineVertical, .timelineAlternating, .orgDown, .logicRight] }
            if c.type == .org {
                variants = [.logicRight, .mindmapBalanced, .treeIndented, .timelineVertical, .timelineAlternating]
            }
            for v in variants {
                var d = doc
                d.canvases[d.canvasOrder[0]]?.layout.structure = v
                let vb = scene(d).bounds
                print("PROBE \(id) \(v.rawValue) \(Int(vb.width))x\(Int(vb.height)) aspect \(vb.width / vb.height)")
            }
            // Node sizes and the tree, for working out layouts by hand.
            let parents = c.parentMap()
            var rows: [String] = []
            for (nid, n) in c.nodes {
                guard let f = sc.nodes[nid]?.frame else { continue }
                let p = parents[nid]?.rawValue ?? "-"
                let kids = (n.children).map(\.rawValue).joined(separator: ",")
                rows.append(
                    "NODE \(id)|\(nid.rawValue)|\(p)|\(kids)|\(n.lane ?? "-")|\(f.size.width)|\(f.size.height)"
                        + "|\(f.center.x)|\(f.center.y)|\(n.text)")
            }
            for r in rows.sorted() { print("PROBE \(r)") }
            for r in c.relationships {
                print("PROBE REL \(id)|\(r.from.topic?.rawValue ?? "-")|\(r.to.topic?.rawValue ?? "-")")
            }
            for d in sc.decor {
                if case .band(let r, let t, _) = d { print("PROBE BAND \(id)|\(t)|\(r)") }
            }
            // First view in a document window's canvas.
            let h = CanvasHarness(model: doc)
            print("PROBE VIEW \(id) \(h.host.canvasView.bounds.size) root \(sc.nodes[c.root]?.frame.center ?? .zero)")
            // The picker's thumbnail.
            if let img = StarterThumbnails.image(s, prefs: .isolated(), dark: false, scale: 2),
                let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
            {
                print("PROBE THUMB \(id) \(img.width)x\(img.height) \(png.base64EncodedString())")
            }
        }
    }
}
