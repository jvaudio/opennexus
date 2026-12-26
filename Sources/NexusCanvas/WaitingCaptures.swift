import CryptoKit
import Foundation
import ImageIO
import NexusCore
import NexusFormat
import NexusScene

/// What became of a capture.
public enum CaptureLanding: Equatable, Sendable {
    case added
    /// The map is locked: it's kept, and added once the map's password opens it.
    case waits
    /// It isn't in the map, and isn't kept.
    case refused

    /// What the person is told of a capture for the map called `name`; nil when it's in.
    public func line(_ name: String) -> String? {
        switch self {
        case .added: nil
        case .waits: Loc.f("“%@” is locked. This is added once you open it with its password.", name)
        case .refused: Loc.f("This couldn’t be added to “%@”.", name)
        }
    }
}

/// Where a capture goes that couldn't be added and isn't kept, so that it isn't lost.
public enum CaptureHome: Equatable, Sendable {
    /// Back to the person, as text for Quick Capture's field: it may be meant for an encrypted map, so it
    /// isn't written anywhere.
    case field(String)
    /// A picture has no field to go back to: a map of its own, and what the person is told, which says that
    /// it has no password.
    case map(DocumentModel, String)
}

/// Captures for maps that are locked, until their password opens them (OPN-507). They're for an
/// encrypted map, so they don't lie in the clear meanwhile: each is a file sealed with a key that is in
/// this device's Keychain only.
public struct WaitingCaptures: Sendable {
    /// The app's; tests have their own.
    @TaskLocal public static var current = WaitingCaptures(
        folder: URL.applicationSupportDirectory.appending(path: "OpenNexus/Waiting Captures"),
        secrets: KeychainSecrets(
            service: "org.opennexus.waiting-captures", label: "OpenNexus waiting captures", thisDeviceOnly: true))

    private let folder: URL
    private let secrets: any SecretStore
    private static let account = "key"

    init(folder: URL, secrets: any SecretStore) {
        self.folder = folder
        self.secrets = secrets
    }

    struct Topic: Codable, Equatable, Sendable {
        var text: String
        var note: String?
        var link: String?
        var children: [String]
    }

    struct Waiting: Codable, Equatable, Sendable {
        var id = UUID().uuidString
        var date = Date()
        /// The map: where it lies, and what its files say of which one it is (`FileIdentity.marks`).
        var path: String
        var marks: Set<String>
        var topics: [Topic]
        var image: Data?

        var items: [CaptureComposer.Item] {
            topics.map { .init(text: $0.text, note: $0.note, link: $0.link, children: $0.children) }
        }

        /// All of what was captured, to read or to take back.
        var text: String { WaitingCaptures.text(items) }
    }

    private func key(making: Bool) -> SymmetricKey? {
        switch secrets.lookUp(Self.account) {
        case .found(let data): return data.count == 32 ? SymmetricKey(data: data) : nil
        case .failed: return nil
        case .missing:
            guard making else { return nil }
            _ = secrets.addSecret(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }, Self.account)
            // Another copy of the app may have made one first: the one that's there opens what either keeps.
            return self.key(making: false)
        }
    }

    private var files: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "capture" }
    }

    private func file(_ w: Waiting) -> URL { folder.appending(path: w.id + ".capture") }

    /// Whether it's kept.
    func keep(_ w: Waiting) -> Bool {
        guard let key = key(making: true), let data = try? JSONEncoder().encode(w),
            let sealed = try? AES.GCM.seal(data, using: key).combined
        else { return false }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try sealed.write(to: file(w), options: .atomic)
            return true
        } catch { return false }
    }

    /// What waits, as far as it can be told.
    struct Found {
        /// Those for the map at this place with this encryption, oldest first.
        var sure: [Waiting] = []
        /// Those of which only one of the two is this map's: a copy of it has its encryption, and another
        /// map can lie in its place. The person says.
        var unsure: [Waiting] = []
        /// Some can't be opened now. Whose they are isn't known.
        var unreadable = false
    }

    func find(path: String?, marks: Set<String>) -> Found {
        let files = files
        var found = Found()
        // The Keychain isn't asked when nothing waits.
        guard !files.isEmpty else { return found }
        guard let key = key(making: false) else {
            found.unreadable = true
            return found
        }
        var all: [Waiting] = []
        for url in files {
            guard let sealed = try? Data(contentsOf: url), let box = try? AES.GCM.SealedBox(combined: sealed),
                let data = try? AES.GCM.open(box, using: key),
                let w = try? JSONDecoder().decode(Waiting.self, from: data)
            else {
                found.unreadable = true
                continue
            }
            all.append(w)
        }
        for w in all.sorted(by: { $0.date < $1.date }) {
            switch (w.path == path, !w.marks.isDisjoint(with: marks)) {
            case (true, true): found.sure.append(w)
            case (false, false): break
            default: found.unsure.append(w)
            }
        }
        return found
    }

    private func isKept(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: id + ".capture").path(percentEncoded: false))
    }

    func remove(_ w: Waiting) { remove(w.id) }
    private func remove(_ id: String) {
        try? FileManager.default.removeItem(at: folder.appending(path: id + ".capture"))
    }

    // MARK: Landing

    static func path(_ url: URL) -> String { url.resolvingSymlinksInPath().path(percentEncoded: false) }

    /// Puts a capture into the map in `store`, which lies at `url`, as one undo step under its first
    /// canvas's central topic. A locked one takes nothing: it's kept. `locked`: the files of a map that is.
    @MainActor
    public func land(
        _ items: [CaptureComposer.Item], image: Data? = nil, in store: DocumentStore, at url: URL,
        locked: [String: Data]? = nil
    ) -> CaptureLanding {
        guard store.isLocked || locked != nil else {
            return Self.add(items, image: image, to: store) ? .added : .refused
        }
        let w = Waiting(
            path: Self.path(url), marks: locked.map { FileIdentity.marks($0) } ?? [],
            topics: items.map { Topic(text: $0.text, note: $0.note, link: $0.link, children: $0.children) },
            image: image)
        return keep(w) ? .waits : .refused
    }

    /// All of what was captured but its picture, to read or to take back.
    static func text(_ items: [CaptureComposer.Item]) -> String {
        items.map { t in
            ([t.text] + t.children.map { "- " + $0 } + [t.note, t.link].compactMap { $0 }.filter { !$0.isEmpty })
                .joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Where a capture for the map called `name` goes that was refused.
    @MainActor
    public static func home(of items: [CaptureComposer.Item], image: Data?, for name: String) -> CaptureHome {
        guard let image else { return .field(text(items)) }
        return .map(
            newMap(items, image: image),
            Loc.f("This couldn’t be added to “%@”. It’s in a new map of its own, which has no password.", name))
    }

    /// A map of its own for a capture that went nowhere else.
    @MainActor
    static func newMap(_ items: [CaptureComposer.Item], image: Data? = nil) -> DocumentModel {
        let title = Loc.t("Capture")
        let store = DocumentStore(model: DocumentModel(canvases: [Canvas(id: "c1", title: title, rootText: title)]))
        _ = add(items, image: image, to: store)
        return store.model
    }

    /// The map in `store` was opened with its password: what waited for it goes in, and what may be for it
    /// is asked about. Only into one that has a password: a plain file in an encrypted one's place doesn't
    /// get it (as in D877). Each stays kept until a save that holds it is written (`saved`).
    @MainActor
    func landWaiting(in store: DocumentStore, at url: URL?) {
        guard !store.isLocked, let key = store.fileSeal.key else { return }
        let marks = FileIdentity.marks(manifest: store.model.manifestExtra, encryption: key.info)
        let found = find(path: url.map(Self.path), marks: marks)
        // Those the document has had before: a crash, or a lock, came between the save and the removal, or
        // before the save.
        let had = Self.landed(in: store)
        for w in found.sure + found.unsure where had.contains(w.id) && store.landedCaptures[w.id] == nil {
            // It was read from its file, which has it.
            remove(w)
        }
        let kept = had.filter { isKept($0) || store.landedCaptures[$0] != nil }
        if kept != had { Self.setLanded(kept, in: store) }
        var added = 0
        for w in found.sure where !had.contains(w.id) && put(w, in: store) { added += 1 }
        store.askedCaptures = found.unsure.filter { !had.contains($0.id) }.map { AskedCapture(waiting: $0, from: self) }
        var lines: [String] = []
        if added > 0 {
            store.needsSave()
            lines.append(Self.addedLine(added))
        }
        if found.unreadable {
            lines.append(
                Loc.t("Captures are waiting for a locked map and can’t be opened right now. They’re kept."))
        }
        if !lines.isEmpty { store.say(lines.joined(separator: " · ")) }
    }

    static func addedLine(_ n: Int) -> String {
        Loc.n("Added %lld capture that waited", "Added %lld captures that waited", n)
    }

    /// Adds it, and notes in the document that it has it, so it's never added twice.
    @MainActor
    func put(_ w: Waiting, in store: DocumentStore) -> Bool {
        guard Self.add(w.items, image: w.image, to: store) else { return false }
        Self.setLanded(Self.landed(in: store) + [w.id], in: store)
        store.landedCaptures[w.id] = LandedCapture(after: store.savesStarted, from: self)
        return true
    }

    /// The document's own file was written by that save: what it holds needn't wait any more.
    @MainActor
    static func saved(_ store: DocumentStore, _ ticket: SaveTicket) {
        for (id, landed) in store.landedCaptures where ticket.number > landed.after {
            landed.from.remove(id)
            store.landedCaptures[id] = nil
        }
    }

    /// The captures the document has been given that may still be kept, by id, in its manifest.
    private static let landedKey = "landedCaptures"

    @MainActor
    static func landed(in store: DocumentStore) -> [String] {
        guard case .array(let ids)? = store.model.manifestExtra[landedKey] else { return [] }
        return ids.compactMap { if case .string(let s) = $0 { s } else { nil } }
    }

    @MainActor
    private static func setLanded(_ ids: [String], in store: DocumentStore) {
        store.updateDocument { $0.manifestExtra[landedKey] = ids.isEmpty ? nil : .array(ids.map { .string($0) }) }
    }

    @MainActor
    private static func add(_ items: [CaptureComposer.Item], image: Data?, to store: DocumentStore) -> Bool {
        guard let canvas = store.model.orderedCanvases.first else { return false }
        var items = items
        if let image, !items.isEmpty {
            let name = CanvasController.storeAsset(image, ext: "png", in: store)
            let pixels = Self.size(image)
            let w = pixels.map { min($0.width, 200) }
            let h = pixels.map { $0.height * (w ?? 200) / max($0.width, 1) }
            items[0].image = AssetRef(asset: name, width: w, height: h)
        }
        guard let patch = CaptureComposer.patch(adding: items, to: canvas) else { return false }
        return store.commit(patch)
    }

    private static func size(_ image: Data) -> (width: Double, height: Double)? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
            let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        return (w, h)
    }
}

/// A capture that was put into a document, and what it was kept in until that is saved.
struct LandedCapture: Sendable {
    /// The saves started by then: a later one holds it.
    var after: Int
    var from: WaitingCaptures
}

/// A waiting capture that may be for the document that was opened: the person is asked.
struct AskedCapture: Sendable, Identifiable {
    var waiting: WaitingCaptures.Waiting
    var from: WaitingCaptures
    var id: String { waiting.id }

    enum Answer {
        case add, keepWaiting, takeBack
    }
}
