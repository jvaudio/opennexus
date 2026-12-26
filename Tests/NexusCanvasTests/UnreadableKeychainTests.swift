import Foundation
import NexusFormat
import NexusSync
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// Secrets in memory that can't be read, or can't be written, for a while. What's written while they can't be
/// read lands all the same, so a test sees whether something took its place.
final class TroubledSecrets: SecretStore, @unchecked Sendable {
    let items = MemorySecrets()
    private let lock = NSLock()
    private var state = (readable: true, refused: Set<String>(), jams: false, isJammed: false)
    private var hidden: Set<String> = []
    /// Accounts that can't be read, though others can.
    var unreadable: Set<String> {
        get { lock.withLock { hidden } }
        set { lock.withLock { hidden = newValue } }
    }
    var readable: Bool {
        get { lock.withLock { state.readable } }
        set { lock.withLock { state.readable = newValue } }
    }
    /// Accounts that can't be written.
    var refused: Set<String> {
        get { lock.withLock { state.refused } }
        set { lock.withLock { state.refused = newValue } }
    }
    /// From the first write that's refused on, nothing can be written or deleted.
    var jams: Bool {
        get { lock.withLock { state.jams } }
        set { lock.withLock { (state.jams, state.isJammed) = (newValue, false) } }
    }
    private var isJammed: Bool { lock.withLock { state.isJammed } }
    private func reads(_ account: String) -> Bool { readable && !unreadable.contains(account) }
    func secret(_ account: String) -> Data? { reads(account) ? items.secret(account) : nil }
    func lookUp(_ account: String) -> SecretLookup { reads(account) ? items.lookUp(account) : .failed }
    func setSecret(_ data: Data, _ account: String) { updateSecret(data, account) }
    @discardableResult func updateSecret(_ data: Data, _ account: String) -> Bool {
        if isJammed || refused.contains(account) {
            lock.withLock { state.isJammed = state.jams }
            return false
        }
        items.setSecret(data, account)
        return true
    }
    func deleteSecret(_ account: String) { if !isJammed { items.deleteSecret(account) } }
    /// Everything in it.
    var all: [String: Data] {
        Dictionary(uniqueKeysWithValues: items.accounts.map { ($0, items.secret($0) ?? Data()) })
    }
}

/// "The Keychain can't be read" is never "there's nothing in the Keychain" (OPN-423, OPN-425).
@MainActor
@Suite(.serialized) struct UnreadableKeychainTests {
    static let says = "The Keychain can’t be read. Try again once it’s unlocked."
    let secrets = TroubledSecrets()
    let root = FileManager.default.temporaryDirectory.appending(path: "keychain-\(UUID().uuidString)")
    let prefs = Preferences.isolated()

    init() {
        for key in ["network.enabled", "network.sync", "network.sharing"] { prefs.set(key, true) }
    }

    // MARK: A sync library's key (OPN-423)

    func syncCenter() -> SyncCenter {
        SyncCenter(
            directory: root, secrets: secrets, transport: LocalTransport(), prefs: prefs,
            networkLog: NetworkLog(file: nil))
    }

    func library(encrypted: Bool = true) -> SyncLibrary {
        var bucket = SyncLibrary.newBucket()
        bucket.endpoint = "https://s3.example.com"
        bucket.bucket = "plans"
        bucket.accessKey = "AKIA"
        var lib = SyncLibrary(name: "Plans", folder: root.appending(path: "Plans").path, bucket: bucket)
        lib.id = "lib-1"
        lib.encrypted = encrypted
        return lib
    }

    /// Something kept of what this Mac synced, which goes when the library's key changes.
    func syncState() throws -> URL {
        let state = root.appending(path: "lib-1/state.json")
        try FileManager.default.createDirectory(
            at: state.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: state)
        return state
    }

    func save(_ center: SyncCenter, _ lib: SyncLibrary, secret: String? = nil, recoveryKey: String? = nil) -> String? {
        do {
            try center.save(lib, secret: secret, recoveryKey: recoveryKey)
            return nil
        } catch {
            return String(describing: error)
        }
    }

    enum Entered: CaseIterable { case nothing, secret, recoveryKey }

    /// The settings are saved while the Keychain can't be read: nothing changes, whatever was entered, and the
    /// person is told why. Once it can be read, the library has the key it had.
    @Test(arguments: Entered.allCases)
    func anUnreadableKeychainNeverReplacesALibrarysKey(_ entered: Entered) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let center = syncCenter()
        try center.save(library(), secret: "secret")
        let key = try #require(center.recoveryKey("lib-1"))
        let (before, state) = (secrets.all, try syncState())
        let onDisk = try Data(contentsOf: root.appending(path: "libraries.json"))
        var renamed = library()
        renamed.name = "Renamed"

        secrets.readable = false
        let said = save(
            center, renamed, secret: entered == .secret ? "another" : nil,
            recoveryKey: entered == .recoveryKey ? RecoveryKey.text(Sealed.newKey()) : nil)
        #expect(said == Self.says)
        #expect(secrets.all == before)
        #expect(center.library("lib-1")?.name == "Plans")
        #expect(try Data(contentsOf: root.appending(path: "libraries.json")) == onDisk)
        #expect(FileManager.default.fileExists(atPath: state.path))

        secrets.readable = true
        #expect(center.recoveryKey("lib-1") == key)
        #expect(save(center, renamed) == nil)
        #expect(center.recoveryKey("lib-1") == key && center.library("lib-1")?.name == "Renamed")
    }

    /// A new library isn't made then either: whether it has a key can't be told.
    @Test(arguments: [true, false]) func noLibraryIsMadeWhileTheKeychainCantBeRead(_ encrypted: Bool) {
        defer { try? FileManager.default.removeItem(at: root) }
        let center = syncCenter()
        secrets.readable = false
        #expect(save(center, library(encrypted: encrypted), secret: "secret") == Self.says)
        #expect(center.libraries.isEmpty && secrets.all.isEmpty)
    }

    /// A write that fails is said, and leaves what was there: the key, the bucket's secret and what was synced.
    @Test(arguments: ["synckey:lib-1", "sync:lib-1"])
    func aFailedWriteChangesNothingOfALibrary(_ account: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let center = syncCenter()
        secrets.refused = [account]
        #expect(save(center, library(), secret: "secret") == Self.says)
        #expect(center.libraries.isEmpty && secrets.all.isEmpty, "a new one")

        secrets.refused = []
        try center.save(library(), secret: "secret")
        let (before, state) = (secrets.all, try syncState())
        secrets.refused = [account]
        #expect(save(center, library(), secret: "another", recoveryKey: RecoveryKey.text(Sealed.newKey())) == Self.says)
        #expect(secrets.all == before)
        #expect(FileManager.default.fileExists(atPath: state.path))
    }

    /// A key that makes no sense isn't "none" either. The recovery key puts the right one back.
    @Test func aDamagedKeyIsntReplacedByANewOne() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let center = syncCenter()
        try center.save(library(), secret: "secret")
        let key = try #require(center.recoveryKey("lib-1"))
        secrets.setSecret(Data("?".utf8), "synckey:lib-1")
        #expect(
            save(center, library())
                == "This library’s key in the Keychain is damaged. Enter its recovery key to replace it.")
        #expect(secrets.all["synckey:lib-1"] == Data("?".utf8))
        #expect(save(center, library(), recoveryKey: key) == nil)
        #expect(center.recoveryKey("lib-1") == key)
    }

    /// The library's key can't be written, and what was written before it can't be taken back: that's said, and
    /// saving again puts it right.
    @Test(arguments: [true, false]) func aSecretThatCantBeTakenBackIsSaid(_ isNew: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let center = syncCenter()
        if !isNew { try center.save(library(), secret: "secret") }
        let key = RecoveryKey.text(Sealed.newKey())
        var renamed = library()
        renamed.name = "Renamed"
        secrets.refused = ["synckey:lib-1"]
        secrets.jams = true
        #expect(
            save(center, renamed, secret: "another", recoveryKey: key)
                == "Only the secret access key was saved, not the library’s other settings. Save again once the Keychain is unlocked."
        )
        #expect(center.library("lib-1")?.name == (isNew ? nil : "Plans"))
        secrets.jams = false
        secrets.refused = []
        #expect(save(center, renamed, secret: "another", recoveryKey: key) == nil)
        #expect(center.library("lib-1").flatMap(center.credential) == "another")
        #expect(center.recoveryKey("lib-1") == key && center.library("lib-1")?.name == "Renamed")
    }

    // MARK: Sharing (OPN-425)

    func shareCenter() -> ShareCenter {
        let center = ShareCenter(
            store: ShareStore(file: nil), log: NetworkLog(file: nil), secrets: secrets, transport: LocalTransport(),
            prefs: prefs)
        center.saveDestination(CollabMac.server, secret: "upload-token")
        return center
    }

    func failure(_ body: () async throws -> Void) async -> String? {
        do {
            try await body()
            return nil
        } catch {
            return String(describing: error)
        }
    }

    /// Says yes to everything.
    struct Agreeing: ShareTransport {
        func perform(_ job: NetJob, body: Data) async -> NetReply { NetReply(ok: true) }
    }

    /// Only a server asks for a link's own secret: a bucket's or a gist's link can be turned off without it.
    @Test(arguments: ShareDestination.Kind.allCases)
    func onlyAServersLinkNeedsItsKeyToBeTurnedOff(_ kind: ShareDestination.Kind) async throws {
        let center = ShareCenter(
            store: ShareStore(file: nil), log: NetworkLog(file: nil), secrets: secrets, transport: Agreeing(),
            prefs: prefs)
        let place = ShareDestination(id: "place", kind: kind, name: "Place")
        center.saveDestination(place, secret: "token")
        let link = ShareRecord(
            document: "Plan", path: nil, scope: ShareScope(kind: .document, title: "Plan"), destination: place.id)
        center.store.put(link)
        secrets.unreadable = [link.keyAccount]
        let isServer = kind == .server
        #expect(await failure { try await center.revoke(link) } == (isServer ? Self.says : nil))
        #expect(center.store.links == (isServer ? [link] : []))
    }

    /// Neither a token nor a link's key is called missing while the Keychain can't be read, and the link stays.
    @Test func sharingSaysThatTheKeychainCantBeRead() async throws {
        let center = shareCenter()
        let server = CollabMac.server
        let link = ShareRecord(
            document: "Plan", path: nil, scope: ShareScope(kind: .document, title: "Plan"), destination: server.id)
        center.store.put(link)
        secrets.setSecret(
            try JSONEncoder().encode(LinkSecrets(key: Sealed.randomBytes(32), writeSecret: "w")), link.keyAccount)

        secrets.readable = false
        #expect(await center.test(server).error == Self.says)
        #expect(await failure { _ = try await center.create(.object([:]), record: link, password: nil) } == Self.says)
        #expect(await failure { try await center.update(link, bundle: .object([:])) } == Self.says)
        #expect(await failure { try await center.revoke(link) } == Self.says)
        #expect(center.store.links == [link] && secrets.all[link.keyAccount] != nil)
        #expect(center.credentialProblem(server)?.description == Self.says)

        // What's really missing is still called that.
        secrets.readable = true
        #expect(center.credentialProblem(server) == nil)
        secrets.deleteSecret(link.keyAccount)
        #expect(
            await failure { try await center.update(link, bundle: .object([:])) }
                == "This link’s key is missing from the Keychain.")
        secrets.deleteSecret("dest:\(server.id)")
        #expect(await center.test(server).error == "Our server has no credential saved. Edit it in Settings › Sharing.")
    }
}

extension CollabFileTests {
    // MARK: Joining (OPN-428)

    /// The session's secret can't be written: that's said, nobody joins, and nothing on this disk says there's a
    /// session to go back to. Once it can be, the same link works, also after a restart.
    @Test func joiningSaysWhenTheSecretCantBeWritten() async throws {
        let (a, _) = try await session()
        let link = try #require(a.controller.inviteLink(canEdit: true))
        let secrets = LockableSecrets()
        let c = CollabMac("Cy", relay: relay, secrets: secrets)
        c.fileURL = folder("Cy").appending(path: "Launch plan.nexus")
        secrets.locked = true
        #expect(throws: CollabCenter.Failure.keychainUnreadable) { try c.center.join(link) }
        #expect(c.center.sessions.isEmpty)
        #expect(filesUnder(try #require(c.center.directory)).isEmpty)

        secrets.locked = false
        try await c.join(link)
        await whenSaved(try #require(c.session)) { $0.lastSeq > 0 }
        try c.closeFile()
        c.relaunch()
        #expect(try c.openFile() != nil)
    }

    // MARK: A password set while the Keychain can't be read (OPN-424)

    /// Ana's encrypted document in its session, closed, on a Mac whose Keychain can be locked.
    func lockableSession(password: Bool = true) async throws -> (
        a: CollabMac, secrets: LockableSecrets, key: PackageCrypto.Key?, id: String
    ) {
        let secrets = LockableSecrets()
        let a = CollabMac("Ana", relay: relay, secrets: secrets)
        a.fileURL = folder("Ana").appending(path: "Secret plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        let key = password ? CollabMac.key() : nil
        try a.write(m, key: key)
        if let key { #expect(try a.open(key: key) == nil) } else { #expect(try a.openFile() == nil) }
        let s = try await a.start()
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.save()
        SessionFile.closed(documentID: a.documentID, center: a.center)
        return (a, secrets, key, a.documentID)
    }

    /// The person gives the document a password, and the save with it lands.
    func setPassword(_ a: CollabMac, _ key: PackageCrypto.Key) throws {
        SessionFile.passwordChanged(a.store, to: key, fileURL: a.fileURL, center: a.center)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: key)
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
    }

    enum Unreadable: CaseIterable {
        /// From before the document opens, so there's no question yet.
        case fromTheStart
        /// Once the question is up.
        case onceAsked
        /// The same, and the password is changed again before the Keychain is back.
        case changedTwice
        /// It's back between the password and its save.
        case backBeforeTheSave
    }

    /// A plain file took the encrypted one's place, and is given a password while the Keychain can't be read.
    /// The next opening asks, and nothing of the session is touched until the answer.
    @Test(arguments: Unreadable.allCases)
    func aPasswordSetWhileTheKeychainCantBeReadDoesntAnswer(_ when: Unreadable) async throws {
        let (a, secrets, original, id) = try await lockableSession()
        let real = try a.read(key: try #require(original))
        let before = try keptOf(a, id)
        try plant(a, id)
        a.relaunch()
        if when != .onceAsked { secrets.locked = true }
        #expect(try a.openFile() == nil)
        #expect((a.store.passwordGone != nil) == (when == .onceAsked))
        secrets.locked = true
        var key = CollabMac.key("Battery staple")
        if when == .backBeforeTheSave {
            SessionFile.passwordChanged(a.store, to: key, fileURL: a.fileURL, center: a.center)
            secrets.locked = false
            let ticket = SessionFile.willSave(a.store, inPlace: true)
            try a.write(a.store.model, key: key)
            SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
        } else {
            try setPassword(a, key)
        }
        if when == .changedTwice {
            key = CollabMac.key("Another one")
            try setPassword(a, key)
        }
        SessionFile.closed(documentID: id, center: a.center)

        secrets.locked = false
        for _ in 0..<2 {
            a.relaunch()
            #expect(try a.open(key: key) == nil)
            #expect(a.store.passwordGone?.hasNewPassword == true)
            #expect(a.center.sessions.isEmpty && a.store.collab == nil)
            SessionFile.answer(.later, a.controller)
            #expect(try keptOf(a, id).files == before.files, "the session's files, and no note left beside them")
            #expect(try keptOf(a, id).secret == before.secret)
        }
        // The real file isn't asked about.
        try a.write(real, key: original)
        #expect(try a.open(key: try #require(original)) != nil)
        #expect(a.store.passwordGone == nil)
    }

    /// The Keychain can be read, but the note beside the session's files can't be written (a full disk): the
    /// Keychain has it all the same, and the next opening asks.
    @Test func aPasswordSetDoesntAnswerWhenTheNoteCantBeWritten() async throws {
        let (a, _, _, id) = try await lockableSession()
        try plant(a, id)
        a.relaunch()
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone != nil)
        // A folder in the note's place: writing it fails.
        try FileManager.default.createDirectory(
            at: a.center.file(id, "unanswered").appending(path: "x"), withIntermediateDirectories: true)
        let key = CollabMac.key("Battery staple")
        try setPassword(a, key)
        SessionFile.closed(documentID: id, center: a.center)
        a.relaunch()
        #expect(try a.open(key: key) == nil)
        #expect(a.store.passwordGone?.hasNewPassword == true)
    }

    /// Rejoin is the answer for that password too, and it isn't asked again.
    @Test func rejoiningAnswersForAPasswordSetMeanwhile() async throws {
        let (a, secrets, _, id) = try await lockableSession()
        try plant(a, id)
        a.relaunch()
        secrets.locked = true
        #expect(try a.openFile() == nil)
        let key = CollabMac.key("Battery staple")
        try setPassword(a, key)
        SessionFile.closed(documentID: id, center: a.center)
        secrets.locked = false
        a.relaunch()
        #expect(try a.open(key: key) == nil)
        let s = try #require(SessionFile.answer(.rejoin, a.controller))
        await whenReplica(s) { s.status == .live && s.pending == nil }
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        a.relaunch()
        #expect(try a.open(key: key) != nil)
        #expect(a.store.passwordGone == nil)
    }

    /// A document that never had a password gets its first one meanwhile: there's nothing to ask, and it's
    /// back in its session.
    @Test func aFirstPasswordSetMeanwhileIsntAskedAbout() async throws {
        let (a, secrets, _, id) = try await lockableSession(password: false)
        a.relaunch()
        secrets.locked = true
        #expect(try a.openFile() == nil)
        let key = CollabMac.key("Battery staple")
        try setPassword(a, key)
        SessionFile.closed(documentID: id, center: a.center)
        secrets.locked = false
        a.relaunch()
        #expect(try a.open(key: key) != nil)
        #expect(a.store.passwordGone == nil)
    }
}
