import CryptoKit
import Foundation
import NexusCore
import NexusFormat
import NexusInterchange
import NexusScene

/// Why it isn't known what an open document's own file holds, and so whether someone turned on its AI lock
/// there (OPN-514). The document counts as locked meanwhile, and what is written of it anywhere has the lock.
public enum FileDoubt: Equatable, Sendable {
    /// It's sealed with a password this window doesn't have. Nothing is saved over it until that password
    /// opens it.
    case sealed
    /// It's there, and can't be read; or it changed and has gone since.
    case unread
    /// It changed while the document was locked, or while a save was under way, with a password that's known or
    /// without any, and is read next: at the unlock, or once the save has ended. Nothing is saved until then.
    case changed
    /// It changed, and what it holds now is in iCloud only: it couldn't be downloaded, or hasn't been yet. Nothing
    /// is saved over it until it's here; what's in the window can be saved somewhere else.
    case notHere
    /// The document is just being unlocked, and the file hasn't been looked at yet. Nothing is saved.
    case unlocking
}

/// What a locked document holds, sealed, compared with its file.
public enum HeldContent: Sendable {
    /// It was read from the file like that: nobody has edited it here.
    case asRead
    /// The window's content as it locked, which a save has put into the file since.
    case saved
    /// The same, and the file may not have all of it.
    case unsaved
}

/// An open document's file that was changed elsewhere while the document was locked, or that was given another
/// password (OPN-514). The Mac's document and the iPad's hand on what they find, and the rules are here.
extension SessionFile {
    /// What lies at a document's place. What's encrypted isn't opened yet.
    public enum OnDisk: Sendable {
        case missing
        case unreadable
        /// It's in iCloud only. The system has been asked to download it.
        case away
        /// It was written to while it was read. It's read again in a moment.
        case unsettled
        case document(DocumentModel)
        case sealed([String: Data])
    }

    /// The file as a document looks at it on the main thread, and how it was just before it was read. Not through
    /// `NSFileCoordinator`, which waits for whoever writes the file: a save of the document's own, or another writer
    /// that waits for the document to let go of it, and both of those need the main thread. So a file may be read
    /// half written. If anything of it was written meanwhile it isn't used: a new canvas would come without the new
    /// AI lock. `again` is called soon after. A writer that paused for as long as the reading took isn't noticed;
    /// once it goes on, it's another file than the one that was looked at, and the next word of it, or the next
    /// save, reads it again.
    /// Nor does it wait for iCloud: the system is asked for what isn't here, and `again` is called once it is.
    public static func look(_ store: DocumentStore, at url: URL, again: @escaping @MainActor () -> Void) -> (
        file: OnDisk, look: KnownFile?
    ) {
        if store.isInCloudOnly(url) {
            bringHere(store, url, again)
            return (.away, nil)
        }
        let look = KnownFile(at: url)
        let file = onDisk(at: url)
        store.onRead?()
        guard KnownFile(at: url)?.stamp == look?.stamp else {
            store.fileIsRestless()
            lookSoon(store, again)
            return (.unsettled, nil)
        }
        store.fileHasSettled()
        return (file, look)
    }

    private static func lookSoon(_ store: DocumentStore, _ again: @escaping @MainActor () -> Void) {
        guard !store.looksSoon else { return }
        store.looksSoon = true
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            store.looksSoon = false
            again()
        }
    }

    /// Asks the system for the file, once at a time. When it can't be had, the next save asks again.
    private static func bringHere(_ store: DocumentStore, _ url: URL, _ again: @escaping @MainActor () -> Void) {
        guard !store.isComing else { return }
        store.isComing = true
        Task {
            let isHere = (try? await store.download(url)) != nil
            store.isComing = false
            if isHere { again() }
        }
    }

    public static func onDisk(at url: URL) -> OnDisk {
        func parsed(_ data: Data?) -> OnDisk {
            data.flatMap { try? DocumentJSON.parse($0, name: url.lastPathComponent) }.map(OnDisk.document)
                ?? .unreadable
        }
        if isSingleFile(url) {
            guard let data = try? Data(contentsOf: url) else { return isMissing(url) ? .missing : .unreadable }
            return parsed(data)
        }
        guard let wrapper = try? FileWrapper(url: url, options: [.immediate]) else {
            return isMissing(url) ? .missing : .unreadable
        }
        if wrapper.isRegularFile { return parsed(wrapper.regularFileContents) }
        let files = NexusPackage.flatten(wrapper)
        if PackageCrypto.isEncrypted(files) { return .sealed(files) }
        return (try? NexusPackage.read(files: files)).map(OnDisk.document) ?? .unreadable
    }

    /// Whether there's certainly nothing: a folder that can't be looked into, or a file that iCloud hasn't
    /// brought here, isn't that.
    static func isMissing(_ url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
        return [url, placeholder].allSatisfy { place in
            do {
                _ = try FileManager.default.attributesOfItem(atPath: place.path(percentEncoded: false))
                return false
            } catch let error as CocoaError {
                return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
            } catch {
                return false
            }
        }
    }

    /// Whether `url` is, or may be, the document's own file. Another place where nothing is yet isn't, also when
    /// the document's own file is gone, and so could be anywhere.
    public static func isOwnFile(_ fileURL: URL?, _ url: URL) -> Bool {
        guard let fileURL else { return false }
        return switch CollabCenter.match(fileURL, url) {
        case .same: isSamePlace(fileURL, url) || !isMissing(url)
        case .different: false
        case .unknown: !isMissing(url)
        }
    }

    /// Whether both name one place, whatever its spelling, though nothing need be there: the same name, in
    /// upper case or lower, in the same folder.
    static func isSamePlace(_ a: URL, _ b: URL) -> Bool {
        let (a, b) = (a.standardizedFileURL, b.standardizedFileURL)
        guard a.lastPathComponent.compare(b.lastPathComponent, options: .caseInsensitive) == .orderedSame else {
            return false
        }
        let (inA, inB) = (a.deletingLastPathComponent(), b.deletingLastPathComponent())
        // A folder that's gone matches any.
        return CollabCenter.match(inA, inB) == .same && isMissing(inA) == isMissing(inB)
    }

    /// The `file` with what the keys in memory open: the document's, and the one its file has until the next
    /// save writes it with another, or none.
    static func opened(_ store: DocumentStore, _ file: OnDisk) -> OnDisk {
        var file = file
        for key in [store.fileSeal.key, store.fileSeal.sealingKey, store.fileBefore?.key] {
            if let key { file = opened(file, with: key) }
        }
        return file
    }

    /// The same with that key. Encrypted with it, and it doesn't open: it's damaged, or only half there.
    static func opened(_ file: OnDisk, with key: PackageCrypto.Key) -> OnDisk {
        guard case .sealed(let files) = file else { return file }
        guard let inside = try? PackageCrypto.decrypt(files, with: key) else {
            let info = PackageCrypto.info(files)
            return info?.salt == key.info.salt && info?.iterations == key.info.iterations ? .unreadable : file
        }
        return (try? NexusPackage.read(files: inside)).map(OnDisk.document) ?? .unreadable
    }

    /// Whether both have the same canvases, tab order and theme.
    static func isSameMap(_ a: DocumentModel, _ b: DocumentModel) -> Bool {
        a.canvases == b.canvases && a.canvasOrder == b.canvasOrder && a.theme == b.theme
    }

    /// The document's file changed, or may have while the document was locked. Returns what it holds, for
    /// `diskChanged` to take, which ends the doubt. Nil when that can't be told: the document counts as
    /// locked to on-device AI from here on, and `DocumentStore.saveRefusal` says whether its password is
    /// wanted.
    public static func changed(_ store: DocumentStore, _ file: OnDisk) -> DocumentModel? {
        store.isFileAway = if case .missing = file { true } else { false }
        switch opened(store, file) {
        case .document(let doc): return doc
        case .sealed: store.doubtFile(.sealed)
        // It's read once it's here, or whole, and nothing is saved until then.
        case .away: if store.ai.fileDoubt != .sealed { store.doubtFile(.notHere) }
        case .unsettled: if store.ai.fileDoubt != .sealed { store.doubtFile(.changed) }
        // What it held when it was last seen may still come back.
        case .unreadable: if store.ai.fileDoubt != .sealed { store.doubtFile(.unread) }
        case .missing:
            switch store.ai.fileDoubt {
            // It may be back any moment, as when a sync service puts it in place again, and a save that didn't
            // hear of that would go over it. The document can be saved somewhere else meanwhile.
            case .sealed: break
            // Nothing is there to save over, but what was there may have had the lock.
            case .changed, .notHere: store.doubtFile(.unread)
            case .unlocking: store.noFileDoubt()
            case .unread, nil: break
            }
        }
        return nil
    }

    /// The file at `url` was looked at because something was read into the document: its own file, or an older
    /// version of it. Only the file itself ends the doubt, once a key in memory opens it, and its lock is taken
    /// then whichever was read.
    static func settleFileDoubt(_ store: DocumentStore, at url: URL?) {
        guard store.ai.fileDoubt != nil, let url, let disk = changed(store, onDisk(at: url)) else { return }
        if disk.aiLocalOnly { store.lockCopy() }
        store.noFileDoubt()
    }

    /// The file changed while the document is locked. `sealed`: what the window holds. Returns what it holds
    /// from here on in place of that, when that was all in the file before (`held`); nil when it goes on
    /// holding what it does.
    /// What was edited here is merged after the unlock, and nothing is saved over the file until then.
    public static func changedWhileLocked(
        _ store: DocumentStore, _ file: OnDisk, held: HeldContent, sealed: [String: Data]
    ) -> [String: Data]? {
        switch file {
        case .missing, .unreadable: return nil
        case .away, .unsettled:
            // What it holds isn't known, and so not that it's no longer sealed with another password.
            if store.ai.fileDoubt != .sealed { store.doubtFile(.changed) }
            return nil
        case .document:
            store.doubtFile(.changed)
            return nil
        case .sealed(let files):
            let info = PackageCrypto.info(files)
            if held == .asRead, info != nil { return files }
            // Its own, or the one from before a password that was set here and isn't in the file yet.
            let known = [PackageCrypto.info(sealed), store.sealedBefore?.info].compactMap { $0 }
            let isSame = info.map { info in known.contains { $0.isSameKey(as: info) } } ?? false
            store.doubtFile(isSame ? .changed : .sealed)
            return nil
        }
    }

    // MARK: Just before a save is in place

    /// The file has a password that this window doesn't know. Saving stopped short of it.
    public struct AnotherPassword: LocalizedError {
        public var errorDescription: String? { DocumentStore.anotherPassword }
    }

    /// The file was changed since the save began, and its password is known here, or it has none. Saving stopped
    /// short of it, and the change is taken in before the next one.
    public struct ChangedMeanwhile: LocalizedError {
        public var errorDescription: String? { DocumentStore.changedMeanwhile }
    }

    /// Which files lie at a document's place, told without reading them: each one's size and when it was last
    /// written. Not its number on the volume, as some may number them anew. Folders don't count, nor hidden
    /// files, which Finder leaves.
    public struct FileStamp: Equatable, Sendable {
        private struct One: Equatable, Sendable {
            var size: Int?
            /// In milliseconds: a copy that keeps the date may not keep more of it.
            var date: Int?
        }
        private var files: [String: One] = [:]

        /// Nil when nothing's there.
        init?(at url: URL) {
            let fm = FileManager.default
            func one(_ url: URL) -> (One, isFolder: Bool)? {
                guard let a = try? fm.attributesOfItem(atPath: url.path(percentEncoded: false)) else { return nil }
                let size = (a[.size] as? NSNumber)?.intValue
                let date = (a[.modificationDate] as? Date).map { Int(($0.timeIntervalSince1970 * 1000).rounded()) }
                let isFolder = a[.type] as? FileAttributeType == .typeDirectory
                return (One(size: size, date: date), isFolder)
            }
            func add(_ url: URL, _ name: String) {
                guard let (file, isFolder) = one(url) else { return }
                guard isFolder else { return files[name] = file }
                for inside in (try? fm.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
                where !inside.hasPrefix(".") {
                    add(url.appending(path: inside), name + "/" + inside)
                }
            }
            let url = url.resolvingSymlinksInPath()
            guard one(url) != nil else { return nil }
            add(url, "")
        }

        /// The same files, each as long as in the other, whenever they were written.
        func hasSizes(of other: Self) -> Bool {
            files.mapValues(\.size) == other.files.mapValues(\.size)
        }

        /// How a file inside is told from another as long, without reading what may be large.
        private enum Content {
            /// By all of it: the manifest, the canvases, the theme, the chats; and a document that's one file.
            case whole
            /// What has a password is sealed: each save makes another beginning (the nonce) and end (the tag), and
            /// with the same ones and anything else between them it doesn't open.
            case ends
            /// Images and recordings: by their date, or what was written (`hasMedia`).
            case media
            /// The preview and the viewer's copy are made of the rest, and never read into the document.
            case made

            init(_ name: String) {
                self =
                    if name == "/" + PackageCrypto.payload {
                        .ends
                    } else if name.hasPrefix("/assets/") {
                        .media
                    } else if name == "/" + NexusPackage.previewName || name.hasPrefix("/render/") {
                        .made
                    } else {
                        .whole
                    }
            }
        }

        private static func place(_ name: String, in url: URL) -> URL {
            name.isEmpty ? url : url.appending(path: String(name.dropFirst()))
        }

        /// What these files hold, at `url`, but for the media. Nil when one can't be read.
        func digest(at url: URL) -> Data? {
            let url = url.resolvingSymlinksInPath()
            var hash = SHA256()
            for name in files.keys.sorted() {
                let file = Self.place(name, in: url)
                let data: Data?
                switch Content(name) {
                case .whole: data = try? Data(contentsOf: file, options: .mappedIfSafe)
                case .ends: data = Self.ends(of: file)
                case .media, .made: continue
                }
                guard let data else { return nil }
                hash.update(data: Data("\(name)\n\(data.count)\n".utf8))
                hash.update(data: data)
            }
            return Data(hash.finalize())
        }

        private static func ends(of file: URL, _ count: Int = 1024) -> Data? {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            guard let start = try? handle.read(upToCount: count), let size = try? handle.seekToEnd() else { return nil }
            guard size > UInt64(count) else { return start }
            guard (try? handle.seek(toOffset: size - UInt64(count))) != nil,
                let end = try? handle.read(upToCount: count)
            else { return nil }
            return start + end
        }

        /// Whether the media at `url`, whose stamp this is, are the ones of `other`, which has the same names and
        /// sizes: with the same date they are. With another, one is read, and is the same if it's what was `written`,
        /// by its name in the document. The name alone doesn't tell: the app makes it from the content
        /// (`CanvasController.storeAsset`), but another program may have changed that and kept the name. One that
        /// isn't in `written` counts as another.
        func hasMedia(of other: Self, at url: URL, written: [String: Data]) -> Bool {
            let url = url.resolvingSymlinksInPath()
            return files.allSatisfy { name, file in
                guard Content(name) == .media, other.files[name] != file else { return true }
                guard let mine = written[String(name.dropFirst("/assets/".count))] else { return false }
                return (try? Data(contentsOf: Self.place(name, in: url), options: .mappedIfSafe)) == mine
            }
        }
    }

    /// A document's file as it was last read, or saved, by its window: with the same stamp later, it's that one
    /// still, and says nothing new.
    public struct KnownFile: Sendable {
        var url: URL
        var stamp: FileStamp

        /// The file as it's now, taken before it's read: a change that lands during the reading shows later.
        /// Nil when nothing's there.
        public init?(at url: URL) {
            guard let stamp = FileStamp(at: url) else { return nil }
            (self.url, self.stamp) = (url, stamp)
        }

        @MainActor func isStill(_ other: KnownFile?) -> Bool {
            guard let other else { return false }
            return stamp == other.stamp && isSamePlace(url, other.url)
        }
    }

    /// How the document's file was when it was last read or saved here, for the one that's at `url` now. A document
    /// that was renamed or moved took its file along, so it's known there too; with a file at the place from
    /// before as well, it isn't certain which is which (OPN-538).
    static func known(_ store: DocumentStore, at url: URL) -> KnownFile? {
        guard let known = store.knownFile else { return nil }
        if isSamePlace(known.url, url) { return known }
        guard isMissing(known.url), !isMissing(url) else { return nil }
        store.knownFile?.url = url
        return store.knownFile
    }

    /// The document's file at `url` isn't the one that was last read or saved here, nor what `check` says was just
    /// written. Nil when that can't be told, as none is known there.
    static func isChanged(_ store: DocumentStore, at url: URL, _ check: SaveCheck) -> Bool? {
        guard let known = known(store, at: url) else { return nil }
        guard let now = FileStamp(at: url) else { return false }
        return now != known.stamp && !check.isOwn(now)
    }

    /// The document was read from its file, or that was looked at and is known now.
    public static func knows(_ store: DocumentStore, _ file: KnownFile?) { store.knownFile = file }

    /// A save has put the document's contents at `url`. `check` says what it wrote.
    static func landed(_ store: DocumentStore, at url: URL, _ check: SaveCheck) {
        store.unrest = nil
        guard var file = KnownFile(at: url) else { return store.knownFile = nil }
        // Ours, also where the system gave it another date. Or it was changed already: what was written is what's
        // known, so the next save finds that out.
        // The base has moved to what the save wrote by now. While the document is locked there's none, and its media
        // are sealed.
        let media = store.fileBase.model?.assets ?? [:]
        if !check.wrote(file.stamp, at: url, media: media), let last = check.last { file.stamp = last }
        store.knownFile = file
        check.landed()
    }

    /// The unlock found the file to be the one that was known when the document locked, and what the window held
    /// was read (`opened`), not edited since the file was. So the file has nothing new, and none of it goes over
    /// what was read, which may be an older version, or what the file never had. Its AI lock is taken all the
    /// same. Returns whether the document is to be saved, as the file holds something else.
    /// Before `unlocked`; `base` is then what the file holds.
    static func unchangedBase(_ store: DocumentStore, _ file: OnDisk, _ look: KnownFile?, opened: Unsealed)
        -> DocumentModel?
    {
        guard store.ai.fileDoubt == nil, let look, look.isStill(store.knownFile) else { return nil }
        guard case .document(let disk) = Self.opened(file, with: opened.key) else { return nil }
        return disk
    }

    /// After `unlocked`, with what `unchangedBase` found.
    static func unlockedUnchanged(_ store: DocumentStore, _ base: DocumentModel) -> Bool {
        if base.aiLocalOnly { store.lockCopy() }
        store.noFileDoubt()
        return !isSameMap(store.model, base)
    }

    /// The iPad's part of `FileBaseDocument.openLocked`: what the window held was read from the file.
    public static func unlock(
        _ store: DocumentStore, _ opened: Unsealed, _ file: OnDisk, _ look: KnownFile?, fileURL: URL,
        take: () -> Void
    ) -> Bool {
        let base = unchangedBase(store, file, look, opened: opened)
        willUnlock(store)
        store.fileBase.read(base ?? opened.doc)
        // Chats kept on this device come back with it (OPN-349).
        unlocked(store, opened.doc, key: opened.key, fileURL: fileURL)
        if let base { return unlockedUnchanged(store, base) }
        take()
        return false
    }

    /// Checks the document's own file once a save has made its contents, just before they take its place
    /// (OPN-527): what it was given since the save began isn't lost, whether that's another password, an AI lock
    /// or an edit.
    public struct FileCheck: Sendable {
        let url: URL
        /// The passwords the file may have as far as this window knows.
        let known: [PackageCrypto.Info]
        /// What was there when the window last read it, or saved it; as the save began where that isn't known.
        let start: FileStamp?

        /// `original`: where the system has put the file for the while of the save, if it has. `own`: what the
        /// saves under way wrote.
        func run(original: URL?, own: [FileStamp]) throws {
            // Nothing's there: it was moved out of the way, or deleted, and there's nothing to go over.
            let places = [url, original].compactMap { $0 }
            guard let (place, now) = places.lazy.compactMap({ p in FileStamp(at: p).map { (p, $0) } }).first,
                !own.contains(now)
            else { return }
            if PackageCrypto.isEncrypted(at: place) {
                // Encrypted, and it doesn't say how: that's no password known here either.
                let manifest = try? Data(contentsOf: place.appending(path: "manifest.json"))
                let info = manifest.flatMap { PackageCrypto.info(["manifest.json": $0]) }
                guard let info, known.contains(where: { $0.isSameKey(as: info) }) else { throw AnotherPassword() }
            }
            if now != start { throw ChangedMeanwhile() }
        }
    }

    /// The check for a save that's starting. `sealed`: what a locked window holds, which it writes.
    public static func fileCheck(_ store: DocumentStore, at url: URL, sealed: [String: Data]?) -> FileCheck {
        let keys = [store.fileSeal.key, store.fileSeal.sealingKey, store.fileBefore?.key].compactMap { $0?.info }
        let underWay = store.savingAs.values.compactMap { $0 }
        let held = [sealed.flatMap { PackageCrypto.info($0) }, store.sealedBefore?.info].compactMap { $0 }
        // A file that can't be read is saved over (D927), if it's the one that was looked at.
        let last = known(store, at: url)?.stamp
        return FileCheck(
            url: url, known: keys + store.fileInfos + underWay + held, start: last ?? FileStamp(at: url))
    }

    /// Whether what lies at `url` is encrypted with a password that isn't known here.
    static func hasAnotherPassword(_ store: DocumentStore, at url: URL) -> Bool {
        do {
            try fileCheck(store, at: url, sealed: nil).run(original: nil, own: [])
            return false
        } catch {
            return error is AnotherPassword
        }
    }

    /// The file changed while a save is under way: what it holds is to be read once that has ended, and until then
    /// the document counts as locked to on-device AI and no other save starts.
    public static func willRead(_ store: DocumentStore) {
        if store.ai.fileDoubt == nil { store.doubtFile(.changed) }
    }

    /// Saving a locked window whose file isn't there: nothing was written.
    public struct NothingSaved: LocalizedError {
        public init() {}
        public var errorDescription: String? {
            Loc.t(
                "This document’s file isn’t where it was, and nothing was saved. Enter the document’s password, then save it again."
            )
        }
    }

    /// Whether there's certainly no file for what a locked window holds.
    public static func isGone(_ url: URL) -> Bool { isMissing(url) }

    // MARK: Passwords

    /// The hint of the password a file is sealed with.
    public static func passwordHint(_ file: OnDisk) -> String? {
        if case .sealed(let files) = file { PackageCrypto.info(files)?.hint } else { nil }
    }

    /// What a password opened for a locked document.
    public struct Unsealed {
        public var doc: DocumentModel
        public var key: PackageCrypto.Key
        /// It's what the file holds now, not what the window held.
        public var isNewer: Bool
    }

    /// The window has edits that only an earlier password opens, and the person entered the file's new one.
    public struct EarlierPassword: LocalizedError, CustomStringConvertible {
        public var description: String {
            Loc.t(
                "That’s the file’s new password. This window has edits from before it: enter the earlier password first, then the new one."
            )
        }
        public var errorDescription: String? { description }
    }

    /// The window has a password that was set in it and that no save has put into the file, and the person entered
    /// the one from before.
    public struct PasswordBefore: LocalizedError, CustomStringConvertible {
        public var description: String {
            Loc.t(
                "That’s the password from before. A new one was set here, and it’s the one that opens this window. It goes into the file with the next save."
            )
        }
        public var errorDescription: String? { description }
    }

    /// Opens a locked document with the password the person entered: with what its `file` holds now, or, where
    /// that can't be, with what the window held (`sealed`), which `changed` is to be asked about. Throws when
    /// it opens neither. `before`: the encryption the file had when another password was set here, if that
    /// wasn't saved.
    public static func unseal(
        _ sealed: [String: Data], _ held: HeldContent, _ file: OnDisk, password: String,
        before: PackageCrypto.Info? = nil
    ) throws -> Unsealed {
        func open(_ files: [String: Data], isNewer: Bool) throws -> Unsealed {
            guard let info = PackageCrypto.info(files) else { throw PackageCrypto.CryptoError.damaged }
            let key = PackageCrypto.derive(password: password, info: info)
            let doc = try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key))
            return Unsealed(doc: doc, key: key, isNewer: isNewer)
        }
        var newer: Unsealed?
        if case .sealed(let files) = file, files != sealed { newer = try? open(files, isNewer: true) }
        if let newer, held != .unsaved { return newer }
        do {
            return try open(sealed, isNewer: false)
        } catch {
            guard let newer else { throw error }
            if before?.isSameKey(as: newer.key.info) == true { throw PasswordBefore() }
            throw EarlierPassword()
        }
    }

    /// Before `unlocked`: whatever that starts, no request is sent off this device and nothing is saved until
    /// `changed` and `diskChanged` have said what the file holds.
    public static func willUnlock(_ store: DocumentStore) {
        switch store.ai.fileDoubt {
        case .sealed, .changed, .notHere: break
        // Should it have gone meanwhile, it may still have had the lock.
        case .unread: store.doubtFile(.changed)
        case .unlocking, nil: store.doubtFile(.unlocking)
        }
    }

    /// The file has another password and isn't there now, so nothing can be told of the one entered.
    public struct FileAway: LocalizedError, CustomStringConvertible {
        public var description: String {
            Loc.t(
                "This document’s file can’t be found now. Enter its new password once it’s back, or save what’s here as another document."
            )
        }
        public var errorDescription: String? { description }
    }

    /// The person entered the password that the open document's file has now. It's the document's from here
    /// on, and what's kept beside the document follows, as when a version with another password is read.
    /// Returns what the file holds, for `diskChanged`; nil when it can't be told after all. Throws, with
    /// nothing changed, when it's another password.
    public static func takePassword(
        _ store: DocumentStore, _ password: String, of file: OnDisk, fileURL: URL?
    ) throws -> Unsealed? {
        if case .missing = file, store.ai.fileDoubt == .sealed { throw FileAway() }
        guard !store.fileSeal.isWithheld, case .sealed(let files) = opened(store, file) else { return nil }
        guard let info = PackageCrypto.info(files) else { throw PackageCrypto.CryptoError.damaged }
        let key = PackageCrypto.derive(password: password, info: info)
        let doc = try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key))
        let old = store.fileSeal.sealingKey
        if store.hasUnsavedPassword { store.sayPasswordDropped() }
        store.passwordGone = nil
        store.fileSeal = .key(key)
        store.fileInfos = [info]
        store.fileBefore = nil
        if let s = session(store) { s.center?.reseal(s, from: old) }
        settle(store, fileURL: fileURL, change: .init(old: old))
        store.onSealChange?()
        return Unsealed(doc: doc, key: key, isNewer: true)
    }
}

extension PackageCrypto.Info {
    /// Whether a password gives the same key with both.
    func isSameKey(as other: Self) -> Bool { salt == other.salt && iterations == other.iterations }
}

/// What a document's file had when a password was set for it here that no save has put into it yet.
struct FileBefore {
    /// Nil: it had none.
    var key: PackageCrypto.Key?

    /// The same while the document is locked: the key is sealed with the new one, so no key stays (D730).
    struct Sealed {
        var info: PackageCrypto.Info?
        var files: [String: Data]?
    }

    func sealed(with new: PackageCrypto.Key) -> Sealed {
        Sealed(info: key?.info, files: key.flatMap { try? PackageCrypto.wrap($0, with: new) })
    }

    init(key: PackageCrypto.Key?) { self.key = key }

    /// Nil when `new` isn't the password that was set.
    init?(_ sealed: Sealed, with new: PackageCrypto.Key) {
        if let info = sealed.info {
            guard let files = sealed.files, let key = try? PackageCrypto.unwrap(files, info, with: new) else {
                return nil
            }
            self.key = key
        }
    }
}

/// The checks of the saves of a document's own file, from their start to their end (OPN-527). `UIDocument` writes
/// away from the main thread, so this may be asked from any.
public final class SaveCheck: @unchecked Sendable {
    public enum Refusal: Sendable { case anotherPassword, changed }

    private let lock = NSLock()
    private var started = 0
    private var checks: [Int: SessionFile.FileCheck] = [:]
    /// What the saves under way wrote: it's in the file's place next, and is no change by another. Once they're
    /// over it's what's known of the file; an earlier one that's there later was put back by someone.
    private var own: [Written] = []
    private struct Written {
        var stamp: SessionFile.FileStamp
        /// What it holds, to tell the same with another date from a change as long.
        var digest: Data?
    }
    private var refusal: Refusal?
    private var reading: SessionFile.KnownFile?

    public init() {}

    /// A save is starting. Returns its number, for `ended`.
    public func begin(_ check: SessionFile.FileCheck) -> Int {
        lock.withLock {
            started += 1
            checks[started] = check
            return started
        }
    }

    public func ended(_ number: Int) {
        lock.withLock { checks[number] = nil }
    }

    /// Contents are about to take the file's place. Which save's they are isn't asked: none may go over what
    /// came since any of them began.
    public func run(original: URL? = nil) throws {
        let (checks, own) = lock.withLock { (Array(self.checks.values), self.own.map(\.stamp)) }
        do {
            for check in checks { try check.run(original: original, own: own) }
        } catch {
            lock.withLock { refusal = error is SessionFile.AnotherPassword ? .anotherPassword : .changed }
            throw error
        }
    }

    /// The last contents that were written.
    var last: SessionFile.FileStamp? { lock.withLock { own.last?.stamp } }

    /// Whether the files at `url`, whose stamp that is, are what one of these saves wrote, whatever their dates.
    /// `media`: the images and recordings it wrote.
    func wrote(_ stamp: SessionFile.FileStamp, at url: URL, media: [String: Data]) -> Bool {
        let own = lock.withLock { self.own }
        if own.contains(where: { $0.stamp == stamp }) { return true }
        let alike = own.filter {
            $0.digest != nil && $0.stamp.hasSizes(of: stamp)
                && stamp.hasMedia(of: $0.stamp, at: url, written: media)
        }
        guard !alike.isEmpty, let digest = stamp.digest(at: url) else { return false }
        return alike.contains { $0.digest == digest }
    }

    /// The document knows its file by what was written.
    func landed() {
        lock.withLock { if checks.isEmpty { own = [] } }
    }

    /// Whether that's what one of the saves under way wrote.
    func isOwn(_ stamp: SessionFile.FileStamp) -> Bool {
        lock.withLock { !checks.isEmpty && own.contains { $0.stamp == stamp } }
    }

    /// No save is under way.
    var isIdle: Bool { lock.withLock { checks.isEmpty } }

    /// The file as it was before the system read it, until the document takes what was read.
    public func willRead(_ url: URL) {
        let file = SessionFile.KnownFile(at: url)
        lock.withLock { reading = file }
    }

    /// That, once; nil when nothing was read since.
    public func didRead() -> SessionFile.KnownFile? {
        lock.withLock {
            defer { reading = nil }
            return reading
        }
    }

    /// Contents were written at `url`, beside the file.
    public func wrote(at url: URL) {
        guard let stamp = SessionFile.FileStamp(at: url) else { return }
        let written = Written(stamp: stamp, digest: stamp.digest(at: url))
        lock.withLock { own = own.suffix(3) + [written] }
    }

    /// Why a save was stopped since this was last asked.
    public func takeRefusal() -> Refusal? {
        lock.withLock {
            defer { refusal = nil }
            return refusal
        }
    }
}

/// What both apps say when an open document's file has another password.
@MainActor
public enum FilePassword {
    public static func title(_ name: String) -> String { Loc.f("“%@” has another password now", name) }
    /// The same question when the file can't be downloaded, or keeps changing: there's no password to enter.
    public static func title(_ name: String, _ store: DocumentStore) -> String {
        store.wantsFilePassword ? title(name) : Loc.f("“%@” can’t be saved now", name)
    }
    /// `store`: the document's. With its file gone, how to keep what's in the window comes first.
    public static func message(hint: String?, _ store: DocumentStore) -> String {
        if store.isFileAway || store.waitsForDownload, let why = store.saveRefusal { return why }
        // Also before it has gone on for long, when the document is closed.
        if store.isRestless, !store.wantsFilePassword { return DocumentStore.fileKeepsChanging(on: .current) }
        let why = Loc.t(
            "Its file was changed somewhere else and has another password. Until you enter it, nothing is saved over the file, and AI requests use only on-device models."
        )
        return hint.map { why + "\n\n" + Loc.f("Hint: %@", $0) } ?? why
    }
    /// The way out when the file is gone, can't be downloaded, or keeps changing (the Mac's).
    public static var saveAs: String { Loc.t("Save As…") }
    /// Unsaved edits go with the window.
    public static var closeAnyway: String { Loc.t("Close Without Saving") }
}
