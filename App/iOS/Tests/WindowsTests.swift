import Foundation
import NexusCanvas
import NexusCore
import NexusFormat
import Testing
import UIKit

@testable import NexusTouch

extension HostedTests {
    /// OPN-305, D731: a file open in one window isn't opened in a second. Which window has a
    /// file is `OpenFiles`' rule, tested on the Mac; these check that `TouchScene` follows it.
    /// Bringing the other window forward is the system's, and a person's to check.
    @MainActor
    @Suite(.serialized) struct WindowsTests {
        @Test func aFileOpenInAnotherWindowIsNotOpenedAgain() async throws {
            let folder = FileManager.default.temporaryDirectory.appending(path: "windows-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let link = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + "-link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
            let url = folder.appending(path: "Plan.nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)

            let (first, second) = (TouchScene(), TouchScene())
            // Asked again before the first is on screen, and by another spelling of the path.
            let opening = first.open(url)
            var reached: TouchDocumentModel?
            #expect(second.open(link.appending(path: "Plan.nexus")) { reached = $0 } == nil)
            await opening?.value
            let m = try #require(first.document)
            #expect(reached === m, "what the second was asked to show, the first shows")
            #expect(second.document == nil && second.notice?.text.contains("Plan") == true)

            // Once the first lets the file go, the second may have it.
            m.close()
            await second.open(url)?.value
            #expect(second.document != nil)
            await second.document?.document.close()
        }
    }
}
