import NexusCore
import NexusFormat
import NexusScene
import Testing
import UIKit

@testable import NexusCanvas
@testable import NexusTouch

extension HostedTests {
    /// OPN-297 on the iPad: a document with a canvas whose diagram type didn't load (its
    /// built-in package is broken) opens read-only, turns edits away, and `UIDocument` writes
    /// nothing to it: no autosave, no save on close, a save asked for in code refused. The Mac
    /// side is `UnloadedTypeDocumentTests`.
    @MainActor
    @Suite(.serialized) struct UnloadedTypeTouchTests {
        @Test func aDocumentOfATypeThatDidntLoadIsNeverWritten() async throws {
            let dir = FileManager.default.temporaryDirectory.appending(path: "unloaded-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            // The flowchart package, copied and broken, read as a release build reads it.
            let types = dir.appending(path: "Types")
            try FileManager.default.createDirectory(at: types, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: try #require(DiagramKit.builtInFolder).appending(path: "flowchart"),
                to: types.appending(path: "flowchart"))
            try Data("{ \"format\": 1, \"id\": ".utf8).write(to: types.appending(path: "flowchart/type.json"))
            let errors = DiagramKit.loadAll(in: types).errors
            #expect(errors.map(\.package) == ["flowchart"])

            // Made in a good build: a mind map tab and a flowchart tab.
            var model = nodeStyleSampleDocument(theme: "classic", style: "soft")
            model.canvases["c2"] = Canvas(id: "c2", title: "Release flow", type: .flowchart, rootText: "Start")
            model.canvasOrder.append("c2")
            let url = dir.appending(path: "Plan.nexus")
            try await TouchDocument.create(at: url, model: model).close()
            let before = NexusPackage.flatten(try FileWrapper(url: url, options: .immediate))
            let written = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

            try await DiagramKit.withFailures(errors) {
                let doc = TouchDocument(fileURL: url)
                #expect(await doc.open())
                let message = try #require(doc.store.readOnlyMessage)
                #expect(message.contains("“flowchart”"))
                let flow = CanvasController(store: doc.store, canvasID: "c2")
                flow.host = MemoryCanvasHost()
                #expect(flow.scene.nodes.isEmpty, "drawn as another type")
                let controller = CanvasController(store: doc.store)
                controller.host = MemoryCanvasHost()
                let opened = doc.store.model
                controller.addChild()
                controller.editorTextDidChange("Not kept")
                controller.commitEdit()
                #expect(doc.store.model == opened)
                doc.updateChangeCount(.done)
                #expect(!doc.hasUnsavedChanges)
                // The password stays as it is: nothing would write the file with a new one.
                #expect(!doc.setPassword("new one", hint: nil, remember: false))
                #expect(!doc.isEncrypted)
                #expect(!doc.removePassword())
                #expect(await doc.save(to: url, for: .forOverwriting) == false)
                await doc.close()
            }
            #expect(NexusPackage.flatten(try FileWrapper(url: url, options: .immediate)) == before)
            #expect(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == written)
        }

        /// An encrypted document of that kind: Set Password… and Remove Password leave its key
        /// and the password saved in the Keychain as they were.
        @Test func anEncryptedDocumentOfATypeThatDidntLoadKeepsItsPassword() async throws {
            let dir = FileManager.default.temporaryDirectory.appending(path: "unloaded-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let types = dir.appending(path: "Types")
            try FileManager.default.createDirectory(at: types, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: try #require(DiagramKit.builtInFolder).appending(path: "flowchart"),
                to: types.appending(path: "flowchart"))
            try Data("{ \"format\": 1, \"id\": ".utf8).write(to: types.appending(path: "flowchart/type.json"))
            let errors = DiagramKit.loadAll(in: types).errors

            var model = nodeStyleSampleDocument(theme: "classic", style: "soft")
            model.canvases["c2"] = Canvas(id: "c2", title: "Release flow", type: .flowchart, rootText: "Start")
            model.canvasOrder.append("c2")
            let url = dir.appending(path: "Plan.nexus")
            let doc = try await TouchDocument.create(at: url, model: model)
            // Encrypted in a good build, its password saved in the Keychain.
            #expect(doc.setPassword("old one", hint: "hint", remember: false))
            let account = try #require(doc.cryptoKey?.info.keychainAccount)
            TouchDocument.passwords.setSecret(Data("old one".utf8), account)
            defer { TouchDocument.passwords.deleteSecret(account) }

            try await DiagramKit.withFailures(errors) {
                #expect(doc.store.passwordRefusal != nil)
                #expect(!doc.setPassword("new one", hint: nil, remember: true))
                #expect(doc.cryptoKey?.info.keychainAccount == account, "the key changed")
                #expect(TouchDocument.passwords.secret(account) == Data("old one".utf8))
                #expect(!doc.removePassword())
                #expect(doc.isEncrypted && doc.cryptoKey?.info.keychainAccount == account, "the key was removed")
                #expect(TouchDocument.passwords.secret(account) == Data("old one".utf8))
                await doc.close()
            }
        }
    }
}
