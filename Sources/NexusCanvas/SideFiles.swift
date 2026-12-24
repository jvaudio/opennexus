import Foundation
import NexusFormat

/// Which file on disk the recovery snapshots and AI chats kept for a document id belong to (D788).
/// A path, noted beside the snapshots the first time a document that has any is saved, and compared
/// as a live session compares its file's (`CollabCenter.match`).
enum SideFiles {
    private static func note(_ documentID: String) -> URL {
        SnapshotStore.directory(documentID: documentID).appending(path: "owner")
    }

    static func owner(_ documentID: String, _ fileURL: URL?) -> SideFileOwner {
        guard let d = try? Data(contentsOf: note(documentID)) else { return .nobody }
        let path = String(decoding: d, as: UTF8.self)
        return CollabCenter.match(URL(fileURLWithPath: path), fileURL) == .same ? .me : .another
    }

    /// The document at `fileURL` was saved: what's kept for it is its own, unless another has it.
    static func claim(_ documentID: String, _ fileURL: URL?) {
        guard let path = fileURL?.path(percentEncoded: false), owner(documentID, fileURL) != .another,
            ChatStore.hasFiles(documentID) || !SnapshotStore.list(documentID: documentID).isEmpty
        else { return }
        let url = note(documentID)
        if (try? Data(contentsOf: url)) == Data(path.utf8) { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(path.utf8).write(to: url, options: .atomic)
    }
}
