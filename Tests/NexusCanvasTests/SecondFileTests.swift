import Foundation
import NexusFormat
import NexusSync
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-387, D876: files that share a document's id. The app notes where each document's file is; a
/// second file with a noted id gets one of its own, with copies of what it may keep; and a file whose
/// id was changed elsewhere finds what was kept for it here. Each test looks at the bytes on disk.
@MainActor
@Suite(.serialized) struct SecondFileTests {
    static let marker = "Marker 7ZK4"
    let root = FileManager.default.temporaryDirectory.appending(path: "second-\(UUID().uuidString)")
    let id = "doc-\(UUID().uuidString)"
    let prefs = Preferences.isolated()

    /// A Mac: its notes, chats and snapshots in a folder, and its Keychain.
    @MainActor
    struct Mac {
        let center: CollabCenter
        let kept: URL
        func use<T>(_ body: () throws -> T) rethrows -> T {
            try ChatStore.$testDirectory.withValue(kept.appending(path: "Chats")) {
                try SnapshotStore.$testBase.withValue(kept) { try body() }
            }
        }
    }

    /// A document's window: opened, saved and closed as `NexusDocument` does it.
    @MainActor
    final class Window {
        let mac: Mac
        var url: URL
        let harness = CanvasHarness(model: .blank())
        let prefs: Preferences
        var said: [String] = []
        var store: DocumentStore { harness.store }

        init(_ mac: Mac, _ url: URL, _ key: PackageCrypto.Key?, _ prefs: Preferences) throws {
            (self.mac, self.url, self.prefs) = (mac, url, prefs)
            harness.controller.collabCenter = mac.center
            store.onNotice = { [weak self] in self?.said.append($0) }
            let doc = try SecondFileTests.read(url, key)
            try mac.use {
                SessionFile.read(store, doc, key: key)
                SessionFile.opened(harness.controller, documentID: id, fileURL: url, center: mac.center)
            }
        }

        var id: String? {
            if case .string(let s)? = store.model.manifestExtra["documentID"] { s } else { nil }
        }
        var chats: [String] { store.model.chats.map(\.title) }
        var snapshots: [Int] { mac.use { SessionFile.snapshots(store, documentID: id ?? "").map(\.topics) } }

        func setChats(_ titles: [String]) {
            store.updateDocument { $0.chats = titles.map(SecondFileTests.chat) }
        }

        /// The contents are made and the file is written; `lands` false: the app stops before that.
        func save(lands: Bool = true) throws {
            try mac.use {
                let ticket = SessionFile.willSave(store, inPlace: true)
                let doc = SessionFile.modelForSaving(store, documentID: id ?? "", fileURL: url, prefs: prefs)
                guard lands else { return }
                try SecondFileTests.write(doc, to: url, store.fileSeal.key)
                SessionFile.wrote(store, ok: true, ticket: ticket, fileURL: url, center: mac.center)
            }
        }

        func setPassword(_ key: PackageCrypto.Key?) {
            _ = mac.use { SessionFile.passwordChanged(store, to: key, fileURL: url, center: mac.center) }
        }
    }

    static func chat(_ title: String) -> AIChat {
        var c = AIChat(id: title, title: title)
        c.messages = [AIMessage(role: "user", text: marker)]
        return c
    }

    static func files(_ url: URL) throws -> [String: Data] {
        NexusPackage.flatten(try FileWrapper(url: url, options: .immediate))
    }

    static func read(_ url: URL, _ key: PackageCrypto.Key?) throws -> DocumentModel {
        let files = try files(url)
        return try NexusPackage.read(files: try key.map { try PackageCrypto.decrypt(files, with: $0) } ?? files)
    }

    static func write(_ doc: DocumentModel, to url: URL, _ key: PackageCrypto.Key?) throws {
        var doc = doc
        doc.encrypted = key != nil
        var files = NexusPackage.files(for: doc)
        if let key { files = try PackageCrypto.encrypt(files, with: key) }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        try NexusPackage.directoryWrapper(from: files).write(to: url, options: .atomic, originalContentsURL: nil)
    }

    func mac(_ name: String = "Mac") -> Mac {
        prefs.set("privacy.keepChats", "mac")
        let share = ShareCenter(
            store: ShareStore(file: nil), log: NetworkLog(file: nil), secrets: MemorySecrets(),
            transport: RelayTransport(relay: MemoryRelay()), prefs: prefs)
        let kept = root.appending(path: name)
        let center = CollabCenter(directory: kept.appending(path: "Collab"), share: share, prefs: prefs)
        return Mac(center: center, kept: kept)
    }

    func open(_ mac: Mac, _ url: URL, _ key: PackageCrypto.Key? = nil) throws -> Window {
        try Window(mac, url, key, prefs)
    }

    func place(_ path: String) -> URL { root.appending(path: "Files").appending(path: path) }

    func snapshot(_ mac: Mac, _ id: String, topics: Int, _ key: PackageCrypto.Key? = nil) throws {
        _ = try mac.use {
            try SnapshotStore.write(
                ["marker.txt": Data(Self.marker.utf8)], documentID: id, topics: topics,
                date: Date(timeIntervalSince1970: 1_800_000_000 + Double(topics) * 60), key: key)
        }
    }

    /// The original, opened and saved here, with two chats and two snapshots.
    func original(_ mac: Mac, _ key: PackageCrypto.Key? = nil, at url: URL? = nil) throws -> URL {
        let url = url ?? place("Plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        try Self.write(m, to: url, key)
        let w = try open(mac, url, key)
        #expect(w.id == id)
        w.setChats(["One", "Two"])
        try w.save()
        for topics in [1, 2] { try snapshot(mac, id, topics: topics, key) }
        return url
    }

    /// Everything on that Mac kept for an id, by path; all of it when nil, less where the files are.
    func kept(_ mac: Mac, _ id: String? = nil) -> [String: Data] {
        var out: [String: Data] = [:]
        let items = FileManager.default.enumerator(at: mac.kept, includingPropertiesForKeys: nil)
        for case let url as URL in items?.allObjects ?? [] {
            guard url.lastPathComponent != "Places.json", id.map({ url.path.contains($0) }) ?? true,
                let data = try? Data(contentsOf: url)
            else { continue }
            out[url.path] = data
        }
        return out
    }

    /// The names of the files that say the marker in the clear, also inside a zip.
    func leaks(_ mac: Mac) -> [String] {
        kept(mac).filter { _, data in
            let inside = (try? Zip.read(data)).map { Array($0.values) } ?? []
            return ([data] + inside).contains { $0.range(of: Data(Self.marker.utf8)) != nil }
        }.keys.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
    }

    func copy(_ url: URL, to name: String) throws -> URL {
        let to = place(name)
        try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: to)
        return to
    }

    // MARK: Where files are (slice 3)

    /// Renamed, then moved, each time while closed: it's the same document, and a copy left behind at
    /// another place is still the second.
    @Test func aFileRenamedOrMovedWhileClosedIsStillTheDocument() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        var url = try original(mac)
        let before = kept(mac, id).filter { !$0.key.hasSuffix("/owner") }
        let duplicate = try copy(url, to: "Plan copy.nexus")
        try FileManager.default.createDirectory(at: place("Folder"), withIntermediateDirectories: true)
        for name in ["Renamed.nexus", "Folder/Renamed.nexus"] {
            try FileManager.default.moveItem(at: url, to: place(name))
            // The copy first: the original is found where it went.
            #expect(try open(mac, duplicate).id != id, "\(name)")
            url = place(name)
            let w = try open(mac, url)
            #expect(w.id == id && w.chats == ["One", "Two"] && w.snapshots == [2, 1], "\(name)")
            #expect(kept(mac, id).filter { !$0.key.hasSuffix("/owner") } == before, "\(name)")
        }
    }

    /// The original renamed, and a copy put where it was: the path, and a bookmark, find the copy. Its
    /// number says it isn't the one noted.
    @Test func aCopyAtTheOriginalsOldPlaceIsntTheOriginal() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let renamed = place("Renamed.nexus")
        try FileManager.default.moveItem(at: url, to: renamed)
        try FileManager.default.moveItem(at: duplicate, to: url)
        let before = kept(mac, id)
        let w = try open(mac, url)
        #expect(w.id != id && w.chats == ["One", "Two"])
        w.setChats([])
        try w.save()
        #expect(kept(mac, id) == before)
        let o = try open(mac, renamed)
        #expect(o.id == id && o.chats == ["One", "Two"])
    }

    /// The file was replaced where it is, by a synced folder, Git or an agent: it's the document still.
    @Test func aFileReplacedInItsPlaceIsStillTheDocument() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        for _ in 0..<2 {
            try Self.write(try Self.read(url, nil), to: url, nil)
            let w = try open(mac, url)
            #expect(w.id == id && w.store.newID == nil && w.chats == ["One", "Two"])
        }
    }

    /// Notes from builds before this one name a path and nothing else.
    @Test func anOwnerNoteFromBeforeIsRead() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        try FileManager.default.removeItem(at: mac.kept.appending(path: "Places.json"))
        #expect(mac.use { SideFiles.owner(id) } != nil)
        #expect(try open(mac, duplicate).id != id)
        #expect(try open(mac, url).id == id)
    }

    // MARK: The second file (slice 4)

    /// A copy made in the Finder shows what's kept for the original, and opening and closing it writes
    /// nothing. Its chats cleared and saved, the original's are as they were, and the copy has an id,
    /// chats and snapshots of its own (OPN-387, comment 12003).
    @Test(arguments: [false, true]) func aCopysSaveLeavesTheOriginalsChatsAndSnapshots(_ password: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = password ? CollabMac.key() : nil
        let url = try original(mac, key)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let (all, file) = (kept(mac), try Self.files(duplicate))
        let places = try Data(contentsOf: mac.kept.appending(path: "Places.json"))
        for _ in 0..<2 {
            let w = try open(mac, duplicate, key)
            #expect(w.id != id && w.chats == ["One", "Two"] && w.snapshots == [2, 1])
            #expect(!SessionFile.maySnapshot(w.store), "not under an id no file has")
            #expect(try kept(mac) == all && Self.files(duplicate) == file, "opening writes nothing")
            #expect(try Data(contentsOf: mac.kept.appending(path: "Places.json")) == places)
        }
        let w = try open(mac, duplicate, key)
        let own = try #require(w.id)
        w.setChats([])
        try w.save()
        #expect(SessionFile.maySnapshot(w.store))
        #expect(kept(mac).filter { all[$0.key] != nil } == all)
        #expect(try Self.read(duplicate, key).manifestExtra["documentID"] == .string(own))
        #expect(w.snapshots == [2, 1])
        let again = try open(mac, duplicate, key)
        #expect(again.id == own && again.store.newID == nil && again.chats.isEmpty)
        let o = try open(mac, url, key)
        #expect(o.id == id && o.chats == ["One", "Two"] && o.snapshots == [2, 1])
        if password { #expect(leaks(mac).isEmpty) }
    }

    /// The app stops after the copies are made and before the file is written: the original's are all
    /// there, and the next opening starts again.
    @Test func aStopBeforeTheSaveLandsLeavesNoGap() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let before = kept(mac, id)
        let w = try open(mac, duplicate)
        try w.save(lands: false)
        #expect(!kept(mac, w.id).isEmpty, "copies first")
        #expect(try Self.read(duplicate, nil).manifestExtra["documentID"] == .string(id))
        #expect(kept(mac, id) == before)
        let again = try open(mac, duplicate)
        #expect(again.id != id && again.chats == ["One", "Two"] && again.snapshots == [2, 1])
    }

    /// A copy opened before its original on a new Mac keeps the id. The original then gets one of its
    /// own, and both have every chat.
    @Test func aCopyOpenedFirstOnANewMacCostsNothing() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try original(mac("Old"))
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let new = mac("New")
        let c = try open(new, duplicate)
        #expect(c.id == id && c.chats.isEmpty)
        c.setChats(["Here"])
        try c.save()
        let o = try open(new, url)
        #expect(o.id != id && o.chats == ["Here"])
        o.setChats(["Here", "And there"])
        try o.save()
        #expect(try open(new, duplicate).chats == ["Here"])
        #expect(try open(new, url).chats == ["Here", "And there"])
    }

    /// Two encrypted copies with one password: each writes into a folder of its own.
    @Test func twoEncryptedCopiesHaveFoldersOfTheirOwn() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = CollabMac.key()
        let url = try original(mac, key)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let c = try open(mac, duplicate, key)
        try c.save()
        let own = try #require(c.id)
        try snapshot(mac, own, topics: 9, key)
        #expect(try open(mac, url, key).snapshots == [2, 1])
        #expect(try open(mac, duplicate, key).snapshots == [9, 2, 1])
        #expect(leaks(mac).isEmpty)
    }

    /// A copy with another password can't open what's kept for the original. It takes none of it, tries
    /// no remembered password, and leaves it as it is.
    @Test func aCopyTakesOnlyWhatItsOwnKeyOpens() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let (key, other) = (CollabMac.key(), CollabMac.key("Battery staple"))
        let url = try original(mac, key)
        let duplicate = place("Plan copy.nexus")
        try Self.write(try Self.read(url, key), to: duplicate, other)
        let before = kept(mac, id)
        let secrets = LookupSecrets()
        secrets.setSecret(Data("Correct horse".utf8), key.info.keychainAccount)
        try RememberedPasswords.$current.withValue(.init(secrets: secrets)) {
            let c = try open(mac, duplicate, other)
            #expect(c.id != id && c.chats.isEmpty && c.snapshots.isEmpty)
            try c.save()
            #expect(kept(mac, c.id).isEmpty)
        }
        #expect(secrets.asked.isEmpty)
        #expect(kept(mac, id) == before)
    }

    /// A plain copy given a password: its own are sealed, the plain original's are as they were (OPN-387).
    @Test func aCopysPasswordLeavesThePlainOriginalsFiles() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let before = kept(mac, id)
        let key = CollabMac.key()
        let c = try open(mac, duplicate)
        c.setPassword(key)
        try c.save()
        let own = try #require(c.id)
        #expect(own != id && kept(mac, id) == before)
        #expect(kept(mac, own).values.allSatisfy { $0.range(of: Data(Self.marker.utf8)) == nil })
        #expect(kept(mac, own).keys.allSatisfy { !$0.hasSuffix(".json") && !$0.hasSuffix(".nexuszip") })
        let again = try open(mac, duplicate, key)
        #expect(again.chats == ["One", "Two"] && again.snapshots == [2, 1])
        #expect(try open(mac, url).chats == ["One", "Two"])
    }

    /// An encrypted copy loses its password: the chats its window shows are the copy's, plain, under its
    /// own id. The original's, and every snapshot, stay sealed (D863; OPN-387, comment 12003).
    @Test func aCopyWithoutItsPasswordKeepsItsOwnChatsOnly() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = CollabMac.key()
        let url = try original(mac, key)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let before = kept(mac, id)
        let c = try open(mac, duplicate, key)
        c.setPassword(nil)
        try c.save()
        #expect(kept(mac, id) == before)
        #expect(leaks(mac) == ["\(try #require(c.id)).json"])
    }

    /// A plain copy of a document that has a password now is renamed and gets later chats: they stay its
    /// own, and the original's are as they were (OPN-387, comments 12003 and 12010).
    @Test func aRenamedCopysLaterChatsDontBecomeTheOriginals() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let key = CollabMac.key()
        let o = try open(mac, url)
        o.setPassword(key)
        try o.save()
        let c = try open(mac, duplicate)
        try c.save()
        let renamed = place("Another name.nexus")
        try FileManager.default.moveItem(at: duplicate, to: renamed)
        let later = try open(mac, renamed)
        later.setChats(["Later"])
        try later.save()
        let before = kept(mac, later.id)
        #expect(try open(mac, url, key).chats == ["One", "Two"])
        #expect(kept(mac, later.id) == before)
        #expect(try open(mac, renamed).chats == ["Later"])
    }

    /// The copy's password is changed, and nothing is kept beside either: the original has the old one
    /// still, so it stays remembered (OPN-387, comment 12010).
    @Test func theOriginalsPasswordStaysRememberedWhenACopysIsChanged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let key = CollabMac.key()
        let url = place("Plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        try Self.write(m, to: url, key)
        let o = try open(mac, url, key)
        try o.save()
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let secrets = MemorySecrets()
        secrets.setSecret(Data("Correct horse".utf8), key.info.keychainAccount)
        try RememberedPasswords.$current.withValue(.init(secrets: secrets)) {
            let c = try open(mac, duplicate, key)
            c.setPassword(CollabMac.key("Battery staple"))
            try c.save()
            #expect(secrets.secret(key.info.keychainAccount) != nil)
            // The original's own change is the last of it.
            let o = try open(mac, url, key)
            o.setPassword(CollabMac.key("Third time lucky"))
            try o.save()
            #expect(secrets.secret(key.info.keychainAccount) == nil)
        }
    }

    /// A chat is added to an encrypted copy and its password changed, all before its first save: the new
    /// chat is among those the next opening shows.
    @Test(arguments: [false, true]) func aFirstSaveWithANewPasswordKeepsTheNewestChats(_ password: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = password ? CollabMac.key() : nil
        let url = try original(mac, key)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let before = kept(mac, id)
        let c = try open(mac, duplicate, key)
        c.setChats(["One", "Two", "Newest"])
        let new = CollabMac.key("Battery staple")
        c.setPassword(new)
        try c.save()
        let again = try open(mac, duplicate, new)
        #expect(again.chats == ["One", "Two", "Newest"] && again.snapshots == [2, 1])
        let tag = new.info.tag
        #expect(
            kept(mac, c.id).keys.filter { !$0.hasSuffix("/owner") }.allSatisfy { $0.contains(".\(tag).") },
            "all with the key the file has")
        #expect(kept(mac, id) == before)
    }

    /// The copies fail while the copy's password is changed: the file has the new password and the old
    /// id, and the next save takes everything along.
    @Test func copiesThatFailDuringAPasswordChangeAreTakenLater() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = CollabMac.key()
        let url = try original(mac, key)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let chats = mac.kept.appending(path: "Chats")
        let c = try open(mac, duplicate, key)
        let new = CollabMac.key("Battery staple")
        c.setPassword(new)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: chats.path)
        try c.save()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chats.path)
        #expect(try Self.read(duplicate, new).manifestExtra["documentID"] == .string(id))
        #expect(kept(mac, c.id).isEmpty)
        try c.save()
        #expect(try Self.read(duplicate, new).manifestExtra["documentID"] == .string(try #require(c.id)))
        let again = try open(mac, duplicate, new)
        #expect(again.id == c.id && again.chats == ["One", "Two"] && again.snapshots == [2, 1])
        #expect(leaks(mac).isEmpty)
    }

    /// The copies can't be written (a full disk): the file is saved with the id it had, nothing is kept
    /// under either, and the person is told. The next save tries again.
    @Test func whenTheCopiesCantBeWrittenTheFileKeepsItsId() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let chats = mac.kept.appending(path: "Chats")
        let before = kept(mac)
        let c = try open(mac, duplicate)
        c.setChats(["Mine"])
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: chats.path)
        try c.save()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chats.path)
        #expect(try Self.read(duplicate, nil).manifestExtra["documentID"] == .string(id))
        #expect(kept(mac) == before)
        #expect(c.said.contains { $0.hasPrefix("Couldn’t copy this document’s AI chats") })
        try c.save()
        #expect(try Self.read(duplicate, nil).manifestExtra["documentID"] == .string(try #require(c.id)))
        #expect(try open(mac, duplicate).chats == ["Mine"])
        #expect(try open(mac, url).chats == ["One", "Two"])
    }

    /// In a sync library the file where the library knows the document to be keeps its id, whichever
    /// was opened first.
    @Test func theFileTheLibraryKnowsKeepsItsId() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        // The library synced the one called a copy.
        let sync = root.appending(path: "Sync")
        try FileManager.default.createDirectory(at: sync.appending(path: "lib-1"), withIntermediateDirectories: true)
        let head = HeadRecord(
            revision: "r1", parents: [], device: "Mac", date: Date(), path: "Plan copy.nexus", files: [:])
        let state = ["docs": [id: ["head": head]]]
        try ShareStore.encoder.encode(state).write(to: sync.appending(path: "lib-1/state.json"))
        let library = SyncLibrary(
            id: "lib-1", name: "Plans", folder: place("").path(percentEncoded: false), bucket: SyncLibrary.newBucket())
        try ShareStore.encoder.encode([library]).write(to: sync.appending(path: "libraries.json"))
        let syncing = SyncCenter(
            directory: sync, secrets: MemorySecrets(), transport: RelayTransport(relay: MemoryRelay()), prefs: prefs,
            networkLog: NetworkLog(file: nil))
        mac.center.libraryPlace = { syncing.place(of: $0, near: $1) }
        #expect(try open(mac, duplicate).id == id)
        #expect(try open(mac, url).id != id)
        #expect(try open(mac, duplicate).id == id)
    }

    /// The iPad's "already open" test: until a second file is saved, its file says the old id, and it's
    /// found by that when it's renamed (D784).
    @Test func aSecondFileIsKnownByItsOldIdUntilItsSaved() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let c = try open(mac, duplicate)
        let renamed = place("Renamed.nexus")
        try FileManager.default.moveItem(at: duplicate, to: renamed)
        func same() -> FileIdentity.Answer {
            FileIdentity.compare(duplicate, renamed, marks: SessionFile.marks(c.store, encryption: nil))
        }
        #expect(same() == .same)
        c.url = renamed
        try c.save()
        #expect(same() == .same)
        #expect(!SessionFile.marks(c.store, encryption: nil).contains("id:" + id), "saved with its own")
    }

    /// A session's second file, opened and saved, leaves the session to the original wherever it went.
    @Test func aRenamedOriginalKeepsItsSessionFromACopyInItsPlace() async throws {
        let relay = MemoryRelay()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = CollabMac("Ana", relay: relay)
        let url = place("Plan.nexus")
        a.fileURL = url
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        try CollabMac.write(m, to: url)
        try a.openFile()
        let s = try await a.start()
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.closeFile()
        let renamed = place("Renamed.nexus")
        try FileManager.default.moveItem(at: url, to: renamed)
        try FileManager.default.copyItem(at: renamed, to: url)
        #expect(try a.openFile() == nil)
        let own = try #require(a.currentID)
        #expect(own != a.documentID)
        _ = SessionFile.modelForSaving(a.store, documentID: own, fileURL: url, prefs: a.prefs)
        try a.closeFile()
        a.fileURL = renamed
        let again = try #require(try a.openFile())
        #expect(a.store.collab === again && again.reopened == nil)
        try a.closeFile()
    }

    // MARK: The place rule (slice 5)

    /// Another device gave the file an id of its own: what's kept here follows it, copied just before
    /// the first save, and what's under the old id stays.
    @Test(arguments: [false, true]) func whatsKeptFollowsAnIdChangedElsewhere(_ password: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = password ? CollabMac.key() : nil
        let url = try original(mac, key)
        var m = try Self.read(url, key)
        m.manifestExtra["documentID"] = .string("\(id)-new")
        try Self.write(m, to: url, key)
        let before = kept(mac)
        for _ in 0..<2 {
            let w = try open(mac, url, key)
            #expect(w.id == "\(id)-new" && w.chats == ["One", "Two"] && w.snapshots == [2, 1])
            #expect(w.store.passwordGone == nil)
            #expect(kept(mac) == before, "opening writes nothing")
        }
        let w = try open(mac, url, key)
        w.setChats(["Three"])
        try w.save()
        #expect(kept(mac).filter { before[$0.key] != nil } == before)
        let again = try open(mac, url, key)
        #expect(again.id == "\(id)-new" && again.chats == ["Three"] && again.snapshots == [2, 1])
        #expect(again.store.newID == nil)
        if password { #expect(leaks(mac).isEmpty) }
    }

    /// Another device gave the file an id of its own and another password. What was kept here is sealed with
    /// the earlier one: it stays, and that's said, once (D790).
    @Test func whatAnEarlierPasswordSealedIsSaidAfterTheIdChanged() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let (key, new) = (CollabMac.key(), CollabMac.key("Battery staple"))
        let url = try original(mac, key)
        var m = try Self.read(url, key)
        m.manifestExtra["documentID"] = .string("\(id)-new")
        try Self.write(m, to: url, new)
        let before = kept(mac, "\(id).").merging(kept(mac, "\(id)/")) { a, _ in a }
        #expect(!before.isEmpty)
        let w = try open(mac, url, new)
        #expect(w.chats.isEmpty && w.snapshots.isEmpty)
        try w.save()
        #expect(w.said.contains { $0.contains(SessionFile.keptNotShown) })
        let again = try open(mac, url, new)
        #expect(again.said.isEmpty, "once for these files")
        #expect(kept(mac).filter { before[$0.key] != nil } == before)
    }

    /// The file had another id here for a while, and says the old one again (an earlier version of it):
    /// what was kept meanwhile is shown.
    @Test func whatWasKeptSinceIsShownWhenTheOldIdComesBack() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let earlier = try Self.read(url, nil)
        var m = earlier
        m.manifestExtra["documentID"] = .string("\(id)-new")
        try Self.write(m, to: url, nil)
        let w = try open(mac, url)
        w.setChats(["One", "Two", "Three"])
        try w.save()
        try snapshot(mac, "\(id)-new", topics: 7)
        try Self.write(earlier, to: url, nil)
        let again = try open(mac, url)
        #expect(again.chats == ["One", "Two", "Three"] && again.snapshots == [7, 2, 1])
        again.setChats(["One", "Two", "Three", "Four"])
        try again.save()
        #expect(try open(mac, url).chats == ["One", "Two", "Three", "Four"])
    }

    /// An earlier version of a copy is restored, from before it had its own id: it's that copy again.
    @Test func anEarlierVersionOfACopyIsStillThatCopy() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let earlier = try Self.read(duplicate, nil)
        let c = try open(mac, duplicate)
        c.setChats(["Mine"])
        try c.save()
        let own = try #require(c.id)
        try Self.write(earlier, to: duplicate, nil)
        let again = try open(mac, duplicate)
        #expect(again.id == own && again.chats == ["Mine"])
        #expect(try open(mac, url).chats == ["One", "Two"])
    }

    /// The same in the open window, whose own save put the earlier one in the file's versions: it stays the
    /// document it is, whichever id the version says.
    @Test func aWindowThatReadsItsFileAgainStaysItsDocument() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let earlier = try Self.read(duplicate, nil)
        let (o, c) = (try open(mac, url), try open(mac, duplicate))
        try c.save()
        let own = try #require(c.id)
        // The file it had is kept elsewhere, and another version takes its place.
        for (w, id) in [(o, self.id), (c, own)] {
            try FileManager.default.moveItem(at: w.url, to: place("Versions \(id).nexus"))
            try Self.write(earlier, to: w.url, nil)
            mac.use { SessionFile.read(w.store, earlier, fileURL: w.url) }
            #expect(w.id == id && w.store.newID == nil && w.chats == ["One", "Two"])
            #expect(try open(mac, w.url).id == id, "noted again")
        }
    }

    /// Another document put where this one was, which was only moved away: it takes nothing.
    @Test func anotherDocumentInTheOldPlaceTakesNothing() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let moved = place("Moved.nexus")
        try FileManager.default.moveItem(at: url, to: moved)
        var other = launchPlanDocument()
        other.manifestExtra["documentID"] = .string("\(id)-other")
        try Self.write(other, to: url, nil)
        let w = try open(mac, url)
        #expect(w.id == "\(id)-other" && w.chats.isEmpty && w.snapshots.isEmpty)
        #expect(try open(mac, moved).chats == ["One", "Two"])
    }
}

/// The place rule and live sessions, and the last confirming pass's two cases (OPN-385).
extension CollabFileTests {
    /// The file in a session was given another id elsewhere. The session isn't moved: it's asked about,
    /// at each opening until it's answered, and nothing is written for it until then.
    @Test func aSessionIsntMovedToAnotherId() async throws {
        let (a, b) = try await session()
        let id = try #require(a.currentID)
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        try a.closeFile()
        let before = try keptOf(a, id)
        func changeID(_ new: String) throws {
            var m = try a.readFile()
            m.manifestExtra["documentID"] = .string(new)
            try CollabMac.write(m, to: try #require(a.fileURL))
        }
        let other = "\(id)-new"
        try changeID(other)
        for _ in 0..<2 {
            #expect(try a.openFile() == nil)
            let asked = try #require(a.store.passwordGone)
            #expect(asked.documentID == id && asked.otherID == other && !asked.lostPassword)
            #expect(asked.title == "This document was in a live session here")
            #expect(isInDoubt(a), "unlocked while the question waits, or written down")
            SessionFile.answer(.later, a.controller)
            #expect(isInDoubt(a), "Decide Later says nothing of the session's lock")
            // Saved in between: still asked.
            _ = SessionFile.modelForSaving(a.store, documentID: other, fileURL: a.fileURL, prefs: a.prefs)
            try a.closeFile()
            #expect(a.currentID == other)
            #expect(try keptOf(a, id) == before)
            a.relaunch()
        }
        // Kept separate: not asked again.
        #expect(try a.openFile() == nil)
        #expect(isInDoubt(a))
        SessionFile.answer(.separate, a.controller)
        #expect(isLocked(a) && a.store.model.aiLockReason == "sessionUnknown", "locked, and says why (D888)")
        _ = SessionFile.modelForSaving(a.store, documentID: other, fileURL: a.fileURL, prefs: a.prefs)
        try a.closeFile()
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone == nil && a.currentID == other)
        #expect(try keptOf(a, id) == before)
        try a.closeFile()
        // The session's file is still welcome in it.
        try changeID(id)
        #expect(try a.openFile() != nil)
        #expect(b.session != nil)
        try a.closeFile()
    }

    /// The session's own file is kept as a backup, and a version of it from elsewhere put in its place. The
    /// app can't tell that from a copy put where a renamed original was, so it asks, and until the answer
    /// nothing is written for the session.
    @Test(arguments: PasswordGone.Answer.allCases)
    func aSessionsFileReplacedWhileTheOldOneIsKeptIsAskedAbout(_ answer: PasswordGone.Answer) async throws {
        let (a, b) = try await session()
        let id = try #require(a.currentID)
        let pricing = try topic(a, "Pricing")
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        try a.closeFile()
        let before = try keptOf(a, id)
        let url = try #require(a.fileURL)
        let edited = editedFile(try a.readFile(), pricing, "Pricing (iPad)")
        try FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appending(path: "Plan old.nexus"))
        try CollabMac.write(edited, to: url)
        for _ in 0..<2 {
            #expect(try a.openFile() == nil)
            let asked = try #require(a.store.passwordGone)
            #expect(asked.documentID == id && asked.otherID == a.currentID && !asked.lostPassword)
            #expect(a.controller.toast == nil, "the question says it")
            #expect(isInDoubt(a), "unlocked while the question waits, or written down")
            #expect(try keptOf(a, id) == before)
            guard answer == .later else { break }
            // Put off, saved meanwhile, and asked again.
            SessionFile.answer(.later, a.controller)
            #expect(isInDoubt(a), "Decide Later says nothing of the session's lock")
            let own = try #require(a.currentID)
            _ = SessionFile.modelForSaving(a.store, documentID: own, fileURL: url, prefs: a.prefs)
            try a.closeFile()
            #expect(try keptOf(a, id) == before)
            a.relaunch()
        }
        switch answer {
        case .later: break
        case .separate:
            SessionFile.answer(.separate, a.controller)
            #expect(isLocked(a) && a.store.model.aiLockReason == "sessionUnknown", "locked, and says why (D888)")
            let own = try #require(a.currentID)
            _ = SessionFile.modelForSaving(a.store, documentID: own, fileURL: url, prefs: a.prefs)
            try a.closeFile()
            #expect(try a.openFile() == nil)
            #expect(isLocked(a), "in its file too")
            #expect(own != id && a.currentID == own && a.store.passwordGone == nil)
            #expect(try keptOf(a, id) == before)
        case .rejoin:
            let s = try #require(SessionFile.answer(.rejoin, a.controller))
            #expect(a.currentID == id && a.store.collab === s)
            #expect(a.store.ai.lock.read() == true, "unlocked before it had caught up")
            await whenChanged(b.store) { b.text(pricing) == "Pricing (iPad)" }
            #expect(!b.store.model.aiLocalOnly, "the doubt locked everyone (D884)")
            try a.closeFile()
            #expect(try a.readFile().manifestExtra["documentID"] == .string(id))
            #expect(try a.openFile() != nil && a.store.passwordGone == nil)
            try a.closeFile()
        }
    }

    enum OldFile: CaseIterable { case inTheTrash, deleted }

    /// The same with the old file in the Trash, or deleted: there's no second live copy, so nothing is asked
    /// (D889). The file in its place is the session's, and what was edited elsewhere is merged in (OPN-63).
    @Test(arguments: OldFile.allCases)
    func aSessionsFileReplacedWithTheOldOneInTheTrashIsStillIt(_ old: OldFile) async throws {
        let (a, b) = try await session()
        let id = try #require(a.currentID)
        let pricing = try topic(a, "Pricing")
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        try a.closeFile()
        let url = try #require(a.fileURL)
        let edited = editedFile(try a.readFile(), pricing, "Pricing (iPad)")
        switch old {
        case .inTheTrash:
            let trash = root.appending(path: ".Trash")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
        case .deleted: try FileManager.default.removeItem(at: url)
        }
        try CollabMac.write(edited, to: url)
        let s = try #require(try a.openFile())
        #expect(a.currentID == id && a.store.collab === s && a.store.passwordGone == nil)
        await whenChanged(b.store) { b.text(pricing) == "Pricing (iPad)" }
        try a.closeFile()
    }

    /// The file had an id of its own for a while, and is the session's again: what was kept meanwhile comes
    /// back with it, beside what the session's document had.
    @Test func theSessionsFileComingBackBringsWhatWasKeptSince() async throws {
        let (a, _) = try await session()
        let id = try #require(a.currentID)
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        try a.closeFile()
        a.prefs.set("privacy.keepChats", "mac")
        let side = folder("Side")
        func here<T>(_ body: () throws -> T) rethrows -> T {
            try ChatStore.$testDirectory.withValue(side.appending(path: "Chats")) { try body() }
        }
        /// The file says that id. As the app writes it with chats kept on this Mac, it holds none.
        func changeID(_ new: String) throws {
            var m = try a.readFile()
            m.manifestExtra["documentID"] = .string(new)
            #expect(m.chats.isEmpty)
            try CollabMac.write(m, to: try #require(a.fileURL))
        }
        let (first, second) = (SecondFileTests.chat("First"), SecondFileTests.chat("Second"))
        here { ChatStore.save([first], documentID: id, seal: .plain) }
        try changeID("\(id)-new")
        try here {
            #expect(try a.openFile() == nil)
            SessionFile.answer(.separate, a.controller)
            #expect(a.store.model.chats == [first])
            a.store.updateDocument { $0.chats = [second] }
            let written = SessionFile.modelForSaving(
                a.store, documentID: "\(id)-new", fileURL: a.fileURL, prefs: a.prefs)
            try a.closeFile()
            // `closeFile` writes the window's model, chats and all; the app writes this one.
            try CollabMac.write(written, to: try #require(a.fileURL))
        }
        try changeID(id)
        try here {
            #expect(try a.openFile() != nil && a.currentID == id)
            #expect(Set(a.store.model.chats.map(\.title)) == ["First", "Second"])
            try a.closeFile()
        }
    }

    /// Rejoin takes the file back into the session, with the id it had here.
    @Test func rejoiningTakesTheFileBackIntoItsSession() async throws {
        let (a, b) = try await session()
        let id = try #require(a.currentID)
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        try a.closeFile()
        var m = try a.readFile()
        m.manifestExtra["documentID"] = .string("\(id)-new")
        try CollabMac.write(m, to: try #require(a.fileURL))
        #expect(try a.openFile() == nil)
        var toSave = 0
        a.store.onNeedsSave = { toSave += 1 }
        let s = try #require(SessionFile.answer(.rejoin, a.controller))
        #expect(a.currentID == id && a.store.collab === s && toSave == 1)
        a.rename(try topic(a, "Pricing"), "Pricing (back)")
        await whenReplica(try #require(b.session)) {
            b.store.model.canvases["c1"]?.nodes.values.contains { $0.text == "Pricing (back)" } == true
        }
        try a.closeFile()
        #expect(try a.openFile() != nil && a.store.passwordGone == nil)
        try a.closeFile()
    }

    /// The attacker's plain file has another id, in the encrypted one's place: the place leads to its
    /// session, so the question about the password is asked, and nothing sealed is shown or written
    /// (D877).
    @Test func aPlainFileWithAnotherIdIsAskedAboutToo() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        try plant(a, "\(id)-other")
        #expect(try a.openFile() == nil)
        let asked = try #require(a.store.passwordGone)
        #expect(asked.documentID == id && asked.otherID == "\(id)-other" && asked.lostPassword)
        #expect(a.store.collab == nil && a.store.model.chats.isEmpty)
        try a.closeFile()
        #expect(try keptOf(a, id) == before)
        #expect(try plainCopies(a).isEmpty)
    }

    /// The question is unanswered. A first password is saved, and the save with a second one never
    /// lands: the file has the first, and is asked about (OPN-385).
    @Test func everyPasswordSetMeanwhileIsRemembered() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        try plant(a, id)
        #expect(try a.openFile() == nil)
        let first = CollabMac.key("Battery staple")
        SessionFile.passwordChanged(a.store, to: first, fileURL: a.fileURL, center: a.center)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: first)
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
        SessionFile.passwordChanged(a.store, to: CollabMac.key("Never saved"), fileURL: a.fileURL, center: a.center)
        SessionFile.closed(documentID: id, center: a.center)
        a.relaunch()
        #expect(try a.open(key: first) == nil)
        #expect(a.store.passwordGone?.hasNewPassword == true)
        #expect(try keptOf(a, id).files == before.files)
    }

    /// The Keychain has no versions, and only the sealed files say there was a password. After Rejoin the
    /// app quits before the session's state has arrived: a planted plain replica isn't there to be
    /// believed at the next opening (OPN-385).
    @Test func rejoiningSetsEveryPlantedFileAside() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        a.forgetFileVersions(id)
        try plant(a, id)
        let planted = Data("{\"planted\":true}".utf8)
        for ext in CollabCenter.contentFiles { try planted.write(to: a.center.file(id, ext)) }
        relay.offline = true
        #expect(try a.openFile() == nil)
        let s = try #require(SessionFile.answer(.rejoin, a.controller))
        #expect(s.pending != nil)
        a.crash()
        for ext in CollabCenter.contentFiles {
            let there = FileManager.default.fileExists(atPath: a.center.file(id, ext).path(percentEncoded: false))
            #expect(!there, "\(ext)")
            #expect(setAside(a, id, ext) == planted, "\(ext)")
        }
        a.relaunch()
        #expect(try #require(try a.openFile()).pending != nil)
        relay.offline = false
    }
}
