import Foundation

/// Content of a document that has to lie in a file of its own for a while: an audio note as it's
/// recorded, an attachment as Quick Look shows it. The system reads and writes those by their path, so
/// they can't be sealed with the document's password meanwhile. Each is removed as soon as it's done
/// with, and what a crash or a kill left is removed at the next launch.
public struct PrivateFiles: Sendable {
    /// The app's.
    public static let shared = PrivateFiles(root: FileManager.default.temporaryDirectory)

    /// Everything this launch makes is in a folder of its own, so the next can tell what was left.
    private let folder: URL
    private let all: URL
    private let root: URL

    init(root: URL) {
        self.root = root
        all = root.appending(path: "Private")
        folder = all.appending(path: UUID().uuidString)
    }

    /// Where a file called `name` goes, in a new folder only this person's account can open. On the
    /// iPhone and iPad it's also unreadable, once closed, while the device is locked.
    public func url(named name: String) throws -> URL {
        let place = folder.appending(path: UUID().uuidString)
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUnlessOpen
        #endif
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: attributes)
        let last = (name as NSString).lastPathComponent
        return place.appending(path: ["", ".", "..", "/"].contains(last) ? "File" : last)
    }

    /// Removes a file made with `url(named:)`, and its folder.
    public func remove(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    /// At launch: what an earlier one left, also audio notes from before they had this place.
    public func removeLeftovers() {
        let files = FileManager.default
        for old in (try? files.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent != folder.lastPathComponent {
            try? files.removeItem(at: old)
        }
        for old in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("opennexus-note-") && old.pathExtension == "m4a" {
            try? files.removeItem(at: old)
        }
    }

    /// As the app quits: everything this launch made.
    public func removeAll() { try? FileManager.default.removeItem(at: folder) }
}
