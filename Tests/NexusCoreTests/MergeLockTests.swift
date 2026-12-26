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
        Case(false, false, true, true), Case(false, true, false, true), Case(false, true, true, true),
        // Turned off here: it stays off. Turned off there: it stays on here, as with a file that changed (D684).
        Case(true, false, true, false), Case(true, true, false, true), Case(true, false, false, false),
        // Nobody can say which came first.
        Case(nil, false, true, true), Case(nil, true, false, true),
        // As it was.
        Case(true, true, true, true), Case(false, false, false, false), Case(nil, false, false, false),
    ]

    @Test(arguments: cases) func theMergeKeepsTheLock(_ c: Case) {
        let merge = DocumentMerge(
            base: c.base.map { Self.document($0, "Plan") }, current: Self.document(c.mine, "Mine"),
            disk: Self.document(c.theirs, "Theirs"))
        #expect(merge.model.aiLocalOnly == c.isLocked, "\(c)")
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
