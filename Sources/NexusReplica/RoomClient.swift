import CryptoKit
import Foundation
import NexusCore
import NexusFormat

/// A socket to a room's relay, however it gets there: the network service over XPC in the
/// app, NexusNet directly in tools and live tests, or an in-memory relay in unit tests.
public protocol RoomSocket: AnyObject, Sendable {
    func send(_ text: String)
    func close()
}

public enum SocketEvent: Equatable, Sendable {
    case opened
    case text(String)
    /// The socket closed or failed (why, if known). Nothing more comes after it.
    case closed(String?)
}

public protocol RoomConnector: Sendable {
    /// Opens a socket; `events` may be called on any thread, in order.
    func open(_ url: URL, events: @escaping @Sendable (SocketEvent) -> Void) -> any RoomSocket
}

/// One participant's connection to a room (M46): it keeps the replica, sends local edits as
/// sealed op batches, applies everyone else's, and survives the network going away. Every
/// batch waits in the outbox until the relay acknowledges it; after a reconnect the outbox
/// goes again (ops are idempotent, so a batch that arrives twice does no harm).
@MainActor
public final class RoomClient {
    public enum Role: String, Sendable { case edit, view }

    public enum Status: Equatable, Sendable {
        case connecting
        case live
        /// Waiting to try again; local changes wait in the outbox.
        case reconnecting
        /// The host ended the session.
        case ended
        /// The relay refused the invite (wrong capability, or the room is gone): no retries.
        case failed(String)
        /// This build or the relay is too old for the other (`RoomProtocol`, D741): no retries,
        /// and nothing kept for the session goes, so it can go on after an update.
        case outdated(Outdated)
        /// This client left.
        case left
    }

    /// Which side needs an update.
    public enum Outdated: Equatable, Sendable { case app, relay }

    public enum Event: Sendable {
        case status(Status)
        /// Someone else's edits, already applied to the replica; the app applies the
        /// patches outside undo.
        case changes(Replica.Changes)
        case joined(member: String)
        case left(member: String, Presence?)
        case presence(member: String, Presence)
        /// Whether this copy has all the room has changed (`knowsAll`), with nothing else to say so.
        case knowing
        /// The relay welcomed this device to the room for the first time (`Saved.welcomed`).
        case welcomed
        /// The relay has the batch that locks the document (`Saved.unsentLock`).
        case lockSent
        /// The relay turned something down (a view-only participant's edit, a message too
        /// large): its words.
        case refused(String)
    }

    /// What survives a restart besides the replica: the relay sequence applied so far and
    /// the batches not yet acknowledged.
    public struct Saved: Codable, Equatable, Sendable {
        public var lastSeq = 0
        /// Whether the relay has ever welcomed this device to the room (D884). Set at the first
        /// welcome and never cleared: `lastSeq` goes back to 0 when the room is asked for from the
        /// start again, so it can't say. Nil in a record from before this was kept.
        public var welcomed: Bool? = false
        public var nextBatch = 1
        public var outbox: [Outgoing] = []
        /// True once a batch or snapshot from the room couldn't be read: what the replica has
        /// may lack something, the AI lock too (D741). Also after a gap the relay didn't fill when
        /// asked again. Nil otherwise, as in records from before.
        public var missed: Bool?
        /// True once the relay had less than it had before (restored from a copy, say): what it
        /// lost may have been the lock (D878).
        public var wentBack: Bool?
        /// Which batches of each other participant have arrived, by replica (D878).
        public var heard: [String: Heard]?
        /// True when that count started in the middle (a record or a snapshot from before it was
        /// kept): each one's then starts with the first heard, not with 1.
        public var loose: Bool?
        /// The batch with this participant's lock, until the relay has it. It's never thrown away
        /// while there's a room to send it to (D878).
        public var unsentLock: Int?
        public init() {}
    }

    /// One participant's batches as they've arrived. Each is numbered by its maker, inside the
    /// seal, so one the relay left out shows even if the relay numbers the rest again.
    public struct Heard: Codable, Equatable, Sendable {
        /// Every batch up to this one is here.
        public var through: Int
        /// Those that came before one still missing.
        public var early: [Int] = []

        mutating func hear(_ n: Int) {
            guard n > through, !early.contains(n) else { return }
            early = (early + [n]).sorted()
            while early.first == through + 1 { through = early.removeFirst() }
        }

        /// A snapshot has them all up to `n`.
        mutating func has(_ n: Int) {
            through = max(through, n)
            early.removeAll { $0 <= through }
            while early.first == through + 1 { through = early.removeFirst() }
        }
    }

    public struct Outgoing: Codable, Equatable, Sendable {
        public var id: Int
        public var data: Data
    }

    public let invite: Invite
    public internal(set) var replica: Replica
    public private(set) var status: Status = .connecting
    public private(set) var role: Role?
    public private(set) var member: String?
    /// Everyone else here, by member id, with their latest presence.
    public private(set) var people: [String: Presence] = [:]
    /// Members who haven't sent a presence yet.
    public private(set) var unnamed: Set<String> = []
    public private(set) var saved: Saved
    /// Whether the replica has everything the room had when it was last heard from: since the
    /// welcome, and until the connection drops. It stays true when the session ends for
    /// everyone or this client leaves while connected.
    public private(set) var isCurrent = false
    /// The room was asked again for something it left out; it isn't asked twice.
    private var askedAgain = false

    /// Whether nothing the room had is missing here (D878): connected and up to date, and never
    /// a gap, an unreadable batch or a relay that went back. Only then is "nobody has locked the
    /// document" known.
    public var knowsAll: Bool { isCurrent && isWhole && saved.wentBack != true }

    /// Whether the replica lacks nothing it knows of.
    private var isWhole: Bool {
        saved.missed != true && (saved.heard ?? [:]).values.allSatisfy(\.early.isEmpty)
    }
    public var onEvent: ((Event) -> Void)?
    /// The replica or `saved` changed: time to persist (the app debounces).
    public var onSave: (() -> Void)?

    let connector: any RoomConnector
    let sleep: @Sendable (Duration) async throws -> Void
    let key: SymmetricKey
    var socket: (any RoomSocket)?
    var generation = 0
    var attempt = 0
    var stopped = false
    var presence: Presence?
    var presenceSent: ContinuousClock.Instant?
    var presenceTask: Task<Void, Never>?
    var retryTask: Task<Void, Never>?

    /// Presence goes out at most this often.
    public static let presenceInterval = Duration.milliseconds(100)

    public init(
        invite: Invite, replica: Replica, saved: Saved = Saved(), connector: any RoomConnector,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.invite = invite
        self.replica = replica
        self.saved = saved
        self.connector = connector
        self.sleep = sleep
        key = invite.symmetricKey
    }

    public var canEdit: Bool { role == .edit || (role == nil && invite.canEdit) }

    // MARK: Connecting

    public func start() {
        stopped = false
        connect()
    }

    /// Leaves the room (the session goes on for everyone else).
    public func leave() {
        stopped = true
        retryTask?.cancel()
        presenceTask?.cancel()
        generation += 1
        socket?.close()
        socket = nil
        setStatus(.left)
    }

    func connect() {
        isCurrent = false
        generation += 1
        let g = generation
        guard let url = invite.socketURL else { return setStatus(.failed("The invite’s server address isn’t valid.")) }
        if status != .reconnecting { setStatus(.connecting) }
        let (stream, cont) = AsyncStream<SocketEvent>.makeStream()
        socket = connector.open(url) { e in
            cont.yield(e)
            if case .closed = e { cont.finish() }
        }
        Task { @MainActor [weak self] in
            for await e in stream {
                guard let self, self.generation == g else { return }
                self.handle(e)
            }
        }
    }

    /// 0.5 s, doubling, at most 30 s.
    public static func backoff(_ attempt: Int) -> Duration {
        .milliseconds(Int(min(30_000, 500 * pow(2, Double(min(attempt, 16))))))
    }

    func handle(_ e: SocketEvent) {
        switch e {
        case .opened:
            send(.hello(cap: invite.write ?? invite.read, since: saved.lastSeq))
        case .text(let t):
            guard let f = RelayFrame(text: t) else {
                if RelayFrame.isBroken(t) { gap() }
                return
            }
            handle(f)
        case .closed:
            socket = nil
            guard !stopped, status != .ended, !isFailed else { return }
            isCurrent = false
            setStatus(.reconnecting)
            let delay = Self.backoff(attempt)
            attempt += 1
            let g = generation
            retryTask = Task { @MainActor [weak self, sleep] in
                try? await sleep(delay)
                guard let self, !Task.isCancelled, !self.stopped, self.generation == g else { return }
                self.connect()
            }
        }
    }

    var isFailed: Bool {
        if case .failed = status { true } else { false }
    }

    func handle(_ f: RelayFrame) {
        switch f {
        case .welcome(let w):
            guard w.version >= RoomProtocol.version else { return refuse(.relay) }
            // Before anything it says is looked at: being let in is what counts.
            if saved.welcomed != true {
                saved.welcomed = true
                onEvent?(.welcomed)
            }
            if w.seq < saved.lastSeq {
                // It has less than it had. All of it is asked for again, since what it has now may
                // not be what was here.
                saved.wentBack = true
                startOver()
                return reconnect()
            }
            if !w.follows(saved.lastSeq) {
                if !askedAgain {
                    askedAgain = true
                    startOver()
                    return reconnect()
                }
                saved.missed = true
            }
            role = w.role
            member = w.member
            people = [:]
            unnamed = Set(w.members.filter { $0 != w.member })
            var ops: [Op] = []
            if saved.heard == nil {
                saved.heard = [:]
                saved.loose = saved.lastSeq > 0 ? true : nil
            }
            if let s = w.snapshot { ops += readSnapshot(s.data) }
            for b in w.ops { ops += readBatch(b.data) }
            let toldOfLock = ops.contains(where: Self.locks)
            if !ops.isEmpty { receive(ops) }
            saved.lastSeq = w.seq
            isCurrent = true
            attempt = 0
            setStatus(.live)
            for b in saved.outbox { send(.ops(id: b.id, data: b.data)) }
            // A relay that went back may have lost the lock: whoever has it says it again. It's the
            // same op, so it changes nothing where it's known.
            if role == .edit, !toldOfLock, saved.unsentLock == nil, let lock = replica.lockOp {
                enqueue([lock], again: true)
            }
            if presence != nil { sendPresenceSoon(now: true) }
            onSave?()
        case .ops(let s):
            guard s.seq == saved.lastSeq + 1 || askedAgain else { return gap() }
            let knew = knowsAll
            if s.seq != saved.lastSeq + 1 { saved.missed = true }
            let ops = readBatch(s.data)
            if !ops.isEmpty { receive(ops) }
            saved.lastSeq = max(saved.lastSeq, s.seq)
            if knowsAll != knew { onEvent?(.knowing) }
            onSave?()
        case .ack(let id, let seq):
            // The relay has it, whatever else is missing.
            saved.outbox.removeAll { $0.id == id }
            let sent = saved.unsentLock == id
            if sent { saved.unsentLock = nil }
            let known = askedAgain
            if seq != saved.lastSeq + 1 { gap() }
            if seq == saved.lastSeq + 1 || known { saved.lastSeq = max(saved.lastSeq, seq) }
            if sent { onEvent?(.lockSent) }
            onSave?()
        case .presence(let m, let data):
            guard m != member, let p = try? RoomSeal.openPresence(data, key: key) else { return }
            unnamed.remove(m)
            people[m] = p
            onEvent?(.presence(member: m, p))
        case .joined(let m):
            guard m != member else { return }
            unnamed.insert(m)
            onEvent?(.joined(member: m))
            // So the newcomer sees us straight away.
            if presence != nil { sendPresenceSoon() }
        case .left(let m):
            unnamed.remove(m)
            let p = people.removeValue(forKey: m)
            onEvent?(.left(member: m, p))
        case .snapshot:
            sendSnapshot()
        case .ended:
            stopped = true
            setStatus(.ended)
            socket?.close()
        case .error(let code, let message):
            switch code {
            case "unauthorized", "not-found":
                stopped = true
                setStatus(.failed(message))
                socket?.close()
            case "version":
                refuse(.app)
            default:
                onEvent?(.refused(message))
            }
        }
    }

    /// This build and the relay don't speak the same version: nothing is taken from the room
    /// or sent to it.
    func refuse(_ who: Outdated) {
        stopped = true
        isCurrent = false
        setStatus(.outdated(who))
        socket?.close()
        socket = nil
    }

    /// Something from the room is missing or can't be read. The relay is asked, once, for
    /// everything after the last batch that came in order; if that has a gap too, it's noted
    /// (`Saved.missed`).
    func gap() {
        guard !stopped else { return }
        if !askedAgain {
            askedAgain = true
            return reconnect()
        }
        guard saved.missed != true else { return }
        saved.missed = true
        onEvent?(.knowing)
        onSave?()
    }

    /// The next welcome is for everything the room has.
    private func startOver() {
        saved.lastSeq = 0
        saved.heard = nil
        saved.loose = nil
    }

    /// Drops this connection, as if it had failed, and makes another.
    private func reconnect() {
        generation += 1
        socket?.close()
        onSave?()
        handle(.closed(nil))
    }

    /// The ops of a batch, or none, noted (`Saved.missed`), when it can't be read. Its number
    /// among its maker's is counted (`Saved.heard`).
    private func readBatch(_ data: Data) -> [Op] {
        guard let b = try? RoomSeal.openBatch(data, key: key) else {
            saved.missed = true
            return []
        }
        if b.replica != replica.id {
            let before = saved.loose == true ? b.seq - 1 : 0
            saved.heard?[b.replica, default: Heard(through: before)].hear(b.seq)
        }
        return b.ops
    }

    /// The ops of a snapshot, as `readBatch`, and what it says it holds of each participant's.
    private func readSnapshot(_ data: Data) -> [Op] {
        guard let s = try? RoomSeal.openWhole(data, key: key) else {
            saved.missed = true
            return []
        }
        // Whatever came before it is in it.
        if let through = s.through {
            saved.loose = nil
            for (r, n) in through where r != replica.id { saved.heard?[r, default: Heard(through: 0)].has(n) }
        } else {
            saved.loose = true
            saved.heard = [:]
        }
        return s.ops
    }

    /// Whether an op locks the document to on-device AI.
    static func locks(_ op: Op) -> Bool {
        if case .set(.aiLocalOnly, let v) = op.change { ReplicaState.locks(v) } else { false }
    }

    /// Someone else's ops, and what this replica answers with (a folded copy canvas that comes
    /// back), which waits in the outbox like any edit.
    func receive(_ ops: [Op]) {
        let changes = replica.receive(ops, placing: canEdit)
        enqueue(changes.ops)
        deliver(changes)
    }

    func deliver(_ changes: Replica.Changes) {
        if !changes.isEmpty { onEvent?(.changes(changes)) }
    }

    func setStatus(_ s: Status) {
        guard status != s else { return }
        status = s
        onEvent?(.status(s))
    }

    func send(_ f: ClientFrame) {
        guard let socket else { return }
        socket.send(f.text)
    }

    // MARK: Local edits

    /// Records a local edit the app has applied and sends its ops. Returns them (empty for
    /// an edit that changed nothing shared). `folded`: copy canvases it folds into another.
    @discardableResult
    public func record(
        _ patch: Patch, assets: [String: Data] = [:], folded: [CanvasID: CanvasID] = [:]
    ) -> [Op] {
        let ops = replica.record(patch, assets: assets, folded: folded)
        enqueue(ops)
        return ops
    }

    /// Says in the session whether AI for the document uses only on-device models (D741).
    public func setAILocalOnly(_ on: Bool) { enqueue(replica.setAILocalOnly(on)) }

    /// Makes an edit on a copy canvas that was folded away while it was being typed, and places the
    /// canvas again with it (`Replica.editFolded`): the app hears of it as `.changes`. False when
    /// the canvas wasn't folded, or the edit changes nothing.
    public func editFolded(_ canvas: CanvasID, _ edit: (inout CanvasEditor) throws -> Void) -> Bool {
        guard canEdit, let changes = replica.editFolded(canvas, edit) else { return false }
        enqueue(changes.ops)
        deliver(changes)
        return true
    }

    public var canUndo: Bool { replica.canUndo }
    public var canRedo: Bool { replica.canRedo }

    /// Undoes this participant's last edit, selectively: the patches are for the app's store.
    public func undo() -> Replica.Step? {
        guard let step = replica.undo() else { return nil }
        enqueue(step.ops)
        return step
    }

    public func redo() -> Replica.Step? {
        guard let step = replica.redo() else { return nil }
        enqueue(step.ops)
        return step
    }

    public func clearHistory() { replica.clearHistory() }

    /// Sends ops made elsewhere: the host's seed (the whole document, the room's first batch).
    public func send(_ ops: [Op]) { enqueue(ops) }

    /// `again`: something the room was already sent.
    func enqueue(_ ops: [Op], again: Bool = false) {
        guard !ops.isEmpty, let data = try? RoomSeal.sealOps(ops, replica: replica.id, seq: saved.nextBatch, key: key)
        else { return }
        let b = Outgoing(id: saved.nextBatch, data: data)
        saved.nextBatch += 1
        saved.outbox.append(b)
        if !again, ops.contains(where: Self.locks) { saved.unsentLock = b.id }
        if status == .live { send(.ops(id: b.id, data: b.data)) }
        onSave?()
    }

    func sendSnapshot() {
        // Not one that may lack something: it would replace the batches that have it.
        guard status == .live, role == .edit, isWhole,
            let data = try? RoomSeal.sealSnapshot(replica.snapshot(), through: through, key: key)
        else { return }
        send(.snapshot(seq: saved.lastSeq, data: data))
    }

    /// The last batch of each participant that this copy has, its own included; nil when the
    /// count didn't start with the room.
    private var through: [String: Int]? {
        guard saved.loose != true, var out = saved.heard?.mapValues(\.through) else { return nil }
        out[replica.id] = (saved.outbox.first?.id ?? saved.nextBatch) - 1
        return out
    }

    /// The join page's read-only view: a sealed viewer bundle (the host sends it now and then).
    public func sendView(_ sealedBundle: Data) {
        guard status == .live, role == .edit else { return }
        send(.view(sealedBundle))
    }

    // MARK: Presence

    /// Where this participant is; sent at most ten times a second.
    public func setPresence(_ p: Presence) {
        guard p != presence else { return }
        presence = p
        sendPresenceSoon()
    }

    func sendPresenceSoon(now: Bool = false) {
        guard presenceTask == nil else { return }
        let elapsed = presenceSent.map { ContinuousClock.now - $0 } ?? Self.presenceInterval
        if now || elapsed >= Self.presenceInterval { return flushPresence() }
        let wait = Self.presenceInterval - elapsed
        presenceTask = Task { @MainActor [weak self, sleep] in
            try? await sleep(wait)
            guard let self, !Task.isCancelled else { return }
            self.presenceTask = nil
            self.flushPresence()
        }
    }

    func flushPresence() {
        guard status == .live, let presence, let data = try? RoomSeal.sealPresence(presence, key: key) else { return }
        presenceSent = .now
        send(.presence(data))
    }
}
