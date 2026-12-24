import Foundation

/// The text still being typed in a topic, or in the note's or the legend's popover, kept when its document closes or the app leaves the
/// screen (D784). Here rather than in NexusTouch so the package tests reach it on the Mac.
@MainActor
public enum TypedText {
    /// Ends the typing in `controller`, its text committed, and calls `count` when the document
    /// has an edit it hasn't been told of.
    ///
    /// `UIDocument` hears of an edit only when the undo manager closes the edit's group, at the
    /// end of the turn it was made in. Closed or saved before that, it finds nothing changed and
    /// writes nothing. So an edit whose group is still open is counted by hand (`count` calls
    /// `updateChangeCount`), be it this text or one made just before in the same turn.
    public static func keep(_ controller: CanvasController, undoManager: UndoManager?, count: () -> Void) {
        if controller.mode == .edit { controller.commitEdit() }
        controller.savePopoverDraft()
        if let undoManager, undoManager.groupingLevel > 0 { count() }
    }
}
