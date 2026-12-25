import AppKit
import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// Temporary: prints the fifteen starters' goldens that are out of date, to be committed from the log.
@MainActor
@Suite(.serialized) struct ZZStarterDump {
    @Test func dump() throws {
        for s in StarterLibrary.templates {
            let png = try #require(StarterContentTests.render(s)?.representation(using: .png, properties: [:]))
            let url = StarterContentTests.goldenDir.appending(path: "\(s.id).png")
            if let old = (try? Data(contentsOf: url)).flatMap(NSBitmapImageRep.init(data:)),
                let new = NSBitmapImageRep(data: png)
            {
                let diff = ImageDiff.compare(new, old)
                print("GOLDEN \(s.id) \(diff.sizeMatches) \(diff.changedFraction) \(diff.meanDelta)")
                if diff.sizeMatches && diff.changedFraction == 0 && diff.meanDelta == 0 { continue }
            }
            guard s.order > 100 else { continue }
            let text = png.base64EncodedString()
            var at = text.startIndex
            while at < text.endIndex {
                let end = text.index(at, offsetBy: 3000, limitedBy: text.endIndex) ?? text.endIndex
                print("SHEET \(s.id) \(text[at..<end])")
                at = end
            }
        }
    }
}
