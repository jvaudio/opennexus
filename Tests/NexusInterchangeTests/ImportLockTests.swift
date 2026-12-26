import Foundation
import NexusCore
import NexusFormat
import NexusInterchange
import Testing

/// D937: what is imported from a document of ours says whether that keeps AI on the device, so that whatever it goes
/// into does.
@Suite struct ImportLockTests {
    @Test(arguments: [true, false]) func anImportSaysItsDocumentsLock(_ isLocked: Bool) throws {
        var doc = DocumentModel(canvases: [Canvas(id: "c1", title: "Plan", rootText: "Plan")])
        doc.aiLocalOnly = isLocked
        let json = Data(DocumentJSON.export(doc).utf8)
        for imported in [
            try Interchange.importFile(name: "Plan.nexus", files: NexusPackage.files(for: doc)),
            try Interchange.importFile(name: "Plan.nexusjson", data: json),
        ] {
            #expect(imported.isLocked == isLocked && imported.document.aiLocalOnly == isLocked)
        }
    }
}
