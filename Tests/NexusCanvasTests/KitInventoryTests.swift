import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// What the built-in diagram type kit holds, as the user sees it (OPN-330): the lists the
/// tests used to pin by hand, in one checked-in file, `Tests/kit-inventory.json`.
/// `scripts/update-kit-inventory.sh` writes it; the pinned tests read their counts from it.
struct KitInventory: Equatable {
    struct Row: Equatable {
        var key: String
        var label: String
        var types: [String]
        var modes: [String]
    }

    /// Every type, in order (`DiagramDescriptor.all`).
    var types: [String]
    /// The template starters, in order (`StarterLibrary.templates`).
    var starters: [String]
    /// The types with a guide, by id (`GuideLibrary.all`).
    var guides: [String]
    /// Convert's tiles under the numbered ones (`CanvasController.moreTypes`).
    var convertMore: [String]
    /// Home's New cards (`HomeView.newTypes`).
    var homeCards: [String]
    /// The theme editor's colour-mode rows (`ThemeBuilder.colorModeRows()`).
    var colorModeRows: [Row]
    /// The colour mode each type shows by default (`DiagramDescriptor.defaultColorModes`).
    var colorModes: [String: String]

    static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "kit-inventory.json")

    /// The checked-in file. Empty lists when it's missing or doesn't read, so every pin fails
    /// and `theBuiltInsAreTheInventory` says why.
    static let checkedIn: KitInventory = (try? read(Data(contentsOf: url))) ?? .empty

    static let empty = KitInventory(
        types: [], starters: [], guides: [], convertMore: [], homeCards: [], colorModeRows: [], colorModes: [:])

    /// What the lookups hold now: inside `DiagramKit.withTypes`, with the types it adds.
    @MainActor static func live() -> KitInventory {
        KitInventory(
            types: DiagramDescriptor.all.map(\.type.rawValue),
            starters: StarterLibrary.templates.map(\.id),
            guides: GuideLibrary.all.map(\.type.rawValue),
            convertMore: CanvasController.moreTypes.map(\.rawValue),
            homeCards: HomeView.newTypes.map(\.0.rawValue),
            colorModeRows: ThemeBuilder.colorModeRows().map {
                Row(key: $0.key, label: $0.label, types: $0.types, modes: $0.modes.sorted())
            },
            colorModes: DiagramDescriptor.defaultColorModes(of: DiagramDescriptor.all))
    }

    /// Templates plus one Blank per type: what the starter picker and `nexus starters` list.
    var listed: Int { types.count + starters.count }

    // MARK: Reading and writing

    static func read(_ data: Data) throws -> KitInventory {
        guard let o = try CanonicalJSON.parse(data).objectValue else { throw CocoaError(.fileReadCorruptFile) }
        func strings(_ v: JSONValue?) -> [String] {
            guard case .array(let a)? = v else { return [] }
            return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
        }
        func string(_ v: JSONValue?) -> String { strings(.array([v ?? .null])).first ?? "" }
        var rows: [Row] = []
        if case .array(let a)? = o["colorModeRows"] {
            for case .object(let r) in a {
                rows.append(
                    Row(
                        key: string(r["key"]), label: string(r["label"]), types: strings(r["types"]),
                        modes: strings(r["modes"])))
            }
        }
        var modes: [String: String] = [:]
        if case .object(let m)? = o["colorModes"] { for (k, v) in m { modes[k] = string(v) } }
        return KitInventory(
            types: strings(o["types"]), starters: strings(o["starters"]), guides: strings(o["guides"]),
            convertMore: strings(o["convertMore"]), homeCards: strings(o["homeCards"]), colorModeRows: rows,
            colorModes: modes)
    }

    var json: JSONValue {
        func list(_ s: [String]) -> JSONValue { .array(s.map(JSONValue.string)) }
        return .object([
            "about": .string(
                "What the built-in diagram type kit holds (OPN-330). Written by scripts/update-kit-inventory.sh; read by the tests."
            ),
            "colorModeRows": .array(
                colorModeRows.map {
                    .object([
                        "key": .string($0.key), "label": .string($0.label), "modes": list($0.modes),
                        "types": list($0.types),
                    ])
                }),
            "colorModes": .object(colorModes.mapValues(JSONValue.string)),
            "convertMore": list(convertMore), "guides": list(guides), "homeCards": list(homeCards),
            "starters": list(starters), "types": list(types),
        ])
    }

    // MARK: Comparing

    /// The lists by name, each entry once, rows by key.
    var lists: [(String, [String])] {
        [
            ("types", types), ("starters", starters), ("guides", guides), ("convertMore", convertMore),
            ("homeCards", homeCards),
            ("colorModeRows", colorModeRows.map { "\($0.key) “\($0.label)” \($0.types) \($0.modes)" }),
            ("colorModes", colorModes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }),
        ]
    }

    /// What `new` no longer has of this inventory, and what it has besides, as
    /// "list: entry". An entry that moved counts as removed and added: an add-only change
    /// keeps every old entry in its old order.
    func changes(to new: KitInventory) -> (removed: [String], added: [String]) {
        var removed: [String] = []
        var added: [String] = []
        for ((name, old), (_, now)) in zip(lists, new.lists) {
            // The longest run of `old` that `now` keeps in order; the rest of `old` went.
            var kept: [String] = []
            var i = now.startIndex
            for e in old {
                if let j = now[i...].firstIndex(of: e) {
                    kept.append(e)
                    i = now.index(after: j)
                } else {
                    removed.append("\(name): \(e)")
                }
            }
            var rest = kept[...]
            for e in now {
                if rest.first == e { rest = rest.dropFirst() } else { added.append("\(name): \(e)") }
            }
        }
        return (removed, added)
    }
}

@MainActor
@Suite(.serialized) struct KitInventoryTests {
    static let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "KitFixture/fixtureOutline")

    /// The packages hold what the checked-in inventory says: a type, starter or guide that
    /// stops loading, or a list that reorders, fails here by name.
    @Test func theBuiltInsAreTheInventory() {
        let (removed, added) = KitInventory.checkedIn.changes(to: KitInventory.live())
        #expect(
            removed.isEmpty,
            "Gone from the kit but listed in Tests/kit-inventory.json: \(removed). If on purpose, run scripts/update-kit-inventory.sh --remove"
        )
        #expect(
            added.isEmpty,
            "In the kit but not in Tests/kit-inventory.json: \(added). Run scripts/update-kit-inventory.sh")
        #expect(KitInventory.live() == KitInventory.checkedIn)
        let data = try? Data(contentsOf: KitInventory.url)
        #expect(data == CanonicalJSON.data(KitInventory.checkedIn.json), "the file is the writer's, canonical")
    }

    /// The inventory's add-only comparison: entries kept in order are not changes; one that
    /// goes is removed; when one moves, what it moved past is removed and added again.
    @Test func changesKeepOldEntriesInOrder() {
        var a = KitInventory.empty
        a.types = ["a", "b", "c"]
        var b = a
        b.types = ["a", "x", "b", "c", "y"]
        #expect(a.changes(to: b).removed.isEmpty && a.changes(to: b).added == ["types: x", "types: y"])
        b.types = ["a", "c", "b"]
        #expect(a.changes(to: b).removed == ["types: c"] && a.changes(to: b).added == ["types: c"], "b after c")
        b.types = ["a", "c"]
        #expect(a.changes(to: b).removed == ["types: b"] && a.changes(to: b).added.isEmpty)
        b = a
        b.colorModes = ["a": "type"]
        #expect(a.changes(to: b).added == ["colorModes: a=type"])
    }

    /// A seventeenth type with three starters, a guide and a Convert tile, and no code of its
    /// own, from `Tests/KitFixture/` (OPN-330). The only change the pinned tests need is the
    /// inventory's, and that change only adds the fixture's entries; every derived pin then
    /// passes with it; and every string it brings is its own package's text, so the string
    /// catalog is the one other file it touches. The documented list: `0.6-type-kit.md`,
    /// "Adding a type".
    @Test func aSeventeenthTypeChangesOnlyTheDocumentedFiles() throws {
        let p = try DiagramKit.load(folder: Self.fixtureURL)
        let before = KitInventory.checkedIn
        #expect(!before.types.contains(p.id) && before.types.count >= 16, "a type the kit doesn't have")
        try DiagramKit.withTypes([p]) {
            let after = KitInventory.live()
            let (removed, added) = before.changes(to: after)
            #expect(removed.isEmpty, "\(removed)")
            #expect(
                added == [
                    "types: fixtureOutline", "starters: fixtureReadingList", "starters: fixtureGardenPlan",
                    "starters: fixtureTripNotes", "guides: fixtureOutline", "convertMore: fixtureOutline",
                ])
            // The pins, read from the inventory the script would write.
            StarterGalleryTests.countsMatch(after)
            StarterLibraryTests.startersMatch(after)
            StarterContentTests.stocked(after)
            TemplateTests.templatesMatch(after)
            GuideTests.guidesMatch(after)
            KitChromeTests.interfaceMatches(after)
            #expect(DiagramDescriptor.all.filter { $0.kit != nil }.map(\.type.rawValue) == after.types)
            for s in StarterLibrary.templates where s.type == p.type {
                let problems = StarterContentTests.problems(s)
                #expect(problems.isEmpty, "\(s.id): \(problems)")
            }
            // The catalog: what it would lack is the package's own text, and nothing else.
            let catalog = try LocalizationTests.catalogKeys()
            let missing = Set(LocalizationTests.sourceStrings().keys).subtracting(catalog)
            let own = try Self.strings(in: Self.fixtureURL)
            #expect(!missing.isEmpty && missing.isSubset(of: own), "\(missing.subtracting(own).sorted())")
            #expect(missing.contains("Fixture Outline") && missing.contains("Name the fixture outline"))
            // …and the documented writer adds them, leaving every existing line as it is.
            let text = try String(contentsOf: LocalizationTests.catalogURL, encoding: .utf8)
            let written = try LocalizationTests.adding(LocalizationTests.missingEntries(known: catalog), to: text)
            let tail = text.components(separatedBy: "  \"strings\" : {\n")[1]
            #expect(written.hasSuffix(tail) && written.count > text.count)
            let keys = try #require(
                (JSONSerialization.jsonObject(with: Data(written.utf8)) as? [String: Any])?["strings"] as? [String: Any]
            )
            #expect(Set(keys.keys) == catalog.union(missing))
        }
        #expect(KitInventory.live() == before, "nothing outside withTypes saw it")
    }

    /// The type kit's documentation lists the files a new type touches (`0.6-type-kit.md`,
    /// "Adding a type"): the three the fixture test shows are enough, by the paths those
    /// tests read.
    @Test func theDocumentedListIsTheFixtureTestsFiles() throws {
        let root = KitInventory.url.deletingLastPathComponent().deletingLastPathComponent()
        let doc = try String(contentsOf: root.appending(path: "docs/plans/0.6-type-kit.md"), encoding: .utf8)
        let section = try #require(doc.components(separatedBy: "### Adding a type\n").dropFirst().first)
            .components(separatedBy: "\n### ")[0]
        let files = section.split(separator: "\n").filter { $0.hasPrefix("| `") }.map {
            String($0.dropFirst(3).prefix { $0 != "`" })
        }
        func relative(_ url: URL) -> String { String(url.path.dropFirst(root.path.count + 1)) }
        #expect(
            files == [
                "Sources/NexusCore/Types/<id>/", relative(KitInventory.url), relative(LocalizationTests.catalogURL),
            ])
        let types = try #require(DiagramKit.builtInFolder)
        #expect(
            DiagramKit.builtIns.allSatisfy { FileManager.default.fileExists(atPath: types.appending(path: $0.id).path) }
        )
    }

    /// Every string value in a folder's JSON files.
    static func strings(in folder: URL) throws -> Set<String> {
        var out: Set<String> = []
        func walk(_ v: JSONValue) {
            switch v {
            case .string(let s): out.insert(s)
            case .array(let a): a.forEach(walk)
            case .object(let o): o.values.forEach(walk)
            default: break
            }
        }
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else {
            return out
        }
        for case let url as URL in files where url.pathExtension == "json" {
            walk(try CanonicalJSON.parse(Data(contentsOf: url)))
        }
        return out
    }

    /// `scripts/update-kit-inventory.sh`: writes the inventory from the packages. With
    /// `add`, it refuses to drop or move an entry the file lists, naming it; `replace`
    /// writes whatever the packages hold.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NEXUS_WRITE_KIT_INVENTORY"] != nil))
    func writeKitInventory() throws {
        let mode = ProcessInfo.processInfo.environment["NEXUS_WRITE_KIT_INVENTORY"]
        let old = (try? KitInventory.read(Data(contentsOf: KitInventory.url))) ?? .empty
        let new = KitInventory.live()
        let removed = old.changes(to: new).removed
        guard mode == "replace" || removed.isEmpty else {
            Issue.record(
                "Not written: \(removed) would go. If on purpose, run scripts/update-kit-inventory.sh --remove")
            return
        }
        try CanonicalJSON.data(new.json).write(to: KitInventory.url)
    }
}
