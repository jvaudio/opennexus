import Foundation
import NexusScene

#if os(macOS)
import AppKit
#endif

/// What the app asks before a document closes whose AI chats couldn't be kept on this device
/// (`SessionFile.losesChats`).
@MainActor
public enum LosingChats {
    public static var closeTitle: String { Loc.t("Close without keeping all AI chats?") }
    public static var closeMessage: String {
        HostDevice.current.says(
            Loc.t("Some chats couldn’t be kept on this Mac. They’ll be lost when this document closes."))
    }
    public static var keepOpen: String { Loc.t("Keep Open") }
    public static var closeAnyway: String { Loc.t("Close Anyway") }

    #if os(macOS)
    /// The first button, and Return, keep everything open; the second loses the chats.
    public static func alert(quitting: Bool) -> NSAlert {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = quitting ? Loc.t("Quit without keeping all AI chats?") : closeTitle
        a.informativeText =
            quitting
            ? Loc.t("Some chats couldn’t be kept on this Mac. They’ll be lost when OpenNexus quits.") : closeMessage
        a.addButton(withTitle: quitting ? Loc.t("Don’t Quit") : keepOpen)
        a.addButton(withTitle: quitting ? Loc.t("Quit Anyway") : closeAnyway)
        a.buttons[1].hasDestructiveAction = true
        return a
    }
    #endif
}

#if os(macOS)
/// Stands between AppKit's answer to `canClose` and whoever asked: a document that may close, but would lose
/// chats, asks the person first.
@MainActor
final class ClosingCheck: NSObject {
    static let answered = #selector(document(_:shouldClose:contextInfo:))
    /// Those AppKit hasn't answered yet: it doesn't keep its delegate.
    private static var waiting: Set<ClosingCheck> = []

    private let delegate: AnyObject
    private let selector: Selector?
    private let context: UnsafeMutableRawPointer?

    init(_ delegate: AnyObject, _ selector: Selector?, _ context: UnsafeMutableRawPointer?) {
        (self.delegate, self.selector, self.context) = (delegate, selector, context)
        super.init()
        Self.waiting.insert(self)
    }

    @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        guard shouldClose, let doc = document as? FileBaseDocument, doc.losesChatsOnClosing
        else { return tell(document, shouldClose) }
        doc.askToLoseChats { self.tell(document, $0) }
    }

    private func tell(_ document: NSDocument, _ closes: Bool) {
        Self.waiting.remove(self)
        guard let selector else { return }
        typealias Callback =
            @convention(c) (AnyObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
        let imp = delegate.method(for: selector)
        unsafeBitCast(imp, to: Callback.self)(delegate, selector, document, closes, context)
    }
}
#endif
