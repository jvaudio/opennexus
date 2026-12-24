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
    /// altered or taken off without the tag failing.
    public static func seal(_ data: Data, with key: Key, as binding: Binding) throws -> Data {
        let json = Data(CanonicalJSON.compact(binding.json).utf8)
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

    private static func bound(_ data: Data) -> (header: Data, binding: Binding, sealed: Data)? {
        let d = Data(data)  // indices from 0
        guard d.count >= 12, d.starts(with: boundMagic) else { return nil }
        let end = 12 + d[8..<12].reduce(0) { $0 << 8 | Int($1) }
        guard end <= d.count, let json = try? CanonicalJSON.parse(d[12..<end]), let b = Binding(json: json)
        else { return nil }
        return (d[0..<end], b, d[end...])
    }

    /// Opaque bytes for a recovery snapshot of an encrypted document (same key), bound to
    /// nothing.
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

/// Recovery snapshots (Settings › Files & Backup, File › Revert To › Browse Recovery
/// Snapshots…): zipped copies of the package in Application Support, newest first.
public struct RecoverySnapshot: Sendable, Equatable, Identifiable {
    public var url: URL
    public var date: Date
    public var topics: Int
    public var encrypted: Bool
    public var id: URL { url }
    /// The document it's of: the name of its folder.
    public var documentID: String { url.deletingLastPathComponent().lastPathComponent }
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
        if let key { data = try PackageCrypto.seal(data, with: key) }
        let url = dir.appending(path: "\(stamp.string(from: date))_\(topics)t.\(key == nil ? "nexuszip" : "nexuslock")")
        try data.write(to: url, options: .atomic)
        prune(documentID: documentID, base: base)
        return url
    }

    /// Added to the name of a snapshot that couldn't be opened, when it's set aside.
    static let unopened = "unopened"

    /// What `convert` couldn't do.
    public struct Unconverted: Sendable, Equatable {
        /// Not written in its new form (the disk is full, say): still there as it was.
        public var unwritten: [RecoverySnapshot] = []
        /// Neither key opens it, or the new form of a sealed one couldn't be written and its key
        /// is going: renamed, so it isn't offered, and never deleted.
        public var setAside: [RecoverySnapshot] = []
    }

    /// The document's password was set, changed or removed: its snapshots follow (D786). Plain ones
    /// are sealed with `key`, those sealed with `old` are sealed with `key` instead, and with no
    /// `key` they're written back plain. Each stays as it was until its new form is on disk and
    /// has been read back. `write`: how a file is written (tests make it fail).
    public static func convert(
        documentID: String, to key: PackageCrypto.Key?, from old: PackageCrypto.Key?, base: URL? = nil,
        write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) -> Unconverted {
        var left = Unconverted()
        for s in list(documentID: documentID, base: base) where s.encrypted || key != nil {
            guard let data = try? Data(contentsOf: s.url) else {
                left.unwritten.append(s)
                continue
            }
            if s.encrypted, let key, (try? PackageCrypto.open(data, with: key)) != nil { continue }
            var content: Data? = data
            if s.encrypted { content = old.flatMap { try? PackageCrypto.open(data, with: $0) } }
            if let content, replace(s, with: content, key: key, write: write) { continue }
            if s.encrypted, setAside(s) { left.setAside.append(s) } else { left.unwritten.append(s) }
        }
        return left
    }

    /// Seals the snapshots still plain of a document that has a password: an earlier version left
    /// them, or they couldn't be written when it was set. Those already sealed are left alone.
    public static func sealPlain(
        documentID: String, key: PackageCrypto.Key, base: URL? = nil,
        write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) -> Unconverted {
        var left = Unconverted()
        for s in list(documentID: documentID, base: base) where !s.encrypted {
            guard let data = try? Data(contentsOf: s.url), replace(s, with: data, key: key, write: write) else {
                left.unwritten.append(s)
                continue
            }
        }
        return left
    }

    private static func replace(
        _ s: RecoverySnapshot, with content: Data, key: PackageCrypto.Key?, write: (Data, URL) throws -> Void
    ) -> Bool {
        let url = s.url.deletingPathExtension().appendingPathExtension(key == nil ? "nexuszip" : "nexuslock")
        func holds() -> Bool {
            guard let d = try? Data(contentsOf: url) else { return false }
            guard let key else { return d == content }
            return (try? PackageCrypto.open(d, with: key)) == content
        }
        // Left by an attempt that was cut short before the old form went.
        if url == s.url || !holds() {
            // Another snapshot of that second, sealed with a key that isn't this one.
            if url != s.url, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) { return false }
            var out = content
            if let key {
                guard let sealed = try? PackageCrypto.seal(content, with: key) else { return false }
                out = sealed
            }
            guard (try? write(out, url)) != nil, holds() else { return false }
        }
        return url == s.url || (try? FileManager.default.removeItem(at: s.url)) != nil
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

    public static func list(documentID: String, base: URL? = nil) -> [RecoverySnapshot] {
        let dir = directory(documentID: documentID, base: base)
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { u in
            guard ["nexuszip", "nexuslock"].contains(u.pathExtension) else { return nil }
            let parts = u.deletingPathExtension().lastPathComponent.split(separator: "_")
            guard parts.count == 2, let d = stamp.date(from: String(parts[0])) else { return nil }
            return RecoverySnapshot(
                url: u, date: d, topics: Int(parts[1].dropLast()) ?? 0, encrypted: u.pathExtension == "nexuslock")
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
        let lists = ids.map { list(documentID: $0, base: base) }.filter { !$0.isEmpty }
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

    public static func prune(documentID: String, keep: Int = SnapshotStore.keep, base: URL? = nil) {
        for s in list(documentID: documentID, base: base).dropFirst(keep) {
            try? FileManager.default.removeItem(at: s.url)
        }
    }

    public static func read(_ s: RecoverySnapshot, key: PackageCrypto.Key? = nil) throws -> [String: Data] {
        var data = try Data(contentsOf: s.url)
        if s.encrypted {
            guard let key else { throw PackageCrypto.CryptoError.wrongPassword }
            data = try PackageCrypto.open(data, with: key)
        }
        return try Zip.read(data)
    }
}
