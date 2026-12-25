import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

extension CollabMac {
    /// The session's files as a build from before OPN-365 leaves them: with nothing recorded in
    /// the Keychain about which is the latest.
    func forgetFileVersions(_ id: String) { center.forgetVersions(id) }
}

/// OPN-365: a live session's sealed files are opened only as what they were sealed as (this
/// document, this file) and only if they're the latest. The attacker can write to the disk, and
/// has neither the password nor the Keychain.
extension CollabFileTests {
    /// Ana quit during a save, so all three files are there. `base` and `base-next` change
    /// places.
    @Test func swappedSessionFilesArentOpened() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        a.rename(try topic(a, "Risks"), "Risks (later)")
        SessionFile.willSave(a.store, inPlace: true)
        SessionFile.closed(documentID: id, center: a.center)
        let (base, next) = (try a.sessionFile("base"), try a.sessionFile("base-next"))
        try next.write(to: a.place("base"), options: .atomic)
        try base.write(to: a.place("base-next"), options: .atomic)
        a.prefs.set("network.collab", false)
        #expect(try a.open(key: key) == nil)
        #expect(setAside(a, id, "base") == next)
        #expect(setAside(a, id, "base-next") == base)
    }

    /// An earlier `replica`, put back as it was, or as the forms that carry no version.
    enum Earlier: CaseIterable { case asItWas, unbound, plain }

    @Test(arguments: Earlier.allCases) func anEarlierReplicaIsntOpened(_ form: Earlier) async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        let risks = try topic(a, "Risks")
        let s = try #require(a.session)
        s.saveNow()
        var earlier = try a.sessionFile("replica")
        if form != .asItWas { earlier = try PackageCrypto.open(earlier, with: key) }
        if form == .unbound { earlier = try PackageCrypto.seal(earlier, with: key) }
        a.rename(risks, "Risks (later)")
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        if form == .asItWas {
            try earlier.write(to: a.place("replica"), options: .atomic)
        } else {
            try a.leaveAsBefore(earlier, "replica", id)
        }
        let again = try #require(try a.open(key: key))
        #expect(again.pending != nil, "a lost replica: waiting for the session's state")
        #expect(setAside(a, id, "replica") != nil)
        #expect(try leaks(a).isEmpty)
        await whenReplica(again) { again.status == .live && again.pending == nil }
        #expect(a.text(risks) == "Risks (later)")
    }

    /// The replica of another document with the same password (a copy has the same key, and could
    /// have a later version).
    @Test func anotherDocumentsReplicaIsntOpened() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        SessionFile.closed(documentID: id, center: a.center)
        let content = try PackageCrypto.open(try a.sessionFile("replica"), with: key)
        let other = try PackageCrypto.seal(
            content, with: key, as: .init(document: "another", role: "replica", version: Int(1e14)))
        try other.write(to: a.place("replica"), options: .atomic)
        let s = try #require(try a.open(key: key))
        #expect(s.pending != nil)
        #expect(setAside(a, id, "replica") == other)
    }

    /// The session's record from before Ana's last edits, put back: it says everything was sent.
    /// It isn't believed, so the edits that never were are kept.
    @Test func anEarlierRecordIsntBelieved() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        let risks = try topic(a, "Risks")
        let s = try #require(a.session)
        await whenSaved(s) { $0.outbox.isEmpty }
        s.saveNow()
        let earlier = try a.sessionFile("json")
        relay.offline = true
        relay.drop(s.client.member)
        await whenReplica(s) { s.status == .reconnecting }
        a.rename(risks, "Risks (offline)")
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        let replica = try a.sessionFile("replica")
        #expect(a.center.record(id)?.saved.outbox.isEmpty == false, "never sent")
        try earlier.write(to: a.center.file(id, "json"), options: .atomic)
        #expect(a.center.record(id)?.saved.outbox.isEmpty == true)
        relay.offline = false
        let again = try #require(try a.open(key: key))
        #expect(again.pending != nil, "waiting for the session's state")
        #expect(setAside(a, id, "replica") == replica)
        await whenReplica(again) { again.status == .live && again.pending == nil }
        let texts = a.store.model.canvases.values.flatMap { $0.nodes.values.map(\.text) }
        #expect(texts.contains("Risks (offline)"))
    }

    /// The password changes while live sessions are off: the record follows with the other files,
    /// so the session goes on from them.
    @Test func theRecordFollowsAPasswordChangedOutsideTheSession() async throws {
        let (a, _, key, pricing) = try await sealedSession()
        let id = a.documentID
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        SessionFile.closed(documentID: id, center: a.center)
        a.prefs.set("network.collab", false)
        #expect(try a.open(key: key) == nil)
        let new = CollabMac.key("Battery staple")
        SessionFile.passwordChanged(a.store, to: new, fileURL: a.fileURL)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: new)
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
        a.prefs.set("network.collab", true)
        let s = try #require(try a.open(key: new))
        #expect(s.pending == nil && s.reopened == nil && a.text(pricing) == Self.secretText)
    }

    /// A save runs on the main actor a second after an edit, so it doesn't wait for the Keychain.
    @Test func versionsAreRecordedOffTheMainThread() throws {
        let folder = root.appending(path: "Versions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let secrets = WatchedSecrets()
        let prefs = Preferences.isolated()
        let share = ShareCenter(
            store: ShareStore(file: nil), log: NetworkLog(file: nil), secrets: secrets,
            transport: RelayTransport(relay: relay), prefs: prefs)
        let center = CollabCenter(directory: folder, share: share, prefs: prefs)
        #expect(center.writeContent(Data("{}".utf8), "doc", "replica", .key(CollabMac.key())))
        #expect(secrets.updated.wait(timeout: .now() + 10) == .success)
        #expect(!secrets.onMain)
        #expect(secrets.secret("collab-files:doc") != nil)
    }

    /// The latest versions are read from the Keychain after a relaunch.
    @Test func anEarlierReplicaIsntOpenedAfterARelaunch() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        let s = try #require(a.session)
        s.saveNow()
        let earlier = try a.sessionFile("replica")
        a.rename(try topic(a, "Risks"), "Risks (later)")
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        let latest = try a.sessionFile("replica")
        a.relaunch()
        let same = try #require(try a.open(key: key))
        #expect(same.pending == nil, "the latest one opens")
        SessionFile.closed(documentID: id, center: a.center)
        #expect(try a.sessionFile("replica") != latest)
        try earlier.write(to: a.place("replica"), options: .atomic)
        a.relaunch()
        let again = try #require(try a.open(key: key))
        #expect(again.pending != nil)
        #expect(setAside(a, id, "replica") == earlier)
    }

    /// The app stopped after writing a replica and before recording it. Opening that one records
    /// it, so the one before can't be put back from then on.
    @Test func openingAFileRecordsItsVersion() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        let account = "collab-files:\(id)"
        let s = try #require(a.session)
        await whenSaved(s) { $0.outbox.isEmpty }
        SessionFile.closed(documentID: id, center: a.center)
        let earlier = try a.sessionFile("replica")
        let recorded = try #require(a.share.secrets.secret(account))
        _ = try #require(try a.open(key: key))
        SessionFile.closed(documentID: id, center: a.center)
        a.share.secrets.setSecret(recorded, account)
        // Opened with live sessions off, so nothing is written over it.
        a.prefs.set("network.collab", false)
        a.relaunch()
        #expect(try a.open(key: key) == nil)
        #expect(setAside(a, id, "replica") == nil, "newer than the record: opened")
        try earlier.write(to: a.place("replica"), options: .atomic)
        a.relaunch()
        #expect(try a.open(key: key) == nil)
        #expect(setAside(a, id, "replica") == earlier)
    }

    /// The Keychain can't be read as the document opens: it isn't taken for an empty one. The
    /// document isn't in its session, the window says so, and nothing on the disk or in the
    /// Keychain changes. The next opening goes on from there.
    @Test(arguments: [false, true]) func aKeychainThatCantBeReadChangesNothing(_ damaged: Bool) async throws {
        let secrets = FailingSecrets()
        let a = CollabMac("Ana", relay: relay, secrets: secrets)
        a.fileURL = folder("Ana").appending(path: "Secret plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        let key = CollabMac.key()
        try a.write(m, key: key)
        try a.open(key: key)
        let s = try await a.start()
        try a.save()
        await whenSaved(s) { $0.outbox.isEmpty }
        let id = a.documentID
        let account = "collab-files:\(id)"
        SessionFile.closed(documentID: id, center: a.center)
        let files = filesUnder(try #require(a.center.directory))
        let recorded = try #require(secrets.secret(account))
        if damaged { secrets.setSecret(Data("?".utf8), account) } else { secrets.failing = true }
        a.relaunch()
        #expect(try a.open(key: key) == nil)
        #expect(
            a.controller.toast?.text
                == "The Keychain can’t be read, so this document isn’t in its live session. Open it again to rejoin.")
        #expect(filesUnder(try #require(a.center.directory)) == files)
        #expect(secrets.secret(account) == (damaged ? Data("?".utf8) : recorded))
        secrets.setSecret(recorded, account)
        secrets.failing = false
        let again = try #require(try a.open(key: key))
        #expect(again.pending == nil && again.reopened == nil)
    }

    /// One that can't be written is tried again.
    @Test func aVersionThatCouldntBeWrittenIsTriedAgain() {
        let secrets = FailingSecrets()
        secrets.failing = true
        let writer = SecretWriter()
        writer.write(Data("1".utf8), "a", to: secrets)
        writer.finish()
        #expect(secrets.secret("a") == nil)
        secrets.failing = false
        writer.finish()
        #expect(secrets.secret("a") == Data("1".utf8))
    }

    /// A copy that's in a live session, so it keeps the original's id, loses its password: the
    /// original's snapshots stay sealed (D790).
    @Test func aCopyInASessionDoesntUnsealTheOriginalsSnapshots() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        let side = folder("Side")
        try SnapshotStore.$testBase.withValue(side) {
            let secret = ["marker.txt": Data(Self.secretText.utf8)]
            let url = try SnapshotStore.write(secret, documentID: id, topics: 1, key: key)
            let original = folder("Original.nexus")
            try FileManager.default.createDirectory(at: original, withIntermediateDirectories: true)
            try Data(original.path(percentEncoded: false).utf8)
                .write(to: url.deletingLastPathComponent().appending(path: "owner"))
            SessionFile.passwordChanged(a.store, to: nil, fileURL: a.fileURL)
            try a.save()
            #expect(a.store.fileSeal.key == nil)
            #expect(filesUnder(side).values.allSatisfy { $0.range(of: Data(Self.secretText.utf8)) == nil })
            #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        }
    }

    /// The original is in a live session, closed, and renamed. An older copy with the same password
    /// is opened with live sessions off, and its password removed. The original's session files are
    /// sealed, and as they were (D863).
    @Test func removingACopysPasswordLeavesARenamedOriginalsSessionSealed() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        SessionFile.closed(documentID: id, center: a.center)
        let directory = try #require(a.center.directory)
        let before = filesUnder(directory)
        let original = try #require(a.fileURL)
        let doc = try a.read(key: key)
        try FileManager.default.moveItem(at: original, to: folder("Ana").appending(path: "Renamed.nexus"))
        a.fileURL = folder("Copy").appending(path: "Secret plan.nexus")
        try a.write(doc, key: key)
        a.prefs.set("network.collab", false)
        #expect(try a.open(key: key) == nil)
        SessionFile.passwordChanged(a.store, to: nil, fileURL: a.fileURL)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
        #expect(a.store.fileSeal.sealingKey == nil)
        #expect(filesUnder(directory) == before)
        let secret = Data(Self.secretText.utf8)
        #expect(filesUnder(directory).values.allSatisfy { $0.range(of: secret) == nil })
    }

    enum Record: CaseIterable { case missing, damaged }

    /// A session's plain files whose record is gone or damaged are sealed all the same when the
    /// document gets a password (D730, OPN-385).
    @Test(arguments: Record.allCases) func sessionFilesWithoutTheirRecordAreSealed(_ record: Record) async throws {
        let (a, _) = try await session()
        let id = a.documentID
        a.rename(try topic(a, "Pricing"), Self.secretText)
        try a.closeFile()
        let json = a.center.file(id, "json")
        switch record {
        case .missing: try FileManager.default.removeItem(at: json)
        case .damaged: try Data("{".utf8).write(to: json)
        }
        a.prefs.set("network.collab", false)
        #expect(try a.openFile() == nil)
        let key = CollabMac.key()
        SessionFile.passwordChanged(a.store, to: key, fileURL: a.fileURL)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: key)
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
        let kept = filesUnder(try #require(a.center.directory))
        #expect(kept.values.allSatisfy { $0.range(of: Data(Self.secretText.utf8)) == nil })
        #expect(throws: Never.self) { try PackageCrypto.open(try a.sessionFile("replica"), with: key) }
    }

    /// A first password, and a lock before the save with it has landed: the session's files are
    /// sealed at the lock (D790).
    @Test func aLockBeforeTheSaveSealsTheSessionsFiles() async throws {
        let (a, _) = try await session()
        let s = try #require(a.session)
        a.rename(try topic(a, "Pricing"), Self.secretText)
        s.saveNow()
        let key = CollabMac.key()
        SessionFile.passwordChanged(a.store, to: key, fileURL: a.fileURL)
        SessionFile.locked(a.store, placeholder: Self.lockedPlaceholder)
        let kept = filesUnder(try #require(a.center.directory))
        #expect(kept.values.allSatisfy { $0.range(of: Data(Self.secretText.utf8)) == nil })
        #expect(throws: Never.self) { try PackageCrypto.open(try a.sessionFile("replica"), with: key) }
    }

    /// The rules for the record alone, without a session.
    @Test func theRecordOfVersionsAcceptsOnlyTheLatestFiles() throws {
        var v = SessionFileVersions()
        func file(_ role: String, _ version: Int) -> PackageCrypto.Binding {
            .init(document: "d", role: role, version: version)
        }
        #expect(!v.isBound("base") && v.accepts(file("base", 1), document: "d", in: "base"), "nothing recorded")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = v.next(now: now)
        v.wrote("base", first)
        let next = v.next(now: now.addingTimeInterval(-60))
        #expect(next > first, "also when the clock goes back")
        v.wrote("base-next", next)
        #expect(v.accepts(file("base", first), document: "d", in: "base"))
        #expect(v.accepts(file("base", next + 1), document: "d", in: "base"), "written, and not recorded yet")
        #expect(!v.accepts(file("base", first - 1), document: "d", in: "base"))
        #expect(!v.accepts(file("base", first), document: "other", in: "base"))
        #expect(!v.accepts(file("base-next", next), document: "d", in: "base"), "not confirmed")
        v.confirm()
        #expect(v.accepts(file("base-next", next), document: "d", in: "base"))
        #expect(!v.accepts(file("base", first), document: "d", in: "base"), "the base before it")
        #expect(!v.accepts(file("base-next", next), document: "d", in: "base-next"), "it moved")
        let kept = try JSONDecoder().decode(SessionFileVersions.self, from: try JSONEncoder().encode(v))
        #expect(kept == v)
        v.wrote("base", v.next(now: now))
        #expect(!v.accepts(file("base-next", next), document: "d", in: "base"), "the base was written since")
        v.unbind("base")
        #expect(!v.isBound("base") && v.isBound("base-next"))
    }

    /// Files sealed before they were bound still open, once: they're bound then.
    @Test func sessionFilesSealedBeforeBindingStillOpen() async throws {
        let (a, _, key, pricing) = try await sealedSession()
        let id = a.documentID
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        SessionFile.closed(documentID: id, center: a.center)
        for ext in ["replica", "base"] {
            let content = try PackageCrypto.open(try a.sessionFile(ext), with: key)
            try a.leaveAsBefore(try PackageCrypto.seal(content, with: key), ext, id)
        }
        a.forgetFileVersions(id)
        let s = try #require(try a.open(key: key))
        #expect(s.pending == nil && s.reopened == nil && a.text(pricing) == Self.secretText)
        #expect(setAside(a, id, "replica") == nil && setAside(a, id, "base") == nil)
        #expect(try leaks(a).isEmpty)
    }

    /// The iPad's last save is confirmed after its window closed, and with it the key: what was
    /// sealed as `base-next` is the base from then on, and opens as that.
    @Test func aConfirmedLastSaveOpensAsTheBase() async throws {
        let (a, _, key, _) = try await sealedSession()
        let id = a.documentID
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        a.rename(try topic(a, "Risks"), "Risks (last)")
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: key)
        let next = try a.sessionFile("base-next")
        SessionFile.closed(documentID: id, confirmedWrite: true, center: a.center)
        #expect(try a.sessionFile("base") == next)
        let s = try #require(try a.open(key: key))
        #expect(s.pending == nil && s.reopened == nil)
        #expect(setAside(a, id, "base") == nil)
    }
}

/// Secrets in memory that say when one was updated, and on which thread.
final class WatchedSecrets: SecretStore, @unchecked Sendable {
    private let items = MemorySecrets()
    private let lock = NSLock()
    private var main = false
    let updated = DispatchSemaphore(value: 0)
    var onMain: Bool { lock.withLock { main } }
    func secret(_ account: String) -> Data? { items.secret(account) }
    func setSecret(_ data: Data, _ account: String) { items.setSecret(data, account) }
    func deleteSecret(_ account: String) { items.deleteSecret(account) }
    func updateSecret(_ data: Data, _ account: String) -> Bool {
        items.setSecret(data, account)
        if Thread.isMainThread { lock.withLock { main = true } }
        updated.signal()
        return true
    }
}

/// Secrets in memory that can't be looked up or updated while `failing`.
final class FailingSecrets: SecretStore, @unchecked Sendable {
    private let items = MemorySecrets()
    private let lock = NSLock()
    private var isFailing = false
    var failing: Bool {
        get { lock.withLock { isFailing } }
        set { lock.withLock { isFailing = newValue } }
    }
    func secret(_ account: String) -> Data? { items.secret(account) }
    func lookUp(_ account: String) -> SecretLookup { failing ? .failed : items.lookUp(account) }
    func setSecret(_ data: Data, _ account: String) { items.setSecret(data, account) }
    func updateSecret(_ data: Data, _ account: String) -> Bool {
        if failing { return false }
        items.setSecret(data, account)
        return true
    }
    func deleteSecret(_ account: String) { items.deleteSecret(account) }
}
