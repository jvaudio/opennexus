import AppKit
import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-432, OPN-434, OPN-436: a chat stays where the setting said when it was made, is saved without
/// an edit to the map, and stays in the file when it can't be kept here.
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

    /// A chat that's renamed or deleted counts as well, under either setting, and undo has nothing of it. Under
    /// "This Mac" a new title is kept at once, and what's deleted goes with the save.
    @Test(arguments: ["document", "mac"]) func aRenamedOrDeletedChatCounts(_ setting: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        prefs.set("privacy.keepChats", setting)
        let (w, asked) = try window(mac, url)
        let kept = setting == "mac"
        mac.use { w.harness.controller.updateChat("One") { $0.messages.append(AIMessage(role: "user", text: "R?")) } }
        #expect(asked.toSave == (kept ? 0 : 1))
        mac.use { w.harness.controller.updateChat("One") { $0.title = "Renamed" } }
        #expect(asked.toSave == (kept ? 0 : 2))
        asked.toSave = 0
        mac.use { SessionFile.editChats(w.store, prefs: prefs) { $0.removeAll { $0.id == "Two" } } }
        #expect(asked.toSave == 1)
        #expect(w.harness.undo.stack.undoStack.isEmpty)
        try w.save()
        #expect(said(kept ? keptHere(mac) : try Self.read(url, nil).chats) == [[Self.marker, "R?"]])
        if !kept { #expect(try Self.read(url, nil).chats.map(\.title) == ["Renamed"]) }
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

    /// The setting says "This Mac" while a save is under way that has a question in it, and the answer comes
    /// before the save ends. The file has the question from then on, so the next save leaves it there, and
    /// what was said under "This Mac" stays out.
    @Test func aQuestionThatASaveWroteStaysInTheFile() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([Self.asked("chat1", "B?", "B.")])
        prefs.set("privacy.keepChats", "document")
        let (w, _) = try window(mac, url)
        let c = w.harness.controller
        try await inFolders(mac) {
            c.newChat()
            let engine = WaitingEngine()
            c.ai = engine
            c.ask("Open?")
            let ticket = SessionFile.willSave(w.store, inPlace: true)
            let doc = SessionFile.modelForSaving(w.store, documentID: w.id ?? "", fileURL: url, prefs: prefs)
            prefs.set("privacy.keepChats", "mac")
            engine.arrive("Private answer")
            await c.aiTask?.value
            try Self.write(doc, to: url, nil)
            SessionFile.wrote(w.store, ok: true, ticket: ticket, fileURL: url, center: mac.center)
        }
        #expect(said(try Self.read(url, nil).chats) == [["B?", "B."], ["Open?"]])
        prefs.set("privacy.keepChats", "document")
        try w.save()
        #expect(said(try Self.read(url, nil).chats) == [["B?", "B."], ["Open?"]])
        #expect(try !holds(url, "Private"))
        #expect(said(keptHere(mac)).contains(["Open?", "Private answer"]))
    }

    enum Answered: CaseIterable { case duringTheSave, afterTheSave, settingUnchanged }

    /// The file holds no chats, and a question is being saved into it when the setting changes to "This Mac". The
    /// answer, before the save lands or after, was made under "This Mac", and the file holds a chat by then: it
    /// stays here when the setting changes back, and the file keeps the question (D896). When the setting never
    /// changed, the answer goes into the file.
    @Test(arguments: Answered.allCases) func anAnswerDuringASaveStaysHere(_ when: Answered) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([])
        prefs.set("privacy.keepChats", "document")
        let (w, _) = try window(mac, url)
        let c = w.harness.controller
        try await inFolders(mac) {
            let engine = WaitingEngine()
            c.ai = engine
            c.ask("Q?")
            let ticket = SessionFile.willSave(w.store, inPlace: true)
            let doc = SessionFile.modelForSaving(w.store, documentID: id, fileURL: url, prefs: prefs)
            try Self.write(doc, to: url, nil)
            @MainActor func lands() {
                SessionFile.wrote(w.store, ok: true, ticket: ticket, fileURL: url, center: mac.center)
            }
            if when != .settingUnchanged { prefs.set("privacy.keepChats", "mac") }
            if when == .afterTheSave { lands() }
            engine.arrive("The answer")
            await c.aiTask?.value
            if when != .afterTheSave { lands() }
        }
        #expect(said(try Self.read(url, nil).chats) == [["Q?"]])
        prefs.set("privacy.keepChats", "document")
        let stays = when != .settingUnchanged
        #expect(c.keepsChatsApart == stays)
        for n in 1...2 {
            edit(w, "Edit \(n)")
            try w.save()
            #expect(said(try Self.read(url, nil).chats) == [stays ? ["Q?"] : ["Q?", "The answer"]])
            #expect(try holds(url, "The answer") == !stays)
        }
        #expect(said(keptHere(mac)) == (stays ? [["Q?", "The answer"]] : []))
        guard stays else { return }
        c.addKeptChatsToDocument()
        try w.save()
        #expect(said(try Self.read(url, nil).chats) == [["Q?", "The answer"]])
    }

    /// The iPad may start a save while another is being written, and it's the first that reaches the file. An
    /// answer made under "This Mac" since then stays here all the same. And what the file holds is what the
    /// later one wrote, whichever is heard of last.
    @Test(arguments: [false, true]) func eachSaveIsHeardOfByItself(_ secondLands: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([])
        prefs.set("privacy.keepChats", "document")
        let (w, _) = try window(mac, url)
        let c = w.harness.controller
        try await inFolders(mac) {
            let engine = WaitingEngine()
            c.ai = engine
            @MainActor func begin() -> (SaveTicket?, DocumentModel) {
                let ticket = SessionFile.willSave(w.store, inPlace: true)
                return (ticket, SessionFile.modelForSaving(w.store, documentID: id, fileURL: url, prefs: prefs))
            }
            @MainActor func ended(_ ticket: SaveTicket?, _ ok: Bool) {
                SessionFile.wrote(w.store, ok: ok, ticket: ticket, fileURL: url, center: mac.center)
            }
            let empty = begin()
            c.ask("Q?")
            let (first, second) = (begin(), begin())
            try Self.write(first.1, to: url, nil)
            if secondLands {
                ended(second.0, true)
                ended(first.0, true)
                ended(empty.0, true)
                #expect(said(w.store.chatsOnDisk ?? []) == [["Q?"]], "the last save's")
            }
            prefs.set("privacy.keepChats", "mac")
            engine.arrive("The answer")
            await c.aiTask?.value
            if !secondLands {
                ended(second.0, false)
                ended(first.0, true)
            }
        }
        prefs.set("privacy.keepChats", "document")
        edit(w, "Edit")
        try w.save()
        #expect(said(try Self.read(url, nil).chats) == [["Q?"]])
        #expect(try !holds(url, "The answer"))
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

    // MARK: Kept chats that can't be read (the review's F1)

    /// The chats kept on this Mac can't be read as the window opens. A question, or a save, doesn't write over
    /// them: the window says that nothing could be kept, and a save is asked for. Once they can be read again
    /// the next save keeps them all, and the window shows them.
    @Test(arguments: [false, true], [false, true])
    func keptChatsThatCantBeReadArentWrittenOver(_ password: Bool, _ asks: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = password ? CollabMac.key() : nil
        let url = try file([], key)
        let earlier = [Self.asked("chat1", "Earlier?", "E."), Self.asked("chat2", "Later?", "L.")]
        mac.use { _ = ChatStore.save(earlier, documentID: id, seal: key.map(FileSeal.key) ?? .plain) }
        let place = mac.use { ChatStore.url(id, key) }
        let before = try Data(contentsOf: place)
        func setReadable(_ on: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: on ? 0o644 : 0o000], ofItemAtPath: place.path)
        }
        try setReadable(false)
        let (w, asked) = try window(mac, url, key)
        #expect(texts(w).isEmpty)
        if asks {
            try await inFolders(mac) { await ask(w, "Mine?", "Mine.") }
            #expect(asked.toSave > 0 && w.said == [Self.notKept])
        } else {
            w.store.updateDocument { $0.chats = [Self.asked("chat1", "Mine?", "Mine.")] }
        }
        w.said = []
        try w.save()
        #expect(w.said == [Self.notKept])
        try setReadable(true)
        #expect(try Data(contentsOf: place) == before, "as they were")
        w.said = []
        try w.save()
        let all: Set<[String]> = [["Earlier?", "E."], ["Later?", "L."], ["Mine?", "Mine."]]
        #expect(Set(said(keptHere(mac, key))) == all && keptHere(mac, key).count == 3)
        #expect(Set(texts(w)) == all && w.said.isEmpty)
    }

    /// Chats are cleared while those kept on this Mac can't be read, nor removed: a later save, when they can
    /// be, brings none back.
    @Test func clearedChatsDontComeBackWithASave() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([], nil)
        mac.use { _ = ChatStore.save([Self.asked("chat1", "Earlier?", "E.")], documentID: id, seal: .plain) }
        let place = mac.use { ChatStore.url(id) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: place.path)
        let w = try open(mac, url)
        SessionFile.clearChats(w.store)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: place.path)
        try w.save()
        #expect(texts(w).isEmpty && keptHere(mac).isEmpty)
        #expect(try Self.read(url, nil).chats.isEmpty)
    }

    /// Nor do those in the file stay there because nothing can be kept on this Mac just then.
    @Test func clearedChatsLeaveTheFile() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([Self.asked("chat1", "B?", "B.")], nil)
        try open(mac, url).save()
        try rewrite(url) { $0 = [Self.asked("chat1", "B?", "B.")] }
        let w = try open(mac, url)
        #expect(!texts(w).isEmpty)
        let chats = mac.kept.appending(path: "Chats")
        try setWritable(chats, false)
        SessionFile.clearChats(w.store)
        try w.save()
        try setWritable(chats, true)
        #expect(try Self.read(url, nil).chats.isEmpty)
    }

    /// Once a save has taken the cleared ones out, the file's own stay in it again: those said since are left
    /// there when nothing can be kept on this Mac. A save that was under way when they were cleared wrote them
    /// once more, so the next one still takes them out.
    @Test(arguments: [false, true]) func chatsSaidAfterAClearStayInTheFile(_ duringASave: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([Self.asked("chat1", "B?", "B.")], nil)
        prefs.set("privacy.keepChats", "document")
        let w = try open(mac, url)
        let new = Self.asked("chat2", "New?", "N.")
        if duringASave {
            let (ticket, made) = mac.use {
                let ticket = SessionFile.willSave(w.store, inPlace: true)
                return (ticket, SessionFile.modelForSaving(w.store, documentID: id, fileURL: url, prefs: prefs))
            }
            SessionFile.clearChats(w.store)
            try Self.write(made, to: url, nil)
            mac.use { SessionFile.wrote(w.store, ok: true, ticket: ticket, fileURL: url, center: mac.center) }
            #expect(said(try Self.read(url, nil).chats) == [["B?", "B."]])
        } else {
            SessionFile.clearChats(w.store)
            w.store.updateDocument { $0.chats = [new] }
            try w.save()
            #expect(said(try Self.read(url, nil).chats) == [["New?", "N."]])
        }
        prefs.set("privacy.keepChats", "mac")
        let chats = mac.kept.appending(path: "Chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        try setWritable(chats, false)
        edit(w, "One")
        try w.save()
        try setWritable(chats, true)
        #expect(said(try Self.read(url, nil).chats) == (duringASave ? [] : [["New?", "N."]]))
    }

    /// The same for a second file, which takes a copy of what's kept for the original with its first save. It
    /// keeps the id it has, and its own chats, until that can be read.
    @Test func aSecondFileWaitsForKeptChatsThatCantBeRead() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let duplicate = try copy(url, to: "Plan copy.nexus")
        try rewrite(duplicate) { $0 = [Self.asked("chat1", "B?", "B.")] }
        let place = mac.use { ChatStore.url(id) }
        let before = try Data(contentsOf: place)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: place.path)
        let w = try open(mac, duplicate)
        try w.save()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: place.path)
        #expect(w.said.contains { $0.hasPrefix("Couldn’t copy this document’s AI chats") })
        #expect(try Self.read(duplicate, nil).manifestExtra["documentID"] == .string(id))
        #expect(said(try Self.read(duplicate, nil).chats) == [["B?", "B."]])
        try w.save()
        let again = try open(mac, duplicate)
        #expect(again.id != id && Set(again.chats) == ["New chat", "One", "Two"])
        #expect(try Data(contentsOf: place) == before)
    }

    /// What's sealed is never copied for a document without a password, so it doesn't matter there that it
    /// can't be read: the plain chats are copied. For one with a password, the copy waits.
    @Test func sealedChatsThatCantBeReadDontHoldUpPlainOnes() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = CollabMac.key()
        try mac.use {
            _ = ChatStore.save([Self.asked("chat1", "Plain?", "P.")], documentID: id, seal: .plain)
            _ = ChatStore.save([Self.asked("chat2", "Sealed?", "S.")], documentID: id, seal: .key(key))
            let sealed = ChatStore.url(id, key)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: sealed.path)
            #expect(ChatStore.take(from: id, to: "plain", open: [key], seal: nil))
            #expect(said(ChatStore.load(documentID: "plain", seal: .plain)) == [["Plain?", "P."]])
            #expect(!ChatStore.take(from: id, to: "sealed", open: [key], seal: key))
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sealed.path)
        }
    }

    // MARK: Closing would lose chats (D906)

    enum Unkept: CaseIterable { case folder, unreadable, secondFile }

    /// A chat that can't be kept here is only in the window, also once the document is saved: closing would lose
    /// it, and it isn't in the file. As soon as it can be kept, asking whether it's lost keeps it.
    @Test(arguments: Unkept.allCases) func aChatThatCantBeKeptIsLostOnClosing(_ why: Unkept) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let opened = why == .secondFile ? try copy(url, to: "Plan copy.nexus") : url
        let (w, _) = try window(mac, opened)
        func loses() -> Bool { mac.use { SessionFile.losesChats(w.store, prefs: prefs) } }
        #expect(!loses())
        let place = why == .folder ? mac.kept.appending(path: "Chats") : mac.use { ChatStore.url(id) }
        func setUsable(_ on: Bool) throws {
            let mode = why == .folder ? (on ? 0o755 : 0o555) : (on ? 0o644 : 0o000)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: place.path)
        }
        try setUsable(false)
        try await inFolders(mac) {
            w.harness.controller.newChat()
            await ask(w, "Mine?", "Mine.")
        }
        try w.save()
        #expect(loses())
        #expect(try !holds(opened, "Mine?"), "never without being asked")
        prefs.set("privacy.keepChats", "none")
        #expect(!loses(), "none are to be kept")
        prefs.set("privacy.keepChats", "mac")
        try setUsable(true)
        // A second file is kept under its own id, which a save gives it.
        if why == .secondFile { try w.save() }
        #expect(!loses())
        #expect(texts(try open(mac, opened)).contains(["Mine?", "Mine."]))
    }

    /// What's in the file, or kept here, isn't lost, whatever failed before; nor is an empty chat.
    @Test func chatsThatAreSomewhereArentLost() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let (w, _) = try window(mac, url)
        let chats = mac.kept.appending(path: "Chats")
        try setWritable(chats, false)
        try await inFolders(mac) { w.harness.controller.newChat() }
        try w.save()
        #expect(mac.use { !SessionFile.losesChats(w.store, prefs: prefs) }, "nothing was said in it")
        prefs.set("privacy.keepChats", "document")
        try await inFolders(mac) { await ask(w, "Open?", "Yes.") }
        try w.save()
        try setWritable(chats, true)
        #expect(mac.use { !SessionFile.losesChats(w.store, prefs: prefs) })
    }

    /// A question asked under "In the document", and the setting says "This Mac" before it's saved: the save can't
    /// keep it. Closing would lose it, however often the person is asked and keeps the document open, also
    /// when another chat could be kept meanwhile. Once it can be kept, it is.
    @Test(arguments: [false, true]) func aChatAskedBeforeTheSettingIsLostEachTime(_ another: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([])
        prefs.set("privacy.keepChats", "document")
        let (w, _) = try window(mac, url)
        let chats = mac.kept.appending(path: "Chats")
        try setWritable(chats, false)
        func loses() -> Bool { mac.use { SessionFile.losesChats(w.store, prefs: prefs) } }
        try await inFolders(mac) { await ask(w, "Mine?", "Mine.") }
        prefs.set("privacy.keepChats", "mac")
        try w.save()
        #expect(try Self.read(url, nil).chats.isEmpty)
        if !another {
            for n in 1...3 { #expect(SessionFile.mayLoseChats(w.store) && loses(), "closing \(n)") }
        }
        try setWritable(chats, true)
        if another {
            try await inFolders(mac) {
                w.harness.controller.newChat()
                await ask(w, "Later?", "L.")
            }
            #expect(said(keptHere(mac)) == [["Later?", "L."]])
            #expect(SessionFile.mayLoseChats(w.store), "the first is still nowhere")
        }
        #expect(!loses() && !SessionFile.mayLoseChats(w.store))
        #expect(
            Set(said(keptHere(mac))) == (another ? [["Mine?", "Mine."], ["Later?", "L."]] : [["Mine?", "Mine."]]))
        #expect(try Self.read(url, nil).chats.isEmpty, "never put into the file unasked")
    }

    /// While a save is under way, another device's change gives a chat that stays here the id of another one that
    /// the save wrote. The file's part of it isn't taken for that one: the next save writes each chat once.
    @Test func aHeldChatIsntTakenForAnotherWithItsId() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let b = Self.asked("chat1", "B?", "B.")
        let url = try file([b, Self.asked("chat2", "P?", "P.")])
        mac.use { _ = ChatStore.save([Self.asked("chat2", "P?", "P.", "Hidden?")], documentID: id, seal: .plain) }
        prefs.set("privacy.keepChats", "document")
        let (w, _) = try window(mac, url)
        #expect(Array(w.store.heldChats.keys) == ["chat2"])
        w.store.updateDocument { $0.chats.append(Self.asked("chat3", "X?", "X.")) }
        let (ticket, made) = mac.use {
            let ticket = SessionFile.willSave(w.store, inPlace: true)
            return (ticket, SessionFile.modelForSaving(w.store, documentID: id, fileURL: url, prefs: prefs))
        }
        try rewrite(url) { $0 = [b, Self.asked("chat3", "P?", "P.")] }
        try diskChanged(w)
        #expect(Array(w.store.heldChats.keys) == ["chat3"])
        try Self.write(made, to: url, nil)
        mac.use { SessionFile.wrote(w.store, ok: true, ticket: ticket, fileURL: url, center: mac.center) }
        edit(w, "One")
        try w.save()
        let chats = said(try Self.read(url, nil).chats)
        #expect(chats.count == 3 && Set(chats) == [["B?", "B."], ["P?", "P."], ["X?", "X."]])
        #expect(try !holds(url, "Hidden?"))
    }

    // MARK: A chat that's gone from the file (D904)

    /// Another device saves the file without a chat that it held: it never had it, or keeps its chats elsewhere.
    /// That doesn't say that anyone cleared it, so it stays in the window, and the next save writes it.
    @Test(arguments: [false, true]) func aChatGoneFromTheFileStaysInTheWindow(_ andNew: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([Self.asked("chat1", "B?", "B.")])
        let (w, _) = try window(mac, url)
        // Read back as well: that this window knows the file to hold it changes nothing.
        try w.save()
        try diskChanged(w)
        try rewrite(url) { $0 = andNew ? [Self.asked("chat2", "E?")] : [] }
        try diskChanged(w)
        let now = (andNew ? [["E?"]] : []) + [["B?", "B."]]
        #expect(texts(w) == now)
        try w.save()
        #expect(said(try Self.read(url, nil).chats) == now)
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
    /// Through AppKit: a document whose chat can't be kept here asks before it closes, and closes only if the
    /// person says so. Once the chat can be kept it closes without a question.
    @Test func closingAsksWhenAChatWouldBeLost() async throws {
        try await inFolder {
            let doc = try original()
            defer { doc.close() }
            #expect(await doc.mayClose() && CopiedDocument.asked == 0)
            let c = CanvasController(store: doc.store)
            c.prefs = CopiedDocument.prefs
            doc.store.onNeedsSave = { [weak doc] in doc?.updateChangeCount(.changeDone) }
            let folder = root.appending(path: "Chats")
            func setWritable(_ on: Bool) throws {
                try FileManager.default.setAttributes(
                    [.posixPermissions: on ? 0o755 : 0o555], ofItemAtPath: folder.path)
            }
            try setWritable(false)
            defer { try? setWritable(true) }
            let engine = WaitingEngine()
            c.ai = engine
            c.newChat()
            c.ask("Q?")
            engine.arrive("A.")
            await c.aiTask?.value
            let failed: (any Error)? = await withCheckedContinuation { done in
                doc.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
            }
            #expect(failed == nil && !doc.isDocumentEdited, "it's saved, so AppKit has nothing to ask")
            #expect(await !doc.mayClose() && CopiedDocument.asked == 1, "Keep Open")
            CopiedDocument.losesChats = true
            #expect(await doc.mayClose() && CopiedDocument.asked == 2, "Close Anyway")
            let url = try #require(doc.fileURL)
            #expect(try NexusPackage.read(from: url).chats.isEmpty)
            try setWritable(true)
            #expect(await doc.mayClose() && CopiedDocument.asked == 2, "kept now")
            #expect(ChatStore.load(documentID: id, seal: .plain).contains { $0.messages.map(\.text) == ["Q?", "A."] })
        }
    }

    /// The chat was asked under "In the document", and the setting changed before the save. Keep Open doesn't settle
    /// it: the next closing asks again, and so would quitting, which asks these two questions of each document.
    @Test func closingAsksEachTimeWhileAChatWouldBeLost() async throws {
        try await inFolder {
            CopiedDocument.prefs.set("privacy.keepChats", "document")
            let doc = try original()
            defer { doc.close() }
            let c = CanvasController(store: doc.store)
            c.prefs = CopiedDocument.prefs
            let folder = root.appending(path: "Chats")
            func setWritable(_ on: Bool) throws {
                try FileManager.default.setAttributes(
                    [.posixPermissions: on ? 0o755 : 0o555], ofItemAtPath: folder.path)
            }
            try setWritable(false)
            defer { try? setWritable(true) }
            let engine = WaitingEngine()
            c.ai = engine
            c.newChat()
            c.ask("Q?")
            engine.arrive("A.")
            await c.aiTask?.value
            // Only now is it edited for AppKit, which would autosave it under the setting before.
            CopiedDocument.prefs.set("privacy.keepChats", "mac")
            doc.updateChangeCount(.changeDone)
            let failed: (any Error)? = await withCheckedContinuation { done in
                doc.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
            }
            #expect(failed == nil)
            for n in 1...3 {
                #expect(await !doc.mayClose() && CopiedDocument.asked == n, "Keep Open \(n)")
                #expect(SessionFile.mayLoseChats(doc.store) && doc.losesChatsOnClosing, "quitting asks")
            }
            try setWritable(true)
            #expect(await doc.mayClose() && CopiedDocument.asked == 3, "kept now")
            #expect(ChatStore.load(documentID: id, seal: .plain).contains { $0.messages.map(\.text) == ["Q?", "A."] })
            #expect(try NexusPackage.read(from: try #require(doc.fileURL)).chats.isEmpty)
        }
    }

    /// Through AppKit, with the window's wiring: asking makes the Mac's document edited, with nothing to undo,
    /// and its autosave, which is also what closing it does, writes the chat.
    @Test func askingMakesTheMacsDocumentEdited() async throws {
        try await inFolder {
            CopiedDocument.prefs.set("privacy.keepChats", "document")
            let doc = try original()
            defer { doc.close() }
            let c = CanvasController(store: doc.store)
            c.prefs = CopiedDocument.prefs
            // Whether it's edited is looked at as each change is made: AppKit may autosave it, which is the
            // point, while the test waits its turn among the others (run 51834854580).
            var edited: [Bool] = []
            doc.store.onNeedsSave = { [weak doc] in
                doc?.updateChangeCount(.changeDone)
                edited.append(doc?.isDocumentEdited == true)
            }
            #expect(!doc.isDocumentEdited)
            let engine = WaitingEngine()
            c.ai = engine
            c.newChat()
            c.ask("Q?")
            #expect(doc.isDocumentEdited && edited == [true], "the question")
            engine.arrive("A.")
            await c.aiTask?.value
            #expect(edited == [true, true] && doc.undoManager?.canUndo != true, "and its answer")
            let failed: (any Error)? = await withCheckedContinuation { done in
                doc.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
            }
            #expect(failed == nil && !doc.isDocumentEdited)
            let url = try #require(doc.fileURL)
            #expect(try NexusPackage.read(from: url).chats.contains { $0.messages.map(\.text) == ["Q?", "A."] })
        }
    }
}
