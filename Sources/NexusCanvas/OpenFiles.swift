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
        if holds(window, url) { return .here(sure: true) }
        return holder(of: url, except: window).map(Answer.elsewhere) ?? .open
    }

    /// The window other than `window` that has `url`. `marks`: the file's own, when it has been
    /// read already.
    public func holder(of url: URL, marks: Set<String>? = nil, except window: Window) -> Window? {
        entries.compactMap(\.window).first { $0 !== window && $0.isConnected && self.holds($0, url) }
    }

    /// The system has let `window` go (its scene disconnected).
    public func windowGone(_ window: Window) {
        entries.removeAll { $0.window == nil || $0.window === window }
    }

    private func holds(_ window: Window, _ url: URL) -> Bool {
        window.heldFiles.contains { FileIdentity.isSame($0, url) }
    }
}

/// Whether two URLs are one file, for a window that has one of them open (D731).
public enum FileIdentity {
    /// What a document's files say about which document it is, wherever it lies: its own id,
    /// and an encrypted one's salt, since its id is sealed.
    public static func marks(_ files: [String: Data]) -> Set<String> { [] }

    /// The same for a document in memory.
    public static func marks(manifest: [String: JSONValue], encryption: PackageCrypto.Info?) -> Set<String> { [] }

    /// Whether `url` is the file a window has open at `held`: by identity, as live sessions tell
    /// their file (`CollabCenter.match`), whatever the paths' spelling. Both are compared inside
    /// their security-scoped access, without which a file outside the app's folder has no
    /// identity to read.
    public static func isSame(_ held: URL, _ url: URL) -> Bool {
        let accessed = [held, url].filter { $0.startAccessingSecurityScopedResource() }
        defer { for u in accessed { u.stopAccessingSecurityScopedResource() } }
        // A save replaces the package, and with it the identity a URL may have cached.
        var (a, b) = (held, url)
        a.removeAllCachedResourceValues()
        b.removeAllCachedResourceValues()
        let sameName = a.lastPathComponent.caseInsensitiveCompare(b.lastPathComponent) == .orderedSame
        switch CollabCenter.match(a, b) {
        case .different: return false
        case .same:
            // `match` also says so when the first file can't be found, which for a session means
            // it moved. An open document follows its file, so here it was deleted, and only its
            // own path is still its own.
            if path(a) == path(b) { return true }
            switch presence(a) {
            case .there: return true
            case .gone: return false
            case .unknown: return sameName
            }
        // Nothing to compare: a second window would lose edits, so the name decides.
        case .unknown: return sameName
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
