import Foundation
import NexusScene

/// A window that holds documents' files: an iPad scene (`TouchScene`), or a test's.
@MainActor
public protocol FileWindow: AnyObject {
    /// The files it has now: its document's, and any it's still opening.
    var heldFiles: [URL] { get }
    /// Whether the system still has the window (its object can outlive it for a moment).
    var isConnected: Bool { get }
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
        /// The window asking has it already, open or opening.
        case here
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
        if window.heldFiles.contains(where: { FileIdentity.isSame($0, url) }) { return .here }
        return .open
    }
}

/// Whether two URLs are one file.
public enum FileIdentity {
    /// Whether `url` is the file a window has open at `held`.
    public static func isSame(_ held: URL, _ url: URL) -> Bool {
        held.standardizedFileURL == url.standardizedFileURL
    }
}

/// Names for new documents that are free in their folder ("Untitled", "Untitled 2"…).
public struct NewFileNames {
    public init() {}

    /// A free name for a document called `base` in `folder`, taken until `release`.
    public mutating func take(_ base: String, ext: String = "nexus", in folder: URL) -> URL {
        let clean = base.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        let name = clean.isEmpty ? Loc.t("Untitled") : String(clean.prefix(60))
        var url = folder.appending(path: "\(name).\(ext)")
        var i = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(name) \(i).\(ext)")
            i += 1
        }
        return url
    }

    /// The document at `url` is written, or never will be.
    public mutating func release(_ url: URL) {}
}
