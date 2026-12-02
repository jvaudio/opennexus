import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat

/// OPN-173: the document's AI lock in the file, as `"ai": {"localOnly": true}` in the
/// manifest, absent when false, kept by an app that doesn't know it.
@Suite struct AILockFormatTests {
    static func manifest(_ files: [String: Data]) throws -> JSONValue {
        try CanonicalJSON.parse(try #require(files["manifest.json"]))
    }

    static func locked(_ on: Bool = true) -> DocumentModel {
        var doc = launchPlanDocument()
        doc.aiLocalOnly = on
        return doc
    }

    @Test func theLockRoundTripsThroughTheFile() throws {
        let files = NexusPackage.files(for: Self.locked())
        let m = try Self.manifest(files)
        #expect(m["ai"] == ["localOnly": true])
        #expect(SchemaValidator.bundled.validate(package: files).isEmpty)
        let back = try NexusPackage.read(files: files)
        #expect(back.aiLocalOnly)
        #expect(back.manifestExtra["ai"] == ["localOnly": true], "kept where the model keeps it")
        #expect(NexusPackage.files(for: back) == files, "written back byte for byte")
        // Unlocking writes it away again.
        var open = back
        open.aiLocalOnly = false
        #expect(try Self.manifest(NexusPackage.files(for: open))["ai"] == nil)
        // And in an encrypted package, inside the sealed part.
        let key = PackageCrypto.derive(password: "pw12", info: PackageCrypto.newInfo(hint: nil))
        let sealed = try PackageCrypto.encrypt(files, with: key)
        #expect(try NexusPackage.read(files: PackageCrypto.decrypt(sealed, with: key)).aiLocalOnly)
    }

    /// Off is the default and writes nothing: the manifest is as it was before the lock.
    @Test func theLockIsAbsentWhenOff() throws {
        #expect(!DocumentModel.blank().aiLocalOnly && !DocumentModel.newDocumentsStayLocal)
        let files = NexusPackage.files(for: Self.locked(false))
        let m = try Self.manifest(files)
        #expect(m["ai"] == nil)
        let keys = try #require(m.objectValue).keys.sorted()
        #expect(keys == ["app", "canvases", "encrypted", "format", "schemaVersion"])
        #expect(try !NexusPackage.read(files: files).aiLocalOnly)
        // A manifest written by a later version, with other `ai` keys: they're kept, locked or not.
        var later = Self.locked(false)
        later.manifestExtra["ai"] = ["provider": "apple"]
        #expect(try Self.manifest(NexusPackage.files(for: later))["ai"] == ["provider": "apple"])
        later.aiLocalOnly = true
        let both = NexusPackage.files(for: later)
        #expect(try Self.manifest(both)["ai"] == ["localOnly": true, "provider": "apple"])
        let read = try NexusPackage.read(files: both)
        #expect(read.aiLocalOnly && read.manifestExtra["ai"] == ["localOnly": true, "provider": "apple"])
        #expect(NexusPackage.files(for: read) == both)
    }

    /// The published schema declares the field and its type; a manifest that has it, and one
    /// that doesn't, are both valid.
    @Test func theSchemaDeclaresTheLock() throws {
        let v = SchemaValidator.bundled
        let base: [String: JSONValue] = ["format": "opennexus", "schemaVersion": 1, "canvases": ["c1"]]
        func with(_ ai: JSONValue) -> JSONValue {
            var o = base
            o["ai"] = ai
            return .object(o)
        }
        #expect(v.validate(.object(base), definition: "manifest").isEmpty)
        #expect(v.validate(with(["localOnly": true]), definition: "manifest").isEmpty)
        #expect(v.validate(with(["localOnly": false, "later": 1]), definition: "manifest").isEmpty)
        #expect(!v.validate(with(["localOnly": "yes"]), definition: "manifest").isEmpty)
        #expect(!v.validate(with("on"), definition: "manifest").isEmpty)
        let ai = try #require(v.schema["$defs"]?["manifest"]?["properties"]?["ai"])
        #expect(ai["properties"]?["localOnly"]?["type"] == "boolean")
    }

    /// An app from before the lock (0.5, or 0.6 before R2) reads the manifest's keys it knows
    /// and keeps the rest (`manifestExtra`), so the lock survives its save; its schema, which
    /// doesn't name `ai`, accepts the file. Both done here as that app does them.
    @Test func anOlderAppKeepsTheLock() throws {
        let files = NexusPackage.files(for: Self.locked())
        // The older reader: format, schemaVersion, app, encrypted and canvases, then the rest.
        var r = try ObjectReader(try Self.manifest(files), path: "manifest")
        _ = try r.optionalString("format")
        _ = try r.optionalInt("schemaVersion")
        _ = try r.optionalString("app")
        let encrypted = try r.bool("encrypted", default: false)
        let canvases = try r.strings("canvases")
        let kept = r.leftovers
        #expect(kept["ai"] == ["localOnly": true])
        // The older writer: the kept keys, then the ones it knows.
        var w = ObjectWriter(extra: kept)
        w.set("format", DocumentModel.formatName)
        w.set("schemaVersion", .number(Double(DocumentModel.schemaVersion)))
        w.set("app", NexusPackage.appVersion)
        w.set("canvases", canvases, omitEmpty: false)
        w.set("encrypted", .bool(encrypted))
        var saved = files
        saved["manifest.json"] = CanonicalJSON.data(w.value)
        #expect(saved == files, "the older app's save is the same file")
        #expect(try NexusPackage.read(files: saved).aiLocalOnly)

        // The older schema: today's without `ai`. It still accepts the locked manifest.
        guard case .object(var root) = SchemaValidator.bundled.schema, case .object(var defs)? = root["$defs"],
            case .object(var manifest)? = defs["manifest"], case .object(var properties)? = manifest["properties"]
        else {
            Issue.record("the schema's manifest has no properties")
            return
        }
        properties.removeValue(forKey: "ai")
        manifest["properties"] = .object(properties)
        defs["manifest"] = .object(manifest)
        root["$defs"] = .object(defs)
        let older = SchemaValidator(schema: .object(root))
        #expect(older.schema["$defs"]?["manifest"]?["properties"]?["ai"] == nil)
        #expect(older.validate(package: files).isEmpty)
    }

    /// The property itself fails closed (delta review D4): whatever a writer put under
    /// `manifestExtra["ai"]`, only an absent key, null or false reads as unlocked.
    @Test func theFlagsGetterFailsClosed() {
        var doc = Self.locked(false)
        for odd: JSONValue in [
            ["localOnly": "yes"], ["localOnly": "false"], ["localOnly": 0], ["localOnly": [:]], ["localOnly": [false]],
            "on", 0, .bool(false), [false], ["localOnly": true],
        ] {
            doc.manifestExtra["ai"] = odd
            #expect(doc.aiLocalOnly, "\(odd)")
        }
        for off: JSONValue in [.null, [:], ["localOnly": .null], ["localOnly": false], ["later": 1]] {
            doc.manifestExtra["ai"] = off
            #expect(!doc.aiLocalOnly, "\(off)")
        }
        doc.manifestExtra.removeValue(forKey: "ai")
        #expect(!doc.aiLocalOnly)
        // The control can still unlock an odd value: the setter writes it in its one form.
        doc.manifestExtra["ai"] = "on"
        doc.aiLocalOnly = false
        #expect(!doc.aiLocalOnly && doc.manifestExtra["ai"] == nil)
    }

    /// A lock that can't be read counts as locked, and is written back as locked.
    @Test func anUnreadableLockReadsAsLocked() throws {
        let plain = NexusPackage.files(for: Self.locked(false))
        var m = try #require(try Self.manifest(plain).objectValue)
        for odd: JSONValue in [["localOnly": "yes"], ["localOnly": 1], "on", 1, ["localOnly": [true]]] {
            m["ai"] = odd
            var files = plain
            files["manifest.json"] = CanonicalJSON.data(.object(m))
            let doc = try NexusPackage.read(files: files)
            #expect(doc.aiLocalOnly, "\(odd)")
            #expect(try Self.manifest(NexusPackage.files(for: doc))["ai"]?["localOnly"] == true, "\(odd)")
        }
        // Null, or an `ai` with no `localOnly`, is unlocked.
        for off: JSONValue in [.null, [:], ["localOnly": .null]] {
            m["ai"] = off
            var files = plain
            files["manifest.json"] = CanonicalJSON.data(.object(m))
            #expect(try !NexusPackage.read(files: files).aiLocalOnly, "\(off)")
        }
    }
}
