import Foundation
import NexusAI
import NexusCore

/// One open document's AI (OPN-315): its lock and the one router every controller of the
/// document uses (`CanvasController.ai`), so a provider made for this document serves no
/// other. The `DocumentStore` owns it and keeps the lock in step with the document:
/// - its flag (`DocumentModel.aiLocalOnly`, OPN-126), set from the AI panel or the File
///   menu, read when the document opens or reverts;
/// - a live session (M46): the session doesn't carry the flag to the others yet, so while
///   the document is in one it counts as locked, whoever locked it;
/// - content still sealed by a password (`contentSealed()`): the lock can't be read, so it
///   counts as locked until the content is read;
/// - the document closing (`close()`): locked for good.
///
/// Nothing chooses a provider yet (routing slices R3 and R4): the router answers with
/// Apple's on-device model, as before.
@MainActor
public final class DocumentAI {
    /// The document's lock, as every provider made for it reads it.
    public let lock: DocumentLock
    /// The document's one router.
    public let router: AIRouter
    /// The document's own flag, as last read or set.
    public private(set) var localOnly: Bool
    /// The document is in a live session.
    public private(set) var inSession = false
    /// The document's content is sealed by a password and not read yet.
    public private(set) var sealed = false

    init(localOnly: Bool, onDevice: any AIEngine = AppleEngine()) {
        self.localOnly = localOnly
        lock = DocumentLock(localOnly)
        router = AIRouter(lock: lock, onDevice: onDevice)
    }

    /// Whether a provider off this device may have the document's content now: the lock as
    /// its next request will read it.
    public var allowsCloud: Bool { lock.allowsCloud }

    /// The document's content was read (opened, reverted, unlocked with its password).
    func read(localOnly: Bool) {
        sealed = false
        self.localOnly = localOnly
        publish()
    }

    /// The document's flag changed (the lock control, a merge).
    func flag(_ localOnly: Bool) {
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
    public func close() { lock.close() }

    /// The lock as the document stands: unreadable while sealed, otherwise locked by its flag
    /// or by a live session.
    private func publish() {
        lock.set(sealed ? nil : localOnly || inSession)
    }
}
