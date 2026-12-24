import Foundation
import NexusFormat
import NexusScene
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-337 (D726) and OPN-338, item 4 (D727): repeated clashes with the file leave one
/// "(changed on disk)" canvas, which keeps what the file held before, and nothing is folded
/// while someone else is connected.
extension CollabFileTests {
    /// The file as the agent leaves it: read, changed by `edit`, written, and heard of by the
    /// open window, which clashes with it.
    func agentClashes(_ m: CollabMac, _ edit: (inout NexusCore.Canvas) -> Void) throws {
        var file = try m.readFile()
        if var c = file.canvases["c1"] {
            edit(&c)
            file.canvases["c1"] = c
        }
        try CollabMac.write(file, to: try #require(m.fileURL))
        #expect(try m.diskChanged() == nil, "a clash")
    }

    /// Every topic's text on `canvases`.
    func texts(_ canvases: [NexusCore.Canvas]) -> [String] { canvases.flatMap { $0.nodes.values.map(\.text) } }

    func headings(_ canvas: NexusCore.Canvas) -> [NodeID] {
        canvas.nodes.filter { $0.value.text.hasPrefix("From the file at ") }.map(\.key)
    }

    /// The ticket's loop: an agent rewrites a topic and the canvas's theme while Ana changes
    /// both, and her autosave comes between, so each of the file's values was replaced by her
    /// save and not by the file. One copy canvas throughout, and every value is still there, in
    /// the window, in the file and for Ben when he comes back.
    @Test func aLoopOfClashesLeavesOneCopyThatHoldsEveryValue() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        try await leaves(b, alone: a)
        let rounds = 1...20
        for i in rounds {
            a.rename(pricing, "Pricing (Ana \(i))")
            _ = a.store.commitDocument("Theme", focus: "c1") { $0.canvases["c1"]?.style.theme = "ana-\(i)" }
            try agentClashes(a) { c in
                c.nodes[pricing]?.text = "Pricing (agent \(i))"
                c.style.theme = "agent-\(i)"
            }
            #expect(changedOnDiskCopies(a).count == 1, "round \(i)")
            #expect(a.store.model.canvasOrder.count == 2, "round \(i)")
            try a.saveToDisk()
        }
        func holdsEverything(_ d: DocumentModel) -> [String] {
            let all = Set(texts(Array(d.canvases.values)))
            let themes = d.canvases.values.map { $0.style.theme }
            let fields = d.canvases.values.flatMap { $0.nodes.values.flatMap { $0.metadata.map(\.value) } }
            return rounds.flatMap { i -> [String] in
                let theme = "agent-\(i)"
                let kept = themes.contains(theme) || fields.contains { $0.contains("\"\(theme)\"") }
                return (all.contains("Pricing (agent \(i))") ? [] : ["text \(i)"]) + (kept ? [] : ["theme \(i)"])
            }
        }
        #expect(holdsEverything(a.store.model) == [], "dropped")
        let copy = try #require(changedOnDiskCopies(a).first)
        #expect(copy.nodes[pricing]?.text == "Pricing (agent 20)", "the latest reading")
        #expect(copy.style.theme == "agent-20")
        #expect(copy.validate() == [])
        #expect(a.text(pricing) == "Pricing (Ana 20)")
        try b.openFile()
        await whenChanged(b.store) { sharedCanonical(b.store.model) == sharedCanonical(a.store.model) }
        try a.closeFile()
        #expect(holdsEverything(try a.readFile()) == [])
    }

    /// Where a value goes: under the topic it belonged to, under a heading that says when the
    /// file was read, in the reader's time format. The same value again is kept once.
    @Test func anEarlierValueIsKeptUnderWhenTheFileWasRead() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        try await leaves(b, alone: a)
        let s = try #require(a.session)
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        for (i, value) in ["one", "two", "one", "two", "three"].enumerated() {
            s.now = { start.addingTimeInterval(Double(i) * 60) }
            a.rename(pricing, "Pricing (Ana \(i))")
            try agentClashes(a) { $0.nodes[pricing]?.text = "Pricing (\(value))" }
            try a.saveToDisk()
        }
        let copy = try #require(changedOnDiskCopies(a).first)
        #expect(copy.nodes[pricing]?.text == "Pricing (three)")
        let under = (copy.nodes[pricing]?.children ?? []).filter { headings(copy).contains($0) }
        let times = [0.0, 60].map {
            start.addingTimeInterval($0).formatted(date: .omitted, time: .shortened)
        }
        #expect(under.compactMap { copy.nodes[$0]?.text } == times.map { "From the file at \($0)" })
        let values = under.map { (copy.nodes[$0]?.children ?? []).compactMap { copy.nodes[$0]?.text } }
        #expect(values == [["Pricing (one)"], ["Pricing (two)"]])
        #expect(headings(copy).count == 2, "nowhere else")
    }

    /// Ana deleted Pricing; the agent, who hadn't seen that, renamed it, gave it a note and a
    /// subtopic. After her save only the copy canvas has it. The next clash is about another
    /// topic: Pricing is kept whole.
    @Test func aTopicOnlyTheEarlierCopyHadIsKeptWhole() async throws {
        let (a, b) = try await session()
        let (pricing, channels) = (try topic(a, "Pricing"), try topic(a, "Channels"))
        try await leaves(b, alone: a)
        a.controller.select(pricing)
        a.controller.deleteSelection(keepChildren: false)
        #expect(a.text(pricing) == nil)
        try agentClashes(a) { c in
            var undo = UndoStack()
            _ = try? c.edit("Add", undo: &undo) { e in try e.addChild(of: pricing, text: "Agent's idea") }
            c.nodes[pricing]?.text = "Pricing (agent)"
            c.nodes[pricing]?.note = Note(text: "Why this price")
        }
        #expect(texts(changedOnDiskCopies(a)).contains("Agent's idea"))
        try a.saveToDisk()
        a.rename(channels, "Channels (Ana)")
        try agentClashes(a) { $0.nodes[channels]?.text = "Channels (agent)" }
        #expect(changedOnDiskCopies(a).count == 1)
        let copy = try #require(changedOnDiskCopies(a).first)
        #expect(copy.nodes[channels]?.text == "Channels (agent)" && copy.validate() == [])
        let kept = try #require(copy.nodes.values.first { $0.text == "Pricing (agent)" })
        #expect(kept.note == Note(text: "Why this price"))
        let under = kept.children.compactMap { copy.nodes[$0]?.text }
        #expect(under.contains("Agent's idea"))
        let underHeadings = headings(copy).flatMap { copy.nodes[$0]?.children ?? [] }
        #expect(underHeadings.contains { copy.nodes[$0] == kept })
    }

    /// D727 and D726 together. While Ben is connected nothing is reused or folded, so each clash
    /// adds a copy; at the first clash after he leaves they're one, with every value.
    @Test func copiesPileUpWhileSomeoneIsConnectedAndFoldOnceAlone() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        for i in 1...3 {
            a.rename(pricing, "Pricing (Ana \(i))")
            try agentClashes(a) { $0.nodes[pricing]?.text = "Pricing (agent \(i))" }
            #expect(changedOnDiskCopies(a).count == i, "Ben is connected")
            try a.saveToDisk()
        }
        #expect(changedOnDiskCopies(a).allSatisfy { headings($0).isEmpty })
        try await leaves(b, alone: a)
        #expect(changedOnDiskCopies(a).count == 3, "only a clash folds them")
        a.rename(pricing, "Pricing (Ana 4)")
        try agentClashes(a) { $0.nodes[pricing]?.text = "Pricing (agent 4)" }
        #expect(changedOnDiskCopies(a).count == 1)
        let all = texts(changedOnDiskCopies(a))
        for i in 1...4 { #expect(all.contains("Pricing (agent \(i))"), "value \(i) was dropped") }
        try b.openFile()
        await whenChanged(b.store) { sharedCanonical(b.store.model) == sharedCanonical(a.store.model) }
    }

    /// D727 alone. The file itself replaces its first value, so the first copy could be reused
    /// and nothing would be lost; but Ben is connected, and may be typing in it.
    @Test func aCopyIsntReusedWhileSomeoneIsConnected() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        a.rename(pricing, "Pricing (Ana 1)")
        try agentClashes(a) { $0.nodes[pricing]?.text = "Pricing (agent 1)" }
        let first = try #require(changedOnDiskCopies(a).first)
        a.rename(pricing, "Pricing (Ana 2)")
        try agentClashes(a) { $0.nodes[pricing]?.text = "Pricing (agent 2)" }
        #expect(a.store.model.canvases[first.id] == first, "removed while Ben is connected")
        #expect(changedOnDiskCopies(a).count == 2)
        await whenChanged(b.store) { self.changedOnDiskCopies(b).count == 2 }
        // Alone, the next clash takes the place of both; the file replaced each value itself.
        try await leaves(b, alone: a)
        a.rename(pricing, "Pricing (Ana 3)")
        try agentClashes(a) { $0.nodes[pricing]?.text = "Pricing (agent 3)" }
        let last = try #require(changedOnDiskCopies(a).first)
        #expect(changedOnDiskCopies(a).count == 1 && headings(last).isEmpty)
        #expect(last.nodes[pricing]?.text == "Pricing (agent 3)")
    }

    /// Alone, a copy this window has open stays as it is until it isn't open any more, and one
    /// someone has edited stays for good. A copy deleted by hand doesn't come back.
    @Test func aCopyOpenEditedOrDeletedIsLeftAlone() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        try await leaves(b, alone: a)
        let s = try #require(a.session)
        func clash(_ i: Int, on canvas: CanvasID = "c1") throws -> NexusCore.Canvas {
            let before = Set(a.store.model.canvasOrder)
            a.rename(pricing, "Pricing (Ana \(i))")
            s.setPresence(canvas: canvas, selection: [], editing: nil, viewport: nil)
            try agentClashes(a) { $0.nodes[pricing]?.text = "Pricing (agent \(i))" }
            let new = try #require(changedOnDiskCopies(a).first { !before.contains($0.id) })
            try a.saveToDisk()
            return new
        }
        let first = try clash(1)
        let second = try clash(2, on: first.id)
        #expect(a.store.model.canvases[first.id] == first, "open here")
        _ = a.store.commitDocument("Rename Canvas", focus: "c1") { $0.canvases[second.id]?.title = "Mine now" }
        let edited = a.store.model.canvases[second.id]
        let third = try clash(3)
        #expect(a.store.model.canvases[first.id] == nil, "folded once it wasn't open")
        #expect(texts([third]).contains("Pricing (agent 1)"))
        #expect(a.store.model.canvases[second.id] == edited, "edited")
        #expect(changedOnDiskCopies(a).count == 1)
        _ = a.store.commitDocument("Delete Canvas", focus: "c1") { d in
            d.canvases[third.id] = nil
            d.canvasOrder.removeAll { $0 == third.id }
        }
        try a.saveToDisk()
        let fourth = try clash(4)
        #expect(!texts([fourth]).contains("Pricing (agent 1)") && !texts([fourth]).contains("Pricing (agent 3)"))
        #expect(a.store.model.canvases[second.id] == edited)
    }
}
