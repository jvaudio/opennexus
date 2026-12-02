import Foundation
import Synchronization

/// A document's "local only" lock (OPN-126, OPN-315): whether its content may go to a
/// provider off this device. Each open document has one, owned by its `DocumentAI`; the
/// document's `AIRouter` and every provider it makes or adopts read this instance, so a
/// provider made for one document can't serve another (`AIRouter.choose(external:)`).
///
/// It reads true (locked), false (unlocked) or nil (can't be read: the document closed, or
/// its content is still sealed by a password). Nil counts as locked everywhere.
///
/// Threading contract:
/// - Read (`read()`) on the task that starts a request, before anything is masked or sent,
///   once per request, from any thread or task.
/// - Reading never touches main-actor state, never blocks beyond the mutex, and never uses
///   `MainActor.assumeIsolated`.
/// - Written only by the document's owner, on the main actor (`set`, `close`).
/// - The value a request reads can be stale by at most that one request: a request already
///   sent isn't recalled.
///
/// Nothing outside the package can make one, set one or close one; there is no lock that
/// is always unlocked.
public final class DocumentLock: Sendable {
    private struct State: Sendable {
        var value: Bool?
        var closed: Bool
    }

    private let state: Mutex<State>

    /// A document's lock, as its content says: `localOnly`, or nil while it can't be read.
    package init(_ localOnly: Bool?) {
        state = Mutex(State(value: localOnly, closed: false))
    }

    private init(closed: Void) {
        state = Mutex(State(value: nil, closed: true))
    }

    /// For a request that carries no document (Settings › AI's Test Connection, which only
    /// lists models and checks the key): reads nil, so it counts as locked, and can't be
    /// opened.
    package static let noDocument = DocumentLock(closed: ())

    /// Locked (true), unlocked (false), or nil when it can't be read, which counts as locked.
    /// Safe from any thread or task (see the threading contract above).
    public func read() -> Bool? {
        state.withLock { $0.closed ? nil : $0.value }
    }

    /// Whether a provider off this device may take the document's content now: only while the
    /// lock reads unlocked.
    public var allowsCloud: Bool { read() == false }

    /// Whether the document has closed (`close()`).
    public var isClosed: Bool { state.withLock { $0.closed } }

    /// The document's owner, as the document changes: its flag, a live session, its content
    /// sealed (nil). Ignored once closed.
    @MainActor package func set(_ localOnly: Bool?) {
        state.withLock { s in
            if !s.closed { s.value = localOnly }
        }
    }

    /// The document closed: the lock reads nil from now on, whatever is set later.
    @MainActor package func close() {
        state.withLock { s in
            s.closed = true
            s.value = nil
        }
    }
}
