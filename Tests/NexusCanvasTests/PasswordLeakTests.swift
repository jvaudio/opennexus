import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-356, OPN-357 and OPN-358 (D730): what the app keeps about a document with a password,
/// outside its file and its live session. Each test searches the bytes of every file written
/// for a marker, whatever the file is called.
@MainActor
@Suite struct PasswordLeakTests {
    static let marker = "Marker 9XQ2"
    let root = FileManager.default.temporaryDirectory.appending(path: "leaks-\(UUID().uuidString)")
    let id = "doc-leaks"
    let prefs = Preferences.isolated()
    let package = URL(fileURLWithPath: "/tmp/Plan.nexus")

    var chat: AIChat {
        var c = AIChat(id: "kept", title: "Kept on this device")
        c.messages = [AIMessage(role: "user", text: Self.marker)]
        return c
    }

    /// The document as its file holds it with Keep AI chats on "This Mac": no chats.
    func document() -> DocumentModel {
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        return m
    }

    /// An open window's store, with the chat in it.
    func window(_ key: PackageCrypto.Key?) -> DocumentStore {
        prefs.set("privacy.keepChats", "mac")
        var m = document()
        m.chats = [chat]
        let store = DocumentStore(model: m)
        store.fileSeal = key.map(FileSeal.key) ?? .plain
        return store
    }

    /// Runs with the app's chats and snapshots in the test's folder.
    func inFolder(_ body: () throws -> Void) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try ChatStore.$testDirectory.withValue(root.appending(path: "Chats")) {
            try SnapshotStore.$testBase.withValue(root) { try body() }
        }
    }

    /// Every file written that holds the marker's bytes.
    func leaks() -> [String] {
        let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        return (items?.allObjects as? [URL] ?? []).filter {
            (try? Data(contentsOf: $0))?.range(of: Data(Self.marker.utf8)) != nil
        }
        .map(\.lastPathComponent).sorted()
    }

    /// A save as the apps make one; the document's own file is written elsewhere.
    func save(_ store: DocumentStore, to url: URL? = nil) {
        let url = url ?? package
        let ticket = SessionFile.willSave(store, inPlace: true)
        _ = SessionFile.modelForSaving(store, documentID: id, fileURL: url, prefs: prefs)
        SessionFile.wrote(store, ok: true, ticket: ticket, fileURL: url)
    }

    /// The chats a window opening the document gets.
    func reopened(_ key: PackageCrypto.Key?) -> [AIChat] {
        let store = DocumentStore(model: .blank())
        SessionFile.read(store, document(), key: key)
        return store.model.chats
    }

    // MARK: Chats kept on this device (OPN-356)

    @Test func chatsKeptOnThisDeviceAreSealedWithTheDocumentsKey() throws {
        try inFolder {
            let key = CollabMac.key()
            save(window(key))
            #expect(FileManager.default.fileExists(atPath: ChatStore.url(id).path(percentEncoded: false)))
            #expect(leaks().isEmpty)
            #expect(reopened(key) == [chat], "they come back with the document")
        }
    }

    /// Kept before there was a password, or by an earlier version: sealed when the password is
    /// set, and when a document that has one is opened.
    @Test func chatsKeptInTheClearAreSealed() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(nil)
            save(store)
            #expect(leaks() == ["\(id).json"], "in the clear until there's a password")
            // Not kept on this device any more, so no save writes them again.
            prefs.set("privacy.keepChats", "document")
            SessionFile.passwordChanged(store, to: key, fileURL: package)
            #expect(leaks().isEmpty, "a password was set")
        }
        try inFolder {
            let key = CollabMac.key()
            save(window(nil))
            #expect(reopened(key) == [chat])
            #expect(leaks().isEmpty, "opened with its password")
        }
    }

    /// Changed, they follow. Removed, they stay sealed until the file is written without it.
    @Test func keptChatsFollowThePassword() throws {
        try inFolder {
            let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
            let store = window(first)
            save(store)
            SessionFile.passwordChanged(store, to: second, fileURL: package)
            #expect(reopened(second) == [chat])
            #expect(reopened(first).isEmpty, "the old password doesn't open them")
            SessionFile.passwordChanged(store, to: nil, fileURL: package)
            #expect(leaks().isEmpty, "the file is still the encrypted one")
            save(store)
            #expect(reopened(nil) == [chat])
        }
    }

    /// While it's locked nothing is written, and an empty window's chats don't replace them.
    @Test func keptChatsAreLeftAloneWhileLocked() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(key)
            save(store)
            let kept = try Data(contentsOf: ChatStore.url(id))
            SessionFile.locked(store, placeholder: .blank())
            save(store)
            #expect(try Data(contentsOf: ChatStore.url(id)) == kept)
            SessionFile.unlocked(store, document(), key: key)
            #expect(store.model.chats == [chat])
        }
    }

    /// Sealed with a password changed on another device: set aside, not written over.
    @Test func keptChatsThatCantBeOpenedAreSetAside() throws {
        try inFolder {
            save(window(CollabMac.key()))
            let kept = try Data(contentsOf: ChatStore.url(id))
            let new = CollabMac.key("Battery staple")
            #expect(reopened(new).isEmpty)
            save(window(new))
            #expect(reopened(new) == [chat])
            #expect(try Data(contentsOf: ChatStore.url(id).appendingPathExtension("unopened")) == kept)
        }
    }

    /// A single-file document opens without a password, so its chats have to as well (D760).
    /// Saved as a package they're sealed with it, and the other way round.
    @Test func keptChatsFollowTheKindOfFile() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(key)
            save(store, to: single)
            #expect(reopened(nil) == [chat])
            let ticket = SessionFile.willSave(store, inPlace: true)
            SessionFile.wrote(store, ok: true, ticket: ticket, fileURL: package)
            #expect(leaks().isEmpty)
            #expect(reopened(key) == [chat])
            SessionFile.wrote(store, ok: true, ticket: ticket, fileURL: single)
            #expect(reopened(nil) == [chat])
        }
    }

    // MARK: Recovery snapshots (OPN-357, D786)

    static let snapshot = ["marker.txt": Data(marker.utf8)]

    /// Two snapshots, five minutes apart, sealed with `key`.
    func writeSnapshots(_ key: PackageCrypto.Key?) throws {
        for (topics, minutes) in [(1, 0.0), (2, 5.0)] {
            try SnapshotStore.write(
                Self.snapshot, documentID: id, topics: topics,
                date: Date(timeIntervalSince1970: 1_800_000_000 + minutes * 60), key: key)
        }
    }

    /// Both are there, by date, and `key` opens them (nil: they're plain).
    func expectSnapshots(_ key: PackageCrypto.Key?, _ comment: Comment) throws {
        let list = SnapshotStore.list(documentID: id)
        #expect(list.map(\.topics) == [2, 1], comment)
        #expect(list.allSatisfy { $0.encrypted == (key != nil) }, comment)
        for s in list { #expect((try? SnapshotStore.read(s, key: key)) == Self.snapshot, comment) }
    }

    @Test func snapshotsFromBeforeThePasswordAreSealed() throws {
        try inFolder {
            let key = CollabMac.key()
            try writeSnapshots(nil)
            #expect(leaks().count == 2, "the search finds text in a snapshot")
            SessionFile.passwordChanged(window(nil), to: key, fileURL: package)
            #expect(leaks().isEmpty)
            try expectSnapshots(key, "a password was set")
        }
        try inFolder {
            let key = CollabMac.key()
            try writeSnapshots(nil)
            _ = reopened(key)
            #expect(leaks().isEmpty)
            try expectSnapshots(key, "the password was set in an earlier version")
        }
    }

    @Test func snapshotsFollowThePassword() throws {
        try inFolder {
            let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
            let store = window(first)
            try writeSnapshots(first)
            SessionFile.passwordChanged(store, to: second, fileURL: package)
            try expectSnapshots(second, "changed")
            SessionFile.passwordChanged(store, to: nil, fileURL: package)
            try expectSnapshots(second, "removed, and the file is still the encrypted one")
            save(store)
            try expectSnapshots(nil, "removed, and the file written without it")
        }
    }

    /// The disk is full: nothing is lost, the person hears which, and the next opening seals them.
    @Test func snapshotsThatCantBeWrittenAreKept() throws {
        try inFolder {
            let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
            let full: (Data, URL) throws -> Void = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
            try writeSnapshots(nil)
            var left = SnapshotStore.convert(documentID: id, to: first, from: nil, write: full)
            #expect(left.unwritten.map(\.topics) == [2, 1] && left.setAside.isEmpty)
            try expectSnapshots(nil, "as they were")
            let store = window(first)
            SessionFile.sayUnconverted(store, left)
            var said: [String] = []
            store.onNotice = { said.append($0) }
            #expect(said.count == 1)
            #expect(said.first?.hasPrefix("Couldn’t convert these recovery snapshots, kept as they were: ") == true)
            #expect(SnapshotStore.sealPlain(documentID: id, key: first) == .init())
            try expectSnapshots(first, "the next opening")
            // Sealed with a key that's about to go: out of the list, and still on the disk.
            left = SnapshotStore.convert(documentID: id, to: second, from: first, write: full)
            #expect(left.setAside.map(\.topics) == [2, 1] && left.unwritten.isEmpty)
            #expect(SnapshotStore.list(documentID: id).isEmpty)
            #expect(try setAside().map { try PackageCrypto.open($0, with: first) }.count == 2)
        }
    }

    func setAside() throws -> [Data] {
        let folder = SnapshotStore.directory(documentID: id)
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".nexuslock.unopened") }.map { try Data(contentsOf: $0) }
    }

    /// One sealed with a password from before the last is set aside and named; the rest follow.
    @Test func aSnapshotNoKeyOpensIsSetAside() throws {
        try inFolder {
            let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
            try writeSnapshots(first)
            let date = Date(timeIntervalSince1970: 1_800_100_000)
            try SnapshotStore.write(
                Self.snapshot, documentID: id, topics: 3, date: date, key: CollabMac.key("Another"))
            let store = window(first)
            var said: [String] = []
            store.onNotice = { said.append($0) }
            SessionFile.passwordChanged(store, to: second, fileURL: package)
            try expectSnapshots(second, "the others")
            #expect(try setAside().count == 1)
            let name = date.formatted(date: .abbreviated, time: .shortened)
            #expect(said == ["Couldn’t open these recovery snapshots, set aside: \(name)"])
        }
    }

    /// Stopped after the new form was written and before the old one went: the old one goes.
    @Test func aConversionCutShortIsFinished() throws {
        try inFolder {
            let key = CollabMac.key()
            try writeSnapshots(nil)
            let plain = SnapshotStore.list(documentID: id)
            let data = try Data(contentsOf: plain[0].url)
            let sealed = plain[0].url.deletingPathExtension().appendingPathExtension("nexuslock")
            try PackageCrypto.seal(data, with: key).write(to: sealed)
            #expect(SnapshotStore.sealPlain(documentID: id, key: key) == .init())
            #expect(leaks().isEmpty)
            try expectSnapshots(key, "each once")
        }
    }

    // MARK: Single-file documents (OPN-355, D787)

    let single = URL(fileURLWithPath: "/tmp/Plan.nexusjson")

    @Test func aSingleFileDocumentCantHaveAPassword() throws {
        try inFolder {
            let store = window(nil)
            SessionFile.passwordChanged(store, to: CollabMac.key(), fileURL: single)
            #expect(store.fileSeal.key == nil)
            #expect(!SessionFile.modelForSaving(store, documentID: id, fileURL: single, prefs: prefs).encrypted)
        }
    }

    /// One that got a password before D787 says "encrypted" in its text, and isn't.
    @Test func aSingleFileThatClaimsAPasswordSaysItHasNone() throws {
        try inFolder {
            var old = document()
            old.encrypted = true
            let store = DocumentStore(model: .blank())
            SessionFile.read(store, old)
            #expect(store.fileSeal.key == nil)
            var said: [String] = []
            store.onNotice = { said.append($0) }
            #expect(said == ["This file isn’t encrypted: single-file documents (.nexusjson) can’t have a password"])
            let plain = DocumentStore(model: .blank())
            SessionFile.read(plain, document())
            plain.onNotice = { said.append($0) }
            #expect(said.count == 1, "nothing to say of one that doesn't")
        }
    }

    /// Save As, Save To, Duplicate and autosaving all make their contents in `write`.
    @Test func anEncryptedDocumentIsntWrittenAsASingleFile() throws {
        try inFolder {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let url = root.appending(path: "Plan.nexusjson")
            func write(_ d: SavingDocument) throws {
                try d.write(
                    to: url, ofType: "com.opennexus.json-document", for: .saveAsOperation, originalContentsURL: nil)
            }
            for seal in [FileSeal.key(CollabMac.key()), .withheld] {
                let d = SavingDocument()
                d.store.fileSeal = seal
                #expect(throws: (any Error).self) { try write(d) }
                #expect(d.events.isEmpty, "no contents were made")
                #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
            }
            let plain = SavingDocument()
            try write(plain)
            #expect(plain.events == ["contents"])
        }
    }

    // MARK: A copy opened from a snapshot (OPN-358)

    /// Settings › Files & Backup › Restore as copy, for a document with a password.
    @Test func aCopyOfAnEncryptedSnapshotKeepsThePassword() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(key)
            store.updateDocument { $0.chats = [] }
            store.updateDocument { $0.canvases["c1"]?.title = Self.marker }
            try SnapshotStore.write(NexusPackage.files(for: store.model), documentID: id, topics: 1, key: key)
            let copy = DocumentStore(model: .blank())
            try SnapshotCopy.fill(copy, from: try #require(SnapshotStore.list(documentID: id).first), open: store)
            #expect(copy.model.canvases["c1"]?.title == Self.marker)
            // Its file, as `fileWrapper` makes it: encrypted when the store has a key.
            #expect(copy.fileSeal.key != nil)
            for (name, data) in try #require(copy.fileSeal.package(copy.model)) {
                let url = root.appending(path: "Copy.nexus").appending(path: name)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
            #expect(leaks().isEmpty)
            #expect(copy.model.manifestExtra["documentID"] != .string(id), "what's kept beside it is its own")
        }
    }

    /// The document in front has a password now, and the snapshot is from before.
    @Test func aCopyOfAnOlderSnapshotTakesThePassword() throws {
        try inFolder {
            let store = window(CollabMac.key())
            try SnapshotStore.write(NexusPackage.files(for: document()), documentID: id, topics: 1)
            try SnapshotStore.write(NexusPackage.files(for: document()), documentID: "another", topics: 1)
            let copy = DocumentStore(model: .blank())
            try SnapshotCopy.fill(copy, from: try #require(SnapshotStore.list(documentID: id).first), open: store)
            #expect(copy.fileSeal.key != nil)
            let other = DocumentStore(model: .blank())
            let snapshot = try #require(SnapshotStore.list(documentID: "another").first)
            try SnapshotCopy.fill(other, from: snapshot, open: store)
            #expect(other.fileSeal.key == nil, "another document's, which has none")
        }
    }
}
