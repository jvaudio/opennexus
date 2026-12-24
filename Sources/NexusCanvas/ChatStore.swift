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

    public static func url(_ id: String) -> URL { directory.appending(path: "\(id).json") }

    /// Written as `seal` says: sealed with the document's key while it has a password, and not
    /// at all while it's locked (D730).
    static func save(_ chats: [AIChat], documentID: String, seal: FileSeal) {
        let content = CanonicalJSON.data(.object(["chats": .array(chats.map(\.json))]))
        guard let out = sealed(content, documentID, seal) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = url(documentID)
        // Sealed with another password (it was changed on another device): kept beside, once.
        if let old = try? Data(contentsOf: file), PackageCrypto.binding(of: old) != nil,
            opened(old, documentID, seal.sealingKey) == nil
        {
            let aside = file.appendingPathExtension("unopened")
            guard rename(file.path(percentEncoded: false), aside.path(percentEncoded: false)) == 0 else { return }
        }
        try? out.write(to: file, options: .atomic)
    }

    /// `seal`: the document's. Chats kept in the clear are read whatever it says.
    static func load(documentID: String, seal: FileSeal) -> [AIChat] {
        guard !seal.isWithheld, let file = try? Data(contentsOf: url(documentID)),
            let d = opened(file, documentID, seal.sealingKey), let v = try? CanonicalJSON.parse(d),
            var r = try? ObjectReader(v, path: "chats"),
            let list = try? r.array("chats")
        else { return [] }
        return list.enumerated().compactMap { try? AIChat(json: $1, path: "chats[\($0)]") }
    }

    /// Writes what's kept for the document again as `seal` says, if it isn't so already: its
    /// password was set, changed or removed, or an earlier version kept it in the clear. `old`:
    /// the key it may be sealed with now. What can't be opened stays as it is.
    static func reseal(documentID: String, to seal: FileSeal, from old: PackageCrypto.Key?) {
        guard let file = try? Data(contentsOf: url(documentID)) else { return }
        let isSealed = PackageCrypto.binding(of: file) != nil
        if let key = seal.sealingKey {
            if isSealed, opened(file, documentID, key) != nil { return }
        } else if !isSealed {
            return
        }
        guard let content = opened(file, documentID, old), let out = sealed(content, documentID, seal) else { return }
        try? out.write(to: url(documentID), options: .atomic)
    }

    private static func sealed(_ content: Data, _ documentID: String, _ seal: FileSeal) -> Data? {
        if seal.isWithheld { return nil }
        guard let key = seal.sealingKey else { return content }
        // Its version is always 1: going back to earlier chats isn't detected.
        return try? PackageCrypto.seal(content, with: key, as: .init(document: documentID, role: "chats", version: 1))
    }

    /// What the file holds: as it is when it's in the clear, nil when `key` doesn't open it or
    /// it's another document's.
    private static func opened(_ file: Data, _ documentID: String, _ key: PackageCrypto.Key?) -> Data? {
        guard let b = PackageCrypto.binding(of: file) else { return file }
        guard let key, b.document == documentID, b.role == "chats" else { return nil }
        return try? PackageCrypto.open(file, with: key)
    }

    public static func clearAll() { try? FileManager.default.removeItem(at: directory) }
}
