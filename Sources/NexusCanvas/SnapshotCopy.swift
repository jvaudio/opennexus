import Foundation
import NexusCore
import NexusFormat

/// A recovery snapshot opened as an untitled copy (Settings › Files & Backup).
@MainActor
public enum SnapshotCopy {
    /// Puts what the snapshot holds in the copy's `store`. `open`: the document in front, whose
    /// key opens the snapshots of an encrypted document. The copy of a document with a password
    /// has the same password, also when the snapshot is from before it was set (D730).
    public static func fill(
        _ store: DocumentStore, from s: RecoverySnapshot, open: DocumentStore?, center: CollabCenter = .shared
    ) throws {
        let key = open?.fileSeal.sealingKey
        var doc = try NexusPackage.read(files: try SnapshotStore.read(s, key: key))
        // An id of its own (D876): what's kept beside the original is the original's, and a password
        // set on the copy mustn't reach it.
        doc.manifestExtra["documentID"] = .string(UUID().uuidString)
        // The AI lock of the original's session stays with the copy (D878).
        let lock = center.lockForCopy(of: s.documentID)
        guard let key, s.encrypted || open?.model.manifestExtra["documentID"] == .string(s.documentID) else {
            store.replace(with: doc)
            return CollabCenter.keep(lock, in: store)
        }
        SessionFile.read(store, doc, key: key)
        CollabCenter.keep(lock, in: store)
    }
}
