import Foundation
import NexusCore
import NexusFormat

/// How what's kept on disk about a document, outside its own file, is written (D730): the
/// live session's `replica`, `base` and `base-next`, and "(edited while closed)" copies. The
/// key is the document's own, in memory only, and everything is sealed and opened with
/// `PackageCrypto`. A `DocumentStore` holds one, and it's the only place the key is kept
/// while the document is unlocked.
public enum FileSeal: Sendable {
    /// The document has no password.
    case plain
    /// It has one, and it's unlocked.
    case key(PackageCrypto.Key)
    /// Its password was removed, but its file is still the encrypted one until a save whose
    /// ticket is later than `after` has written it: sealed with the old key until then.
    case removing(PackageCrypto.Key, after: Int)
    /// It's locked, or its key isn't known: nothing is written.
    case withheld

    /// The document's key: what its own file is encrypted with.
    public var key: PackageCrypto.Key? {
        if case .key(let k) = self { k } else { nil }
    }

    /// The key that what's kept beside the file is sealed with.
    var sealingKey: PackageCrypto.Key? {
        switch self {
        case .key(let k), .removing(let k, _): k
        case .plain, .withheld: nil
        }
    }

    /// How the session's own files are written for a document kept at `url`. A single-file
    /// document (`.nexusjson`) is written in the clear whatever its password, and opens without
    /// one, so sealed files beside it would protect nothing and couldn't be opened next time:
    /// they're plain, as the document is.
    func forSession(at url: URL?) -> FileSeal {
        guard sealingKey != nil, url?.pathExtension.lowercased() == "nexusjson" else { return self }
        return .plain
    }

    var isWithheld: Bool {
        if case .withheld = self { true } else { false }
    }

    /// `data` as it goes on disk; nil when it may not be written.
    func seal(_ data: Data) -> Data? {
        if isWithheld { return nil }
        guard let k = sealingKey else { return data }
        return try? PackageCrypto.seal(data, with: k)
    }

    /// What `seal` wrote; nil when it can't be opened (another key, damaged, or locked).
    func open(_ data: Data) -> Data? {
        if isWithheld { return nil }
        guard let k = sealingKey else { return data }
        return try? PackageCrypto.open(data, with: k)
    }

    /// The files of a package holding `doc`, encrypted as the document's own are; nil when it
    /// may not be written.
    func package(_ doc: DocumentModel) -> [String: Data]? {
        if isWithheld { return nil }
        var doc = doc
        doc.encrypted = sealingKey != nil
        let files = NexusPackage.files(for: doc)
        guard let k = sealingKey else { return files }
        return try? PackageCrypto.encrypt(files, with: k)
    }
}
