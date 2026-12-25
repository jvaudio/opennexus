import Foundation
import NexusCore
import NexusFormat

/// Spotlight's items, as the apps' `Integrations` ask for them. Here it does what they do today; the change
/// for OPN-380 follows its tests.
@MainActor
public final class SearchItems {
    /// Removes every item filed under these keys, then calls back.
    public typealias Delete =
        @MainActor (_ keys: [String], _ done: @escaping @MainActor @Sendable () -> Void) -> Void

    private let delete: Delete

    public init(delete: @escaping Delete) { self.delete = delete }

    func replace(_ key: String, old: String?, of file: URL, add: @escaping @MainActor () -> Void) {
        delete([key] + (old.map { [$0] } ?? [])) { add() }
    }

    public nonisolated static func sealed(among bookmarks: [String: Data], resolve: (Data) -> URL?) -> [String: URL] {
        [:]
    }
}

extension SessionFile {
    public static func index(
        _ store: DocumentStore, at url: URL, isOn: Bool, locked: Bool, in search: SearchItems, key: String? = nil,
        center: CollabCenter? = nil, items: @MainActor (_ key: String, _ old: String?) -> @MainActor () -> Void
    ) {
        guard isOn, !locked, store.fileSeal.key == nil, let keys = searchKeys(store, at: url) else { return }
        search.replace(keys.key, old: keys.old, of: url, add: items(keys.key, keys.old))
    }
}
