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
    /// It changed while the document was locked, with the password it had or without any: the unlock reads it.
    /// Nothing is saved until then.
    case changed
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
        case document(DocumentModel)
        case sealed([String: Data])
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

    /// Whether `url` is, or may be, the document's own file. Another place where nothing is yet isn't.
    public static func isOwnFile(_ fileURL: URL?, _ url: URL) -> Bool {
        guard let fileURL else { return false }
        return switch CollabCenter.match(fileURL, url) {
        case .same: true
        case .different: false
        case .unknown: !isMissing(url)
        }
    }

    /// The `file` with what the keys in memory open: the document's, and the one its file has until the next
    /// save writes it with another, or none.
    static func opened(_ store: DocumentStore, _ file: OnDisk) -> OnDisk {
        var file = file
        for key in [store.fileSeal.key, store.fileSeal.sealingKey] {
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
        switch opened(store, file) {
        case .document(let doc): return doc
        case .sealed: store.doubtFile(.sealed)
        // What it held when it was last seen may still come back.
        case .unreadable: if store.ai.fileDoubt != .sealed { store.doubtFile(.unread) }
        case .missing:
            switch store.ai.fileDoubt {
            // It may be back any moment, as when a sync service puts it in place again, and a save that didn't
            // hear of that would go over it. The document can be saved somewhere else meanwhile.
            case .sealed: break
            // Nothing is there to save over, but what was there may have had the lock.
            case .changed: store.doubtFile(.unread)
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
        case .document:
            store.doubtFile(.changed)
            return nil
        case .sealed(let files):
            let info = PackageCrypto.info(files)
            if held == .asRead, info != nil { return files }
            let isSame = info.map { info in PackageCrypto.info(sealed)?.isSameKey(as: info) == true } ?? false
            store.doubtFile(isSame ? .changed : .sealed)
            return nil
        }
    }

    // MARK: Just before a save is in place

    /// The file has a password that this window doesn't know. Saving stopped short of it.
    public struct AnotherPassword: LocalizedError {
        public var errorDescription: String? { DocumentStore.anotherPassword }
    }

    /// Checks the document's own file once a save has made its contents, just before they take its place
    /// (OPN-527): a password that it was given since the save began isn't lost, nor is what's in it. Only its
    /// readable header is looked at, so a change made with a password that's known here isn't noticed.
    public struct FileCheck: Sendable {
        let url: URL
        /// Those the file may have as far as this window knows.
        let known: [PackageCrypto.Info]

        public func callAsFunction() throws {
            guard PackageCrypto.isEncrypted(at: url) else { return }
            // Encrypted, and it doesn't say how: that's no password known here either.
            let manifest = try? Data(contentsOf: url.appending(path: "manifest.json"))
            let info = manifest.flatMap { PackageCrypto.info(["manifest.json": $0]) }
            guard let info, known.contains(where: { $0.isSameKey(as: info) }) else { throw AnotherPassword() }
        }
    }

    /// The check for a save that's starting. `sealed`: what a locked window holds, which it writes.
    public static func fileCheck(_ store: DocumentStore, at url: URL, sealed: [String: Data]?) -> FileCheck {
        let keys = [store.fileSeal.key, store.fileSeal.sealingKey].compactMap { $0?.info }
        let underWay = store.savingAs.values.compactMap { $0 }
        let held = sealed.flatMap { PackageCrypto.info($0) }
        return FileCheck(url: url, known: keys + store.fileInfos + underWay + (held.map { [$0] } ?? []))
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

    /// Opens a locked document with the password the person entered: with what its `file` holds now, or, where
    /// that can't be, with what the window held (`sealed`), which `changed` is to be asked about. Throws when
    /// it opens neither.
    public static func unseal(_ sealed: [String: Data], _ held: HeldContent, _ file: OnDisk, password: String) throws
        -> Unsealed
    {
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
            if newer != nil { throw EarlierPassword() }
            throw error
        }
    }

    /// Before `unlocked`: whatever that starts, no request is sent off this device and nothing is saved until
    /// `changed` and `diskChanged` have said what the file holds.
    public static func willUnlock(_ store: DocumentStore) {
        switch store.ai.fileDoubt {
        case .sealed, .changed: break
        // Should it have gone meanwhile, it may still have had the lock.
        case .unread: store.doubtFile(.changed)
        case .unlocking, nil: store.doubtFile(.unlocking)
        }
    }

    /// The file has another password and isn't there now, so nothing can be told of the one entered.
    public struct FileAway: LocalizedError, CustomStringConvertible {
        public var description: String {
            Loc.t("This document’s file can’t be found now. Enter its new password once it’s back.")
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
        store.passwordGone = nil
        store.fileSeal = .key(key)
        store.fileInfos = [info]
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

/// The check of the save that's starting or under way, for `UIDocument`, which writes away from the main thread.
public final class SaveCheck: @unchecked Sendable {
    private let lock = NSLock()
    private var check: SessionFile.FileCheck?
    private var wasRefused = false

    public init() {}

    /// A save is starting; nil when it isn't one of the document's own file.
    public func begin(_ check: SessionFile.FileCheck?) {
        lock.withLock { self.check = check }
    }

    /// The contents are about to take the file's place.
    public func run() throws {
        let check = lock.withLock { self.check }
        do {
            try check?()
        } catch {
            lock.withLock { wasRefused = true }
            throw error
        }
    }

    /// Whether a save was stopped since this was last asked.
    public func takeRefusal() -> Bool {
        lock.withLock {
            defer { wasRefused = false }
            return wasRefused
        }
    }
}

/// What both apps say when an open document's file has another password.
@MainActor
public enum FilePassword {
    public static func title(_ name: String) -> String { Loc.f("“%@” has another password now", name) }
    public static func message(hint: String?) -> String {
        let why = Loc.t(
            "Its file was changed somewhere else and has another password. Until you enter it, nothing is saved over the file, and AI requests use only on-device models."
        )
        return hint.map { why + "\n\n" + Loc.f("Hint: %@", $0) } ?? why
    }
    /// Unsaved edits go with the window.
    public static var closeAnyway: String { Loc.t("Close Without Saving") }
}
