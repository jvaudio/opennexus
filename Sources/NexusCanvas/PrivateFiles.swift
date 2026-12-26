import Foundation
import os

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

    /// Whether `url` is a file made with `url(named:)` in this launch: directly in a folder that has a name
    /// this app gives, directly in this launch's own, none of them a link. It only looks.
    func owns(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let place = url.standardizedFileURL.deletingLastPathComponent()
        return Self.isOwn(place) && Self.path(place.deletingLastPathComponent()) == Self.path(folder)
            && Self.isFolder(all) && Self.isFolder(folder) && Self.isFolder(place)
    }

    /// Removes a file made with `url(named:)` in this launch, and its folder. Anything else is left alone,
    /// and that is logged: false.
    @discardableResult
    public func remove(_ url: URL) -> Bool {
        guard owns(url) else {
            Logger(subsystem: "org.opennexus", category: "private-files")
                .error("Not removed: a file that isn't in the app's private folder")
            return false
        }
        let place = url.standardizedFileURL.deletingLastPathComponent()
        return (try? FileManager.default.removeItem(at: place)) != nil
    }

    /// At launch: what an earlier one left, also audio notes from before they had this place. Only what
    /// has a name this app gives, and nothing by way of a link.
    public func removeLeftovers() {
        let files = FileManager.default
        if Self.isFolder(all) {
            for old in (try? files.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)) ?? []
            where Self.isOwn(old) && old.lastPathComponent != folder.lastPathComponent && Self.isFolder(old) {
                try? files.removeItem(at: old)
            }
        }
        let note = "opennexus-note-"
        for old in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where old.pathExtension == "m4a" && old.lastPathComponent.hasPrefix(note) {
            let id = old.deletingPathExtension().lastPathComponent.dropFirst(note.count)
            if UUID(uuidString: String(id)) != nil, Self.type(old) == .typeRegular { try? files.removeItem(at: old) }
        }
    }

    /// As the app quits: everything this launch made.
    public func removeAll() {
        guard Self.isFolder(all), Self.isFolder(folder) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Whether it's called as the folders made here are.
    private static func isOwn(_ url: URL) -> Bool { UUID(uuidString: url.lastPathComponent) != nil }

    private static func path(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// What lies there itself: a link isn't followed.
    private static func type(_ url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: path(url)))?[.type] as? FileAttributeType
    }
    private static func isFolder(_ url: URL) -> Bool { type(url) == .typeDirectory }
}
