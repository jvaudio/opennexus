import CryptoKit
import Foundation
import NexusFormat
import os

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
    /// The document's password was removed in this app, or the person said to go on without it, and
    /// nothing has been sealed since: files still sealed on disk were left by that (D863), and there's
    /// nothing to ask (D877). Nil otherwise, as in a record from before this was kept.
    private(set) var plain: Bool?
    /// The keys (`Info.tag`) of every password set on a plain document while its question had no answer
    /// (D880): a document that opens with one is asked about too, before anything rejoins. All of them,
    /// since a save with the latest may never land (OPN-385).
    private(set) var unansweredKeys: [String]?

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
        last = max(last, version)
        plain = nil
        if place == "base" { confirmed = nil }
    }

    /// A file that says `version` was opened there: it was written, and the app stopped before that
    /// was recorded. The one before it isn't the latest any more.
    mutating func saw(_ place: String, _ version: Int) {
        guard version > floors[place] ?? 0 else { return }
        wrote(place, version)
    }

    /// There's no file in `place`: none sealed until now belongs there.
    mutating func gone(_ place: String) { wrote(place, next()) }

    /// The file in `place` is written plain: the document has no password.
    mutating func unbind(_ place: String) {
        floors[place] = nil
        if place == "base" { confirmed = nil }
    }

    var isBoundAnywhere: Bool { !floors.isEmpty }

    /// The document has no password any more, and the person knows.
    mutating func passwordRemoved() {
        floors = [:]
        confirmed = nil
        plain = true
        unansweredKeys = nil
    }

    mutating func passwordSetUnanswered(_ tag: String) {
        if unansweredKeys?.contains(tag) != true { unansweredKeys = (unansweredKeys ?? []) + [tag] }
    }

    /// The person said to go on with that password.
    mutating func answered() { unansweredKeys = nil }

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

    /// Nil when the Keychain can't be read, or what it has makes no sense: that isn't "nothing is
    /// recorded". It's asked again next time, and nothing is written over it.
    func versions(_ documentID: String) -> SessionFileVersions? {
        if let v = fileVersions[documentID] { return v }
        let v: SessionFileVersions
        switch share.secrets.lookUp(Self.versionsAccount(documentID)) {
        case .missing: v = .init()
        case .found(let data):
            guard let known = try? JSONDecoder().decode(SessionFileVersions.self, from: data) else { return nil }
            v = known
        case .failed: return nil
        }
        fileVersions[documentID] = v
        return v
    }

    /// Records what `change` does to them. A file is written before its version is recorded: if
    /// the app stops in between, the file is newer than the record says, and is accepted.
    /// That's also why it's written on another thread, after this returns: the session's save
    /// runs on the main actor, at most once a second while someone types. `now`: waits for it,
    /// where a record left behind would turn the right file away.
    func recordVersions(_ documentID: String, now: Bool = false, _ change: (inout SessionFileVersions) -> Void) {
        guard let before = versions(documentID) else { return }
        var v = before
        change(&v)
        guard v != before else { return }
        fileVersions[documentID] = v
        if let data = try? JSONEncoder().encode(v) {
            secretWriter.write(data, Self.versionsAccount(documentID), to: share.secrets)
            if now { secretWriter.finish() }
        }
    }

    /// Whether the document had a password when its session's files were last written, as far as this
    /// device knows (OPN-378): the Keychain has a version of one of them, or one is still there sealed
    /// and the Keychain doesn't say that the password was removed.
    func wasSealed(_ documentID: String) -> Bool {
        guard let v = versions(documentID) else { return false }
        if v.isBoundAnywhere { return true }
        if v.plain == true { return false }
        return record(documentID)?.seal != nil
            || Self.contentFiles.contains {
                FileManager.default.fileExists(
                    atPath: place(documentID, $0, sealed: true).path(percentEncoded: false))
            }
    }

    /// Whether the person has yet to say what became of the password the session's files were sealed
    /// with: the document has none, or one that was set before they did (D877, D880).
    func isUnanswered(_ documentID: String, _ seal: FileSeal) -> Bool {
        if seal.isWithheld { return false }
        guard let key = seal.sealingKey else { return wasSealed(documentID) }
        takePasswordsSet(documentID, for: key.info.tag)
        return versions(documentID)?.unansweredKeys?.contains(key.info.tag) == true
    }

    /// Records that the document has no password any more, and that the person knows (D877).
    func passwordRemoved(_ documentID: String) {
        recordVersions(documentID, now: true) { $0.passwordRemoved() }
        forgetPasswordsSet(documentID)
    }

    // MARK: Passwords set while the Keychain can't be read (OPN-424)
    //
    // That a password set meanwhile is no answer (D880) is kept in the Keychain. When it can't be read or
    // written, a note beside the session's files says which password was set, until the Keychain has it.
    // All the note can do is make the app ask.

    /// A password that was set, by its key's tag, and the one the document had until then.
    struct PasswordSet: Codable, Equatable {
        var before: String?
        var key: String
    }

    private func passwordsSetFile(_ documentID: String) -> URL { file(documentID, "unanswered") }

    /// The person set a password while the question had no answer, or while it can't be told whether there
    /// is one to ask.
    func passwordSet(_ documentID: String, _ key: PackageCrypto.Key, before: PackageCrypto.Key?) {
        let url = passwordsSetFile(documentID)
        let earlier = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([PasswordSet].self, from: $0) }
        let all = (earlier ?? []) + [PasswordSet(before: before?.info.tag, key: key.info.tag)]
        if let data = try? JSONEncoder().encode(all) { try? writeFile(data, url) }
        // Not from the note, which may not have been written.
        take(all, documentID)
    }

    /// Moves what the note says into the Keychain, if it can be read by now.
    private func takePasswordsSet(_ documentID: String, for key: String) {
        guard let data = try? Data(contentsOf: passwordsSetFile(documentID)) else { return }
        // One that's damaged counts for the password the document has.
        take(
            (try? JSONDecoder().decode([PasswordSet].self, from: data)) ?? [PasswordSet(before: nil, key: key)],
            documentID)
    }

    /// Whether there was a question is told here, by what the Keychain says of the session's files: a document
    /// that never had a password before isn't asked about. The note goes once the Keychain has it.
    private func take(_ all: [PasswordSet], _ documentID: String) {
        guard versions(documentID) != nil else { return }
        for set in all {
            let unanswered =
                if let before = set.before {
                    versions(documentID)?.unansweredKeys?.contains(before) == true
                } else {
                    wasSealed(documentID)
                }
            if unanswered { recordVersions(documentID, now: true) { $0.passwordSetUnanswered(set.key) } }
        }
        secretWriter.finish()
        let kept: SessionFileVersions? =
            switch share.secrets.lookUp(Self.versionsAccount(documentID)) {
            case .found(let data): try? JSONDecoder().decode(SessionFileVersions.self, from: data)
            case .missing: SessionFileVersions()
            case .failed: nil
            }
        if let kept, kept == versions(documentID) { forgetPasswordsSet(documentID) }
    }

    /// The question has its answer, or there's no session to ask about.
    func forgetPasswordsSet(_ documentID: String) {
        try? FileManager.default.removeItem(at: passwordsSetFile(documentID))
    }

    /// The question before another session starts in the place of one whose files were sealed
    /// (Collaborate…). Also when that session's record is gone: its secret and its sealed files would
    /// be lost to the real file (D880). And when the session's file isn't found, and this may be a copy (D876).
    func passwordGone(_ store: DocumentStore, documentID: String, fileURL: URL?) -> PasswordGone? {
        let seal = store.fileSeal.forSession(at: fileURL)
        let lost = isUnanswered(documentID, seal)
        guard mayHaveSecret(documentID), isSessionsFile(fileURL, documentID),
            lost || store.missingSession != nil
        else { return nil }
        let record = record(documentID)
        return PasswordGone(
            documentID: documentID, fileURL: fileURL, unsent: lost && record?.saved.outbox.isEmpty == false,
            hasNewPassword: lost && seal.sealingKey != nil, canRejoin: record != nil, lostPassword: lost,
            why: .notFound)
    }

    func forgetVersions(_ documentID: String) {
        fileVersions[documentID] = nil
        forgetPasswordsSet(documentID)
        secretWriter.drop(Self.versionsAccount(documentID))
        share.secrets.deleteSecret(Self.versionsAccount(documentID))
    }

    /// What a sealed file in `place` holds and the key that opened it; nil when none of `keys` does,
    /// or it isn't the one that belongs there.
    func opened(_ documentID: String, _ place: String, _ data: Data, _ keys: [PackageCrypto.Key]) -> (
        content: Data, key: PackageCrypto.Key
    )? {
        guard let v = versions(documentID) else { return nil }
        let b = PackageCrypto.binding(of: data)
        guard b.map({ v.accepts($0, document: documentID, in: place) }) ?? !v.isBound(place) else { return nil }
        for key in keys {
            guard let content = try? PackageCrypto.open(data, with: key) else { continue }
            if let b, b.role == place { recordVersions(documentID) { $0.saw(place, b.version) } }
            return (content, key)
        }
        return nil
    }

    /// Writes one of the session's content files as `seal` says; false when it couldn't be, and
    /// what was there stays.
    @discardableResult
    func writeContent(_ content: Data, _ documentID: String, _ place: String, _ seal: FileSeal) -> Bool {
        let url = self.place(documentID, place, sealed: seal.sealingKey != nil)
        if seal.isWithheld { return false }
        guard let key = seal.sealingKey else {
            recordVersions(documentID, now: true) { $0.unbind(place) }
            return (try? writeFile(content, url)) != nil
        }
        // Without the record it's numbered by the clock, which is later than any before it.
        var v = versions(documentID) ?? .init()
        let version = v.next()
        let binding = PackageCrypto.Binding(document: documentID, role: place, version: version)
        guard let sealed = try? PackageCrypto.seal(content, with: key, as: binding),
            (try? writeFile(sealed, url)) != nil
        else { return false }
        recordVersions(documentID) { $0.wrote(place, version) }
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
        var version: Int?
        if let key = seal.sealingKey, let digest = Self.digest(r) {
            var v = versions(id) ?? .init()
            let next = v.next()
            let binding = PackageCrypto.Binding(document: id, role: "json", version: next)
            r.seal = (try? PackageCrypto.seal(digest, with: key, as: binding))?.base64EncodedString()
            version = next
        } else {
            recordVersions(id, now: true) { $0.unbind("json") }
        }
        guard let d = try? ShareStore.encoder.encode(r), (try? writeFile(d, file(id, "json"))) != nil else { return }
        if let version { recordVersions(id) { $0.wrote("json", version) } }
    }

    /// Whether the record is the latest one written, unaltered. One from before OPN-365 is taken
    /// at its word, until one that isn't has been written.
    func trusts(_ r: CollabRecord, _ seal: FileSeal) -> Bool {
        guard let key = seal.sealingKey else { return true }
        return sealedWith(r, [key]) != nil
    }

    /// Its key, or nil for one from before that says nothing; nil when it isn't to be trusted.
    private func sealedWith(_ r: CollabRecord, _ keys: [PackageCrypto.Key]) -> PackageCrypto.Key?? {
        guard let s = r.seal else {
            return versions(r.documentID)?.isBound("json") == false ? .some(nil) : nil
        }
        guard let data = Data(base64Encoded: s), let opened = opened(r.documentID, "json", data, keys),
            opened.content == Self.digest(r)
        else { return nil }
        return opened.key
    }

    /// The record written again as `seal` says, with the content files (`convertFiles`). One that
    /// isn't to be trusted stays as it is.
    func convertRecord(_ r: CollabRecord, _ seal: FileSeal, _ keys: [PackageCrypto.Key]) {
        guard let sealed = sealedWith(r, keys), sealed?.info.tag != seal.sealingKey?.info.tag else { return }
        writeRecord(r, seal)
    }
}

/// Writes secrets on a thread of its own, in order, the latest for each account only. One that
/// couldn't be written is logged and tried again with the next, and when it's waited for.
final class SecretWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.opennexus.secret-writer", qos: .utility)
    private let lock = NSLock()
    private var waiting: [String: (data: Data, secrets: any SecretStore)] = [:]
    private let log = Logger(subsystem: "org.opennexus", category: "keychain")

    func write(_ data: Data, _ account: String, to secrets: any SecretStore) {
        lock.withLock { waiting[account] = (data, secrets) }
        queue.async { [self] in writeWaiting() }
    }

    /// Returns once everything handed over has been tried.
    func finish() { queue.sync { writeWaiting() } }

    /// Forgets what's waiting for an account that's going.
    func drop(_ account: String) {
        lock.withLock { waiting[account] = nil }
        queue.sync {}
    }

    private func writeWaiting() {
        for (account, item) in lock.withLock({ waiting }) {
            if item.secrets.updateSecret(item.data, account) {
                lock.withLock { if waiting[account]?.data == item.data { waiting[account] = nil } }
            } else {
                log.error("The Keychain didn't take the versions of a live session's files; trying again later.")
            }
        }
    }
}
