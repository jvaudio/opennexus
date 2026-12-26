import Foundation
import Testing

@testable import NexusCore

/// OPN-558, D936: what a merge of two copies of a document says of its AI lock, wherever the copies come from.
@Suite struct MergeLockTests {
    static func document(_ isLocked: Bool, _ topic: String) -> DocumentModel {
        var d = DocumentModel(canvases: [Canvas(id: "c1", title: "Plan", rootText: topic)])
        d.aiLocalOnly = isLocked
        return d
    }

    struct Case: Sendable {
        /// Nil: the two have no version in common that's known.
        var base: Bool?
        var mine: Bool
        var theirs: Bool
        var isLocked: Bool
        init(_ base: Bool?, _ mine: Bool, _ theirs: Bool, _ isLocked: Bool) {
            (self.base, self.mine, self.theirs, self.isLocked) = (base, mine, theirs, isLocked)
        }
    }

    static let cases: [Case] = [
        // Turned on since, on either side or both.
        Case(false, false, true, true), Case(false, true, true, true),
        // Turned off on one side, while the other changed under it.
        Case(true, false, true, true),
        // Off on both.
        Case(true, false, false, false), Case(false, false, false, false),
        // On all along.
        Case(true, true, true, true),
        // What both came from isn't known.
        Case(nil, false, true, true), Case(nil, true, true, true), Case(nil, false, false, false),
    ]

    /// D937: locked if either copy is, whichever of them is the one that merges.
    @Test(arguments: cases) func theMergeIsLockedIfEitherCopyIs(_ c: Case) {
        let base = c.base.map { Self.document($0, "Plan") }
        for (mine, theirs) in [(c.mine, c.theirs), (c.theirs, c.mine)] {
            let merge = DocumentMerge(
                base: base, current: Self.document(mine, "Mine"), disk: Self.document(theirs, "Theirs"))
            #expect(merge.model.aiLocalOnly == c.isLocked, "\(c), mine \(mine)")
        }
    }

    /// Why it's on, when nobody chose it, comes with it.
    @Test func theReasonComesWithTheLock() {
        var theirs = Self.document(true, "Theirs")
        theirs.aiLockReason = "session"
        let merge = DocumentMerge(
            base: Self.document(false, "Plan"), current: Self.document(false, "Mine"), disk: theirs)
        #expect(merge.model.aiLockReason == "session")
    }

    static func chat(_ id: String, _ texts: String...) -> AIChat {
        var chat = AIChat(id: id, title: texts.first ?? "Chat")
        chat.messages = texts.map { AIMessage(role: "user", text: $0) }
        return chat
    }

    /// OPN-559: both sides' chats are in the merge, one that went on in one of them as far as it went, and two that
    /// only have an id in common both (D891). Merging the same again changes nothing.
    @Test func theMergeKeepsTheChatsOfBoth() {
        let base = Self.document(false, "Plan")
        var (mine, theirs) = (Self.document(false, "Mine"), Self.document(false, "Theirs"))
        mine.chats = [Self.chat("a", "One"), Self.chat("b", "Mine only"), Self.chat("d", "Here")]
        theirs.chats = [Self.chat("a", "One", "Two"), Self.chat("c", "Theirs only"), Self.chat("d", "There")]
        let merged = DocumentMerge(base: base, current: mine, disk: theirs).model
        let texts = merged.chats.map { $0.messages.map(\.text) }
        #expect(texts == [["One", "Two"], ["Mine only"], ["Here"], ["Theirs only"], ["There"]])
        #expect(Set(merged.chats.map(\.id)).count == 5)
        #expect(DocumentMerge(base: base, current: merged, disk: theirs).model.chats == merged.chats)
        // One side's alone stay as they are.
        #expect(DocumentMerge(base: base, current: mine, disk: base).model.chats == mine.chats)
    }
}
