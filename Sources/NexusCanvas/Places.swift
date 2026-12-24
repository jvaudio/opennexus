import Foundation
import NexusFormat

/// Where each document's file is on this device (D876), noted when it opens and when it's saved, so
/// a second file with the same id isn't taken for it. What's kept beside a document (AI chats,
/// recovery snapshots, a live session) belongs to the id noted here.
///
/// A path or a bookmark only finds a file: after a move, another file may lie at the old path, and a
/// bookmark finds that one first. Which file it is is told by its volume and file number.
struct Places {
    struct Place: Codable, Equatable {
        var path: String
        var bookmark: Data?
        /// Which file it was. A save replaces it, so it's noted again after each.
        var file: FileNumber?
        /// The key it was sealed with (`Info.tag`), if it had a password.
        var tag: String?
        /// The document this file was until its id was changed elsewhere, while that one's live session
        /// waits for the person to say whether the file goes back into it.
        var was: String?
        var seen: Date
    }

    /// A file, whatever it's called and wherever it lies on its volume.
    struct FileNumber: Codable, Equatable {
        var volume: String
        var number: UInt64

        /// Nil when it can't be read.
        init?(_ url: URL) {
            var url = url.resolvingSymlinksInPath()
            url.removeAllCachedResourceValues()
            guard let volume = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString,
                let info = Places.info(url.path(percentEncoded: false))
            else { return nil }
            (self.volume, number) = (volume, UInt64(info.st_ino))
        }

        /// Whether that file is still somewhere on the volume `url` is on; nil when nothing can say so
        /// (another volume, or a system that doesn't look files up by number).
        func isStillThere(near url: URL) -> Bool? {
            var there = url.resolvingSymlinksInPath()
            there.removeAllCachedResourceValues()
            guard let now = try? there.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString, now == volume,
                let device = Places.info(there.path(percentEncoded: false))?.st_dev
            else { return nil }
            var found = stat()
            if lstat("/.vol/\(device)/\(number)", &found) == 0 { return true }
            return errno == ENOENT ? false : nil
        }
    }

    enum Verdict: Equatable {
        /// Nothing is noted for that id.
        case unknown
        /// It's the file noted, moved or replaced perhaps.
        case original
        /// The one noted is another, which is still there.
        case second
    }

    /// Nil: nothing is noted (a test without a folder).
    let file: URL?
    /// How many are kept: those seen last.
    static let kept = 400

    private static func info(_ path: String) -> stat? {
        var s = stat()
        return stat(path, &s) == 0 ? s : nil
    }

    // MARK: The notes

    private func all() -> [String: Place] {
        guard let file, let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Place].self, from: data)) ?? [:]
    }

    private func write(_ places: [String: Place]) {
        guard let file, let data = try? JSONEncoder().encode(places) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// The place noted for that id, or the path that builds before this one noted.
    subscript(id: String) -> Place? {
        all()[id] ?? SideFiles.owner(id).map { Place(path: $0, seen: .distantPast) }
    }

    /// The document `id` is at `url` now. Another id noted there was this file's until now, so its place
    /// isn't here any more, unless its file was only moved away and is still to be found by its number.
    func note(_ id: String, _ url: URL, tag: String?, was: String? = nil) {
        var places = all()
        var place = Place(
            path: Self.path(url), bookmark: places[id]?.bookmark, file: FileNumber(url), tag: tag, was: was,
            seen: Date())
        let replaced = places.filter { other, there in
            other != id && there.path == place.path
                && (there.file == place.file || there.file?.isStillThere(near: url) != true)
        }
        if let old = places[id], old.path == place.path, old.file == place.file, old.tag == tag, old.was == was,
            replaced.isEmpty
        {
            return
        }
        place.bookmark = try? url.bookmarkData()
        for other in replaced.keys { places[other] = nil }
        places[id] = place
        if places.count > Self.kept {
            for old in places.sorted(by: { $0.value.seen > $1.value.seen }).dropFirst(Self.kept) {
                places[old.key] = nil
            }
        }
        write(places)
        SideFiles.moveOwner(id, place.path)
    }

    /// The person said that the file at that place stays a document of its own.
    func forgetWas(_ id: String) {
        var places = all()
        guard places[id]?.was != nil else { return }
        places[id]?.was = nil
        write(places)
    }

    // MARK: Which file it is

    /// Whether the file at `url`, which says `id`, is the one noted.
    func verdict(_ id: String, _ url: URL) -> Verdict {
        guard let noted = self[id] else { return .unknown }
        if let file = noted.file, FileNumber(url) == file { return .original }
        let old = URL(fileURLWithPath: noted.path)
        let elsewhere = noted.file?.isStillThere(near: url) == true
        // At the same place, and another file: something replaced it (a synced folder, Git, an agent), or
        // it was moved away and this one put there.
        if Self.same(old, url) { return elsewhere ? .second : .original }
        if elsewhere || Self.exists(old) { return .second }
        if let found = noted.bookmark.flatMap(Self.resolve), !Self.same(found, url), Self.exists(found) {
            return .second
        }
        // Nothing is left of it: this is it, moved to where it couldn't be followed.
        return .original
    }

    /// The document that was at that place until now, when `id` isn't noted there: its file isn't
    /// anywhere else, as far as can be told.
    func previous(at url: URL, for id: String) -> String? {
        all().filter { $0.key != id && Self.same(URL(fileURLWithPath: $0.value.path), url) }
            .filter { _, place in
                guard let file = place.file else { return true }
                return file == FileNumber(url) || file.isStillThere(near: url) != true
            }
            .max { $0.value.seen < $1.value.seen }?.key
    }

    /// Whether the file of another document than `id` has a password with that key, and is still there.
    func others(than id: String, haveTag tag: String) -> Bool {
        all().contains { other, place in
            other != id && place.tag == tag
                && (Self.exists(URL(fileURLWithPath: place.path))
                    || place.bookmark.flatMap(Self.resolve).map(Self.exists) == true)
        }
    }

    static func path(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    }

    /// One place, however it's spelled.
    static func same(_ a: URL, _ b: URL) -> Bool {
        if path(a) == path(b) { return true }
        guard exists(a), exists(b), let x = FileNumber(a) else { return false }
        return x == FileNumber(b)
    }

    /// There, or in iCloud and not downloaded.
    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) || isWaiting(url)
    }

    /// In iCloud, and not downloaded.
    static func isWaiting(_ url: URL) -> Bool {
        let fm = FileManager.default
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return !fm.fileExists(atPath: url.path(percentEncoded: false))
            && fm.fileExists(atPath: placeholder.path(percentEncoded: false))
    }

    private static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        return try? URL(
            resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
    }
}

/// A document whose id was just settled in memory (D876), until a save has written it: what was kept
/// under `source` is shown, and is copied to `id` just before that save.
struct NewID: Equatable {
    var id: String
    var source: String
    /// What the file says until then: `source` for a second file, and `id` for one whose id was
    /// changed elsewhere.
    var inFile: String
    /// What was kept is copied: from here on everything is kept under `id`.
    var copied = false
}

extension SessionFile {
    /// Which document the file at `url` is (D876). A second file with an id noted at another one that's
    /// still there gets an id of its own; one whose id was changed elsewhere takes along what was kept
    /// for it here. Nothing is written for either until the file is saved. The place of any other is
    /// noted.
    static func identify(_ store: DocumentStore, at url: URL?, center: CollabCenter, agreed: Bool = false) {
        guard let url, !store.fileSeal.isWithheld, !store.isNewCopy, store.collab == nil,
            case .string(let id)? = store.model.manifestExtra["documentID"]
        else { return }
        if let new = store.newID {
            // Read again before its first save: the file still says what it did.
            if id == new.inFile, id != new.id { setID(store, new.id) }
            return
        }
        let places = center.places
        let tag = store.fileSeal.key?.info.tag
        if let settled = store.settledID {
            // The open window read its file again (Revert To, a version from before it had this id): it's
            // the document it was.
            if id != settled { setID(store, settled) }
            return places.note(settled, url, tag: tag, was: places[settled]?.was)
        }
        defer { store.settledID = store.newID?.id ?? documentID(of: store) }
        // Told by its number, not only by where it is.
        store.isNotedFile = places[id]?.file.map { Places.FileNumber(url) == $0 } ?? false
        func isIt() { places.note(id, url, tag: tag, was: places[id]?.was) }
        // A sync library knows which file is which.
        if let known = center.libraryPlace(id, url) {
            if Places.same(known, url) { return isIt() }
            if Places.exists(known) { return second(store, id, center) }
        }
        // Nor is it the document's when its live session has recorded another file, which is there.
        if !store.isNotedFile, center.hasSecret(id), let path = center.record(id)?.file {
            let recorded = URL(fileURLWithPath: path)
            if Places.isWaiting(recorded), center.networkOn {
                // It's in iCloud, not here, so whether this is a copy of it can't be told: this one stays in
                // the session, and the window says so (OPN-303).
                return isIt()
            }
            if Places.exists(recorded), !Places.same(recorded, url) { return second(store, id, center) }
        }
        let before = places.previous(at: url, for: id)
        switch places.verdict(id, url) {
        case .second:
            if center.isRecorded(id, at: url) {
                // The session's own file, though another one was noted. Or one put where that was, which
                // is asked about if the password went with it (D877).
                let moved = places[id].map { Places.same(URL(fileURLWithPath: $0.path), url) } ?? false
                if !moved || center.isUnanswered(id, store.fileSeal.forSession(at: url)) { return isIt() }
            }
            if let before {
                // An earlier version of a file that has had an id of its own since.
                setID(store, before)
                return places.note(before, url, tag: tag, was: places[before]?.was)
            }
            second(store, id, center)
        case .unknown:
            guard let before, !agreed, !ChatStore.hasFiles(id), SnapshotStore.list(documentID: id).isEmpty else {
                return isIt()
            }
            store.newID = NewID(id: id, source: before, inFile: id)
        case .original: isIt()
        }
    }

    private static func second(_ store: DocumentStore, _ id: String, _ center: CollabCenter) {
        store.isNotedFile = false
        CollabCenter.separate(store, from: id)
        if center.networkOn, center.record(id) != nil { center.note = CollabCenter.separatedNote }
    }

    private static func documentID(of store: DocumentStore) -> String? {
        if case .string(let id)? = store.model.manifestExtra["documentID"] { id } else { nil }
    }

    private static func setID(_ store: DocumentStore, _ id: String) {
        store.updateDocument { $0.manifestExtra["documentID"] = .string(id) }
    }

    /// Just before a save writes the document's new id: what was kept for it under the other is copied,
    /// as far as its own key opens it (D788, D790). Copies first, then the save, so a stop between the
    /// two leaves spare copies and never a gap. False when they couldn't all be written.
    static func takeAlong(_ store: DocumentStore) -> Bool {
        guard let new = store.newID, !new.copied else { return true }
        let (open, seal) = (store.fileSeal.sealingKey, store.fileSeal.key)
        guard ChatStore.take(from: new.source, to: new.id, open: open, seal: seal),
            SnapshotStore.take(from: new.source, to: new.id, open: open, seal: seal)
        else { return false }
        store.newID?.copied = true
        return true
    }

    /// The document's recovery snapshots, or those it will take along with its first save.
    public static func snapshots(_ store: DocumentStore, documentID: String) -> [RecoverySnapshot] {
        let id = store.newID.flatMap { $0.copied ? nil : $0.source } ?? documentID
        return SnapshotStore.list(documentID: id, for: store.fileSeal.sealingKey)
    }

    /// Whether a recovery snapshot may be written: not under an id that no file has yet.
    public static func maySnapshot(_ store: DocumentStore) -> Bool { store.newID == nil }

    /// What tells this document from others if its file is renamed while it's open (D784): what its
    /// file says, which is the old id until its first save with a new one.
    public static func marks(_ store: DocumentStore, encryption: PackageCrypto.Info?) -> Set<String> {
        var out = FileIdentity.marks(manifest: store.model.manifestExtra, encryption: encryption)
        if let new = store.newID { out.insert("id:" + new.inFile) }
        return out
    }

    /// The question for a file that was in a live session here until its id was changed elsewhere: the
    /// session is never moved by itself (D876, D877).
    static func askAboutSession(_ store: DocumentStore, _ id: String, at url: URL?, center: CollabCenter) {
        guard let url, store.passwordGone == nil, center.networkOn,
            let was = store.newID.flatMap({ $0.inFile == id ? $0.source : nil }) ?? center.places[id]?.was, was != id,
            let record = center.record(was), center.hasSecret(was), center.isSessionsFile(url, was)
        else { return }
        let seal = store.fileSeal.forSession(at: url)
        let lostPassword = center.isUnanswered(was, seal)
        store.passwordGone = PasswordGone(
            documentID: was, fileURL: url, unsent: lostPassword && !record.saved.outbox.isEmpty,
            hasNewPassword: lostPassword && seal.sealingKey != nil, otherID: id, lostPassword: lostPassword)
    }

    /// The document goes back to being the one whose session it was in.
    static func takeBack(_ store: DocumentStore, _ id: String) {
        store.newID = nil
        store.settledID = id
        setID(store, id)
        store.onNeedsSave?()
    }
}
