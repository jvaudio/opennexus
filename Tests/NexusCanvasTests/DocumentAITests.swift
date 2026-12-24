import AppKit
import Foundation
import NexusAI
import NexusFormat
import NexusInterchange
import NexusKeys
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-315 and OPN-126 (R2): each open document has one AI router, owned by its store and
/// shared by every controller of the document, behind the document's lock; the lock is the
/// document's flag, a live session, sealed content or a closed document, and fails closed.
/// Nothing in the app chooses a provider yet, so these choose one by hand on recorded
/// responses; every key is fake. Nothing here waits on the clock.
@MainActor
@Suite(.serialized) struct DocumentAITests {
    /// An OpenAI streamed answer: "Hello".
    static let reply = """
        data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"m","choices":[{"index":0,"delta":{"content":"Hello"},"finish_reason":null}]}

        data: {"id":"c1","object":"chat.completion.chunk","created":1,"model":"m","choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

        data: [DONE]


        """

    /// A cloud provider chosen on `store`'s router, as Settings › AI will choose it (R4),
    /// answered by `responses`.
    @discardableResult
    static func chooseCloud(
        _ store: DocumentStore, _ responses: [RecordedTransport.Response] = []
    ) -> RecordedTransport {
        let t = RecordedTransport(responses)
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "gpt-test", enabled: true)
        store.ai.router.choose(
            config, allowList: HostAllowList(), network: ProviderNetwork(gating: t) { true }, key: { "sk-test-doc" },
            policy: .consented(to: config))
        return t
    }

    static func locked(_ on: Bool = true) -> DocumentModel {
        var m = launchPlanDocument()
        m.aiLocalOnly = on
        return m
    }

    static let hi = ModelRequest(system: "", messages: [.user("Launch plan")])

    // MARK: One router per document (OPN-315)

    /// The canvas's controllers, and the share link's controller for another canvas
    /// (`shareBundle(for:)` makes one with the document's store, as here), all use the
    /// store's one router.
    @Test func twoControllersOfOneDocumentShareOneRouter() throws {
        var model = Self.locked(false)
        model.canvases["c2"] = NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two")
        model.canvasOrder.append("c2")
        let store = DocumentStore(model: model)
        let a = CanvasController(store: store)
        let share = CanvasController(store: store, canvasID: "c2")
        #expect(share.canvasID == "c2")
        #expect(a.ai as AnyObject === store.ai.router)
        #expect(share.ai as AnyObject === store.ai.router)
        #expect(store.ai.router.lock === store.ai.lock)
        // Choosing a provider once chooses it for every controller.
        Self.chooseCloud(store)
        let router = try #require(share.ai as? AIRouter)
        #expect(router.route() is ProviderEngine)
    }

    /// The document window and a canvas moved to a new window (`DocumentWindowController`
    /// makes each with the document's store, as here) share the document's router.
    @Test func theWindowsOfOneDocumentShareOneRouter() {
        let document = FileBaseDocument()
        let window = CanvasController(store: document.store)
        let moved = CanvasController(store: document.store, canvasID: document.store.model.canvasOrder[0])
        #expect(window.ai as AnyObject === document.store.ai.router)
        #expect(moved.ai as AnyObject === document.store.ai.router)
        // Another document is another router.
        let other = FileBaseDocument()
        #expect(CanvasController(store: other.store).ai as AnyObject !== document.store.ai.router)
    }

    /// The exporters and the agent's tools draw from a copy of the document in a store of
    /// their own: never the document's router, and the copy keeps the document's lock.
    @Test func anExportCopyHasItsOwnRouterAndKeepsTheLock() {
        let store = DocumentStore(model: Self.locked())
        let copy = CanvasController(store: DocumentStore(model: store.model))
        #expect(copy.ai as AnyObject !== store.ai.router)
        #expect(copy.store.ai.lock.read() == true)
    }

    @Test func twoDocumentsHaveTwoRouters() {
        let one = DocumentStore(model: Self.locked(false))
        let two = DocumentStore(model: Self.locked(false))
        #expect(one.ai.router !== two.ai.router && one.ai.lock !== two.ai.lock)
        let t = Self.chooseCloud(one)
        // One's provider can't be put on two's router.
        let made = one.ai.router.provider
        #expect(made != nil)
        let elsewhere = ProviderNetwork(gating: RecordedTransport([])) { true }
        if let made {
            #expect(throws: ProviderError.wrongDocument) {
                try two.ai.router.choose(external: made, network: elsewhere, policy: .consented(to: nil))
            }
        }
        #expect(two.ai.router.provider == nil)
        // Locking one leaves two as it is.
        one.setAILocalOnly(true)
        #expect(one.ai.lock.read() == true && two.ai.lock.read() == false)
        #expect(one.ai.router.route() is AppleEngine)
        #expect(t.requests.isEmpty)
    }

    // MARK: The lock in the router (OPN-174)

    /// A locked document's requests go to the on-device model and nothing is sent; unlocked,
    /// the chosen provider answers; locked again from the command, on the device again.
    @Test func aLockedDocumentRoutesOnDevice() async throws {
        let h = CanvasHarness(model: Self.locked())
        let t = Self.chooseCloud(h.store, [.init(text: Self.reply)])
        let router = h.store.ai.router
        #expect(router.route() is AppleEngine)
        #expect(t.requests.isEmpty)
        h.store.setAILocalOnly(false)
        #expect(router.route() is ProviderEngine)
        var parts: [String] = []
        for try await p in router.text(AIRequest(action: .summarize, anchorText: "Plan")) { parts.append(p) }
        #expect(parts.last == "Hello" && t.requests.count == 1)
        #expect(h.controller.perform(.aiLocalOnly))
        #expect(h.store.model.aiLocalOnly && router.route() is AppleEngine)
        #expect(t.requests.count == 1)
    }

    /// The guard reads the same lock: a locked document's provider, called directly (not
    /// through the router), refuses before anything is masked or sent.
    @Test func aLockedDocumentSendsNothingEvenIfTheRouterIsBypassed() async throws {
        let store = DocumentStore(model: Self.locked())
        let t = Self.chooseCloud(store, [.init(text: Self.reply)])
        let provider = try #require(store.ai.router.provider)
        await #expect(throws: ProviderError.localOnly) { _ = try await provider.collect(Self.hi) }
        #expect(t.requests.isEmpty)
    }

    /// Closing the document locks it for good: the router goes on-device, its provider
    /// refuses, and nothing the document does afterwards opens it.
    @Test func aClosedDocumentRefusesCloudRequests() async throws {
        let store = DocumentStore(model: Self.locked(false))
        let t = Self.chooseCloud(store, [.init(text: Self.reply)])
        #expect(store.ai.router.route() is ProviderEngine && store.ai.allowsCloud)
        store.ai.close()
        #expect(store.ai.lock.read() == nil && !store.ai.allowsCloud && store.ai.lock.isClosed)
        #expect(store.ai.router.route() is AppleEngine)
        let provider = try #require(store.ai.router.provider)
        await #expect(throws: ProviderError.localOnly) { _ = try await provider.collect(Self.hi) }
        #expect(!store.setAILocalOnly(true) && !store.setAILocalOnly(false))
        store.replace(with: Self.locked(false))
        #expect(store.ai.lock.read() == nil && store.ai.router.route() is AppleEngine)
        #expect(t.requests.isEmpty)
    }

    /// An encrypted document waiting for its password: its lock can't be read, so it counts
    /// as locked, until the content is read.
    @Test func sealedContentReadsAsLocked() {
        let store = DocumentStore(model: Self.locked(false))
        Self.chooseCloud(store)
        store.ai.contentSealed()
        #expect(store.ai.lock.read() == nil && store.ai.router.route() is AppleEngine)
        // Edits to the placeholder outside undo don't open it; reading the content does.
        store.updateDocument { $0.manifestExtra["documentID"] = "x" }
        #expect(store.ai.lock.read() == nil)
        store.replace(with: Self.locked(false))
        #expect(store.ai.lock.read() == false && store.ai.router.route() is ProviderEngine)
        store.replace(with: Self.locked())
        #expect(store.ai.lock.read() == true)
    }

    // MARK: The lock as a document change (OPN-173)

    /// File › Use Only On-Device AI for This Document and the AI panel's switch: one command, in
    /// the File menu, that works in any mode, marks the document edited, and stays out of
    /// undo: undo neither lifts the lock nor loses the edit before it.
    @Test func theLockControlIsACommandOutsideUndo() throws {
        let h = CanvasHarness(model: Self.locked(false))
        var edited = 0
        h.store.onEditedOutsideUndo = { edited += 1 }
        let d = try #require(CommandRegistry.standard[.aiLocalOnly])
        #expect(d.title == "Use Only On-Device AI for This Document" && d.menu == .file && d.scope == .global)
        #expect(d.note == "AI requests for this document use only on-device models")

        h.store.commitDocument("Rename", focus: "c1") { $0.canvases["c1"]?.title = "Renamed" }
        let revision = h.store.revision
        #expect(h.controller.canPerform(.aiLocalOnly))
        #expect(h.controller.perform(.aiLocalOnly))
        #expect(h.store.model.aiLocalOnly && h.controller.aiLocalOnly && h.store.ai.lock.read() == true)
        #expect(edited == 1 && h.store.revision > revision)
        // Undo takes back the rename, not the lock; redo brings the rename back.
        #expect(h.undo.undo(h.store))
        #expect(h.store.model.canvases["c1"]?.title == "Launch plan")
        #expect(h.store.model.aiLocalOnly && h.store.ai.lock.read() == true)
        #expect(h.undo.redo(h.store))
        #expect(h.store.model.canvases["c1"]?.title == "Renamed" && h.store.model.aiLocalOnly)
        // Undoing everything there is leaves it locked.
        while h.undo.undo(h.store) {}
        #expect(h.store.model.aiLocalOnly && h.store.ai.lock.read() == true)

        // While a topic is being edited, too.
        h.controller.beginEditing(h.canvas.root)
        #expect(h.controller.mode == .edit && h.controller.canPerform(.aiLocalOnly))
        #expect(h.controller.perform(.aiLocalOnly))
        #expect(!h.store.model.aiLocalOnly && h.store.ai.lock.read() == false && edited == 2)
        // Setting it to what it is changes nothing.
        h.store.setAILocalOnly(false)
        #expect(edited == 2)
    }

    /// The menu bar's item shows the lock with a checkmark.
    @Test func theMenuItemShowsTheLock() {
        let h = CanvasHarness(model: Self.locked())
        let item = NSMenuItem(title: "Use Only On-Device AI for This Document", action: nil, keyEquivalent: "")
        item.representedObject = CommandID.aiLocalOnly.rawValue
        ContextMenus.showState(item, controller: h.controller)
        #expect(item.state == .on)
        h.store.setAILocalOnly(false)
        ContextMenus.showState(item, controller: h.controller)
        #expect(item.state == .off)
    }

    /// The lock is saved with the document, in the package and in a single-file document,
    /// and comes back when it opens or reverts; a canvas saved as its own document keeps it.
    @Test func theLockIsSavedAndReadWithTheDocument() throws {
        let h = CanvasHarness(model: Self.locked(false))
        h.controller.toggleAILocalOnly()
        let files = NexusPackage.files(for: h.store.model)
        let manifest = try CanonicalJSON.parse(try #require(files["manifest.json"]))
        #expect(manifest["ai"] == ["localOnly": true])
        let opened = DocumentStore(model: try NexusPackage.read(files: files))
        #expect(opened.model.aiLocalOnly && opened.ai.lock.read() == true)
        let json = DocumentJSON.export(h.store.model)
        #expect(try DocumentJSON.parse(Data(json.utf8), name: "Plan.nexusjson").aiLocalOnly)
        // Revert To Saved to a file without the lock keeps it (review of PR 41, F3); the
        // control unlocks, and a revert to a locked file locks again.
        h.store.replace(with: Self.locked(false))
        #expect(h.store.ai.lock.read() == true && h.controller.aiLocalOnly)
        #expect(h.controller.toggleAILocalOnly())
        #expect(h.store.ai.lock.read() == false && !h.controller.aiLocalOnly)
        h.store.revert(to: Self.locked())
        #expect(h.store.ai.lock.read() == true)
        // Save canvas as document…
        var saved: DocumentModel?
        h.controller.onSaveDocument = { doc, _ in saved = doc }
        h.controller.saveCanvasAsDocument()
        #expect(saved?.aiLocalOnly == true)
    }

    /// A merge from disk takes a lock set in the file elsewhere, and never one lifted there.
    @Test func aMergeFromDiskTakesALockButNeverLiftsOne() {
        let base = Self.locked(false)
        let store = DocumentStore(model: base)
        store.mergeExternal(Self.locked(), base: base, focus: "c1")
        #expect(store.model.aiLocalOnly && store.ai.lock.read() == true)
        store.mergeExternal(Self.locked(false), base: Self.locked(), focus: "c1")
        #expect(store.model.aiLocalOnly && store.ai.lock.read() == true)
    }

    // MARK: Live sessions (rule 4 of R2)

    /// The live session carries the lock (D741): while nobody has locked the document, each copy
    /// that's connected and up to date goes by its own flag; before that, and offline, it counts
    /// as locked. A lock one participant sets is everyone's, in the session and after it. (Until
    /// D741 every document in a session counted as locked, D680.)
    @Test func aDocumentInALiveSessionFollowsTheSessionsLock() async throws {
        let relay = MemoryRelay()
        let ana = CollabMac("Ana", relay: relay)
        ana.open(Self.locked(false))
        #expect(ana.store.ai.lock.read() == false)
        let anas = try await ana.start()
        #expect(ana.store.collab != nil)
        await whenReplica(anas) { anas.status == .live }
        #expect(ana.store.ai.lock.read() == false)
        let link = try #require(ana.controller.inviteLink(canEdit: true))

        // Ben joins: his copy opens once the session's document arrives (a signal, not a wait).
        let ben = CollabMac("Ben", relay: relay)
        let session = try ben.center.join(link)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.onReady = { model in
                ben.open(model)
                if let bound = ben.center.resume(store: ben.store, documentID: ben.documentID) {
                    ben.controller.attach(bound)
                }
                done.resume()
            }
        }
        #expect(ben.store.collab != nil)
        #expect(!ben.store.model.aiLocalOnly && ben.store.ai.lock.read() == false)

        // Ana locks: Ben's copy is locked, and his chosen provider stays unused.
        let t = Self.chooseCloud(ben.store, [.init(text: Self.reply)])
        #expect(ben.store.ai.router.route() is ProviderEngine)
        try #require(ana.store.setAILocalOnly(true))
        await whenLocked(ben.store) { ben.store.model.aiLocalOnly }
        #expect(ben.store.ai.router.route() is AppleEngine)
        let provider = try #require(ben.store.ai.router.provider)
        await #expect(throws: ProviderError.localOnly) { _ = try await provider.collect(Self.hi) }
        // In the session nobody can unlock it.
        #expect(!ana.store.setAILocalOnly(false) && !ben.store.setAILocalOnly(false))
        #expect(ben.store.model.aiLocalOnly && ben.store.ai.lock.read() == true)
        #expect(ana.store.ai.lock.read() == true)
        #expect(t.requests.isEmpty)

        // Ben leaves: the lock stays on his copy.
        ben.controller.leaveCollab()
        #expect(ben.store.collab == nil && ben.store.ai.lock.read() == true)
        #expect(ana.store.ai.lock.read() == true)
    }

    /// The same with any session binding, as the store sees it.
    @Test func aBoundSessionLocksAndUnbindingRestoresTheFlag() {
        let store = DocumentStore(model: Self.locked(false))
        let binding = FakeBinding()
        store.collab = binding
        #expect(store.ai.inSession && store.ai.lock.read() == true)
        store.collab = nil
        #expect(!store.ai.inSession && store.ai.lock.read() == false)
        store.setAILocalOnly(true)
        store.collab = binding
        store.collab = nil
        #expect(store.ai.lock.read() == true)
    }
}

/// A live session's binding, as the store sees one.
@MainActor
private final class FakeBinding: CollabBinding {
    var allowsEdits: Bool { true }
    func committed(_ patch: Patch, store: DocumentStore) {}
    func refused(_ patch: Patch) {}
}
