import Foundation
import NexusFormat

/// Which file on disk the recovery snapshots and AI chats kept for a document id belong to (D788).
/// A path, noted beside the snapshots, and compared as a live session compares its file's
/// (`CollabCenter.match`). Sealed ones are written in the clear only for their owner (D790), so a
/// document is noted only if nothing sealed was there before it (`startsFresh`).
enum SideFiles {
    private static func note(_ documentID: String) -> URL {
        SnapshotStore.directory(documentID: documentID).appending(path: "owner")
    }

    static func owner(_ documentID: String, _ fileURL: URL?) -> SideFileOwner {
        guard let fileURL, let d = try? Data(contentsOf: note(documentID)) else { return .nobody }
        let path = String(decoding: d, as: UTF8.self)
        if path == fileURL.path(percentEncoded: false) { return .me }
        // Moved or renamed while it was closed, or deleted: whether this is it isn't known.
        guard FileManager.default.fileExists(atPath: path) else { return .nobody }
        switch CollabCenter.match(URL(fileURLWithPath: path), fileURL) {
        case .same: return .me
        case .different: return .another
        case .unknown: return .nobody
        }
    }

    /// Whether nothing sealed is kept for that id: what's written from now on is the document's own.
    static func startsFresh(_ documentID: String) -> Bool {
        !ChatStore.keepsOthers(documentID, than: nil)
            && !SnapshotStore.list(documentID: documentID).contains(where: \.encrypted)
    }

    /// The document that owns what's kept was saved at `fileURL`.
    static func claim(_ documentID: String, _ fileURL: URL?) {
        guard let path = fileURL?.path(percentEncoded: false),
            ChatStore.hasFiles(documentID) || !SnapshotStore.list(documentID: documentID).isEmpty
        else { return }
        let url = note(documentID)
        if (try? Data(contentsOf: url)) == Data(path.utf8) { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(path.utf8).write(to: url, options: .atomic)
    }
}
