import CryptoKit
import Foundation
import NexusCore
import NexusFormat
import NexusReplica
import NexusScene
import Observation

/// Live co-editing (M46): a document's session on an OpenNexus Server. The replica
/// (`NexusReplica`) does the merging; this binds it to a `DocumentStore`, keeps sessions
/// across launches, and reaches the relay through `OpenNexusNet.xpc` like every other
/// network job (D313).

// MARK: The way to the relay

// MARK: Records

/// What's kept about a session between launches (in the container, by document id). The
/// invite and the end secret are in the Keychain.
public struct CollabRecord: Codable, Equatable, Sendable {
    public var documentID: String
    public var server: String
    public var room: String
    public var host: Bool
    public var replica: String
    public var saved: RoomClient.Saved
    public var started: Date
    /// The path of the document's own file, when known: a copy of it elsewhere (or a
    /// Duplicate) carries the same document id but isn't in the session.
    public var file: String?
    /// Whether that was in this app's own folder, for a path in an app's folder (iOS), whose path changes
    /// with an update; nil for any other, and in a record from before this was kept (OPN-418).
    var inApp: Bool?
    /// For a document with a password: what shows that this is the latest record, and unaltered
    /// (`CollabCenter.trusts`, OPN-365).
    var seal: String?
    /// The person ended or left the session, which goes on until their lock is sent (D878).
    var parting: CollabSession.Parting?
}

struct CollabSecrets: Codable {
    var fragment: String
    var end: String?
}

// MARK: The coordinator

/// Starts, joins, resumes and ends sessions. One session per document.
@MainActor
@Observable
public final class CollabCenter {
    public static let shared: CollabCenter = {
        let center = CollabCenter(
            directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appending(path: "OpenNexus/Collab"))
        center.libraryPlace = { SyncCenter.shared.place(of: $0, near: $1) }
        center.inSameLibrary = { a, b in
            guard let library = SyncCenter.shared.library(containing: a) else { return false }
            return library.id == SyncCenter.shared.library(containing: b)?.id
        }
        return center
    }()

    @ObservationIgnored let directory: URL?
    @ObservationIgnored public var share: ShareCenter
    @ObservationIgnored public var prefs: Preferences
    /// How sockets reach a relay (tests use one in memory).
    @ObservationIgnored public var connector: (any RoomConnector)?
    /// Where the sync library that holds a file knows the document with that id to be (D876).
    @ObservationIgnored var libraryPlace: (_ documentID: String, _ near: URL) -> URL? = { _, _ in nil }
    /// Whether two places are in one sync library's folder.
    @ObservationIgnored var inSameLibrary: (URL, URL) -> Bool = { _, _ in false }
    /// How long a session waits between saves of its replica.
    @ObservationIgnored public var saveDelay = Duration.seconds(1)
    /// Where a view-only copy's edits made while it was closed are kept when the folder
    /// beside its file can't be written (with joined sessions' copies).
    @ObservationIgnored public var copiesFolder: URL?
    /// How to name `copiesFolder` to the person ("On My iPad › OpenNexus"); nil when the
    /// app opens the copy itself (`onKeptCopy`).
    @ObservationIgnored public var copiesFolderName: String?
    /// Such a copy was written (the app opens it).
    @ObservationIgnored public var onKeptCopy: ((URL) -> Void)?
    /// How the session's files are written (tests make it fail, as a full disk would).
    @ObservationIgnored var writeFile: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    /// What the Keychain says of the sealed files' versions (`versions`), read once.
    @ObservationIgnored var fileVersions: [String: SessionFileVersions] = [:]
    @ObservationIgnored let secretWriter = SecretWriter()
    public private(set) var sessions: [String: CollabSession] = [:]

    public init(directory: URL?, share: ShareCenter = .shared, prefs: Preferences = .shared) {
        self.directory = directory
        self.share = share
        self.prefs = prefs
        copiesFolder = directory?.deletingLastPathComponent().appending(path: "Sessions")
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case networkOff
        case noServer
        case noCredential(String)
        case badInvite
        case keychainUnreadable
        case failed(String)
        /// An earlier session of the document still waits for this copy's AI lock (D884).
        case lockUnsent

        public var description: String {
            switch self {
            case .lockUnsent:
                Loc.t(
                    "This document is still in an earlier live session, which hasn’t had its on-device AI setting yet. Close the document and open it again to send it."
                )
            case .networkOff:
                Loc.t(
                    "Live sessions use the network, which is off. Turn on “Use the network” and “Live co-editing” in Settings › Privacy & Data."
                )
            case .noServer: Loc.t("Live sessions need an OpenNexus Server. Add one in Settings › Sharing.")
            case .noCredential(let name): Loc.f("%@ has no upload token saved. Edit it in Settings › Sharing.", name)
            case .badInvite: Loc.t("That isn’t an OpenNexus invite link.")
            case .keychainUnreadable:
                Loc.t("The Keychain can’t be read, so a live session can’t start. Try again once it’s unlocked.")
            case .failed(let why): why
            }
        }
    }

    public var networkOn: Bool { prefs.bool("network.enabled") && prefs.bool("network.collab") }
    public var servers: [ShareDestination] { share.store.destinations.filter { $0.kind == .server } }

    /// Your name: Settings › Editing › Comment author, or the account name.
    public var myName: String {
        let n = prefs.string("editing.commentAuthor").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? CanvasHosts.platform().userName : n
    }

    func roomConnector() -> any RoomConnector {
        if let connector { return connector }
        return PlatformNetwork.connector(purpose: Loc.t("Live session"), log: share.log)
    }

    // MARK: Starting and joining

    /// Creates a room on `server`, then connects with the whole document as its first batch.
    public func start(store: DocumentStore, documentID: String, server: ShareDestination) async throws
        -> CollabSession
    {
        guard networkOn else { throw Failure.networkOff }
        // It may hold the secret of a session this document is in, whose place another would take (D884).
        // First: what can't be read doesn't say that no lock waits to be sent either.
        guard canReadSecrets(documentID) else { throw Failure.keychainUnreadable }
        // It isn't in the session it was in (live co-editing was off, say). One that still has a lock
        // to send isn't written over: its outbox and its invite are all there is to send it with.
        if record(documentID)?.saved.unsentLock != nil, share.secrets.hasSecret(Self.account(documentID)) {
            throw Failure.lockUnsent
        }
        guard let token = share.credential(server) else { throw Failure.noCredential(server.name) }
        let s = Invite.newSecrets()
        let body: JSONValue = .object([
            "read": .string(Invite.digest(s.read)), "write": .string(Invite.digest(s.write)),
            "end": .string(Invite.digest(s.end)),
        ])
        let job = NetJob(
            action: .createRoom, purpose: Loc.t("Live session"), destination: server, secret: token,
            allowedHosts: server.hosts)
        let reply = await share.transport.perform(job, body: Data(CanonicalJSON.compact(body).utf8))
        share.log.append(reply.log)
        guard reply.ok, let room = reply.object else {
            throw Failure.failed(reply.error ?? Loc.t("The server didn’t create the session."))
        }
        let invite = Invite(server: server.server, room: room, key: s.key, read: s.read, write: s.write)
        // Without its secret there'd be no way back into it.
        let secrets = (try? JSONEncoder().encode(CollabSecrets(fragment: invite.fragment, end: s.end))) ?? Data()
        guard share.secrets.updateSecret(secrets, Self.account(documentID)) else {
            await endRoom(room, secret: s.end, on: server)
            throw Failure.keychainUnreadable
        }
        // One whose last session can't be checked starts this one locked (D878).
        if store.ai.doubt != nil { store.lockCopy(.sessionUnknown) }
        let (replica, seed) = Replica.seed(store.model, id: ReplicaID.make())
        let session = CollabSession(
            center: self, documentID: documentID, invite: invite, endSecret: s.end, isHost: true, replica: replica,
            saved: .init())
        remember(documentID, .open)
        sessions[documentID] = session
        session.bind(store)
        // Files kept for an earlier session of this document don't belong to this one.
        if session.sessionSeal.sealingKey != nil {
            recordVersions(documentID) { v in Self.contentFiles.forEach { v.gone($0) } }
        }
        session.client.send(seed)
        session.client.start()
        session.saveNow()
        return session
    }

    /// Joins from an invite link. The session's document arrives with its first welcome
    /// (`onReady`); the app then opens a copy and binds it.
    public func join(_ link: String) throws -> CollabSession {
        guard networkOn else { throw Failure.networkOff }
        guard let invite = Invite(link: link) else { throw Failure.badInvite }
        // Already in it here: the same window.
        if let s = sessions.values.first(where: { $0.invite.room == invite.room }) { return s }
        let documentID = UUID().uuidString
        // Without its secret there'd be no way back into it after a restart, as in `start` (OPN-428).
        let secrets = (try? JSONEncoder().encode(CollabSecrets(fragment: invite.fragment, end: nil))) ?? Data()
        guard share.secrets.updateSecret(secrets, Self.account(documentID)) else { throw Failure.keychainUnreadable }
        let session = CollabSession(
            center: self, documentID: documentID, invite: invite, endSecret: nil, isHost: false,
            replica: Replica(id: ReplicaID.make()), saved: .init())
        remember(documentID, .open)
        sessions[documentID] = session
        session.client.start()
        return session
    }

    /// A document opened that was in a session: reconnect, sending what changed offline.
    /// `fileURL`: the document's own file, so a copy of it elsewhere isn't taken for it, and
    /// edits made to it while closed that can't join the session are kept beside it.
    /// `agreed`: the person said to go on without the password the document had (D877).
    @discardableResult
    public func resume(store: DocumentStore, documentID: String, fileURL: URL? = nil, agreed: Bool = false)
        -> CollabSession?
    {
        if let s = sessions[documentID] {
            if s.store === store { return s }
            if s.closing {
                // Its window is still closing (the iPad finishes a close later): it's done now.
                suspend(documentID)
            } else if s.store != nil {
                // Another window with the same id while the session's is open.
                switch Self.match(s.fileURL, fileURL) {
                case .different:
                    // A Duplicate, or a copy of the file elsewhere: a document of its own now.
                    Self.separate(store, lock: s.aiLock, from: fileURL == nil ? nil : documentID)
                    note = Self.separatedNote
                case .same, .unknown:
                    // The same file open twice: it isn't separated (that would strand the
                    // session), and this window isn't in the session.
                    note = Loc.t("This document is open in another window, which is in the live session")
                    store.doubt(.otherWindow)
                }
                return nil
            } else if store.missingSession != nil
                || isUnanswered(documentID, store.fileSeal.forSession(at: fileURL))
            {
                // The document's window went away without closing it. What it had is written, sealed if it
                // had a password, and the document asks like any other below (D877, D876).
                suspend(documentID)
            } else {
                // A joined session's copy opening: it catches up with what came since it was
                // written (from the session's state a moment ago, so nothing in it was edited
                // elsewhere).
                s.fileURL = fileURL
                s.adopt(store, base: store.model)
                return s
            }
        }
        // Locked: there's no key to read or write the session's files with (D730).
        guard !store.fileSeal.isWithheld else { return nil }
        // An encrypted document's session files from before 0.5 are plain: sealed now, also
        // when the session can't be joined (D730).
        let seal = store.fileSeal.forSession(at: fileURL)
        // It lost the password those files were sealed with, and the person hasn't said how (D877).
        let unanswered = isUnanswered(documentID, seal)
        // The session's file isn't found, and the person hasn't said whether this is it (D876).
        let missing = store.missingSession != nil
        if unanswered, agreed, networkOn, record(documentID) != nil {
            // Plain files there were written by someone else, or are older than the sealed ones: none is
            // believed, now or at a later opening (OPN-385).
            for ext in Self.contentFiles {
                guard let d = try? Data(contentsOf: file(documentID, ext)) else { continue }
                setAside(documentID, ext, d, seal)
            }
        }
        if seal.sealingKey != nil, agreed || !(unanswered || missing), isSessionsFile(fileURL, documentID) {
            convertFiles(documentID, to: seal)
        }
        if networkOn, record(documentID) != nil, versions(documentID) == nil {
            // Nothing says which of the files is the latest, or whether a document without a password
            // had one (D877), so none is opened, and all stay.
            note = Self.keychainNote
            // The note says so already; the lock's control says what that means for AI.
            doubt(store, documentID, fileURL: fileURL)
            return nil
        }
        guard networkOn, let record = record(documentID) else {
            settleLock(store, documentID, fileURL: fileURL)
            addDoubtNote(store)
            return nil
        }
        let data: Data
        switch share.secrets.lookUp(Self.account(documentID)) {
        case .found(let secret): data = secret
        case .missing:
            settleLock(store, documentID, fileURL: fileURL)
            addDoubtNote(store)
            return nil
        case .failed:
            // That isn't "it's in no session" (D884), so its lock isn't known either (D878).
            settleLock(store, documentID, fileURL: fileURL)
            note = Self.keychainNote
            return nil
        }
        guard let secrets = try? JSONDecoder().decode(CollabSecrets.self, from: data),
            let invite = Invite(fragment: secrets.fragment)
        else {
            settleLock(store, documentID, fileURL: fileURL)
            addDoubtNote(store)
            return nil
        }
        // A copy of the session's file elsewhere, or a Duplicate, carries the same id but isn't
        // the session's file (its edits would go out as if the file had them). The file is told
        // by identity, not by how its path is spelled; when that can't be settled the session
        // is kept and the person told. A record from 0.4 has no path: the first file to open
        // with the id is taken as the session's, and its path is kept from then on.
        var notice: String?
        if let path = record.file {
            switch Self.match(URL(fileURLWithPath: path), fileURL) {
            case .same: break
            // Moved, and another file lies where it was.
            case .different where store.isNotedFile: break
            case .different:
                Self.separate(store, lock: .unknown, from: fileURL == nil ? nil : documentID)
                note = Self.separatedNote
                return nil
            case .unknown:
                notice = Loc.f(
                    "This may be a copy of the session’s document at %@ · edits here go to the session", path)
            }
        }
        // The person says what became of the password, or whether this is the session's file, before
        // anything is read, sent or written (D877, D876). One answer does for both.
        if missing {
            guard agreed else {
                // Meanwhile it isn't in the session, where someone may have locked it (D878).
                doubt(store, documentID, fileURL: fileURL)
                store.passwordGone = PasswordGone(
                    documentID: documentID, fileURL: fileURL, unsent: unanswered && !record.saved.outbox.isEmpty,
                    hasNewPassword: unanswered && seal.sealingKey != nil, lostPassword: unanswered, why: .notFound)
                return nil
            }
            store.missingSession = nil
            if let fileURL {
                let was = places[documentID]?.was
                places.note(documentID, fileURL, tag: store.fileSeal.key?.info.tag, was: was)
            }
        }
        if unanswered {
            guard agreed else {
                // Meanwhile it isn't in the session, where someone may have locked it (D878).
                doubt(store, documentID, fileURL: fileURL)
                store.passwordGone = PasswordGone(
                    documentID: documentID, fileURL: fileURL, unsent: !record.saved.outbox.isEmpty,
                    hasNewPassword: seal.sealingKey != nil)
                return nil
            }
            if seal.sealingKey == nil {
                passwordRemoved(documentID)
            } else {
                recordVersions(documentID, now: true) { $0.answered() }
                forgetPasswordsSet(documentID)
            }
        }
        var saved = record.saved
        let replica: Replica
        let lost: Bool
        // Edits the relay hadn't acknowledged when the replica was last kept.
        var unsent = false
        let trusted = trusts(record, seal)
        if !trusted, let d = try? Data(contentsOf: place(documentID, "replica", sealed: true)) {
            // How far it had got isn't known, so it can't go on from there.
            setAside(documentID, "replica", d, seal, from: place(documentID, "replica", sealed: true))
        }
        // Nothing on this disk is believed after the question: not even a replica the Keychain knows
        // nothing of.
        if !unanswered, trusted, saved.lastSeq > 0, let d = content(documentID, "replica", seal),
            let r = try? Replica(decoding: d)
        {
            replica = r
            lost = false
        } else {
            // The replica is lost, can't be opened with the document's key (D730), or never had
            // anything from the relay: start empty and take the session's state again when it
            // arrives.
            replica = Replica(id: record.replica)
            saved.lastSeq = 0
            // Batches that go with it: their numbers are used again, so the others see no gap.
            saved.nextBatch = saved.outbox.first?.id ?? saved.nextBatch
            saved.outbox = []
            // All of the room is asked for again.
            saved.missed = nil
            saved.heard = nil
            saved.loose = nil
            // A lock among them isn't lost: the copy has it, and says it again (D878).
            if saved.unsentLock != nil { store.lockCopy() }
            saved.unsentLock = nil
            // A record that isn't believed doesn't say it was never let in.
            if !trusted || unanswered { saved.welcomed = true }
            lost = true
            unsent = !trusted || unanswered || !record.saved.outbox.isEmpty
        }
        let session = CollabSession(
            center: self, documentID: documentID, invite: invite, endSecret: secrets.end, isHost: record.host,
            replica: replica, saved: saved)
        session.fileURL = fileURL
        session.notice = notice
        session.parting = record.parting
        remember(documentID, .open)
        sessions[documentID] = session
        // What the session last knew was in the file: edits made to it while it was closed
        // are what differs from this (OPN-63).
        let base = Reopening.chooseBase(
            file: store.model, base: content(documentID, "base", seal).flatMap(Reopening.decodeBase),
            next: content(documentID, "base-next", seal).flatMap(Reopening.decodeBase))
        if lost {
            // Nothing is kept on disk for it until the session's state has arrived and the
            // file's version is merged with it (`reconcilePending`). With edits that may never
            // have been sent, the base can't be merged against: a save put them in the file and
            // the base alike, so they'd read as what the session already had, and its state
            // would replace them. Without a base every difference is kept (OPN-359).
            session.pending = .init(base: unsent ? nil : base)
            session.bind(store)
        } else {
            session.adopt(store, base: base)
        }
        // Reopening may have had to leave the session to keep the file's edits (`reconcile`).
        if sessions[documentID] === session {
            // A record without the file's path (0.4), or with that of one that isn't found, takes this one now.
            if record.file == nil || missing { session.saveNow() }
            session.client.start()
        }
        return session
    }

    /// Why the last `resume` didn't put a document in its session, for the window to say;
    /// read once (`takeNote`).
    @ObservationIgnored var note: String?

    public func takeNote() -> String? {
        defer { note = nil }
        return note
    }

    enum FileMatch { case same, different, unknown }

    /// Whether `url` is the session's file `recorded`: by identity, whatever the spelling
    /// (`/private/var` or `/var`, a symlinked folder, letter case). A recorded file that's
    /// gone (moved, renamed) makes `url` the session's; one that can't be compared (an
    /// iCloud placeholder not downloaded, no identifier to read) is unknown.
    nonisolated static func match(_ recorded: URL?, _ url: URL?) -> FileMatch {
        guard let recorded else { return url == nil ? .different : .unknown }
        guard let url else { return .different }
        let a = recorded.resolvingSymlinksInPath().standardizedFileURL
        let b = url.resolvingSymlinksInPath().standardizedFileURL
        if a.path(percentEncoded: false) == b.path(percentEncoded: false) { return .same }
        let fm = FileManager.default
        func id(_ u: URL) -> (any NSCopying & NSSecureCoding & NSObjectProtocol)? {
            try? u.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        }
        if let ia = id(a), let ib = id(b) { return ia.isEqual(ib) ? .same : .different }
        let placeholder = a.deletingLastPathComponent().appending(path: ".\(a.lastPathComponent).icloud")
        if !fm.fileExists(atPath: a.path(percentEncoded: false)),
            !fm.fileExists(atPath: placeholder.path(percentEncoded: false))
        {
            return .same
        }
        return .unknown
    }

    /// What's said when that happens: true whether this is a copy, or the original whose
    /// session another file took over.
    static var separatedNote: String {
        Loc.t("Another file holds this document’s live session, so this one is a document of its own now")
    }

    /// A document that carries a session's id but isn't its file: it gets an id of its own.
    /// `from`: the id of the file it may be a copy of. It takes along what's kept for that one, with its
    /// first save (D876). `lock`: what's known of that session's AI lock, which a copy of its document
    /// keeps (D878).
    static func separate(_ store: DocumentStore, lock: SessionAILock, from source: String? = nil) {
        keep(lock, in: store)
        separate(store, from: source)
    }

    /// A copy of a session's document keeps what's known of its AI lock (D878).
    static func keep(_ lock: SessionAILock, in store: DocumentStore) {
        switch lock {
        case .unlocked: break
        case .locked: store.lockCopy(.session)
        case .unknown: store.lockCopy(.sessionUnknown)
        }
    }

    /// It has nothing more to do with the session it was in, or may have been.
    static func leaveDoubt(_ store: DocumentStore) {
        // What isn't known of that session's lock stays with the copy (D878).
        if store.ai.doubt != nil { store.lockCopy(.sessionUnknown) }
        // What's remembered of it is about the document that keeps its id.
        store.noDoubt()
        store.onLockSettled = nil
    }

    static func separate(_ store: DocumentStore, from source: String? = nil) {
        leaveDoubt(store)
        let id = UUID().uuidString
        store.updateDocument { $0.manifestExtra["documentID"] = .string(id) }
        if store.settledID != nil { store.settledID = id }
        if let source {
            store.newID = NewID(id: id, source: source, inFile: source, kind: .second)
        } else {
            store.newID?.id = id
        }
        // Asked about the document it was (D880).
        store.passwordGone = nil
        store.missingSession = nil
    }

    /// Ends the session for everyone (host) and deletes what the server kept.
    /// Not while a lock from this copy hasn't reached the relay: it's never thrown away (D878). The
    /// session goes on until it has, then ends (`CollabSession.parting`).
    public func end(_ session: CollabSession) async {
        guard await !session.waitsForLock(.end) else { return }
        await endNow(session)
    }

    func endNow(_ session: CollabSession) async {
        if let secret = session.endSecret, let server = servers.first(where: { $0.server == session.invite.server }) {
            await endRoom(session.invite.room, secret: secret, on: server)
        } else if let secret = session.endSecret {
            // The server was removed from Settings: reach it from the invite.
            var d = ShareDestination(id: "session", kind: .server, name: "")
            d.server = session.invite.server
            await endRoom(session.invite.room, secret: secret, on: d)
        }
        session.client.leave()
        forget(session)
    }

    private func endRoom(_ room: String, secret: String, on server: ShareDestination) async {
        var job = NetJob(
            action: .endRoom, purpose: Loc.t("End live session"), destination: server, secret: "",
            allowedHosts: server.hosts, object: room)
        job.writeSecret = secret
        share.log.append(await share.transport.perform(job, body: Data()).log)
    }

    /// The document closed: the session waits on disk until it opens again. One still
    /// waiting for the session's state (a lost replica) keeps nothing new on disk.
    public func suspend(_ documentID: String) {
        guard let s = sessions[documentID] else { return }
        s.saveTask?.cancel()
        s.saveTask = nil
        save(s)
        secretWriter.finish()
        s.client.leave()
        s.unbind()
        sessions[documentID] = nil
    }

    /// Leaves the session without keeping anything on disk: the base and the replica stay as
    /// they were, so the next opening finds the file's edits again (OPN-63).
    func detach(_ s: CollabSession) {
        s.detached = true
        s.saveTask?.cancel()
        s.saveTask = nil
        s.client.leave()
        s.syncLock()
        let store = s.store
        let known = s.aiLock
        s.unbind()
        if sessions[s.documentID] === s { sessions[s.documentID] = nil }
        // The session goes on, and this window won't hear what's locked in it (D878).
        if case .locked = known { return }
        if let store { doubt(store, s.documentID, fileURL: s.fileURL) }
    }

    /// The document's last save before closing went through (the iPad, which has no other
    /// word of it): the version written becomes the base.
    public func confirmFileWrite(_ documentID: String) {
        guard sessions[documentID] == nil else { return }
        let sealed = versions(documentID)?.isBound("base-next") == true
        let next = place(documentID, "base-next", sealed: sealed)
        guard FileManager.default.fileExists(atPath: next.path(percentEncoded: false)) else { return }
        try? FileManager.default.removeItem(at: place(documentID, "base", sealed: sealed))
        try? FileManager.default.moveItem(at: next, to: place(documentID, "base", sealed: sealed))
        recordVersions(documentID, now: true) { $0.confirm() }
    }

    /// Leaves the session; the document stays as it is, on its own.
    /// As `end`, not before a lock from this copy has been sent.
    public func leave(_ session: CollabSession) {
        if session.hasUnsentLock {
            session.parting = .leave
            session.saveNow()
            return
        }
        session.client.leave()
        forget(session)
    }

    /// The session is over for this device: its files go. Those set aside (`setAside`) stay, since
    /// one may hold the only copy of edits never sent.
    /// What it left of the AI lock is remembered first, where a quit or a crash can't lose it, and
    /// the document is saved before the files go (D878).
    func forget(_ session: CollabSession) {
        let id = session.documentID
        guard sessions[id] === session else { return }
        let memory = session.keepLock()
        let store = session.store
        remember(id, memory)
        if memory != .ended { store?.onLockSettled = { [weak self] in self?.remember(id, nil) } }
        session.unbind()
        sessions[id] = nil
        share.secrets.deleteSecret(Self.account(id))
        let finish: @MainActor (Bool) -> Void = { [weak self] _ in
            // Not those of a session started since.
            guard let self, sessions[id] == nil else { return }
            removeFiles(id)
            if memory == .ended { remember(id, nil) }
        }
        if let store, !store.ai.sealed, !store.ai.isClosed, let save = store.onSaveNow {
            save(finish)
        } else {
            finish(false)
        }
    }

    func removeFiles(_ documentID: String) {
        for ext in ["json"] + Self.contentFiles {
            try? FileManager.default.removeItem(at: file(documentID, ext))
            // Not those from before a password was removed: they stay (D863).
            if versions(documentID)?.isBound(ext) == true {
                try? FileManager.default.removeItem(at: place(documentID, ext, sealed: true))
            }
        }
        forgetVersions(documentID)
    }

    // MARK: Files

    static func account(_ documentID: String) -> String { "collab:\(documentID)" }

    func file(_ documentID: String, _ ext: String) -> URL {
        (directory ?? FileManager.default.temporaryDirectory).appending(path: "\(documentID).\(ext)")
    }

    public func record(_ documentID: String) -> CollabRecord? {
        guard directory != nil, let d = try? Data(contentsOf: file(documentID, "json")) else { return nil }
        return try? ShareStore.decoder.decode(CollabRecord.self, from: d)
    }

    // MARK: Sealing (D730)
    //
    // `replica`, `base` and `base-next` hold the document's content. While it has a password
    // each is sealed with the document's key (`writeContent`, `PackageCrypto.seal`) before it's
    // written, so no plain copy exists even for a moment, and opened with `opened`
    // (`PackageCrypto.open`), if it's this document's, this file and the latest
    // (`SessionFileVersions`, OPN-365). The record (`json`) holds no content: its unsent edits are
    // sealed with the room's key, which is in the Keychain. It says whether it's the latest (`trusts`).

    /// The session's files that hold the document's content.
    static let contentFiles = ["replica", "base", "base-next"]

    /// Where one of them is. A sealed one never has the name of a plain one, so a plain one that's
    /// written can't replace it (D863).
    func place(_ documentID: String, _ ext: String, sealed: Bool) -> URL {
        file(documentID, sealed ? ext + "-sealed" : ext)
    }

    /// Those that are there, sealed and plain.
    private func contentPlaces(_ documentID: String) -> [URL] {
        Self.contentFiles.flatMap { [place(documentID, $0, sealed: false), place(documentID, $0, sealed: true)] }
            .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// Whether there's anything of a session of that document on this disk.
    func keepsSession(_ documentID: String) -> Bool {
        record(documentID) != nil || !contentPlaces(documentID).isEmpty
    }

    /// Whether any document's session file is sealed with that key, those set aside included, as far as can be
    /// told: a password that's forgotten can't be had back (D892).
    func keepsAny(sealedWith info: PackageCrypto.Info) -> Bool {
        guard let directory else { return false }
        guard let names = SnapshotStore.names(in: directory) else { return true }
        return names.contains { name in
            guard Self.contentFiles.contains(where: { name.contains(".\($0)") }) else { return false }
            // One that can't be read, or doesn't say what sealed it, may need any password.
            guard let data = try? Data(contentsOf: directory.appending(path: name), options: .mappedIfSafe) else {
                return true
            }
            guard let sealed = PackageCrypto.info(ofSealed: data) else { return !Self.looksPlain(data) }
            return sealed.tag == info.tag
        }
    }

    /// The names of those kept for a document that it can't use: set aside, or sealed when it has no
    /// password.
    func hiddenFiles(_ documentID: String, sealed: Bool) -> [String] {
        Self.contentFiles.flatMap { ext in
            let old = place(documentID, ext, sealed: true)
            let left = !sealed && FileManager.default.fileExists(atPath: old.path(percentEncoded: false))
            return filesSetAside(documentID, ext).map(\.url.lastPathComponent) + (left ? [old.lastPathComponent] : [])
        }
    }

    /// Added to the name of one that couldn't be opened, when it's set aside.
    static let unopened = ".unopened"

    /// How many of each content file are kept set aside. One is added when the password changed
    /// on another device, or a copy with another password took the original's place: rare, so
    /// five reach well back, and each can be as large as the document, so there's a limit.
    static let unopenedKept = 5

    /// What one of them holds, or nil when it's missing or can't be opened (it's set aside
    /// then). A plain one whose sealing failed (`convertFiles`) is read as it is, unless a
    /// sealed one was ever written in its place.
    func content(_ documentID: String, _ ext: String, _ seal: FileSeal) -> Data? {
        let sealed = seal.sealingKey != nil
        let url = place(documentID, ext, sealed: sealed)
        let data = try? Data(contentsOf: url)
        if let key = seal.sealingKey {
            if let data, let opened = opened(documentID, ext, data, [key]) { return opened.content }
            if versions(documentID)?.isBound(ext) == false,
                let plain = try? Data(contentsOf: file(documentID, ext)), Self.readable(plain, ext)
            {
                return plain
            }
        } else if let data, Self.looksPlain(data) {
            return data
        }
        if let data { setAside(documentID, ext, data, seal, from: url) }
        return nil
    }

    /// Whether `data` is one of the content files, whole and in the clear.
    static func readable(_ data: Data, _ ext: String) -> Bool {
        ext == "replica" ? (try? Replica(decoding: data)) != nil : Reopening.decodeBase(data) != nil
    }

    /// Whether `data` is text rather than sealed bytes, even if it's damaged: they're all JSON.
    static func looksPlain(_ data: Data) -> Bool {
        data.starts(with: Data("{\"".utf8)) || String(data: data, encoding: .utf8) != nil
    }

    /// Keeps a file that can't be opened beside the others: `<id>.replica.unopened`, then
    /// `<id>.replica.unopened-2` and so on, the oldest removed once there are more than
    /// `unopenedKept`. It may belong to another password (a copy of the document, or a password
    /// changed on another device) and hold edits never sent. Damaged plain text of a document
    /// with a password is sealed on the way, so none is left in the clear. If it can't be set
    /// aside it stays where it is. `from`: where it is, if not at the plain one's place.
    func setAside(_ documentID: String, _ ext: String, _ data: Data, _ seal: FileSeal, from: URL? = nil) {
        let url = from ?? file(documentID, ext)
        let earlier = filesSetAside(documentID, ext)
        let number = (earlier.last?.number ?? 0) + 1
        let aside = file(documentID, ext + Self.unopened + (number == 1 ? "" : "-\(number)"))
        if let key = seal.sealingKey, Self.looksPlain(data) {
            guard
                let sealed = try? PackageCrypto.seal(
                    data, with: key, as: .init(document: documentID, role: ext + Self.unopened, version: number)),
                (try? writeFile(sealed, aside)) != nil
            else { return }
            try? FileManager.default.removeItem(at: url)
        } else {
            guard rename(url.path(percentEncoded: false), aside.path(percentEncoded: false)) == 0 else { return }
        }
        // Only once the new one is in place.
        for old in earlier.dropLast(Self.unopenedKept - 1) { try? FileManager.default.removeItem(at: old.url) }
    }

    /// The files set aside for one of the content files, oldest first.
    func filesSetAside(_ documentID: String, _ ext: String) -> [(number: Int, url: URL)] {
        let first = file(documentID, ext + Self.unopened)
        let folder = first.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.compactMap { name -> (number: Int, url: URL)? in
            guard name.hasPrefix(first.lastPathComponent) else { return nil }
            let rest = name.dropFirst(first.lastPathComponent.count)
            if rest.isEmpty { return (1, first) }
            guard rest.first == "-", let n = Int(rest.dropFirst()), n > 1 else { return nil }
            return (n, folder.appending(path: name))
        }
        .sorted { $0.number < $1.number }
    }

    /// Whether `url` may be the file of the session kept for that document (`match`): a copy
    /// elsewhere, perhaps with a password of its own, leaves the session's files alone.
    func isSessionsFile(_ url: URL?, _ documentID: String) -> Bool {
        guard let path = record(documentID)?.file else { return true }
        return Self.match(URL(fileURLWithPath: path), url) != .different
    }

    /// Whether `url` is known to be that file, for a document whose password was `key`: the record is
    /// sealed with it and unaltered, so the path in it is the app's own word (D880), and the file is
    /// there, and is this one. One that's gone may have been renamed, and `url` be a copy of it.
    func isCertainlySessionsFile(_ url: URL?, _ documentID: String, _ key: PackageCrypto.Key) -> Bool {
        guard let record = record(documentID), record.seal != nil, trusts(record, .key(key)), let path = record.file,
            FileManager.default.fileExists(atPath: path)
        else { return false }
        return Self.match(URL(fileURLWithPath: path), url) == .same
    }

    /// Whether that document's live session has recorded the file at that place. The record says so by
    /// itself: whether the Keychain can be read now changes nothing about whose file it is.
    func isRecorded(_ documentID: String, at url: URL) -> Bool {
        guard let path = record(documentID)?.file else { return false }
        return Places.same(URL(fileURLWithPath: path), url)
    }

    /// Whether that document's live session has recorded another file than the one at `url`, and it isn't
    /// found: moved to where it can't be followed, in the Trash or deleted, or on a disk that's away.
    func isSessionsFileMissing(_ documentID: String, for url: URL) -> Bool {
        guard mayHaveSecret(documentID), let record = record(documentID), let path = record.file else { return false }
        let recorded = URL(fileURLWithPath: path)
        return !Places.same(recorded, url) && !Places.exists(recorded)
            && !Places.sameInContainer(recorded, url, wasInThisApp: record.inApp)
    }

    /// Whether the Keychain has that session's secret, or can't say: that isn't "there's no session".
    func mayHaveSecret(_ documentID: String) -> Bool {
        share.secrets.lookUp(Self.account(documentID)) != .missing
    }

    /// Whether the Keychain says what there is of that document's session, if only that there's nothing.
    func canReadSecrets(_ documentID: String) -> Bool {
        share.secrets.lookUp(Self.account(documentID)) != .failed && versions(documentID) != nil
    }

    /// Whether a sync library's word counts for which file that document is (D893). It learns ids from the
    /// files put into it, so it knows nothing of a session whose own file wasn't in it.
    func trustsLibrary(_ documentID: String, at url: URL) -> Bool {
        guard mayHaveSecret(documentID), let path = record(documentID)?.file else { return true }
        return inSameLibrary(URL(fileURLWithPath: path), url)
    }

    static var keychainNote: String {
        Loc.t("The Keychain can’t be read, so this document isn’t in its live session. Open it again to rejoin.")
    }

    /// Where each document's file is on this device.
    var places: Places {
        Places(
            file: SnapshotStore.testBase?.appending(path: "Places.json")
                ?? directory.map {
                    $0.deletingLastPathComponent().appending(path: "\($0.lastPathComponent).places.json")
                })
    }

    /// Seals the content files with the document's key. Each is read as sealed with it, as sealed with
    /// `old`, or as plain. A file only goes once its new form is written: if that can't be (the disk
    /// is full), it stays as it was for the next attempt, since it may be all there is of edits not
    /// sent yet. One that can't be opened is set aside. For a document without a password nothing is
    /// done: what's sealed is never written in the clear (D863), and what the session holds in
    /// memory is saved as plain files of its own.
    func convertFiles(_ documentID: String, to seal: FileSeal, from old: PackageCrypto.Key? = nil) {
        let kept = record(documentID)
        guard directory != nil, let key = seal.sealingKey,
            // Also when their record is missing or damaged: they hold the document all the same.
            kept != nil || !contentPlaces(documentID).isEmpty, versions(documentID) != nil
        else { return }
        // No other password is tried, remembered or not (D790).
        let keys = [key] + (old.map { [$0] } ?? [])
        for ext in Self.contentFiles {
            let sealed = place(documentID, ext, sealed: true)
            var data = try? Data(contentsOf: sealed)
            // An earlier version's, or from while the document had no password: later than a sealed
            // one, unless one has been sealed since.
            if let plain = try? Data(contentsOf: file(documentID, ext)) {
                let bound = versions(documentID)?.isBound(ext) ?? true
                let content = bound ? nil : opened(documentID, ext, plain, keys)?.content ?? plain
                if let content, Self.readable(content, ext) {
                    if let data { setAside(documentID, ext, data, seal, from: sealed) }
                    if writeContent(content, documentID, ext, seal) {
                        try? FileManager.default.removeItem(at: file(documentID, ext))
                    }
                    continue
                }
                setAside(documentID, ext, plain, seal)
                data = try? Data(contentsOf: sealed)
            }
            guard let data else {
                // Nothing sealed until now belongs in its place.
                if versions(documentID)?.isBound(ext) == false { recordVersions(documentID) { $0.gone(ext) } }
                continue
            }
            guard let found = opened(documentID, ext, data, keys), Self.readable(found.content, ext) else {
                setAside(documentID, ext, data, seal, from: sealed)
                continue
            }
            if found.key.info.tag != key.info.tag { writeContent(found.content, documentID, ext, seal) }
        }
        if let kept { convertRecord(kept, seal, keys) }
        secretWriter.finish()
    }

    /// The document's password changed: what's on disk is written again, then what the session
    /// has now.
    func reseal(_ s: CollabSession, from old: PackageCrypto.Key?) {
        convertFiles(s.documentID, to: s.sessionSeal, from: old)
        if s.fileBase != nil { s.baseDirty = true }
        s.saveNow()
    }

    func save(_ s: CollabSession) {
        // A lost replica waiting for the session's state, or a window that left to keep the
        // file's edits: nothing on disk changes (OPN-63). Nor while the document is locked:
        // what arrives then is written at the unlock (D730). The record goes with the replica,
        // whose place in the session it holds, so neither is written without the other.
        let seal = s.sessionSeal
        guard let directory, sessions[s.documentID] === s, s.pending == nil, !s.detached, !s.locked, !seal.isWithheld,
            let replica = try? s.client.replica.encoded()
        else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The password was removed here, or the person said to go on without it (D877). Once: this runs
        // as often as every second.
        if seal.sealingKey == nil, !s.savedPlain, wasSealed(s.documentID) { passwordRemoved(s.documentID) }
        s.savedPlain = seal.sealingKey == nil
        var r = CollabRecord(
            documentID: s.documentID, server: s.invite.server, room: s.invite.room, host: s.isHost,
            replica: s.client.replica.id, saved: s.client.saved, started: s.started,
            file: s.fileURL?.path(percentEncoded: false), inApp: s.fileURL.flatMap { Places.isInThisApp($0) })
        r.parting = s.parting
        writeRecord(r, seal)
        writeContent(replica, s.documentID, "replica", seal)
        // Only when it changed: a save of the file, or the file's edits merged or kept.
        if s.baseDirty, let base = s.fileBase,
            writeContent(Reopening.encodeBase(base), s.documentID, "base", seal)
        {
            s.baseDirty = false
            if s.nextBase == nil {
                try? FileManager.default.removeItem(
                    at: place(s.documentID, "base-next", sealed: seal.sealingKey != nil))
                if seal.sealingKey != nil { recordVersions(s.documentID) { $0.gone("base-next") } }
            }
        }
    }

    /// The first welcome of a session whose replica was lost: nothing else about it is written until
    /// the room's state is here, but this is, into the record as it stands (D884).
    func noteWelcomed(_ s: CollabSession) {
        let seal = s.sessionSeal
        guard var r = record(s.documentID), !seal.isWithheld, trusts(r, seal) else { return }
        r.saved.welcomed = true
        writeRecord(r, seal)
    }

    /// What the document's file is about to hold (a save starting): kept until the save is
    /// known to be done, so a crash in between can still tell its own save from an edit made
    /// elsewhere.
    func saveNext(_ s: CollabSession, _ model: DocumentModel) {
        guard let directory, !s.locked, !s.sessionSeal.isWithheld else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        writeContent(Reopening.encodeBase(model), s.documentID, "base-next", s.sessionSeal)
    }
}

// MARK: A session

/// One document's live session: its client, the people in it, and the store it's bound to.
@MainActor
@Observable
public final class CollabSession: CollabBinding {
    public struct Person: Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var colour: String
        public var presence: Presence?
    }

    public let documentID: String
    public let invite: Invite
    public let isHost: Bool
    @ObservationIgnored let endSecret: String?
    @ObservationIgnored public let client: RoomClient
    @ObservationIgnored weak var center: CollabCenter?
    @ObservationIgnored public private(set) weak var store: DocumentStore?
    @ObservationIgnored let started = Date()
    public private(set) var status: RoomClient.Status = .connecting
    public private(set) var people: [Person] = []
    public private(set) var role: RoomClient.Role?
    /// The relay turned an edit down (a view-only invite): its words, once.
    public private(set) var refusal: String?

    /// The first document arrived (joining): the app opens a copy and binds it.
    @ObservationIgnored public var onReady: ((DocumentModel) -> Void)?
    /// Words for VoiceOver: joins, leaves, and who is editing the focused topic.
    @ObservationIgnored public var announce: ((String) -> Void)?
    /// Someone else's edit was applied (the document marks itself edited).
    @ObservationIgnored public var onRemoteChange: (() -> Void)?
    /// Presence changed: overlays redraw.
    @ObservationIgnored public var onPresenceChange: (() -> Void)?
    /// The host ended the session (or the invite stopped working): why.
    @ObservationIgnored public var onEnded: ((String) -> Void)?
    /// An edit was turned away (view only, here or by the relay): why.
    @ObservationIgnored public var onRefused: ((String) -> Void)?
    /// Reopening found edits made to the file while it was closed (`reopened` says what).
    @ObservationIgnored public var onReopened: (() -> Void)?
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored var readySent = false
    /// The replica was lost: the window keeps the file's version (and anything typed into it)
    /// until the session's state arrives, then the two are merged. Nothing is kept on disk
    /// meanwhile, so quitting first loses nothing.
    struct Pending { var base: DocumentModel? }
    @ObservationIgnored var pending: Pending?
    /// This window left the session to keep the file's edits: nothing more is kept on disk.
    @ObservationIgnored var detached = false
    /// The window's encrypted document is locked (OPN-286): the store holds a placeholder, so
    /// the others' edits wait in the replica, and the window takes them when it's unlocked.
    @ObservationIgnored var locked = false
    /// How what's kept on disk is written: the store's (`DocumentStore.fileSeal`), kept here too so
    /// a last save after the window is gone is still sealed (D730).
    @ObservationIgnored var seal: FileSeal = .plain
    /// The same for the session's own files, which are plain when the document's file is
    /// (`FileSeal.forSession`).
    var sessionSeal: FileSeal { seal.forSession(at: fileURL) }
    /// It locked because its window reverted to a version whose password wasn't at hand (D730):
    /// unlocking makes that version everyone's, as a revert does.
    @ObservationIgnored var reverting = false
    /// The session was gone before a lock from this copy could be sent.
    @ObservationIgnored private var lockUnsent = false
    /// The session is over for this copy: nothing more is said in it.
    @ObservationIgnored private var over = false
    /// This copy was locked to on-device AI because it left the session without having caught up.
    @ObservationIgnored private var lockedUnheard = false
    /// How the person parted from the session while a lock from this copy hadn't reached the relay:
    /// it goes on until the lock has, then that's done (D878).
    public enum Parting: String, Codable, Sendable { case end, leave }
    @ObservationIgnored var parting: Parting?
    /// `end` waiting for the lock to be sent, or the connection to go.
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []
    /// The window is closing (the iPad's close finishes later): reopening may take over.
    @ObservationIgnored var closing = false
    /// Something to say when the window attaches (the file may be a copy of the session's).
    @ObservationIgnored public internal(set) var notice: String?
    /// What the session last knew was in the document's file, kept beside the replica: on
    /// reopening, what differs from it was edited elsewhere (OPN-63). See `setBase`.
    @ObservationIgnored public private(set) var fileBase: DocumentModel? {
        didSet { baseDirty = true }
    }
    /// `fileBase` changed since it was last written to the container.
    @ObservationIgnored var baseDirty = false
    /// What's kept on disk was last written without a password.
    @ObservationIgnored var savedPlain = false
    /// A save of the document's file under way: what it writes.
    @ObservationIgnored var nextBase: DocumentModel?
    /// The document's own file (for keeping a copy's edits beside it, and telling a copy of
    /// the file elsewhere from the file itself).
    @ObservationIgnored public internal(set) var fileURL: URL?
    /// What reopening found: edits made to the file while it was closed, merged in or kept
    /// beside the session's (nil when there were none).
    public private(set) var reopened: Reopened?
    /// The "(changed on disk)" canvases clashes with the file left for each canvas, oldest
    /// first, while the document is open (`foldingDiskCopies`).
    @ObservationIgnored var diskCopies: [CanvasID: [DiskCopy]] = [:]
    /// The copies the change being committed folds, each with the one that takes its place: the
    /// replica marks them, so an edit made offline brings one back (D782).
    @ObservationIgnored var folding: [CanvasID: CanvasID] = [:]
    /// Something to tell the person about the session (a toast).
    @ObservationIgnored public var onNotice: ((String) -> Void)?
    /// The clock that names when the file was read (tests set it).
    @ObservationIgnored var now: () -> Date = { Date() }
    /// The canvas this window last said it's on (`setPresence`).
    @ObservationIgnored var myCanvas: CanvasID?
    /// The join page's read-only view: the document as a viewer bundle, sealed with the
    /// session's key. The host sends it when the session goes live; after that, whoever
    /// edits refreshes it for their own edits (OPN-62), so it keeps up while the host is
    /// away and nobody sends one for an edit that isn't theirs. It goes `viewQuiet` after
    /// the last edit, and never later than `viewMaxWait` after the first one not yet in it;
    /// nothing goes while nothing changes.
    @ObservationIgnored public var makeView: (() -> JSONValue)?
    @ObservationIgnored public var viewQuiet = Duration.seconds(1)
    @ObservationIgnored public var viewMaxWait = Duration.seconds(3)
    @ObservationIgnored var viewTask: Task<Void, Never>?
    /// When the first edit not yet in the view was made (nil: the view has them all).
    @ObservationIgnored var viewDirtySince: ContinuousClock.Instant?
    /// When this participant last sent the view for their own edits.
    @ObservationIgnored var viewSentAt: ContinuousClock.Instant?
    /// The view waiting to go is only a second look after someone else's edits crossed it.
    @ObservationIgnored var viewRecheck = false

    init(
        center: CollabCenter, documentID: String, invite: Invite, endSecret: String?, isHost: Bool, replica: Replica,
        saved: RoomClient.Saved
    ) {
        self.center = center
        self.documentID = documentID
        self.invite = invite
        self.endSecret = endSecret
        self.isHost = isHost
        client = RoomClient(invite: invite, replica: replica, saved: saved, connector: center.roomConnector())
        client.onEvent = { [weak self] e in self?.handle(e) }
        client.onSave = { [weak self] in self?.scheduleSave() }
    }

    public var canEdit: Bool { client.canEdit }

    /// "Live · 3 people", "Reconnecting…", "Offline · changes wait".
    public var statusText: String {
        switch status {
        case .connecting: return Loc.t("Connecting…")
        case .live:
            let n = people.count + 1
            return Loc.f("Live · %@", Loc.n("%lld person", "%lld people", n))
        case .reconnecting:
            return client.saved.outbox.isEmpty ? Loc.t("Reconnecting…") : Loc.t("Offline · changes wait")
        case .ended: return Loc.t("Session ended")
        case .failed(let why): return why
        case .left: return Loc.t("Left the session")
        case .outdated: return Loc.t("Update needed")
        }
    }

    /// What a participant is told when this build and the server don't speak the same version
    /// of the session (D741).
    static func updateText(_ who: RoomClient.Outdated) -> String {
        switch who {
        case .app: Loc.t("This live session needs a newer version of OpenNexus. Update OpenNexus, then try again.")
        case .relay:
            Loc.t(
                "This live session’s server is too old for this version of OpenNexus. Update the server, then try again."
            )
        }
    }

    // MARK: The AI lock (D741)

    /// What the session says of the document's AI lock. A lock is taken as soon as it's here;
    /// that there's none is believed only while this copy has all the session has, in order and
    /// without a gap (`RoomClient.knowsAll`, D878): not while it's connecting or offline, when
    /// someone may have locked it since, nor after something from the room was missing or
    /// couldn't be read. This is the one place that says what a session's lock is.
    public var aiLock: SessionAILock {
        switch client.replica.aiLocalOnly {
        case true?: .locked(sent: !hasUnsentLock)
        case false? where client.knowsAll: .unlocked(canLock: client.canEdit)
        default: .unknown
        }
    }

    /// This device has been in the session: the relay welcomed it once. That's its own note
    /// (`RoomClient.Saved.welcomed`, D884), never read from the relay's numbers, which can go back.
    /// A record from before the note counts as been in.
    var wasIn: Bool { client.saved.welcomed != false }

    /// A lock from this copy that the relay doesn't have: sent and not acknowledged, waiting for a
    /// connection, or waiting for the session's state (a lost replica).
    var hasUnsentLock: Bool {
        // A room this device never got into has nothing of the document, and nobody to tell.
        guard client.canEdit, wasIn else { return false }
        return client.saved.unsentLock != nil || (pending != nil && store?.model.aiLocalOnly == true)
    }

    /// Whether ending or leaving has to wait for that lock. While connected, it's given the moment
    /// it needs.
    func waitsForLock(_ how: Parting) async -> Bool {
        guard hasUnsentLock else { return false }
        parting = how
        saveNow()
        if status == .live {
            // Not for ever, if the relay never answers.
            let limit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { self?.stopWaiting() }
            }
            await withCheckedContinuation { waiting.append($0) }
            limit.cancel()
            // Sent: `end` goes on. If the connection went, or the relay wouldn't take it, the session
            // waits.
            if !hasUnsentLock { parting = nil }
        }
        return parting != nil
    }

    private func stopWaiting() {
        let all = waiting
        waiting = []
        for w in all { w.resume() }
    }

    /// The lock has been sent: what the person asked for is done.
    private func part() {
        guard let how = parting, !hasUnsentLock, let center else { return }
        guard waiting.isEmpty else { return stopWaiting() }
        parting = nil
        switch how {
        case .leave:
            center.leave(self)
            onEnded?(ending(Loc.t("Left the live session · this copy stays as it is")))
        case .end:
            Task {
                await center.endNow(self)
                onEnded?(ending(Loc.t("Ended the live session · this document is yours alone again")))
            }
        }
    }

    /// What the person is told while it waits.
    public var partingText: String? {
        switch parting {
        case nil: nil
        case .end:
            Loc.t("Your on-device AI setting hasn’t reached the others yet. The session ends once it has.")
        case .leave:
            Loc.t("Your on-device AI setting hasn’t reached the others yet. You leave the session once it has.")
        }
    }

    /// Brings this copy's lock and the session's together: a lock on either side is taken by
    /// the other, and nothing is unlocked. A view-only copy's own lock stays its own. A room
    /// from before the session carried the lock says nothing: its host's copy says it. Returns
    /// whether the session just locked this copy.
    @discardableResult
    func syncLock() -> Bool {
        guard let store else { return false }
        var locked = false
        if client.replica.aiLocalOnly == true {
            locked = store.lockCopy(.session)
        } else if client.canEdit, pending == nil, !over, !store.ai.sealed {
            if store.model.aiLocalOnly {
                client.setAILocalOnly(true)
            } else if isHost {
                client.setAILocalOnly(false)
            }
        }
        store.ai.session(aiLock)
        return locked
    }

    public func copyIsLocked() { syncLock() }

    /// This copy goes on without the session. A lock the session had stays on it. If the
    /// session ended, or this copy left it, before it had caught up, someone may have locked
    /// the document without it hearing: it's locked too, and the person can unlock it (said in
    /// `ending`). Not when it was never in the session.
    /// Returns what to remember of it until the document's file says it.
    @discardableResult
    func keepLock() -> SessionLockMemory {
        syncLock()
        if !over { lockUnsent = hasUnsentLock }
        over = true
        if case .locked = aiLock { return lockedUnheard ? .owedUnknown : .owed }
        guard aiLock == .unknown, wasIn else { return .ended }
        if store?.lockCopy(.sessionUnknown) == true { lockedUnheard = true }
        return .owedUnknown
    }

    /// `why` the session is over here, and what became of the AI lock, if there's something to say.
    func ending(_ why: String) -> String {
        if lockUnsent { return why + " · " + Loc.t("Your on-device AI setting didn’t reach the others") }
        guard lockedUnheard else { return why }
        return why + " · "
            + Loc.t(
                "It wasn’t up to date with the session, so its AI requests now use only on-device models. You can turn this off."
            )
    }

    // MARK: Binding

    /// Starts editing `store` in the session: new ids carry this replica's suffix, and undo
    /// history from before the session is cleared (the app clears its own).
    func bind(_ store: DocumentStore) {
        self.store = store
        store.collab = self
        seal = store.fileSeal
        store.updateDocument { $0.idSuffix = client.replica.idSuffix }
        client.clearHistory()
        syncLock()
        store.noDoubt()
    }

    /// Binds a document opened from its file. The replica is the session's truth: it's saved
    /// a second after every change, the file less often, so where the file is only behind,
    /// the replica's state replaces the file's (outside undo, D372). Where the file was
    /// edited elsewhere while closed (it differs from `base`, what the session last knew was
    /// in it), those edits are merged in and sent as this participant's edit (OPN-63).
    func adopt(_ store: DocumentStore, base: DocumentModel?) {
        bind(store)
        reconcile(base: base)
    }

    /// What reopening did with edits made to the file elsewhere while it was closed.
    public struct Reopened: Equatable, Sendable {
        public var kind: Reopening.Kind
        /// The things both changed (the session's side kept, the file's beside it): their labels.
        public var clashes: [String]
        public var themeClash: Bool
        /// Where the file's version was written as a document of its own (view only, or a
        /// theme changed on both sides).
        public var keptAt: URL?
        /// No copy could be written, so this window kept the file's version and left the
        /// session (until the document opens again).
        public var leftSession = false
        /// The file changed on disk while the document was open (not while it was closed).
        public var whileOpen = false
    }

    // MARK: The file and the session (OPN-63)
    //
    // The invariant, kept here and nowhere else: `fileBase`, what the session takes the
    // document's file to hold, moves (`setBase`) only when
    //   (a) the session's state was written to the document's own file (`fileSaved`), or
    //   (b) the file's edits were merged into the session, or written to a copy on disk
    //       that the person was told about (`reconcile`, `fileChanged`, `fileReverted`).
    // A window that couldn't keep such a copy leaves the session with the base and the
    // replica on disk untouched (`CollabCenter.detach`), and a lost replica keeps nothing
    // on disk until the session's state has arrived and been reconciled (`pending`). So
    // the next opening always finds edits that weren't merged or kept, and offers them again.

    func setBase(_ model: DocumentModel) {
        fileBase = model
        nextBase = nil
    }

    /// The store holds the file's version (as opened, plus anything typed while waiting for
    /// the session's state): merges it with the replica's state. Never silently: the result
    /// is in `reopened`, and the canvas says so.
    func reconcile(base: DocumentModel?) {
        guard let store else { return }
        let file = store.model
        let replica = client.replica.doc
        if replica.canvases.isEmpty {
            // Nothing of the session reached the relay: the file is the document.
            guard client.canEdit else {
                pending = Pending(base: base)
                return
            }
            var empty = file
            empty.canvases = [:]
            empty.canvasOrder = []
            empty.theme = .object([:])
            var p = empty.canvasSetPatch(to: file, focus: file.canvasOrder.first ?? "c1", actionName: "")
            p.themeBefore = .object([:])
            p.themeAfter = file.theme
            client.record(p, assets: file.assets)
            client.clearHistory()
            setBase(file)
            reopened = nil
            return
        }
        let r = Reopening(file: file, base: base, replica: replica, copySuffix: Loc.t("edited while closed"))
        guard r.kind != .unchanged else {
            pullReplica()
            setBase(file)
            reopened = nil
            return
        }
        var done = Reopened(kind: r.kind, clashes: r.clashes.map(\.label), themeClash: r.themeClash)
        // A view-only window can't send the file's edits (D377), and a theme changed on both
        // sides has no place in the session: the file's version is kept as a document of its
        // own first, or the window keeps it and leaves.
        if !client.canEdit || r.themeClash {
            // With the chats the file had: those kept on this device aren't part of it (D896).
            var asRead = file
            asRead.chats = store.chatsOnDisk ?? store.shownChats.map(\.inFile) ?? store.chatsForFile
            guard let url = keepCopyBeside(asRead) else {
                done.leftSession = true
                reopened = done
                center?.detach(self)
                onReopened?()
                return
            }
            done.keptAt = url
            center?.onKeptCopy?(url)
        }
        pullReplica()
        if client.canEdit {
            let focus =
                r.model.canvasOrder.first { store.model.canvases[$0] != nil } ?? r.model.canvasOrder.first ?? "c1"
            store.commitDocument(Loc.t("Edits Made While Closed"), focus: focus) { d in
                d.canvases = r.model.canvases
                d.canvasOrder = r.model.canvasOrder
                d.theme = r.model.theme
                for (k, v) in r.model.assets where d.assets[k] == nil { d.assets[k] = v }
            }
            // Undo starts with the session (D376): the merge isn't a step to take back.
            client.clearHistory()
        }
        setBase(file)
        reopened = done
        onReopened?()
    }

    /// The session's state is here (a lost replica): the file's version is merged with it.
    /// Not while the window's document is locked: its store holds the placeholder, not the
    /// file's version; unlocking merges it then (OPN-347).
    func reconcilePending() {
        guard let p = pending, client.status == .live, !locked else { return }
        pending = nil
        reconcile(base: p.base)
        syncLock()
        if pending == nil, !detached { saveNow() }
    }

    /// The document's file is at `url` now. Saved as the other kind of file (a package, which its
    /// password encrypts, or a single file, which it doesn't), what's kept on disk follows it.
    func moved(to url: URL) {
        let old = sessionSeal.sealingKey
        fileURL = url
        if (old == nil) != (sessionSeal.sealingKey == nil) { center?.reseal(self, from: old) }
    }

    /// The window's document is at `url` (a session started or joined here).
    public func documentIsAt(_ url: URL?) {
        if let url { moved(to: url) }
    }

    /// A save of the document's own file is starting, with `model`: kept until it's done.
    public func fileWillSave(_ model: DocumentModel) {
        guard store != nil, pending == nil, !detached, let center else { return }
        nextBase = model
        center.saveNext(self, model)
    }

    /// That save went through (`url`: where the file is now).
    /// `written`: what that save wrote, when the caller knows (a later save may have started
    /// since, so `nextBase` may be its version, not this one's).
    public func fileSaved(to url: URL?, written: DocumentModel? = nil) {
        guard pending == nil, !detached, let model = written ?? nextBase else { return }
        if let url { moved(to: url) }
        // A later save still under way keeps its pending version.
        var later: DocumentModel?
        if let n = nextBase, let written, !Reopening.sameShared(n, written) { later = n }
        setBase(model)
        nextBase = later
        saveNow()
    }

    /// The file changed on disk while the document is open (an agent, the CLI, sync).
    /// Returns what kept this copy's version because both changed it, or nil when the
    /// session dealt with it and said so itself (a view-only copy).
    public func fileChanged(_ disk: DocumentModel, base: DocumentModel, focus: CanvasID) -> [String]? {
        guard let store else { return nil }
        defer { folding = [:] }
        // A lock set in the file elsewhere is this copy's, and so the session's (D684, D741).
        store.takeLock(from: disk, base: base)
        // A view-only window can't send it: the file's version is kept apart (`keepAside`).
        if !client.canEdit, pending == nil {
            keepAside(disk)
            return nil
        }
        // Merged with the window three ways, both sides of a clash kept (as on reopening): the
        // window's in place, the file's as a copy canvas; a theme both changed keeps the
        // window's, with the file's whole version written beside it first.
        var r = Reopening(file: disk, base: base, replica: store.model, copySuffix: Loc.t("changed on disk"))
        r.model = foldingDiskCopies(r, disk: disk, base: base)
        guard r.kind != .unchanged else {
            if pending == nil {
                setBase(disk)
                saveNow()
            }
            return []
        }
        var done = Reopened(kind: r.kind, clashes: r.clashes.map(\.label), themeClash: r.themeClash)
        done.whileOpen = true
        if r.themeClash {
            guard let url = keepCopyBeside(disk) else {
                takeAndLeave(disk, done)
                return nil
            }
            done.keptAt = url
            center?.onKeptCopy?(url)
        }
        if pending != nil {
            // Waiting for the session's state: the window takes it now (nothing is sent yet),
            // and it joins the session with the rest of the file's version (`reconcilePending`).
            let p = store.model.canvasSetPatch(to: r.model, focus: focus, actionName: "")
            let missing = r.model.assets.filter { store.model.assets[$0.key] == nil }
            if !missing.isEmpty { store.updateDocument { $0.assets.merge(missing) { a, _ in a } } }
            if !p.isEmpty { store.applyRemote(p) }
        } else {
            store.commitDocument(Loc.t("Change on Disk"), focus: focus) { d in
                d.canvases = r.model.canvases
                d.canvasOrder = r.model.canvasOrder
                d.theme = r.model.theme
                for (k, v) in r.model.assets where d.assets[k] == nil { d.assets[k] = v }
            }
            setBase(disk)
            saveNow()
        }
        guard !r.clashes.isEmpty || r.themeClash else { return [] }
        reopened = done
        onReopened?()
        return nil
    }

    /// No copy of the file's version could be written: the window takes it and leaves the
    /// session, keeping nothing on disk, and says so.
    func takeAndLeave(_ disk: DocumentModel, _ done: Reopened) {
        guard let store else { return }
        var done = done
        let focus = store.model.canvasOrder.first ?? "c1"
        let back = store.model.canvasSetPatch(to: disk, focus: focus, actionName: "")
        if !back.isEmpty { store.applyRemote(back) }
        done.leftSession = true
        center?.detach(self)
        reopened = done
        onReopened?()
    }

    /// Revert To Saved or a version restored: an editor's goes to everyone; a view-only
    /// copy stays the session's, and the file's version is kept if it has anything new.
    public func fileReverted(_ doc: DocumentModel) {
        guard let store else { return }
        if pending != nil { return store.revert(to: doc) }
        if client.canEdit {
            store.revert(to: doc)
            setBase(doc)
            saveNow()
            return
        }
        keepAside(doc)
    }

    /// A view-only window and a file that holds something the session doesn't: the file's
    /// version is kept as a document of its own, or, if it can't be, the window takes it and
    /// leaves the session.
    func keepAside(_ disk: DocumentModel) {
        guard store != nil else { return }
        let r = Reopening(
            file: disk, base: fileBase, replica: client.replica.doc, copySuffix: Loc.t("edited while closed"))
        guard r.kind != .unchanged else {
            setBase(disk)
            saveNow()
            return
        }
        var done = Reopened(kind: r.kind, clashes: r.clashes.map(\.label), themeClash: r.themeClash)
        if let url = keepCopyBeside(disk) {
            done.keptAt = url
            setBase(disk)
            saveNow()
            center?.onKeptCopy?(url)
            reopened = done
            onReopened?()
        } else {
            takeAndLeave(disk, done)
        }
    }

    /// Words for what reopening did, for a toast (nil when nothing was edited elsewhere).
    public var reopenedText: String? {
        guard let r = reopened, r.kind != .unchanged else { return nil }
        if r.leftSession {
            return Loc.t("Edits made to the file couldn’t be copied · this window left the session to keep them")
        }
        let place = r.keptAt.map { placeName($0) }
        if !canEdit, let place {
            return Loc.f("This session is view only: edits made to the file are in %@", place)
        }
        var parts: [String] = []
        if r.whileOpen, !r.clashes.isEmpty {
            let what = r.clashes.prefix(3).joined(separator: ", ") + (r.clashes.count > 3 ? "…" : "")
            parts.append(
                Loc.f("The file changed on disk and clashed with this copy · kept both versions of %@", what))
        } else if r.kind == .merged {
            parts.append(Loc.t("Merged edits made while this was closed"))
        }
        if !r.whileOpen, !r.clashes.isEmpty {
            let what = r.clashes.prefix(3).joined(separator: ", ") + (r.clashes.count > 3 ? "…" : "")
            parts.append(Loc.f("Edits made while this was closed clashed · kept both versions of %@", what))
        }
        if r.themeClash, let place {
            parts.append(Loc.f("The theme changed here and in the session · the file’s version is in %@", place))
        }
        return parts.joined(separator: " · ")
    }

    /// "“Plan (edited while closed)”", and where it is when that isn't beside the file.
    func placeName(_ url: URL) -> String {
        let name = "“\(url.deletingPathExtension().lastPathComponent)”"
        let beside =
            url.deletingLastPathComponent().standardizedFileURL
            == fileURL?.deletingLastPathComponent().standardizedFileURL
        guard !beside, let folder = center?.copiesFolderName else { return name }
        return Loc.f("%@ in %@", name, folder)
    }

    /// Writes `doc` as "<file> (edited while closed).nexus" beside the document's file, or
    /// else into the center's copies folder, encrypted with the document's key while it has a
    /// password (D730). Returns where, or nil when neither worked.
    func keepCopyBeside(_ doc: DocumentModel) -> URL? {
        var aside = doc
        aside.manifestExtra["documentID"] = nil
        aside.idSuffix = ""
        // The session's lock holds for a copy of its document too, and so does not knowing (D690,
        // D741, D878).
        if !aside.aiLocalOnly {
            let mine = store?.model.aiLocalOnly == true
            if case .unlocked = aiLock, !mine {
            } else {
                aside.aiLocalOnly = true
                aside.aiLockReason =
                    mine
                    ? store?.model.aiLockReason
                    : (aiLock == .unknown ? AILockReason.sessionUnknown : .session).rawValue
            }
        }
        guard let files = seal.package(aside) else { return nil }
        let stem = fileURL?.deletingPathExtension().lastPathComponent ?? Loc.t("Live Session")
        for folder in [fileURL?.deletingLastPathComponent(), center?.copiesFolder].compactMap({ $0 }) {
            if let url = Self.writeCopy(files, in: folder, stem: stem) { return url }
        }
        return nil
    }

    static func writeCopy(_ files: [String: Data], in folder: URL, stem: String) -> URL? {
        let fm = FileManager.default
        let suffix = Loc.t("edited while closed")
        var out = folder.appending(path: "\(stem) (\(suffix)).nexus")
        var i = 2
        while fm.fileExists(atPath: out.path(percentEncoded: false)) {
            out = folder.appending(path: "\(stem) (\(suffix)) \(i).nexus")
            i += 1
        }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try NexusPackage.directoryWrapper(from: files).write(to: out, options: [.atomic], originalContentsURL: nil)
            return out
        } catch {
            return nil
        }
    }

    /// Makes the store's canvases, tab order, theme and assets the replica's.
    func pullReplica() {
        guard let store else { return }
        let doc = client.replica.doc
        let patch = store.model.canvasSetPatch(to: doc, focus: store.model.canvasOrder.first ?? "c1", actionName: "")
        let missing = doc.assets.filter { store.model.assets[$0.key] == nil }
        if !missing.isEmpty { store.updateDocument { $0.assets.merge(missing) { a, _ in a } } }
        if !patch.isEmpty {
            store.applyRemote(patch)
            onRemoteChange?()
        }
    }

    /// The window's encrypted document is locking: its store is about to hold a placeholder
    /// (OPN-286). What the session has is written while the key is still here (D730).
    func lock() {
        saveNow()
        locked = true
    }

    /// It was unlocked, and its store holds what it had when it locked: new ids take this
    /// replica's suffix again, and the window takes the session's state, which has everything
    /// this window sent and what the others did meanwhile (as on opening, D372). A window
    /// waiting for the session's state keeps the file's version, merged once it's live.
    func unlock() {
        guard locked else { return }
        locked = false
        guard let store else { return }
        store.updateDocument { $0.idSuffix = client.replica.idSuffix }
        if pending == nil { pullReplica() } else { reconcilePending() }
        syncLock()
        // A view owed while locked goes now, built from the document (OPN-347).
        if viewDirtySince != nil { sendViewNow() }
    }

    func unbind() {
        viewTask?.cancel()
        viewTask = nil
        guard let store else { return }
        if store.collab === self { store.collab = nil }
        store.updateDocument { $0.idSuffix = "" }
        self.store = nil
        saveTask?.cancel()
    }

    /// A local commit: its ops go out, and the view follows.
    public func committed(_ patch: Patch, store: DocumentStore) {
        // Waiting for the session's state: the edit is in the window, and joins the session
        // with the file's version when that's merged (`reconcilePending`).
        guard pending == nil else { return }
        client.record(patch, assets: store.model.assets, folded: folding)
        scheduleView()
    }

    public var allowsEdits: Bool { client.canEdit }

    public func refused(_ patch: Patch) {
        onRefused?(Loc.t("This session is view only: your changes aren’t kept"))
    }

    // MARK: Undo

    /// Undoes this participant's last edit, selectively; false when there's nothing to undo.
    @discardableResult
    public func undo() -> Bool { apply(client.undo(), kind: .undone) }

    @discardableResult
    public func redo() -> Bool { apply(client.redo(), kind: .redone) }

    public func forgetSteps() { client.clearHistory() }

    func apply(_ step: Replica.Step?, kind: DocumentStore.ChangeKind) -> Bool {
        guard let step, let store else { return false }
        if !step.changes.assets.isEmpty { store.updateDocument { $0.assets.merge(step.changes.assets) { a, _ in a } } }
        store.change {
            for p in step.changes.patches { store.applyFromUndo(p, kind: kind, endsStep: false) }
            store.undoStepDone(kind)
        }
        scheduleView()
        return true
    }

    // MARK: Events

    func handle(_ e: RoomClient.Event) {
        switch e {
        case .status(let s):
            status = s
            role = client.role
            syncLock()
            if s == .live {
                reconcilePending()
                // Parted before a restart, and the lock had been sent.
                part()
            } else {
                stopWaiting()
                if s == .reconnecting, let partingText { onNotice?(partingText) }
            }
            // The host's first view, and edits made while offline that the view doesn't have.
            if s == .live, isHost || viewDirtySince != nil { sendViewNow() }
            readyIfPossible()
            switch s {
            case .ended:
                parting = nil
                keepLock()
                onEnded?(ending(Loc.t("The host ended the live session. This copy is yours to keep.")))
                center?.forget(self)
            case .failed(let why):
                parting = nil
                keepLock()
                onEnded?(ending(why))
                center?.forget(self)
            case .outdated(let who):
                // A copy that's open stays in the session, with all that's kept for it, until
                // one side is updated; someone joining has nothing to keep.
                guard store == nil else {
                    onNotice?(Self.updateText(who))
                    break
                }
                onEnded?(Self.updateText(who))
                center?.forget(self)
            default: break
            }
        case .changes(let c):
            guard let store else { return readyIfPossible() }
            // The lock before the content that came with it.
            if syncLock() {
                onNotice?(Loc.t("This document now uses only on-device AI, for everyone in the live session"))
            }
            if c.patches.isEmpty, c.assets.isEmpty, c.back.isEmpty { return }
            // Waiting to merge with the file's version: the replica has them, and the window
            // gets them with the merge.
            guard pending == nil else { return reconcilePending() }
            // Locked: not into the placeholder. The window takes the replica's state on unlocking.
            guard !locked else { return }
            if !c.assets.isEmpty { store.updateDocument { $0.assets.merge(c.assets) { a, _ in a } } }
            store.change { for p in c.patches { store.applyRemote(p) } }
            onRemoteChange?()
            if let title = c.back.compactMap({ store.model.canvases[$0]?.title }).first {
                onNotice?(Loc.f("“%@” is back: it had edits that weren’t in the newer copy", title))
            }
            // Their author refreshes the view; but a view this participant sent a moment ago
            // may have crossed these edits on the way and landed last, so it goes again.
            if let sent = viewSentAt, ContinuousClock.now - sent < viewQuiet { scheduleView(recheck: true) }
        case .joined:
            refreshPeople()
        case .left(_, let p):
            if let p { announce?(Loc.f("%@ left", p.name)) }
            refreshPeople()
        case .presence(let m, let p):
            let known = people.first { $0.id == m }?.presence != nil
            refreshPeople()
            if !known { announce?(Loc.f("%@ joined", p.name)) }
            onPresenceChange?()
        case .knowing:
            syncLock()
        case .welcomed:
            // At once, not with the next save: a crash mustn't lose it.
            if pending == nil { saveNow() } else { center?.noteWelcomed(self) }
        case .lockSent:
            syncLock()
            part()
        case .refused(let why):
            refusal = why
            stopWaiting()
            onRefused?(why)
        }
    }

    /// Joining: once live with a document to show (the host's first batch may come later).
    func readyIfPossible() {
        guard !readySent, store == nil, status == .live, !client.replica.doc.canvases.isEmpty else { return }
        readySent = true
        var doc = client.replica.doc
        doc.manifestExtra["documentID"] = .string(documentID)
        doc.idSuffix = ""
        // Locked from the first moment it's open (D741).
        if client.replica.aiLocalOnly == true {
            doc.aiLocalOnly = true
            doc.aiLockReason = AILockReason.session.rawValue
        }
        onReady?(doc)
    }

    func refreshPeople() {
        var out: [Person] = client.people.map {
            Person(id: $0.key, name: $0.value.name, colour: $0.value.colour, presence: $0.value)
        }
        for m in client.unnamed where client.people[m] == nil {
            out.append(Person(id: m, name: Loc.t("Joining…"), colour: "#8a8a8e", presence: nil))
        }
        people = out.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        onPresenceChange?()
    }

    /// Where this participant is (the canvas sends it whenever it changes; at most ten a second leave).
    public func setPresence(canvas: CanvasID, selection: [NodeID], editing: NodeID?, viewport: CGRect?) {
        myCanvas = canvas
        let me = Presence(
            replica: client.replica.id, name: center?.myName ?? "", canvas: canvas.rawValue,
            selection: selection.map(\.rawValue), editing: editing?.rawValue,
            viewport: viewport.map { [$0.minX, $0.minY, $0.width, $0.height] })
        client.setPresence(me)
    }

    /// The other people editing this topic now.
    public func editors(of node: NodeID, on canvas: CanvasID) -> [Person] {
        people.filter { $0.presence?.canvas == canvas.rawValue && $0.presence?.editing == node.rawValue }
    }

    // MARK: Saving

    func scheduleSave() {
        guard saveTask == nil, let center else { return }
        let delay = center.saveDelay
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.saveTask = nil
            self.saveNow()
        }
    }

    public func saveNow() {
        guard pending == nil, !detached, store != nil || client.saved.lastSeq > 0 || client.saved.welcomed == true
        else { return }
        center?.save(self)
    }

    /// The join page's view, sealed with the session's key (the relay can't read it). Only
    /// someone who may edit can send one, and only while live; otherwise it waits.
    public func sendViewNow() {
        viewTask?.cancel()
        viewTask = nil
        // Locked: the window holds the placeholder. The view is owed, and goes on unlocking.
        if locked {
            if viewDirtySince == nil { viewDirtySince = .now }
            return
        }
        guard client.status == .live, client.role == .edit, let bundle = makeView?(),
            let data = try? Sealed.seal(bundle: bundle, header: Sealed.Header(), key: invite.symmetricKey)
        else { return }
        client.sendView(data)
        viewDirtySince = nil
        // A second look doesn't arm another, so it goes once.
        viewSentAt = viewRecheck ? nil : .now
        viewRecheck = false
    }

    /// This participant changed the document: the view follows once they pause, and at
    /// the latest `viewMaxWait` after the first change it lacks. `recheck`: someone else's
    /// edits arrived just after this participant's view went.
    func scheduleView(recheck: Bool = false) {
        guard makeView != nil, client.canEdit else { return }
        if !recheck {
            viewRecheck = false
        } else if viewDirtySince == nil {
            viewRecheck = true
        }
        let now = ContinuousClock.now
        let first = viewDirtySince ?? now
        viewDirtySince = first
        viewTask?.cancel()
        let wait = Self.viewWait(first: first, now: now, quiet: viewQuiet, maxWait: viewMaxWait)
        viewTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, !Task.isCancelled else { return }
            self.viewTask = nil
            self.sendViewNow()
        }
    }

    /// How long after an edit at `now` the view goes: `quiet`, but no later than `maxWait`
    /// after `first`, the first edit the view doesn't have yet.
    nonisolated static func viewWait(
        first: ContinuousClock.Instant, now: ContinuousClock.Instant, quiet: Duration, maxWait: Duration
    ) -> Duration {
        max(.zero, min(quiet, first + maxWait - now))
    }
}
