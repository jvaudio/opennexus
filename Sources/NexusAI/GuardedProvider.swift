import Foundation
import NexusCore

/// The one place every request to a provider other than Apple's passes (OPN-120, OPN-126):
/// `ProviderFactory` hands out nothing else, so the features, the agent and anything later
/// get the same rules. Each is made for one document, behind that document's lock (OPN-315),
/// and serves no other (`AIRouter`). For a provider off this Mac, each request first reads
/// the lock (unreadable counts as locked) and is refused if it's on; then every text it
/// carries (the system prompt, each turn, tool-call arguments, tool results) is masked with
/// one `MaskSession`, and every event that comes back is restored (text as it streams,
/// tool-call arguments string by string). Loopback servers on this Mac are neither locked
/// out nor masked: nothing leaves the machine.
public struct GuardedProvider: ModelProvider {
    let inner: any ModelProvider
    /// The lock of the one document this provider serves.
    let lock: DocumentLock
    let masking: Masker.Options

    init(_ inner: any ModelProvider, lock: DocumentLock, masking: Masker.Options) {
        self.inner = inner
        self.lock = lock
        self.masking = masking
    }

    public var id: ProviderID { inner.id }
    public var name: String { inner.name }
    public var locality: ProviderLocality { inner.locality }
    public var capabilities: AICapabilities { inner.capabilities }
    public var availability: AIAvailability { inner.availability }

    /// The models the provider offers, for Settings › AI's picker. Sends only the key, to the
    /// provider's own host: no document content.
    public func listModels() async throws -> [String] {
        guard let lister = inner as? any ModelLister else { return [] }
        return try await lister.listModels()
    }

    /// Fails as the provider would for a key it doesn't take, where `listModels` can't show
    /// that (OpenRouter's public list). Sends only the key, to the provider's own host.
    public func verifyKey() async throws {
        guard let lister = inner as? any ModelLister else { return }
        try await lister.verifyKey()
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        guard inner.locality.leavesDevice else { return inner.stream(request) }
        // Read now, once, on the task starting the request, not when the provider was made:
        // the document may have changed (`DocumentLock`'s threading contract).
        guard lock.read() == false else {
            return AsyncThrowingStream { $0.finish(throwing: ProviderError.localOnly) }
        }
        let mask = MaskSession(options: masking, texts: MaskSession.texts(request))
        let events = inner.stream(mask.mask(request))
        return AsyncThrowingStream { c in
            let task = Task {
                var restorer = StreamRestorer(mask)
                func flush() {
                    let rest = restorer.finish()
                    if !rest.isEmpty { c.yield(.text(rest)) }
                }
                do {
                    for try await e in events {
                        switch e {
                        case .text(let t):
                            let ready = restorer.feed(t)
                            if !ready.isEmpty { c.yield(.text(ready)) }
                        case .toolCall(var call):
                            flush()
                            call.arguments = mask.restoredArguments(call.arguments)
                            c.yield(.toolCall(call))
                        case .finished:
                            flush()
                            c.yield(e)
                        case .usage:
                            c.yield(e)
                        }
                    }
                    flush()
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}
