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

    /// Every file written that holds the marker's bytes, also inside a zip, where they may be
    /// deflated.
    func leaks() -> [String] {
        let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        let marker = Data(Self.marker.utf8)
        return (items?.allObjects as? [URL] ?? []).filter { url in
            guard let data = try? Data(contentsOf: url) else { return false }
            let inside = (try? Zip.read(data)).map { Array($0.values) } ?? []
            return ([data] + inside).contains { $0.range(of: marker) != nil }
        }
        .map(\.lastPathComponent).sorted()
    }

    /// A save as the apps make one; the document's own file is written elsewhere.
    func save(_ store: DocumentStore, to url: URL? = nil) {
        let url = url ?? package
        let ticket = SessionFile.willSave(store, inPlace: true)
        // A copy may have been given an id of its own.
        guard case .string(let now)? = store.model.manifestExtra["documentID"] else { return }
        _ = SessionFile.modelForSaving(store, documentID: now, fileURL: url, prefs: prefs)
        SessionFile.wrote(store, ok: true, ticket: ticket, fileURL: url)
    }

    /// The chats a window opening the document gets.
    func reopened(_ key: PackageCrypto.Key?) -> [AIChat] {
        let store = DocumentStore(model: .blank())
        SessionFile.read(store, document(), key: key)
        SessionFile.settle(store, fileURL: package)
        return store.model.chats
    }

    // MARK: Chats kept on this device (OPN-356)

    @Test func chatsKeptOnThisDeviceAreSealedWithTheDocumentsKey() throws {
        try inFolder {
            let key = CollabMac.key()
            save(window(key))
            #expect(FileManager.default.fileExists(atPath: ChatStore.url(id, key).path(percentEncoded: false)))
            #expect(leaks().isEmpty)
            #expect(reopened(key) == [chat], "they come back with the document")
        }
    }

    /// What answered (OPN-170) goes where the answer goes: in a document with a password, only
    /// into sealed files.
    @Test func whatAnsweredIsSealedWithTheChat() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(key)
            var answered = chat
            answered.messages = [
                AIMessage(role: "assistant", text: "x", via: AIVia(name: Self.marker, place: .cloud, masked: 2))
            ]
            store.updateDocument { $0.chats = [answered] }
            save(store)
            #expect(FileManager.default.fileExists(atPath: ChatStore.url(id, key).path(percentEncoded: false)))
            #expect(leaks().isEmpty)
            #expect(reopened(key) == [answered])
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
            #expect(leaks() == ["\(id).json"], "the file itself is still in the clear")
            save(store)
            #expect(leaks().isEmpty, "a password was set")
        }
        try inFolder {
            let key = CollabMac.key()
            save(window(nil))
            #expect(reopened(key) == [chat])
            #expect(leaks().isEmpty, "opened with its password")
        }
    }

    /// Changed or removed, they follow once the file is written.
    @Test func keptChatsFollowThePassword() throws {
        try inFolder {
            let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
            let store = window(first)
            save(store)
            SessionFile.passwordChanged(store, to: second, fileURL: package)
            save(store)
            #expect(chatsSurvive(second))
            SessionFile.passwordChanged(store, to: nil, fileURL: package)
            #expect(leaks().isEmpty, "the file is still the encrypted one")
            save(store)
            #expect(reopened(nil) == [chat], "from the window, in a file of their own")
            #expect(chatsSurvive(second), "the sealed one stays")
        }
    }

    /// While it's locked nothing is written, and an empty window's chats don't replace them.
    @Test func keptChatsAreLeftAloneWhileLocked() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(key)
            save(store)
            let kept = try Data(contentsOf: ChatStore.url(id, key))
            SessionFile.locked(store, placeholder: .blank())
            save(store)
            #expect(try Data(contentsOf: ChatStore.url(id, key)) == kept)
            SessionFile.unlocked(store, document(), key: key)
            #expect(store.model.chats == [chat])
        }
    }

    /// The document's own file is damaged: an empty list doesn't take its place, and chats that do
    /// set it aside. The latest five are kept.
    @Test func keptChatsThatCantBeOpenedAreSetAside() throws {
        try inFolder {
            let key = CollabMac.key()
            save(window(key))
            let url = ChatStore.url(id, key)
            var damaged: [Data] = []
            for n in 1...7 {
                var data = try Data(contentsOf: url)
                data[data.count - 1] ^= UInt8(n)
                try data.write(to: url)
                damaged.append(data)
                let store = DocumentStore(model: .blank())
                SessionFile.read(store, document(), key: key)
                #expect(store.model.chats.isEmpty)
                save(store)
                #expect(try Data(contentsOf: url) == data, "nothing to write: it stays")
                save(window(key))
                #expect(reopened(key) == [chat])
            }
            let all = try FileManager.default.contentsOfDirectory(
                at: ChatStore.directory, includingPropertiesForKeys: nil)
            let kept = try all.filter { $0.lastPathComponent.contains(".unopened") }.map { try Data(contentsOf: $0) }
            #expect(Set(kept) == Set(damaged.suffix(5)))
        }
    }

    // MARK: The password changed somewhere else (D788)

    /// A copy of a document without a password is given one: the original's chats and snapshots
    /// stay in the clear, as it is.
    @Test func aCopysFirstPasswordLeavesThePlainOriginalAlone() throws {
        try inFolder {
            let (original, duplicate) = (try place("Plan.nexus"), try place("Plan copy.nexus"))
            try writeSnapshots(nil)
            save(window(nil), to: original)
            let before = leaks()
            #expect(before.count == 3)
            let key = CollabMac.key()
            let copy = opened(nil, at: duplicate)
            SessionFile.passwordChanged(copy, to: key, fileURL: duplicate)
            save(copy, to: duplicate)
            #expect(leaks() == before)
            #expect(opened(nil, at: original).model.chats == [chat])
            guard case .string(let own)? = copy.model.manifestExtra["documentID"] else { return }
            #expect(own != id)
            let snapshots = SnapshotStore.list(documentID: own, for: key)
            #expect(snapshots.map(\.topics) == [2, 1], "its own, sealed")
            for s in snapshots { #expect(try SnapshotStore.read(s, key: key) == Self.snapshot) }
        }
    }

    /// After a change the old password is forgotten, but only when no file that's kept is sealed with
    /// it any more (OPN-385).
    @Test func theOldPasswordIsRememberedWhileAFileHasIt() throws {
        let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
        for kept in ["nothing", "chats", "snapshots"] {
            try inFolder {
                try remembered(first) { secrets in
                    let store = window(first)
                    if kept != "chats" { prefs.set("privacy.keepChats", "document") }
                    save(store)
                    if kept == "snapshots" { try writeSnapshots(first) }
                    SessionFile.passwordChanged(store, to: second, fileURL: package)
                    #expect(secrets.secret(first.info.keychainAccount) != nil, "\(kept): not saved yet")
                    save(store)
                    #expect((secrets.secret(first.info.keychainAccount) == nil) == (kept == "nothing"), "\(kept)")
                }
            }
        }
    }

    /// Set Password… and Remove Password as both apps do them (`DocumentPassword`) leave the old one
    /// for that save to forget (D788), when nothing that's kept is sealed with it. One that was
    /// removed stays remembered, since a copy may still have it (OPN-385).
    @Test(arguments: [false, true]) func theAppsLeaveTheOldPasswordToTheSave(removed: Bool) throws {
        try inFolder {
            let first = CollabMac.key()
            let account = first.info.keychainAccount
            try remembered(first) { secrets in
                let store = window(first)
                prefs.set("privacy.keepChats", "document")
                save(store)
                var new: PackageCrypto.Key?
                if removed {
                    #expect(DocumentPassword.remove(key: first, store: store, keychain: secrets))
                } else {
                    new = DocumentPassword.set(
                        "Battery staple", hint: nil, remember: false, key: first, store: store, keychain: secrets,
                        prefs: prefs)
                    #expect(new != nil)
                }
                SessionFile.passwordChanged(store, to: new, fileURL: package)
                #expect(secrets.secret(account) != nil, "the file still has it")
                save(store)
                #expect((secrets.secret(account) != nil) == removed)
            }
        }
    }

    /// Whether the chat is still on the disk, in some file that `key` opens.
    func chatsSurvive(_ key: PackageCrypto.Key) -> Bool {
        let all = try? FileManager.default.contentsOfDirectory(at: ChatStore.directory, includingPropertiesForKeys: nil)
        return (all ?? []).contains { opens($0, key) }
    }

    /// A document's own file, which is only looked at to tell it from its copy.
    func place(_ name: String) throws -> URL {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// This Mac's window after opening the document, with the password it has now.
    func opened(_ key: PackageCrypto.Key?, at url: URL) -> DocumentStore {
        let store = DocumentStore(model: .blank())
        SessionFile.read(store, document(), key: key)
        SessionFile.settle(store, fileURL: url)
        SessionFile.sayKept(store, center: nil)
        return store
    }

    /// The iPad changes the password, and changes it again, while the document is closed here.
    /// Each time it's opened and saved here, with no chats of its own to show.
    @Test func keptChatsSurviveAPasswordChangedTwiceElsewhere() throws {
        try inFolder {
            let url = try place("Plan.nexus")
            let first = CollabMac.key()
            save(window(first), to: url)
            #expect(chatsSurvive(first))
            for password in ["Battery staple", "Third time lucky"] {
                save(opened(CollabMac.key(password), at: url), to: url)
                #expect(chatsSurvive(first), "\(password)")
                #expect(leaks().isEmpty)
            }
            #expect(opened(first, at: url).model.chats == [chat], "and its own password still shows them")
        }
    }

    enum CopyGets: CaseIterable { case anotherPassword, noPassword }

    /// A copy made in the Finder has the original's id, key and chats. Whatever happens to its
    /// password, the original's chats are as they were.
    @Test(arguments: CopyGets.allCases) func aCopysPasswordLeavesTheOriginalsChatsAlone(_ gets: CopyGets) throws {
        try inFolder {
            let (original, duplicate) = (try place("Plan.nexus"), try place("Plan copy.nexus"))
            let first = CollabMac.key()
            save(window(first), to: original)
            let copy = opened(first, at: duplicate)
            #expect(copy.model.chats == [chat], "they share them")
            let new = gets == .anotherPassword ? CollabMac.key("Battery staple") : nil
            SessionFile.passwordChanged(copy, to: new, fileURL: duplicate)
            save(copy, to: duplicate)
            save(copy, to: duplicate)
            #expect(chatsSurvive(first))
            // With no password the copy's window keeps its chats, in the copy's own file.
            guard case .string(let own)? = copy.model.manifestExtra["documentID"] else { return }
            #expect(own != id && leaks() == (new == nil ? ["\(own).json"] : []))
            let again = opened(first, at: original)
            #expect(again.model.chats == [chat])
            save(again, to: original)
            #expect(chatsSurvive(first))
        }
    }

    // MARK: Sealed files stay sealed (D790)

    /// Runs with the password "Correct horse" remembered for `key`, and hands over the store, which
    /// notes what it's asked for.
    func remembered(_ key: PackageCrypto.Key, _ body: (LookupSecrets) throws -> Void) throws {
        let secrets = LookupSecrets()
        secrets.setSecret(Data("Correct horse".utf8), key.info.keychainAccount)
        try RememberedPasswords.$current.withValue(.init(secrets: secrets)) { try body(secrets) }
    }

    /// Whether `key` opens that file, and it says the marker.
    func opens(_ url: URL, _ key: PackageCrypto.Key) -> Bool {
        let content = (try? Data(contentsOf: url)).flatMap { try? PackageCrypto.open($0, with: key) }
        return content?.range(of: Data(Self.marker.utf8)) != nil
    }

    func noteOwner(_ url: URL) throws {
        let folder = SnapshotStore.directory(documentID: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(url.path(percentEncoded: false).utf8).write(to: folder.appending(path: "owner"))
    }

    /// The attacker can write to the disk. In a plain document's snapshot folder they put a file
    /// whose header names another document's salt, and a copy of that document's encrypted content.
    /// Opening the plain document doesn't open the other one.
    @Test func aPlantedSnapshotDoesntOpenAnotherDocument() throws {
        let key = CollabMac.key()
        try inFolder {
            var secret = launchPlanDocument()
            secret.canvases["c1"]?.title = Self.marker
            let package = try PackageCrypto.encrypt(NexusPackage.files(for: secret), with: key)
            let info = try #require(PackageCrypto.info(package))
            let plain = try place("Plan.nexus")
            try noteOwner(plain)
            let folder = SnapshotStore.directory(documentID: id)
            let guess = PackageCrypto.derive(password: "not it", info: info)
            try PackageCrypto.seal(Data("junk".utf8), with: guess, as: .init(document: id, role: "chats", version: 1))
                .write(to: folder.appending(path: "20270115T090000_1t.nexuslock"))
            try #require(package[PackageCrypto.payload])
                .write(to: folder.appending(path: "20270115T080000_1t.nexuslock"))
            prefs.set("privacy.keepChats", "document")
            try remembered(key) { secrets in
                save(opened(nil, at: plain), to: plain)
                #expect(leaks().isEmpty)
                #expect(secrets.asked.isEmpty)
            }
        }
    }

    /// The closed document's encrypted package is replaced with a plain one that has its id.
    @Test func aPlainPackageInPlaceOfTheEncryptedOneGetsNothing() throws {
        let key = CollabMac.key()
        try inFolder {
            let url = try place("Plan.nexus")
            save(window(key), to: url)
            try writeSnapshots(key)
            try remembered(key) { secrets in
                let store = opened(nil, at: url)
                #expect(store.model.chats.isEmpty)
                save(store, to: url)
                #expect(leaks().isEmpty)
                #expect(secrets.asked.isEmpty)
                #expect(chatsSurvive(key))
            }
        }
    }

    enum Original: CaseIterable { case known, notNoted, renamed }

    /// A copy made in the Finder loses its password. The original, still encrypted, has later chats
    /// and snapshots: none are written in the clear, and its files are as they were.
    @Test(arguments: Original.allCases) func removingACopysPasswordLeavesTheOriginalSealed(_ how: Original) throws {
        let key = CollabMac.key()
        try inFolder {
            let (url, duplicate) = (try place("Plan.nexus"), try place("Plan copy.nexus"))
            save(window(key), to: url)
            try writeSnapshots(key)
            switch how {
            case .known: break
            case .notNoted:
                try FileManager.default.removeItem(
                    at: SnapshotStore.directory(documentID: id).appending(path: "owner"))
            case .renamed: try FileManager.default.moveItem(at: url, to: root.appending(path: "Renamed.nexus"))
            }
            let chats = try Data(contentsOf: ChatStore.url(id, key))
            try remembered(key) { secrets in
                let copy = opened(key, at: duplicate)
                SessionFile.passwordChanged(copy, to: nil, fileURL: duplicate)
                save(copy, to: duplicate)
                save(copy, to: duplicate)
                guard case .string(let own)? = copy.model.manifestExtra["documentID"] else { return }
                #expect((own == id) == (how != .known))
                #expect(leaks() == ["\(own).json"], "the chats the copy's window shows, and nothing else (D863)")
                #expect(copy.model.chats == [chat])
                #expect(secrets.asked.isEmpty)
            }
            #expect(try Data(contentsOf: ChatStore.url(id, key)) == chats)
            try expectSnapshots(key, "the original's")
        }
    }

    /// Whatever is kept and not shown is said, once for each new set of files, and the latest five
    /// snapshots stay when they'd be too old.
    @Test func whatIsKeptButNotShownIsSaid() throws {
        func said(_ store: DocumentStore) -> [String] {
            var said: [String] = []
            store.onNotice = { said.append($0) }
            return said
        }
        let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
        try inFolder {
            let url = try place("Plan.nexus")
            prefs.set("privacy.keepChats", "document")
            for n in 1...7 {
                let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(n) * 300)
                try SnapshotStore.write(Self.snapshot, documentID: id, topics: n, date: date, key: first)
            }
            #expect(said(opened(first, at: url)).isEmpty, "they're all shown")
            #expect(said(opened(second, at: url)) == [SessionFile.keptNotShown])
            for key in [second, nil] { #expect(said(opened(key, at: url)).isEmpty, "once for these files") }
            SnapshotStore.prune(olderThan: 7)
            #expect(SnapshotStore.list(documentID: id).isEmpty)
            let folder = SnapshotStore.directory(documentID: id)
            let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "unopened" }
            let names = kept.map { String($0.lastPathComponent.prefix { $0 != "." }.suffix(2)) }.sorted()
            #expect(names == ["3t", "4t", "5t", "6t", "7t"])
            #expect(kept.allSatisfy { opens($0, first) })
            // Another one is a new set.
            try SnapshotStore.write(Self.snapshot, documentID: id, topics: 8, key: first)
            #expect(said(opened(second, at: url)) == [SessionFile.keptNotShown])
        }
        // Changed here: every snapshot is shown in its new form, so there's nothing to say.
        try inFolder {
            let store = opened(nil, at: package)
            prefs.set("privacy.keepChats", "document")
            SessionFile.passwordChanged(store, to: first, fileURL: package)
            save(store)
            try writeSnapshots(first)
            SessionFile.passwordChanged(store, to: second, fileURL: package)
            save(store)
            #expect(said(store).isEmpty)
            #expect(said(opened(second, at: package)).isEmpty)
        }
        try inFolder {
            save(window(first))
            #expect(said(opened(second, at: package)) == [SessionFile.keptNotShown], "chats")
        }
    }

    enum SavedFirst: CaseIterable { case original, copy }

    /// A document and its copy made in the Finder share an id, a password and a folder of snapshots
    /// (D863). Whichever was saved first, on a Mac where nothing was kept yet: when that one's
    /// password is removed, the other is still encrypted, and nothing either had sealed is written
    /// in the clear or changed.
    @Test(arguments: SavedFirst.allCases) func removingAPasswordUnsealsNoSnapshot(_ first: SavedFirst) throws {
        try inFolder {
            let key = CollabMac.key()
            let (original, duplicate) = (try place("Plan.nexus"), try place("Plan copy.nexus"))
            let (one, other) = first == .original ? (original, duplicate) : (duplicate, original)
            let store = opened(key, at: one)
            prefs.set("privacy.keepChats", "document")
            save(store, to: one)
            try writeSnapshots(key)
            save(store, to: one)
            // The other one's, later, under the same id and key.
            save(opened(key, at: other), to: other)
            try SnapshotStore.write(
                Self.snapshot, documentID: id, topics: 3, date: Date(timeIntervalSince1970: 1_800_001_000), key: key)
            let sealed = sealedFiles()
            #expect(sealed.count == 3)
            SessionFile.passwordChanged(store, to: nil, fileURL: one)
            save(store, to: one)
            save(store, to: one)
            #expect(leaks().isEmpty)
            #expect(sealedFiles() == sealed)
        }
    }

    /// Every sealed snapshot, by name.
    func sealedFiles() -> [String: Data] {
        let folder = SnapshotStore.directory(documentID: id)
        let all = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let sealed = (all ?? []).filter { $0.pathExtension == "nexuslock" }
        return Dictionary(
            uniqueKeysWithValues: sealed.compactMap { url in
                (try? Data(contentsOf: url)).map { (url.lastPathComponent, $0) }
            })
    }

    /// The document's own password, and as many snapshots as are kept, and more than are linked.
    @Test func removingAPasswordLeavesEverySealedSnapshotAsItIs() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(key)
            save(store)
            for n in 1...SnapshotStore.keep {
                let date = Date(timeIntervalSince1970: 1_800_000_000 + Double(n) * 300)
                try SnapshotStore.write(Self.snapshot, documentID: id, topics: n, date: date, key: key)
            }
            let sealed = sealedFiles()
            #expect(sealed.count == SnapshotStore.keep)
            let chats = try Data(contentsOf: ChatStore.url(id, key))
            SessionFile.passwordChanged(store, to: nil, fileURL: package)
            save(store)
            #expect(sealedFiles() == sealed)
            #expect(try Data(contentsOf: ChatStore.url(id, key)) == chats)
            #expect(store.model.chats == [chat], "the window keeps showing them")
            #expect(leaks() == ["\(id).json"], "and they're kept from there, in a file of their own")
            #expect(SnapshotStore.list(documentID: id, for: nil).isEmpty)
        }
    }

    /// What's kept stays sealed with the password that was removed, and the encrypted original of a
    /// copy still has it: it stays remembered (OPN-385).
    @Test func aRemovedPasswordStaysRemembered() throws {
        let key = CollabMac.key()
        for copy in [false, true] {
            try inFolder {
                let (original, duplicate) = (try place("Plan.nexus"), try place("Plan copy.nexus"))
                try remembered(key) { secrets in
                    save(window(key), to: original)
                    let url = copy ? duplicate : original
                    let store = opened(key, at: url)
                    SessionFile.passwordChanged(store, to: nil, fileURL: url)
                    save(store, to: url)
                    #expect(store.fileSeal.sealingKey == nil)
                    // As the apps open an encrypted package: the password kept for its salt.
                    let kept = try #require(secrets.secret(key.info.keychainAccount), "a copy: \(copy)")
                    let again = PackageCrypto.derive(password: String(decoding: kept, as: UTF8.self), info: key.info)
                    #expect(chatsSurvive(again))
                }
            }
        }
    }

    /// The password is removed, a chat is added, and a version from before is restored. The newer
    /// chats are the document's, sealed; the older ones are kept, and that's said (OPN-385).
    @Test func restoringAnEncryptedVersionKeepsTheNewerChats() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(key)
            save(store)
            SessionFile.passwordChanged(store, to: nil, fileURL: package)
            save(store)
            let newer = AIChat(id: "newer", title: "Since then")
            store.updateDocument { $0.chats.append(newer) }
            save(store)
            // In the open window, as Revert To does.
            let restored = store
            var said: [String] = []
            restored.onNotice = { said.append($0) }
            said = []
            SessionFile.read(restored, document(), key: key, fileURL: package)
            #expect(restored.model.chats == [chat, newer])
            #expect(said == [SessionFile.keptNotShown])
            #expect(leaks().isEmpty)
            save(restored)
            #expect(opened(key, at: package).model.chats == [chat, newer])
            let all = try FileManager.default.contentsOfDirectory(
                at: ChatStore.directory, includingPropertiesForKeys: nil)
            #expect(all.count == 2 && all.allSatisfy { opens($0, key) }, "the older ones too")
        }
    }

    /// Snapshots left sealed by a removal go when they're too old, all of them and no others, as
    /// they would have with the password (OPN-385).
    @Test func snapshotsLeftByARemovalAgeAsUsual() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(key)
            save(store)
            for n in 1...7 {
                for days in [30.0, 1.0] {
                    let date = Date().addingTimeInterval(-days * 86_400 - Double(n) * 300)
                    try SnapshotStore.write(Self.snapshot, documentID: id, topics: n, date: date, key: key)
                }
            }
            SessionFile.passwordChanged(store, to: nil, fileURL: package)
            save(store)
            _ = opened(nil, at: package)
            #expect(sealedFiles().count == 14)
            SnapshotStore.prune(olderThan: 7)
            #expect(sealedFiles().count == 7)
            let folder = SnapshotStore.directory(documentID: id)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            #expect(names.filter { $0.contains(".nexuslock") }.count == 7, "none kept longer than the others")
        }
    }

    /// Locked after a first password was set and before the save with it has landed.
    @Test func lockingBeforeTheSaveLeavesNothingInTheClear() throws {
        try inFolder {
            let key = CollabMac.key()
            let store = window(nil)
            save(store)
            try writeSnapshots(nil)
            SessionFile.passwordChanged(store, to: key, fileURL: package)
            SessionFile.locked(store, placeholder: .blank())
            #expect(leaks().isEmpty)
            SessionFile.unlocked(store, document(), key: key)
            #expect(store.model.chats == [chat])
            try expectSnapshots(key, "sealed at the lock")
        }
    }

    /// The document is saved first. If that save never lands, its file has the old password, and
    /// so has everything beside it.
    @Test func sideFilesWaitForTheSaveWithTheNewPassword() throws {
        try inFolder {
            let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
            let store = window(first)
            save(store)
            SessionFile.passwordChanged(store, to: second, fileURL: package)
            #expect(chatsSurvive(first), "not saved yet")
            let ticket = SessionFile.willSave(store, inPlace: true)
            _ = SessionFile.modelForSaving(store, documentID: id, fileURL: package, prefs: prefs)
            SessionFile.wrote(store, ok: false, ticket: ticket, fileURL: package)
            #expect(chatsSurvive(first), "the save failed")
            save(store)
            #expect(chatsSurvive(second))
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
        let list = SnapshotStore.list(documentID: id, for: key)
        #expect(list.map(\.topics) == [2, 1], comment)
        #expect(list.allSatisfy { $0.encrypted == (key != nil) }, comment)
        for s in list { #expect((try? SnapshotStore.read(s, key: key)) == Self.snapshot, comment) }
    }

    @Test func snapshotsFromBeforeThePasswordAreSealed() throws {
        try inFolder {
            let key = CollabMac.key()
            try writeSnapshots(nil)
            #expect(leaks().count == 2, "the search finds text in a snapshot")
            let store = window(nil)
            SessionFile.passwordChanged(store, to: key, fileURL: package)
            save(store)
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
            try expectSnapshots(first, "changed, and not saved yet")
            save(store)
            try expectSnapshots(second, "changed")
            SessionFile.passwordChanged(store, to: nil, fileURL: package)
            try expectSnapshots(second, "removed, and the file is still the encrypted one")
            save(store)
            #expect(leaks() == ["\(id).json"], "only the window's chats (D863)")
            #expect(SnapshotStore.list(documentID: id, for: nil).isEmpty)
            try expectSnapshots(second, "removed: they stay sealed")
        }
    }

    func settle(
        _ key: PackageCrypto.Key, _ old: PackageCrypto.Key?, opening: Bool = false,
        write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) -> SnapshotStore.Unconverted {
        SnapshotStore.settle(
            documentID: id, key: key, another: false,
            change: opening ? nil : PasswordChange(old: old), write: write)
    }

    /// The disk is full: nothing is lost, the person hears which, and the next opening seals them.
    @Test func snapshotsThatCantBeWrittenAreKept() throws {
        try inFolder {
            let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
            let full: (Data, URL) throws -> Void = { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
            try writeSnapshots(nil)
            var left = settle(first, nil, write: full)
            #expect(left.unwritten.map(\.topics) == [2, 1] && left.setAside.isEmpty)
            try expectSnapshots(nil, "as they were")
            let store = window(first)
            SessionFile.sayUnconverted(store, left)
            var said: [String] = []
            store.onNotice = { said.append($0) }
            #expect(said.count == 1)
            #expect(said.first?.hasPrefix("Couldn’t convert these recovery snapshots, kept as they were: ") == true)
            #expect(settle(first, nil, opening: true) == .init())
            #expect(leaks().isEmpty)
            try expectSnapshots(first, "the next opening")
            left = settle(second, first, write: full)
            #expect(left.unwritten.map(\.topics) == [2, 1])
            try expectSnapshots(first, "with the password they had")
        }
    }

    /// From before a snapshot said which password it's sealed with (0.4): one that this document's
    /// opens says so from the next opening on. One that nothing opens is set aside and named when
    /// the password changes, and never deleted.
    @Test func aSnapshotNoKeyOpensIsSetAside() throws {
        try inFolder {
            let (first, second) = (CollabMac.key(), CollabMac.key("Battery staple"))
            try writeSnapshots(nil)
            let plain = SnapshotStore.list(documentID: id)
            for (s, key) in zip(plain, [first, CollabMac.key("Another")]) {
                let url = s.url.deletingPathExtension().appendingPathExtension("nexuslock")
                try PackageCrypto.seal(try Data(contentsOf: s.url), with: key).write(to: url)
                try FileManager.default.removeItem(at: s.url)
            }
            #expect(settle(first, nil, opening: true) == .init())
            #expect(SnapshotStore.list(documentID: id).map(\.tag) == [first.info.tag, nil])
            let store = window(first)
            var said: [String] = []
            store.onNotice = { said.append($0) }
            SessionFile.passwordChanged(store, to: second, fileURL: package)
            save(store)
            #expect(SnapshotStore.list(documentID: id, for: second).map(\.topics) == [2])
            let folder = SnapshotStore.directory(documentID: id)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            #expect(names.filter { $0.hasSuffix(".nexuslock.unopened") }.count == 1)
            let name = plain[1].date.formatted(date: .abbreviated, time: .shortened)
            #expect(said == ["Couldn’t open these recovery snapshots, set aside: \(name)", SessionFile.keptNotShown])
        }
    }

    /// Stopped after the new form was written and before the old one went: the old one goes.
    @Test func aConversionCutShortIsFinished() throws {
        try inFolder {
            let key = CollabMac.key()
            try writeSnapshots(nil)
            let plain = SnapshotStore.list(documentID: id)
            let data = try Data(contentsOf: plain[0].url)
            #expect(settle(key, nil) == .init())
            try data.write(to: plain[0].url)
            #expect(settle(key, nil, opening: true) == .init())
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

/// Secrets in memory that note which accounts were asked for.
final class LookupSecrets: SecretStore, @unchecked Sendable {
    private let items = MemorySecrets()
    private let lock = NSLock()
    private var accounts: [String] = []
    var asked: [String] { lock.withLock { accounts } }
    func secret(_ account: String) -> Data? {
        lock.withLock { accounts.append(account) }
        return items.secret(account)
    }
    func setSecret(_ data: Data, _ account: String) { items.setSecret(data, account) }
    func deleteSecret(_ account: String) { items.deleteSecret(account) }
}
