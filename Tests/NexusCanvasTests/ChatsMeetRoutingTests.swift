import Foundation
import NexusAI
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// Where chats that are saved by themselves and merged from the file (OPN-410, OPN-434, OPN-436) meet the AI
/// lock, questions that stay with their canvas (OPN-451, OPN-462) and read-only documents (OPN-297).
extension SecondFileTests {
    enum ComesWith: CaseIterable { case nothing, chat, chatAndMap }

    /// Another device locks the open file to on-device AI, alone or in the same save as a chat or a change to
    /// the map. The apps take the file for what the window knows from then on, so the lock is taken now or
    /// never. One lifted there isn't lifted here (D684), and the window learns of it: the next one counts.
    @Test(arguments: ComesWith.allCases) func aLockSetInTheOpenFileIsTaken(_ with: ComesWith) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([Self.asked("chat1", "A?", "A.")])
        let w = try open(mac, url)
        var edited = 0
        w.store.onEditedOutsideUndo = { edited += 1 }
        #expect(w.store.ai.lock.read() == false)
        let base = try Self.read(url, nil)
        var disk = base
        disk.aiLocalOnly = true
        if with != .nothing { disk.chats.append(Self.asked("chat2", "B?", "B.")) }
        if with == .chatAndMap { disk.canvases["c1"]?.title = "From the iPad" }
        try Self.write(disk, to: url, nil)
        let expected: SessionFile.DiskChange =
            switch with {
            case .nothing: .lock
            case .chat: .chats
            case .chatAndMap: .merged([])
            }
        #expect(try diskChanged(w, since: base) == expected)
        #expect(w.store.model.aiLocalOnly && w.store.ai.lock.read() == true)
        #expect(edited == 1)
        let chats = [["A?", "A."]] + (with == .nothing ? [] : [["B?", "B."]])
        #expect(texts(w) == chats)
        #expect(try diskChanged(w) == .nothing, "said once")

        let locked = try Self.read(url, nil)
        var lifted = locked
        lifted.aiLocalOnly = false
        try Self.write(lifted, to: url, nil)
        #expect(try diskChanged(w, since: locked) == .lock)
        #expect(w.store.ai.lock.read() == true)
        try w.save()
        #expect(try Self.read(url, nil).aiLocalOnly)
        #expect(said(try Self.read(url, nil).chats) == chats)
    }

    /// A question is asked on one canvas and another is shown when its answer comes. Another device's chat takes
    /// its chat's id, before the answer or after it. The answer is in the chat of the canvas it was asked on, is
    /// saved there, and the button that says it came leads to it.
    @Test(arguments: [false, true]) func anAnswerForAnotherCanvasIsSavedInItsChat(_ renamedLater: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([])
        let (w, asked) = try window(mac, url)
        let c = w.harness.controller
        c.addCanvas(Canvas(id: "c2", title: "Two", rootText: "Two"))
        c.switchCanvas(to: "c1")
        c.aiPanelVisible = true
        let engine = WaitingEngine()
        c.ai = engine
        mac.use { c.ask("Q?") }
        c.switchCanvas(to: "c2")
        #expect(c.chats.isEmpty)
        func anotherDevicesChat() throws {
            try rewrite(url) { $0.append(Self.asked("chat1", "B?", "B.")) }
            #expect(try diskChanged(w) == .chats)
        }
        if !renamedLater { try anotherDevicesChat() }
        asked.toSave = 0
        engine.arrive("A.")
        await c.aiTask?.value
        #expect(asked.toSave > 0, "the answer is saved without an edit")
        if renamedLater { try anotherDevicesChat() }
        let mine = try #require(w.store.model.chats.first { $0.messages.first?.text == "Q?" })
        #expect(mine.id != "chat1" && mine.canvas == "c1")
        #expect(mine.messages.map(\.text) == ["Q?", "A."])
        #expect(!c.chats.contains { $0.id == mine.id }, "it didn't follow to the canvas shown")
        #expect(c.aiAnswerWaits == AIAnswerWaiting(canvas: "c1", chat: mine.id))
        c.showAIAnswer()
        #expect(c.canvasID == "c1" && c.currentChat?.id == mine.id)
        try w.save()
        let saved = try Self.read(url, nil).chats
        #expect(saved.first { $0.id == mine.id } == mine)
        #expect(said(saved).contains(["B?", "B."]))
    }

    enum WaitsFor: CaseIterable { case listing, consent }

    /// A question waits for a local server's listing or for the consent sheet, with nothing of it in its chat
    /// yet, when another device's chat on the same canvas takes that chat's id. The question and its late answer
    /// go into the chat it was asked in, once. When another canvas is shown meanwhile nothing is sent, and the
    /// question and the reason go there too.
    @Test(arguments: WaitsFor.allCases, [false, true])
    func aQuestionThatWaitedGoesIntoItsOwnChat(_ wait: WaitsFor, _ leaves: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let r = RoutedCanvas(wait == .listing ? nil : "openai", responses: [.init(text: DocumentAITests.reply)])
        let (c, store) = (r.c, r.h.store)
        r.prefs.set("privacy.keepChats", "document")
        c.addCanvas(Canvas(id: "c2", title: "Two", rootText: "Two"))
        c.switchCanvas(to: "c1")
        c.aiPanelVisible = true
        let own = c.newChat()
        c.updateChat(own) { $0.messages = Self.asked("", "Mine?", "Mine.").messages }
        // Choosing the server asks for its listing at once, and a recorded one may be read before the question
        // is asked, which then has nothing to wait for. This one comes when it's told to, and the server is
        // chosen last, as a listing isn't waited for long.
        let server = HeldTransport()
        if wait == .listing {
            let settings = ProviderSettings(
                prefs: r.prefs, keys: ProviderKeys(store: MemorySecrets()), device: .mac,
                network: { ProviderNetwork(gating: server) { true } })
            settings.setEnabled(true, for: "ollama")
            settings.setModel("plain:latest", for: "ollama")
            try #require(settings.choose("ollama"))
            store.ai.follow(r.prefs) { settings }
        }

        c.ask("Summarize", action: .summarize)
        if wait == .listing { await server.pending() }
        #expect((c.aiConsent != nil) == (wait == .consent))
        #expect(said(store.model.chats) == [["Mine?", "Mine."]], "it waits")
        var disk = store.model
        var theirs = Self.asked(own, "Theirs?", "Theirs.")
        theirs.canvas = "c1"
        disk.chats = [theirs]
        let change = mac.use { SessionFile.diskChanged(store, disk, base: disk, focus: "c1") }
        #expect(change == .chats)
        if leaves {
            c.switchCanvas(to: "c2")
            c.dropStaleConsent()
        }
        switch wait {
        case .listing:
            server.release(#"{"models":[{"name":"plain:latest"}]}"#)
            if !leaves {
                await server.pending()
                server.release(DocumentAITests.reply)
            }
        case .consent: if !leaves { r.send() }
        }
        await r.finish()

        let end = leaves ? AIRoutingTests.unsent : ["Summarize", "Hello"]
        #expect(said(store.model.chats) == [["Theirs?", "Theirs."], ["Mine?", "Mine."] + end])
        let mine = try #require(store.model.chats.last)
        #expect(mine.id != own && mine.canvas == "c1")
        #expect(c.aiConsent == nil)
        let sent = server.sent.filter { !$0.hasSuffix("/api/tags") }.count + r.transport.requests.count
        #expect(sent == (leaves ? 0 : 1))
        if leaves {
            #expect(c.chats.isEmpty, "not with the canvas shown now")
            c.switchCanvas(to: "c1")
        }
        #expect(c.currentChat?.id == mine.id)
        let saved = mac.use { SessionFile.modelForSaving(store, documentID: id, fileURL: nil, prefs: r.prefs) }
        #expect(saved.chats == store.model.chats)
    }

    /// A document whose type didn't load is never saved: what's asked in it is in its window only, wherever chats
    /// are kept, and closing it asks nothing. A change to its file takes no chat out of the window.
    @Test(arguments: ["document", "mac"]) func aQuestionInAReadOnlyDocumentIsntKept(_ setting: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let types = UnloadedTypeDocumentTests()
        defer { try? FileManager.default.removeItem(at: types.root) }
        let mac = mac()
        prefs.set("privacy.keepChats", setting)
        let url = place("Plan.nexus")
        var doc = try types.planWithAFlowchart()
        doc.manifestExtra["documentID"] = .string(id)
        doc.chats = [Self.asked("chat1", "A?", "A.")]
        try Self.write(doc, to: url, nil)
        let base = try Self.read(url, nil)
        var disk = base
        disk.canvases["c1"]?.title = "From the iPad"
        disk.chats.append(Self.asked("chat3", "B?", "B."))
        try DiagramKit.withFailures(try types.brokenFlowchart()) {
            let (w, asked) = try window(mac, url)
            #expect(w.store.readOnlyMessage != nil)
            let before = kept(mac)
            mac.use {
                SessionFile.editChats(w.store, prefs: prefs) { $0.append(Self.asked("chat2", "Q?", "No.")) }
            }
            #expect(texts(w) == [["A?", "A."], ["Q?", "No."]])
            #expect(asked.toSave == 0 && kept(mac) == before)
            w.store.chatsNotKept = 1
            #expect(mac.use { !SessionFile.losesChats(w.store, prefs: prefs) })
            let change = mac.use { SessionFile.diskChanged(w.store, disk, base: base, focus: "c1") }
            #expect(change == .merged([]) && w.store.model.canvases["c1"]?.title == "From the iPad")
            #expect(Set(texts(w)) == [["A?", "A."], ["B?", "B."], ["Q?", "No."]])
            #expect(asked.toSave == 0 && kept(mac) == before)
        }
    }

    /// A chat couldn't be kept on this Mac, and then the document locks: its window shows no chats, so closing it
    /// asks nothing about them (D730, D906).
    @Test func closingALockedDocumentAsksNothingAboutChats() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let key = CollabMac.key()
        let url = try original(mac, key)
        let (w, _) = try window(mac, url, key)
        let chats = mac.kept.appending(path: "Chats")
        try setWritable(chats, false)
        defer { try? setWritable(chats, true) }
        try await inFolders(mac) { await ask(w, "Mine?", "Mine.") }
        try #require(mac.use { SessionFile.losesChats(w.store, prefs: prefs) })
        mac.use { SessionFile.locked(w.store, placeholder: CollabFileTests.lockedPlaceholder, fileURL: url) }
        #expect(w.store.model.chats.isEmpty)
        #expect(mac.use { !SessionFile.losesChats(w.store, prefs: prefs) })
    }
}

extension CollabFileTests {
    /// In a live session, the file on one Mac gains a chat and the AI lock in one save: the lock is that copy's,
    /// and so everyone's (D741).
    @Test func aLockThatComesWithAChatReachesTheSession() async throws {
        let (a, b) = try await unlockedSession()
        try b.saveToDisk()
        let base = try b.readFile()
        var disk = base
        disk.aiLocalOnly = true
        disk.chats.append(SecondFileTests.asked("chat9", "B?", "B."))
        #expect(SessionFile.diskChanged(b.store, disk, base: base, focus: "c1") == .chats)
        try #require(isLocked(b))
        await whenLocked(a.store) { isLocked(a) }
    }

    /// The question about a session's file waits: that session's AI lock counts as on, and isn't written down.
    func isInDoubt(_ m: CollabMac) -> Bool {
        m.store.ai.doubt != nil && m.store.ai.lock.read() == true && !m.store.model.aiLocalOnly
    }

    /// The session's file has another id, given elsewhere, and Ben has locked the document meanwhile. Until the
    /// answer the lock is in doubt. Back in the session it counts as locked at once, and then has Ben's (D878).
    @Test func rejoiningWithAnotherIdTakesTheSessionsAILock() async throws {
        let (a, b) = try await unlockedSession()
        let id = try #require(a.currentID)
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        try a.closeFile()
        try #require(b.store.setAILocalOnly(true))
        var m = try a.readFile()
        m.manifestExtra["documentID"] = .string("\(id)-new")
        try CollabMac.write(m, to: try #require(a.fileURL))
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone?.why == .changedElsewhere)
        #expect(isInDoubt(a))
        #expect(SessionFile.answer(.rejoin, a.controller) != nil)
        #expect(a.store.ai.lock.read() == true, "unlocked before it had caught up")
        await whenLocked(a.store) { isLocked(a) }
        #expect(a.currentID == id)
        try a.closeFile()
    }
}
