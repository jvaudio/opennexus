import AppKit
import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-432, OPN-434, OPN-436, OPN-437: a chat stays where the setting said when it was made, is saved without
/// an edit to the map, stays in the file when it can't be kept here, and goes when it's cleared elsewhere.
/// Asked and answered through the panel, and read back from the disk.
extension SecondFileTests {
    /// How often a window asked to be saved.
    final class Asked { var toSave = 0 }

    /// A window whose panel follows this Mac's settings, and that counts what the app would save for.
    func window(_ mac: Mac, _ url: URL, _ key: PackageCrypto.Key? = nil) throws -> (Window, Asked) {
        let w = try open(mac, url, key)
        w.harness.controller.prefs = prefs
        let asked = Asked()
        w.store.onNeedsSave = { asked.toSave += 1 }
        return (w, asked)
    }

    func ask(_ w: Window, _ question: String, _ answer: String) async {
        let engine = WaitingEngine()
        let c = w.harness.controller
        c.ai = engine
        w.mac.use { c.ask(question) }
        engine.arrive(answer)
        // The task has the values this one has.
        await c.aiTask?.value
    }

    /// The panel, in a test's folders.
    func inFolders(_ mac: Mac, _ body: () async throws -> Void) async throws {
        try await ChatStore.$testDirectory.withValue(mac.kept.appending(path: "Chats")) {
            try await SnapshotStore.$testBase.withValue(mac.kept) { try await body() }
        }
    }

    func setWritable(_ folder: URL, _ on: Bool) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: on ? 0o755 : 0o555], ofItemAtPath: folder.path)
    }

    // MARK: The setting changes (OPN-432)

    enum MadeHere: CaseIterable { case newChat, answeredLater, inTheFilesChat, closed }

    /// Chats are kept on this Mac, and the file holds one. One is made here, or the file's goes on, and nothing
    /// is saved; then the setting says "In the document". What was made here stays here, with the document open
    /// or closed meanwhile, and the panel says so at once, until the person adds it to the document (D896).
    @Test(arguments: MadeHere.allCases)
    func aChatMadeUnderThisMacStaysHere(_ made: MadeHere) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let inFile = [Self.asked("chat1", "B?", "B.")]
        let url = try file(inFile)
        var (w, _) = try window(mac, url)
        let c = w.harness.controller
        try await inFolders(mac) {
            if made != .inTheFilesChat { c.newChat() }
            if made == .answeredLater {
                let engine = WaitingEngine()
                c.ai = engine
                c.ask("Private A?")
                prefs.set("privacy.keepChats", "document")
                engine.arrive("Private answer")
                await c.aiTask?.value
            } else {
                await ask(w, "Private A?", "Private answer")
                #expect(!c.keepsChatsApart, "all chats are kept here")
                prefs.set("privacy.keepChats", "document")
            }
        }
        if made == .closed { (w, _) = try window(mac, url) }
        #expect(w.harness.controller.keepsChatsApart, "said at once")
        let mine = (made == .inTheFilesChat ? ["B?", "B."] : []) + ["Private A?", "Private answer"]
        #expect(texts(w).contains(mine))
        for n in 1...2 {
            edit(w, "Edit \(n)")
            try w.save()
            #expect(try !holds(url, "Private"))
            #expect(said(try Self.read(url, nil).chats) == [["B?", "B."]])
            #expect(said(keptHere(mac)).contains(mine))
        }
        w.harness.controller.addKeptChatsToDocument()
        #expect(!w.harness.controller.keepsChatsApart)
        try w.save()
        #expect(said(try Self.read(url, nil).chats).contains(mine))
    }

    /// The other way: chats go into the document, one is made, and the setting says "This Mac". The next one
    /// stays here, also when the setting is changed back, with a save in between or not.
    @Test(arguments: [false, true]) func theSettingChangedBackKeepsTheNextChatHere(_ saved: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([Self.asked("chat1", "B?", "B.")])
        prefs.set("privacy.keepChats", "document")
        let (w, _) = try window(mac, url)
        let c = w.harness.controller
        try await inFolders(mac) {
            c.newChat()
            await ask(w, "Open?", "Yes.")
            prefs.set("privacy.keepChats", "mac")
            c.newChat()
            await ask(w, "Private A?", "Private answer")
            if saved {
                try w.save()
                #expect(try Self.read(url, nil).chats.isEmpty, "all are kept here")
                #expect(said(keptHere(mac)) == [["B?", "B."], ["Open?", "Yes."], ["Private A?", "Private answer"]])
            }
            prefs.set("privacy.keepChats", "document")
        }
        #expect(c.keepsChatsApart)
        try w.save()
        #expect(try !holds(url, "Private"))
        #expect(said(try Self.read(url, nil).chats) == [["B?", "B."], ["Open?", "Yes."]])
        #expect(said(keptHere(mac)).contains(["Private A?", "Private answer"]))
    }

    /// A file without chats is as the released app has it (OPN-420), also with the document open: what was made
    /// under "This Mac" goes into it with the next save. Changing the setting saves nothing by itself, and
    /// once another device has put a chat into the file, the one made here stays here.
    @Test(arguments: [false, true]) func aFileWithoutChatsTakesTheOpenWindowsAsBefore(_ gainsOne: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([])
        let (w, asked) = try window(mac, url)
        try await inFolders(mac) { await ask(w, "Private A?", "Private answer") }
        prefs.set("privacy.keepChats", "document")
        #expect(asked.toSave == 0 && !w.harness.controller.keepsChatsApart)
        if gainsOne {
            try rewrite(url) { $0 = [Self.asked("chat1", "B?", "B.")] }
            try diskChanged(w)
            #expect(w.harness.controller.keepsChatsApart)
        }
        try w.save()
        #expect(try holds(url, "Private A?") == !gainsOne)
    }

    // MARK: A chat is saved without an edit to the map (OPN-434)

    /// With "In the document", a question, and its answer, each make the document one that needs saving, and
    /// put nothing into undo. An empty chat doesn't.
    @Test func askingMakesTheDocumentNeedASave() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([])
        let (w, asked) = try window(mac, url)
        let c = w.harness.controller
        try await inFolders(mac) {
            c.newChat()
            #expect(asked.toSave == 0)
            let engine = WaitingEngine()
            c.ai = engine
            c.ask("Q?")
            #expect(asked.toSave > 0, "the question")
            try w.save()
            #expect(said(try Self.read(url, nil).chats) == [["Q?"]])
            asked.toSave = 0
            engine.arrive("A.")
            await c.aiTask?.value
            #expect(asked.toSave > 0, "the answer")
            try w.save()
        }
        #expect(said(try Self.read(url, nil).chats) == [["Q?", "A."]])
        asked.toSave = 0
        c.setDiscussion(true)
        #expect(asked.toSave == 1)
        #expect(w.harness.undo.stack.undoStack.isEmpty)
        #expect(mac.use { !ChatStore.hasFiles(id) }, "nothing of it is kept here")
    }

    /// With "This Mac", a question and its answer are kept here at once, sealed as the document is, and the
    /// window closes without a save: they're there when it opens again, and the file is as it was.
    @Test(arguments: [false, true]) func aChatKeptHereNeedsNoSave(_ password: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = password ? CollabMac.key() : nil
        let url = try file([Self.asked("chat1", "B?", "B.")], key)
        let before = try Self.files(url)
        let (w, asked) = try window(mac, url, key)
        let mine = ["What about \(Self.marker)?", "Sold."]
        try await inFolders(mac) {
            w.harness.controller.newChat()
            await ask(w, mine[0], mine[1])
        }
        #expect(asked.toSave == 0)
        #expect(said(keptHere(mac, key)) == [mine], "the file's own is in the file")
        #expect(try Self.files(url) == before)
        #expect(texts(try open(mac, url, key)) == [["B?", "B."], mine])
        #expect(leaks(mac).isEmpty == password)
    }

    /// Where a chat can't be kept here by itself yet, it's kept with the document's save, so that's asked for:
    /// in a second file, whose id is the original's until then, and when the chats' folder can't be written.
    @Test(arguments: ["second file", "folder"]) func aChatThatCantBeKeptAtOnceAsksForASave(_ why: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let opened = why == "second file" ? try copy(url, to: "Plan copy.nexus") : url
        let (w, asked) = try window(mac, opened)
        let chats = mac.kept.appending(path: "Chats")
        let before = kept(mac, id)
        if why == "folder" { try setWritable(chats, false) }
        try await inFolders(mac) {
            w.harness.controller.newChat()
            await ask(w, "Mine?", "Mine.")
        }
        try setWritable(chats, true)
        #expect(asked.toSave > 0)
        #expect(kept(mac, id) == before)
        #expect(w.said == (why == "folder" ? [Self.notKept] : []))
        try w.save()
        #expect(texts(try open(mac, opened)).contains(["Mine?", "Mine."]))
    }

    /// The document locks while an answer is arriving: nothing is written for it, and nothing asks for a save.
    @Test(arguments: ["document", "mac"]) func anAnswerForALockedDocumentWritesNothing(_ setting: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", setting)
        let key = CollabMac.key()
        let url = try file([Self.asked("chat1", "B?", "B.")], key)
        let (w, asked) = try window(mac, url, key)
        let c = w.harness.controller
        try await inFolders(mac) {
            let engine = WaitingEngine()
            c.ai = engine
            c.ask("Q?")
            SessionFile.locked(w.store, placeholder: CollabFileTests.lockedPlaceholder, fileURL: url)
            let before = kept(mac)
            asked.toSave = 0
            engine.arrive("A.")
            await c.aiTask?.value
            c.newChat()
            await ask(w, "Of the placeholder?", "No.")
            #expect(asked.toSave == 0 && kept(mac) == before)
        }
    }

    // MARK: The file's own stay in it (OPN-436)

    /// A second file, whose own chats are nowhere else, is saved while nothing can be kept here: they stay in
    /// it. What's kept for the original doesn't get in.
    @Test func aSecondFileKeepsItsOwnChatsWhenTheyCantBeKeptHere() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        try rewrite(duplicate) { $0 = [Self.asked("chat1", "B?", "B.")] }
        let w = try open(mac, duplicate)
        let chats = mac.kept.appending(path: "Chats")
        try setWritable(chats, false)
        try w.save()
        #expect(said(try Self.read(duplicate, nil).chats) == [["B?", "B."]])
        #expect(try !holds(duplicate, Self.marker))
        try setWritable(chats, true)
        try w.save()
        #expect(try Self.read(duplicate, nil).chats.isEmpty)
        #expect(texts(try open(mac, duplicate)).contains(["B?", "B."]))
    }

    /// A document's password is removed while nothing can be kept here: its own chats stay in the file.
    /// Otherwise they're kept here once the file is written, and leave it with the save that asks for.
    @Test(arguments: [false, true]) func aRemovedPasswordLeavesTheFilesChatsInIt(_ writable: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = CollabMac.key()
        let url = try file([Self.asked("chat1", "B?", "B.")], key)
        let (w, asked) = try window(mac, url, key)
        w.store.updateDocument { $0.chats.append(Self.asked("chat2", "Private A?", "A.")) }
        let chats = mac.kept.appending(path: "Chats")
        try setWritable(chats, writable)
        w.setPassword(nil)
        try w.save()
        try setWritable(chats, true)
        #expect(said(try Self.read(url, nil).chats) == [["B?", "B."]])
        #expect(try !holds(url, "Private A?"))
        #expect(w.said.contains(Self.notKept) == !writable)
        #expect(asked.toSave == 1, "to keep them, or to take them out of the file")
        try w.save()
        #expect(try Self.read(url, nil).chats.isEmpty)
        #expect(said(keptHere(mac)) == [["B?", "B."], ["Private A?", "A."]])
    }

    // MARK: Chats cleared on another device (OPN-437, D901)

    /// The file held B and C when it was read. C went on here, and N was made here. Another device clears the
    /// file's chats, or all but add one of its own. B goes from this window too; C and N stay, and are saved.
    @Test(arguments: [false, true]) func aChatClearedElsewhereGoesHere(_ andNew: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([Self.asked("chat1", "B?", "B."), Self.asked("chat2", "C?", "C.")])
        let (w, _) = try window(mac, url)
        let c = w.harness.controller
        try await inFolders(mac) {
            c.selectChat("chat2")
            await ask(w, "And?", "So.")
            c.newChat()
            await ask(w, "N?", "N.")
        }
        try rewrite(url) { $0 = andNew ? [Self.asked("chat1", "E?")] : [] }
        try diskChanged(w)
        let now = (andNew ? [["E?"]] : []) + [["C?", "C.", "And?", "So."], ["N?", "N."]]
        #expect(texts(w) == now)
        try w.save()
        #expect(said(try Self.read(url, nil).chats) == now)
        #expect(try !holds(url, "B?"))
        #expect(texts(try open(mac, url)) == now)
    }

    /// The panel shows the chat that's cleared elsewhere. It's empty then, and what the person asks next begins
    /// a chat, and doesn't go into another.
    @Test func theChatInThePanelIsEmptyOnceItsCleared() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([Self.asked("chat1", "B?", "B."), Self.asked("chat2", "C?", "C.")])
        let (w, _) = try window(mac, url)
        let c = w.harness.controller
        c.aiPanelVisible = true
        c.selectChat("chat1")
        try rewrite(url) { $0.removeFirst() }
        try diskChanged(w)
        #expect(c.currentChat?.messages.isEmpty == true)
        try await inFolders(mac) { await ask(w, "Next?", "Yes.") }
        #expect(Set(texts(w)) == [["C?", "C."], ["Next?", "Yes."]])
        try w.save()
        #expect(try !holds(url, "B?"))
    }

    /// A chat kept on this Mac was put into the document, and is cleared there. The one kept here is this Mac's:
    /// it's still shown, and doesn't go back into the file unasked.
    @Test func aClearedChatThatsKeptHereStaysHere() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try keptEarlier(mac)
        let (first, _) = try window(mac, url)
        first.harness.controller.addKeptChatsToDocument()
        try first.save()
        let before = kept(mac, id)
        let (w, _) = try window(mac, url)
        #expect(w.store.heldChats.isEmpty)
        try rewrite(url) { $0 = [] }
        try diskChanged(w)
        #expect(texts(w) == [["Private A?", "A."]])
        #expect(w.harness.controller.keepsChatsApart)
        try w.save()
        #expect(try Self.read(url, nil).chats.isEmpty)
        #expect(kept(mac, id) == before)
    }

    /// The chats are cleared here while another device goes on with one of them and saves. That one is back, with
    /// all that was said (D891). The other, which nobody went on with, stays cleared.
    @Test func clearingHereLeavesWhatWentOnElsewhere() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([Self.asked("chat1", "B?", "B."), Self.asked("chat2", "C?", "C.")])
        let (w, _) = try window(mac, url)
        w.store.updateDocument { $0.chats = [] }
        try rewrite(url) { $0[0] = Self.asked("chat1", "B?", "B.", "And?", "So.") }
        try diskChanged(w)
        #expect(texts(w) == [["B?", "B.", "And?", "So."]])
        try w.save()
        #expect(said(try Self.read(url, nil).chats) == [["B?", "B.", "And?", "So."]])
    }

    /// A chat saved from this window, that no other device is known to have seen: another one's save without it
    /// doesn't say that it was cleared, so it stays (D901: what the file held when it was last read).
    @Test func aChatOnlySavedHereIsntTakenForCleared() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([Self.asked("chat1", "B?", "B.")])
        let (w, _) = try window(mac, url)
        w.store.updateDocument { $0.chats.append(Self.asked("chat2", "N?", "N.")) }
        try w.save()
        try rewrite(url) { $0.removeLast() }
        try diskChanged(w)
        #expect(texts(w) == [["B?", "B."], ["N?", "N."]])
        // It's written again, and read back: now the file is known to hold it.
        try w.save()
        try diskChanged(w)
        try rewrite(url) { $0.removeLast() }
        try diskChanged(w)
        #expect(texts(w) == [["B?", "B."]])
    }

    // MARK: A file sealed with another key

    /// The open document's file is replaced by one with another password. It's passed over whole: nothing is
    /// merged, the window has what it had, and no remembered password is tried (D788, D790).
    @Test func aChangedFileWithAnotherKeyIsPassedOver() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let (key, other) = (CollabMac.key(), CollabMac.key("Battery staple"))
        let url = try file([Self.asked("chat1", "B?", "B.")], key)
        let (w, asked) = try window(mac, url, key)
        w.store.updateDocument { $0.chats.append(Self.asked("chat2", "N?")) }
        var m = try Self.read(url, key)
        m.canvases["c1"]?.title = "Sealed elsewhere"
        m.chats = [Self.asked("chat1", "E?")]
        try Self.write(m, to: url, other)
        let secrets = AskedSecrets()
        secrets.setSecret(Data("Battery staple".utf8), other.info.keychainAccount)
        let before = w.store.model
        RememberedPasswords.$current.withValue(.init(secrets: secrets)) {
            #expect(SessionFile.changedFile(w.store, at: url) == nil)
        }
        #expect(secrets.asked == 0)
        #expect(w.store.model == before && asked.toSave == 0)
        #expect(w.store.fileSeal.key?.info == key.info)
        // The same file with the window's own key is read.
        try Self.write(m, to: url, key)
        #expect(SessionFile.changedFile(w.store, at: url)?.chats == m.chats)
    }
}

/// A Keychain that counts how often it's asked for something.
final class AskedSecrets: SecretStore, @unchecked Sendable {
    private let items = MemorySecrets()
    private let lock = NSLock()
    private var count = 0
    var asked: Int { lock.withLock { count } }
    func secret(_ account: String) -> Data? {
        lock.withLock { count += 1 }
        return items.secret(account)
    }
    func lookUp(_ account: String) -> SecretLookup {
        lock.withLock { count += 1 }
        return items.lookUp(account)
    }
    func setSecret(_ data: Data, _ account: String) { items.setSecret(data, account) }
    func updateSecret(_ data: Data, _ account: String) -> Bool { items.updateSecret(data, account) }
    func deleteSecret(_ account: String) { items.deleteSecret(account) }
}

extension CollabFileTests {
    /// A view-only window's chats are its own: asking makes the document need a save, and nothing goes to the
    /// session, or is refused.
    @Test func askingInAViewOnlySessionIsSavedHere() async throws {
        let (_, v) = try await session(canEdit: false)
        let s = try #require(v.session)
        v.prefs.set("privacy.keepChats", "document")
        var toSave = 0
        v.store.onNeedsSave = { toSave += 1 }
        let map = v.store.model.canvases
        let engine = WaitingEngine()
        v.controller.ai = engine
        v.controller.ask("Q?")
        engine.arrive("A.")
        await v.controller.aiTask?.value
        #expect(toSave > 0 && s.refusal == nil)
        #expect(v.store.model.canvases == map && s.client.saved.outbox.isEmpty)
        try saveAsTheAppDoes(v)
        #expect(try v.readFile().chats.map { $0.messages.map(\.text) } == [["Q?", "A."]])
        SessionFile.closed(documentID: v.currentID, center: v.center)
    }
}

extension NewCopyTests {
    /// Through AppKit, with the window's wiring: asking makes the Mac's document edited, with nothing to undo,
    /// and its autosave, which is also what closing it does, writes the chat.
    @Test func askingMakesTheMacsDocumentEdited() async throws {
        try await inFolder {
            CopiedDocument.prefs.set("privacy.keepChats", "document")
            let doc = try original()
            defer { doc.close() }
            let c = CanvasController(store: doc.store)
            c.prefs = CopiedDocument.prefs
            doc.store.onNeedsSave = { [weak doc] in doc?.updateChangeCount(.changeDone) }
            #expect(!doc.isDocumentEdited)
            let engine = WaitingEngine()
            c.ai = engine
            c.newChat()
            c.ask("Q?")
            engine.arrive("A.")
            await c.aiTask?.value
            #expect(doc.isDocumentEdited && doc.undoManager?.canUndo != true)
            let failed: (any Error)? = await withCheckedContinuation { done in
                doc.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
            }
            #expect(failed == nil && !doc.isDocumentEdited)
            let url = try #require(doc.fileURL)
            #expect(try NexusPackage.read(from: url).chats.contains { $0.messages.map(\.text) == ["Q?", "A."] })
        }
    }
}
