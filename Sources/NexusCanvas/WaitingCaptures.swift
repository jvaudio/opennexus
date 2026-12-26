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
    }

    private func key(making: Bool) -> SymmetricKey? {
        switch secrets.lookUp(Self.account) {
        case .found(let data): return data.count == 32 ? SymmetricKey(data: data) : nil
        case .failed: return nil
        case .missing:
            guard making else { return nil }
            let key = SymmetricKey(size: .bits256)
            return secrets.storeSecret(key.withUnsafeBytes { Data($0) }, Self.account) ? key : nil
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

    /// Those for the map at `path`, or with one of `marks`, oldest first. They stay until `remove`.
    func waiting(path: String?, marks: Set<String>) -> [Waiting] {
        let files = files
        // The Keychain isn't asked when nothing waits.
        guard !files.isEmpty, let key = key(making: false) else { return [] }
        return files.compactMap { url -> Waiting? in
            guard let sealed = try? Data(contentsOf: url), let box = try? AES.GCM.SealedBox(combined: sealed),
                let data = try? AES.GCM.open(box, using: key)
            else { return nil }
            return try? JSONDecoder().decode(Waiting.self, from: data)
        }
        .filter { $0.path == path || !$0.marks.isDisjoint(with: marks) }
        .sorted { $0.date < $1.date }
    }

    func remove(_ w: Waiting) { try? FileManager.default.removeItem(at: file(w)) }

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

    /// A map of its own for a capture that went nowhere else, so it isn't lost.
    @MainActor
    public static func newMap(_ items: [CaptureComposer.Item], image: Data? = nil) -> DocumentModel {
        let title = Loc.t("Capture")
        let store = DocumentStore(model: DocumentModel(canvases: [Canvas(id: "c1", title: title, rootText: title)]))
        _ = add(items, image: image, to: store)
        return store.model
    }

    /// The map in `store` was opened with its password: what waited for it goes in. Only into one that
    /// has a password: a plain file in an encrypted one's place doesn't get it (as in D877).
    @MainActor
    func landWaiting(in store: DocumentStore, at url: URL?) {
        guard !store.isLocked, let key = store.fileSeal.key else { return }
        let marks = FileIdentity.marks(manifest: store.model.manifestExtra, encryption: key.info)
        var added = 0
        for w in waiting(path: url.map(Self.path), marks: marks) {
            let items = w.topics.map {
                CaptureComposer.Item(text: $0.text, note: $0.note, link: $0.link, children: $0.children)
            }
            guard Self.add(items, image: w.image, to: store) else { continue }
            remove(w)
            added += 1
        }
        guard added > 0 else { return }
        store.onNeedsSave?()
        store.say(Loc.n("Added %lld capture that waited", "Added %lld captures that waited", added))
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
