import Foundation
import NexusFormat
import NexusInterchange
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// The app's calls around an encrypted document (`NexusDocument`), for a window in a test.
extension CollabMac {
    static func key(_ password: String = "Correct horse") -> PackageCrypto.Key {
        let salt = PackageCrypto.newInfo(hint: nil).salt
        return PackageCrypto.derive(password: password, info: .init(salt: salt, iterations: 1000))
    }

    /// Writes `model` to the document's file, encrypted with `key` (nil: plain), as
    /// `NexusDocument.fileWrapper` does.
    func write(_ model: DocumentModel, key: PackageCrypto.Key?) throws {
        let url = try #require(fileURL)
        var d = model
        d.idSuffix = ""
        d.encrypted = key != nil
        var files = NexusPackage.files(for: d)
        if let key { files = try PackageCrypto.encrypt(files, with: key) }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path(percentEncoded: false)) { try fm.removeItem(at: url) }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try NexusPackage.directoryWrapper(from: files).write(to: url, options: .atomic, originalContentsURL: nil)
    }

    /// The document in its file, read with `key`.
    func read(key: PackageCrypto.Key) throws -> DocumentModel {
        let files = NexusPackage.flatten(try FileWrapper(url: try #require(fileURL), options: .immediate))
        #expect(PackageCrypto.isEncrypted(files))
        return try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key))
    }

    /// Opened with the password the Keychain knows: `NexusDocument.read(from:)`, then its window.
    @discardableResult
    func open(key: PackageCrypto.Key) throws -> CollabSession? {
        let doc = try read(key: key)
        open(.blank())
        SessionFile.read(store, doc, key: key)
        fileBase.read(doc)
        return SessionFile.opened(controller, documentID: currentID, fileURL: fileURL, center: center)
    }

    /// A save of the document's own file, with the password it has now. `during`: called when
    /// the file is written and the save hasn't been heard of as done.
    func save(during: () throws -> Void = {}) throws {
        let save = fileBase.begin(inPlace: true)
        fileBase.writing(save, store: store)
        try write(store.model, key: store.fileSeal.key)
        try during()
        fileBase.finished(save, ok: true, store: store, url: fileURL)
    }

    /// `NexusDocument.lockNow`: what it holds in the window's place until the unlock.
    func lock() throws -> [String: Data] {
        let key = try #require(store.fileSeal.key)
        var d = store.model
        d.encrypted = true
        let files = try PackageCrypto.encrypt(NexusPackage.files(for: d), with: key)
        SessionFile.locked(store, placeholder: CollabFileTests.lockedPlaceholder)
        #expect(store.fileSeal.key == nil, "the key goes with the content")
        return files
    }

    /// `NexusDocument.unlock`, from what it held while locked.
    @discardableResult
    func unlock(_ files: [String: Data], key: PackageCrypto.Key) throws -> CollabSession? {
        let doc = try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key))
        fileBase.read(doc)
        return SessionFile.unlocked(store, doc, key: key, rejoin: controller, fileURL: fileURL, center: center)
    }

    /// Where one of the session's files is: the sealed one while the document has a password.
    func place(_ ext: String, _ id: String? = nil) -> URL {
        let id = id ?? currentID ?? ""
        let sealed = center.place(id, ext, sealed: true)
        if case .plain = store.fileSeal { return center.file(id, ext) }
        return FileManager.default.fileExists(atPath: sealed.path(percentEncoded: false))
            ? sealed : center.file(id, ext)
    }

    /// One of the session's files as it is on disk.
    func sessionFile(_ ext: String) throws -> Data { try Data(contentsOf: place(ext)) }

    /// Puts one of them where a build from before they had names of their own left it.
    func leaveAsBefore(_ data: Data, _ ext: String, _ id: String) throws {
        try? FileManager.default.removeItem(at: center.place(id, ext, sealed: true))
        try data.write(to: center.file(id, ext), options: .atomic)
    }
}

/// OPN-348, D730: what a live session keeps of an encrypted document on disk is sealed with
/// the document's key, and nothing is written while it's locked.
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

    /// Every file holding the secret's bytes in the session's folder or in the test's folder
    /// (the document, what's beside it, and the folder for copies), whatever its name.
    func leaks(_ m: CollabMac) throws -> [String] {
        let secret = Data(Self.secretText.utf8)
        let session = filesUnder(try #require(m.center.directory))
        return session.merging(filesUnder(root)) { a, _ in a }
            .filter { $0.value.range(of: secret) != nil }.keys.sorted()
    }

    /// Ana hosts a password-protected document that says the secret; Ben joins and edits. Only
    /// Ana's disk is looked at: Ben's copy has no password.
    func sealedSession() async throws -> (a: CollabMac, b: CollabMac, key: PackageCrypto.Key, pricing: NodeID) {
        let a = CollabMac("Ana", relay: relay)
        a.fileURL = folder("Ana").appending(path: "Secret plan.nexus")
        a.center.copiesFolder = folder("Kept")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        let pricing = try #require(m.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        m.canvases["c1"]?.nodes[pricing]?.text = Self.secretText
        let key = CollabMac.key()
        try a.write(m, key: key)
        #expect(try a.open(key: key) == nil)
        let s = try await a.start()
        #expect(try leaks(a).isEmpty, "hosting")
        let b = CollabMac("Ben", relay: relay)
        try await b.join(try #require(a.controller.inviteLink(canEdit: true)))
        let bens = try #require(b.session)
        await whenPresence(s) { s.people.count == 1 }
        await whenPresence(bens) { bens.people.count == 1 }
        try a.save()
        s.saveNow()
        #expect(try leaks(a).isEmpty, "someone joined")
        return (a, b, key, pricing)
    }

    func replicaText(_ data: Data, _ id: NodeID) throws -> String? {
        try Replica(decoding: data).doc.canvases["c1"]?.nodes[id]?.text
    }

    /// Ana hosts a session of a password-protected document, opened and saved encrypted as
    /// `NexusDocument` does. Neither her file nor the session's `replica` and `base` files hold
    /// a topic's text; they open with the document's key. While the document is locked the
    /// session's replica still holds it in memory: the limit D730 names.
    @Test func anEncryptedDocumentsSessionKeepsItsTextSealed() async throws {
        let (a, _, key, pricing) = try await sealedSession()
        let s = try #require(a.session)
        let url = try #require(a.fileURL)
        let secret = Data(Self.secretText.utf8)
        let inFile = filesUnder(url).filter { $0.value.range(of: secret) != nil }.keys.sorted()
        #expect(inFile.isEmpty, "the document's own file is encrypted")
        let sessionFolder = try #require(a.center.directory)
        let inSession = filesUnder(sessionFolder).filter { $0.value.range(of: secret) != nil }.keys.sorted()
        let id = a.documentID
        #expect(!inSession.contains { $0.hasSuffix("/\(id).replica") }, "\(inSession)")
        #expect(!inSession.contains { $0.hasSuffix("/\(id).base") }, "\(inSession)")
        // They're there, and the document's key opens them.
        let replica = try PackageCrypto.open(try a.sessionFile("replica"), with: key)
        #expect(try replicaText(replica, pricing) == Self.secretText)
        let base = try PackageCrypto.open(try a.sessionFile("base"), with: key)
        #expect(Reopening.decodeBase(base)?.canvases["c1"]?.nodes[pricing]?.text == Self.secretText)
        // Locked: the window lets go of the text; the session's replica keeps it in memory.
        SessionFile.locked(a.store, placeholder: Self.lockedPlaceholder)
        #expect(!a.store.model.canvases.values.contains { c in c.nodes.values.contains { $0.text == Self.secretText } })
        #expect(s.client.replica.doc.canvases["c1"]?.nodes[pricing]?.text == Self.secretText)
    }

    /// Edits on both sides, a save, a lock with edits arriving, an unlock, a quit while locked,
    /// reopening and unlocking: no file ever holds the text in the clear. While locked nothing
    /// of the session's is written; what arrived is on disk after the unlock, and after a quit
    /// it comes back from the session.
    @Test func noPlainCopyIsWrittenThroughASessionsLife() async throws {
        let (a, b, key, _) = try await sealedSession()
        let s = try #require(a.session)
        let id = a.documentID
        let risks = try topic(a, "Risks")
        let channels = try topic(a, "Channels")
        let pro = try topic(a, "Pro")
        a.rename(risks, Self.secretText + " (Ana)")
        await whenChanged(b.store) { b.text(risks) == Self.secretText + " (Ana)" }
        b.rename(channels, Self.secretText + " (Ben)")
        await whenChanged(a.store) { a.text(channels) == Self.secretText + " (Ben)" }
        s.saveNow()
        #expect(try leaks(a).isEmpty, "edits")
        try a.save { () throws in
            #expect(try PackageCrypto.open(try a.sessionFile("base-next"), with: key).isEmpty == false)
            #expect(try leaks(a).isEmpty, "a save under way")
        }
        #expect(try leaks(a).isEmpty, "a save")

        // An edit made just before the lock is written with the key, before it goes.
        a.rename(risks, Self.secretText + " (last)")
        try a.save()
        let held = try a.lock()
        let kept = a.kept()
        let record = try a.sessionFile("json")
        #expect(
            try replicaText(try PackageCrypto.open(try a.sessionFile("replica"), with: key), risks)
                == Self.secretText + " (last)")
        #expect(try leaks(a).isEmpty, "locked")
        b.rename(pro, Self.secretText + " (while locked)")
        await whenReplica(s) {
            s.client.replica.doc.canvases["c1"]?.nodes[pro]?.text == Self.secretText + " (while locked)"
        }
        s.saveNow()
        #expect(a.kept() == kept, "nothing is written while locked")
        #expect(try a.sessionFile("json") == record)
        #expect(try leaks(a).isEmpty, "edits arriving while locked")
        try a.unlock(held, key: key)
        #expect(a.text(pro) == Self.secretText + " (while locked)")
        #expect(
            try replicaText(try PackageCrypto.open(try a.sessionFile("replica"), with: key), pro)
                == Self.secretText + " (while locked)", "written at the unlock")
        #expect(try leaks(a).isEmpty, "unlocked")

        // Quit while locked, with an edit that arrived meanwhile.
        try a.save()
        _ = try a.lock()
        let atLock = a.kept()
        b.rename(channels, Self.secretText + " (before the quit)")
        await whenReplica(s) {
            s.client.replica.doc.canvases["c1"]?.nodes[channels]?.text == Self.secretText + " (before the quit)"
        }
        SessionFile.closed(documentID: id, center: a.center)
        #expect(a.center.sessions[id] == nil && a.kept() == atLock)
        #expect(try leaks(a).isEmpty, "quit while locked")
        // Opened again, locked: `NexusDocument.read` keeps the encrypted files.
        a.open(.blank())
        SessionFile.openedLocked(a.store)
        #expect(SessionFile.opened(a.controller, documentID: nil, fileURL: a.fileURL, center: a.center) == nil)
        let files = NexusPackage.flatten(try FileWrapper(url: try #require(a.fileURL), options: .immediate))
        let again = try #require(try a.unlock(files, key: key))
        #expect(again.pending == nil, "its replica opened")
        await whenChanged(a.store) { a.text(channels) == Self.secretText + " (before the quit)" }
        again.saveNow()
        #expect(try leaks(a).isEmpty, "unlocked after a quit")
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        #expect(try leaks(a).isEmpty, "closed")
    }

    /// The theme changed in the session and in the file while it was closed: the file's version
    /// is kept beside it, encrypted with the document's key like the file itself.
    @Test func aCopyOfAnEncryptedFileIsEncrypted() async throws {
        let (a, b, key, pricing) = try await sealedSession()
        let ours: JSONValue = .object(["name": .string("Session")])
        let mine: JSONValue = .object(["name": .string("File")])
        a.store.commitDocument("Theme", focus: "c1") { $0.theme = ours }
        await whenChanged(b.store) { b.store.model.theme == ours }
        SessionFile.closed(documentID: a.documentID, center: a.center)
        var f = try a.read(key: key)
        f.theme = mine
        try a.write(f, key: key)
        let s = try #require(try a.open(key: key))
        let copy = try #require(s.reopened?.keptAt)
        #expect(copy.lastPathComponent == "Secret plan (edited while closed).nexus")
        #expect(try leaks(a).isEmpty)
        let files = NexusPackage.flatten(try FileWrapper(url: copy, options: .immediate))
        #expect(PackageCrypto.isEncrypted(files))
        let doc = try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key))
        #expect(doc.theme == mine && doc.canvases["c1"]?.nodes[pricing]?.text == Self.secretText)
        #expect(doc.manifestExtra["documentID"] == nil)
    }

    /// Session files as the last build left them, in the clear, one of them cut short. Opening
    /// the document seals them, even with the network off, and the plain ones are gone; its
    /// session then goes on from them.
    @Test func plainSessionFilesOfAnEncryptedDocumentAreSealedOnOpening() async throws {
        let (a, _, key, pricing) = try await sealedSession()
        let id = a.documentID
        SessionFile.closed(documentID: id, center: a.center)
        for ext in ["replica", "base"] {
            let plain = try PackageCrypto.open(try a.sessionFile(ext), with: key)
            try a.leaveAsBefore(plain, ext, id)
            if ext == "base" { try a.leaveAsBefore(plain.dropLast(), "base-next", id) }
        }
        a.forgetFileVersions(id)
        #expect(try leaks(a).count == 3, "as the last build left them")
        a.prefs.set("network.collab", false)
        #expect(try a.open(key: key) == nil)
        #expect(try leaks(a).isEmpty)
        let replica = try PackageCrypto.open(try a.sessionFile("replica"), with: key)
        #expect(try replicaText(replica, pricing) == Self.secretText)
        #expect(Reopening.decodeBase(try PackageCrypto.open(try a.sessionFile("base"), with: key)) != nil)
        #expect(!FileManager.default.fileExists(atPath: a.center.file(id, "base-next").path(percentEncoded: false)))
        // The one cut short is set aside, sealed: it says the secret too.
        #expect(try PackageCrypto.open(try #require(setAside(a, id, "base-next")), with: key).count > 100)
        a.prefs.set("network.collab", true)
        let s = try #require(try a.open(key: key))
        #expect(s.pending == nil && s.reopened == nil && a.text(pricing) == Self.secretText)
    }

    /// A document without a password keeps its session's files as they were.
    @Test func aPlainDocumentsSessionFilesStayPlain() async throws {
        let (a, _) = try await session()
        try a.closeFile()
        let kept = a.kept()
        #expect(try Replica(decoding: try a.sessionFile("replica")).doc.canvases["c1"] != nil)
        a.prefs.set("network.collab", false)
        #expect(try a.openFile() == nil)
        #expect(a.kept() == kept)
    }

    /// A password set during a session: everything the session keeps is sealed once the file is
    /// (D788), a later save under way included, and again with the new key when the password changes.
    @Test func aPasswordSetDuringASessionSealsItsFiles() async throws {
        let (a, _) = try await session()
        let pricing = try topic(a, "Pricing")
        let s = try #require(a.session)
        a.rename(pricing, Self.secretText)
        try a.saveToDisk()
        SessionFile.willSave(a.store, inPlace: true)
        s.saveNow()
        let folder = try #require(a.center.directory).lastPathComponent
        #expect(try leaks(a).filter { $0.contains(folder) }.count == 3, "in the clear until there's a password")
        var key = CollabMac.key()
        for password in ["Correct horse", "Battery staple"] {
            key = CollabMac.key(password)
            SessionFile.passwordChanged(a.store, to: key, fileURL: a.fileURL)
            // The file first (D788). Then another save is under way.
            try a.save()
            SessionFile.willSave(a.store, inPlace: true)
            #expect(try leaks(a).filter { $0.contains(folder) }.isEmpty)
            for ext in ["replica", "base", "base-next"] {
                #expect(throws: Never.self) { try PackageCrypto.open(try a.sessionFile(ext), with: key) }
            }
        }
        try a.save()
        SessionFile.closed(documentID: a.documentID, center: a.center)
        #expect(try leaks(a).isEmpty)
        let again = try #require(try a.open(key: key))
        #expect(again.pending == nil && again.reopened == nil && a.text(pricing) == Self.secretText)
    }

    /// A password removed during a session: what the session keeps stays sealed until the file
    /// has been written without it (a save that began before doesn't count), then it's plain,
    /// as for any document without a password, and the session resumes from it.
    @Test func aPasswordRemovedDuringASessionUnsealsItsFilesOnceSaved() async throws {
        let (a, _, _, pricing) = try await sealedSession()
        let s = try #require(a.session)
        try a.save {
            SessionFile.passwordChanged(a.store, to: nil, fileURL: a.fileURL)
            s.saveNow()
        }
        s.saveNow()
        #expect(try leaks(a).isEmpty, "the file is still the encrypted one")
        try a.save()
        #expect(try a.readFile().canvases["c1"]?.nodes[pricing]?.text == Self.secretText)
        #expect(try replicaText(try a.sessionFile("replica"), pricing) == Self.secretText)
        let base = Reopening.decodeBase(try a.sessionFile("base"))
        #expect(base?.canvases["c1"]?.nodes[pricing]?.text == Self.secretText)
        SessionFile.closed(documentID: a.documentID, center: a.center)
        let again = try #require(try a.openFile())
        #expect(again.pending == nil && again.reopened == nil && a.text(pricing) == Self.secretText)
    }

    /// A single-file document (`.nexusjson`) is written in the clear and can't have a password
    /// (D787), so its session's files are plain too (D760). Saved as a package it can have one,
    /// and they're sealed with it. With the password removed it can be a single file again,
    /// they're plain again, and the next opening finds the session.
    @Test func aSingleFileDocumentTakesAPasswordOnceItsAPackage() async throws {
        let a = CollabMac("Ana", relay: relay)
        let single = folder("Ana").appending(path: "Plan.nexusjson")
        a.fileURL = single
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        func writeJSON() throws {
            var d = a.store.model
            d.idSuffix = ""
            d.encrypted = a.store.fileSeal.key != nil
            try Data(ViewerCopy.json(d, pretty: true, prefs: a.prefs).utf8).write(to: single, options: .atomic)
        }
        func readJSON() throws -> DocumentModel {
            try DocumentJSON.parse(try Data(contentsOf: single), name: single.lastPathComponent)
        }
        /// A save to `url`: in place, or Save As.
        func save(to url: URL) throws {
            a.fileURL = url
            let save = a.fileBase.begin(inPlace: true)
            a.fileBase.writing(save, store: a.store)
            if url == single { try writeJSON() } else { try a.write(a.store.model, key: a.store.fileSeal.key) }
            a.fileBase.finished(save, ok: true, store: a.store, url: url)
        }
        a.open(m)
        try FileManager.default.createDirectory(at: folder("Ana"), withIntermediateDirectories: true)
        try writeJSON()
        a.fileBase.read(m)
        let s = try await a.start()
        await whenReplica(s) { s.status == .live }
        let key = CollabMac.key()
        #expect(!SessionFile.passwordChanged(a.store, to: key, fileURL: single), "refused")
        #expect(a.store.fileSeal.key == nil)
        let pricing = try topic(a, "Pricing")
        a.rename(pricing, Self.secretText)
        try save(to: single)
        #expect(try readJSON().canvases["c1"]?.nodes[pricing]?.text == Self.secretText, "the file is plain")
        #expect(try replicaText(try a.sessionFile("replica"), pricing) == Self.secretText)
        #expect(Reopening.decodeBase(try a.sessionFile("base")) != nil)

        // Save As a package, then a password: the session's files are sealed.
        let package = folder("Ana").appending(path: "Plan.nexus")
        try save(to: package)
        #expect(SessionFile.passwordChanged(a.store, to: key, fileURL: package))
        try save(to: package)
        let replica = try PackageCrypto.open(try a.sessionFile("replica"), with: key)
        #expect(try replicaText(replica, pricing) == Self.secretText)
        #expect(throws: Never.self) { try PackageCrypto.open(try a.sessionFile("base"), with: key) }

        // Not a single file while it has the password; without it, it is one again: plain, and the
        // next opening finds the session. (A replica the relay never answered counts as lost, D534,
        // so its answers come first.)
        await whenSaved(s) { $0.outbox.isEmpty }
        #expect(throws: SessionFile.SingleFileRefusal.self) { try SessionFile.checkSingleFile(a.store) }
        SessionFile.passwordChanged(a.store, to: nil, fileURL: package)
        try SessionFile.checkSingleFile(a.store)
        try save(to: single)
        SessionFile.closed(documentID: a.documentID, center: a.center)
        #expect(try replicaText(try a.sessionFile("replica"), pricing) == Self.secretText)
        let doc = try readJSON()
        a.open(.blank())
        SessionFile.read(a.store, doc)
        a.fileBase.read(doc)
        let again = try #require(
            SessionFile.opened(a.controller, documentID: a.currentID, fileURL: single, center: a.center))
        #expect(again.pending == nil, "its replica was read")
        #expect(again.reopened == nil && a.text(pricing) == Self.secretText)
    }

    /// The session's file set aside because the document's key couldn't open it.
    func setAside(_ m: CollabMac, _ id: String, _ ext: String) -> Data? {
        try? Data(contentsOf: m.center.file(id, ext + ".unopened"))
    }

    /// The disk is full when an earlier build's plain files are sealed. Ana's last edit never
    /// reached the relay, and her file has it, as the base does, so only the replica can still
    /// send it. The plain files stay, the session goes on from them, and once there's room
    /// they're sealed and Ben gets the edit.
    @Test func plainSessionFilesThatCantBeSealedAreKept() async throws {
        let (a, b, key, _) = try await sealedSession()
        let id = a.documentID
        let risks = try topic(a, "Risks")
        let s = try #require(a.session)
        relay.offline = true
        relay.drop(s.client.member)
        await whenReplica(s) { s.status == .reconnecting }
        a.rename(risks, "Risks (offline)")
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        var plain: [String: Data] = [:]
        for ext in ["replica", "base"] {
            plain[ext] = try PackageCrypto.open(try a.sessionFile(ext), with: key)
            try a.leaveAsBefore(try #require(plain[ext]), ext, id)
        }
        a.forgetFileVersions(id)
        let write = a.center.writeFile
        a.center.writeFile = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        let again = try #require(try a.open(key: key))
        #expect(again.pending == nil, "its replica was read from the plain file")
        #expect(try a.sessionFile("replica") == plain["replica"] && a.sessionFile("base") == plain["base"])
        SessionFile.closed(documentID: id, center: a.center)
        #expect(try a.sessionFile("replica") == plain["replica"], "still there for the next opening")
        a.center.writeFile = write
        let third = try #require(try a.open(key: key))
        #expect(third.pending == nil && a.text(risks) == "Risks (offline)")
        #expect(try leaks(a).isEmpty, "sealed now")
        relay.offline = false
        await whenChanged(b.store) { b.text(risks) == "Risks (offline)" }
        #expect(a.text(risks) == "Risks (offline)")
    }

    /// The original is missing (its disk isn't connected) and a copy with another password is
    /// opened, with live sessions off: nothing of the session's is touched. With sessions on again it's
    /// asked about (D876). Rejoined, the copy can't open the session's files: they're set aside, not
    /// deleted, and the document waits for the session's state.
    @Test func aCopyWithAnotherPasswordSetsTheSessionsFilesAside() async throws {
        let (a, _, key, pricing) = try await sealedSession()
        let id = a.documentID
        SessionFile.closed(documentID: id, center: a.center)
        let original = try #require(a.fileURL)
        let (replica, base) = (try a.sessionFile("replica"), try a.sessionFile("base"))
        let doc = try a.read(key: key)
        // Gone, so this may be the session's own file, moved: a renamed one would be found (D876).
        try FileManager.default.removeItem(at: original)
        a.fileURL = folder("Copy").appending(path: "Secret plan.nexus")
        let other = CollabMac.key("Battery staple")
        try a.write(doc, key: other)
        a.prefs.set("network.collab", false)
        let before = filesUnder(try #require(a.center.directory))
        #expect(try a.open(key: other) == nil)
        #expect(filesUnder(try #require(a.center.directory)) == before)
        a.prefs.set("network.collab", true)
        #expect(try a.open(key: other) == nil)
        #expect(filesUnder(try #require(a.center.directory)) == before)
        let s = try #require(SessionFile.answer(.rejoin, a.controller))
        #expect(setAside(a, id, "replica") == replica && setAside(a, id, "base") == base)
        #expect(try leaks(a).isEmpty)
        #expect(s.pending != nil, "waiting for the session's state")
        #expect(a.text(pricing) == Self.secretText)
        await whenReplica(s) { s.status == .live && s.pending == nil }
        s.saveNow()
        #expect(setAside(a, id, "replica") == replica, "still there")
        #expect(try leaks(a).isEmpty)
    }

    /// The password was changed on another device while the document was closed here: the
    /// session's files are sealed with the old key. They're set aside, and the document waits
    /// for the session's state.
    @Test func aPasswordChangedElsewhereSetsTheSessionsFilesAside() async throws {
        let (a, _, key, pricing) = try await sealedSession()
        let id = a.documentID
        SessionFile.closed(documentID: id, center: a.center)
        let (replica, base) = (try a.sessionFile("replica"), try a.sessionFile("base"))
        let new = CollabMac.key("Battery staple")
        try a.write(try a.read(key: key), key: new)
        let s = try #require(try a.open(key: new))
        #expect(s.pending != nil, "waiting for the session's state")
        #expect(setAside(a, id, "replica") == replica && setAside(a, id, "base") == base)
        await whenReplica(s) { s.status == .live && s.pending == nil }
        s.saveNow()
        #expect(try replicaText(try PackageCrypto.open(try a.sessionFile("replica"), with: new), pricing) != nil)
        #expect(try leaks(a).isEmpty)
        // Leaving the session forgets its own files, not these.
        a.center.leave(s)
        #expect(throws: (any Error).self) { try a.sessionFile("replica") }
        #expect(setAside(a, id, "replica") == replica && setAside(a, id, "base") == base)
    }

    /// Revert To a version whose password isn't at hand, in an open window: it locks as an idle
    /// document does. The window lets go of its content, the last edit is in the replica on
    /// disk, and unlocking with that version's password reverts for everyone.
    @Test func revertingToAVersionWithAnotherPasswordLocks() async throws {
        let (a, b, key, pricing) = try await sealedSession()
        let s = try #require(a.session)
        let risks = try topic(a, "Risks")
        var version = try a.read(key: key)
        version.canvases["c1"]?.nodes[pricing]?.text = Self.secretText + " (old)"
        let old = CollabMac.key("An old one")
        a.rename(risks, "Risks (last)")
        SessionFile.openedLocked(a.store, inWindow: Self.lockedPlaceholder)
        #expect(a.store.fileSeal.key == nil && s.locked)
        #expect(a.store.model.canvases["c1"]?.title == "Locked", "nothing of the document is on screen")
        let replica = try PackageCrypto.open(try a.sessionFile("replica"), with: key)
        #expect(try replicaText(replica, risks) == "Risks (last)", "kept before the key went")
        SessionFile.unlocked(a.store, version, key: old, center: a.center)
        #expect(a.text(pricing) == Self.secretText + " (old)" && a.text(risks) == "Risks")
        await whenChanged(b.store) { b.text(pricing) == Self.secretText + " (old)" }
        let kept = try PackageCrypto.open(try a.sessionFile("replica"), with: old)
        #expect(try replicaText(kept, pricing) == Self.secretText + " (old)")
        #expect(try leaks(a).isEmpty)
    }

    enum Unopenable: CaseIterable { case damaged, wrongKey }

    /// A sealed replica that can't be opened is a lost one: the window keeps its file's version
    /// and waits for the session's state, and nothing empty reaches either document.
    @Test(arguments: Unopenable.allCases) func aSealedReplicaThatCantBeOpenedIsLost(_ how: Unopenable) async throws {
        let (a, b, key, pricing) = try await sealedSession()
        let id = a.documentID
        let risks = try topic(a, "Risks")
        SessionFile.closed(documentID: id, center: a.center)
        b.rename(risks, "Risks (Ben)")
        var data = try a.sessionFile("replica")
        switch how {
        case .damaged: data[data.count / 2] ^= 0xFF
        case .wrongKey:
            data = try PackageCrypto.seal(try PackageCrypto.open(data, with: key), with: CollabMac.key("Other"))
        }
        try data.write(to: a.place("replica"), options: .atomic)
        let s = try #require(try a.open(key: key))
        #expect(s.pending != nil, "waiting for the session's state")
        #expect(setAside(a, id, "replica") == data, "set aside, not deleted")
        #expect(a.text(pricing) == Self.secretText, "the file's version meanwhile")
        await whenReplica(s) { s.status == .live && s.pending == nil }
        #expect(a.text(pricing) == Self.secretText && a.text(risks) == "Risks (Ben)")
        // Ana's next presence goes after anything her window sent on going live.
        let bens = try #require(b.session)
        s.setPresence(canvas: "c1", selection: [pricing], editing: pricing, viewport: nil)
        await whenPresence(bens) { bens.people.contains { $0.presence?.editing == pricing.rawValue } }
        let topics = try #require(launchPlanDocument().canvases["c1"]).nodes.count
        #expect(a.store.model.canvases["c1"]?.nodes.count == topics)
        #expect(b.store.model.canvases["c1"]?.nodes.count == topics && b.text(risks) == "Risks (Ben)")
        #expect(sharedCanonical(a.store.model) == sharedCanonical(b.store.model))
        s.saveNow()
        #expect(try leaks(a).isEmpty)
    }

    /// An encrypted document unlocked without its key being handed over (a caller's mistake)
    /// writes nothing for its session, rather than writing it in the clear.
    @Test func anEncryptedDocumentWithoutItsKeyWritesNothing() async throws {
        let (a, _, key, _) = try await sealedSession()
        let s = try #require(a.session)
        let files = try a.lock()
        let kept = a.kept()
        SessionFile.unlocked(a.store, try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key)))
        a.rename(try topic(a, "Risks"), Self.secretText + " (no key)")
        SessionFile.willSave(a.store, inPlace: true)
        s.saveNow()
        #expect(a.kept() == kept)
        #expect(try leaks(a).isEmpty)
    }
}

/// Waits, without polling, until what `session` would keep for the relay satisfies `check`,
/// looking again whenever it changes.
@MainActor
func whenSaved(_ session: CollabSession, _ check: @escaping @MainActor (RoomClient.Saved) -> Bool) async {
    if check(session.client.saved) { return }
    let before = session.client.onSave
    let ok = await signalled { once in
        session.client.onSave = { [weak session] in
            before?()
            if let session, check(session.client.saved) { once.fire(true) }
        }
    }
    session.client.onSave = before
    #expect(ok, "timed out waiting for the relay's answers")
}
