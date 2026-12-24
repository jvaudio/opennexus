import Foundation
import NexusCanvas
import NexusCore
import NexusFormat
import NexusInterchange
import NexusScene

/// Reading and writing maps on disk for the CLI and the MCP server. Every access is
/// coordinated (`NSFileCoordinator`), so a document open in OpenNexus notices the
/// change at once and takes it as one undoable edit.
public enum MapFiles {
    public static let extensions = ["nexus", "nexusjson"]

    public static func isMap(_ url: URL) -> Bool { extensions.contains(url.pathExtension.lowercased()) }

    public struct FileError: Error, CustomStringConvertible {
        public var description: String
        public init(_ d: String) { description = d }
    }

    public static func read(_ url: URL) throws -> DocumentModel {
        var result: Result<DocumentModel, any Error> = .failure(FileError("Couldn't read \(url.lastPathComponent)."))
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            result = Result {
                if u.pathExtension.lowercased() == "nexusjson" {
                    return try DocumentJSON.parse(Data(contentsOf: u), name: u.lastPathComponent)
                }
                return try NexusPackage.read(from: u)
            }
        }
        if let coordError { throw coordError }
        return try result.get()
    }

    /// Writes `doc`, replacing the file. Packages get a fresh `preview.png` and viewer copy
    /// (never for encrypted documents, which agents can't open anyway); `prefs` are the
    /// app's Files settings, as the app would save.
    @MainActor
    public static func write(_ doc: DocumentModel, to url: URL, prefs: Preferences = .shared) throws {
        let isJSON = url.pathExtension.lowercased() == "nexusjson"
        let wrapper: FileWrapper
        if isJSON {
            wrapper = FileWrapper(regularFileWithContents: Data(ViewerCopy.json(doc, pretty: true, prefs: prefs).utf8))
        } else {
            var files = NexusPackage.files(for: doc)
            if let png = HeadlessExport.previewPNG(doc) { files[NexusPackage.previewName] = png }
            ViewerCopy.add(to: &files, doc, prefs: prefs)
            wrapper = NexusPackage.directoryWrapper(from: files)
        }
        var failure: (any Error)?
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
            do { try wrapper.write(to: u, options: [.atomic], originalContentsURL: nil) } catch { failure = error }
        }
        if let coordError { throw coordError }
        if let failure { throw failure }
    }

    /// Writes exported bytes (coordinated too: the target may be open elsewhere).
    public static func write(_ data: Data, to url: URL) throws {
        var failure: (any Error)?
        var coordError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordError) { u in
            do { try data.write(to: u, options: .atomic) } catch { failure = error }
        }
        if let coordError { throw coordError }
        if let failure { throw failure }
    }
}

/// Moves a finished temporary file, or a `.nexus` package (a folder), to a target beside it,
/// never replacing what's there (OPN-66, OPN-285). One rename does it, which fails if the
/// target exists (`renamex_np` with `RENAME_EXCL`), so a file that appears at the last instant
/// is kept (OPN-295). APFS and HFS+ have that rename. On a volume without it, the move is
/// `FileManager.moveItem`'s check and then a rename, which is not atomic: a file that appears
/// between the two is replaced (D728).
struct NewFileMover {
    /// Something is already at the target; it's untouched.
    struct Exists: Error {}

    /// Called with the target in the instant before the rename, so a test can put a file there.
    var beforeRename: (URL) -> Void = { _ in }
    /// Returns 0 or an errno. A test stands in for a volume without the exclusive rename.
    var rename: (URL, URL) -> Int32 = NewFileMover.exclusiveRename

    func move(_ temp: URL, to target: URL) throws {
        beforeRename(target)
        switch rename(temp, target) {
        case 0: return
        case EEXIST: throw Exists()
        case ENOTSUP, EINVAL:
            do { try FileManager.default.moveItem(at: temp, to: target) } catch CocoaError.fileWriteFileExists {
                throw Exists()
            }
        case let code: throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// A file `write` couldn't put in place, and why (`Exists` when one is there).
    struct Blocked: Error {
        var url: URL
        var error: any Error
    }

    /// Writes new files, all or none, never replacing one: each is written beside its target,
    /// then moved in. If any can't be, the ones already moved in are removed.
    func write(_ files: [(url: URL, data: Data)]) throws {
        let fm = FileManager.default
        var temps: [URL] = []
        var placed: [URL] = []
        defer { for t in temps { try? fm.removeItem(at: t) } }
        for file in files {
            let temp = file.url.deletingLastPathComponent().appending(
                path: ".\(UUID().uuidString).\(file.url.pathExtension)")
            temps.append(temp)
            try MapFiles.write(file.data, to: temp)
        }
        for (file, temp) in zip(files, temps) {
            do {
                try move(temp, to: file.url)
                placed.append(file.url)
            } catch {
                for p in placed { try? fm.removeItem(at: p) }
                throw Blocked(url: file.url, error: error)
            }
        }
    }

    /// Renames a file or a folder in one step that fails with `EEXIST` if `to` exists.
    static func exclusiveRename(_ from: URL, _ to: URL) -> Int32 {
        from.withUnsafeFileSystemRepresentation { old in
            to.withUnsafeFileSystemRepresentation { new in
                guard let old, let new else { return ENOENT }
                return renamex_np(old, new, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }
        }
    }
}

/// The folders an agent may use (Settings › Integrations › Allowed folders). Paths are
/// resolved (symlinks, `..`, `~`) before they're compared, component by component, so
/// `/Maps-private` is not inside `/Maps` and a link out of a folder doesn't escape it.
public struct FolderScope: Sendable {
    public let roots: [URL]

    public init(_ paths: [String]) {
        roots = paths.filter { !$0.isEmpty }.map {
            Self.resolve(URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath))
        }
    }

    /// Resolves through the deepest existing ancestor, so not-yet-created outputs work.
    static func resolve(_ url: URL) -> URL {
        let std = url.standardizedFileURL
        var existing = std
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var out = existing.resolvingSymlinksInPath()
        for r in rest { out.append(path: r) }
        return out.standardizedFileURL
    }

    public func contains(_ url: URL) -> Bool {
        let t = Self.resolve(url).pathComponents
        return roots.contains { r in
            let rc = r.pathComponents
            return t.count >= rc.count && Array(t.prefix(rc.count)) == rc
        }
    }

    /// A path from an agent: absolute, `~`, or relative to the first allowed folder.
    public func url(for path: String) -> URL? {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return URL(fileURLWithPath: expanded) }
        return roots.first.map { $0.appending(path: expanded) }
    }

    /// Every map in the allowed folders (packages aren't descended into), newest first.
    public func maps(limit: Int = 500) -> [URL] {
        var out: [URL] = []
        let fm = FileManager.default
        for root in roots {
            guard
                let e = fm.enumerator(
                    at: root, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles])
            else { continue }
            for case let u as URL in e {
                if MapFiles.isMap(u) {
                    out.append(u)
                    e.skipDescendants()
                    if out.count >= limit { break }
                }
            }
        }
        func date(_ u: URL) -> Date {
            (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return out.sorted { date($0) > date($1) }
    }
}
