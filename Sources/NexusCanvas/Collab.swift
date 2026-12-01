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
    public static let shared = CollabCenter(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "OpenNexus/Collab"))

    @ObservationIgnored let directory: URL?
    @ObservationIgnored public var share: ShareCenter
    @ObservationIgnored public var prefs: Preferences
    /// How sockets reach a relay (tests use one in memory).
    @ObservationIgnored public var connector: (any RoomConnector)?
    /// How long a session waits between saves of its replica.
    @ObservationIgnored public var saveDelay = Duration.seconds(1)
    /// Where a view-only copy's edits made while it was closed are kept when the folder
    /// beside its file can't be written (with joined sessions' copies).
    @ObservationIgnored public var copiesFolder: URL?
    /// Such a copy was written (the app opens it).
    @ObservationIgnored public var onKeptCopy: ((URL) -> Void)?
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
        case failed(String)

        public var description: String {
            switch self {
            case .networkOff:
                Loc.t(
                    "Live sessions use the network, which is off. Turn on “Use the network” and “Live co-editing” in Settings › Privacy & Data."
                )
            case .noServer: Loc.t("Live sessions need an OpenNexus Server. Add one in Settings › Sharing.")
            case .noCredential(let name): Loc.f("%@ has no upload token saved. Edit it in Settings › Sharing.", name)
            case .badInvite: Loc.t("That isn’t an OpenNexus invite link.")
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
        let (replica, seed) = Replica.seed(store.model, id: ReplicaID.make())
        let session = CollabSession(
            center: self, documentID: documentID, invite: invite, endSecret: s.end, isHost: true, replica: replica,
            saved: .init())
        share.secrets.setSecret(
            (try? JSONEncoder().encode(CollabSecrets(fragment: invite.fragment, end: s.end))) ?? Data(),
            Self.account(documentID))
        sessions[documentID] = session
        session.bind(store)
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
        let session = CollabSession(
            center: self, documentID: documentID, invite: invite, endSecret: nil, isHost: false,
            replica: Replica(id: ReplicaID.make()), saved: .init())
        share.secrets.setSecret(
            (try? JSONEncoder().encode(CollabSecrets(fragment: invite.fragment, end: nil))) ?? Data(),
            Self.account(documentID))
        sessions[documentID] = session
        session.client.start()
        return session
    }

    /// A document opened that was in a session: reconnect, sending what changed offline.
    /// `fileURL`: where the document is, so edits made to it while closed that can't join
    /// the session (view only) are kept beside it.
    @discardableResult
    public func resume(store: DocumentStore, documentID: String, fileURL: URL? = nil) -> CollabSession? {
        if let s = sessions[documentID] {
            s.fileURL = fileURL
            // A joined session's copy opening: it catches up with what came since it was written
            // (from the session's state a moment ago, so nothing in it was edited elsewhere).
            if s.store == nil { s.adopt(store, base: store.model) }
            return s
        }
        guard networkOn, let record = record(documentID),
            let data = share.secrets.secret(Self.account(documentID)),
            let secrets = try? JSONDecoder().decode(CollabSecrets.self, from: data),
            let invite = Invite(fragment: secrets.fragment)
        else { return nil }
        var saved = record.saved
        let replica: Replica
        let lost: Bool
        if let d = try? Data(contentsOf: file(documentID, "replica")), let r = try? Replica(decoding: d) {
            replica = r
            lost = false
        } else {
            // The replica is lost: start empty and take the session's state again when it arrives.
            replica = Replica(id: record.replica)
            saved.lastSeq = 0
            saved.outbox = []
            lost = true
        }
        let session = CollabSession(
            center: self, documentID: documentID, invite: invite, endSecret: secrets.end, isHost: record.host,
            replica: replica, saved: saved)
        session.fileURL = fileURL
        sessions[documentID] = session
        // What the session last knew was in the file: edits made to it while it was closed
        // are what differs from this (OPN-63).
        let base = (try? Data(contentsOf: file(documentID, "base"))).flatMap(Reopening.decodeBase)
        if lost {
            session.bind(store)
            session.pending = (store.model, base)
            session.pullOnLive = true
        } else {
            session.adopt(store, base: base)
        }
        // Reopening may have had to leave the session to keep the file's edits (`reconcile`).
        if sessions[documentID] === session { session.client.start() }
        return session
    }

    /// Ends the session for everyone (host) and deletes what the server kept.
    public func end(_ session: CollabSession) async {
        if let secret = session.endSecret, let server = servers.first(where: { $0.server == session.invite.server }) {
            var job = NetJob(
                action: .endRoom, purpose: Loc.t("End live session"), destination: server, secret: "",
                allowedHosts: server.hosts, object: session.invite.room)
            job.writeSecret = secret
            let reply = await share.transport.perform(job, body: Data())
            share.log.append(reply.log)
        } else if let secret = session.endSecret {
            // The server was removed from Settings: reach it from the invite.
            var d = ShareDestination(id: "session", kind: .server, name: "")
            d.server = session.invite.server
            var job = NetJob(
                action: .endRoom, purpose: Loc.t("End live session"), destination: d, secret: "", allowedHosts: d.hosts,
                object: session.invite.room)
            job.writeSecret = secret
            share.log.append(await share.transport.perform(job, body: Data()).log)
        }
        session.client.leave()
        forget(session)
    }

    /// The document closed: the session waits on disk until it opens again.
    public func suspend(_ documentID: String) {
        guard let s = sessions[documentID] else { return }
        s.saveTask?.cancel()
        s.saveTask = nil
        save(s)
        s.client.leave()
        s.unbind()
        sessions[documentID] = nil
    }

    /// Leaves the session; the document stays as it is, on its own.
    public func leave(_ session: CollabSession) {
        session.client.leave()
        forget(session)
    }

    func forget(_ session: CollabSession) {
        session.unbind()
        sessions[session.documentID] = nil
        share.secrets.deleteSecret(Self.account(session.documentID))
        for ext in ["json", "replica", "base"] {
            try? FileManager.default.removeItem(at: file(session.documentID, ext))
        }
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

    func save(_ s: CollabSession) {
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let r = CollabRecord(
            documentID: s.documentID, server: s.invite.server, room: s.invite.room, host: s.isHost,
            replica: s.client.replica.id, saved: s.client.saved, started: s.started)
        if let d = try? ShareStore.encoder.encode(r) { try? d.write(to: file(s.documentID, "json"), options: .atomic) }
        if let d = try? s.client.replica.encoded() { try? d.write(to: file(s.documentID, "replica"), options: .atomic) }
        // Only when it changed: on a read, a save of the file or a reopening.
        if s.baseDirty, let base = s.fileBase,
            (try? Reopening.encodeBase(base).write(to: file(s.documentID, "base"), options: .atomic)) != nil
        {
            s.baseDirty = false
        }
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
    /// The replica was lost: the store takes the session's state once it arrives.
    @ObservationIgnored var pullOnLive = false
    /// With a lost replica: the file as it opened and what the session knew was in it, to
    /// merge with the session's state once it arrives.
    @ObservationIgnored var pending: (file: DocumentModel, base: DocumentModel?)?
    /// What the session last knew was in the document's file (read or written there), kept
    /// beside the replica: on reopening, what differs from it was edited elsewhere (OPN-63).
    @ObservationIgnored public private(set) var fileBase: DocumentModel? {
        didSet { baseDirty = true }
    }
    /// `fileBase` changed since it was last written to the container.
    @ObservationIgnored var baseDirty = false
    /// Where the document's file is (for keeping a view-only copy's edits beside it).
    @ObservationIgnored public internal(set) var fileURL: URL?
    /// What reopening found: edits made to the file while it was closed, merged in or kept
    /// beside the session's (nil when there were none).
    public private(set) var reopened: Reopened?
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
        }
    }

    // MARK: Binding

    /// Starts editing `store` in the session: new ids carry this replica's suffix, and undo
    /// history from before the session is cleared (the app clears its own).
    func bind(_ store: DocumentStore) {
        self.store = store
        store.collab = self
        store.updateDocument { $0.idSuffix = client.replica.idSuffix }
        client.clearHistory()
    }

    /// Binds a document opened from its file. The replica is the session's truth: it's saved
    /// a second after every change, the file less often, so where the file is only behind,
    /// the replica's state replaces the file's (outside undo, D372). Where the file was
    /// edited elsewhere while closed (it differs from `base`, what the session last knew was
    /// in it), those edits are merged in and sent as this participant's edit (OPN-63).
    func adopt(_ store: DocumentStore, base: DocumentModel?) {
        let file = store.model
        bind(store)
        pullReplica()
        reconcile(file: file, base: base)
    }

    /// What reopening did with edits made to the file elsewhere while it was closed.
    public struct Reopened: Equatable, Sendable {
        public var kind: Reopening.Kind
        /// The things both changed (the session's side kept, the file's beside it): their labels.
        public var clashes: [String]
        public var themeClash: Bool
        /// View only: the file's edits can't join the session, so the file as it was is
        /// handed back to be kept as a document of its own (`keepCopy`).
        public var keptAside: DocumentModel?
        /// Where `keepCopy` wrote it.
        public var keptAt: URL?
        /// No copy could be written, so this window kept the file's version and left the
        /// session (until the document opens again).
        public var leftSession = false
    }

    /// Merges the file's edits made while closed into the session (the store holds the
    /// replica's state). Never silently: the result is in `reopened`, and the canvas says so.
    /// Called when a document opens from its file (`adopt`), or, when its replica was lost,
    /// once the session's state arrives.
    func reconcile(file: DocumentModel, base: DocumentModel?) {
        guard let store else { return }
        let r = Reopening(
            file: file, base: base, replica: client.replica.doc, copySuffix: Loc.t("edited while closed"))
        guard r.kind != .unchanged else {
            fileBase = file
            reopened = nil
            return
        }
        let clashes = r.clashes.map(\.label)
        guard client.canEdit else {
            // A view-only copy has to stay the session's: the file's version is written as a
            // document of its own before anything can save over the file.
            var aside = file
            aside.manifestExtra["documentID"] = nil
            aside.idSuffix = ""
            reopened = Reopened(kind: r.kind, clashes: clashes, themeClash: r.themeClash, keptAside: aside)
            if let url = keepCopyBeside() {
                fileBase = file
                center?.onKeptCopy?(url)
            } else {
                // Nowhere to write it: the window keeps the file's version and leaves the
                // session (kept on disk, with the old base, so the next opening tries again).
                let back = store.model.canvasSetPatch(
                    to: file, focus: store.model.canvasOrder.first ?? "c1", actionName: "")
                if !back.isEmpty { store.applyRemote(back) }
                reopened?.leftSession = true
                center?.suspend(documentID)
            }
            onReopened?()
            return
        }
        let focus = r.model.canvasOrder.first { store.model.canvases[$0] != nil } ?? r.model.canvasOrder.first ?? "c1"
        store.commitDocument(Loc.t("Edits Made While Closed"), focus: focus) { d in
            d.canvases = r.model.canvases
            d.canvasOrder = r.model.canvasOrder
            d.theme = r.model.theme
            for (k, v) in r.model.assets where d.assets[k] == nil { d.assets[k] = v }
        }
        fileBase = file
        // Undo starts with the session (D376): the merge isn't a step to take back.
        client.clearHistory()
        reopened = Reopened(kind: r.kind, clashes: clashes, themeClash: r.themeClash, keptAside: nil)
        onReopened?()
    }

    /// Writes the kept-aside version beside the document's file, or else with joined
    /// sessions' copies. Returns where, or nil when neither could be written.
    func keepCopyBeside() -> URL? {
        let stem = fileURL?.deletingPathExtension().lastPathComponent ?? Loc.t("Live Session")
        if let folder = fileURL?.deletingLastPathComponent(), let url = keepCopy(in: folder, stem: stem) { return url }
        if let folder = center?.copiesFolder, let url = keepCopy(in: folder, stem: stem) { return url }
        return nil
    }

    /// What's in the document's file now, read or just written (the app calls this after
    /// every save and every read): the base for finding edits made elsewhere while closed.
    public func fileWritten(_ model: DocumentModel?) {
        guard let model else { return }
        fileBase = model
        saveNow()
    }

    /// Words for what reopening did, for a toast (nil when nothing was edited elsewhere).
    public var reopenedText: String? {
        guard let r = reopened, r.kind != .unchanged else { return nil }
        if r.keptAside != nil || r.keptAt != nil {
            guard let at = r.keptAt else {
                return Loc.t(
                    "This session is view only, and edits made while it was closed couldn’t be copied · this window left the session to keep them"
                )
            }
            let name = at.deletingPathExtension().lastPathComponent
            return Loc.f("This session is view only: edits made while it was closed are in “%@”", name)
        }
        if r.kind == .merged { return Loc.t("Merged edits made while this was closed") }
        var parts: [String] = []
        if !r.clashes.isEmpty {
            let what = r.clashes.prefix(3).joined(separator: ", ") + (r.clashes.count > 3 ? "…" : "")
            parts.append(Loc.f("Edits made while this was closed clashed · kept both versions of %@", what))
        }
        if r.themeClash { parts.append(Loc.t("The theme changed here and in the session · kept the session’s")) }
        return parts.joined(separator: " · ")
    }

    /// View only: writes the file's version, as it was before reopening took the session's,
    /// into `folder` as "<stem> (edited while closed).nexus". Returns where, or nil.
    @discardableResult
    public func keepCopy(in folder: URL, stem: String) -> URL? {
        guard let doc = reopened?.keptAside else { return reopened?.keptAt }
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
            try NexusPackage.write(doc, to: out)
        } catch {
            return nil
        }
        reopened?.keptAside = nil
        reopened?.keptAt = out
        return out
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
        client.record(patch, assets: store.model.assets)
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

    func apply(_ step: Replica.Step?, kind: DocumentStore.ChangeKind) -> Bool {
        guard let step, let store else { return false }
        if !step.changes.assets.isEmpty { store.updateDocument { $0.assets.merge(step.changes.assets) { a, _ in a } } }
        for p in step.changes.patches { store.applyFromUndo(p, kind: kind) }
        scheduleView()
        return true
    }

    // MARK: Events

    func handle(_ e: RoomClient.Event) {
        switch e {
        case .status(let s):
            status = s
            role = client.role
            if s == .live, pullOnLive {
                pullOnLive = false
                pullReplica()
                if let p = pending {
                    pending = nil
                    reconcile(file: p.file, base: p.base)
                }
            }
            // The host's first view, and edits made while offline that the view doesn't have.
            if s == .live, isHost || viewDirtySince != nil { sendViewNow() }
            readyIfPossible()
            switch s {
            case .ended:
                onEnded?(Loc.t("The host ended the live session. This copy is yours to keep."))
                center?.forget(self)
            case .failed(let why):
                onEnded?(why)
                center?.forget(self)
            default: break
            }
        case .changes(let c):
            guard let store else { return readyIfPossible() }
            if !c.assets.isEmpty { store.updateDocument { $0.assets.merge(c.assets) { a, _ in a } } }
            for p in c.patches { store.applyRemote(p) }
            onRemoteChange?()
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
        case .refused(let why):
            refusal = why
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
        guard store != nil || client.saved.lastSeq > 0 else { return }
        center?.save(self)
    }

    /// The join page's view, sealed with the session's key (the relay can't read it). Only
    /// someone who may edit can send one, and only while live; otherwise it waits.
    public func sendViewNow() {
        viewTask?.cancel()
        viewTask = nil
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
