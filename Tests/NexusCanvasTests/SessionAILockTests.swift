import Foundation
import NexusAI
import NexusFormat
import Synchronization
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-334, D741: a document's AI lock travels in its live session, so a lock one participant
/// sets binds every participant's copy, during the session and after it. Each participant has
/// a store, a file and session files of their own, as the apps keep them (`CollabFileTests`).
extension CollabFileTests {
    /// Ana's session with Ben, both connected and up to date: neither copy is locked, and
    /// neither counts as locked for being in a session (D741 replaces D680).
    func unlockedSession() async throws -> (CollabMac, CollabMac) {
        let (a, b) = try await session()
        #expect(a.store.ai.lock.read() == false && b.store.ai.lock.read() == false)
        return (a, b)
    }

    /// The copy is locked by its own flag, not only for being in a session.
    func isLocked(_ m: CollabMac) -> Bool { m.store.model.aiLocalOnly && m.store.ai.lock.read() == true }

    /// The lock's control, through functions that give plain values: an expectation that fails with
    /// a controller in it prints the whole canvas.
    func canChange(_ m: CollabMac) -> Bool { m.controller.aiLocalOnlyCanChange }
    func useControl(_ m: CollabMac) -> Bool { m.controller.perform(.aiLocalOnly) }
    func showsLocked(_ m: CollabMac) -> Bool { m.controller.aiLocalOnly }
    func note(_ m: CollabMac) -> String { m.controller.aiLocalOnlyNote }
    func toast(_ m: CollabMac) -> String { m.controller.toast?.text ?? "" }

    /// Another participant, joining now with a file of their own.
    func joining(_ name: String, _ host: CollabMac, canEdit: Bool = true) async throws -> CollabMac {
        let m = CollabMac(name, relay: relay)
        m.fileURL = folder(name).appending(path: "Launch plan.nexus")
        try await m.join(try #require(host.controller.inviteLink(canEdit: canEdit)))
        return m
    }

    /// `m`'s connection drops and can't come back until `relay.offline` is false.
    func disconnect(_ m: CollabMac) async throws {
        let s = try #require(m.session)
        relay.offline = true
        relay.drop(s.client.member)
        await whenReplica(s) { s.status == .reconnecting }
    }

    enum Locker: CaseIterable { case host, joiner }

    // MARK: A lock binds every copy

    /// Whoever sets it, it's in force on the other copy during the session, after it has ended,
    /// and in the file. Nobody can take it off during the session; afterwards each copy is its
    /// person's own again, and its control works (D688).
    @Test(arguments: Locker.allCases) func aLockSetInASessionStaysOnEveryCopyAfterIt(_ who: Locker) async throws {
        let (a, b) = try await unlockedSession()
        let (locker, other) = who == .host ? (a, b) : (b, a)
        var edited = 0
        let before = other.store.onEditedOutsideUndo
        other.store.onEditedOutsideUndo = {
            before?()
            edited += 1
        }
        #expect(canChange(locker))
        try #require(useControl(locker))
        #expect(isLocked(locker))
        await whenLocked(other.store) { isLocked(other) }
        #expect(edited == 1, "marked edited, so the next save writes it")
        for m in [a, b] {
            #expect(showsLocked(m) && !canChange(m))
            #expect(!m.store.setAILocalOnly(false) && isLocked(m))
        }
        let bens = try #require(b.session)
        await a.controller.endCollab()
        await whenReplica(bens) { b.store.collab == nil }
        for m in [a, b] {
            #expect(m.store.collab == nil && isLocked(m))
            try m.saveToDisk()
            #expect(try m.readFile().aiLocalOnly)
        }
        #expect(other.store.setAILocalOnly(false) && other.store.ai.lock.read() == false)
        #expect(isLocked(locker), "each copy's own after the session")
    }

    /// Ben is offline when Ana locks. Until he's back he can't know, so his copy counts as
    /// locked; then it is.
    @Test func aLockReachesSomeoneWhoWasOffline() async throws {
        let (a, b) = try await unlockedSession()
        try await disconnect(b)
        #expect(b.store.ai.lock.read() == true && !b.store.model.aiLocalOnly, "not known, so locked")
        try #require(a.store.setAILocalOnly(true))
        var seen: [Bool?] = []
        b.store.ai.onPublish = { seen.append($0) }
        relay.offline = false
        await whenLocked(b.store) { isLocked(b) }
        #expect(!seen.contains(false), "never unlocked on the way: \(seen)")
        b.controller.leaveCollab()
        #expect(isLocked(b))
    }

    /// Ben's document is closed when Ana locks it. It opens from its session files, which say
    /// nothing of a lock: it counts as locked at once, and is once he's connected.
    @Test func aLockSetWhileADocumentWasClosedIsThereWhenItReopens() async throws {
        let (a, b) = try await unlockedSession()
        try b.closeFile()
        #expect(try !b.readFile().aiLocalOnly)
        try #require(a.store.setAILocalOnly(true))
        #expect(try b.openFile() != nil)
        #expect(b.store.ai.lock.read() == true)
        await whenLocked(b.store) { isLocked(b) }
        try b.closeFile()
        #expect(try b.readFile().aiLocalOnly)
    }

    /// Ben's app stops after the lock reached his session files and before his document was
    /// saved. With no network at all, opening it finds the lock there.
    @Test func theSessionsFilesKeepALockTheDocumentLacks() async throws {
        let (a, b) = try await unlockedSession()
        try b.saveToDisk()
        try #require(a.store.setAILocalOnly(true))
        await whenLocked(b.store) { isLocked(b) }
        try #require(b.session).saveNow()
        relay.offline = true
        b.crash()
        #expect(try !b.readFile().aiLocalOnly)
        #expect(try b.openFile() != nil)
        #expect(isLocked(b))
    }

    /// Cal joins after the lock was set, the third store: his copy is written to disk locked,
    /// before it's opened, so nothing can use it unlocked; he leaves with it locked.
    @Test(arguments: [true, false]) func someoneJoiningLaterIsLockedFromTheStart(canEdit: Bool) async throws {
        let (a, b) = try await unlockedSession()
        try #require(b.store.setAILocalOnly(true))
        await whenLocked(a.store) { isLocked(a) }
        let c = try await joining("Cal", a, canEdit: canEdit)
        #expect(isLocked(c))
        #expect(try c.readFile().aiLocalOnly, "the copy as it was written, before a window had it")
        c.controller.leaveCollab()
        #expect(isLocked(c))
    }

    /// A document already locked when its session starts locks everyone who joins.
    @Test func aDocumentLockedBeforeItsSessionLocksEveryoneWhoJoins() async throws {
        let a = CollabMac("Ana", relay: relay)
        a.fileURL = folder("Ana").appending(path: "Launch plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        m.aiLocalOnly = true
        try CollabMac.write(m, to: try #require(a.fileURL))
        #expect(try a.openFile() == nil)
        _ = try await a.start()
        let b = try await joining("Ben", a)
        b.controller.leaveCollab()
        #expect(isLocked(b))
    }

    /// Someone with a view-only invite gets a lock, and can't set one: the relay takes no edits
    /// from them, and their copy says so rather than lock alone.
    @Test func aViewOnlyCopyTakesALockAndCantSetOne() async throws {
        let (a, v) = try await session(canEdit: false)
        #expect(v.store.ai.lock.read() == false && !canChange(v))
        #expect(!v.store.setAILocalOnly(true) && !v.store.model.aiLocalOnly)
        try #require(a.store.setAILocalOnly(true))
        await whenLocked(v.store) { isLocked(v) }
        v.controller.leaveCollab()
        #expect(isLocked(v))
    }

    // MARK: A lock that comes from a file

    enum FileLock: CaseIterable { case whileOpen, whileClosed }

    /// The lock is set in Ben's file by something else (the CLI, another device through a synced
    /// folder), while it's open or closed: it's his copy's (D684, D688), and so everyone's.
    @Test(arguments: FileLock.allCases) func aLockSetInAFileReachesTheSession(_ when: FileLock) async throws {
        let (a, b) = try await unlockedSession()
        try b.saveToDisk()
        if when == .whileClosed { try b.closeFile() }
        var disk = try b.readFile()
        disk.aiLocalOnly = true
        try CollabMac.write(disk, to: try #require(b.fileURL))
        switch when {
        case .whileOpen: _ = try b.diskChanged()
        case .whileClosed: #expect(try b.openFile() != nil)
        }
        try #require(isLocked(b))
        await whenLocked(a.store) { isLocked(a) }
    }

    // MARK: A request in flight

    /// Ana locks while an answer to Ben is on its way from a cloud provider. The lock's rule for
    /// that (`DocumentLock`'s threading contract; D699) is that each request reads it once, as it
    /// starts: this one, already sent, isn't recalled and its answer arrives; the next is
    /// refused, and nothing of it is sent.
    @Test func aRequestInFlightFinishesAndTheNextIsRefused() async throws {
        let (a, b) = try await unlockedSession()
        let held = HeldAnswer(reply: DocumentAITests.reply)
        let config = ProviderConfig(id: "openai", preset: .openAI, model: "gpt-test", enabled: true)
        b.store.ai.router.choose(
            config, allowList: HostAllowList(), network: ProviderNetwork(gating: held) { true },
            key: { "sk-test-doc" }, policy: .consented(to: config))
        let provider = try #require(b.store.ai.router.provider)
        let answer = Task { try await provider.collect(DocumentAITests.hi).text }
        await held.whenSent()
        try #require(a.store.setAILocalOnly(true))
        await whenLocked(b.store) { isLocked(b) }
        held.release()
        #expect(try await answer.value == "Hello")
        #expect(b.store.ai.router.route() is AppleEngine, "the next goes to the on-device model (D679)")
        await #expect(throws: ProviderError.localOnly) { _ = try await provider.collect(DocumentAITests.hi) }
        #expect(held.sent == 1)
    }

    // MARK: Session files someone altered

    enum Tampering: CaseIterable { case olderFiles, plainReplica }

    /// Ana's document has a password, and is locked during the session. Someone who can write to
    /// her disk, but hasn't her password, puts back the document and the session files from
    /// before the lock, or a plain replica of their own without it. Neither is taken as what the
    /// session says (OPN-365): her copy counts as locked until the session says so again.
    @Test(arguments: Tampering.allCases) func aSealedSessionsLockCantBeTakenOffOnDisk(_ how: Tampering) async throws {
        let (a, b, key, _) = try await sealedSession()
        let id = a.documentID
        let s = try #require(a.session)
        s.saveNow()
        let session = try #require(a.center.directory)
        let before = try FileManager.default.contentsOfDirectory(atPath: session.path(percentEncoded: false))
            .map { ($0, try Data(contentsOf: session.appending(path: $0))) }
        let unlocked = try PackageCrypto.open(try a.sessionFile("replica"), with: key)
        let document = a.store.model
        try #require(b.store.setAILocalOnly(true))
        await whenLocked(a.store) { isLocked(a) }
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.save()
        relay.offline = true
        SessionFile.closed(documentID: id, center: a.center)

        try a.write(document, key: key)
        switch how {
        case .olderFiles:
            for (name, data) in before { try data.write(to: session.appending(path: name), options: .atomic) }
        case .plainReplica:
            try FileManager.default.removeItem(at: a.center.place(id, "replica", sealed: true))
            try unlocked.write(to: a.center.file(id, "replica"), options: .atomic)
        }
        let again = try #require(try a.open(key: key))
        #expect(!a.store.model.aiLocalOnly, "the document put back is the one without the lock")
        #expect(a.store.ai.lock.read() == true)
        SessionFile.closed(documentID: id, center: a.center)
        _ = again
        relay.offline = false
        try #require(try a.open(key: key) != nil)
        await whenLocked(a.store) { isLocked(a) }
    }
}

/// Waits, without polling, until `check` holds, looking again whenever `store`'s AI lock is
/// published.
@MainActor
func whenLocked(_ store: DocumentStore, _ check: @escaping @MainActor () -> Bool) async {
    if check() { return }
    let before = store.ai.onPublish
    let ok = await signalled { once in
        store.ai.onPublish = { value in
            before?(value)
            // The flag and the lock are written one after the other: looked at once both are.
            Task { @MainActor in if check() { once.fire(true) } }
        }
    }
    store.ai.onPublish = before
    #expect(ok, "timed out waiting for the AI lock")
}

/// A provider's answer that waits until it's let go.
final class HeldAnswer: ProviderTransport, @unchecked Sendable {
    private struct State {
        var sent = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
        var answers: [AsyncThrowingStream<TransportPart, any Error>.Continuation] = []
    }
    private let state = Mutex(State())
    private let reply: String

    init(reply: String) { self.reply = reply }

    var sent: Int { state.withLock { $0.sent } }

    func send(_ request: ProviderHTTPRequest) -> AsyncThrowingStream<TransportPart, any Error> {
        AsyncThrowingStream { c in
            let waiting = state.withLock { s in
                s.sent += 1
                s.answers.append(c)
                defer { s.waiting = [] }
                return s.waiting
            }
            for w in waiting { w.resume() }
        }
    }

    /// Returns once a request has been sent.
    func whenSent() async {
        await withCheckedContinuation { c in
            let now = state.withLock { s in
                if s.sent == 0 { s.waiting.append(c) }
                return s.sent > 0
            }
            if now { c.resume() }
        }
    }

    /// The answer arrives.
    func release() {
        for c in state.withLock({ $0.answers }) {
            c.yield(.head(status: 200, headers: [:]))
            c.yield(.bytes(Data(reply.utf8)))
            c.finish()
        }
    }
}
