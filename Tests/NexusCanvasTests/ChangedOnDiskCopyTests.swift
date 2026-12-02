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

    /// Three clashes on one canvas while it's open: one "(changed on disk)" canvas, holding the
    /// file's latest side; the window keeps its own; the others get the same; the file too.
    @Test func repeatedClashesWithTheFileReuseOneChangedOnDiskCanvas() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        for i in 1...3 {
            a.rename(pricing, "Pricing (Ana \(i))")
            try agentEdits(a, pricing, "Pricing (agent \(i))")
            #expect(try a.diskChanged() == nil)
        }
        let copies = changedOnDiskCopies(a)
        #expect(copies.count == 1, "\(copies.map(\.title))")
        #expect(copies.first?.nodes[pricing]?.text == "Pricing (agent 3)")
        #expect(a.text(pricing) == "Pricing (Ana 3)" && a.store.model.canvasOrder.count == 2)
        try await waitUntil("Ben has the one copy") {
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
        let (a, _) = try await session()
        let pricing = try topic(a, "Pricing")
        a.rename(pricing, "Pricing (Ana 1)")
        try agentEdits(a, pricing, "Pricing (agent 1)")
        #expect(try a.diskChanged() == nil)
        let first = try #require(changedOnDiskCopies(a).first)
        _ = a.store.commitDocument("Rename Canvas", focus: first.id) { d in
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
}
