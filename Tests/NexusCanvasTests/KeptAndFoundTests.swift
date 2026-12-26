import Foundation
import NexusFormat
import NexusSync
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-407: a file that holds AI chats opens where chats are kept on this Mac, which has some of its own
/// for the document. Neither set is lost.
extension SecondFileTests {
    /// A chat as the panel makes it: each device counts its own, so the first is "chat1" on both.
    static func asked(_ id: String, _ texts: String..., title: String = "New chat") -> AIChat {
        var c = AIChat(id: id, title: title)
        c.messages = texts.enumerated().map { AIMessage(role: $0 % 2 == 0 ? "user" : "assistant", text: $1) }
        return c
    }

    /// A device that keeps chats in the document, which is the default.
    func iPad() -> (mac: Mac, prefs: Preferences) {
        let device = mac("iPad")
        let inDocument = Preferences.isolated()
        inDocument.set("privacy.keepChats", "document")
        return (device, inDocument)
    }

    /// What each chat says, in order.
    func texts(_ w: Window) -> [[String]] { w.store.model.chats.map { $0.messages.map(\.text) } }

    /// The Mac keeps chat A. The iPad saves the file with chat B, which has the same id. The Mac shows both,
    /// opening writes nothing, and its save keeps both.
    @Test(arguments: [false, true]) func chatsInTheFileDontReplaceThoseKeptHere(_ password: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let key = password ? CollabMac.key() : nil
        let (pad, inDocument) = iPad()
        let mac = mac()
        let url = try original(mac, key)
        let w = try open(mac, url, key)
        w.store.updateDocument { $0.chats = [Self.asked("chat1", "A?", "A.")] }
        try w.save()
        let p = try Window(pad, url, key, inDocument)
        #expect(p.chats.isEmpty)
        p.store.updateDocument { $0.chats = [Self.asked("chat1", "B?", "B.")] }
        try p.save()
        #expect(try Self.read(url, key).chats.count == 1)

        let before = kept(mac, id)
        for _ in 0..<2 {
            let again = try open(mac, url, key)
            #expect(texts(again) == [["B?", "B."], ["A?", "A."]])
            #expect(Set(again.store.model.chats.map(\.id)).count == 2)
            #expect(again.chats == ["New chat", "New chat 2"], "they can be told apart")
            #expect(kept(mac, id) == before, "opening writes nothing")
        }
        try open(mac, url, key).save()
        #expect(try Self.read(url, key).chats.isEmpty, "kept on this Mac")
        let seal = key.map(FileSeal.key) ?? .plain
        let onDisk = mac.use { ChatStore.load(documentID: id, seal: seal) }
        #expect(onDisk.map { $0.messages.map(\.text) } == [["B?", "B."], ["A?", "A."]])
        #expect(texts(try open(mac, url, key)) == [["B?", "B."], ["A?", "A."]])
    }

    /// The same chat went on elsewhere, or here: there's one of it, with everything said in it.
    @Test(arguments: [false, true]) func oneChatThatWentOnIsntKeptTwice(_ here: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let (short, long) = (Self.asked("chat1", "A?", "A."), Self.asked("chat1", "A?", "A.", "And?", "So."))
        let w = try open(mac, url)
        w.store.updateDocument { $0.chats = [here ? long : short] }
        try w.save()
        var m = try Self.read(url, nil)
        m.chats = [here ? short : long]
        try Self.write(m, to: url, nil)
        for _ in 0..<2 {
            let again = try open(mac, url)
            #expect(again.store.model.chats == [long])
            try again.save()
        }
    }

    /// Whether any file of the package at `url` holds that text, opened with its key.
    func holds(_ url: URL, _ text: String, _ key: PackageCrypto.Key? = nil) throws -> Bool {
        let files = try Self.files(url)
        let open = try key.map { try PackageCrypto.decrypt(files, with: $0) } ?? files
        return open.values.contains { $0.range(of: Data(text.utf8)) != nil }
    }

    /// Chat A was kept on this Mac; the file came back with chat B; chats are kept in the document now.
    func keptEarlier(_ mac: Mac, _ key: PackageCrypto.Key? = nil) throws -> URL {
        let url = try original(mac, key)
        let w = try open(mac, url, key)
        w.store.updateDocument { $0.chats = [Self.asked("chat1", "Private A?", "A.")] }
        try w.save()
        var m = try Self.read(url, key)
        m.chats = [Self.asked("chat1", "B?", "B.")]
        try Self.write(m, to: url, key)
        prefs.set("privacy.keepChats", "document")
        return url
    }

    /// Chats were kept on this Mac, and are kept in the document now. What was kept is shown, and stays on
    /// this Mac: it isn't in the bytes of the file, however often it's opened and saved (D896).
    @Test(arguments: [false, true]) func chatsKeptEarlierStayOnThisMac(_ password: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = password ? CollabMac.key() : nil
        let url = try keptEarlier(mac, key)
        let before = kept(mac, id)
        for n in 0..<3 {
            let w = try open(mac, url, key)
            let shown: Set<[String]> = [["B?", "B."], ["Private A?", "A."]]
            #expect(texts(w).count == (n == 0 ? 2 : 3))
            #expect(Set(texts(w)) == (n == 0 ? shown : shown.union([["New?"]])))
            #expect(w.store.heldChats.count == 1)
            // One made here now goes into the file, as the setting says.
            if n == 0 { w.store.updateDocument { $0.chats.append(Self.asked("chat7", "New?")) } }
            try w.save()
            #expect(try !holds(url, "Private A?", key))
            #expect(try Self.read(url, key).chats.map { $0.messages.map(\.text) } == [["B?", "B."], ["New?"]])
            #expect(kept(mac, id) == before)
        }
    }

    /// A kept chat that goes on in the window is saved back to this Mac, and not into the file, also when
    /// the file has its beginning.
    @Test(arguments: [false, true]) func aKeptChatThatGoesOnStaysOnThisMac(_ begunInFile: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try keptEarlier(mac)
        if begunInFile {
            var m = try Self.read(url, nil)
            m.chats = [Self.asked("chat1", "Private A?")]
            try Self.write(m, to: url, nil)
        }
        let inFile = try Self.read(url, nil).chats
        let w = try open(mac, url)
        w.store.updateDocument { d in
            let i = d.chats.firstIndex { $0.messages.count == 2 && $0.messages[0].text == "Private A?" }
            if let i { d.chats[i].messages.append(AIMessage(role: "user", text: "Private more?")) }
        }
        try w.save()
        #expect(try Self.read(url, nil).chats == inFile)
        #expect(try !holds(url, "Private more?"))
        let onDisk = mac.use { ChatStore.load(documentID: id, seal: .plain) }
        #expect(onDisk.map { $0.messages.map(\.text) } == [["Private A?", "A.", "Private more?"]])
        #expect(onDisk.map(\.id) == ["chat1"], "the chat it was")
        #expect(texts(try open(mac, url)).contains(["Private A?", "A.", "Private more?"]))
    }

    /// The person moves them into the document: they're in the file with the next save, and nothing is held
    /// back from then on.
    @Test func keptChatsGoIntoTheDocumentWhenThePersonSaysSo() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try keptEarlier(mac)
        let w = try open(mac, url)
        var toSave = 0
        w.store.onNeedsSave = { toSave += 1 }
        #expect(try !holds(url, "Private A?"))
        w.harness.controller.addKeptChatsToDocument()
        #expect(toSave == 1 && w.store.heldChats.isEmpty)
        try w.save()
        #expect(try holds(url, "Private A?"))
        for _ in 0..<2 {
            let again = try open(mac, url)
            #expect(texts(again) == [["B?", "B."], ["Private A?", "A."]] && again.store.heldChats.isEmpty)
            try again.save()
        }
    }

    /// The other ways out of the window: a returned copy at another place, which is a second file, a removed
    /// password, and an export.
    @Test func chatsKeptEarlierLeaveByNoOtherWay() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = CollabMac.key()
        let url = try keptEarlier(mac, key)
        let duplicate = try copy(url, to: "Returned.nexus")
        let c = try open(mac, duplicate, key)
        #expect(c.id != id && texts(c) == [["B?", "B."], ["Private A?", "A."]])
        c.harness.controller.prefs = prefs
        prefs.set("privacy.removeChatsOnExport", false)
        #expect(c.harness.controller.exportModel.chats.map { $0.messages.map(\.text) } == [["B?", "B."]])
        try c.save()
        #expect(try !holds(duplicate, "Private A?", key))
        #expect(texts(try open(mac, duplicate, key)).contains(["Private A?", "A."]))
        let w = try open(mac, url, key)
        w.setPassword(nil)
        try w.save()
        #expect(try !holds(url, "Private A?"))
        let again = try open(mac, url)
        #expect(texts(again) == [["B?", "B."], ["Private A?", "A."]] && again.store.heldChats.count == 1)
    }

    /// A file without chats is as it was: what was kept goes into it with the next save.
    @Test func aFileWithoutChatsTakesTheKeptOnesAsBefore() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try keptEarlier(mac)
        var m = try Self.read(url, nil)
        m.chats = []
        try Self.write(m, to: url, nil)
        let w = try open(mac, url)
        #expect(texts(w) == [["Private A?", "A."]] && w.store.heldChats.isEmpty)
        try w.save()
        #expect(try holds(url, "Private A?"))
    }

    /// A password that may still be needed stays remembered: a document that has it isn't found (its disk is
    /// away, say), or a session file can't be read, so what sealed it isn't known.
    @Test(arguments: ["disk away", "unreadable file"])
    func aPasswordThatMayBeNeededStaysRemembered(_ what: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let key = CollabMac.key()
        let url = place("Plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        try Self.write(m, to: url, key)
        let other = "doc-\(UUID().uuidString)"
        if what == "disk away" {
            let away = URL(fileURLWithPath: "/Volumes/\(UUID().uuidString)/Secret plan.nexus")
            mac.use { mac.center.places.note(other, away, tag: key.info.tag) }
        } else {
            let folder = try #require(mac.center.directory)
            let file = folder.appending(path: "\(other).replica-sealed")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try PackageCrypto.seal(
                Data(Self.marker.utf8), with: key, as: .init(document: other, role: "replica", version: 1)
            ).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        }
        let secrets = MemorySecrets()
        secrets.setSecret(Data("Correct horse".utf8), key.info.keychainAccount)
        try RememberedPasswords.$current.withValue(.init(secrets: secrets)) {
            let w = try open(mac, url, key)
            w.setPassword(CollabMac.key("Battery staple"))
            try w.save()
        }
        #expect(secrets.secret(key.info.keychainAccount) != nil)
    }

    /// What merging says of two chats (`AIChat.merging`), and that merging again changes nothing.
    @Test func mergingChatsLosesNothingAndSettles() {
        let (a, b) = (Self.asked("chat1", "A?", "A."), Self.asked("chat1", "B?", "B."))
        let third = Self.asked("chat2", "C?", title: "New chat 2")
        let once = AIChat.merging([b, third], into: [a])
        #expect(once.map(\.id) == ["chat1", "chat3", "chat2"])
        #expect(once.map(\.title) == ["New chat", "New chat 2", "New chat 2"])
        #expect(AIChat.merging([b, third], into: once) == once)
        #expect(AIChat.merging([a], into: []) == [a] && AIChat.merging([], into: [a]) == [a])
        // An empty chat is any chat's beginning, and a plan applied on one side is applied.
        #expect(AIChat.merging([a], into: [AIChat(id: "chat1", title: "Empty")]) == [a])
        var applied = a
        applied.messages[1].applied = true
        #expect(AIChat.merging([applied], into: [a]) == [applied])
        #expect(AIChat.merging([a], into: [applied]) == [applied])
    }

    /// Kept chats that went on are kept as they are now, each in its own place (`AIChat.updating`).
    @Test func keptChatsAreUpdatedInPlace() {
        let (a, b) = (Self.asked("chat1", "A?", "A."), Self.asked("chat2", "B?", "B."))
        var later = Self.asked("chat9", "A?", "A.", "More?", title: "New chat 2")
        #expect(AIChat.updating([a, b], with: [b]) == [a, b])
        let now = AIChat.updating([a, b], with: [later])
        #expect(now.map(\.id) == ["chat1", "chat2"] && now[0].messages == later.messages)
        #expect(now[0].title == "New chat" && now[1] == b)
        later.messages[0].text = "Another"
        #expect(AIChat.updating([a, b], with: [later]) == [a, b, later])
        #expect(AIChat.updating([], with: [a]) == [a])
        // The same words in two chats: each stays itself.
        let same = Self.asked("chat5", "A?", "A.")
        #expect(AIChat.updating([a, same], with: [same, a]) == [a, same])
        // A plan applied in another window stays applied, also when this one's chat went on without it.
        var applied = a
        applied.messages[1].applied = true
        #expect(AIChat.updating([applied], with: [a]) == [applied])
        #expect(AIChat.updating([a], with: [applied]) == [applied])
        let more = Self.asked("chat1", "A?", "A.", "More?")
        #expect(AIChat.updating([applied], with: [more])[0].messages.map(\.applied) == [false, true, false])
    }

    /// Spotlight files each document's items under a key of its own, also while a copy still has its
    /// original's id, and the copy's key is the same at each opening (slice 6).
    @Test func spotlightKeepsTwoFilesWithOneIdApart() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        let o = try #require(SessionFile.searchKeys(try open(mac, url).store, at: url))
        #expect(o.key == id)
        let c = try open(mac, duplicate)
        let unsaved = try #require(SessionFile.searchKeys(c.store, at: duplicate))
        #expect(unsaved.key != id && unsaved.old == nil && unsaved.key != o.old)
        #expect(SessionFile.searchKeys(try open(mac, duplicate).store, at: duplicate)?.key == unsaved.key)
        try c.save()
        let saved = try #require(SessionFile.searchKeys(c.store, at: duplicate))
        #expect(saved.key == c.id && saved.key != id && saved.old == unsaved.key)
    }

    /// An app's own folder on the iPad has another path after an update: a file in it is where it was.
    @Test func aFileInAnUpdatedAppsFolderIsWhereItWas() {
        func file(_ app: String, _ name: String) -> URL {
            URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/\(app)/Documents/\(name)")
        }
        let (old, new) = (UUID().uuidString, UUID().uuidString)
        let own = [URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/\(new)", isDirectory: true)]
        func same(_ a: URL, _ b: URL, _ wasInThisApp: Bool? = true) -> Bool {
            Places.sameInContainer(a, b, wasInThisApp: wasInThisApp, own: own)
        }
        #expect(same(file(old, "Plan.nexus"), file(new, "Plan.nexus")))
        // A record from before it said whose folder it was.
        #expect(same(file(old, "Plan.nexus"), file(new, "Plan.nexus"), nil))
        #expect(!same(file(old, "Plan.nexus"), file(new, "Plan copy.nexus")))
        let elsewhere = URL(fileURLWithPath: "/Users/ana/Documents/Plan.nexus")
        #expect(!same(elsewhere, URL(fileURLWithPath: "/Volumes/Disk/Plan.nexus")))
    }

    /// Another app's folder looks just like this app's own: a file of the same name in it isn't the
    /// session's file, nor is one here when the session's was in another app's (OPN-418).
    @Test func aFileInAnotherAppsFolderIsntWhereItWas() {
        let (old, new, other) = (UUID().uuidString, UUID().uuidString, UUID().uuidString)
        func file(_ app: String, _ kind: String = "Data/Application") -> URL {
            URL(fileURLWithPath: "/var/mobile/Containers/\(kind)/\(app)/Documents/Plan.nexus")
        }
        let own = [
            URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/\(new)", isDirectory: true),
            URL(fileURLWithPath: "/var/mobile/Containers/Shared/AppGroup/\(new)", isDirectory: true),
        ]
        #expect(Places.sameInContainer(file(old), file(new), wasInThisApp: true, own: own))
        #expect(!Places.sameInContainer(file(old), file(other), wasInThisApp: true, own: own), "opened there")
        #expect(!Places.sameInContainer(file(other), file(new), wasInThisApp: false, own: own), "recorded there")
        #expect(
            !Places.sameInContainer(file(old), file(new, "Shared/AppGroup"), wasInThisApp: true, own: own),
            "another kind of folder")
        #expect(Places.isInThisApp(file(new), own: own) == true)
        #expect(Places.isInThisApp(file(other), own: own) == false)
        #expect(Places.isInThisApp(URL(fileURLWithPath: "/Users/ana/Plan.nexus"), own: own) == nil)
    }

    /// A password is forgotten only when nothing kept for any document is sealed with it (slice 7): not
    /// while another document's session files are, nor while another has snapshots from before they said
    /// which password sealed them.
    @Test(arguments: ["replica-sealed", "base.unopened", "snapshot"])
    func aPasswordAnotherDocumentNeedsStaysRemembered(_ what: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let key = CollabMac.key()
        let url = place("Plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        try Self.write(m, to: url, key)
        // The other document's own file isn't on this device any more.
        let other = "doc-\(UUID().uuidString)"
        let file: URL
        let data: Data
        if what == "snapshot" {
            file = mac.kept.appending(path: "Snapshots/\(other)/20270115T080000_1t.nexuslock")
            data = try PackageCrypto.seal(Data(Self.marker.utf8), with: key)
        } else {
            file = try #require(mac.center.directory).appending(path: "\(other).\(what)")
            data = try PackageCrypto.seal(
                Data(Self.marker.utf8), with: key, as: .init(document: other, role: "replica", version: 1))
        }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        let secrets = MemorySecrets()
        try RememberedPasswords.$current.withValue(.init(secrets: secrets)) {
            var now = key
            for next in ["Battery staple", "Third time lucky"] {
                secrets.setSecret(Data("Correct horse".utf8), now.info.keychainAccount)
                let w = try open(mac, url, now)
                let new = CollabMac.key(next)
                w.setPassword(new)
                try w.save()
                // A snapshot that doesn't say what sealed it may need any of them.
                let needed = now.info == key.info || what == "snapshot"
                #expect((secrets.secret(now.info.keychainAccount) != nil) == needed, "\(next)")
                now = new
            }
        }
        #expect(try Data(contentsOf: file) == data)
    }
}

/// A Keychain that can be locked: nothing in it can be read or written then.
final class LockableSecrets: SecretStore, @unchecked Sendable {
    private let items = MemorySecrets()
    private let lock = NSLock()
    private var isLocked = false
    var locked: Bool {
        get { lock.withLock { isLocked } }
        set { lock.withLock { isLocked = newValue } }
    }
    func secret(_ account: String) -> Data? { locked ? nil : items.secret(account) }
    func lookUp(_ account: String) -> SecretLookup { locked ? .failed : items.lookUp(account) }
    func setSecret(_ data: Data, _ account: String) { if !locked { items.setSecret(data, account) } }
    func updateSecret(_ data: Data, _ account: String) -> Bool {
        if locked { return false }
        items.setSecret(data, account)
        return true
    }
    func deleteSecret(_ account: String) { if !locked { items.deleteSecret(account) } }
}

/// The follow-ups from the confirming review of #114, and slice 6 of the design: which file goes on in a
/// live session is asked wherever it can't be told.
extension CollabFileTests {
    /// The document's own file is saved as the app does it, with the id its window has.
    func saveAsTheAppDoes(_ m: CollabMac) throws {
        let url = try #require(m.fileURL)
        let ticket = SessionFile.willSave(m.store, inPlace: true)
        let written = SessionFile.modelForSaving(
            m.store, documentID: try #require(m.currentID), fileURL: url, prefs: m.prefs)
        try CollabMac.write(written, to: url)
        SessionFile.wrote(m.store, ok: true, ticket: ticket, fileURL: url, center: m.center)
    }

    /// Ana's document in its session, closed, with everything sent.
    func closedSession() async throws -> (a: CollabMac, b: CollabMac, id: String, url: URL) {
        let (a, b) = try await session()
        let id = try #require(a.currentID)
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        try a.closeFile()
        return (a, b, id, try #require(a.fileURL))
    }

    /// The question is open, the document is saved with its new id, and a chat is added. Rejoin before the
    /// next save: the chat is still there, beside those from before.
    @Test func rejoiningKeepsTheChatSinceTheLastSave() async throws {
        let (a, _, id, url) = try await closedSession()
        a.prefs.set("privacy.keepChats", "mac")
        let chats = folder("Side").appending(path: "Chats")
        var m = try a.readFile()
        m.manifestExtra["documentID"] = .string("\(id)-new")
        try CollabMac.write(m, to: url)
        try ChatStore.$testDirectory.withValue(chats) {
            ChatStore.save([SecondFileTests.chat("First")], documentID: id, seal: .plain)
            #expect(try a.openFile() == nil)
            #expect(a.store.passwordGone != nil)
            try saveAsTheAppDoes(a)
            a.store.updateDocument { $0.chats.append(SecondFileTests.chat("Newest")) }
            #expect(SessionFile.answer(.rejoin, a.controller) != nil)
            #expect(a.currentID == id && a.store.model.chats.map(\.title) == ["First", "Newest"])
            try a.closeFile()
        }
    }

    /// The session's file is replaced, its old one kept, while the Keychain can't be read. That isn't "no
    /// session": the window says why it isn't in it, and once the Keychain is back it's asked about, also
    /// when the file was saved in between.
    @Test(arguments: [false, true])
    func aReplacedFileIsAskedAboutOnceTheKeychainIsBack(_ saved: Bool) async throws {
        let secrets = LockableSecrets()
        let a = CollabMac("Ana", relay: relay, secrets: secrets)
        let url = folder("Ana").appending(path: "Launch plan.nexus")
        a.fileURL = url
        let id = a.documentID
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        try CollabMac.write(m, to: url)
        #expect(try a.openFile() == nil)
        await whenSaved(try await a.start()) { $0.outbox.isEmpty }
        try a.closeFile()
        try FileManager.default.moveItem(at: url, to: folder("Ana").appending(path: "Plan old.nexus"))
        try CollabMac.write(m, to: url)
        let before = try keptOf(a, id)

        secrets.locked = true
        a.relaunch()
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone == nil && a.currentID != id)
        #expect(
            a.controller.toast?.text
                == "The Keychain can’t be read, so this document isn’t in its live session. Open it again to rejoin.")
        if saved { try saveAsTheAppDoes(a) }
        SessionFile.closed(documentID: a.currentID, center: a.center)

        secrets.locked = false
        a.relaunch()
        #expect(try keptOf(a, id) == before)
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone?.documentID == id)
        #expect(SessionFile.answer(.rejoin, a.controller) != nil)
        #expect(a.currentID == id)
        try a.closeFile()
    }

    /// The same for a copy elsewhere when no place is noted: it isn't taken for the session's file, now or
    /// once the Keychain is back.
    @Test func aCopyOpenedWhileTheKeychainCantBeReadIsntTheSessions() async throws {
        let secrets = LockableSecrets()
        let a = CollabMac("Ana", relay: relay, secrets: secrets)
        let url = folder("Ana").appending(path: "Launch plan.nexus")
        a.fileURL = url
        let id = a.documentID
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        try CollabMac.write(m, to: url)
        #expect(try a.openFile() == nil)
        await whenSaved(try await a.start()) { $0.outbox.isEmpty }
        try a.closeFile()
        try FileManager.default.removeItem(at: try #require(a.center.places.file))
        let copy = folder("Ana").appending(path: "Launch plan copy.nexus")
        try FileManager.default.copyItem(at: url, to: copy)
        secrets.locked = true
        a.relaunch()
        a.fileURL = copy
        for _ in 0..<2 {
            #expect(try a.openFile() == nil)
            #expect(a.currentID != id && a.store.collab == nil)
            SessionFile.closed(documentID: a.currentID, center: a.center)
            secrets.locked = false
            a.relaunch()
        }
        a.fileURL = url
        #expect(try a.openFile() != nil)
        try a.closeFile()
    }

    /// An encrypted document in a session is in the Trash, and a plain file with its id is in its place:
    /// it's asked about, wherever the old one is (D877, D889).
    @Test func aPlainFileForAnEncryptedOneInTheTrashIsAskedAbout() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        let url = try #require(a.fileURL)
        let trash = root.appending(path: ".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: trash.appending(path: url.lastPathComponent))
        try plant(a, id)
        for _ in 0..<2 {
            #expect(try a.openFile() == nil)
            let asked = try #require(a.store.passwordGone)
            #expect(asked.documentID == id && asked.lostPassword)
            #expect(a.store.collab == nil && a.center.sessions.isEmpty)
            SessionFile.answer(.later, a.controller)
            try a.closeFile()
            #expect(try keptOf(a, id) == before)
            a.relaunch()
        }
        #expect(try plainCopies(a).isEmpty)
    }

    /// Put off, and saved here since: the next question says that, and not that another device or app saved
    /// the file. One whose id was changed elsewhere still says so.
    @Test(arguments: [false, true]) func theNextQuestionSaysWhatHappened(_ elsewhere: Bool) async throws {
        let (a, _, id, url) = try await closedSession()
        var m = try a.readFile()
        if elsewhere {
            m.manifestExtra["documentID"] = .string("\(id)-new")
        } else {
            try FileManager.default.moveItem(at: url, to: folder("Ana").appending(path: "Plan old.nexus"))
        }
        try CollabMac.write(m, to: url)
        #expect(try a.openFile() == nil)
        SessionFile.answer(.later, a.controller)
        for _ in 0..<2 {
            try saveAsTheAppDoes(a)
            SessionFile.closed(documentID: a.currentID, center: a.center)
            a.relaunch()
            #expect(try a.openFile() == nil)
            let asked = try #require(a.store.passwordGone)
            #expect(asked.explanation.contains("on another device or by another app") == elsewhere)
            #expect(asked.explanation.contains("took the place of the one that was in the session") == !elsewhere)
            SessionFile.answer(.later, a.controller)
        }
        SessionFile.closed(documentID: a.currentID, center: a.center)
    }

    // MARK: The session's file isn't found (slice 6)

    /// The original was renamed, and nothing here says where it went. A copy of it opens: it never joins by
    /// itself, and until the answer nothing is written for the session, whatever is saved.
    @Test(arguments: PasswordGone.Answer.allCases)
    func aCopyOfAFileThatIsntFoundIsAskedAbout(_ answer: PasswordGone.Answer) async throws {
        let (a, b, id, url) = try await closedSession()
        let pricing = try topic(a, "Pricing")
        let before = try keptOf(a, id)
        let renamed = folder("Ana").appending(path: "Renamed.nexus")
        let copy = folder("Ana").appending(path: "Launch plan copy.nexus")
        try FileManager.default.copyItem(at: url, to: copy)
        try FileManager.default.moveItem(at: url, to: renamed)
        try FileManager.default.removeItem(at: try #require(a.center.places.file))
        a.fileURL = copy
        for _ in 0..<2 {
            #expect(try a.openFile() == nil)
            let asked = try #require(a.store.passwordGone)
            #expect(asked.documentID == id && asked.otherID == nil && !asked.lostPassword)
            #expect(asked.title == "This document was in a live session here")
            #expect(asked.explanation.hasPrefix("The file that was in the session can’t be found on this Mac"))
            #expect(a.store.collab == nil && a.center.sessions.isEmpty)
            guard answer == .later else { break }
            SessionFile.answer(.later, a.controller)
            a.rename(pricing, "Pricing (copy)")
            try saveAsTheAppDoes(a)
            SessionFile.closed(documentID: id, center: a.center)
            #expect(try keptOf(a, id) == before)
            a.relaunch()
        }
        switch answer {
        case .later:
            #expect(b.text(pricing) == "Pricing")
            // Collaborate… asks as well, and starts no other session in its place.
            #expect(try a.openFile() == nil)
            a.controller.documentPath = copy.path(percentEncoded: false)
            SessionFile.answer(.later, a.controller)
            a.controller.openCollaborate()
            #expect(a.controller.collabSheet == nil && a.store.passwordGone?.documentID == id)
            SessionFile.closed(documentID: id, center: a.center)
            // The original, back in its place, is in its session, and the copy isn't.
            try FileManager.default.moveItem(at: renamed, to: url)
            a.relaunch()
            #expect(try a.openFile() == nil)
            #expect(a.currentID != id && a.store.passwordGone == nil)
            a.fileURL = url
            #expect(try a.openFile() != nil && a.currentID == id)
            try a.closeFile()
        case .separate:
            SessionFile.answer(.separate, a.controller)
            let own = try #require(a.currentID)
            try saveAsTheAppDoes(a)
            SessionFile.closed(documentID: own, center: a.center)
            #expect(try a.readFile().manifestExtra["documentID"] == .string(own))
            #expect(own != id)
            #expect(try a.openFile() == nil)
            #expect(a.currentID == own && a.store.passwordGone == nil)
            #expect(try keptOf(a, id) == before)
        case .rejoin:
            let s = try #require(SessionFile.answer(.rejoin, a.controller))
            #expect(a.currentID == id && a.store.collab === s)
            a.rename(pricing, "Pricing (copy)")
            await whenChanged(b.store) { b.text(pricing) == "Pricing (copy)" }
            try a.closeFile()
            a.relaunch()
            #expect(try a.openFile() != nil && a.store.passwordGone == nil, "answered")
            try a.closeFile()
        }
    }

    /// The original is in the Trash and a copy is asked about, put off and saved. The original, put back
    /// somewhere else, is still told by its number: it's in its session without a question.
    @Test func theSessionsFileIsKnownWhenItComesBack() async throws {
        let (a, _, id, url) = try await closedSession()
        let copy = folder("Ana").appending(path: "Launch plan copy.nexus")
        try FileManager.default.copyItem(at: url, to: copy)
        let trash = root.appending(path: ".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let trashed = trash.appending(path: "Launch plan.nexus")
        try FileManager.default.moveItem(at: url, to: trashed)
        a.fileURL = copy
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone?.documentID == id)
        SessionFile.answer(.later, a.controller)
        try saveAsTheAppDoes(a)
        SessionFile.closed(documentID: id, center: a.center)
        // Another copy: a second file, and asked about too.
        let second = folder("Ana").appending(path: "Launch plan copy 2.nexus")
        try FileManager.default.copyItem(at: trashed, to: second)
        a.relaunch()
        a.fileURL = second
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone?.documentID == id && a.currentID != id)
        SessionFile.closed(documentID: a.currentID, center: a.center)
        let back = folder("Elsewhere").appending(path: "Plan.nexus")
        try FileManager.default.createDirectory(at: folder("Elsewhere"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: trashed, to: back)
        a.relaunch()
        a.fileURL = back
        #expect(try a.openFile() != nil && a.currentID == id && a.store.passwordGone == nil)
        try a.closeFile()
    }

    // MARK: What the sync library knows (D893)

    /// A sync library whose folder is `folder`, which last synced the document `id` at `path` in it.
    func library(_ folder: URL, _ id: String, at path: String, _ m: CollabMac) throws {
        let sync = root.appending(path: "Sync")
        try FileManager.default.createDirectory(at: sync.appending(path: "lib-1"), withIntermediateDirectories: true)
        let head = HeadRecord(revision: "r1", parents: [], device: "Mac", date: Date(), path: path, files: [:])
        try ShareStore.encoder.encode(["docs": [id: ["head": head]]])
            .write(to: sync.appending(path: "lib-1/state.json"))
        let library = SyncLibrary(
            id: "lib-1", name: "Plans", folder: folder.path(percentEncoded: false), bucket: SyncLibrary.newBucket())
        try ShareStore.encoder.encode([library]).write(to: sync.appending(path: "libraries.json"))
        let syncing = SyncCenter(
            directory: sync, secrets: MemorySecrets(), transport: RelayTransport(relay: relay), prefs: m.prefs,
            networkLog: NetworkLog(file: nil))
        m.center.libraryPlace = { syncing.place(of: $0, near: $1) }
        m.center.inSameLibrary = { a, b in
            syncing.library(containing: a) != nil
                && syncing.library(containing: a)?.id == syncing.library(containing: b)?.id
        }
    }

    enum Recorded: CaseIterable { case notFound, there, inTheLibrary }

    /// Someone puts a file with the id of a session's document into a sync library. The library learns the id
    /// from the file, so it says nothing about a session whose own file was never in it: while that one isn't
    /// found it's asked about, and while it's there this is a second file, at every opening. When the
    /// session's file was in the library, the library knows where it went.
    @Test(arguments: Recorded.allCases)
    func theLibrarysWordCountsForItsOwnFilesOnly(_ recorded: Recorded) async throws {
        let (a, _, id, url) = try await closedSession()
        let before = try keptOf(a, id)
        let plans = recorded == .inTheLibrary ? folder("Ana") : folder("Plans")
        let planted = plans.appending(path: "Planted.nexus")
        try CollabMac.write(try a.readFile(), to: planted)
        if recorded != .there { try FileManager.default.removeItem(at: url) }
        a.fileURL = planted
        for _ in 0..<2 {
            a.relaunch()
            try library(plans, id, at: "Planted.nexus", a)
            let session = try a.openFile()
            switch recorded {
            case .notFound:
                #expect(session == nil && a.store.passwordGone?.why == .notFound)
                #expect(try keptOf(a, id) == before)
            case .there:
                #expect(session == nil && a.currentID != id && a.store.passwordGone == nil)
                #expect(try keptOf(a, id) == before)
            case .inTheLibrary:
                #expect(session != nil && a.currentID == id && a.store.passwordGone == nil)
            }
            SessionFile.closed(documentID: a.currentID, center: a.center)
        }
    }

    // MARK: The Keychain can't be read (D884)

    /// Collaborate… says that the Keychain can't be read and starts nothing, whether the window's question
    /// is open or not, and so does a start that comes by another way.
    @Test func collaborateStartsNothingWhileTheKeychainCantBeRead() async throws {
        let secrets = LockableSecrets()
        let a = CollabMac("Ana", relay: relay, secrets: secrets)
        let url = folder("Ana").appending(path: "Launch plan.nexus")
        a.fileURL = url
        let id = a.documentID
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        try CollabMac.write(m, to: url)
        #expect(try a.openFile() == nil)
        await whenSaved(try await a.start()) { $0.outbox.isEmpty }
        try a.closeFile()
        let before = try keptOf(a, id)
        // The versions were read already, so only the session's own secret is missed.
        secrets.locked = true
        #expect(try a.openFile() == nil)
        let line = "The Keychain can’t be read, so this document isn’t in its live session. Open it again to rejoin."
        #expect(a.controller.toast?.text == line)
        a.controller.openCollaborate()
        #expect(a.controller.collabSheet == nil && a.store.passwordGone == nil)
        #expect(
            a.controller.toast?.text
                == "The Keychain can’t be read, so a live session can’t start. Try again once it’s unlocked.")
        let store = a.store
        await #expect(throws: CollabCenter.Failure.keychainUnreadable) {
            _ = try await a.center.start(store: store, documentID: id, server: CollabMac.server)
        }
        #expect(a.center.sessions.isEmpty && store.collab == nil)
        secrets.locked = false
        #expect(try keptOf(a, id) == before)
        #expect(try a.openFile() != nil)
        try a.closeFile()
    }

    // MARK: Copies of the file (D896)

    enum CopyMade: CaseIterable { case viewOnly, themeOnBothSides }

    /// The file of a session's document was edited while closed, and holds a chat; this Mac keeps another. The
    /// file's version is written beside it, since the session is view only, or the theme changed on both
    /// sides: with the file's chat and nothing of the kept one, whatever Keep AI chats says. The kept one is as
    /// it was, and the window shows both.
    @Test(arguments: CopyMade.allCases, ["document", "mac", "none"])
    func aCopyOfTheEditedFileHasNoKeptChats(_ made: CopyMade, _ setting: String) async throws {
        let (host, guest) = try await session(canEdit: made != .viewOnly)
        let m = made == .viewOnly ? guest : host
        let pricing = try topic(m, "Pricing")
        if made == .themeOnBothSides {
            m.store.commitDocument("Theme", focus: "c1") { $0.theme = .object(["name": .string("Session")]) }
        }
        await whenSaved(try #require(m.session)) { $0.outbox.isEmpty }
        let id = try #require(m.currentID)
        try m.closeFile(save: made == .viewOnly)
        m.prefs.set("privacy.keepChats", setting)

        let inFile = SecondFileTests.asked("chat1", "B?", "B.")
        let keptHere = SecondFileTests.asked("chat1", "Private A?", "A.")
        var edited = editedFile(try m.readFile(), pricing, "Pricing (agent)")
        edited.chats = [inFile]
        if made == .themeOnBothSides { edited.theme = .object(["name": .string("File")]) }
        let url = try #require(m.fileURL)
        try CollabMac.write(edited, to: url)

        try ChatStore.$testDirectory.withValue(folder("Side").appending(path: "Chats")) {
            ChatStore.save([keptHere], documentID: id, seal: .plain)
            let before = filesUnder(ChatStore.directory)
            #expect(!before.isEmpty)
            // As the app opens it: read, then its window.
            let doc = try m.readFile()
            m.open(.blank())
            SessionFile.read(m.store, doc)
            m.fileBase.read(doc)
            SessionFile.opened(m.controller, documentID: id, fileURL: url, center: m.center)
            #expect(m.store.model.chats.map { $0.messages.map(\.text) } == [["B?", "B."], ["Private A?", "A."]])
            #expect(filesUnder(ChatStore.directory) == before)
        }
        let copy = url.deletingLastPathComponent().appending(path: "Launch plan (edited while closed).nexus")
        let written = try NexusPackage.read(from: copy)
        #expect(written.canvases["c1"]?.nodes[pricing]?.text == "Pricing (agent)")
        #expect(written.chats == [inFile])
        #expect(try SecondFileTests.files(copy).values.allSatisfy { $0.range(of: Data("Private A?".utf8)) == nil })
        SessionFile.closed(documentID: id, center: m.center)
    }
}
