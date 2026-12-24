import Foundation
import NexusCore
import NexusFormat

/// How what's kept on disk about a document, outside its own file, is written (D730): the
/// live session's `replica`, `base` and `base-next`, "(edited while closed)" copies, and the AI
/// chats kept on this device (`ChatStore`). The key is the document's own, in memory only, and
/// everything is sealed and opened with `PackageCrypto`. A `DocumentStore` holds one, and it's
/// the only place the key is kept while the document is unlocked.
public enum FileSeal: Sendable {
    /// The document has no password.
    case plain
    /// It has one, and it's unlocked.
    case key(PackageCrypto.Key)
    /// Its password was removed, but its file is still the encrypted one until a save whose
    /// ticket is later than `after` has written it: sealed with the old key until then.
    case removing(PackageCrypto.Key, after: Int)
    /// It was given a password, or another one, and its file still has the `old` one (nil: none)
    /// until such a save has written it. What's kept beside it stays as it was until then, so a
    /// save that never lands leaves nothing the file's own password doesn't open (D788).
    case changing(old: PackageCrypto.Key?, new: PackageCrypto.Key, after: Int)
    /// It's locked, or its key isn't known: nothing is written.
    case withheld

    /// The document's key: what its own file is encrypted with, or will be at the next save.
    public var key: PackageCrypto.Key? {
        switch self {
        case .key(let k), .changing(_, let k, _): k
        case .plain, .removing, .withheld: nil
        }
    }

    /// The key that what's kept beside the file is sealed with.
    public var sealingKey: PackageCrypto.Key? {
        switch self {
        case .key(let k), .removing(let k, _): k
        case .changing(let old, _, _): old
        case .plain, .withheld: nil
        }
    }

    /// Whether the file has the password the document has now: what's beside it may follow.
    var isSettled: Bool {
        switch self {
        case .plain, .key: true
        case .removing, .changing, .withheld: false
        }
    }

    /// How the session's own files are written for a document kept at `url`. A single-file
    /// document (`.nexusjson`) is written in the clear and has no password (D787), so what's
    /// beside it is plain too (D760), also just after a document whose password was removed has
    /// been saved as one.
    func forSession(at url: URL?) -> FileSeal {
        guard sealingKey != nil, url?.pathExtension.lowercased() == "nexusjson" else { return self }
        return .plain
    }

    var isWithheld: Bool {
        if case .withheld = self { true } else { false }
    }

    /// The files of a package holding `doc`, encrypted as the document's own are; nil when it
    /// may not be written.
    func package(_ doc: DocumentModel) -> [String: Data]? {
        if isWithheld { return nil }
        var doc = doc
        let k = key ?? sealingKey
        doc.encrypted = k != nil
        let files = NexusPackage.files(for: doc)
        guard let k else { return files }
        return try? PackageCrypto.encrypt(files, with: k)
    }
}
