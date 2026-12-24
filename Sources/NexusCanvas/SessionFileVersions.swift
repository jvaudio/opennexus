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
    func recordVersions(_ documentID: String, _ change: (inout SessionFileVersions) -> Void) {
        let before = versions(documentID)
        var v = before
        change(&v)
        guard v != before else { return }
        fileVersions[documentID] = v
        if let data = try? JSONEncoder().encode(v) {
            share.secrets.updateSecret(data, Self.versionsAccount(documentID))
        }
    }

    func forgetVersions(_ documentID: String) {
        fileVersions[documentID] = nil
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
            recordVersions(documentID) { $0.unbind(place) }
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
}
