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
    /// in `<id>.<key's tag>.json`, sealed: a copy with the same id and another password has a file
    /// of its own, and neither writes the other's (D788).
    static func url(_ id: String, _ key: PackageCrypto.Key? = nil) -> URL {
        directory.appending(path: key.map { "\(id).\($0.info.tag).json" } ?? "\(id).json")
    }

    /// How many files sealed with other passwords are kept for a document, and how many set aside.
    static let othersKept = 5

    /// Written as `seal` says: sealed with the document's key while it has a password, and not
    /// at all while it's locked (D730). No chats don't make a file, or take the place of one that
    /// can't be opened: that isn't the same as an empty one.
    static func save(_ chats: [AIChat], documentID: String, seal: FileSeal) {
        guard !seal.isWithheld else { return }
        let place = url(documentID, seal.sealingKey)
        let old = try? Data(contentsOf: place)
        if chats.isEmpty, old.flatMap({ parsed($0, documentID, seal.sealingKey) }) == nil { return }
        if let old, parsed(old, documentID, seal.sealingKey) == nil, !setAside(place) { return }
        put(CanonicalJSON.data(.object(["chats": .array(chats.map(\.json))])), documentID, seal.sealingKey)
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

    enum Settled { case nothingToTake, taken, failed }

    /// The document's chats follow its password. When it has just changed (`change`) they're the
    /// ones in the old form. Otherwise a document without a file of its own takes the latest one that
    /// `keys` opens, or the plain one. It writes them as its own; the old one stays, since a copy may
    /// still have that password. The plain one goes once it's sealed, unless it's another document's.
    /// On opening, a document without a password takes a sealed one only if it's known to be the
    /// one that kept it: its password was removed on another device.
    /// `source`: the id it had, when it was a copy and has just been given its own.
    static func settle(
        documentID: String, key: PackageCrypto.Key?, keys: KeyRing, owner: SideFileOwner, change: PasswordChange?,
        from source: String? = nil
    ) -> Settled {
        let own = url(documentID, key)
        var result = Settled.nothingToTake
        let from = source ?? documentID
        var candidates: [URL] = []
        if let change {
            // A plain file left from before the password had is older than what's sealed.
            let replaces = key == nil && source == nil && owner != .another
            if replaces || !exists(own) { candidates = [url(from, change.old)] }
        } else if !exists(own) {
            if key != nil || owner == .me { candidates = others(from, than: key) }
            if key != nil { candidates.append(url(from)) }
            candidates.sort { modified($0) > modified($1) }
        }
        for place in candidates where place != own {
            guard let data = try? Data(contentsOf: place), let found = content(data, from, keys) else { continue }
            result = put(found, documentID, key) ? .taken : .failed
            break
        }
        let plain = url(documentID)
        if key != nil, source == nil, owner != .another, let left = try? Data(contentsOf: plain),
            let data = try? Data(contentsOf: own), let ours = content(data, documentID, keys)
        {
            // One that says something else (an earlier version wrote it since) is kept too, sealed.
            if ours == left || keep(left, documentID, key) { try? FileManager.default.removeItem(at: plain) }
        }
        return result
    }

    // MARK: Files

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// Whether anything is kept for that id.
    static func hasFiles(_ documentID: String) -> Bool {
        exists(url(documentID)) || !others(documentID, than: nil).isEmpty
    }

    /// The document's files sealed with keys other than `key`.
    private static func others(_ documentID: String, than key: PackageCrypto.Key?) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return names.filter {
            $0.hasPrefix("\(documentID).") && $0.hasSuffix(".json") && $0 != "\(documentID).json"
        }
        .map { directory.appending(path: $0) }
        .filter { $0.lastPathComponent != key.map { url(documentID, $0).lastPathComponent } }
    }

    @discardableResult
    private static func put(_ content: Data, _ documentID: String, _ key: PackageCrypto.Key?) -> Bool {
        guard let out = sealed(content, documentID, key) else { return false }
        let place = url(documentID, key)
        let new = !exists(place)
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

    /// What a file holds: as it is when it's in the clear; nil when no key opens it, it's another
    /// document's, or it's damaged.
    private static func content(_ file: Data, _ documentID: String, _ keys: KeyRing) -> Data? {
        var content = file
        if let b = PackageCrypto.binding(of: file) {
            guard b.document == documentID, b.role == "chats", let opened = keys.open(file) else { return nil }
            content = opened.content
        }
        return list(content) == nil ? nil : content
    }

    private static func list(_ content: Data) -> [JSONValue]? {
        guard let v = try? CanonicalJSON.parse(content), var r = try? ObjectReader(v, path: "chats") else { return nil }
        return try? r.array("chats")
    }

    private static func parsed(_ file: Data, _ documentID: String, _ key: PackageCrypto.Key?) -> [AIChat]? {
        content(file, documentID, KeyRing([key])).flatMap(list)?.enumerated().compactMap {
            try? AIChat(json: $1, path: "chats[\($0)]")
        }
    }

    // MARK: Set aside

    /// `<name>.unopened`, `.unopened-2` and so on, oldest first; the next one's number.
    private static func aside(_ url: URL) -> (kept: [URL], next: URL) {
        let base = url.lastPathComponent + ".unopened"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        let numbered = names.compactMap { name -> (Int, URL)? in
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
