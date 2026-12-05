import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange

/// OPN-299: Copy as Mermaid writes what Export › Mermaid writes, for every type that
/// declares a flavour.
@MainActor
@Suite(.serialized) struct CopyMermaidTests {
    /// A small canvas of the type: a root, two topics and a relationship between them.
    static func document(_ t: DiagramType) -> DocumentModel {
        var c = Canvas(id: "c1", title: "Sample", type: t, rootText: "Root")
        var undo = UndoStack()
        c.edit("Sample", undo: &undo) { e in
            let a = try! e.addChild(of: e.canvas.root, text: "Alpha")
            let b = try! e.addChild(of: e.canvas.root, text: "Beta")
            _ = try! e.addChild(of: a, text: "Gamma")
            _ = e.connect(a, to: b)
        }
        return DocumentModel(canvases: [c])
    }

    /// The flavoured types, read from the built-in packages so a new type is covered.
    nonisolated static var flavoured: [DiagramTypePackage] { DiagramKit.builtIns.filter { $0.export.mermaid != nil } }

    @Test func thePackagesDeclareFlavours() {
        // Guards the loop below against passing on an empty list.
        #expect(Self.flavoured.count > 1)
    }

    @Test(arguments: flavoured.map(\.id))
    func copyMatchesExport(_ id: String) throws {
        let p = try #require(DiagramKit.builtIns.first { $0.id == id })
        let h = CanvasHarness(model: Self.document(p.type))
        let pasteboard = MemoryPasteboard()
        h.controller.pasteboard = pasteboard
        #expect(h.controller.perform(.copyMermaid))
        let copied = try #require(pasteboard.string(forType: .string))
        let exported = try #require(
            h.controller.exportText(ExportState.remembered(.mermaid, prefs: h.controller.prefs)))
        #expect(copied == exported, "\(id)")
        // And it is the type's own flavour, as the package declares it.
        let flavour = try #require(p.export.mermaid.flatMap(MermaidFormat.Flavour.init(rawValue:)))
        #expect(copied == MermaidFormat.export(h.canvas, flavour: flavour), "\(id)")
    }
}
