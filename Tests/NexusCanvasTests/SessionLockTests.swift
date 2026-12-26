import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-286: an encrypted document locks during a live session (Settings › Security's idle
/// time, `NexusDocument.lockNow`) while the others keep editing.
extension CollabFileTests {
    /// What the window shows while it's locked, as `lockNow` puts it.
    static let lockedPlaceholder = DocumentModel(canvases: [Canvas(id: "c1", title: "Locked", rootText: "Locked")])

    /// Ben's document locks; Ana renames Pricing meanwhile. Unlocking brings back what Ben had
    /// (his own edit too) with Ana's rename, his next edit is the session's, and his file keeps
    /// both. The window is unlocked from its sealed files, as `NexusDocument.unlock` reads them.
    @Test func editsMadeWhileLockedSurviveTheUnlock() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let risks = try topic(a, "Risks")
        let pro = try topic(a, "Pro")
        b.rename(risks, "Risks (Ben)")
        await whenChanged(a.store) { a.text(risks) == "Risks (Ben)" }
        let sealed = try NexusPackage.read(files: NexusPackage.files(for: b.store.model))
        let bens = try #require(b.session)
        SessionFile.locked(b.store, placeholder: Self.lockedPlaceholder)
        a.rename(pricing, "Pricing (Ana)")
        await whenReplica(bens) { bens.client.replica.doc.canvases["c1"]?.nodes[pricing]?.text == "Pricing (Ana)" }
        SessionFile.unlocked(b.store, sealed)
        #expect(b.text(pricing) == "Pricing (Ana)", "Ana's edit made while Ben's copy was locked")
        #expect(b.text(risks) == "Risks (Ben)")
        #expect(b.store.model.idSuffix == bens.client.replica.idSuffix, "new ids keep the session's suffix")
        b.rename(pro, "Pro (Ben)")
        await whenChanged(a.store) { a.text(pro) == "Pro (Ben)" }
        #expect(a.text(pricing) == "Pricing (Ana)")
        try b.closeFile()
        #expect(try b.fileText(pricing) == "Pricing (Ana)")
        #expect(try b.fileText(risks) == "Risks (Ben)" && b.fileText(pro) == "Pro (Ben)")
    }

    /// The session's own undo steps, which hold what was there before each edit, go at the lock too, and
    /// aren't back after it (D921). An edit made after it can be undone.
    @Test func aLockForgetsTheSessionsSteps() async throws {
        let (a, b) = try await session()
        let risks = try topic(a, "Risks")
        let bens = try #require(b.session)
        b.rename(risks, "Risks (Ben)")
        b.rename(risks, "Risks (Ben, again)")
        #expect(bens.undo() && bens.client.canUndo && bens.client.canRedo)
        let sealed = try NexusPackage.read(files: NexusPackage.files(for: b.store.model))
        SessionFile.locked(b.store, placeholder: Self.lockedPlaceholder)
        let locked = b.store.model
        #expect(!bens.client.canUndo && !bens.client.canRedo && !bens.redo() && !bens.undo())
        #expect(b.store.model == locked)
        SessionFile.unlocked(b.store, sealed)
        #expect(!bens.client.canUndo && !bens.client.canRedo && b.text(risks) == "Risks (Ben)")
        b.rename(risks, "Risks (after)")
        #expect(bens.undo() && b.text(risks) == "Risks (Ben)")
    }
}

/// Waits, without polling, until `check` holds, looking again whenever `session`'s connection
/// hears something from the room (its replica has taken it in by then).
@MainActor
func whenReplica(_ session: CollabSession, _ check: @escaping @MainActor () -> Bool) async {
    if check() { return }
    let before = session.client.onEvent
    let ok = await signalled { once in
        session.client.onEvent = { e in
            before?(e)
            if check() { once.fire(true) }
        }
    }
    session.client.onEvent = before
    #expect(ok, "timed out waiting for the room")
}

/// Waits, without polling, until `store`'s document is out of its live session. The store tells its AI the
/// moment that happens (`DocumentStore.collab`), whoever ended it. The room's events don't say it for a host
/// who ends the session: their client's last one is that it left, and the session lets go of the store after it.
@MainActor
func whenOut(_ store: DocumentStore) async {
    if store.collab == nil { return }
    let before = store.ai.onPublish
    let ok = await signalled { once in
        store.ai.onPublish = { value in
            before?(value)
            if store.collab == nil { once.fire(true) }
        }
    }
    store.ai.onPublish = before
    #expect(ok, "timed out waiting for the session to be over")
}
