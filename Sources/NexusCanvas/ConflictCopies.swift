import CryptoKit
import Foundation
import NexusCore
import NexusFormat
import NexusInterchange
import NexusScene

/// Copies of a document that other apps' sync left behind (M45): iCloud Drive's conflict
/// versions (`NSFileVersion`) and the "conflicted copy" files of Dropbox, Syncthing, Google
/// Drive and OneDrive. Opening the document offers to merge them in, two ways, instead of
/// picking one.
public struct ConflictCopy: Equatable, Hashable, Sendable, Identifiable {
    public var url: URL
    /// "iCloud Drive", "Dropbox", "Syncthing", "Google Drive", "OneDrive".
    public var source: String
    /// The Mac or person the copy came from, when its name says.
    public var from: String?
    public var modified: Date?
    /// An iCloud version (resolved through `NSFileVersion`) rather than a file of its own.
    public var isVersion: Bool
    /// What the copy held when it was read to be merged (`ConflictCopies.digest`); nil until
    /// then (OPN-325).
    public var digest: String?

    public var id: URL { url }

    public init(url: URL, source: String, from: String? = nil, modified: Date? = nil, isVersion: Bool = false) {
        self.url = url
        self.source = source
        self.from = from
        self.modified = modified
        self.isVersion = isVersion
    }

    /// How the sheet names it: "Dropbox copy from Jerry", "iCloud Drive version from MacBook Air".
    public var label: String {
        from.map { Loc.f("%@ copy from %@", source, $0) } ?? Loc.f("%@ copy", source)
    }
}

/// Where iCloud keeps a document's conflict versions (a protocol, so tests can supply some).
public protocol ConflictVersions {
    func unresolved(_ url: URL) -> [ConflictCopy]
    /// Marks `versions` (conflict versions of `url` that were merged) resolved, and removes
    /// the versions once none is left unresolved; others stay iCloud's.
    func resolve(_ url: URL, versions: [URL])
}

public struct ICloudVersions: ConflictVersions {
    public init() {}

    public func unresolved(_ url: URL) -> [ConflictCopy] {
        (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).map {
            ConflictCopy(
                url: $0.url, source: Loc.t("iCloud Drive"), from: $0.localizedNameOfSavingComputer,
                modified: $0.modificationDate, isVersion: true)
        }
    }

    public func resolve(_ url: URL, versions: [URL]) {
        let all = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
        for v in all where versions.contains(v.url) { v.isResolved = true }
        if Self.removesOthers(unresolved: all.map(\.url), merged: versions) {
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
    }

    /// Whether the versions can be removed: every one unresolved now, listed again after
    /// merging, was merged. One not read, or one that arrived since, keeps every version where
    /// it is.
    public static func removesOthers(unresolved: [URL], merged: [URL]) -> Bool {
        unresolved.allSatisfy { merged.contains($0) }
    }
}

public enum ConflictCopies {
    /// Which sync app made `candidate` as a copy of `original` (file names with their
    /// extension), and who from; nil when it isn't one. `folder` is the path they're in:
    /// Google Drive's and OneDrive's patterns are only trusted in their own folders.
    public static func match(_ candidate: String, of original: String, folder: String = "") -> (
        source: String, from: String?
    )? {
        let ext = (original as NSString).pathExtension
        guard (candidate as NSString).pathExtension == ext, candidate != original else { return nil }
        let stem = NSRegularExpression.escapedPattern(for: (original as NSString).deletingPathExtension)
        let name = (candidate as NSString).deletingPathExtension
        func first(_ pattern: String) -> [String?]? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                let m = re.firstMatch(in: name, range: NSRange(name.startIndex..., in: name))
            else { return nil }
            return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: name).map { String(name[$0]) } }
        }
        // Dropbox (and Nextcloud): "Plan (Jerry's conflicted copy 2026-10-29).nexus".
        if let g = first("^\(stem) \\((?:(.+?)['’]s )?conflicted copy[^)]*\\)$") {
            return (folder.contains("Nextcloud") ? "Nextcloud" : "Dropbox", g[1])
        }
        // Syncthing: "Plan.sync-conflict-20261029-101112-ABCDEFG.nexus" (the last part is the device).
        if let g = first("^\(stem)\\.sync-conflict-\\d{8}-\\d{6}(?:-([A-Z0-9]{7}))?$") {
            return ("Syncthing", g[1])
        }
        // Google Drive: "Plan (1).nexus", only inside a Google Drive folder.
        if folder.contains("GoogleDrive") || folder.contains("Google Drive"), first("^\(stem) \\(\\d+\\)$") != nil {
            return ("Google Drive", nil)
        }
        // OneDrive: "Plan-MacBook-Air.nexus" (the device's name), only inside a OneDrive folder.
        if folder.contains("OneDrive"), let g = first("^\(stem)-([^ ]+)$") {
            return ("OneDrive", g[1])
        }
        return nil
    }

    /// The document's conflict copies: its iCloud versions and the matching files beside it.
    public static func find(for url: URL, versions: any ConflictVersions = ICloudVersions()) -> [ConflictCopy] {
        let folder = url.deletingLastPathComponent()
        let original = url.lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        let files = names.sorted().compactMap { n -> ConflictCopy? in
            guard let m = match(n, of: original, folder: folder.path(percentEncoded: false)) else { return nil }
            let u = folder.appending(path: n, directoryHint: .isDirectory)
            let date = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return ConflictCopy(url: u, source: m.source, from: m.from, modified: date)
        }
        return versions.unresolved(url) + files
    }

    /// Reads a copy as a document.
    public static func read(_ copy: ConflictCopy) throws -> DocumentModel {
        if copy.url.pathExtension.lowercased() == "nexusjson" {
            return try DocumentJSON.parse(Data(contentsOf: copy.url), name: copy.url.lastPathComponent)
        }
        return try NexusPackage.read(from: copy.url)
    }

    /// The iPad's Resolve Conflicts (M45): each of iCloud's conflict versions of the document
    /// at `url` that `read` can read is merged into `store` three ways against `base`, both
    /// sides of a clash kept (this copy's in place, the version's beside it). Only those are
    /// resolved, against a fresh list (`ConflictVersions.resolve`), so a version that can't be
    /// read, or that arrives meanwhile, stays offered (OPN-302). `focus`: the canvas in view,
    /// which stays in view (D882). Returns the clashes. A read-only document (OPN-297) takes
    /// none, so none is resolved: each would be read over the one before and never saved. Nor
    /// is a version that brings a canvas whose type didn't load merged, which would make the
    /// document read-only: it stays iCloud's, and `unloaded` hears of it. Nor is one whose
    /// merge did so (node ids renamed in a merge can change a canvas's type) resolved, or any
    /// after it, which would be read over it, or any before it: what they brought is never
    /// saved either.
    @MainActor
    public static func mergeVersions(
        of url: URL, into store: DocumentStore, base: DocumentModel, focus: CanvasID? = nil,
        versions: any ConflictVersions = ICloudVersions(), read: (URL) -> DocumentModel?,
        unloaded: (ConflictCopy) -> Void = { _ in }
    ) -> [String] {
        guard store.readOnlyMessage == nil else { return [] }
        var conflicts: [String] = []
        var merged: [ConflictCopy] = []
        var stopped = false
        for v in versions.unresolved(url) where v.isVersion {
            if stopped {
                unloaded(v)
                continue
            }
            // Unreadable: left for iCloud, not resolved away.
            guard let m = read(v.url) else { continue }
            guard DiagramKit.unloadedTypes(in: m).isEmpty else {
                unloaded(v)
                continue
            }
            conflicts += store.mergeExternal(
                m, base: base, focus: focus ?? store.model.canvasOrder.first ?? "c1",
                keepBoth: Loc.t("iCloud version"))
            guard store.readOnlyMessage == nil else {
                stopped = true
                unloaded(v)
                continue
            }
            // The version goes, so its lock and its chats are taken here, whatever both came from (D937).
            if m.aiLocalOnly { store.lockCopy() }
            SessionFile.takeChats(store, from: m)
            merged.append(v)
        }
        if stopped {
            merged.forEach(unloaded)
        } else if !merged.isEmpty {
            versions.resolve(url, versions: merged.map(\.url))
        }
        return conflicts
    }

    /// Where a merged copy goes.
    public static func moveToTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    /// After merging: the iCloud versions merged are resolved, and the copies merged go to
    /// the Trash. Pass only what was read and merged (OPN-63). Returns the copies that couldn't
    /// be moved there (OPN-301).
    @discardableResult
    public static func finish(
        _ copies: [ConflictCopy], of url: URL, versions: any ConflictVersions = ICloudVersions(),
        trash: (URL) throws -> Void = ConflictCopies.moveToTrash
    ) -> [ConflictCopy] {
        let merged = copies.filter(\.isVersion).map(\.url)
        if !merged.isEmpty { versions.resolve(url, versions: merged) }
        return copies.filter { c in
            guard !c.isVersion else { return false }
            do {
                try trash(c.url)
                return false
            } catch {
                return true
            }
        }
    }

    /// Copies merged that couldn't be moved to the Trash (OPN-301), by path, with a digest of
    /// what each held when it was merged: hidden until the file itself changes (OPN-325), not
    /// by its date, which a sync app may carry over. Kept in the app's settings, as
    /// `files.mergedCopies`: copies gone since are dropped, and at most `mergedLimit` are kept,
    /// the newest.
    static let mergedKey = "files.mergedCopies"
    static let mergedLimit = 200

    struct Merged: Codable, Equatable {
        var digest: String
        /// When it was remembered (seconds since 1970), to keep the newest.
        var at: Double
    }

    static func key(_ c: ConflictCopy) -> String {
        (c.url.path(percentEncoded: false) as NSString).standardizingPath
    }

    /// A digest of the copy's bytes: the file's, or a package's files by name.
    public static func digest(_ url: URL) -> String? {
        var hash = SHA256()
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            guard let w = try? FileWrapper(url: url, options: [.immediate]) else { return nil }
            for (name, data) in NexusPackage.flatten(w).sorted(by: { $0.key < $1.key }) {
                hash.update(data: Data(name.utf8))
                hash.update(data: Data([0]))
                hash.update(data: data)
            }
        } else {
            guard let data = try? Data(contentsOf: url) else { return nil }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @MainActor
    static func merged(_ prefs: Preferences) -> [String: Merged] {
        prefs.data(mergedKey).flatMap { try? JSONDecoder().decode([String: Merged].self, from: $0) } ?? [:]
    }

    @MainActor
    static func remember(_ copies: [ConflictCopy], in prefs: Preferences) {
        var kept = merged(prefs).filter { FileManager.default.fileExists(atPath: $0.key) }
        let now = Date().timeIntervalSince1970
        for c in copies where !c.isVersion {
            guard let d = c.digest ?? digest(c.url) else { continue }
            kept[key(c)] = Merged(digest: d, at: now)
        }
        if kept.count > mergedLimit {
            let newest = kept.sorted { $0.value.at > $1.value.at }.prefix(mergedLimit)
            kept = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        prefs.setData(mergedKey, try? JSONEncoder().encode(kept))
    }

    /// Whether `c` was merged before and its file hasn't changed since.
    static func wasMerged(
        _ c: ConflictCopy, in merged: [String: Merged], digest: (URL) -> String? = ConflictCopies.digest
    ) -> Bool {
        guard !c.isVersion, let m = merged[key(c)] else { return false }
        return digest(c.url) == m.digest
    }
}

/// Whether one copy's merge is still applied (OPN-325), told by this person's undo steps
/// since it was committed: each new step goes on top of it, Undo takes one off, Redo puts one
/// back. Below zero the merge itself is undone; a new edit then (which ends Redo) or reading
/// the document again means it can't come back.
struct MergeStep: Equatable {
    /// The merge changed nothing undoable (it only added assets, or nothing): it stays applied
    /// unless the document is read again.
    var noStep: Bool
    var level = 0
    var gone = false

    var applied: Bool { !gone && (noStep || level >= 0) }

    mutating func heard(_ kind: DocumentStore.ChangeKind?) {
        switch kind {
        case nil: gone = true
        case .done?:
            if !noStep, level < 0 { gone = true } else { level += 1 }
        case .undone?: level -= 1
        case .redone?: level += 1
        case .remote?: break
        }
    }
}

/// Copies merged in one document that couldn't be moved to the Trash, until a save has
/// written their merge (OPN-325). It hears the store's undo steps and saves, and lives as long
/// as the store does (the store's hooks hold it), not the window: the iPad lets go of its
/// window as soon as closing starts, before the close's save (round 3 of the review of #37,
/// i2).
@MainActor
final class MergedCopyBook {
    let prefs: Preferences
    /// Whether each merge, by its copy's file, is still applied.
    var steps: [URL: MergeStep] = [:]
    /// Copies merged that couldn't be moved to the Trash, not yet written.
    var unsaved: [URL: ConflictCopy] = [:]
    /// For each save under way, by its ticket: the copies whose merge its contents held.
    var beingSaved: [SaveTicket: [ConflictCopy]] = [:]

    init(store: DocumentStore, prefs: Preferences) {
        self.prefs = prefs
        store.observeSteps(self) { kind in
            for url in self.steps.keys { self.steps[url]?.heard(kind) }
        }
        store.onWillSaveFile = { ticket in self.saving(ticket) }
        store.onWroteFile = { ticket, ok in self.saved(ticket, ok: ok) }
    }

    /// The merge finished: copies moved to the Trash are done; the rest wait for a save.
    func finished(_ copies: [ConflictCopy], stayed: [ConflictCopy]) {
        for c in copies where !stayed.contains(c) { steps[c.url] = nil }
        for c in stayed { unsaved[c.url] = c }
    }

    /// A save's contents are being made: the copies whose merge they hold (still applied,
    /// whatever was edited or deleted since) go with that save. One whose merge was undone
    /// waits for a later save (it may be redone); one that can't come back (undone and then
    /// edited over, or the document read again) is forgotten, so it's offered again.
    func saving(_ ticket: SaveTicket) {
        var held: [ConflictCopy] = []
        for (url, copy) in unsaved {
            let step = steps[url] ?? MergeStep(noStep: false, gone: true)
            if step.applied {
                held.append(copy)
            } else if step.gone {
                unsaved[url] = nil
                steps[url] = nil
            }
        }
        beingSaved[ticket] = held
    }

    /// That save ended: if it wrote the file, the copies its contents held are remembered. A
    /// ticket from before this listened, or none, matches nothing and is ignored.
    func saved(_ ticket: SaveTicket, ok: Bool) {
        guard let held = beingSaved.removeValue(forKey: ticket), ok, !held.isEmpty else { return }
        for c in held {
            unsaved[c.url] = nil
            steps[c.url] = nil
        }
        ConflictCopies.remember(held, in: prefs)
    }
}

/// An iCloud Drive document that isn't on this Mac yet (M45): opening it from Home starts
/// the download, and its card says so until it's here.
public enum CloudDownload {
    public static func isPending(_ url: URL) -> Bool {
        var u = url
        u.removeAllCachedResourceValues()
        guard let v = try? u.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
            v.isUbiquitousItem == true
        else { return false }
        return v.ubiquitousItemDownloadingStatus != .current
    }

    /// Nothing of it is on this device: reading it would wait for the network. An older copy that's here can be read.
    public static func isAway(_ url: URL) -> Bool {
        var u = url
        u.removeAllCachedResourceValues()
        guard let v = try? u.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
            v.isUbiquitousItem == true
        else { return false }
        return v.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    /// Starts the download and returns once the document is here.
    public static func download(_ url: URL, timeout: Duration = .seconds(300)) async throws {
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
        let clock = ContinuousClock()
        let end = clock.now + timeout
        while isPending(url) {
            var u = url
            u.removeAllCachedResourceValues()
            if let e = try? u.resourceValues(forKeys: [.ubiquitousItemDownloadingErrorKey])
                .ubiquitousItemDownloadingError
            {
                throw e
            }
            guard clock.now < end else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(300))
        }
    }
}
