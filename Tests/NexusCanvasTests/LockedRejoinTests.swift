import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-347: a locked document's window holds the "Locked" placeholder, never the document;
/// nothing built from it may reach the session.
extension CollabFileTests {
    /// The window's content as `NexusDocument.lockNow` seals it and `unlock` reads it back.
    func sealed(_ m: CollabMac) throws -> DocumentModel {
        try NexusPackage.read(files: NexusPackage.files(for: m.store.model))
    }

    /// Ana's replica is lost, so her window waits for the session's state with the file's
    /// version (an agent's edit to Pricing in it). Her document locks before the session goes
    /// live. Going live sends nothing built from the placeholder; Ben keeps every topic. Once
    /// unlocked, her window merges the file's version as it would have, and Ben gets the edit.
    @Test func aLockedWindowGoingLiveSendsNothingFromThePlaceholder() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let id = try #require(a.currentID)
        try a.closeFile()
        try agentEdits(a, pricing, "Pricing (agent)")
        try FileManager.default.removeItem(at: a.center.file(id, "replica"))
        let s = try #require(try a.openFile())
        #expect(s.pending != nil, "waiting for the session's state")
        let content = try sealed(a)
        SessionFile.locked(a.store, placeholder: Self.lockedPlaceholder)
        await whenReplica(s) { s.status == .live }
        SessionFile.unlocked(a.store, content)
        // Ana's next presence goes after anything her window sent on going live and unlocking.
        let bens = try #require(b.session)
        s.setPresence(canvas: "c1", selection: [pricing], editing: pricing, viewport: nil)
        await whenPresence(bens) { bens.people.contains { $0.presence?.editing == pricing.rawValue } }
        let plan = try #require(launchPlanDocument().canvases["c1"])
        let bensPlan = try #require(b.store.model.canvases["c1"])
        #expect(bensPlan.nodes.count == plan.nodes.count, "Ben lost no topics")
        #expect(!bensPlan.nodes.values.contains { $0.text == "Locked" } && bensPlan.title == "Launch plan")
        #expect(b.text(pricing) == "Pricing (agent)", "the file's version merged after unlocking")
        #expect(a.text(pricing) == "Pricing (agent)")
        #expect(sharedCanonical(a.store.model) == sharedCanonical(b.store.model))
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (agent)")
    }

    /// The join page's view as the relay keeps it, and how many have been sent.
    func joinView(_ s: CollabSession) -> (JSONValue?, Int) {
        let room = relay.room(s.invite.room)
        let view = room?.view.flatMap { try? Sealed.openBundle($0, key: s.invite.symmetricKey).bundle }
        return (view, room?.views.count ?? 0)
    }

    /// Item 1. Ana hosts; her document locks and her connection drops. Reconnecting, a host
    /// sends the join page's view at once; while locked it waits, and goes once she unlocks,
    /// built from her document.
    @Test func theJoinPageIsNeverSentThePlaceholder() async throws {
        let (a, _) = try await session()
        let s = try #require(a.session)
        let content = try sealed(a)
        SessionFile.locked(a.store, placeholder: Self.lockedPlaceholder)
        let before = joinView(s).1
        relay.drop(s.client.member)
        await whenReplica(s) { s.status == .reconnecting }
        await whenReplica(s) { s.status == .live }
        #expect(joinView(s).1 == before, "no view while locked")
        SessionFile.unlocked(a.store, content)
        let (view, count) = joinView(s)
        #expect(count == before + 1)
        #expect(view == a.controller.collabViewBundle())
    }

    /// Item 2. Ben closes his document while it's locked (the Mac writes back the sealed files,
    /// never the placeholder): the session is suspended, as for any document closing, and
    /// reopening takes it up again.
    @Test func closingALockedDocumentSuspendsItsSession() async throws {
        let (_, b) = try await session()
        let pricing = try topic(b, "Pricing")
        let id = try #require(b.currentID)
        SessionFile.locked(b.store, placeholder: Self.lockedPlaceholder)
        try b.closeFile(save: false)
        #expect(b.center.sessions[id] == nil, "suspended")
        let again = try #require(try b.openFile())
        #expect(again.reopened == nil && b.text(pricing) == "Pricing")
    }

    /// Item 3. Ben's copy is encrypted and the Keychain doesn't have its password: it opens
    /// locked, with no document id to find its session by. Once unlocked it joins the session,
    /// as the Mac's unlock passes its window, and takes what Ana did while it was closed.
    @Test func aDocumentOpenedLockedJoinsItsSessionOnUnlock() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        try b.closeFile()
        a.rename(pricing, "Pricing (Ana)")
        b.open(.blank())
        #expect(SessionFile.opened(b.controller, documentID: nil, fileURL: b.fileURL, center: b.center) == nil)
        let doc = try b.readFile()
        b.fileBase.read(doc)
        let s = try #require(
            SessionFile.unlocked(b.store, doc, rejoin: b.controller, fileURL: b.fileURL, center: b.center))
        #expect(b.store.collab === s && b.session === s)
        await whenChanged(b.store) { b.text(pricing) == "Pricing (Ana)" }
        try b.closeFile()
        #expect(try b.fileText(pricing) == "Pricing (Ana)")
    }
}
