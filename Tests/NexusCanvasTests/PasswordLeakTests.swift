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

    /// OPN-357, waiting for a decision: whether the older snapshots are sealed or removed. This
    /// records the defect, and fails once it's fixed.
    @Test func snapshotsFromBeforeThePasswordStayInTheClear() throws {
        try inFolder {
            let store = window(nil)
            let text = Data(Self.marker.utf8)
            let url = try SnapshotStore.write(["marker.txt": text], documentID: id, topics: 1)
            #expect(leaks() == [url.lastPathComponent], "the search finds text in a snapshot")
            SessionFile.passwordChanged(store, to: CollabMac.key(), fileURL: package)
            save(store)
            withKnownIssue("OPN-357: older snapshots stay in the clear") {
                #expect(leaks().isEmpty)
            }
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
                try data.write(to: root.appending(path: name))
            }
            #expect(leaks().isEmpty)
        }
    }
}
