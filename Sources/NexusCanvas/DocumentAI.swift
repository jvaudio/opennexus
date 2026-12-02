import Foundation
import NexusAI
import NexusCore
import Observation

/// One open document's AI (OPN-315): its lock and the one router every controller of the
/// document uses (`CanvasController.ai`), so a provider made for this document serves no
/// other. The `DocumentStore` owns it and keeps the lock in step with the document. The
/// lock reads, in this order:
/// - nil (locked) once the document has closed (`close()`), for good;
/// - nil (locked) while the content is unread or sealed by a password: a store made before
///   its file is read (`DocumentStore(unread:)`), an encrypted document waiting for its
///   password, one locked again (`DocumentStore.seal(showing:)`). Nothing published before
///   real content is read can read unlocked: the placeholder's flag is never used;
/// - true (locked) while the document is in a live session (M46): the session doesn't carry
///   the flag to the others yet, so a document in one counts as locked, whoever locked it;
/// - otherwise the document's own flag (`DocumentModel.aiLocalOnly`, OPN-126).
///
/// **Only the lock control unlocks.** On this device, only the control (the AI panel's
/// switch, File › Use Only On-Device AI for This Document, through `setAILocalOnly`) and
/// the first read of a document's file can take it from locked to unlocked. Reading the file
/// again (Revert To Saved, a version restored, a reload, an unlock with the password) and a
/// merge from disk may lock it but never unlock it: when the file read is unlocked and this
/// copy was locked, the copy stays locked and the document is marked edited, so the next
/// save writes the lock.
///
/// The control acts only where the flag governs (`flagGoverns`): not while the content is
/// sealed, not in a live session, not once closed. There it shows the lock (`locksCloud`).
///
/// Nothing chooses a provider yet (routing slices R3 and R4): the router answers with
/// Apple's on-device model, as before.
@MainActor
@Observable
public final class DocumentAI {
    /// The document's lock, as every provider made for it reads it.
    @ObservationIgnored public let lock: DocumentLock
    /// The document's one router.
    @ObservationIgnored public let router: AIRouter
    /// The document's own flag, as last read from its content or set by the control.
    public private(set) var localOnly: Bool
    /// The document is in a live session.
    public private(set) var inSession = false
    /// The content is unread, or sealed by a password.
    public private(set) var sealed: Bool
    /// The document has closed.
    public private(set) var isClosed = false
    /// Real content has been read: a later read may lock, never unlock.
    @ObservationIgnored private var hasRead: Bool
    /// Every value published to the lock, as it's published (tests watch every step).
    @ObservationIgnored package var onPublish: ((Bool?) -> Void)?

    /// For content in hand: its flag is the lock.
    init(read localOnly: Bool, onDevice: any AIEngine = AppleEngine()) {
        self.localOnly = localOnly
        sealed = false
        hasRead = true
        lock = DocumentLock(localOnly)
        router = AIRouter(lock: lock, onDevice: onDevice)
    }

    /// For a document whose content isn't read yet: locked (nil) until it is.
    init(unread: Void, onDevice: any AIEngine = AppleEngine()) {
        localOnly = false
        sealed = true
        hasRead = false
        lock = DocumentLock(nil)
        router = AIRouter(lock: lock, onDevice: onDevice)
    }

    /// Whether a provider off this device may have the document's content now: the lock as
    /// its next request will read it.
    public var allowsCloud: Bool { lock.allowsCloud }

    /// Whether the document counts as locked for AI, for any reason: what the lock control
    /// shows. The same as `!allowsCloud`, but observable.
    public var locksCloud: Bool { isClosed || sealed || inSession || localOnly }

    /// Whether the document's own flag is what governs the lock now, so the control may
    /// change it: the content is read, there's no live session, the document is open.
    public var flagGoverns: Bool { !isClosed && !sealed && !inSession }

    /// The document's content was read from its file (opened, reverted, a version restored,
    /// reloaded, unlocked with its password). Returns the flag the document keeps: the
    /// file's on the first read, and afterwards the file's or this copy's lock, whichever
    /// locks. One step: the lock goes from what it was to the kept flag.
    func read(fileFlag: Bool) -> Bool {
        let kept = hasRead ? fileFlag || localOnly : fileFlag
        hasRead = true
        sealed = false
        localOnly = kept
        publish()
        return kept
    }

    /// A new document, with no file: what it holds is its content, read for the first time.
    /// Nothing once content has been read.
    func adoptNew(_ localOnly: Bool) {
        guard !hasRead else { return }
        _ = read(fileFlag: localOnly)
    }

    /// The document's own flag changed (the lock control). Ignored while sealed: the
    /// placeholder's flag isn't the document's.
    func flag(_ localOnly: Bool) {
        guard !sealed else { return }
        self.localOnly = localOnly
        publish()
    }

    /// The document joined or left a live session.
    func session(_ on: Bool) {
        inSession = on
        publish()
    }

    /// The document's content is sealed by a password, unread or locked again: its lock can't
    /// be read, so it counts as locked until the content is read again.
    public func contentSealed() {
        sealed = true
        publish()
    }

    /// The document closed: its lock reads as locked from now on, whatever follows.
    public func close() {
        isClosed = true
        lock.close()
        onPublish?(nil)
    }

    /// The lock as the document stands.
    private func publish() {
        guard !isClosed else { return }
        let value: Bool? = sealed ? nil : localOnly || inSession
        lock.set(value)
        onPublish?(value)
    }
}
