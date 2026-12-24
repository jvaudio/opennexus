import CryptoKit
import Foundation
import NexusFormat

/// Which writing of each of a live session's sealed files (`replica`, `base`, `base-next`) is the
/// latest (OPN-365). It's kept in the Keychain, because whoever can put an old file back can put
/// back anything beside it too. It holds numbers only: no key and no content (D730).
///
/// A file is opened only if it was sealed for this document and this place, and isn't older than
/// the latest one recorded. Once a place is recorded here, the forms that say nothing about
/// themselves (sealed before OPN-365, or plain) aren't opened there either, so they can't be
/// used to go back. A place that isn't recorded was last written by an earlier version, or while
/// the document had no password.
struct SessionFileVersions: Codable, Equatable {
    /// The last number given out.
    private(set) var last = 0
    /// The oldest version accepted in each place.
    private(set) var floors: [String: Int] = [:]
    /// The `base-next` that a confirmed save made the base, by renaming it: the document is closed
    /// by then and its key gone, so the file still says `base-next`.
    private(set) var confirmed: Int?

    /// A number later than any before it. It follows the clock, so it still is one if this
    /// record is lost.
    mutating func next(now: Date = Date()) -> Int {
        last = max(last + 1, Int(now.timeIntervalSince1970 * 1000))
        return last
    }

    func isBound(_ place: String) -> Bool { floors[place] != nil }

    func accepts(_ b: PackageCrypto.Binding, document: String, in place: String) -> Bool {
        guard b.document == document else { return false }
        if place == "base", b.role == "base-next", let confirmed { return b.version == confirmed }
        return b.role == place && b.version >= floors[place] ?? 0
    }

    /// The file in `place` was written, sealed as `version`.
    mutating func wrote(_ place: String, _ version: Int) {
        floors[place] = version
        if place == "base" { confirmed = nil }
    }

    /// There's no file in `place`: none sealed until now belongs there.
    mutating func gone(_ place: String) { wrote(place, next()) }

    /// The file in `place` is written plain: the document has no password.
    mutating func unbind(_ place: String) {
        floors[place] = nil
        if place == "base" { confirmed = nil }
    }

    /// `base-next` was renamed to `base`.
    mutating func confirm() {
        guard let version = floors["base-next"] else { return unbind("base") }
        gone("base")
        gone("base-next")
        confirmed = version
    }
}

extension CollabCenter {
    static func versionsAccount(_ documentID: String) -> String { "collab-files:\(documentID)" }

    func versions(_ documentID: String) -> SessionFileVersions {
        if let v = fileVersions[documentID] { return v }
        let v =
            share.secrets.secret(Self.versionsAccount(documentID))
            .flatMap { try? JSONDecoder().decode(SessionFileVersions.self, from: $0) } ?? .init()
        fileVersions[documentID] = v
        return v
    }

    /// Records what `change` does to them. A file is written before its version is recorded: if
    /// the app stops in between, the file is newer than the record says, and is accepted.
    /// That's also why it's written on another thread, after this returns: the session's save
    /// runs on the main actor, at most once a second while someone types. `now`: waits for it,
    /// where a record left behind would turn the right file away.
    func recordVersions(_ documentID: String, now: Bool = false, _ change: (inout SessionFileVersions) -> Void) {
        let before = versions(documentID)
        var v = before
        change(&v)
        guard v != before else { return }
        fileVersions[documentID] = v
        if let data = try? JSONEncoder().encode(v) {
            secretWriter.write(data, Self.versionsAccount(documentID), to: share.secrets)
            if now { secretWriter.finish() }
        }
    }

    func forgetVersions(_ documentID: String) {
        fileVersions[documentID] = nil
        secretWriter.finish()
        share.secrets.deleteSecret(Self.versionsAccount(documentID))
    }

    /// What a sealed file in `place` holds; nil when `key` doesn't open it, or it isn't the one
    /// that belongs there.
    func opened(_ documentID: String, _ place: String, _ data: Data, _ key: PackageCrypto.Key) -> Data? {
        let v = versions(documentID)
        if let b = PackageCrypto.binding(of: data) {
            guard v.accepts(b, document: documentID, in: place) else { return nil }
        } else if v.isBound(place) {
            return nil
        }
        return try? PackageCrypto.open(data, with: key)
    }

    /// Writes one of the session's content files as `seal` says; false when it couldn't be, and
    /// what was there stays.
    @discardableResult
    func writeContent(_ content: Data, _ documentID: String, _ place: String, _ seal: FileSeal) -> Bool {
        let url = file(documentID, place)
        if seal.isWithheld { return false }
        guard let key = seal.sealingKey else {
            recordVersions(documentID, now: true) { $0.unbind(place) }
            return (try? writeFile(content, url)) != nil
        }
        var v = versions(documentID)
        let version = v.next()
        let binding = PackageCrypto.Binding(document: documentID, role: place, version: version)
        guard let sealed = try? PackageCrypto.seal(content, with: key, as: binding),
            (try? writeFile(sealed, url)) != nil
        else { return false }
        v.wrote(place, version)
        recordVersions(documentID) { $0 = v }
        return true
    }

    // MARK: The record
    //
    // `json` is read before there's a key (`isSessionsFile`), so it isn't sealed. For a document
    // with a password it carries a digest of itself, sealed as the content files are.

    private static func digest(_ r: CollabRecord) -> Data? {
        var r = r
        r.seal = nil
        return (try? ShareStore.encoder.encode(r)).map { Data(SHA256.hash(data: $0)) }
    }

    func writeRecord(_ record: CollabRecord, _ seal: FileSeal) {
        var r = record
        r.seal = nil
        let id = r.documentID
        var v = versions(id)
        if let key = seal.sealingKey, let digest = Self.digest(r) {
            let version = v.next()
            let binding = PackageCrypto.Binding(document: id, role: "json", version: version)
            r.seal = (try? PackageCrypto.seal(digest, with: key, as: binding))?.base64EncodedString()
            v.wrote("json", version)
        } else {
            recordVersions(id, now: true) { $0.unbind("json") }
            v = versions(id)
        }
        guard let d = try? ShareStore.encoder.encode(r), (try? writeFile(d, file(id, "json"))) != nil else { return }
        recordVersions(id) { $0 = v }
    }

    /// Whether the record is the latest one written, unaltered. One from before OPN-365 is taken
    /// at its word, until one that isn't has been written.
    func trusts(_ r: CollabRecord, _ seal: FileSeal) -> Bool {
        guard let key = seal.sealingKey else { return true }
        guard let s = r.seal else { return !versions(r.documentID).isBound("json") }
        guard let data = Data(base64Encoded: s), let digest = opened(r.documentID, "json", data, key) else {
            return false
        }
        return digest == Self.digest(r)
    }

    /// The record written again as `seal` says, with the content files (`convertFiles`). One that
    /// isn't to be trusted stays as it is.
    func convertRecord(_ documentID: String, to seal: FileSeal, from old: PackageCrypto.Key?) {
        guard let r = record(documentID), r.documentID == documentID else { return }
        if seal.sealingKey == nil {
            guard r.seal != nil else { return }
        } else if r.seal != nil, trusts(r, seal) {
            return
        }
        guard trusts(r, old.map(FileSeal.key) ?? seal) else { return }
        writeRecord(r, seal)
    }
}

/// Writes secrets on a thread of its own, in order, the latest for each account only.
final class SecretWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.opennexus.secret-writer", qos: .utility)
    private let lock = NSLock()
    private var waiting: [String: Data] = [:]

    func write(_ data: Data, _ account: String, to secrets: any SecretStore) {
        lock.withLock { waiting[account] = data }
        queue.async { [self] in
            guard let data = lock.withLock({ waiting.removeValue(forKey: account) }) else { return }
            secrets.updateSecret(data, account)
        }
    }

    /// Returns once everything handed over is written.
    func finish() { queue.sync {} }
}
