import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusScene

/// A map closed while a topic is being typed keeps the text (D784): the edit is made and counted
/// before the document is asked to close. `WindowsTests` closes real documents on the iPad.
@MainActor
@Suite struct TypedTextTests {
    /// A document's undo manager, its groups opened and closed by the test as a turn does.
    let undoManager = UndoManager()
    let h = CanvasHarness(model: launchPlanDocument())

    init() {
        undoManager.groupsByEvent = false
        let um = undoManager
        h.store.undoRegistrar = UndoManagerRegistrar { um }
    }

    var root: String { h.canvas.nodes[h.canvas.root]?.text ?? "" }

    func type(_ text: String) {
        h.controller.select(h.canvas.root)
        h.controller.beginEditing(replacingWith: "")
        h.controller.editorTextDidChange(text)
    }

    @Test func textBeingTypedIsMadeAnEditAndCounted() {
        undoManager.beginUndoGrouping()
        type("Typed just before")
        var counted: [String] = []
        TypedText.keep(h.controller, undoManager: undoManager) { counted.append(root) }
        #expect(counted == ["Typed just before"], "counted once, with the text in the map")
        #expect(h.controller.mode == .select)
        undoManager.endUndoGrouping()
    }

    /// Return, then the close button, before the turn ends.
    @Test func anEditMadeInTheSameTurnIsCounted() {
        undoManager.beginUndoGrouping()
        type("Just committed")
        h.controller.commitEdit()
        var counts = 0
        TypedText.keep(h.controller, undoManager: undoManager) { counts += 1 }
        #expect(counts == 1)
        undoManager.endUndoGrouping()
    }

    /// The document has heard of these itself, or there is nothing to hear: closing a map that
    /// was only looked at must not write it.
    @Test func nothingNewIsntCounted() {
        var counts = 0
        TypedText.keep(h.controller, undoManager: undoManager) { counts += 1 }
        undoManager.beginUndoGrouping()
        type("Earlier")
        h.controller.commitEdit()
        undoManager.endUndoGrouping()
        TypedText.keep(h.controller, undoManager: undoManager) { counts += 1 }
        #expect(counts == 0)
    }
}
