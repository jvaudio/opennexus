import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

/// OPN-315: one guarded provider per document. A provider is made for one document's lock
/// and can't serve another; the lock is read off the main actor and fails closed. Recorded
/// responses only; every key here is fake. The document side (`DocumentAI`, its controllers)
/// is in NexusCanvasTests' `DocumentAITests`.
@Suite struct DocumentLockTests {
    /// Offers `provider` to `router` as a provider made elsewhere (`choose(external:)`).
    static func offer(_ provider: GuardedProvider, to router: AIRouter) throws {
        let network = ProviderNetwork(gating: RecordedTransport([])) { true }
        try router.choose(external: provider, host: nil, network: network, policy: .consented(to: nil))
    }

    /// `preset`'s provider chosen on `router`, answered by `responses`.
    static func choose(
        _ preset: ProviderPreset, on router: AIRouter, _ responses: [RecordedTransport.Response]
    ) -> (GuardedProvider?, RecordedTransport) {
        let t = RecordedTransport(responses)
        var config = ProviderConfig(id: ProviderID(rawValue: preset.rawValue), preset: preset, model: "m")
        config.enabled = true
        let p = router.choose(
            config, allowList: HostAllowList(), network: ProviderNetwork(gating: t) { true }, key: { "sk-t" },
            policy: .consented(to: config))
        return (p, t)
    }

    /// A provider made for document A reads A's lock only, and document B's router refuses
    /// it: it's never chosen there, and B keeps what it had.
    @MainActor @Test func aProviderMadeForOneDocumentCannotServeAnother() async throws {
        let a = AIRouter(lock: DocumentLock(true), onDevice: AIRouterTests.scripted)
        let b = AIRouter(lock: DocumentLock(false), onDevice: AIRouterTests.scripted)
        let (made, at) = Self.choose(.openAI, on: a, [.init(text: Fixtures.openAIText)])
        let forA = try #require(made)
        #expect(forA.lock === a.lock && forA.lock !== b.lock)

        // B's router won't take it, and its choice stays the on-device model.
        #expect(throws: ProviderError.wrongDocument) { try Self.offer(forA, to: b) }
        #expect(b.provider == nil && b.route() is ScriptedEngine)

        // B is unlocked, A is locked: A's provider still answers to A's lock.
        let hi = ModelRequest(system: "", messages: [.user("Hi")])
        await #expect(throws: ProviderError.localOnly) { _ = try await forA.collect(hi) }
        #expect(at.requests.isEmpty)

        // B chose its own provider: one A's provider can't replace.
        let (ownB, bt) = Self.choose(.anthropic, on: b, [])
        #expect(throws: ProviderError.wrongDocument) { try Self.offer(forA, to: b) }
        #expect(b.provider?.lock === b.lock && b.provider?.id == ownB?.id && b.provider?.id == "anthropic")
        #expect(bt.requests.isEmpty)

        // A provider made for B, offered back to A: refused the same way.
        let forB = try #require(b.provider)
        #expect(throws: ProviderError.wrongDocument) { try Self.offer(forB, to: a) }
        #expect(a.provider?.id == forA.id && a.provider?.lock === a.lock)
        #expect(ProviderError.wrongDocument.errorDescription == "This provider was set up for another document.")
    }

    /// The threading contract: `read()` works from a detached task while the main actor is
    /// blocked waiting for it. A read that needed the main actor would never finish (the
    /// wait's limit only stops a broken build from hanging the run; it's in ci.yml's TIMED).
    @MainActor @Test func theLockIsReadOffTheMainActor() {
        let lock = DocumentLock(true)
        let done = DispatchSemaphore(value: 0)
        let seen = Seen()
        Task.detached {
            seen.value = lock.read()
            done.signal()
        }
        let finished = done.wait(timeout: .now() + 60)
        #expect(finished == .success, "the read waited for the main actor")
        #expect(seen.value == .some(true))
        lock.set(false)
        Task.detached {
            seen.value = lock.read()
            done.signal()
        }
        #expect(done.wait(timeout: .now() + 60) == .success)
        #expect(seen.value == .some(false))
    }

    /// Unreadable and closed both count as locked; a closed lock stays closed whatever is
    /// set later; Test Connection's lock can't be opened.
    @MainActor @Test func aClosedLockReadsAsLocked() {
        let lock = DocumentLock(false)
        #expect(lock.read() == false && lock.allowsCloud && !lock.isClosed)
        lock.set(nil)
        #expect(lock.read() == nil && !lock.allowsCloud)
        lock.set(false)
        lock.close()
        #expect(lock.read() == nil && !lock.allowsCloud && lock.isClosed)
        lock.set(false)
        #expect(lock.read() == nil && !lock.allowsCloud)
        #expect(DocumentLock.noDocument.read() == nil && DocumentLock.noDocument.isClosed)
        DocumentLock.noDocument.set(false)
        #expect(!DocumentLock.noDocument.allowsCloud)
    }
}

/// What a detached task read, handed back after the semaphore.
private final class Seen: @unchecked Sendable {
    private let l = NSLock()
    private var stored: Bool??
    var value: Bool?? {
        get { l.withLock { stored } }
        set { l.withLock { stored = newValue } }
    }
}
