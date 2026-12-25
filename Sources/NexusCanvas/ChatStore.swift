import Foundation
import NexusCore
import NexusFormat

/// AI chats kept on this device rather than in the document (Settings › Privacy & Data).
/// Moved here from the Mac app in M47b so the iPad keeps them the same way.
public enum ChatStore {
    /// Where a test keeps them instead.
    @TaskLocal static var testDirectory: URL?

    public static var directory: URL {
        if let testDirectory { return testDirectory }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(
            path: "OpenNexus/Chats")
    }

    /// A document without a password keeps its chats in `<id>.json`. One with a password keeps them
    /// in `<id>.<key's tag>.sealed`: a copy with the same id and another password has a file of its
    /// own, and neither writes the other's (D788). The two kinds never share a name, so writing plain
    /// ones can't touch a sealed file (D863).
    static func url(_ id: String, _ key: PackageCrypto.Key? = nil) -> URL {
        directory.appending(path: key.map { "\(id).\($0.info.tag).sealed" } ?? "\(id).json")
    }

    /// How many files sealed with other passwords are kept for a document, and how many set aside.
    static let othersKept = 5

    /// Written as `seal` says: sealed with the document's key while it has a password, and not
    /// at all while it's locked (D730). No chats don't make a file, or take the place of one that
    /// can't be opened: that isn't the same as an empty one. False when they couldn't be written, or
    /// what's there can't be read now: that may be more than these, so nothing takes its place.
    @discardableResult
    static func save(_ chats: [AIChat], documentID: String, seal: FileSeal) -> Bool {
        guard !seal.isWithheld else { return true }
        let place = url(documentID, seal.sealingKey)
        let old = try? Data(contentsOf: place)
        if chats.isEmpty, old.flatMap({ parsed($0, documentID, seal.sealingKey) }) == nil { return true }
        if old == nil, exists(place) { return false }
        if let old, parsed(old, documentID, seal.sealingKey) == nil, !setAside(place) { return false }
        return put(encoded(chats), documentID, seal.sealingKey)
    }

    private static func encoded(_ chats: [AIChat]) -> Data {
        CanonicalJSON.data(.object(["chats": .array(chats.map(\.json))]))
    }

    /// The document's own. `seal`: the document's. Those kept in the clear are read until they've
    /// been sealed (`settle`).
    static func load(documentID: String, seal: FileSeal) -> [AIChat] {
        guard !seal.isWithheld else { return [] }
        for key in [seal.sealingKey, nil] {
            if let d = try? Data(contentsOf: url(documentID, key)), let chats = parsed(d, documentID, key) {
                return chats
            }
        }
        return []
    }

    /// Whether some are kept that can't be read now (the file's permissions, say), so `load` hasn't got them.
    static func isUnreadable(documentID: String, seal: FileSeal) -> Bool {
        guard !seal.isWithheld else { return false }
        return [seal.sealingKey, nil].contains { isUnreadable(url(documentID, $0)) }
    }

    private static func isUnreadable(_ url: URL) -> Bool { exists(url) && (try? Data(contentsOf: url)) == nil }

    enum Settled { case nothingToTake, taken, failed }

    /// The document's chats are sealed with its `key`. `change`: it was set or changed here, and those in
    /// the old form are sealed with it. Nil: the document opened, and plain ones are, if it has none
    /// of its own or they're later (a version with a password was restored). Nothing sealed is ever
    /// written in the clear (D863). A file sealed with another key stays as it is, since a copy may
    /// still have that password (D788). A plain one goes once it's sealed, unless it's `another`
    /// document's.
    /// `source`: the id it had, when it was a copy and has just been given its own.
    static func settle(
        documentID: String, key: PackageCrypto.Key, another: Bool, change: PasswordChange?,
        from source: String? = nil
    ) -> Settled {
        let own = url(documentID, key)
        var result = Settled.nothingToTake
        if !exists(own), let data = try? Data(contentsOf: url(source ?? documentID, change?.old)),
            let found = content(data, source ?? documentID, change?.old)
        {
            result = put(found, documentID, key) ? .taken : .failed
        }
        let plain = url(documentID)
        if source == nil, !another, let left = try? Data(contentsOf: plain),
            let data = try? Data(contentsOf: own), let ours = content(data, documentID, key)
        {
            // One that says something else was written by an earlier version, or while the document had
            // no password. The later of the two is the document's, and the other is kept, sealed.
            if ours != left, list(left) != nil, modified(plain) > modified(own) {
                guard keep(ours, documentID, key), put(left, documentID, key) else { return .failed }
                result = .taken
            } else if ours != left, !keep(left, documentID, key) {
                return .failed
            }
            try? FileManager.default.removeItem(at: plain)
        }
        return result
    }

    /// Copies the chats kept for `source` to `documentID`, a document with an id of its own from now on
    /// (D876): those its own keys `open` open, or plain ones, written as its file will be (`seal`). What's
    /// sealed is never written in the clear (D863). False when they couldn't be written, or read.
    static func take(
        from source: String, to documentID: String, open: [PackageCrypto.Key], seal: PackageCrypto.Key?
    ) -> Bool {
        guard !exists(url(documentID, seal)) else { return true }
        var keys: [PackageCrypto.Key?] = open
        keys.append(nil)
        for key in keys {
            if isUnreadable(url(source, key)) { return false }
            guard let data = try? Data(contentsOf: url(source, key)), let found = content(data, source, key) else {
                continue
            }
            if key != nil, seal == nil { continue }
            return put(found, documentID, seal)
        }
        return true
    }

    /// The names of those kept for that id that a document with `key` isn't shown: sealed with another
    /// one, or set aside.
    static func hidden(_ documentID: String, for key: PackageCrypto.Key?) -> [String] {
        others(documentID, than: key).map(\.lastPathComponent)
            + names().filter { $0.hasPrefix("\(documentID).") && $0.contains(".unopened") }
    }

    /// Whether any chats are sealed with that key, whichever document they're of, or it can't be told.
    static func keepsAny(sealedWith info: PackageCrypto.Info) -> Bool {
        guard let names = SnapshotStore.names(in: directory) else { return true }
        return names.contains { $0.contains(".\(info.tag).") }
    }

    // MARK: Files

    private static func names() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Whether anything is kept for that id.
    static func hasFiles(_ documentID: String) -> Bool {
        exists(url(documentID)) || !hidden(documentID, for: nil).isEmpty
    }

    /// The document's files sealed with keys other than `key`.
    private static func others(_ documentID: String, than key: PackageCrypto.Key?) -> [URL] {
        names().filter { $0.hasPrefix("\(documentID).") && $0.hasSuffix(".sealed") }
            .map { directory.appending(path: $0) }
            .filter { $0.lastPathComponent != key.map { url(documentID, $0).lastPathComponent } }
    }

    private static func put(_ content: Data, _ documentID: String, _ key: PackageCrypto.Key?) -> Bool {
        guard let out = sealed(content, documentID, key) else { return false }
        let place = url(documentID, key)
        let new = key != nil && !exists(place)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? out.write(to: place, options: .atomic)) != nil else { return false }
        if new {
            for old in others(documentID, than: key).sorted(by: { modified($0) > modified($1) }).dropFirst(othersKept) {
                try? FileManager.default.removeItem(at: old)
            }
        }
        return true
    }

    private static func sealed(_ content: Data, _ documentID: String, _ key: PackageCrypto.Key?) -> Data? {
        guard let key else { return content }
        // Its version is always 1: going back to earlier chats isn't detected.
        return try? PackageCrypto.seal(content, with: key, as: .init(document: documentID, role: "chats", version: 1))
    }

    /// What a file holds: as it is when it's in the clear; nil when `key` doesn't open it, it's another
    /// document's, or it's damaged.
    private static func content(_ file: Data, _ documentID: String, _ key: PackageCrypto.Key?) -> Data? {
        var content = file
        if let b = PackageCrypto.binding(of: file) {
            guard b.document == documentID, b.role == "chats", let key, let c = try? PackageCrypto.open(file, with: key)
            else { return nil }
            content = c
        }
        return list(content) == nil ? nil : content
    }

    private static func list(_ content: Data) -> [JSONValue]? {
        guard let v = try? CanonicalJSON.parse(content), var r = try? ObjectReader(v, path: "chats") else { return nil }
        return try? r.array("chats")
    }

    private static func parsed(_ file: Data, _ documentID: String, _ key: PackageCrypto.Key?) -> [AIChat]? {
        content(file, documentID, key).flatMap(list)?.enumerated().compactMap {
            try? AIChat(json: $1, path: "chats[\($0)]")
        }
    }

    // MARK: Set aside

    /// `<name>.unopened`, `.unopened-2` and so on, oldest first; the next one's number.
    private static func aside(_ url: URL) -> (kept: [URL], next: URL) {
        let base = url.lastPathComponent + ".unopened"
        let numbered = names().compactMap { name -> (Int, URL)? in
            guard name.hasPrefix(base) else { return nil }
            let rest = name.dropFirst(base.count)
            guard let n = rest.isEmpty ? 1 : Int(rest.dropFirst()) else { return nil }
            return (n, directory.appending(path: name))
        }
        .sorted { $0.0 < $1.0 }
        let next = (numbered.last?.0 ?? 0) + 1
        return (numbered.map(\.1), directory.appending(path: base + (next == 1 ? "" : "-\(next)")))
    }

    /// The document's own file that its key doesn't open is damaged. It's kept (D757, D769).
    private static func setAside(_ url: URL) -> Bool {
        let (kept, next) = aside(url)
        guard (try? FileManager.default.moveItem(at: url, to: next)) != nil else { return false }
        for old in kept.dropLast(othersKept - 1) { try? FileManager.default.removeItem(at: old) }
        return true
    }

    /// Keeps `content`, which was in the clear, sealed beside the document's own.
    private static func keep(_ content: Data, _ documentID: String, _ key: PackageCrypto.Key?) -> Bool {
        let (kept, next) = aside(url(documentID, key))
        guard let out = sealed(content, documentID, key), (try? out.write(to: next, options: .atomic)) != nil else {
            return false
        }
        for old in kept.dropLast(othersKept - 1) { try? FileManager.default.removeItem(at: old) }
        return true
    }

    public static func clearAll() { try? FileManager.default.removeItem(at: directory) }
}
