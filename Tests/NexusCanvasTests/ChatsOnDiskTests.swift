import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// An engine whose one answer arrives when the test says so. Stopped first, it has none.
final class WaitingEngine: AIEngine {
    private let answers = AsyncStream<String>.makeStream()
    var availability: AIAvailability { .ready }

    func arrive(_ text: String) { answers.continuation.yield(text) }

    func prewarm() {}
    func ideas(_ request: AIRequest) -> AsyncThrowingStream<GhostIdea, any Error> { .init { $0.finish() } }
    func text(_ request: AIRequest) -> AsyncThrowingStream<String, any Error> { .init { $0.finish() } }
    func draft(_ request: AIRequest) async throws -> PlanDraft {
        for await text in answers.stream { return PlanDraft(answer: text) }
        throw CancellationError()
    }
}

/// OPN-410, OPN-419, OPN-427: the file of an open document gains chats, a merged chat's canvas, and chats
/// that can't be kept on this Mac. Each device is a store of its own, and the file is read from the disk.
extension SecondFileTests {
    /// The document's file, as another device wrote it, with these chats.
    func file(_ chats: [AIChat], _ key: PackageCrypto.Key? = nil) throws -> URL {
        let url = place("Plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        m.chats = chats
        try Self.write(m, to: url, key)
        return url
    }

    /// Another device saves the file with other chats, and the map as it was.
    func rewrite(_ url: URL, _ key: PackageCrypto.Key? = nil, _ body: (inout [AIChat]) -> Void) throws {
        var m = try Self.read(url, key)
        body(&m.chats)
        try Self.write(m, to: url, key)
    }

    /// The file presenter says that the file changed, as both apps hand it on. `base`: what the window knew
    /// of the map; nil when that didn't change.
    @discardableResult
    func diskChanged(_ w: Window, _ key: PackageCrypto.Key? = nil, since base: DocumentModel? = nil) throws
        -> SessionFile.DiskChange
    {
        let disk = try Self.read(w.url, key)
        return w.mac.use { SessionFile.diskChanged(w.store, disk, base: base ?? disk, focus: "c1") }
    }

    /// An edit of the map, which is what makes the app save.
    func edit(_ w: Window, _ title: String) {
        w.store.commitDocument("Edit", focus: "c1") { $0.canvases["c1"]?.title = title }
    }

    func said(_ chats: [AIChat]) -> [[String]] { chats.map { $0.messages.map(\.text) } }

    func keptHere(_ mac: Mac, _ key: PackageCrypto.Key? = nil) -> [AIChat] {
        mac.use { ChatStore.load(documentID: id, seal: key.map(FileSeal.key) ?? .plain) }
    }

    // MARK: A chat added to the file while it's open (OPN-410)

    /// The map is open on the Mac, and the iPad saves chat B into the same file, alone or with a change to
    /// the map. It's in the Mac's window, and still there after the Mac's save: in the file, or kept on this
    /// Mac when that's where chats are kept.
    @Test(arguments: ["document", "mac"], ["chat", "chat and map", "password"])
    func aChatAddedWhileOpenSurvivesTheSave(_ setting: String, _ what: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let key = what == "password" ? CollabMac.key() : nil
        let (pad, inDocument) = iPad()
        let mac = mac()
        prefs.set("privacy.keepChats", setting)
        let url = try file([Self.asked("chat1", "A?", "A.")], key)
        let base = try Self.read(url, key)
        let w = try open(mac, url, key)
        let p = try Window(pad, url, key, inDocument)
        p.store.updateDocument { $0.chats.append(Self.asked("chat2", "B?", "B.")) }
        if what == "chat and map" { edit(p, "From the iPad") }
        try p.save()
        #expect(try diskChanged(w, key, since: base) == (what == "chat and map" ? .merged([]) : .chats))
        let both = [["A?", "A."], ["B?", "B."]]
        #expect(texts(w) == both)
        #expect(try diskChanged(w, key) == .nothing, "said once")
        edit(w, "From the Mac")
        try w.save()
        #expect(said(try Self.read(url, key).chats) == (setting == "document" ? both : []))
        if setting == "mac" { #expect(said(keptHere(mac, key)) == both) }
        #expect(texts(try open(mac, url, key)) == both)
    }

    /// Chat A is kept on this Mac, and chats go into the document now. The open file, with no chats or with
    /// one, gains chat B, which has A's id. A stays out of the file, as if it had been opened with B in it
    /// (D896), and what's said in it since is kept here. Once the person adds it to the document, another
    /// change on disk doesn't take that back.
    @Test(arguments: [false, true]) func keptChatsStayOutOfAFileThatGainsOne(_ hadOne: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([])
        let first = try open(mac, url)
        first.store.updateDocument { $0.chats = [Self.asked("chat1", "Private A?", "A.")] }
        try first.save()
        if hadOne { try rewrite(url) { $0 = [Self.asked("chat5", "C?", "C.")] } }
        prefs.set("privacy.keepChats", "document")
        let before = kept(mac, id)
        let w = try open(mac, url)
        #expect(w.store.heldChats.count == (hadOne ? 1 : 0))

        try rewrite(url) { $0.append(Self.asked("chat1", "B?", "B.")) }
        try diskChanged(w)
        #expect(texts(w).contains(["B?", "B."]) && texts(w).contains(["Private A?", "A."]))
        #expect(w.store.heldChats.count == 1)
        edit(w, "One")
        try w.save()
        #expect(try !holds(url, "Private A?"))
        #expect(said(try Self.read(url, nil).chats) == (hadOne ? [["C?", "C."]] : []) + [["B?", "B."]])
        #expect(kept(mac, id) == before)

        w.store.updateDocument { d in
            let i = d.chats.firstIndex { $0.messages[0].text == "Private A?" }
            if let i { d.chats[i].messages.append(AIMessage(role: "user", text: "Private more?")) }
        }
        try rewrite(url) { $0.append(Self.asked("chat6", "D?")) }
        try diskChanged(w)
        edit(w, "Two")
        try w.save()
        #expect(try !holds(url, "Private"))
        #expect(said(keptHere(mac)) == [["Private A?", "A.", "Private more?"]])
        #expect(keptHere(mac).map(\.id) == ["chat1"], "the chat it was")

        w.harness.controller.addKeptChatsToDocument()
        try rewrite(url) { $0.append(Self.asked("chat7", "E?")) }
        try diskChanged(w)
        #expect(w.store.heldChats.isEmpty)
        try w.save()
        #expect(try holds(url, "Private more?") && holds(url, "D?") && holds(url, "E?"))
    }

    /// The person is in a chat, with something said in it or only the field open, when the file gains another
    /// with the same id. The panel stays on theirs, their next question and its answer go into it, and the
    /// save has both.
    @Test(arguments: [false, true]) func theChatInThePanelStaysTheOneItWas(_ empty: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([])
        let w = try open(mac, url)
        let c = w.harness.controller
        c.aiPanelVisible = true
        let mine = c.newChat()
        let before = empty ? [] : ["Mine?", "Mine."]
        c.updateChat(mine) { $0.messages = Self.asked("", "Mine?", "Mine.").messages.filter { _ in !empty } }
        try rewrite(url) { $0 = [Self.asked("chat1", "B?", "B.")] }
        try diskChanged(w)
        #expect(texts(w).contains(["B?", "B."]))
        #expect(c.currentChat?.messages.map(\.text) == before)

        let engine = WaitingEngine()
        c.ai = engine
        c.ask("And?")
        engine.arrive("So.")
        await c.aiTask?.value
        #expect(c.currentChat?.messages.map(\.text) == before + ["And?", "So."])
        edit(w, "One")
        try w.save()
        let chats = try Self.read(url, nil).chats
        #expect(Set(said(chats)) == [["B?", "B."], before + ["And?", "So."]] && chats.count == 2)
        #expect(Set(chats.map(\.id)).count == 2)
    }

    /// An answer is still arriving when the file changes: another chat has the id, or the same question has
    /// another answer there. The Mac's answer arrives in its own chat, and both are kept (D891). Stopped,
    /// the Mac's says nothing that the file's doesn't, and there's one chat.
    @Test(arguments: ["another chat", "another answer", "stopped"])
    func anAnswerStillArrivingGoesIntoItsOwnChat(_ what: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([])
        let w = try open(mac, url)
        let c = w.harness.controller
        let engine = WaitingEngine()
        c.ai = engine
        c.aiPanelVisible = true
        c.ask("Q?")
        let answering = c.aiTask
        let theirs = what == "another chat" ? ["B?", "B."] : ["Q?", "Theirs."]
        try rewrite(url) { $0 = [Self.asked("chat1", theirs[0], theirs[1])] }
        try diskChanged(w)
        #expect(c.currentChat?.messages.map(\.text) == ["Q?"], "the panel shows the question")
        #expect(texts(w).contains(theirs))
        if what == "stopped" { c.stopAI() } else { engine.arrive("Mine.") }
        await answering?.value
        let now = what == "stopped" ? [theirs] : [theirs, ["Q?", "Mine."]]
        #expect(texts(w) == now)
        #expect(c.currentChat?.messages.map(\.text) == now.last)
        edit(w, "One")
        try w.save()
        #expect(said(try Self.read(url, nil).chats) == now)
    }

    /// The other way the window learns what the file holds: it's read again (Revert To Saved, a version
    /// restored). The file's chat is there and survives the save, the one kept on this Mac stays out of the
    /// file, and an answer that's arriving goes into its own chat, and not into the file's with its id.
    @Test func readingTheFileAgainKeepsItsChatsAndTheAnswerArriving() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([])
        let first = try open(mac, url)
        first.store.updateDocument { $0.chats = [Self.asked("chat1", "Private A?", "A.")] }
        try first.save()
        prefs.set("privacy.keepChats", "document")
        let w = try open(mac, url)
        let c = w.harness.controller
        let engine = WaitingEngine()
        c.ai = engine
        #expect(c.newChat() == "chat2")
        c.ask("Q?")
        try rewrite(url) { $0 = [Self.asked("chat2", "B?", "B.")] }
        let doc = try Self.read(url, nil)
        mac.use { SessionFile.read(w.store, doc, fileURL: url) }
        engine.arrive("Mine.")
        await c.aiTask?.value
        #expect(Set(texts(w)) == [["B?", "B."], ["Private A?", "A."], ["Q?", "Mine."]] && texts(w).count == 3)
        #expect(c.currentChat?.messages.map(\.text) == ["Q?", "Mine."])
        edit(w, "One")
        try w.save()
        #expect(try !holds(url, "Private A?"))
        #expect(Set(said(try Self.read(url, nil).chats)) == [["B?", "B."], ["Q?", "Mine."]])
    }

    /// The panel shows the last chat, and none was chosen. Reading the file again leaves it on that one, which
    /// isn't in the file yet, beside those that are.
    @Test func readingTheFileAgainKeepsThePanelsChat() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([Self.asked("chat1", "A?", "A.")])
        let w = try open(mac, url)
        let c = w.harness.controller
        c.aiPanelVisible = true
        w.store.updateDocument { $0.chats.append(Self.asked("chat2", "Mine?", "Mine.")) }
        #expect(c.activeChat == nil && c.currentChat?.id == "chat2")
        try rewrite(url) { $0.append(Self.asked("chat5", "B?", "B.")) }
        let doc = try Self.read(url, nil)
        mac.use { SessionFile.read(w.store, doc, fileURL: url) }
        #expect(Set(texts(w)) == [["A?", "A."], ["B?", "B."], ["Mine?", "Mine."]])
        #expect(c.currentChat?.messages.map(\.text) == ["Mine?", "Mine."])
    }

    /// What merging says of a window's chats and its file's (`AIChat.merging(window:file:)`).
    @Test func aWindowsChatsAndItsFilesMergeOnce() {
        let (a, b) = (Self.asked("chat1", "A?", "A."), Self.asked("chat1", "B?", "B."))
        let once = AIChat.merging(window: [a], file: [b], canvases: [])
        #expect(once.chats.map(\.id) == ["chat1", "chat2"] && once.chats.map(\.title) == ["New chat", "New chat 2"])
        #expect(once.ids == ["chat1": "chat2"])
        let again = AIChat.merging(window: once.chats, file: once.chats, canvases: [])
        #expect(again.chats == once.chats && again.ids.isEmpty)
        // The file has it under another id: a question and its answer tell, a question alone doesn't.
        var moved = a
        moved.id = "chat4"
        let found = AIChat.merging(window: [a], file: [b, moved], canvases: [])
        #expect(found.chats == [b, moved] && found.ids == ["chat1": "chat4"])
        let (q, other) = (Self.asked("chat1", "Q?"), Self.asked("chat2", "Q?"))
        #expect(AIChat.merging(window: [q], file: [other], canvases: []).chats == [other, q])
        // The window's depth and Discussion hold.
        var deep = a
        (deep.depth, deep.discussion) = (.deep, true)
        #expect(AIChat.merging(window: [deep], file: [a], canvases: []).chats == [deep])
        // While an answer arrives, the chat is the file's only if that has no more in it.
        let more = Self.asked("chat1", "Q?", "Theirs.")
        #expect(AIChat.merging(window: [q], file: [more], canvases: []).chats == [more])
        #expect(AIChat.merging(window: [q], file: [q], canvases: [], answering: ["chat1"]).chats == [q])
        let apart = AIChat.merging(window: [q], file: [more], canvases: [], answering: ["chat1"])
        #expect(apart.chats.map(\.messages) == [more.messages, q.messages] && apart.ids == ["chat1": "chat2"])
    }

    /// A window's chat that the file doesn't have, or has another under its id, is about no canvas that the
    /// document lost, as one that both have isn't: the panel would never show it.
    @Test func aWindowsOwnChatAboutACanvasThatIsGoneHasNone() {
        var (a, b) = (Self.asked("chat1", "A?", "A."), Self.asked("chat2", "B?", "B."))
        (a.canvas, b.canvas) = ("gone", "gone")
        let theirs = Self.asked("chat1", "C?", "C.")
        let lost = AIChat.merging(window: [a, b], file: [theirs], canvases: ["c1"])
        #expect(lost.chats.count == 3 && lost.chats.allSatisfy { $0.canvas == nil })
        (a.canvas, b.canvas) = ("c1", "c1")
        let kept = AIChat.merging(window: [a, b], file: [theirs], canvases: ["c1"])
        #expect(kept.chats.map(\.canvas) == [nil, "c1", "c1"])
    }

    /// A window as the store knows it, with answers on their way.
    final class Follower: ChatFollower {
        var chatsAnswering: Set<String> = []
        var chatInView: String?
        func chatsRenamed(_ ids: [String: String], inView: String?) {
            chatsAnswering = Set(chatsAnswering.map { ids[$0] ?? $0 })
        }
    }

    /// Two windows wait for answers in a chat that was set apart from the file's. The first to arrive leaves it
    /// apart, or the second would come after what the file's went on to say; the last makes them one.
    @Test func aChatStaysApartUntilItsLastAnswerIsThere() {
        var doc = DocumentModel(canvases: [Canvas(id: "c1", title: "Map", type: .mindmap, rootText: "Map")])
        doc.chats = [Self.asked("chat1", "Q?", "A.", "More?", "More."), Self.asked("chat2", "Q?", "A.")]
        let store = DocumentStore(model: doc)
        let other = Follower()
        store.follow(other)
        other.chatsAnswering = ["chat2"]
        store.answered("chat2")
        #expect(store.model.chats == doc.chats && other.chatsAnswering == ["chat2"])
        other.chatsAnswering = []
        store.answered("chat2")
        #expect(store.model.chats == [doc.chats[0]])
    }

    /// The last answer may be to a question asked since the chat was set apart, so its chat never had another id.
    /// That one makes them one too. Two chats that only began alike, and were never one, stay two.
    @Test(arguments: [true, false]) func aQuestionAskedWhileAChatIsApartIsTheLast(_ setApart: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let w = try open(mac, try file([]))
        let c = w.harness.controller
        let theirs = Self.asked("chat1", "Q?", "A.", "More?", "More.")
        w.store.updateDocument { $0.chats = [theirs, Self.asked("chat2", "Q?", "A.")] }
        let engine = WaitingEngine()
        c.ai = engine
        c.selectChat("chat2")
        c.ask("More?")
        // The answer that was arriving when the chat got its id, in another window.
        if setApart { w.store.answered("chat2") }
        #expect(w.store.model.chats.map(\.id) == ["chat1", "chat2"])
        engine.arrive("More.")
        await c.aiTask?.value
        #expect(w.store.model.chats.map(\.id) == (setApart ? ["chat1"] : ["chat1", "chat2"]))
        #expect(c.currentChat?.messages.map(\.text) == ["Q?", "A.", "More?", "More."])
    }

    /// When they become one, a plan applied in this window stays applied, and its depth and Discussion hold.
    @Test func aPlanStaysAppliedWhenAChatIsNoLongerApart() {
        var doc = DocumentModel(canvases: [Canvas(id: "c1", title: "Map", type: .mindmap, rootText: "Map")])
        var mine = Self.asked("chat2", "Q?", "A.")
        mine.messages[1].applied = true
        (mine.depth, mine.discussion) = (.deep, true)
        doc.chats = [Self.asked("chat1", "Q?", "A.", "More?", "More."), mine]
        let store = DocumentStore(model: doc)
        store.answered("chat2")
        let one = store.model.chats
        #expect(one.map(\.id) == ["chat1"] && one.first?.messages.map(\.applied) == [false, true, false, false])
        #expect(one.first?.depth == .deep && one.first?.discussion == true)
    }

    /// Two devices have the file open, and each starts a chat, both "chat1". However often each saves and
    /// hears of the other's save, there are two chats, with the same ids on both.
    @Test func twoDevicesSettleOnTheSameChats() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (pad, inDocument) = iPad()
        let mac = mac()
        prefs.set("privacy.keepChats", "document")
        let url = try file([])
        let w = try open(mac, url)
        let p = try Window(pad, url, nil, inDocument)
        w.store.updateDocument { $0.chats = [Self.asked("chat1", "Mac?", "M.")] }
        p.store.updateDocument { $0.chats = [Self.asked("chat1", "iPad?", "P.")] }
        for _ in 0..<3 {
            try p.save()
            try diskChanged(w)
            try w.save()
            try diskChanged(p)
        }
        let chats = try Self.read(url, nil).chats
        #expect(said(chats) == [["iPad?", "P."], ["Mac?", "M."]] && chats.map(\.id) == ["chat1", "chat2"])
        #expect(w.store.model.chats == chats && p.store.model.chats == chats)
    }

    // MARK: The canvas a merged chat is about (OPN-419)

    /// The file and this Mac have the same conversation, about different canvases. The merged chat keeps the
    /// canvas this Mac's names, or has none when the document has no such canvas, whichever went on and
    /// however they meet: on opening, or while the file is open.
    @Test(arguments: ["opening", "open"], [[2, 2], [4, 2], [2, 4]])
    func aMergedChatKeepsItsOwnCanvas(_ when: String, _ said: [Int]) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (here, there) = (said[0], said[1])
        let mac = mac()
        for (mine, theirs) in [("c1", "gone"), ("gone", "c1")] as [(CanvasID, CanvasID)] {
            func chat(_ n: Int, _ canvas: CanvasID) -> AIChat {
                var c = Self.asked("chat1", "A?", "A.", "And?", "So.")
                c.messages = Array(c.messages.prefix(n))
                c.canvas = canvas
                return c
            }
            let url = try file(when == "opening" ? [chat(there, theirs)] : [])
            mac.use { _ = ChatStore.save([chat(here, mine)], documentID: id, seal: .plain) }
            let w = try open(mac, url)
            if when == "open" {
                try rewrite(url) { $0 = [chat(there, theirs)] }
                try diskChanged(w)
            }
            let shown = w.store.model.chats
            #expect(shown.count == 1 && shown.first?.messages.count == max(here, there))
            #expect(shown.first?.canvas == (mine == "c1" ? "c1" : nil))
            #expect(w.harness.controller.chats.count == 1, "it's in the panel")
        }
    }

    /// A chat that only this Mac has, about a canvas that was deleted elsewhere: it has none, so the panel
    /// shows it. Opening and saving leaves what's kept as it is.
    @Test func aKeptChatAboutACanvasThatIsGoneHasNone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([Self.asked("chat1", "B?", "B.")])
        var gone = Self.asked("chat2", "A?", "A.")
        gone.canvas = "gone"
        mac.use { _ = ChatStore.save([gone], documentID: id, seal: .plain) }
        prefs.set("privacy.keepChats", "document")
        let w = try open(mac, url)
        #expect(w.store.model.chats.map(\.canvas) == [nil, nil] && w.harness.controller.chats.count == 2)
        try w.save()
        #expect(keptHere(mac) == [gone])
    }

    // MARK: Chats that can't be kept here (OPN-427)

    static let notKept = "Couldn’t keep this document’s AI chats on this Mac · the next save tries again"

    /// The chats kept on this Mac can't be written. The window says so once for each save, they stay out of
    /// the file, and the file's own chats stay in it, since they're nowhere else. The next save keeps them.
    @Test func aFailedWriteOfTheChatsIsSaidAndTriedAgain() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try file([Self.asked("chat1", "B?", "B.")])
        let w = try open(mac, url)
        w.store.updateDocument { $0.chats.append(Self.asked("chat2", "Private A?", "A.")) }
        let chats = mac.kept.appending(path: "Chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: chats.path)
        for n in 1...2 {
            try w.save()
            #expect(w.said == Array(repeating: Self.notKept, count: n))
            #expect(try !holds(url, "Private A?"))
            #expect(said(try Self.read(url, nil).chats) == [["B?", "B."]])
            #expect(keptHere(mac).isEmpty)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chats.path)
        try w.save()
        #expect(w.said.count == 2)
        #expect(said(keptHere(mac)) == [["B?", "B."], ["Private A?", "A."]])
        #expect(try Self.read(url, nil).chats.isEmpty)
    }

    /// The same for a chat that stays here while the others go into the document.
    @Test func aFailedWriteOfAKeptChatThatWentOnIsSaidAndTriedAgain() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try keptEarlier(mac)
        let w = try open(mac, url)
        w.store.updateDocument { d in
            let i = d.chats.firstIndex { $0.messages[0].text == "Private A?" }
            if let i { d.chats[i].messages.append(AIMessage(role: "user", text: "Private more?")) }
        }
        let chats = mac.kept.appending(path: "Chats")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: chats.path)
        try w.save()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: chats.path)
        #expect(w.said == [Self.notKept])
        #expect(try !holds(url, "Private"))
        #expect(said(keptHere(mac)) == [["Private A?", "A."]])
        try w.save()
        #expect(w.said.count == 1)
        #expect(try !holds(url, "Private"))
        #expect(said(keptHere(mac)) == [["Private A?", "A.", "Private more?"]])
    }
}

extension CollabFileTests {
    enum Learned: CaseIterable { case changedWhileOpen, readAgain, editedWhileClosed }

    /// The file of a document in a live session gains chat B, and chat A is kept on this Mac. A session shares
    /// no chats, so an editor's window and a view-only one alike show B, and the save has it and nothing of A,
    /// however the window learned of it. On reopening, `reconcile` merges the map and leaves the chats alone.
    @Test(arguments: [true, false], Learned.allCases)
    func aChatAddedToASessionsFileSurvivesTheSave(_ canEdit: Bool, _ learned: Learned) async throws {
        let (host, guest) = try await session(canEdit: canEdit)
        let m = canEdit ? host : guest
        await whenSaved(try #require(m.session)) { $0.outbox.isEmpty }
        m.prefs.set("privacy.keepChats", "document")
        let id = try #require(m.currentID)
        let url = try #require(m.fileURL)
        let inFile = SecondFileTests.asked("chat1", "B?", "B.")
        let keptHere = SecondFileTests.asked("chat1", "Private A?", "A.")
        if learned == .editedWhileClosed { try m.closeFile() }
        let base = try m.readFile()
        var edited = base
        edited.chats = [inFile]
        try CollabMac.write(edited, to: url)
        try ChatStore.$testDirectory.withValue(folder("Side").appending(path: "Chats")) {
            _ = ChatStore.save([keptHere], documentID: id, seal: .plain)
            let doc = try m.readFile()
            switch learned {
            case .changedWhileOpen:
                m.store.updateDocument { $0.chats = [keptHere] }
                #expect(SessionFile.diskChanged(m.store, doc, base: base, focus: "c1") == .chats)
            case .readAgain:
                m.store.updateDocument { $0.chats = [keptHere] }
                SessionFile.read(m.store, doc, fileURL: url)
            case .editedWhileClosed:
                m.open(.blank())
                SessionFile.read(m.store, doc)
                SessionFile.opened(m.controller, documentID: id, fileURL: url, center: m.center)
            }
            #expect(m.store.collab != nil)
            #expect(m.store.model.chats.map { $0.messages.map(\.text) } == [["B?", "B."], ["Private A?", "A."]])
            try saveAsTheAppDoes(m)
        }
        #expect(try m.readFile().chats == [inFile])
        #expect(try SecondFileTests.files(url).values.allSatisfy { $0.range(of: Data("Private A?".utf8)) == nil })
        SessionFile.closed(documentID: id, center: m.center)
    }
}
