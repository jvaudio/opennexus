import CommonCrypto
import CryptoKit
import Foundation
import NexusCore

/// Password-protected packages (File › Set Password…, artboard 50).
///
/// An encrypted `.nexus` keeps a readable `manifest.json` (format, schema version, the
/// canvas ids, `"encrypted": true`, and an `encryption` block with the algorithm, KDF
/// parameters, salt and the optional hint) and one `encrypted.bin`: AES-256-GCM over a
/// zip of the ordinary package. The key comes from PBKDF2-SHA256. Nothing else is
/// written, so no topic text, asset or chat is readable without the password.
public enum PackageCrypto {
    public static let iterations = 600_000
    public static let payload = "encrypted.bin"

    public struct Info: Sendable, Equatable {
        public var salt: Data
        public var iterations: Int
        public var hint: String?
        public init(salt: Data, iterations: Int = PackageCrypto.iterations, hint: String? = nil) {
            self.salt = salt
            self.iterations = iterations
            self.hint = hint
        }

        /// A stable id for the Keychain entry (the salt is random per document).
        public var keychainAccount: String { salt.base64EncodedString() }

        /// Names the files beside the document that are sealed with this key, so that a copy with
        /// another password has files of its own (D788). It says nothing the salt doesn't.
        public var tag: String {
            SHA256.hash(data: salt).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
    }

    public enum CryptoError: Error, Equatable, CustomStringConvertible {
        case wrongPassword
        case damaged
        public var description: String {
            switch self {
            case .wrongPassword: "The password is incorrect."
            case .damaged: "The encrypted document is damaged."
            }
        }
    }

    /// A derived key, kept in memory so autosave doesn't re-run the KDF.
    public struct Key: Sendable {
        public let info: Info
        let key: SymmetricKey
    }

    public static func newInfo(hint: String?) -> Info {
        var salt = Data(count: 16)
        salt.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        return Info(salt: salt, hint: hint?.isEmpty == true ? nil : hint)
    }

    public static func derive(password: String, info: Info) -> Key {
        var out = Data(count: 32)
        let pw = Array(password.utf8)
        out.withUnsafeMutableBytes { o in
            info.salt.withUnsafeBytes { s in
                _ = CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), pw.map { Int8(bitPattern: $0) }, pw.count,
                    s.bindMemory(to: UInt8.self).baseAddress, info.salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(info.iterations), o.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        return Key(info: info, key: SymmetricKey(data: out))
    }

    /// The encrypted package for `files` (an ordinary package's files).
    public static func encrypt(_ files: [String: Data], with key: Key) throws -> [String: Data] {
        var z = ZipWriter()
        for name in files.keys.sorted() { z.add(name, files[name]!) }
        let sealed = try AES.GCM.seal(z.finish(), using: key.key)
        guard let combined = sealed.combined else { throw CryptoError.damaged }
        var manifest: [String: JSONValue] = [
            "format": "opennexus", "schemaVersion": 1, "encrypted": true,
            "encryption": .object([
                "algorithm": "AES-256-GCM", "kdf": "PBKDF2-SHA256", "iterations": .number(Double(key.info.iterations)),
                "salt": .string(key.info.salt.base64EncodedString()),
            ]),
        ]
        if let ids = try? manifestCanvases(files) { manifest["canvases"] = .array(ids.map { .string($0) }) }
        if let h = key.info.hint { manifest["hint"] = .string(h) }
        return ["manifest.json": CanonicalJSON.data(.object(manifest)), payload: combined]
    }

    static func manifestCanvases(_ files: [String: Data]) throws -> [String] {
        guard let m = files["manifest.json"],
            case .array(let ids)? = try CanonicalJSON.parse(m).objectValue?["canvases"]
        else { return [] }
        return ids.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
    }

    public static func isEncrypted(_ files: [String: Data]) -> Bool { files[payload] != nil }

    /// Whether the package at `url` is encrypted, told without reading what it holds.
    public static func isEncrypted(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appending(path: payload).path(percentEncoded: false))
    }

    /// The encryption parameters (and hint) from an encrypted package's manifest.
    public static func info(_ files: [String: Data]) -> Info? {
        guard let m = files["manifest.json"], let o = try? CanonicalJSON.parse(m).objectValue,
            let e = o["encryption"]?.objectValue, case .string(let salt)? = e["salt"], let s = Data(base64Encoded: salt)
        else { return nil }
        var iterations = PackageCrypto.iterations
        // Bounded, so a damaged manifest can't make opening hang (or trap converting).
        if case .number(let n)? = e["iterations"] {
            guard n.isFinite, n >= 1, n <= 10_000_000 else { return nil }
            iterations = Int(n)
        }
        var hint: String?
        if case .string(let h)? = o["hint"] { hint = h }
        return Info(salt: s, iterations: iterations, hint: hint)
    }

    /// The ordinary package inside.
    public static func decrypt(_ files: [String: Data], with key: Key) throws -> [String: Data] {
        guard let blob = files[payload] else { return files }
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(combined: blob)
        } catch {
            throw CryptoError.damaged
        }
        let zip: Data
        do {
            zip = try AES.GCM.open(box, using: key.key)
        } catch {
            throw CryptoError.wrongPassword
        }
        do {
            return try Zip.read(zip)
        } catch {
            throw CryptoError.damaged
        }
    }

    public static func decrypt(_ files: [String: Data], password: String) throws -> [String: Data] {
        guard let info = info(files) else { throw CryptoError.damaged }
        return try decrypt(files, with: derive(password: password, info: info))
    }

    // MARK: A key kept for later

    /// `inner` sealed with another key: a document's earlier key stays in memory only like this while it's locked.
    public static func wrap(_ inner: Key, with key: Key) throws -> [String: Data] {
        try encrypt(["key": inner.key.withUnsafeBytes { Data($0) }], with: key)
    }

    /// The key again, for the file that `info` describes.
    public static func unwrap(_ files: [String: Data], _ info: Info, with key: Key) throws -> Key {
        guard let raw = try decrypt(files, with: key)["key"], raw.count == 32 else { throw CryptoError.damaged }
        return Key(info: info, key: SymmetricKey(data: raw))
    }

    // MARK: Files beside the document

    /// What a sealed file is: the document it belongs to, what it's for, and which writing of it
    /// this is. Sealed with the content, so a file put in another's place can be told (OPN-365).
    public struct Binding: Sendable, Equatable {
        public var document: String
        public var role: String
        public var version: Int
        public init(document: String, role: String, version: Int) {
            self.document = document
            self.role = role
            self.version = version
        }

        var json: JSONValue {
            .object(["document": .string(document), "role": .string(role), "version": .number(Double(version))])
        }

        init?(json: JSONValue) {
            guard let o = json.objectValue, case .string(let document)? = o["document"],
                case .string(let role)? = o["role"], let version = Sealed.int(o["version"])
            else { return nil }
            self.init(document: document, role: role, version: version)
        }
    }

    /// How a bound file starts. The older form starts with its random nonce, so one starting
    /// like this by chance is a matter of 1 in 2^64.
    static let boundMagic = Array("ONXBOUND".utf8)

    /// `data` sealed with the document's key as `binding` says:
    ///
    ///     "ONXBOUND" | header length (UInt32, big-endian) | header | nonce (12) | ciphertext | tag (16)
    ///
    /// Everything before the nonce is the associated data: readable without the key, but not
    /// altered or taken off without the tag failing. The header also has the salt and iterations the
    /// key was derived with, so the password it had then opens it, whatever the document's is by
    /// now (D788).
    public static func seal(_ data: Data, with key: Key, as binding: Binding) throws -> Data {
        guard case .object(var o) = binding.json else { throw CryptoError.damaged }
        o["salt"] = .string(key.info.salt.base64EncodedString())
        o["iterations"] = .number(Double(key.info.iterations))
        let json = Data(CanonicalJSON.compact(.object(o)).utf8)
        var header = Data(boundMagic)
        withUnsafeBytes(of: UInt32(json.count).bigEndian) { header.append(contentsOf: $0) }
        header += json
        guard let c = try AES.GCM.seal(data, using: key.key, authenticating: header).combined else {
            throw CryptoError.damaged
        }
        return header + c
    }

    /// What a bound file says it is; nil for the older form. True once `open` has opened it.
    public static func binding(of data: Data) -> Binding? { bound(data)?.binding }

    /// What a bound file's key was derived with.
    public static func info(ofSealed data: Data) -> Info? { bound(data)?.info }

    private static func bound(_ data: Data) -> (header: Data, binding: Binding, info: Info, sealed: Data)? {
        let d = Data(data)  // indices from 0
        guard d.count >= 12, d.starts(with: boundMagic) else { return nil }
        let end = 12 + d[8..<12].reduce(0) { $0 << 8 | Int($1) }
        guard end <= d.count, let json = try? CanonicalJSON.parse(d[12..<end]), let b = Binding(json: json),
            case .string(let s)? = json.objectValue?["salt"], let salt = Data(base64Encoded: s), !salt.isEmpty,
            // Bounded, so a damaged header can't make opening hang.
            let iterations = Sealed.int(json.objectValue?["iterations"]), (1...10_000_000).contains(iterations)
        else { return nil }
        return (d[0..<end], b, Info(salt: salt, iterations: iterations), d[end...])
    }

    /// The form from before files were bound: nothing seals anything new like this.
    public static func seal(_ data: Data, with key: Key) throws -> Data {
        guard let c = try AES.GCM.seal(data, using: key.key).combined else { throw CryptoError.damaged }
        return c
    }

    /// What either `seal` made. Whether a bound file is the one expected is the caller's to check
    /// (`binding(of:)`).
    public static func open(_ data: Data, with key: Key) throws -> Data {
        do {
            if let b = bound(data) {
                return try AES.GCM.open(
                    try AES.GCM.SealedBox(combined: b.sealed), using: key.key, authenticating: b.header)
            }
            return try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: key.key)
        } catch {
            throw CryptoError.wrongPassword
        }
    }
}

// MARK: Recovery snapshots

/// A password was set or changed in this window. `old`: the key until then, if any.
public struct PasswordChange: Sendable {
    public var old: PackageCrypto.Key?
    public init(old: PackageCrypto.Key?) { self.old = old }
}

/// Recovery snapshots (Settings › Files & Backup, File › Revert To › Browse Recovery
/// Snapshots…): zipped copies of the package in Application Support, newest first.
public struct RecoverySnapshot: Sendable, Equatable, Identifiable {
    public var url: URL
    public var date: Date
    public var topics: Int
    public var encrypted: Bool
    /// Which key it's sealed with (`Info.tag`); nil for a plain one, or one from before D788.
    public var tag: String?
    public var id: URL { url }
    /// The document it's of: the name of its folder.
    public var documentID: String { url.deletingLastPathComponent().lastPathComponent }
    /// The time and the number of topics, as its file is named.
    var name: String { String(url.lastPathComponent.prefix { $0 != "." }) }
}

public enum SnapshotStore {
    public static let keep = 20

    /// Where a test keeps them instead of Application Support.
    @TaskLocal public static var testBase: URL?

    public static func directory(documentID: String, base: URL? = nil) -> URL {
        let root =
            base ?? testBase
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(
                path: "OpenNexus")
        return root.appending(path: "Snapshots").appending(path: documentID)
    }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f
    }()

    /// Writes a snapshot (`<UTC time>_<topics>t.nexuszip`, or `.nexuslock` when sealed with
    /// the document's key) and prunes to the newest `keep`.
    @discardableResult
    public static func write(
        _ files: [String: Data], documentID: String, topics: Int, date: Date = Date(), key: PackageCrypto.Key? = nil,
        base: URL? = nil
    ) throws -> URL {
        let dir = directory(documentID: documentID, base: base)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var z = ZipWriter()
        for name in files.keys.sorted() { z.add(name, files[name]!) }
        var data = z.finish()
        let name = "\(stamp.string(from: date))_\(topics)t"
        if let key { data = try PackageCrypto.seal(data, with: key, as: binding(documentID, name)) }
        let url = dir.appending(path: fileName(name, key))
        try data.write(to: url, options: .atomic)
        prune(documentID: documentID, key: key, base: base)
        return url
    }

    /// `name`: the time and the number of topics.
    private static func fileName(_ name: String, _ key: PackageCrypto.Key?) -> String {
        key.map { "\(name).\($0.info.tag).nexuslock" } ?? "\(name).nexuszip"
    }

    private static func binding(_ documentID: String, _ name: String) -> PackageCrypto.Binding {
        .init(document: documentID, role: "snapshot \(name)", version: 1)
    }

    /// Added to the name of a snapshot that couldn't be opened, when it's set aside.
    static let unopened = "unopened"

    /// What `settle` couldn't do.
    public struct Unconverted: Sendable, Equatable {
        /// Not written in its new form (the disk is full, say): still there as it was.
        public var unwritten: [RecoverySnapshot] = []
        /// No key at hand opens it: renamed, so it isn't offered, and kept.
        public var setAside: [RecoverySnapshot] = []
        public init() {}
    }

    /// The snapshots of a document whose key is `key` (nil: it has no password): its own, and those
    /// from before their key was in their names. Those of a copy with another password, or of this
    /// document's earlier ones, aren't among them.
    public static func list(documentID: String, for key: PackageCrypto.Key?, base: URL? = nil) -> [RecoverySnapshot] {
        let all = list(documentID: documentID, base: base)
        let own = all.filter { $0.encrypted ? $0.tag == nil || $0.tag == key?.info.tag : key == nil }
        guard key != nil else { return own }
        // Not sealed yet, or a copy's that has no password.
        let names = Set(own.map(\.name))
        return (own + all.filter { !$0.encrypted && !names.contains($0.name) }).sorted { $0.date > $1.date }
    }

    /// A document's snapshots are sealed with its `key` (D786). `change`: it was set or changed here, and
    /// those sealed with the old one are sealed again. Nil: the document opened, and those that aren't
    /// sealed yet are. Only the document's own key and the one it had until `change` open anything,
    /// and nothing sealed is ever written in the clear (D863). What was sealed with the old key stays
    /// beside the new, since a copy may still have that password (D788). Plain ones go once they're
    /// sealed, unless they're `another` document's.
    /// `source`: the id it had, when it was a copy and has just been given its own.
    /// `write`: how a file is written (tests make it fail).
    public static func settle(
        documentID: String, key: PackageCrypto.Key, another: Bool, change: PasswordChange?,
        from source: String? = nil, base: URL? = nil,
        write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) -> Unconverted {
        var left = Unconverted()
        let dir = directory(documentID: documentID, base: base)
        let all = list(documentID: source ?? documentID, base: base)
        // What was another document's under the old id stays as it is.
        let mayRemove = !another && source == nil
        if source != nil, !all.isEmpty {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        /// Writes it unless it's there, whole, already (an attempt that was cut short).
        func put(_ content: Data, _ name: String, _ k: PackageCrypto.Key) -> Bool {
            let url = dir.appending(path: fileName(name, k))
            func holds() -> Bool {
                (try? Data(contentsOf: url)).flatMap { try? PackageCrypto.open($0, with: k) } == content
            }
            if holds() { return true }
            guard let sealed = try? PackageCrypto.seal(content, with: k, as: binding(documentID, name)) else {
                return false
            }
            return (try? write(sealed, url)) != nil && holds()
        }

        for s in all {
            if !s.encrypted {
                guard let data = try? Data(contentsOf: s.url), put(data, s.name, key),
                    !mayRemove || (try? FileManager.default.removeItem(at: s.url)) != nil
                else {
                    left.unwritten.append(s)
                    continue
                }
            } else if let tag = s.tag {
                guard let old = change?.old, tag == old.info.tag else { continue }
                guard let data = try? Data(contentsOf: s.url), belongs(data, to: s),
                    let content = try? PackageCrypto.open(data, with: old), put(content, s.name, key)
                else {
                    left.unwritten.append(s)
                    continue
                }
            } else if let data = try? Data(contentsOf: s.url), belongs(data, to: s),
                let (content, k) = [key, change?.old].compactMap({ $0 }).lazy
                    .compactMap({ k in (try? PackageCrypto.open(data, with: k)).map { ($0, k) } }).first
            {
                // From before a snapshot said what it is. Also with its own key, whose salt is then
                // kept with it, unless it's a copy's.
                guard put(content, s.name, key) else {
                    left.unwritten.append(s)
                    continue
                }
                if source == nil, put(content, s.name, k) { try? FileManager.default.removeItem(at: s.url) }
            } else if change != nil, source == nil {
                if mayRemove, setAside(s) { left.setAside.append(s) } else { left.unwritten.append(s) }
            }
        }
        if !all.isEmpty { prune(documentID: documentID, key: key, base: base) }
        return left
    }

    /// Copies the snapshots kept for `source` to `documentID`, a document with an id of its own from now
    /// on (D876): those its own keys `open` open, and plain ones, written as its file will be (`seal`).
    /// What's sealed is never written in the clear (D863). False when one couldn't be written.
    public static func take(
        from source: String, to documentID: String, open: [PackageCrypto.Key], seal: PackageCrypto.Key?,
        base: URL? = nil
    ) -> Bool {
        let dir = directory(documentID: documentID, base: base)
        // Sealed ones first: a plain one of the same moment is from before it was sealed.
        let all = list(documentID: source, base: base).sorted { $0.encrypted && !$1.encrypted }
        for s in all where !s.encrypted || seal != nil {
            guard var data = try? Data(contentsOf: s.url) else { continue }
            if s.encrypted {
                // One that's damaged, or that another password sealed, stays where it is.
                let keys = open.filter { s.tag == nil || s.tag == $0.info.tag }
                guard belongs(data, to: s),
                    let content = keys.lazy.compactMap({ try? PackageCrypto.open(data, with: $0) }).first
                else { continue }
                data = content
            }
            let to = dir.appending(path: fileName(s.name, seal))
            guard !FileManager.default.fileExists(atPath: to.path(percentEncoded: false)) else { continue }
            do {
                if let seal { data = try PackageCrypto.seal(data, with: seal, as: binding(documentID, s.name)) }
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: to, options: .atomic)
            } catch {
                return false
            }
        }
        return true
    }

    /// The names of those kept for that id that a document with `key` isn't shown: sealed with another
    /// one, or set aside.
    public static func hidden(documentID: String, for key: PackageCrypto.Key?, base: URL? = nil) -> [String] {
        let tag = key?.info.tag
        let aside = allSetAside(directory(documentID: documentID, base: base)).map(\.lastPathComponent)
        return others(documentID, tag, base).map(\.url.lastPathComponent)
            + aside.filter { name in tag.map { !name.contains(".\($0).nexuslock.") } ?? true }
    }

    private static func others(_ documentID: String, _ tag: String?, _ base: URL?) -> [RecoverySnapshot] {
        list(documentID: documentID, base: base).filter { $0.tag != nil && $0.tag != tag }
    }

    /// The latest five of those that aren't shown in another form either are linked under a name that
    /// doesn't age out (D790). The files themselves aren't read or changed, as they may be a copy's.
    /// Only for a document with a password, which can't open them. Those that stay sealed because a
    /// password was removed go when they're too old, as they would have with it (OPN-385).
    public static func keepHidden(documentID: String, for key: PackageCrypto.Key, base: URL? = nil) {
        let shown = Set(list(documentID: documentID, for: key, base: base).map(\.name))
        let missing = others(documentID, key.info.tag, base).filter { !shown.contains($0.name) }
        for s in missing.prefix(unopenedKept) {
            try? FileManager.default.linkItem(at: s.url, to: s.url.appendingPathExtension(unopened))
        }
        for old in allSetAside(directory(documentID: documentID, base: base)).dropFirst(unopenedKept) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    /// Whether any snapshot is sealed with that key, whichever document it's of (a copy may have an id
    /// of its own by now). One that doesn't say what it's sealed with (from before D788) counts.
    public static func keepsAny(sealedWith info: PackageCrypto.Info, documentID: String, base: URL? = nil) -> Bool {
        let root = directory(documentID: documentID, base: base).deletingLastPathComponent()
        guard let ids = Self.names(in: root) else { return true }
        return ids.contains { id in
            guard let names = Self.names(in: root.appending(path: id)) else { return true }
            return names.contains { name in
                name.contains(".\(info.tag).") || name.split(separator: ".").dropFirst().first == "nexuslock"
            }
        }
    }

    /// The names in a folder: none when there's no such folder, nil when it can't be read.
    public static func names(in folder: URL) -> [String]? {
        let path = folder.path(percentEncoded: false)
        if let names = try? FileManager.default.contentsOfDirectory(atPath: path) { return names }
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && isFolder.boolValue ? nil : []
    }

    /// How many are kept set aside for a document.
    static let unopenedKept = 5

    /// Those set aside, newest first: their names start with the time.
    private static func allSetAside(_ dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))) ?? []
        return names.filter { $0.contains(".nexuslock.\(unopened)") }.sorted(by: >).map { dir.appending(path: $0) }
    }

    /// Whether a sealed snapshot is the one its name says.
    private static func belongs(_ data: Data, to s: RecoverySnapshot) -> Bool {
        guard let b = PackageCrypto.binding(of: data) else { return s.tag == nil }
        return b == binding(s.documentID, s.name)
    }

    private static func setAside(_ s: RecoverySnapshot) -> Bool {
        var to = s.url.appendingPathExtension(unopened)
        var n = 2
        while FileManager.default.fileExists(atPath: to.path(percentEncoded: false)) {
            to = s.url.appendingPathExtension("\(unopened)-\(n)")
            n += 1
        }
        return (try? FileManager.default.moveItem(at: s.url, to: to)) != nil
    }

    /// Every one kept under that id, whatever it's sealed with, newest first.
    public static func list(documentID: String, base: URL? = nil) -> [RecoverySnapshot] {
        let dir = directory(documentID: documentID, base: base)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { u in
            guard ["nexuszip", "nexuslock"].contains(u.pathExtension) else { return nil }
            let name = u.deletingPathExtension().lastPathComponent.split(separator: ".")
            guard let parts = name.first?.split(separator: "_") else { return nil }
            guard parts.count == 2, let d = stamp.date(from: String(parts[0])) else { return nil }
            return RecoverySnapshot(
                url: u, date: d, topics: Int(parts[1].dropLast()) ?? 0, encrypted: u.pathExtension == "nexuslock",
                tag: name.count == 2 ? String(name[1]) : nil)
        }
        .sorted { $0.date > $1.date }
    }

    /// Bytes used by every document's snapshots.
    public static func usage(base: URL? = nil) -> Int64 {
        let root = directory(documentID: "x", base: base).deletingLastPathComponent()
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let u as URL in e { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return total
    }

    /// The most recently snapshotted document's snapshots (Settings › Files & Backup).
    public static func allRecent(base: URL? = nil) -> [RecoverySnapshot] {
        let root = directory(documentID: "x", base: base).deletingLastPathComponent()
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        // One that was sealed again when the password changed is there twice: the later file.
        func written(_ s: RecoverySnapshot) -> Date {
            (try? s.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        let lists = ids.map { id in
            Dictionary(grouping: list(documentID: id, base: base), by: \.name).values
                .compactMap { $0.max { written($0) < written($1) } }.sorted { $0.date > $1.date }
        }
        .filter { !$0.isEmpty }
        return lists.max { ($0.first?.date ?? .distantPast) < ($1.first?.date ?? .distantPast) } ?? []
    }

    /// Removes snapshots older than `days` (Settings › Keep snapshots for).
    public static func prune(olderThan days: Double, base: URL? = nil) {
        let root = directory(documentID: "x", base: base).deletingLastPathComponent()
        let cutoff = Date().addingTimeInterval(-days * 86_400)
        for id in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] {
            for s in list(documentID: id, base: base) where s.date < cutoff {
                try? FileManager.default.removeItem(at: s.url)
            }
        }
    }

    public static func deleteAll(base: URL? = nil) {
        try? FileManager.default.removeItem(at: directory(documentID: "x", base: base).deletingLastPathComponent())
    }

    /// Keeps the newest of those sealed with `key` (nil: of the plain ones).
    static func prune(documentID: String, key: PackageCrypto.Key?, base: URL?) {
        let own = list(documentID: documentID, base: base).filter {
            $0.encrypted == (key != nil) && $0.tag == key?.info.tag
        }
        for s in own.dropFirst(keep) { try? FileManager.default.removeItem(at: s.url) }
    }

    public static func read(_ s: RecoverySnapshot, key: PackageCrypto.Key? = nil) throws -> [String: Data] {
        var data = try Data(contentsOf: s.url)
        if s.encrypted {
            guard let key else { throw PackageCrypto.CryptoError.wrongPassword }
            guard belongs(data, to: s) else { throw PackageCrypto.CryptoError.damaged }
            data = try PackageCrypto.open(data, with: key)
        }
        return try Zip.read(data)
    }
}
