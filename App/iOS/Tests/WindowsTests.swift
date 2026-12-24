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

        /// Why a close has to count the edit itself: `UIDocument` hears of one only when its undo
        /// group closes, at the end of the turn.
        @Test func anEditIsntCountedUntilItsTurnEnds() async throws {
            let (scene, m, _) = try await typing()
            m.controller.commitEdit()
            #expect(m.controller.canvas.nodes[m.controller.canvas.root]?.text == "Typed just before")
            #expect(!m.document.hasUnsavedChanges)
            #expect((m.document.undoManager?.groupingLevel ?? 0) > 0, "the edit's group is still open")
            let closed = closing(of: m)
            m.close()
            for await _ in closed {}
            #expect(scene.document == nil)
        }

        enum Way: String, CaseIterable {
            case closeButton, anotherFileOpened, askedForByAnotherWindow
        }

        /// D784: text still being typed is in the file, however its map closes.
        /// `aGoneWindowClosesItsDocument` is the window the system let go.
        @Test(arguments: Way.allCases) func textBeingTypedIsSaved(_ way: Way) async throws {
            let (scene, m, url) = try await typing()
            let closed = closing(of: m)
            let second = TouchScene()
            switch way {
            case .closeButton: m.close()
            case .anotherFileOpened:
                let other = try map("other")
                await scene.open(other)?.value
                #expect(scene.document?.document.fileURL == other)
            case .askedForByAnotherWindow:
                // Closed by the system, and its word of that hasn't come.
                scene.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                scene.windowScene = nil
                #expect(!scene.isConnected)
                await second.open(url)?.value
                #expect(second.document != nil && scene.document == nil)
            }
            for await _ in closed {}
            await scene.document?.document.close()
            await second.document?.document.close()
            #expect(try centralTopic(url) == "Typed just before", "\(way.rawValue)")
        }

        /// The app goes to the background, where the system may discard it: the file has the text
        /// by then, and the map is still open.
        @Test func textBeingTypedIsSavedInTheBackground() async throws {
            let (scene, m, url) = try await typing()
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                scene.enteredBackground { c.resume() }
            }
            #expect(try centralTopic(url) == "Typed just before")
            #expect(scene.document === m)
            await m.document.close()
        }

        /// A map on disk whose central topic is "Launch plan".
        func map(_ name: String) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString).nexus")
            try NexusPackage.write(nodeStyleSampleDocument(theme: "classic", style: "soft"), to: url)
            return url
        }

        /// A window with a map open and its central topic being typed.
        func typing() async throws -> (TouchScene, TouchDocumentModel, URL) {
            let url = try map("typing")
            let scene = TouchScene()
            await scene.open(url)?.value
            let m = try #require(scene.document)
            m.controller.select(m.controller.canvas.root)
            m.controller.beginEditing(replacingWith: "")
            m.controller.editorTextDidChange("Typed just before")
            return (scene, m, url)
        }

        /// Ends when the document has closed. Asked for before it's told to.
        func closing(of m: TouchDocumentModel) -> AsyncStream<Void> {
            let (stream, closed) = AsyncStream<Void>.makeStream()
            _ = NotificationCenter.default.addObserver(
                forName: UIDocument.stateChangedNotification, object: m.document, queue: .main
            ) { [weak m] _ in
                MainActor.assumeIsolated {
                    if m?.document.documentState.contains(.closed) == true { closed.finish() }
                }
            }
            return stream
        }

        func centralTopic(_ url: URL) throws -> String? {
            let c = try #require(try NexusPackage.read(from: url).orderedCanvases.first)
            return c.nodes[c.root]?.text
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
