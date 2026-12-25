import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-348's follow-ups: with Keep AI chats on "This Mac" a document's chats aren't in its file,
/// so reading the file again has to bring them back, or the next save writes none over them.
/// These make the calls `NexusDocument.read(from:)` makes.
@MainActor
@Suite struct RevertChatsTests {
    let chat: AIChat = {
        var c = AIChat(id: "kept", title: "Kept on this Mac")
        c.messages = [AIMessage(role: "user", text: "Kept on this Mac")]
        return c
    }()

    /// The document as its file holds it: no chats.
    func document() -> DocumentModel {
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string("doc-revert")
        return m
    }

    func kept(_ id: String) -> [AIChat] { id == "doc-revert" ? [chat] : [] }

    func encrypted(_ m: DocumentModel, _ key: PackageCrypto.Key) throws -> [String: Data] {
        var m = m
        m.encrypted = true
        return try PackageCrypto.encrypt(NexusPackage.files(for: m), with: key)
    }

    /// The window: unlocked with `key`, with the chat in it.
    func window(_ key: PackageCrypto.Key?) -> DocumentStore {
        var open = document()
        open.chats = [chat]
        let store = DocumentStore(model: open)
        store.fileSeal = key.map(FileSeal.key) ?? .plain
        return store
    }

    /// The regression: an encrypted document reverted with the key in memory.
    @Test func revertingWithTheKeyInMemoryKeepsTheChats() throws {
        let key = CollabMac.key()
        let store = window(key)
        let doc = try SessionFile.readWithKeyInMemory(store, try encrypted(document(), key), keptChats: { kept($0) })
        #expect(doc?.canvases == store.model.canvases)
        #expect(store.model.chats == [chat], "the next save would write none over them")
        #expect(store.fileSeal.key != nil)
    }

    /// The Keychain's branch and a document without a password end in `read` alone.
    @Test(arguments: [true, false]) func readingTheFileAgainKeepsTheChats(_ password: Bool) {
        let key = password ? CollabMac.key() : nil
        let store = window(key)
        SessionFile.read(store, document(), key: key, keptChats: { kept($0) })
        #expect(store.model.chats == [chat])
    }

    /// Chats in the file itself are the file's, and those kept here come beside them (OPN-407).
    @Test func chatsInTheFileAreRead() {
        var inFile = document()
        inFile.chats = [AIChat(id: "file", title: "In the file")]
        let store = window(nil)
        SessionFile.read(store, inFile, keptChats: { kept($0) })
        #expect(store.model.chats == inFile.chats + [chat])
    }

    /// Only the file's own key opens it from memory; otherwise nothing changes, and the app goes
    /// on to the Keychain and the password sheet.
    @Test func onlyTheFilesOwnKeyIsUsedFromMemory() throws {
        let key = CollabMac.key()
        let files = try encrypted(document(), key)
        let info = try #require(PackageCrypto.info(files))
        let store = window(key)
        #expect(SessionFile.keyInMemory(store, for: info)?.info == key.info)
        #expect(SessionFile.keyInMemory(store, for: .init(salt: info.salt, iterations: info.iterations + 1)) == nil)
        // The password was removed and the file not saved without it yet: still the file's key.
        store.fileSeal = .removing(key, after: 0)
        #expect(SessionFile.keyInMemory(store, for: info)?.info == key.info)
        let before = store.model
        for seal in [FileSeal.plain, .withheld, .key(CollabMac.key("Battery staple"))] {
            store.fileSeal = seal
            #expect(SessionFile.keyInMemory(store, for: info) == nil)
            #expect(try SessionFile.readWithKeyInMemory(store, files, keptChats: { kept($0) }) == nil)
            #expect(store.model == before)
        }
    }
}

extension CollabFileTests {
    /// In a live session a revert is this window's edit, and the kept chats come back too, with
    /// the key in memory and through the password sheet alike.
    @Test func revertingInASessionKeepsTheChatsOnThisDevice() async throws {
        let (a, _, key, pricing) = try await sealedSession()
        let id = a.documentID
        var chat = AIChat(id: "kept", title: "Kept on this Mac")
        chat.messages = [AIMessage(role: "user", text: "Kept on this Mac")]
        let kept: (String) -> [AIChat] = { $0 == id ? [chat] : [] }
        var version = try a.read(key: key)
        version.canvases["c1"]?.nodes[pricing]?.text = Self.secretText + " (old)"
        a.store.updateDocument { $0.chats = [chat] }
        let files = try PackageCrypto.encrypt(NexusPackage.files(for: version), with: key)
        #expect(try SessionFile.readWithKeyInMemory(a.store, files, keptChats: kept) != nil)
        #expect(a.text(pricing) == Self.secretText + " (old)" && a.store.model.chats == [chat])

        version.canvases["c1"]?.nodes[pricing]?.text = Self.secretText + " (older)"
        SessionFile.openedLocked(a.store, inWindow: Self.lockedPlaceholder)
        #expect(a.store.model.chats.isEmpty)
        SessionFile.unlocked(
            a.store, version, key: CollabMac.key("An old one"), center: a.center, keptChats: kept)
        #expect(a.text(pricing) == Self.secretText + " (older)" && a.store.model.chats == [chat])
    }

    /// Every file set aside for `ext`, oldest first.
    func allSetAside(_ m: CollabMac, _ id: String, _ ext: String) throws -> [Data] {
        let folder = try #require(m.center.directory)
        return try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasPrefix("\(id).\(ext).unopened") }
            .sorted { ($0.count, $0) < ($1.count, $1) }
            .map { try Data(contentsOf: folder.appending(path: $0)) }
    }

    /// The password is changed on another device twice while the document is closed here. The
    /// files set aside the second time go beside the first, and both are still there when the
    /// host ends the session.
    @Test func filesSetAsideTwiceAreBothKeptAfterTheSessionEnds() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        var current = key
        var replicas: [Data] = []
        var bases: [Data] = []
        for password in ["Battery staple", "Third time lucky"] {
            SessionFile.closed(documentID: id, center: a.center)
            replicas.append(try a.sessionFile("replica"))
            bases.append(try a.sessionFile("base"))
            let new = CollabMac.key(password)
            try a.write(try a.read(key: current), key: new)
            current = new
            let s = try #require(try a.open(key: new))
            await whenReplica(s) { s.status == .live && s.pending == nil }
            s.saveNow()
        }
        #expect(try allSetAside(a, id, "replica") == replicas)
        #expect(try allSetAside(a, id, "base") == bases)
        await a.center.end(try #require(a.session))
        #expect(a.center.record(id) == nil, "the session is forgotten")
        #expect(try allSetAside(a, id, "replica") == replicas)
        #expect(try allSetAside(a, id, "base") == bases)
    }

    /// Five of each are kept; the oldest goes first.
    @Test func onlyTheLatestFilesSetAsideAreKept() throws {
        let a = CollabMac("Ana", relay: relay)
        let id = a.documentID
        let folder = try #require(a.center.directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sealed = (1...7).map { Data([0xFF, 0xFE, UInt8($0)]) }
        for data in sealed {
            try data.write(to: a.center.file(id, "replica"))
            a.center.setAside(id, "replica", data, .plain)
            #expect(throws: (any Error).self, "moved, not copied") {
                try Data(contentsOf: a.center.file(id, "replica"))
            }
        }
        #expect(try allSetAside(a, id, "replica") == Array(sealed.suffix(5)))
        #expect(try allSetAside(a, id, "base").isEmpty)
    }

    enum Loss: CaseIterable { case missing, unopenable }

    /// OPN-359. Ana edits offline, saves and closes: her file and the base both hold the edits,
    /// and the relay never had them. Then her replica is lost. Ben has renamed a topic she added
    /// to. Reopened, the window keeps both sides, and Ben gets what Ana did.
    @Test(arguments: Loss.allCases) func editsNeverSentSurviveALostReplica(_ how: Loss) async throws {
        let (a, b, key, _) = try await sealedSession()
        let id = a.documentID
        let (risks, channels) = (try topic(a, "Risks"), try topic(a, "Channels"))
        let s = try #require(a.session)
        await whenSaved(s) { $0.outbox.isEmpty }
        relay.offline = true
        relay.drop(s.client.member)
        await whenReplica(s) { s.status == .reconnecting }
        a.rename(risks, "Risks (offline)")
        a.controller.select(channels)
        a.controller.addChild()
        a.controller.editorTextDidChange("Added offline")
        a.controller.commitEdit()
        let added = try topic(a, "Added offline")
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        #expect(a.center.record(id)?.saved.outbox.isEmpty == false, "never sent")
        let base = try #require(Reopening.decodeBase(try PackageCrypto.open(try a.sessionFile("base"), with: key)))
        #expect(Reopening.sameShared(base, try a.read(key: key)), "the file equals the base")
        b.rename(channels, "Channels (Ben)")

        let replica = a.place("replica")
        switch how {
        case .missing: try FileManager.default.removeItem(at: replica)
        case .unopenable:
            let data = try PackageCrypto.open(try Data(contentsOf: replica), with: key)
            try PackageCrypto.seal(data, with: CollabMac.key("Other")).write(to: replica, options: .atomic)
        }
        // Opened and closed once before the relay is back: it's still known.
        let waiting = try #require(try a.open(key: key))
        #expect(waiting.pending != nil && a.text(risks) == "Risks (offline)")
        SessionFile.closed(documentID: id, center: a.center)
        relay.offline = false
        let again = try #require(try a.open(key: key))
        await whenReplica(again) { again.status == .live && again.pending == nil }
        #expect(again.reopened?.kind == .keptBoth)
        #expect(again.reopened?.clashes.sorted() == ["“Channels (Ben)”", "“Risks”"])
        #expect(a.text(added) == "Added offline", "merged")
        #expect(a.text(channels) == "Channels (Ben)")
        let copy = a.store.model.canvases.values.first { $0.title == "Launch plan (edited while closed)" }
        #expect(copy?.nodes.values.contains { $0.text == "Risks (offline)" } == true, "kept beside")
        await whenChanged(b.store) {
            b.text(added) == "Added offline"
                && b.store.model.canvases.values.contains { $0.nodes.values.contains { $0.text == "Risks (offline)" } }
        }
        #expect(sharedCanonical(a.store.model) == sharedCanonical(b.store.model))
        #expect(try leaks(a).isEmpty)

        // Saved and opened again: nothing more to merge.
        await whenSaved(again) { $0.outbox.isEmpty }
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        let last = try #require(try a.open(key: key))
        #expect(last.pending == nil && last.reopened == nil && a.text(added) == "Added offline")
    }
}
