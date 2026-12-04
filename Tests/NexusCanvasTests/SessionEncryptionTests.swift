import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-348: what a live session keeps of an encrypted document, on disk and in memory.
extension CollabFileTests {
    static let secretText = "Sealed pricing 7Q4"

    /// Every file under `folder`, by its path.
    func filesUnder(_ folder: URL) -> [String: Data] {
        let fm = FileManager.default
        var out: [String: Data] = [:]
        let items = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        for case let url as URL in items?.allObjects ?? [] {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                let data = try? Data(contentsOf: url)
            else { continue }
            out[url.path(percentEncoded: false)] = data
        }
        return out
    }

    /// DOCUMENTS TODAY'S BEHAVIOUR, which OPN-348 asks the maintainer to decide on; it is not
    /// a guarantee. Ana hosts a session of a password-protected document, opened and saved
    /// encrypted as `NexusDocument` does. Her file holds no plain text, but the session's
    /// `replica` and `base` files in the app's container hold a topic's text as written, and
    /// while the document is locked the session's replica still holds it in memory. When a
    /// decision changes this, the expectations below change with it.
    @Test func anEncryptedDocumentsSessionKeepsItsTextUnencryptedToday() async throws {
        let a = CollabMac("Ana", relay: relay)
        let url = folder("Ana").appending(path: "Secret plan.nexus")
        a.fileURL = url
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        let pricing = try #require(m.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        m.canvases["c1"]?.nodes[pricing]?.text = Self.secretText
        let key = PackageCrypto.derive(password: "Correct horse", info: PackageCrypto.newInfo(hint: nil))
        func writeSealed(_ d: DocumentModel) throws {
            var d = d
            d.idSuffix = ""
            d.encrypted = true
            let files = try PackageCrypto.encrypt(NexusPackage.files(for: d), with: key)
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path(percentEncoded: false)) { try fm.removeItem(at: url) }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try NexusPackage.directoryWrapper(from: files).write(to: url, options: .atomic, originalContentsURL: nil)
        }
        try writeSealed(m)
        // Opened with its password, as `NexusDocument.read(from:)` does.
        let sealed = NexusPackage.flatten(try FileWrapper(url: url, options: .immediate))
        #expect(PackageCrypto.isEncrypted(sealed))
        let opened = try NexusPackage.read(files: try PackageCrypto.decrypt(sealed, with: key))
        a.open(opened)
        a.fileBase.read(opened)
        let s = try await a.start()
        // A save of its own file, encrypted, as `NexusDocument.save` and `fileWrapper` do.
        let save = a.fileBase.begin(inPlace: true)
        a.fileBase.writing(save, store: a.store)
        try writeSealed(a.store.model)
        a.fileBase.finished(save, ok: true, store: a.store, url: url)
        s.saveNow()
        let secret = Data(Self.secretText.utf8)
        let inFile = filesUnder(url).filter { $0.value.range(of: secret) != nil }.keys.sorted()
        #expect(inFile.isEmpty, "the document's own file is encrypted")
        let sessionFolder = try #require(a.center.directory)
        let inSession = filesUnder(sessionFolder).filter { $0.value.range(of: secret) != nil }.keys.sorted()
        let id = a.documentID
        #expect(inSession.contains { $0.hasSuffix("/\(id).replica") }, "\(inSession)")
        #expect(inSession.contains { $0.hasSuffix("/\(id).base") }, "\(inSession)")
        // Locked: the window lets go of the text; the session's replica keeps it in memory.
        SessionFile.locked(a.store, placeholder: Self.lockedPlaceholder)
        #expect(!a.store.model.canvases.values.contains { c in c.nodes.values.contains { $0.text == Self.secretText } })
        #expect(s.client.replica.doc.canvases["c1"]?.nodes[pricing]?.text == Self.secretText)
    }
}
