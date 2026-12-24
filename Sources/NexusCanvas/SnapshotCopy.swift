import Foundation
import NexusCore
import NexusFormat

/// A recovery snapshot opened as an untitled copy (Settings › Files & Backup).
@MainActor
public enum SnapshotCopy {
    /// Puts what the snapshot holds in the copy's `store`. `open`: the document in front, whose
    /// key opens the snapshots of an encrypted document.
    public static func fill(_ store: DocumentStore, from s: RecoverySnapshot, open: DocumentStore?) throws {
        store.replace(with: try NexusPackage.read(files: try SnapshotStore.read(s, key: open?.fileSeal.key)))
    }
}
