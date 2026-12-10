import Foundation
import Testing

@testable import NexusCore

/// OPN-297: a built-in type whose package is broken or missing is a type that didn't load,
/// told apart from a type a newer file names (which still reads as a mind map). The broken
/// package here is a real one: the flowchart's folder with its manifest damaged, read by
/// `loadAll` (the release path, which logs and asserts only in `report`).
@Suite struct UnloadedTypeTests {
    /// The flowchart package copied into a temporary `Types/`-like folder, its manifest
    /// replaced by `manifest`; nil leaves the folder out (a package missing from the bundle).
    static func brokenFlowchart(manifest: String?) throws -> (folder: URL, errors: [DiagramKitError]) {
        let root = FileManager.default.temporaryDirectory.appending(path: "broken-kit-\(UUID().uuidString)")
        let source = try #require(DiagramKit.builtInFolder).appending(path: "flowchart")
        let folder = root.appending(path: "flowchart")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let manifest {
            try FileManager.default.copyItem(at: source, to: folder)
            try Data(manifest.utf8).write(to: folder.appending(path: "type.json"))
        }
        let loaded = DiagramKit.loadAll(in: root)
        #expect(loaded.packages.isEmpty)
        return (
            root,
            loaded.errors
                + DiagramKit.missingBuiltIns(loaded: loaded.packages, errors: loaded.errors, expecting: [.flowchart])
        )
    }

    @Test func aBrokenBuiltInPackageIsATypeThatDidntLoad() throws {
        let (root, errors) = try Self.brokenFlowchart(manifest: "{ \"format\": 1, \"id\": ")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(errors.map(\.package) == ["flowchart"])
        var doc = DocumentModel.blank(type: .mindmap)
        doc.canvases["c2"] = Canvas(id: "c2", title: "Release flow", type: .flowchart)
        doc.canvasOrder.append("c2")

        // Outside the scope the build's own flowchart loaded.
        #expect(DiagramKit.failure(.flowchart) == nil)
        #expect(DiagramKit.unloadedTypes(in: doc).isEmpty)

        DiagramKit.withFailures(errors) {
            #expect(DiagramKit.failure(.flowchart)?.package == "flowchart")
            #expect(DiagramKit.failure(.mindmap) == nil)
            #expect(DiagramKit.unloadedTypes(in: doc) == [.flowchart])
            // Not listed anywhere a type is offered.
            #expect(!DiagramDescriptor.all.contains { $0.type == .flowchart })
            #expect(DiagramDescriptor[.flowchart].kit == nil)
        }
    }

    @Test func aMissingBuiltInPackageIsATypeThatDidntLoad() throws {
        let (root, errors) = try Self.brokenFlowchart(manifest: nil)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(errors == [DiagramKitError(package: "flowchart", problems: ["its package is missing"])])
        DiagramKit.withFailures(errors) {
            #expect(DiagramKit.failure(.flowchart) == errors.first)
        }
    }

    /// A type a newer file names isn't one the app ships: it still reads as a mind map named
    /// after its id, and the document stays editable (D6).
    @Test func aTypeFromANewerFileIsntAFailure() {
        let kanban = DiagramType(rawValue: "kanban")
        #expect(DiagramKit.failure(kanban) == nil)
        #expect(DiagramKit.unloadedTypes(in: .blank(type: kanban)).isEmpty)
        #expect(DiagramDescriptor[kanban].name == "kanban")
    }

    /// A type that failed has no descriptor of its own, even where a call adds a package of
    /// that id (`withTypes`): the failure is checked first.
    @Test func aFailedTypeOutranksATypeAddedForACall() throws {
        let (root, errors) = try Self.brokenFlowchart(manifest: "{ \"format\": 1, \"id\": ")
        defer { try? FileManager.default.removeItem(at: root) }
        let good = DiagramKit.loadAll(in: try #require(DiagramKit.builtInFolder)).packages
        let flowchart = try #require(good.first { $0.id == "flowchart" })
        try DiagramKit.withFailures(errors) {
            try DiagramKit.withTypes([flowchart]) {
                #expect(DiagramDescriptor[.flowchart].kit == nil)
            }
        }
    }

    /// The ids a build must load are the folders it ships, so a folder missing from a bundle
    /// is caught as a failure rather than reading its documents as mind maps.
    @Test func theBuiltInIDsAreTheShippedFolders() throws {
        let folder = try #require(DiagramKit.builtInFolder)
        let shipped = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") }
        #expect(Set(DiagramKit.builtInIDs.map(\.rawValue)) == Set(shipped))
        #expect(DiagramKit.builtInIDs.allSatisfy { DiagramKit.failure($0) == nil })
    }
}
