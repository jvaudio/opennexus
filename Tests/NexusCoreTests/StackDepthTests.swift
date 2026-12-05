import Foundation
import Testing
import os

@testable import NexusCore

/// OPN-339: the document merge fits on a small thread stack.
///
/// Swift Testing runs tests on Swift concurrency threads, and the app's `SyncEngine` actor
/// merges there too; those threads have 512 KB of stack. `Node` and `Canvas` were each over
/// 1 KB inline, and a debug build gives every temporary copy its own stack slot, so
/// `DocumentMerge.init` → `CanvasMerge.run` → `mergeSettings` → `Canvas.==` took about 520 KB.
/// One more stored field on `DocumentModel` ended NexusCoreTests with SIGBUS in the stack
/// guard page. Their large fields are now kept out of line (`OutOfLine`).
///
/// These run the merge on a thread with half that stack, so the path keeps room for new
/// fields. If the merge outgrows it the test process ends with SIGBUS (EXC_BAD_ACCESS in a
/// "Stack Guard" region) in `mergeOnASmallStack` rather than failing an expectation.
@Suite struct StackDepthTests {
    /// Half a Swift concurrency thread's stack.
    static let budget = 256 * 1024

    /// Runs `body` on a new thread with `stackSize` bytes of stack and returns its result.
    static func onThread<T: Sendable>(stackSize: Int, _ body: @escaping @Sendable () -> T) -> T {
        let result = OSAllocatedUnfairLock<T?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            let value = body()
            result.withLock { $0 = value }
            done.signal()
        }
        thread.stackSize = stackSize
        thread.start()
        done.wait()
        return result.withLock { $0! }
    }

    /// A three-way merge that takes the deepest path: topics and canvas settings changed on
    /// both sides (so `mergeNode`, `repairTree` and the settings clash all run) on a canvas
    /// with a boundary, a summary and relationships ending on them.
    static func deepMerge() -> (clashes: [String], valid: Bool, bothAdded: Bool) {
        var c = sampleCanvas()
        var undo = UndoStack()
        let text = { (t: String) in c.nodes.first { $0.value.text == t }!.key }
        let (pricing, risks, channels) = (text("Pricing"), text("Risks"), text("Channels"))
        let kids = c.nodes[pricing]!.children
        try! c.edit("Setup", undo: &undo) { e in
            let boundary = try e.addBoundary(around: [channels], title: "Reach")
            _ = try e.addSummary(over: Array(kids.prefix(2)), text: "Paid")
            let summary = e.canvas.summaries[0].id
            e.connect(.topic(risks), to: .boundary(boundary), label: "watches")
            e.connect(.summary(summary), to: .boundary(boundary))
        }
        var disk = c
        disk.edit("Rename", undo: &undo) { $0.setText(risks, "Threats (theirs)") }
        try! disk.edit("Add", undo: &undo) { _ = try $0.addChild(of: pricing, text: "Theirs") }
        disk.style.theme = "theirs"
        var current = c
        current.edit("Rename", undo: &undo) { $0.setText(risks, "Threats (mine)") }
        try! current.edit("Add", undo: &undo) { _ = try $0.addChild(of: pricing, text: "Mine") }
        current.style.theme = "mine"
        let m = DocumentMerge(
            base: DocumentModel(canvases: [c]), current: DocumentModel(canvases: [current]),
            disk: DocumentModel(canvases: [disk]))
        let merged = m.model.canvases[c.id]
        let added = Set(merged?.nodes[pricing]?.children.compactMap { merged?.nodes[$0]?.text } ?? [])
        let kinds = m.clashes.map(\.kind.rawValue).sorted()
        return (kinds, merged?.validate().isEmpty == true, added.isSuperset(of: ["Mine", "Theirs"]))
    }

    @Test func mergeOnASmallStack() {
        let result = Self.onThread(stackSize: Self.budget) { Self.deepMerge() }
        // The topic both sides renamed and the canvas settings both sides changed; the
        // subtopics each side added both arrive.
        #expect(result.clashes == ["settings", "topic"])
        #expect(result.valid && result.bothAdded)
    }

    /// The values the merge copies most stay small inline; their large parts are boxed.
    @Test func nodeAndCanvasStaySmallInline() {
        #expect(MemoryLayout<Node>.size <= 512, "Node is \(MemoryLayout<Node>.size) bytes inline")
        #expect(MemoryLayout<Canvas>.size <= 512, "Canvas is \(MemoryLayout<Canvas>.size) bytes inline")
    }

    @Test func outOfLineFieldsCompareAndCopyByValue() {
        var a = Node(text: "A")
        a.style = TopicStyle()
        var b = a
        #expect(a == b && a.hashValue == b.hashValue)
        b.style?.fill = "#ff0000"
        #expect(a.style?.fill == nil && b.style?.fill == "#ff0000" && a != b)
        b.style = nil
        #expect(b.style == nil && a != b)
        a.style = nil
        #expect(a == b)
        var c = Canvas(id: "c1", title: "One")
        let before = c
        c.style.theme = "dark"
        #expect(before.style.theme != "dark" && c != before)
    }
}
