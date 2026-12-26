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
    /// It's there, and can't be read.
    case unread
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
    private static func isMissing(_ url: URL) -> Bool {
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
            // Nothing is there to save over, but what was there may have had the lock.
            case .sealed: store.doubtFile(.unread)
            case .unlocking: store.noFileDoubt()
            case .unread, nil: break
            }
        }
        return nil
    }

    /// The file changed while the document is locked. Returns what the window holds from here on in place of
    /// `held`, when that was all in the file before; nil when it goes on holding what it does.
    /// What was edited here is merged after the unlock, and nothing is saved over the file until then.
    public static func changedWhileLocked(_ store: DocumentStore, _ file: OnDisk, held: HeldContent)
        -> [String: Data]?
    {
        switch file {
        case .missing, .unreadable: return nil
        case .sealed(let files) where held == .asRead && PackageCrypto.info(files) != nil: return files
        case .sealed, .document:
            store.doubtFile(.sealed)
            return nil
        }
    }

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
        if store.ai.fileDoubt != .sealed { store.doubtFile(.unlocking) }
    }

    /// The person entered the password that the open document's file has now. It's the document's from here
    /// on, and what's kept beside the document follows, as when a version with another password is read.
    /// Returns what the file holds, for `diskChanged`; nil when it can't be told after all. Throws, with
    /// nothing changed, when it's another password.
    public static func takePassword(
        _ store: DocumentStore, _ password: String, of file: OnDisk, fileURL: URL?
    ) throws -> Unsealed? {
        guard !store.fileSeal.isWithheld, case .sealed(let files) = opened(store, file) else { return nil }
        guard let info = PackageCrypto.info(files) else { throw PackageCrypto.CryptoError.damaged }
        let key = PackageCrypto.derive(password: password, info: info)
        let doc = try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key))
        let old = store.fileSeal.sealingKey
        store.passwordGone = nil
        store.fileSeal = .key(key)
        if let s = session(store) { s.center?.reseal(s, from: old) }
        settle(store, fileURL: fileURL, change: .init(old: old))
        store.onSealChange?()
        return Unsealed(doc: doc, key: key, isNewer: true)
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
