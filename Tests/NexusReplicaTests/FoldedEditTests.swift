import Foundation
import NexusCore
import Testing

@testable import NexusReplica

/// OPN-382: an edit that was still being typed on a copy canvas when it was folded away brings the
/// canvas back with it, as one that arrives late does (D782).
@Suite struct FoldedEditTests {
    /// The Mac's replica and the iPad's, each with the sample document, after the Mac removed
    /// "Risks" (c2), folded into c1 or not, and the iPad heard.
    static func removed(folded: Bool) -> (mac: Replica, iPad: Replica) {
        let sample = sampleDocument()
        var (mac, seed) = Replica.seed(sample, id: "mac001")
        var iPad = Replica(id: "ipad01")
        _ = iPad.receive(seed)
        var after = mac.doc
        after.canvases["c2"] = nil
        after.canvasOrder.removeAll { $0 == "c2" }
        let ops = mac.record(
            mac.doc.canvasSetPatch(to: after, focus: "c1", actionName: "Fold"), folded: folded ? ["c2": "c1"] : [:])
        _ = iPad.receive(ops, placing: true)
        return (mac, iPad)
    }

    static func type(_ text: String, in e: inout CanvasEditor) { e.setText(e.canvas.root, text) }

    @Test func theCanvasComesBackWithTheEditOnBoth() throws {
        var (mac, iPad) = Self.removed(folded: true)
        #expect(iPad.doc.canvasOrder == ["c1"])
        let steps = iPad.undoStack.count
        let made = iPad.editFolded("c2") { Self.type("Risks (iPad)", in: &$0) }
        let changes = try #require(made)
        #expect(changes.back == ["c2"] && iPad.doc.canvasOrder == ["c1", "c2"])
        let c = try #require(iPad.doc.canvases["c2"])
        #expect(c.nodes[c.root]?.text == "Risks (iPad)" && c.title == "Risks")
        #expect(iPad.undoStack.count == steps, "not a step of its own, as an edit that arrives late isn't")
        // The Mac hears that it's back, and why.
        #expect(mac.receive(changes.ops, placing: true).back == ["c2"])
        #expect(canonical(mac.doc) == canonical(iPad.doc))
        #expect(canonical(iPad.rebuilt()) == canonical(iPad.doc))
        // It isn't folded any more: a second edit there is an ordinary one.
        #expect(iPad.editFolded("c2") { Self.type("Again", in: &$0) } == nil)
    }

    /// Any other removed canvas stays removed (D782), and an edit that changes nothing brings
    /// nothing back.
    @Test func nothingElseComesBack() {
        var deleted = Self.removed(folded: false).iPad
        #expect(deleted.editFolded("c2") { Self.type("Risks (iPad)", in: &$0) } == nil)
        var same = Self.removed(folded: true).iPad
        #expect(same.editFolded("c2") { Self.type("Risks", in: &$0) } == nil)
        #expect(deleted.doc.canvasOrder == ["c1"] && same.doc.canvasOrder == ["c1"])
    }
}
