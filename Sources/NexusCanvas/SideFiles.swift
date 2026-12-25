import Foundation
import NexusFormat

/// Two notes beside a document's recovery snapshots (D788): which file the snapshots and AI chats
/// kept for its id belong to, and which of them the person has heard aren't shown.
enum SideFiles {
    private static func note(_ name: String, _ documentID: String) -> URL {
        SnapshotStore.directory(documentID: documentID).appending(path: name)
    }

    private static func read(_ name: String, _ documentID: String) -> String? {
        (try? Data(contentsOf: note(name, documentID))).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func write(_ text: String, _ name: String, _ documentID: String) {
        guard read(name, documentID) != text else { return }
        let url = note(name, documentID)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: .atomic)
    }

    /// Whether what's kept for that id is another file's, which is still there: a copy made in the
    /// Finder has the original's id. A copy that's given a password takes an id of its own, and
    /// leaves the original's plain files alone. Nothing is unsealed by this (D863).
    static func areAnothers(_ documentID: String, _ fileURL: URL?) -> Bool {
        guard let fileURL, let path = read("owner", documentID),
            FileManager.default.fileExists(atPath: path)
        else { return false }
        return CollabCenter.match(URL(fileURLWithPath: path), fileURL) == .different
    }

    /// The path noted there.
    static func owner(_ documentID: String) -> String? { read("owner", documentID) }

    /// The document's file was found to be at `path` (`Places`): the note follows, if there is one.
    static func moveOwner(_ documentID: String, _ path: String) {
        if read("owner", documentID) != nil { write(path, "owner", documentID) }
    }

    /// The document at `fileURL` was saved: what's kept for it is its own, unless another has it.
    static func claim(_ documentID: String, _ fileURL: URL?) {
        guard let path = fileURL?.path(percentEncoded: false), !areAnothers(documentID, fileURL),
            ChatStore.hasFiles(documentID) || !SnapshotStore.list(documentID: documentID).isEmpty
        else { return }
        write(path, "owner", documentID)
    }

    /// Notes that the person has heard of these files. False when they had of all of them.
    @discardableResult
    static func mention(_ files: [String], _ documentID: String) -> Bool {
        let before = Set((read("mentioned", documentID) ?? "").split(separator: "\n").map(String.init))
        let now = before.union(files)
        guard now != before else { return false }
        write(now.sorted().joined(separator: "\n"), "mentioned", documentID)
        return true
    }
}
