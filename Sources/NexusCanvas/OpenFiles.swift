import Foundation
import NexusCore
import NexusFormat
import NexusScene

/// A window that holds documents' files: an iPad scene (`TouchScene`), or a test's.
@MainActor
public protocol FileWindow: AnyObject {
    /// The files it has now: its document's, and any it's still opening.
    var heldFiles: [URL] { get }
    /// Whether the system still has the window (its object can outlive it for a moment).
    var isConnected: Bool { get }
    /// What tells `held`'s document from others once its file has been renamed
    /// (`FileIdentity.marks`); empty while it's still opening.
    func marks(of held: URL) -> Set<String>
    /// The system has let the window go: save and close what it has. Each file stops being held
    /// once its closing has started.
    func letGo()
}

/// Which window has which file (OPN-305). Every iPad window saves its own document, so a file
/// open in two of them would be saved by both, each undoing the other's edits. A window asks
/// here before it opens a file; one that another window has is brought forward there instead
/// (D731). The windows' files are read as they are at that moment, so a file moved or renamed
/// while it's open is still found. It's here rather than in NexusTouch so the package tests
/// reach it on the Mac.
@MainActor
public final class OpenFiles<Window: FileWindow> {
    public enum Answer {
        /// No window has the file: open it.
        case open
        /// The window asking has it already, open or opening. `sure` is false when the files
        /// couldn't be compared and only their names agree, so the person has to be told.
        case here(sure: Bool)
        /// Another window has it: bring that one forward.
        case elsewhere(Window)
    }

    private struct Entry { weak var window: Window? }
    private var entries: [Entry] = []

    public init() {}

    public func add(_ window: Window) {
        entries.removeAll { $0.window == nil || $0.window === window }
        entries.append(Entry(window: window))
    }

    /// Whether `window` may open `url`, or which window has it.
    public func ask(_ url: URL, from window: Window) -> Answer {
        // One the system has let go, though its word hasn't come yet: closed now, before anyone
        // else has its file.
        for w in entries.compactMap(\.window) where w !== window && !w.isConnected { windowGone(w) }
        switch held(by: window, url).answer {
        case .same: return .here(sure: true)
        case .sameName: return .here(sure: false)
        case .different: break
        }
        return holder(of: url, except: window).map(Answer.elsewhere) ?? .open
    }

    /// The window other than `window` that has `url`. `marks`: the file's own, when it has been
    /// read already.
    public func holder(of url: URL, marks: Set<String>? = nil, except window: Window) -> Window? {
        entries.compactMap(\.window).first {
            $0 !== window && $0.isConnected && held(by: $0, url, marks: marks).answer != .different
        }
    }

    /// Which of the files `window` has is `url`: the one on its screen, or one that waits to be shown there.
    public func file(_ url: URL, marks: Set<String>? = nil, heldBy window: Window) -> URL? {
        held(by: window, url, marks: marks).file
    }

    /// The system has let `window` go (its scene disconnected). Its document is saved and closed
    /// first, and only then is its file free for another window (D784). A window that comes back
    /// is added again.
    public func windowGone(_ window: Window) {
        guard entries.contains(where: { $0.window === window }) else { return }
        window.letGo()
        entries.removeAll { $0.window == nil || $0.window === window }
    }

    private func held(by window: Window, _ url: URL, marks: Set<String>? = nil)
        -> (answer: FileIdentity.Answer, file: URL?)
    {
        var best: (answer: FileIdentity.Answer, file: URL?) = (.different, nil)
        for file in window.heldFiles {
            switch FileIdentity.compare(file, url, marks: window.marks(of: file), found: marks) {
            case .same: return (.same, file)
            case .sameName: best = (.sameName, file)
            case .different: break
            }
        }
        return best
    }
}

/// Whether two URLs are one file, for a window that has one of them open (D731).
public enum FileIdentity {
    /// What a document's files say about which document it is, wherever it lies: its own id,
    /// and an encrypted one's salt, since its id is sealed.
    public static func marks(_ files: [String: Data]) -> Set<String> {
        let manifest = files["manifest.json"].flatMap { try? CanonicalJSON.parse($0) }?.objectValue
        return marks(manifest: manifest ?? [:], encryption: PackageCrypto.info(files))
    }

    /// The same for a document in memory.
    public static func marks(manifest: [String: JSONValue], encryption: PackageCrypto.Info?) -> Set<String> {
        var out: Set<String> = []
        if case .string(let id)? = manifest["documentID"] { out.insert("id:" + id) }
        if let encryption { out.insert("salt:" + encryption.salt.base64EncodedString()) }
        return out
    }

    /// The marks of the document at `url`; none when it can't be read, or is still in iCloud
    /// (reading it would wait for the download).
    static func marks(at url: URL) -> Set<String> {
        guard !CloudDownload.isPending(url) else { return [] }
        if url.pathExtension.lowercased() == "nexusjson" {
            guard let data = try? Data(contentsOf: url), let o = try? CanonicalJSON.parse(data).objectValue else {
                return []
            }
            return marks(manifest: o["manifest"]?.objectValue ?? [:], encryption: nil)
        }
        guard let manifest = try? Data(contentsOf: url.appending(path: "manifest.json")) else { return [] }
        return marks(["manifest.json": manifest])
    }

    public enum Answer: Sendable {
        case same, different
        /// They can't be compared, and their names agree.
        case sameName
    }

    /// Whether `url` is the file a window has open at `held`: by identity, as live sessions tell
    /// their file (`CollabCenter.match`), whatever the paths' spelling. Both are compared inside
    /// their security-scoped access, without which a file outside the app's folder has no
    /// identity to read.
    public static func isSame(_ held: URL, _ url: URL) -> Bool { compare(held, url) != .different }

    /// The same, and whether only the names could say so. `marks`: the open document's, which
    /// find its file after a rename the window hasn't heard of (D784). `found`: `url`'s, when
    /// it has been read already. They count only once nothing is left at `held`: a copy made in
    /// Files has the original's id, and with both in place they're two files.
    public static func compare(
        _ held: URL, _ url: URL, marks: Set<String> = [], found: Set<String>? = nil
    ) -> Answer {
        let accessed = [held, url].filter { $0.startAccessingSecurityScopedResource() }
        defer { for u in accessed { u.stopAccessingSecurityScopedResource() } }
        // A save replaces the package, and with it the identity a URL may have cached.
        var (a, b) = (held, url)
        a.removeAllCachedResourceValues()
        b.removeAllCachedResourceValues()
        let byName: Answer =
            a.lastPathComponent.caseInsensitiveCompare(b.lastPathComponent) == .orderedSame ? .sameName : .different
        switch CollabCenter.match(a, b) {
        case .different: return .different
        case .same:
            // `match` also says so when the first file can't be found, which for a session means
            // it moved. Here it was renamed or deleted, and the document's own marks say which.
            if path(a) == path(b) { return .same }
            switch presence(a) {
            case .there: return .same
            case .gone:
                guard !marks.isEmpty else { return .different }
                let found = found ?? Self.marks(at: b)
                if found.isEmpty { return byName }
                return found.isDisjoint(with: marks) ? .different : .same
            case .unknown: return byName
            }
        // Nothing to compare: a second window would lose edits, so the name decides.
        case .unknown: return byName
        }
    }

    private enum Presence { case there, gone, unknown }

    private static func presence(_ url: URL) -> Presence {
        do {
            return try url.checkResourceIsReachable() ? .there : .unknown
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .gone
        } catch {
            return .unknown
        }
    }

    private static func path(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    }
}

/// Names for new documents that are free in their folder ("Untitled", "Untitled 2"…).
/// A name is taken from when it's given out, not from when its file is written, so two windows
/// importing at once never make one file between them (OPN-305).
public struct NewFileNames {
    private var taken: Set<String> = []

    public init() {}

    /// A free name for a document called `base` in `folder`, taken until `release`.
    public mutating func take(_ base: String, ext: String = "nexus", in folder: URL) -> URL {
        let clean = base.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let name = clean.isEmpty ? Loc.t("Untitled") : String(clean.prefix(60))
        var url = folder.appending(path: "\(name).\(ext)")
        var i = 2
        while taken.contains(Self.key(url)) || FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(name) \(i).\(ext)")
            i += 1
        }
        taken.insert(Self.key(url))
        return url
    }

    /// The document at `url` is written, or never will be.
    public mutating func release(_ url: URL) { taken.remove(Self.key(url)) }

    /// Letter case doesn't tell files apart everywhere the folder may sync to.
    private static func key(_ url: URL) -> String { url.standardizedFileURL.path.lowercased() }
}
