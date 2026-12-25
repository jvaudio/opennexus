import Foundation
import NexusCore
import NexusFormat

/// Spotlight's items, as far as which go and when (OPN-380): a document with a password has none (D117),
/// also none from before it had one. The apps make the items and hand them to Spotlight; what they do that
/// for is told here, once for the Mac and the iPad, and the tests see each call.
@MainActor
public final class SearchItems {
    /// Removes every item filed under these keys, then calls back.
    public typealias Delete =
        @MainActor (_ keys: [String], _ done: @escaping @MainActor @Sendable () -> Void) -> Void

    private let delete: Delete
    /// Which file's items were last put under a key since the app started.
    private var filed: [String: URL] = [:]
    /// The last request about a key.
    private var requests: [String: Int] = [:]
    private var count = 0

    public init(delete: @escaping Delete) { self.delete = delete }

    /// `add` puts a document's items under `key`, in place of those there and under `old`.
    func replace(_ key: String, old: String?, of file: URL, add: @escaping @MainActor () -> Void) {
        let keys = [key] + (old.map { [$0] } ?? [])
        let request = note(keys)
        if let old { filed[old] = nil }
        filed[key] = file
        delete(keys) { [weak self] in
            // Not if it was given a password while the earlier ones went.
            if self?.requests[key] == request { add() }
        }
    }

    /// The document in `file` has a password: its items go, under these keys and any other they were put
    /// under. Those of another file that's still there stay, whatever id it has.
    public func remove(_ keys: [String], of file: URL) {
        func isAnothers(_ key: String) -> Bool {
            guard let other = filed[key] else { return false }
            return Places.exists(other) && !Places.same(other, file)
        }
        let its = Set(keys).union(filed.filter { Places.same($0.value, file) }.keys).filter { !isAnothers($0) }
        guard !its.isEmpty else { return }
        for key in its { filed[key] = nil }
        _ = note(Array(its))
        delete(its.sorted()) {}
    }

    private func note(_ keys: [String]) -> Int {
        count += 1
        for key in keys { requests[key] = count }
        return count
    }

    /// Of the files whose items were ever put in Spotlight, by key, those that have a password now: it may
    /// have been set by an earlier version, on another device, or in a file that isn't open.
    public nonisolated static func sealed(
        among bookmarks: [String: Data], resolve: (Data) -> URL? = SearchItems.resolve
    ) -> [String: URL] {
        bookmarks.compactMapValues { bookmark in
            guard let url = resolve(bookmark) else { return nil }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return PackageCrypto.isEncrypted(at: url) ? url : nil
        }
    }

    /// Removes the items of those `sealed` finds. `scan` reads the files, off the main actor; a file whose items
    /// were put there or removed meanwhile is left alone, since what was found is from before that.
    public func removeSealed(
        among bookmarks: [String: Data],
        scan: @escaping @Sendable ([String: Data]) async -> [String: URL] = { SearchItems.sealed(among: $0) }
    ) async {
        let start = count
        let sealed = await Task.detached(priority: .utility) { await scan(bookmarks) }.value
        for (key, file) in sealed {
            let its = [key] + filed.filter { Places.same($0.value, file) }.keys
            if its.allSatisfy({ requests[$0, default: 0] <= start }) { remove([key], of: file) }
        }
    }

    public nonisolated static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI, .withoutMounting]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        return try? URL(
            resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

extension SessionFile {
    /// Whether the document has a password, or its file still has one.
    public static func isSealed(_ store: DocumentStore) -> Bool {
        store.fileSeal.isWithheld || store.fileSeal.key != nil || store.fileSeal.sealingKey != nil
    }

    /// The document was opened, saved, or given or rid of a password: its topics are in Spotlight while it has
    /// none (D117). `isOn`: Settings › Integrations › Spotlight. `locked`: it waits for its password. `key`: what
    /// its items are filed under, if not under its id (the iPad files them by place). `items`: makes them, and
    /// returns what puts them in Spotlight.
    public static func index(
        _ store: DocumentStore, at url: URL, isOn: Bool, locked: Bool, in search: SearchItems, key: String? = nil,
        center: CollabCenter? = nil, items: @MainActor (_ key: String, _ old: String?) -> @MainActor () -> Void
    ) {
        if locked || isSealed(store) {
            let center = center ?? store.center ?? .shared
            return search.remove(key.map { [$0] } ?? earlierKeys(store, at: url, center: center), of: url)
        }
        guard isOn else { return }
        if key == nil, searchKeys(store, at: url) == nil {
            store.updateDocument { $0.manifestExtra["documentID"] = .string(UUID().uuidString) }
        }
        let keys: (key: String, old: String?)? = if let key { (key, nil) } else { searchKeys(store, at: url) }
        guard let keys else { return }
        search.replace(keys.key, old: keys.old, of: url, add: items(keys.key, keys.old))
    }

    /// What the document's items may be under from before it had a password. Locked, it can't say which
    /// document it is, but this device noted which was at its place (`Places`).
    private static func earlierKeys(_ store: DocumentStore, at url: URL, center: CollabCenter) -> [String] {
        let places = center.places
        var ids = places.ids(at: url)
        if let own = searchKeys(store, at: url)?.key { ids.append(own) }
        // Those it had here before, which no document has now.
        if let new = store.newID, new.kind == .follows { ids.append(new.source) }
        return [searchKey(unsavedAt: url)] + ids + ids.flatMap { places[$0]?.earlier ?? [] }
    }
}
