import AppKit
import Foundation
import Testing

@testable import NexusCanvas

/// Temporary: prints the goldens of the fifteen new starters, to be committed from the log.
@MainActor
@Suite(.serialized) struct ZZStarterDump {
    @Test func dump() throws {
        for s in StarterLibrary.templates where s.order > 100 {
            let png = try #require(StarterContentTests.render(s)?.representation(using: .png, properties: [:]))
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
