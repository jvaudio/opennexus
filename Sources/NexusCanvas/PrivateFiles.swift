import Darwin
import Foundation
import os

/// Content of a document that has to lie in a file of its own for a while: an audio note as it's
/// recorded, an attachment as Quick Look shows it. The system reads and writes those by their path, so
/// they can't be sealed with the document's password meanwhile. Each is removed as soon as it's done
/// with, and what a crash or a kill left is removed at the next launch.
///
/// Two copies of the app can run at once on a Mac (a release and a development build, which share their
/// container), so each holds a lock on a file in its folder for as long as it runs: a folder whose lock is
/// held isn't a leftover. The system lets go of it however the app ends.
public struct PrivateFiles: Sendable {
    /// The app's.
    public static let shared = PrivateFiles(root: FileManager.default.temporaryDirectory)

    /// Everything this launch makes is in a folder of its own, so the next can tell what was left.
    private let folder: URL
    private let all: URL
    private let root: URL
    #if os(macOS)
    private let running = Running()
    #endif

    /// The app's own name, as the temporary folder is shared with others where the app isn't sandboxed.
    static let name = "com.opennexus.OpenNexus.private"
    /// The locked file's. It's empty.
    static let lockName = ".running"
    /// How long something with no lock to tell by must have lain untouched to be taken for left.
    static let untouched: TimeInterval = 10 * 60

    init(root: URL) {
        self.root = root
        all = root.appending(path: Self.name)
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
        #if os(macOS)
        // Held before there's anything in the folder to lose.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        running.hold(folder.appending(path: Self.lockName))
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

    /// At launch: what an earlier one left, but not what another copy that runs now has. Also audio notes
    /// from before they had this place: nothing says whether one of those is still being recorded, so only
    /// those not modified in the last ten minutes. Only what has a name this app gives, and nothing by way of
    /// a link.
    public func removeLeftovers() {
        let files = FileManager.default
        if Self.isFolder(all) {
            for old in (try? files.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)) ?? []
            where Self.isOwn(old) && old.lastPathComponent != folder.lastPathComponent && Self.isFolder(old) {
                #if os(macOS)
                Running.withLeft(old, lock: old.appending(path: Self.lockName), wasLeft: Self.isUntouched(old)) {
                    try? files.removeItem(at: old)
                }
                #else
                // Only one copy of the app runs here.
                try? files.removeItem(at: old)
                #endif
            }
        }
        let note = "opennexus-note-"
        for old in (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        where old.pathExtension == "m4a" && old.lastPathComponent.hasPrefix(note) {
            let id = old.deletingPathExtension().lastPathComponent.dropFirst(note.count)
            guard UUID(uuidString: String(id)) != nil, Self.type(old) == .typeRegular, Self.isUntouched(old)
            else { continue }
            try? files.removeItem(at: old)
        }
    }

    /// As the app quits: everything this launch made.
    public func removeAll() {
        guard Self.isFolder(all), Self.isFolder(folder) else { return }
        try? FileManager.default.removeItem(at: folder)
        #if os(macOS)
        running.letGo()
        #endif
    }

    private static func isUntouched(_ url: URL) -> Bool {
        let modified = (try? FileManager.default.attributesOfItem(atPath: path(url)))?[.modificationDate] as? Date
        return modified.map { Date().timeIntervalSince($0) > untouched } ?? false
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

#if os(macOS)
/// A lock on an empty file, held as long as the file is open: until the app ends, however it does.
private final class Running: Sendable {
    private let file = OSAllocatedUnfairLock<Int32?>(initialState: nil)

    deinit { letGo() }

    /// Makes the file and holds its lock, in one step. Once; if it can't, the folder counts as left only
    /// after a while (`PrivateFiles.untouched`).
    func hold(_ url: URL) {
        file.withLock { fd in
            guard fd == nil else { return }
            let new = Self.open(url, creating: true)
            if new >= 0 { fd = new }
        }
    }

    func letGo() {
        file.withLock { fd in
            if let fd { close(fd) }
            fd = nil
        }
    }

    /// Runs `body` if nothing that runs has `folder`, holding its lock meanwhile. With no lock file in it
    /// (its maker was only about to make it, or couldn't), `wasLeft` decides.
    static func withLeft(_ folder: URL, lock url: URL, wasLeft: Bool, _ body: () -> Void) {
        let fd = open(url, creating: false)
        if fd >= 0 {
            body()
            close(fd)
        } else if fd == -ENOENT, wasLeft {
            body()
        }
    }

    /// Opens and locks at once, without waiting, and without following a link. If it can't, the error's
    /// number, negative.
    private static func open(_ url: URL, creating: Bool) -> Int32 {
        let flags = O_RDWR | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC | (creating ? O_CREAT : 0)
        let fd = Darwin.open(url.path(percentEncoded: false), flags, 0o600)
        return fd >= 0 ? fd : -errno
    }
}
#endif
