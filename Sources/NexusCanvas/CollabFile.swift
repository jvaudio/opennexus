import Foundation
import NexusCore

/// What a document does for its live session, on the Mac (`NexusDocument`) and the iPad
/// (`TouchDocument`, `TouchDocumentModel`) alike: they pass on events and nothing else, so
/// the rule for what the session takes the file to hold (`CollabSession`, OPN-63) lives in
/// one place, and the tests drive the same calls.
@MainActor
public enum SessionFile {
    /// The document opened from its file: back into its session, if it's in one, and
    /// attached to its window.
    @discardableResult
    public static func opened(
        _ controller: CanvasController, documentID: String?, fileURL: URL?, center: CollabCenter = .shared
    ) -> CollabSession? {
        guard let documentID, let s = center.resume(store: controller.store, documentID: documentID, fileURL: fileURL)
        else { return nil }
        controller.attach(s)
        return s
    }

    /// A session was attached to the window (started, joined or resumed): where its file is.
    public static func attached(_ s: CollabSession, fileURL: URL?) {
        s.documentIsAt(fileURL)
    }

    /// A save is starting. `inPlace`: it writes the document's own file (not a copy kept
    /// elsewhere, such as an autosave beside it while changes wait to be kept or discarded).
    public static func willSave(_ store: DocumentStore, inPlace: Bool) {
        guard inPlace else { return }
        session(store)?.fileWillSave(store.model)
    }

    /// That save went through.
    public static func saved(_ store: DocumentStore, to url: URL?, inPlace: Bool) {
        guard inPlace else { return }
        session(store)?.fileSaved(to: url)
    }

    /// The document read its file while open (Revert To Saved, a version restored, a reload).
    public static func read(_ store: DocumentStore, _ doc: DocumentModel) {
        if let s = session(store) { s.fileReverted(doc) } else { store.replace(with: doc) }
    }

    /// The file changed on disk while open. Returns the clashes that kept this copy's version
    /// (for the window's "Updated from disk" toast), or nil when nothing was merged here and
    /// the session said what happened instead.
    public static func changedOnDisk(
        _ store: DocumentStore, _ disk: DocumentModel, base: DocumentModel, focus: CanvasID
    ) -> [String]? {
        if let s = session(store) { return s.fileChanged(disk, base: base, focus: focus) }
        return store.mergeExternal(disk, base: base, focus: focus)
    }

    /// The document closed. `confirmedWrite`: its last save is known to be done (the iPad
    /// says so only when closing).
    public static func closed(documentID: String?, confirmedWrite: Bool = false, center: CollabCenter = .shared) {
        guard let documentID else { return }
        center.suspend(documentID)
        if confirmedWrite { center.confirmFileWrite(documentID) }
    }

    static func session(_ store: DocumentStore) -> CollabSession? { store.collab as? CollabSession }
}
