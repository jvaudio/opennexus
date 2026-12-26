import Foundation

/// The text still being typed in a topic, or in the note's or the legend's popover, kept when its document closes or the app leaves the
/// screen (D784, D882). Here rather than in NexusTouch so the package tests reach it on the Mac.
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
        controller.keepTypedText()
        if let undoManager, undoManager.groupingLevel > 0 { count() }
    }
}

/// How long a document has gone unused, for the idle lock (Settings › Files). An edit is use, and
/// so is typing that isn't an edit yet (D882), and a recording that is running.
public struct IdleClock {
    public private(set) var lastUse: Date
    private var revision = -1
    private var typed = 0

    public init(now: Date = Date()) { lastUse = now }

    /// The document as it is now. `typed`: its windows' `typedCount`s together; `recording`: one of
    /// them listens for Record to Map. True when it was edited since the last look.
    @discardableResult
    public mutating func look(revision: Int, typed: Int, recording: Bool = false, now: Date = Date()) -> Bool {
        let edited = revision != self.revision
        if edited || recording || typed != self.typed { lastUse = now }
        self.revision = revision
        self.typed = typed
        return edited
    }

    public mutating func used(now: Date = Date()) { lastUse = now }

    /// Whether it's been unused for longer than that. 0 minutes: never.
    public func isIdle(minutes: Double, now: Date = Date()) -> Bool {
        minutes > 0 && now.timeIntervalSince(lastUse) > minutes * 60
    }
}
