import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-306: something outside the session keeps rewriting a topic someone is typing in.
extension CollabFileTests {
    func changedOnDiskCopies(_ m: CollabMac) -> [NexusCore.Canvas] {
        m.store.model.canvasOrder.compactMap { m.store.model.canvases[$0] }
            .filter { $0.title == "Launch plan (changed on disk)" }
    }

    /// `m`'s document is closed, and `other` has heard that they left.
    func leaves(_ m: CollabMac, alone other: CollabMac) async throws {
        let s = try #require(other.session)
        try m.closeFile()
        await whenPresence(s) { s.people.isEmpty }
    }

    /// `b` leaves, and one more clash, on Risks, folds the copies there are: the one that's left.
    func foldedOnceAlone(_ a: CollabMac, _ b: CollabMac) async throws -> NexusCore.Canvas {
        let risks = try topic(a, "Risks")
        try await leaves(b, alone: a)
        try a.saveToDisk()
        a.rename(risks, "Risks (Ana)")
        try agentClashes(a) { $0.nodes[risks]?.text = "Risks (agent)" }
        let copies = changedOnDiskCopies(a)
        #expect(copies.count == 1)
        return try #require(copies.first)
    }

    /// Three clashes on one canvas while it's open: one "(changed on disk)" canvas, holding the
    /// file's latest side; the window keeps its own; the others get the same; the file too.
    /// Ben's document is closed meanwhile: with someone else connected a copy isn't reused (D727).
    @Test func repeatedClashesWithTheFileReuseOneChangedOnDiskCanvas() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        try await leaves(b, alone: a)
        for i in 1...3 {
            a.rename(pricing, "Pricing (Ana \(i))")
            try agentEdits(a, pricing, "Pricing (agent \(i))")
            #expect(try a.diskChanged() == nil)
        }
        let copies = changedOnDiskCopies(a)
        #expect(copies.count == 1, "\(copies.map(\.title))")
        #expect(copies.first?.nodes[pricing]?.text == "Pricing (agent 3)")
        #expect(a.text(pricing) == "Pricing (Ana 3)" && a.store.model.canvasOrder.count == 2)
        try b.openFile()
        await whenChanged(b.store) {
            b.store.model.canvasOrder.count == 2 && b.text(pricing) == "Pricing (Ana 3)"
                && self.changedOnDiskCopies(b).first?.nodes[pricing]?.text == "Pricing (agent 3)"
        }
        try a.closeFile()
        let file = try a.readFile()
        #expect(file.canvasOrder.count == 2 && file.canvases["c1"]?.nodes[pricing]?.text == "Pricing (Ana 3)")
    }

    /// A "(changed on disk)" canvas someone has touched since isn't reused: the next clash
    /// adds another, and the touched one stays as they left it.
    @Test func aChangedOnDiskCanvasEditedSinceIsKept() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        // Alone, so it's the edit that keeps the copy, not Ben being there (D727).
        try await leaves(b, alone: a)
        a.rename(pricing, "Pricing (Ana 1)")
        try agentEdits(a, pricing, "Pricing (agent 1)")
        #expect(try a.diskChanged() == nil)
        let first = try #require(changedOnDiskCopies(a).first)
        _ = a.store.commitDocument("Rename Canvas", focus: "c1") { d in
            d.canvases[first.id]?.title = "Agent's first try"
        }
        a.rename(pricing, "Pricing (Ana 2)")
        try agentEdits(a, pricing, "Pricing (agent 2)")
        #expect(try a.diskChanged() == nil)
        let kept = try #require(a.store.model.canvases[first.id])
        #expect(kept.title == "Agent's first try" && kept.nodes[pricing]?.text == "Pricing (agent 1)")
        let copies = changedOnDiskCopies(a)
        #expect(copies.count == 1 && copies.first?.nodes[pricing]?.text == "Pricing (agent 2)")
        #expect(a.store.model.canvasOrder.count == 3)
    }

    /// Review of #37, D2, the review's own steps: a clash on Pricing leaves copy 1 with the
    /// file's Pricing; Ana's window saves, so the file now has her Pricing; the agent, reading
    /// that, edits Channels while she does. The second clash's copy has her Pricing, so it
    /// can't take copy 1's place: the file's first Pricing would exist nowhere but in undo.
    @Test func reusingACopyNeverDropsTheFilesSideOfAnEarlierClash() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let channels = try topic(a, "Channels")
        a.rename(pricing, "Pricing (Ana)")
        try agentEdits(a, pricing, "Pricing (f1)")
        #expect(try a.diskChanged() == nil)
        try a.saveToDisk()
        a.rename(channels, "Channels (Ana)")
        try agentEdits(a, channels, "Channels (f2)")
        #expect(try a.diskChanged() == nil)
        let canvases = a.store.model.canvases.values
        #expect(canvases.contains { $0.nodes[pricing]?.text == "Pricing (f1)" }, "the file's first Pricing was dropped")
        #expect(changedOnDiskCopies(a).contains { $0.nodes[channels]?.text == "Channels (f2)" })
        #expect(a.text(pricing) == "Pricing (Ana)" && a.text(channels) == "Channels (Ana)")
        // Ben being there kept both copies (D727). Without him they're folded, and it's still there.
        let copy = try await foldedOnceAlone(a, b)
        #expect(texts([copy]).contains("Pricing (f1)") && texts([copy]).contains("Channels (f2)"))
    }

    /// Review of #37, round 3, D2': as above, but the agent also adds a subtopic under Pricing.
    /// Pricing changed in the file since the base (its subtopics), yet its text, the file's
    /// first value "Pricing (f1)", was never replaced by the file: copy 1 has to stay.
    @Test func reuseComparesTopicsFieldByField() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let channels = try topic(a, "Channels")
        a.rename(pricing, "Pricing (Ana)")
        try agentEdits(a, pricing, "Pricing (f1)")
        #expect(try a.diskChanged() == nil)
        try a.saveToDisk()
        a.rename(channels, "Channels (Ana)")
        var file = try a.readFile()
        var undo = UndoStack()
        _ = try file.canvases["c1"]?.edit("Add", undo: &undo) { e in try e.addChild(of: pricing, text: "Pricing idea") }
        file.canvases["c1"]?.nodes[channels]?.text = "Channels (f2)"
        try CollabMac.write(file, to: try #require(a.fileURL))
        #expect(try a.diskChanged() == nil)
        let canvases = a.store.model.canvases.values
        #expect(canvases.contains { $0.nodes[pricing]?.text == "Pricing (f1)" }, "the file's first Pricing was dropped")
        #expect(changedOnDiskCopies(a).contains { $0.nodes[channels]?.text == "Channels (f2)" })
        // Ben being there kept both copies (D727). Without him the rule decides, field by field.
        let copy = try await foldedOnceAlone(a, b)
        #expect(texts([copy]).contains("Pricing (f1)") && texts([copy]).contains("Channels (f2)"))
    }

    /// Round 3, D2', through canvas settings: both changed the canvas's theme (a settings
    /// clash, the agent's in copy 1); Ana saves; the agent then changes the layout, another
    /// setting, and Channels. The agent's theme was never replaced by the file: copy 1 stays.
    @Test func reuseComparesCanvasSettingsOneByOne() async throws {
        let (a, b) = try await session()
        let channels = try topic(a, "Channels")
        let url = try #require(a.fileURL)
        _ = a.store.commitDocument("Theme", focus: "c1") { d in d.canvases["c1"]?.style.theme = "ana" }
        var file = try a.readFile()
        file.canvases["c1"]?.style.theme = "agent"
        try CollabMac.write(file, to: url)
        #expect(try a.diskChanged() == nil)
        #expect(changedOnDiskCopies(a).first?.style.theme == "agent")
        try a.saveToDisk()
        a.rename(channels, "Channels (Ana)")
        file = try a.readFile()
        file.canvases["c1"]?.layout.structure = .orgDown
        file.canvases["c1"]?.nodes[channels]?.text = "Channels (f2)"
        try CollabMac.write(file, to: url)
        #expect(try a.diskChanged() == nil)
        #expect(a.store.model.canvases.values.contains { $0.style.theme == "agent" }, "the agent's theme was dropped")
        #expect(changedOnDiskCopies(a).contains { $0.nodes[channels]?.text == "Channels (f2)" })
        // Ben being there kept both copies (D727). Without him the rule decides, one by one.
        let copy = try await foldedOnceAlone(a, b)
        let fields = copy.nodes.values.flatMap { $0.metadata.map(\.value) }
        #expect(fields.contains { $0.contains("\"agent\"") }, "the agent's theme was dropped")
    }

    /// Review of #37, D3: Ben has the last clash's copy open. The next clash doesn't remove it
    /// from under him; the new copy goes beside it.
    @Test(.timeLimit(.minutes(1))) func aChangedOnDiskCanvasSomeoneHasOpenIsntReplaced() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        a.rename(pricing, "Pricing (Ana 1)")
        try agentEdits(a, pricing, "Pricing (agent 1)")
        #expect(try a.diskChanged() == nil)
        let first = try #require(changedOnDiskCopies(a).first)
        await whenChanged(b.store) { b.store.model.canvases[first.id] != nil }
        let ben = try #require(b.session)
        let anasView = try #require(a.session)
        ben.setPresence(canvas: first.id, selection: [pricing], editing: nil, viewport: nil)
        await whenPresence(anasView) { anasView.people.contains { $0.presence?.canvas == first.id.rawValue } }
        a.rename(pricing, "Pricing (Ana 2)")
        try agentEdits(a, pricing, "Pricing (agent 2)")
        #expect(try a.diskChanged() == nil)
        #expect(a.store.model.canvases[first.id]?.nodes[pricing]?.text == "Pricing (agent 1)", "removed under Ben")
        #expect(changedOnDiskCopies(a).count == 2)
        // Because he has it open, whoever else is there; once he's gone it's folded.
        #expect(anasView.isOpen(first.id))
        let copy = try await foldedOnceAlone(a, b)
        #expect(a.store.model.canvases[first.id] == nil && texts([copy]).contains("Pricing (agent 2)"))
    }
}

/// Resumes a wait once, with whether it was signalled (true) or ran out (false).
@MainActor
final class Once {
    var waiter: CheckedContinuation<Bool, Never>?

    func fire(_ signalled: Bool) {
        waiter?.resume(returning: signalled)
        waiter = nil
    }
}

/// Waits for `register`'s signal. `limit` only guards against a hang (a test that never
/// gets its signal); it isn't a time budget: in the parallel test run other tests can hold
/// the main actor for a minute (runs 46840801235, 46913940877).
@MainActor
func signalled(limit: Duration = .seconds(180), _ register: (Once) -> Void) async -> Bool {
    let once = Once()
    return await withCheckedContinuation { waiter in
        once.waiter = waiter
        register(once)
        Task {
            try? await Task.sleep(for: limit, clock: .suspending)
            once.fire(false)
        }
    }
}

/// Waits, without polling, until `check` holds, looking again whenever `store` changes.
@MainActor
func whenChanged(_ store: DocumentStore, _ check: @escaping @MainActor () -> Bool) async {
    if check() { return }
    let owner = NSObject()
    let ok = await signalled { once in
        store.addObserver(owner) { _ in if check() { once.fire(true) } }
    }
    store.removeObserver(owner)
    #expect(ok, "timed out waiting for the document to change")
}

/// Waits, without polling, until `check` holds, looking again whenever `session` hears about
/// people's presence.
@MainActor
func whenPresence(_ session: CollabSession, _ check: @escaping @MainActor () -> Bool) async {
    if check() { return }
    let before = session.onPresenceChange
    let ok = await signalled { once in
        session.onPresenceChange = {
            before?()
            if check() { once.fire(true) }
        }
    }
    session.onPresenceChange = before
    #expect(ok, "timed out waiting for presence")
}
