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

    // MARK: In every file with content (OPN-548, D936)

    static func file(_ files: [String: Data], _ name: String) throws -> JSONValue {
        try CanonicalJSON.parse(try #require(files[name], "\(name)"))
    }

    static func edited(_ files: [String: Data], _ name: String, _ body: (inout [String: JSONValue]) -> Void) throws
        -> [String: Data]
    {
        var (files, o) = (files, try #require(try file(files, name).objectValue))
        body(&o)
        files[name] = CanonicalJSON.data(.object(o))
        return files
    }

    /// Three canvases and a chat.
    static func full(_ on: Bool) -> DocumentModel {
        let ids = ["c1", "c2", "c3"]
        var doc = DocumentModel(canvases: ids.map { Canvas(id: CanvasID($0), title: $0, rootText: $0) })
        doc.aiLocalOnly = on
        var chat = AIChat(id: "q", title: "Chat")
        chat.messages = [AIMessage(role: "user", text: "Question")]
        doc.chats = [chat]
        return doc
    }
    static let content = ["canvases/c1.json", "canvases/c2.json", "canvases/c3.json", "ai/chats.json"]

    @Test func theLockIsInEveryFileWithContent() throws {
        let files = NexusPackage.files(for: Self.full(true))
        for name in Self.content { #expect(try Self.file(files, name)["ai"] == ["localOnly": true], "\(name)") }
        #expect(try Self.file(files, "theme.json")["ai"] == nil)
        #expect(SchemaValidator.bundled.validate(package: files).isEmpty)
        let back = try NexusPackage.read(files: files)
        #expect(back.aiLocalOnly && back.canvases == Self.full(false).canvases, "a canvas in memory hasn't got it")
        #expect(NexusPackage.files(for: back) == files)
        // Turned off, it's in none, and they are as they'd be if it had never been on.
        var open = back
        open.aiLocalOnly = false
        #expect(NexusPackage.files(for: open) == NexusPackage.files(for: Self.full(false)))
        // An encrypted document says nothing new outside.
        let key = PackageCrypto.derive(password: "pw12", info: PackageCrypto.newInfo(hint: nil))
        let outside = try PackageCrypto.encrypt(files, with: key).filter { $0.key != PackageCrypto.payload }
        #expect(try outside.count == 1 && Self.manifest(outside)["ai"] == nil)
    }

    /// Any of them locks the document: also with a value that can't be read, and not with one that says no.
    @Test(arguments: content) func anyFilesLockIsTheDocuments(_ name: String) throws {
        let plain = NexusPackage.files(for: Self.full(false))
        for on: JSONValue in [["localOnly": true], ["localOnly": "yes"], ["localOnly": 1], "on", false] {
            let doc = try NexusPackage.read(files: Self.edited(plain, name) { $0["ai"] = on })
            #expect(doc.aiLocalOnly && doc.canvases == Self.full(false).canvases, "\(on)")
            #expect(NexusPackage.files(for: doc) == NexusPackage.files(for: Self.full(true)), "\(on)")
        }
        for off: JSONValue in [.null, [:], ["localOnly": false], ["localOnly": .null]] {
            #expect(try !NexusPackage.read(files: Self.edited(plain, name) { $0["ai"] = off }).aiLocalOnly, "\(off)")
        }
    }

    /// Other keys in a canvas's `ai` are a later version's, and stay.
    @Test func otherKeysOfACanvassAIStay() throws {
        let plain = NexusPackage.files(for: Self.full(false))
        let later = try Self.edited(plain, "canvases/c1.json") { $0["ai"] = ["localOnly": true, "later": 1] }
        var doc = try NexusPackage.read(files: later)
        #expect(doc.aiLocalOnly && doc.canvases["c1"]?.extra["ai"] == ["later": 1])
        #expect(
            try Self.file(NexusPackage.files(for: doc), "canvases/c1.json")["ai"] == ["later": 1, "localOnly": true])
        doc.aiLocalOnly = false
        #expect(try Self.file(NexusPackage.files(for: doc), "canvases/c1.json")["ai"] == ["later": 1])
    }

    /// A canvas that the manifest doesn't list isn't read, and says nothing.
    @Test func anUnlistedCanvasLocksNothing() throws {
        var files = NexusPackage.files(for: Self.full(false))
        files["canvases/c9.json"] = NexusPackage.files(for: Self.full(true))["canvases/c3.json"]
        #expect(try !NexusPackage.read(files: files).aiLocalOnly)
    }

    /// A document gains the lock and new content in one save, and its files arrive one by one, in whatever order. At
    /// no time does it read as unlocked with any of the new content.
    @Test func noOrderOfArrivalShowsContentWithoutItsLock() throws {
        var old = Self.full(false)
        old.canvases["c4"] = Canvas(id: "c4", title: "Goes", rootText: "Goes")
        old.canvasOrder.append("c4")
        var new = Self.full(true)
        new.canvases["c1"]?.title = "New one"
        new.canvases["c5"] = Canvas(id: "c5", title: "New five", rootText: "Five")
        new.canvasOrder = ["c1", "c2", "c5"]
        new.canvases["c3"] = nil
        new.chats[0].messages.append(AIMessage(role: "user", text: "New question"))
        let (before, after) = (NexusPackage.files(for: old), NexusPackage.files(for: new))
        let steps = Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted()
        #expect(steps.count >= 6)
        var read = 0
        for arrived in 0..<(1 << steps.count) {
            var files = before
            for (i, name) in steps.enumerated() where arrived >> i & 1 == 1 { files[name] = after[name] }
            // With a listed canvas missing it can't be read, and is held.
            guard let doc = try? NexusPackage.read(files: files) else { continue }
            read += 1
            let isNew =
                doc.canvases.values.contains { $0.title.hasPrefix("New") }
                || doc.chats.contains { $0.messages.count > 1 }
            #expect(doc.aiLocalOnly || !isNew, "\(steps.enumerated().filter { arrived >> $0.offset & 1 == 1 })")
        }
        #expect(read > 16)
        // Turned off again, it reads as locked until the last file is there.
        var open = new
        open.aiLocalOnly = false
        let unlocked = NexusPackage.files(for: open)
        var files = after
        for name in after.keys.sorted() where after[name] != unlocked[name] {
            #expect(try NexusPackage.read(files: files).aiLocalOnly, "\(name)")
            files[name] = unlocked[name]
        }
        #expect(try !NexusPackage.read(files: files).aiLocalOnly)
    }

    /// A canvas that comes from another document by a way that isn't its file, such as the clipboard, and still says
    /// that that one is locked: it locks nothing here, and isn't written so.
    @Test func aCanvasFromALockedDocumentLocksNoOther() throws {
        let json = try Self.file(NexusPackage.files(for: Self.full(true)), "canvases/c2.json")
        let pasted = try Canvas(json: json, path: "clipboard")
        #expect(pasted == Self.full(false).canvases["c2"])
        var doc = Self.locked(false)
        doc.add([pasted], after: 0)
        // Also one that was made with the key some other way.
        doc.canvases["c1"]?.extra["ai"] = ["localOnly": true]
        let files = NexusPackage.files(for: doc)
        for id in doc.canvasOrder { #expect(try Self.file(files, "canvases/\(id.rawValue).json")["ai"] == nil) }
        #expect(try !NexusPackage.read(files: files).aiLocalOnly)
    }

    /// Documents saved by the app from before this, over ones that have the lock in every file (`Fixtures`, written by
    /// that app's own code): it kept the canvases' keys, and dropped the chats'.
    @Test func whatAnOlderAppSavesIsRead() throws {
        func read(_ name: String) throws -> DocumentModel {
            let folder = try #require(Bundle.module.resourceURL).appending(path: "Fixtures/\(name).nexus")
            return try NexusPackage.read(from: folder)
        }
        #expect(try read("OlderAppKeptTheLock").aiLocalOnly)
        // It turned the lock off in the manifest alone: locked still, until it's turned off here.
        var off = try read("OlderAppTurnedTheLockOff")
        #expect(off.aiLocalOnly)
        off.aiLocalOnly = false
        #expect(try !NexusPackage.read(files: NexusPackage.files(for: off)).aiLocalOnly)
        // It turned it on, in the manifest alone.
        #expect(try read("OlderAppTurnedTheLockOn").aiLocalOnly)
    }

}
