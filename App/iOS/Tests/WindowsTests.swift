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

        /// D784: a window that has gone saves and closes its document, and lets the file go.
        @Test func aGoneWindowClosesItsDocument() async throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "gone-\(UUID().uuidString).nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            m.controller.select(m.controller.canvas.root)
            m.controller.beginEditing(replacingWith: "")
            m.controller.editorTextDidChange("Typed just before")
            let (closing, closed) = AsyncStream<Void>.makeStream()
            let watch = NotificationCenter.default.addObserver(
                forName: UIDocument.stateChangedNotification, object: m.document, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    if m.document.documentState.contains(.closed) { closed.finish() }
                }
            }
            TouchScene.windows.windowGone(scene)
            #expect(scene.document == nil && scene.heldFiles.isEmpty)
            for await _ in closing {}
            NotificationCenter.default.removeObserver(watch)
            let c = try #require(try NexusPackage.read(from: url).orderedCanvases.first)
            #expect(c.nodes[c.root]?.text == "Typed just before")
        }

        /// D784: an import that ends after the person opened another map doesn't replace it.
        @Test func anImportThatLandsLateIsSavedAside() async throws {
            let url = FileManager.default.temporaryDirectory.appending(path: "current-\(UUID().uuidString).nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)
            let scene = TouchScene()
            let reading = scene.importFile(XmindHomeTests.fixtures.appending(path: "outline.opml"))
            #expect(scene.imports.count == 1)
            let opening = scene.open(url)
            await reading.value
            await scene.landing?.value
            await opening?.value
            #expect(scene.imports.isEmpty)
            #expect(scene.document?.document.fileURL == url)
            let saved = try #require(scene.library.recents.first { $0.lastPathComponent.hasPrefix("outline") })
            await scene.document?.document.close()
            try? FileManager.default.removeItem(at: saved)
        }
    }
}
