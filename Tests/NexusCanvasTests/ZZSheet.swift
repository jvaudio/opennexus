import AppKit
import Foundation
import Testing

@testable import NexusCanvas

/// Temporary: prints the goldens of the four starters whose boundary titles move, to be committed.
@MainActor
@Suite(.serialized) struct ZZSheet {
    @Test func zzPrint() throws {
        for s in StarterContentTests.templates
        where ["threeTier", "zeroTrust", "webThreatModel", "mobileThreatModel"].contains(s.id) {
            let data = try #require(StarterContentTests.render(s)?.representation(using: .png, properties: [:]))
            let text = Array(data.base64EncodedString())
            for i in stride(from: 0, to: text.count, by: 4_000) {
                print("SHEET golden-\(s.id) \(String(text[i..<min(i + 4_000, text.count)]))")
            }
        }
    }
}
