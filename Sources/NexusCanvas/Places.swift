import CryptoKit
import Darwin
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
        /// What happened to it, for that question.
        var why: PasswordGone.Why?
        /// Its live session has recorded another file, which isn't found: the person says whether this one
        /// goes on in the session (D876). Until then the note isn't the session's word.
        var missing: Missing?
        /// The ids this file had here before, whose chats and snapshots it took along: what it couldn't
        /// open of them is still kept, and said (D790).
        var earlier: [String]?
        var seen: Date
    }

    /// The session's own file, when it isn't found: which one it was, if that's known, so it's told when it
    /// comes back.
    struct Missing: Codable, Equatable {
        var file: FileNumber?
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

        /// Whether that file is still somewhere on the volume `url` is on, less the Trash; nil when nothing
        /// can say so (another volume, or a system that doesn't look files up by number).
        func isStillThere(near url: URL) -> Bool? {
            var there = url.resolvingSymlinksInPath()
            there.removeAllCachedResourceValues()
            guard let now = try? there.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString, now == volume,
                let device = Places.info(there.path(percentEncoded: false))?.st_dev
            else { return nil }
            let byNumber = "/.vol/\(device)/\(number)"
            var found = stat()
            guard lstat(byNumber, &found) == 0 else { return errno == ENOENT ? false : nil }
            return !Self.isInTrash(byNumber)
        }

        /// Where the file at `path` is, by the name it has now. False when it can't be asked.
        private static func isInTrash(_ path: String) -> Bool {
            #if os(macOS)
            let file = Darwin.open(path, O_EVTONLY)
            guard file >= 0 else { return false }
            defer { Darwin.close(file) }
            var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(file, F_GETPATH, &name) == 0 else { return false }
            let path = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            return Places.isInTrash(URL(fileURLWithPath: path))
            #else
            return false
            #endif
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

    /// Whether this build has noted a place for it.
    func isNoted(_ id: String) -> Bool { all()[id] != nil }

    /// The document `id` is at `url` now. Another id noted there was this file's until now, so its place
    /// isn't here any more, unless its file was only moved away and is still to be found by its number.
    /// `earlier`: the ids it had here before; nil keeps those noted. `why` goes with `was`, and nil keeps it.
    func note(
        _ id: String, _ url: URL, tag: String?, was: String? = nil, why: PasswordGone.Why? = nil,
        earlier: [String]? = nil, missing: Missing? = nil
    ) {
        var places = all()
        var place = Place(
            path: Self.path(url), bookmark: places[id]?.bookmark, file: FileNumber(url), tag: tag, was: was,
            why: was == nil ? nil : why ?? places[id]?.why, missing: missing,
            earlier: earlier ?? places[id]?.earlier, seen: Date())
        let replaced = places.filter { other, there in
            other != id && there.path == place.path
                && (there.file == place.file || there.file?.isStillThere(near: url) != true)
        }
        if let old = places[id], old.path == place.path, old.file == place.file, old.tag == tag, old.was == was,
            old.why == place.why, old.missing == place.missing, old.earlier == place.earlier, replaced.isEmpty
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
        places[id]?.why = nil
        write(places)
    }

    // MARK: Which file it is

    /// Whether the file at `url` is certainly the one noted: by its number, or where files have none, by a
    /// bookmark that followed it to another place.
    func isNotedFile(_ id: String, _ url: URL) -> Bool {
        guard let noted = self[id], noted.missing == nil else { return false }
        if let file = noted.file, let now = FileNumber(url) { return file == now }
        guard !Self.same(URL(fileURLWithPath: noted.path), url), let found = noted.bookmark.flatMap(Self.resolve)
        else { return false }
        return Self.same(found, url)
    }

    /// Whether the file at `url`, which says `id`, is the one noted.
    func verdict(_ id: String, _ url: URL) -> Verdict {
        guard let noted = self[id] else { return .unknown }
        if let file = noted.file, FileNumber(url) == file { return .original }
        let old = URL(fileURLWithPath: noted.path)
        let elsewhere = noted.file?.isStillThere(near: url) == true
        // At the same place, and another file: something replaced it (a synced folder, Git, an agent), or
        // it was moved away and this one put there.
        if Self.same(old, url) { return elsewhere ? .second : .original }
        if elsewhere || Self.exists(old) && !Self.isInTrash(old) { return .second }
        if let found = noted.bookmark.flatMap(Self.resolve), !Self.same(found, url), Self.exists(found),
            !Self.isInTrash(found)
        {
            return .second
        }
        // Nothing is left of it: this is it, moved to where it couldn't be followed.
        return .original
    }

    /// The document that was at that place until now, when `id` isn't noted there: its file isn't
    /// anywhere else, as far as can be told.
    func previous(at url: URL, for id: String) -> String? {
        noted(at: url).filter { $0.key != id }.max { $0.value.seen < $1.value.seen }?.key
    }

    /// The documents noted at that place whose file isn't anywhere else, as far as can be told: the one there
    /// now, also when it's locked and can't say which it is, and those it took the place of.
    func ids(at url: URL) -> [String] { noted(at: url).keys.sorted() }

    private func noted(at url: URL) -> [String: Place] {
        all().filter { _, place in
            guard Self.same(URL(fileURLWithPath: place.path), url) else { return false }
            guard let file = place.file else { return true }
            return file == FileNumber(url) || file.isStillThere(near: url) != true
        }
    }

    /// Whether the file of another document than `id` had a password with that key when it was last seen. Also
    /// when it isn't found: its disk may be away, and a password that's forgotten can't be had back (D892).
    func others(than id: String, haveTag tag: String) -> Bool {
        all().contains { other, place in other != id && place.tag == tag }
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

    /// This app's own folders: its container, and the one it shares with its extensions.
    static let ownFolders: [URL] =
        [URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)] + (AppGroup.container.map { [$0] } ?? [])

    /// Where a path is inside an app's folder (iOS): which folder that is, and the rest of the path.
    private static func inContainer(_ url: URL) -> (folder: String, kind: Substring, rest: String)? {
        let path = Self.path(url) + "/"
        let folder = "/Containers/(Data/Application|Shared/AppGroup)/[0-9A-Fa-f-]{36}/"
        guard let found = path.range(of: folder, options: .regularExpression) else { return nil }
        // The folder's own name is a UUID of 36 characters, with a slash after it.
        let (folderPath, rest) = (path[found], path[found.upperBound...])
        return (
            folderPath.dropLast().suffix(36).uppercased(), folderPath.dropLast(37),
            rest.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        )
    }

    /// Whether that's in this app's own folder now, and not in another app's; nil for a path in no app's.
    static func isInThisApp(_ url: URL, own: [URL] = ownFolders) -> Bool? {
        guard let place = inContainer(url) else { return nil }
        return own.contains { inContainer($0)?.folder == place.folder }
    }

    /// One place in this app's own folder, whose path changes when the app is updated (iOS): `recorded`, from
    /// before, and `url`, now. Another app's folder has the same look and never counts (OPN-418).
    /// `wasInThisApp`: what the record says of its path; nil in one from before it did, which can't be told.
    static func sameInContainer(_ recorded: URL, _ url: URL, wasInThisApp: Bool?, own: [URL] = ownFolders) -> Bool {
        guard wasInThisApp != false, isInThisApp(url, own: own) == true, let before = inContainer(recorded),
            let now = inContainer(url)
        else { return false }
        return before.kind == now.kind && before.rest == now.rest
    }

    /// Whether that's in a Trash: the person has done with it.
    static func isInTrash(_ url: URL) -> Bool { url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" } }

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
struct NewID {
    enum Kind {
        /// A second file: `source` is another file's.
        case second
        /// The same file, which had the id `source` here.
        case follows
    }

    /// Another one, as when a Save As starts or fails, has no copies under it yet.
    var id: String { didSet { if id != oldValue { copied = nil } } }
    var source: String
    /// What the file says until then.
    var inFile: String
    var kind: Kind
    /// Set when the person says whether it goes on in the live session of `source`: what to tell them.
    var asks: PasswordGone.Why?
    /// What was kept is copied, sealed as the file will be (`sealing`): from here on it's kept under `id`.
    var copied: String?
    /// The passwords the document had in this window while the copies couldn't be written.
    var keys: [PackageCrypto.Key] = []

    /// How the copies are sealed, for `copied`.
    static func sealing(_ key: PackageCrypto.Key?) -> String { key?.info.tag ?? "" }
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
            return places.note(
                settled, url, tag: tag, was: places[settled]?.was, missing: store.missingSession)
        }
        defer { store.settledID = store.newID?.id ?? documentID(of: store) }
        let noted = places[id]
        // Told by its number, not only by where it is.
        store.isNotedFile = places.isNotedFile(id, url)
        func noteIt() { places.note(id, url, tag: tag, was: noted?.was, missing: store.missingSession) }
        /// The document, as far as what's kept beside it goes. Whether it's its live session's file is asked
        /// when the one recorded isn't found and nothing says that this is it (D876).
        func isIt() {
            if !store.isNotedFile, center.isSessionsFileMissing(id, for: url) {
                store.missingSession = noted?.missing ?? Places.Missing(file: noted?.file)
            }
            noteIt()
        }
        // A sync library knows which file is which, of those that were in it.
        if let known = center.libraryPlace(id, url), center.trustsLibrary(id, at: url) {
            if Places.same(known, url) { return noteIt() }
            if Places.exists(known) { return second(store, id, center) }
        }
        if let missing = noted?.missing,
            missing.file.map({ Places.FileNumber(url) == $0 }) == true || center.isRecorded(id, at: url)
        {
            // The session's own file, which wasn't found for a while.
            store.isNotedFile = true
            return noteIt()
        }
        // Nor is it the document's when its live session has recorded another file, which is there.
        if !store.isNotedFile, center.mayHaveSecret(id), let path = center.record(id)?.file {
            let recorded = URL(fileURLWithPath: path)
            if Places.isWaiting(recorded), center.networkOn {
                // It's in iCloud, not here, so whether this is a copy of it can't be told: this one stays in
                // the session, and the window says so (OPN-303).
                return isIt()
            }
            if Places.exists(recorded), !Places.same(recorded, url) { return second(store, id, center) }
        }
        let before = places.previous(at: url, for: id)
        if let before, !agreed, !places.isNoted(id), places[before]?.earlier?.contains(id) == true {
            // It had this id here before the one it has now, and says it again: a version from before. The
            // session's own file goes back to it, and what was kept since comes along.
            guard center.isRecorded(id, at: url) else {
                CollabCenter.keep(center.lockForCopy(of: id), in: store)
                setID(store, before)
                return places.note(before, url, tag: tag, was: places[before]?.was)
            }
            store.newID = NewID(id: id, source: before, inFile: id, kind: .follows)
            return
        }
        switch places.verdict(id, url) {
        case .second:
            if center.isRecorded(id, at: url) {
                // Its live session's file was here. One whose password went with it is asked about as it is
                // (D877), and a note from before files were told by number says less than the session's.
                if places[id]?.file == nil || center.isUnanswered(id, store.fileSeal.forSession(at: url)) {
                    return isIt()
                }
                // A copy put where a renamed original was, or a newer version whose old one is kept as a
                // backup: only the person knows, so the session is asked about (D876).
                return second(store, id, center, asks: .replaced)
            }
            if let before {
                // An earlier version of a file that has had an id of its own since.
                CollabCenter.keep(center.lockForCopy(of: id), in: store)
                setID(store, before)
                return places.note(before, url, tag: tag, was: places[before]?.was)
            }
            // The one noted isn't known to be the session's either, whose file isn't found.
            let undecided = noted?.missing != nil && center.isSessionsFileMissing(id, for: url)
            second(store, id, center, asks: undecided ? .notFound : nil)
        case .unknown:
            guard let before, !agreed else { return isIt() }
            if ChatStore.hasFiles(id) || !SnapshotStore.list(documentID: id).isEmpty {
                isIt()
            } else {
                if center.isSessionsFileMissing(id, for: url) { store.missingSession = Places.Missing(file: nil) }
                store.newID = NewID(id: id, source: before, inFile: id, kind: .follows, asks: .changedElsewhere)
            }
        case .original: isIt()
        }
    }

    private static func second(
        _ store: DocumentStore, _ id: String, _ center: CollabCenter, asks: PasswordGone.Why? = nil
    ) {
        store.isNotedFile = false
        if asks == nil {
            // It keeps what's known of the AI lock of the session that document is or was in (D878).
            CollabCenter.separate(store, lock: center.lockForCopy(of: id), from: id)
        } else {
            // It may go back into the session, so its lock is only in doubt (`askAboutSession`, D884).
            CollabCenter.separate(store, from: id)
            store.newID?.asks = asks
        }
        if asks == nil, center.networkOn, center.record(id) != nil { center.note = CollabCenter.separatedNote }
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
        guard let new = store.newID else { return true }
        let seal = store.fileSeal.key
        guard new.copied != NewID.sealing(seal) else { return true }
        // Its password until this save, the one it's saved with, and those it had while this failed.
        let open = [store.fileSeal.sealingKey, seal].compactMap { $0 } + new.keys
        guard ChatStore.take(from: new.source, to: new.id, open: open, seal: seal),
            SnapshotStore.take(from: new.source, to: new.id, open: open, seal: seal)
        else {
            // The file may be saved with a new password all the same: the next try still opens them.
            if let key = store.fileSeal.sealingKey, !new.keys.contains(where: { $0.info == key.info }) {
                store.newID?.keys.append(key)
            }
            store.newID?.copied = nil
            return false
        }
        store.newID?.copied = NewID.sealing(seal)
        return true
    }

    /// The document's recovery snapshots, with those it will take along with its first save.
    public static func snapshots(_ store: DocumentStore, documentID: String) -> [RecoverySnapshot] {
        func list(_ id: String) -> [RecoverySnapshot] {
            SnapshotStore.list(documentID: id, for: store.fileSeal.sealingKey)
        }
        let own = list(documentID)
        guard let new = store.newID, new.copied == nil else { return own }
        let dates = Set(own.map(\.date))
        return (own + list(new.source).filter { !dates.contains($0.date) }).sorted { $0.date > $1.date }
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

    /// What Spotlight's items for the document's file are filed under (the Mac), so two files with one id
    /// don't take each other's place: its id, or, until a second file is saved with its own, where it is.
    /// `old`: what they were under until then.
    public static func searchKeys(_ store: DocumentStore, at url: URL) -> (key: String, old: String?)? {
        guard let id = documentID(of: store) else { return nil }
        let unsaved = searchKey(unsavedAt: url)
        if let new = store.newID, new.inFile != new.id { return (unsaved, nil) }
        return (id, unsaved)
    }

    static func searchKey(unsavedAt url: URL) -> String {
        let digest = SHA256.hash(data: Data(Places.path(url).utf8)).prefix(8)
        return "unsaved-" + digest.map { String(format: "%02x", $0) }.joined()
    }

    /// The question for a file that was in a live session here until its id was changed elsewhere: the
    /// session is never moved by itself (D876, D877).
    static func askAboutSession(_ store: DocumentStore, _ id: String, at url: URL?, center: CollabCenter) {
        guard let url, store.passwordGone == nil,
            let was = store.newID.flatMap({ $0.asks != nil ? $0.source : nil }) ?? center.places[id]?.was, was != id
        else { return }
        doubtLock(store, id, of: was, center)
        guard center.networkOn, let record = center.record(was), center.mayHaveSecret(was),
            center.isSessionsFile(url, was)
        else { return }
        guard center.share.secrets.secret(CollabCenter.account(was)) != nil, center.versions(was) != nil else {
            // Whether it had a password can't be told either (D877): it's asked at the next opening.
            center.note = CollabCenter.keychainNote
            return
        }
        let seal = store.fileSeal.forSession(at: url)
        let lostPassword = center.isUnanswered(was, seal)
        store.passwordGone = PasswordGone(
            documentID: was, fileURL: url, unsent: lostPassword && !record.saved.outbox.isEmpty,
            hasNewPassword: lostPassword && seal.sealingKey != nil, otherID: id, lostPassword: lostPassword,
            why: store.newID?.asks ?? center.places[id]?.why ?? .changedElsewhere)
    }

    /// Whether the file goes back into the session of `was` has no answer yet, so that session's AI lock
    /// counts as on (D878). While there is one, it's only in doubt: written into the file, rejoining would
    /// lock everyone (D884). Unlocking it says nothing of that session.
    private static func doubtLock(_ store: DocumentStore, _ id: String, of was: String, _ center: CollabCenter) {
        guard !store.staysSeparate else { return }
        if center.record(was) != nil {
            store.doubt(.unresumed)
            if !center.networkOn { center.addDoubtNote(store) }
            return
        }
        // It's over, so nobody will be asked. A file that waited for it is locked, which is remembered until
        // the file says so or the person unlocks it.
        let waited = center.places[id]?.was == was
        CollabCenter.keep(waited ? .unknown : center.lockForCopy(of: was), in: store)
        guard waited else { return }
        if store.fileHasLock {
            center.places.forgetWas(id)
        } else {
            store.onLockSettled = { center.places.forgetWas(id) }
        }
    }

    /// The document goes back to being the one whose session it was in.
    static func takeBack(_ store: DocumentStore, _ id: String) {
        // What was kept under the id it had meanwhile comes along.
        if store.newID == nil, let own = documentID(of: store) {
            store.newID = NewID(id: id, source: own, inFile: own, kind: .follows)
        } else {
            store.newID = nil
        }
        store.settledID = id
        setID(store, id)
        store.onNeedsSave?()
    }
}
