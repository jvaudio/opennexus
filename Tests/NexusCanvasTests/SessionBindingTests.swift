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
        try next.write(to: a.center.file(id, "base"), options: .atomic)
        try base.write(to: a.center.file(id, "base-next"), options: .atomic)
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
        try earlier.write(to: a.center.file(id, "replica"), options: .atomic)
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
        try other.write(to: a.center.file(id, "replica"), options: .atomic)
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
        try earlier.write(to: a.center.file(id, "replica"), options: .atomic)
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
        try earlier.write(to: a.center.file(id, "replica"), options: .atomic)
        a.relaunch()
        #expect(try a.open(key: key) == nil)
        #expect(setAside(a, id, "replica") == earlier)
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
            try PackageCrypto.seal(content, with: key).write(to: a.center.file(id, ext), options: .atomic)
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
    func updateSecret(_ data: Data, _ account: String) {
        items.setSecret(data, account)
        if Thread.isMainThread { lock.withLock { main = true } }
        updated.signal()
    }
}
