import AppKit
import Foundation
import NexusAI
import NexusKeys
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// The review of PR 41 (routing R2): the lock never reads unlocked while a document's content
/// is unread or sealed (bot finding 4771936543); the lock control is refused, and shows the
/// lock, wherever the document's own flag doesn't govern (bot finding 4771936576); a reload,
/// revert or version restore never lifts a lock (F3); the wording is about AI only (F1); and
/// only the package can put an engine on a controller (F4).
@MainActor
@Suite(.serialized) struct DocumentLockReviewTests {
    static func model(locked: Bool) -> DocumentModel {
        var m = launchPlanDocument()
        m.aiLocalOnly = locked
        return m
    }

    static let placeholder = DocumentModel(canvases: [NexusCore.Canvas(id: "c1", title: "Locked", rootText: "Locked")])

    // MARK: Unread and sealed content never reads unlocked

    /// A document's store before its file is read (`FileBaseDocument`, as `NexusDocument`
    /// opens one, and the iPad's `TouchDocument`): nothing is known, so it reads as locked.
    /// Opening an encrypted document before its password, as the Mac does it: the new
    /// document's model shown meanwhile (`NexusDocument.init`), the package found sealed
    /// (`contentSealed`). Every value the lock takes until the content is read is watched:
    /// none is unlocked. The password then reads the content, with its own flag.
    @Test(arguments: [false, true]) func anUnreadDocumentNeverReadsUnlocked(locked: Bool) {
        let document = FileBaseDocument()
        let store = document.store
        var seen: [Bool?] = []
        store.ai.onPublish = { seen.append($0) }
        #expect(store.ai.lock.read() == nil, "an unread document read as unlocked")
        store.seal(showing: Self.model(locked: false))
        store.ai.contentSealed()
        store.updateDocument { $0.manifestExtra["documentID"] = "x" }
        #expect(!seen.contains(false) && store.ai.lock.read() == nil, "\(seen)")
        // The control can't act on the placeholder meanwhile.
        store.setAILocalOnly(true)
        #expect(store.ai.lock.read() == nil && !store.model.aiLocalOnly)
        store.replace(with: Self.model(locked: locked))
        #expect(seen.last == .some(locked) && store.ai.lock.read() == locked)
        #expect(seen.dropLast().allSatisfy { $0 == nil }, "\(seen)")
        // A new document (no file read): its own content, once the window opens on it.
        let new = FileBaseDocument()
        new.store.seal(showing: Self.model(locked: locked))
        #expect(new.store.ai.lock.read() == nil)
        new.store.contentIsNew()
        #expect(new.store.ai.lock.read() == locked)
        new.store.contentIsNew()
        #expect(new.store.ai.lock.read() == locked)
    }

    /// Locking an encrypted document again (`NexusDocument.lockNow`): its content is swapped
    /// for a placeholder in one step that seals first. Every value the lock takes is watched:
    /// none is unlocked, whatever the real flag; the password reads the content back, with a
    /// lock it had kept.
    @Test(arguments: [false, true]) func lockingAgainNeverReadsUnlocked(locked: Bool) {
        let store = DocumentStore(model: Self.model(locked: locked))
        var seen: [Bool?] = []
        store.ai.onPublish = { seen.append($0) }
        store.seal(showing: Self.placeholder)
        #expect(seen == [nil] && store.ai.lock.read() == nil, "\(seen)")
        #expect(store.model.canvases["c1"]?.title == "Locked" && store.ai.sealed)
        store.replace(with: Self.model(locked: locked))
        #expect(seen == [nil, .some(locked)] && store.ai.lock.read() == locked, "\(seen)")
    }

    // MARK: The control where the flag doesn't govern

    /// While the content is sealed, the control shows the document as locked and is refused:
    /// nothing changes and nothing is marked edited.
    @Test func theLockControlIsRefusedWhileSealed() {
        let h = CanvasHarness(model: Self.model(locked: false))
        var edited = 0
        h.store.onEditedOutsideUndo = { edited += 1 }
        h.store.ai.contentSealed()
        #expect(h.controller.aiLocalOnly, "the control shows the lock, not the placeholder's flag")
        #expect(!h.controller.canPerform(.aiLocalOnly))
        #expect(!h.controller.perform(.aiLocalOnly))
        #expect(!h.store.model.aiLocalOnly && edited == 0 && h.store.ai.lock.read() == nil)
    }

    /// In a live session, as an editor or view only, the document counts as locked whoever
    /// set its flag: the control shows it locked and is refused.
    @Test(arguments: [true, false]) func theLockControlInALiveSession(canEdit: Bool) {
        let h = CanvasHarness(model: Self.model(locked: false))
        var edited = 0
        h.store.onEditedOutsideUndo = { edited += 1 }
        let session = ReviewBinding(allowsEdits: canEdit)
        h.store.collab = session
        #expect(h.controller.aiLocalOnly)
        #expect(!h.controller.canPerform(.aiLocalOnly))
        #expect(!h.controller.perform(.aiLocalOnly))
        #expect(!h.store.model.aiLocalOnly && edited == 0)
        h.store.collab = nil
        #expect(!h.controller.aiLocalOnly && h.controller.canPerform(.aiLocalOnly))
    }

    /// The store's own setter is refused wherever the control is (delta review D3), so a caller
    /// that skips `canPerform` can't change the flag where it doesn't govern: sealed, in a live
    /// session (editing or view only), closed. Nothing changes, nothing is marked edited.
    @Test func theSetterIsRefusedWhereTheFlagDoesntGovern() {
        func store(_ edited: @escaping @MainActor () -> Void) -> DocumentStore {
            let s = DocumentStore(model: Self.model(locked: false))
            s.onEditedOutsideUndo = edited
            return s
        }
        var edited = 0
        let sealed = store { edited += 1 }
        sealed.ai.contentSealed()
        #expect(!sealed.setAILocalOnly(true) && !sealed.model.aiLocalOnly && sealed.ai.lock.read() == nil)
        for canEdit in [true, false] {
            let live = store { edited += 1 }
            let session = ReviewBinding(allowsEdits: canEdit)
            live.collab = session
            #expect(!live.setAILocalOnly(true) && !live.model.aiLocalOnly)
            live.collab = nil
            #expect(live.ai.lock.read() == false)
        }
        let closed = store { edited += 1 }
        closed.ai.close()
        #expect(!closed.setAILocalOnly(true) && !closed.model.aiLocalOnly && closed.ai.lock.read() == nil)
        #expect(edited == 0)
        // Where the flag governs, it applies (and marks the document edited once).
        let open = store { edited += 1 }
        #expect(open.setAILocalOnly(true) && open.model.aiLocalOnly && edited == 1)
        #expect(open.setAILocalOnly(true) && edited == 1)
    }

    /// Locking after the idle time goes through `SessionFile.locked` (OPN-286), which seals as
    /// `seal(showing:)` does: the lock never reads unlocked while the placeholder is shown, and
    /// unlocking reads the content's own flag again.
    @Test(arguments: [false, true]) func lockingThroughTheSessionFileSealsTheLock(locked: Bool) {
        let content = Self.model(locked: locked)
        let store = DocumentStore(model: content)
        var seen: [Bool?] = []
        store.ai.onPublish = { seen.append($0) }
        SessionFile.locked(store, placeholder: Self.placeholder)
        #expect(store.ai.lock.read() != false, "a sealed document read as unlocked")
        #expect(!seen.contains(false), "the lock passed through unlocked while sealing")
        SessionFile.unlocked(store, content, keptChats: { _ in [] })
        #expect(store.ai.lock.read() == locked && store.model.aiLocalOnly == locked)
    }

    // MARK: Reload, revert and restore never lift a lock (F3)

    /// Revert To Saved, a version restored, or the file reloaded after a change elsewhere:
    /// a file without the lock doesn't lift it here; the flag stays, and the document is
    /// marked edited so the next save writes it. A file with the lock still sets it.
    @Test func aReloadNeverLiftsALock() {
        let store = DocumentStore(model: Self.model(locked: false))
        var edited = 0
        store.onEditedOutsideUndo = { edited += 1 }
        store.setAILocalOnly(true)
        #expect(edited == 1)
        store.replace(with: Self.model(locked: false))
        #expect(store.model.aiLocalOnly && store.ai.lock.read() == true)
        #expect(edited == 2, "marked edited so the next save writes the lock")
        // Revert in a live session takes the file's canvases, but not an unlocked flag.
        let session = ReviewBinding(allowsEdits: true)
        store.collab = session
        store.revert(to: Self.model(locked: false))
        #expect(store.model.aiLocalOnly && edited == 3)
        store.collab = nil
        #expect(store.ai.lock.read() == true)
        // A file that is locked locks a copy that isn't, without marking it edited.
        let open = DocumentStore(model: Self.model(locked: false))
        var openEdited = 0
        open.onEditedOutsideUndo = { openEdited += 1 }
        open.replace(with: Self.model(locked: true))
        #expect(open.model.aiLocalOnly && open.ai.lock.read() == true && openEdited == 0)
        // Only the control unlocks it.
        open.setAILocalOnly(false)
        #expect(!open.model.aiLocalOnly && open.ai.lock.read() == false)
    }

    /// The first read of a document's file takes its flag as it is, locked or not.
    @Test func openingADocumentTakesItsFlag() {
        for locked in [false, true] {
            let document = FileBaseDocument()
            document.store.replace(with: Self.model(locked: locked))
            #expect(document.store.model.aiLocalOnly == locked)
            #expect(document.store.ai.lock.read() == locked)
        }
    }

    // MARK: Wording (F1)

    /// The control is about AI only: the lock doesn't keep a document from a share link, a
    /// synced library or a live session. No string names the Mac.
    @Test func theControlsWordingIsAboutAIOnly() throws {
        let d = try #require(CommandRegistry.standard[.aiLocalOnly])
        #expect(d.title == "Use Only On-Device AI for This Document")
        #expect(d.note == "AI requests for this document use only on-device models")
        for text in [d.title, d.note] {
            #expect(!text.contains("Mac") && !text.contains("stays") && !text.contains("Keep"), "\(text)")
        }
    }

    // MARK: Only the package puts an engine on a controller (F4)

    /// `CanvasController.ai` can be set only inside the package, and `ProviderEngine` is made
    /// only around a guarded provider, inside the package: app code can't put a router or a
    /// provider that never saw the document's lock behind a controller.
    @Test func onlyThePackageSetsAControllersEngine() throws {
        let repo = NetworkPrivacyTests.repo
        func source(_ path: String) throws -> String {
            try String(contentsOf: repo.appending(path: path), encoding: .utf8)
        }
        let controller = try source("Sources/NexusCanvas/CanvasController.swift")
        #expect(controller.contains("public package(set) var ai: any AIEngine"))
        let engine = try source("Sources/NexusAI/ProviderEngine.swift")
        #expect(engine.contains("package init(_ provider: any ModelProvider)"))
        #expect(!engine.contains("public init(_ provider"))
        // And no app code assigns one.
        for dir in ["App/OpenNexus", "App/iOS", "App/Services"] {
            for f in NetworkPrivacyTests.files(under: dir, ext: ["swift"]) {
                let text = try String(contentsOf: f, encoding: .utf8)
                #expect(!text.contains("controller.ai = "), "\(f.lastPathComponent) sets a controller's engine")
                #expect(!text.contains("ProviderEngine("), "\(f.lastPathComponent) makes a ProviderEngine")
            }
        }
    }
}

/// A live session's binding as the store sees one, editing or view only.
@MainActor
private final class ReviewBinding: CollabBinding {
    let allowsEdits: Bool
    init(allowsEdits: Bool) { self.allowsEdits = allowsEdits }
    func committed(_ patch: Patch, store: DocumentStore) {}
    func refused(_ patch: Patch) {}
}
