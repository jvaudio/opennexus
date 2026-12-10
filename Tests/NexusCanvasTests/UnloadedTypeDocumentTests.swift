import AppKit
import Foundation
import NexusFormat
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusScene

/// OPN-297: a document with a canvas whose diagram type didn't load (its built-in package is
/// broken) isn't drawn as a mind map. It opens read-only with a message naming the type, edits
/// are turned away, and no save or autosave writes its file. The broken package is the
/// flowchart's folder with its manifest damaged, read through `DiagramKit.loadAll` (the
/// release path: no assertion there), and `DiagramKit.withFailures` makes this task see the
/// build as one where it failed.
@MainActor
@Suite(.serialized) struct UnloadedTypeDocumentTests {
    static let type = "com.opennexus.document"
    let root = FileManager.default.temporaryDirectory.appending(path: "unloaded-type-\(UUID().uuidString)")

    /// The flowchart package, copied and broken, as `loadAll` reports it.
    func brokenFlowchart() throws -> [DiagramKitError] {
        let types = root.appending(path: "Types")
        let folder = types.appending(path: "flowchart")
        try FileManager.default.createDirectory(at: types, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: try #require(DiagramKit.builtInFolder).appending(path: "flowchart"), to: folder)
        try Data("{ \"format\": 1, \"id\": ".utf8).write(to: folder.appending(path: "type.json"))
        let loaded = DiagramKit.loadAll(in: types)
        #expect(loaded.packages.isEmpty && loaded.errors.map(\.package) == ["flowchart"])
        return loaded.errors
    }

    /// The launch plan (a mind map) with a second tab: a flowchart with two steps.
    func planWithAFlowchart() throws -> DocumentModel {
        var doc = launchPlanDocument()
        var flow = Canvas(id: "c2", title: "Release flow", type: .flowchart, rootText: "Start")
        var undo = UndoStack()
        try flow.edit("Steps", undo: &undo) { e in
            let build = try e.addChild(of: e.canvas.root, text: "Build")
            try e.addChild(of: build, text: "Ship?")
        }
        doc.canvases["c2"] = flow
        doc.canvasOrder.append("c2")
        return doc
    }

    /// The file's package, byte for byte, and when it was last changed.
    func onDisk(_ url: URL) throws -> ([String: Data], Date?) {
        let files = NexusPackage.flatten(try FileWrapper(url: url, options: .immediate))
        return (files, try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    }

    /// A document open from its file, as NSDocument leaves one it has read.
    func opened(_ url: URL) throws -> AutosavingDocument {
        let doc = AutosavingDocument()
        let model = try NexusPackage.read(from: url)
        doc.store.replace(with: model)
        doc.fileBase.read(model)
        doc.fileURL = url
        doc.fileType = Self.type
        doc.fileModificationDate = try url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        return doc
    }

    @Test(.timeLimit(.minutes(1))) func aDocumentOfATypeThatDidntLoadOpensReadOnlyAndIsNeverWritten() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "Launch plan.nexus")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try CollabMac.write(try planWithAFlowchart(), to: url)
        let errors = try brokenFlowchart()
        let before = try onDisk(url)

        try await DiagramKit.withFailures(errors) {
            let doc = try opened(url)
            let store = doc.store

            // Read-only, with a message naming the type.
            let message = try #require(store.readOnlyMessage, "the document isn't read-only")
            #expect(message.contains("“flowchart”"), "\(message)")
            #expect(message.contains("couldn’t load"), "\(message)")

            // The flowchart tab isn't drawn as a mind map (or at all); the mind map tab is drawn.
            let flow = CanvasController(store: store, canvasID: "c2")
            flow.host = MemoryCanvasHost()
            #expect(flow.scene.nodes.isEmpty, "drawn as another type: \(flow.scene.nodes.count) topics")
            #expect(flow.readOnlyNotice == message)
            let plan = CanvasController(store: store, canvasID: "c1")
            plan.host = MemoryCanvasHost()
            #expect(!plan.scene.nodes.isEmpty)

            // Edits are turned away, on either tab, and each tab's window says so (the notice
            // says why). Nobody's edit (a capture) is told with the message.
            final class Probe {}
            let probe = Probe()
            var told: [String] = []
            store.observeReadOnly(probe) { told.append($0) }
            let model = store.model
            plan.addChild()
            plan.editorTextDidChange("Not kept")
            plan.commitEdit()
            flow.select(store.model.canvases["c2"]!.root)
            flow.addChild()
            flow.commitEdit()
            #expect(store.model == model, "an edit was applied")
            #expect(plan.toast?.text == "Read only: your changes aren’t kept")
            #expect(flow.toast?.text == "Read only: your changes aren’t kept")
            #expect(told.isEmpty, "\(told)")
            var unclaimed = Patch(canvasID: "c1")
            unclaimed.metaAfter = store.model.canvases["c1"]
            unclaimed.metaAfter?.title = "Captured"
            unclaimed.metaBefore = store.model.canvases["c1"]
            store.commit(unclaimed)
            #expect(store.model == model, "an edit was applied")
            #expect(told == [message], "\(told)")
            #expect(!doc.isDocumentEdited)

            // ⌘S is refused with the message; an autosave (in place, as the app's) and the
            // timer's autosave write nothing.
            let log = SaveLog()
            doc.save(to: url, ofType: Self.type, for: .saveOperation) { log.ended("save", $0) }
            doc.save(to: url, ofType: Self.type, for: .autosaveInPlaceOperation) { log.ended("autosave", $0) }
            doc.updateChangeCount(.changeDone)
            #expect(!doc.isDocumentEdited, "a change outside undo would bring an autosave")
            doc.autosave(withImplicitCancellability: false) { log.ended("timer", $0) }
            await log.untilEnded(3)
            let saved = log.finished.first { $0.0 == "save" }?.1
            #expect((saved as NSError?)?.localizedDescription == message, "\(String(describing: saved))")
            #expect(log.finished.filter { $0.0 != "save" }.allSatisfy { $0.1 == nil }, "\(log.finished)")
            #expect(doc.events.isEmpty, "contents were made: \(doc.events)")
            let after = try onDisk(url)
            #expect(after.0 == before.0, "the file's contents changed")
            #expect(after.1 == before.1, "the file was written")
            doc.close()
        }
    }

    /// The same document in a build whose flowchart loaded opens as ever: editable, drawn,
    /// saved.
    @Test func theSameDocumentInAGoodBuildIsEditable() throws {
        let store = DocumentStore(model: try planWithAFlowchart())
        #expect(store.readOnlyMessage == nil)
        let flow = CanvasController(store: store, canvasID: "c2")
        #expect(flow.scene.nodes.count == 3)
        #expect(flow.readOnlyNotice == nil)
        flow.addChild()
        flow.commitEdit()
        #expect(store.model.canvases["c2"]?.nodes.count == 4)
    }

    /// A failed type's starters aren't listed, as `withTypes` doesn't register them: a type
    /// added for a call may take one's id, and a lookup by that id finds the added starter,
    /// never the failed type's (review of #71).
    @Test func aFailedTypesStarterIDsGoToATypeAddedForACall() throws {
        let errors = try brokenFlowchart()
        defer { try? FileManager.default.removeItem(at: root) }
        // The test ERD package with one starter, under the flowchart's `apiFlow` id.
        let folder = root.appending(path: "testErd")
        try FileManager.default.copyItem(at: KitLookupTests.fixture, to: folder)
        try FileManager.default.createDirectory(
            at: folder.appending(path: "starters"), withIntermediateDirectories: true)
        let starter: [String: Any] = [
            "id": "apiFlow", "name": "Orders schema", "summary": "Customers and their orders", "kicker": "ERD",
            "category": "software", "type": "testErd", "title": "Orders schema", "order": 2,
            "outline": ["Customers", "  Orders"],
        ]
        try JSONSerialization.data(withJSONObject: starter).write(to: folder.appending(path: "starters/apiFlow.json"))
        let manifest = folder.appending(path: "type.json")
        var m = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        m["starters"] = ["starters/apiFlow.json"]
        try JSONSerialization.data(withJSONObject: m).write(to: manifest)
        let erd = try DiagramKit.load(folder: folder)
        #expect(erd.starters.map(\.id) == ["apiFlow"])

        // In a good build the flowchart lists `apiFlow`, so the id is taken.
        #expect(StarterLibrary.starter("apiFlow")?.type == .flowchart)
        #expect(throws: DiagramKitError.self) { try DiagramKit.withTypes([erd]) {} }

        try DiagramKit.withFailures(errors) {
            #expect(!StarterLibrary.templates.contains { $0.type == .flowchart })
            #expect(StarterLibrary.starter("apiFlow") == nil)
            try DiagramKit.withTypes([erd]) {
                #expect(StarterLibrary.unreadAddedStarters.isEmpty)
                #expect(StarterLibrary.templates.filter { $0.id == "apiFlow" }.map(\.type) == [erd.type])
                #expect(StarterLibrary.starter("apiFlow")?.type == erd.type)
                #expect(StarterLibrary.starter("apiFlow")?.name == "Orders schema")
            }
        }
    }

    /// The notice over the canvas, drawn offscreen (set NEXUS_SNAPSHOT_DIR to keep the PNG).
    @Test func theNoticeIsDrawnOverTheCanvas() async throws {
        let errors = try brokenFlowchart()
        defer { try? FileManager.default.removeItem(at: root) }
        try DiagramKit.withFailures(errors) {
            let controller = CanvasController(store: DocumentStore(model: try planWithAFlowchart()), canvasID: "c2")
            let text = try #require(controller.readOnlyNotice)
            // An edit turned away says so in a toast, under the notice.
            controller.addChild()
            #expect(controller.toast?.text == "Read only: your changes aren’t kept")
            // On the opaque surface the chrome has with Reduce Transparency on: Liquid Glass
            // doesn't draw offscreen.
            let surface = RoundedRectangle(cornerRadius: 10)
            let notice = ReadOnlyNoticeView.content(text).background(Color.windowBackground, in: surface)
                .overlay(surface.stroke(.separator))
            let r = ImageRenderer(content: notice.frame(width: 640).padding(12).background(Color.controlBackground))
            r.scale = 2
            let image = try #require(r.nsImage, "the notice drew nothing")
            // Two lines at 560 points wide: the message wraps rather than running off.
            #expect(image.size.height > 50, "\(image.size)")
            if let dir = ProcessInfo.processInfo.environment["NEXUS_SNAPSHOT_DIR"],
                let tiff = image.tiffRepresentation,
                let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
            {
                try png.write(to: URL(fileURLWithPath: dir).appending(path: "read-only-notice.png"))
            }
        }
    }
}
