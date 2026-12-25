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
    /// The router each routed type's lines take (`relationships.router`, OPN-204).
    var routers: [String: String]

    static let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "kit-inventory.json")

    /// The checked-in file. Empty lists when it's missing or doesn't read, so every pin fails
    /// and `theBuiltInsAreTheInventory` says why.
    static let checkedIn: KitInventory = (try? read(Data(contentsOf: url))) ?? .empty

    static let empty = KitInventory(
        types: [], starters: [], guides: [], convertMore: [], homeCards: [], colorModeRows: [], colorModes: [:],
        routers: [:])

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
            colorModes: DiagramDescriptor.defaultColorModes(of: DiagramDescriptor.all),
            routers: Dictionary(
                uniqueKeysWithValues: DiagramDescriptor.all.compactMap { d in
                    d.relationships.router.map { (d.type.rawValue, $0) }
                }))
    }

    /// Templates plus one Blank per type: what the starter picker and `nexus starters` list.
    var listed: Int { types.count + starters.count }

    // MARK: Reading and writing

    /// Why the file doesn't read: a list missing, or holding something other than strings.
    struct Unreadable: Error, Equatable { var field: String }

    /// The file's lists. Throws `Unreadable` when any is missing or isn't what it should be,
    /// so neither the pins nor the writer take a damaged file for an empty kit.
    static func read(_ data: Data) throws -> KitInventory {
        guard let o = try CanonicalJSON.parse(data).objectValue else { throw Unreadable(field: "the file") }
        func string(_ v: JSONValue?, _ field: String) throws -> String {
            guard case .string(let s)? = v else { throw Unreadable(field: field) }
            return s
        }
        func strings(_ v: JSONValue?, _ field: String) throws -> [String] {
            guard case .array(let a)? = v else { throw Unreadable(field: field) }
            return try a.map { try string($0, field) }
        }
        guard case .array(let a)? = o["colorModeRows"] else { throw Unreadable(field: "colorModeRows") }
        let rows = try a.map { v in
            guard case .object(let r) = v else { throw Unreadable(field: "colorModeRows") }
            return Row(
                key: try string(r["key"], "colorModeRows.key"), label: try string(r["label"], "colorModeRows.label"),
                types: try strings(r["types"], "colorModeRows.types"),
                modes: try strings(r["modes"], "colorModeRows.modes"))
        }
        guard case .object(let m)? = o["colorModes"] else { throw Unreadable(field: "colorModes") }
        let modes = try m.mapValues { try string($0, "colorModes") }
        guard case .object(let r)? = o["routers"] else { throw Unreadable(field: "routers") }
        let routers = try r.mapValues { try string($0, "routers") }
        func strings(_ field: String) throws -> [String] { try strings(o[field], field) }
        return try KitInventory(
            types: strings("types"), starters: strings("starters"), guides: strings("guides"),
            convertMore: strings("convertMore"), homeCards: strings("homeCards"), colorModeRows: rows,
            colorModes: modes, routers: routers)
    }

    /// Why the writer won't write: entries the file lists that the packages no longer hold.
    struct Refusal: Error, Equatable { var removed: [String] }

    /// The file the writer writes over `existing` (nil: no file yet). Without `replace`,
    /// throws `Refusal` when an entry would go, and the read's error when the file there
    /// doesn't read (a merge conflict, say): only `--remove` writes over that.
    static func update(_ existing: Data?, to new: KitInventory, replace: Bool) throws -> Data {
        guard !replace, let existing else { return CanonicalJSON.data(new.json) }
        let removed = try read(existing).changes(to: new).removed
        guard removed.isEmpty else { throw Refusal(removed: removed) }
        return CanonicalJSON.data(new.json)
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
            "routers": .object(routers.mapValues(JSONValue.string)),
            "starters": list(starters), "types": list(types),
        ])
    }

    // MARK: Comparing

    /// The lists by name, each entry once. A row is its key and label, then its types and
    /// modes one entry each, so a type that joins a row is an addition to it.
    var lists: [(String, [String])] {
        [
            ("types", types), ("starters", starters), ("guides", guides), ("convertMore", convertMore),
            ("homeCards", homeCards),
            (
                "colorModeRows",
                colorModeRows.flatMap { r in
                    ["\(r.key) “\(r.label)”"] + r.types.map { "\(r.key) type \($0)" }
                        + r.modes.map { "\(r.key) mode \($0)" }
                }
            ),
            ("colorModes", colorModes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }),
            ("routers", routers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }),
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
        let p = try Self.fixture()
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
        let replace = ProcessInfo.processInfo.environment["NEXUS_WRITE_KIT_INVENTORY"] == "replace"
        let url = KitInventory.url
        let existing = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        do {
            try KitInventory.update(existing, to: KitInventory.live(), replace: replace).write(to: url)
        } catch let r as KitInventory.Refusal {
            Issue.record(
                "Not written: \(r.removed) would go. If on purpose, run scripts/update-kit-inventory.sh --remove")
        }
    }

    // MARK: The review's cases (CodeRabbit on pull request 75)

    /// The fixture as the kit's next type, wherever the kit has got to: a copy whose order is
    /// after the last type's, whose Convert tile is after the last "more" tile and whose
    /// starters come after the last template, so a real seventeenth type never collides with
    /// it. `id` renames it; `type` and `starter` change its files further.
    static func fixture(
        id: String = "fixtureOutline", type: (inout [String: JSONValue]) -> Void = { _ in },
        starter: (String, inout [String: JSONValue]) -> Void = { _, _ in }
    ) throws -> DiagramTypePackage {
        let root = FileManager.default.temporaryDirectory.appending(path: "kit-fixture-\(UUID().uuidString)")
        let folder = root.appending(path: id)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: fixtureURL, to: folder)
        func rewrite(_ path: String, _ change: (inout [String: JSONValue]) -> Void) throws {
            let url = folder.appending(path: path)
            var o = try #require(try CanonicalJSON.parse(Data(contentsOf: url)).objectValue)
            change(&o)
            try CanonicalJSON.data(.object(o)).write(to: url)
        }
        let types = DiagramDescriptor.all
        let more = types.filter { $0.convert.tile == .more }.compactMap(\.convert.order).max() ?? 0
        var order = StarterLibrary.templates.map(\.order).max() ?? 0
        var starters: [String] = []
        try rewrite("type.json") {
            $0["id"] = .string(id)
            $0["order"] = .number(Double((types.map(\.order).max() ?? 0) + 1))
            $0["convert"] = .object(["tile": .string("more"), "order": .number(Double(more + 1))])
            starters = ($0["starters"]?.arrayValue ?? []).compactMap { if case .string(let s) = $0 { s } else { nil } }
            type(&$0)
        }
        try rewrite("guide.json") {
            $0["id"] = .string(id)
            $0["type"] = .string(id)
        }
        for path in starters {
            order += 1
            try rewrite(path) {
                $0["type"] = .string(id)
                $0["order"] = .number(Double(order))
                if case .string(let s)? = $0["id"] { starter(s, &$0) }
            }
        }
        return try DiagramKit.load(folder: folder)
    }

    /// The fixture's places come from the kit, not from literals: with a type at the order,
    /// Convert tile and starter orders after the last, it still joins after it.
    @Test func theFixtureFollowsTheKitAsItGrows() throws {
        let next = try Self.fixture(id: "fixtureNext") {
            $0["name"] = .string("Fixture Next")
        } starter: { s, o in
            o["id"] = .string("next" + s)
        }
        try DiagramKit.withTypes([next]) {
            let p = try Self.fixture()
            #expect(p.order == next.order + 1 && p.convert.order == (next.convert.order ?? 0) + 1)
            try DiagramKit.withTypes([p]) {
                #expect(DiagramDescriptor.all.last?.type == p.type)
                #expect(StarterLibrary.templates.suffix(3).map(\.id) == p.starters.map(\.id))
            }
        }
    }

    /// A type that joins a colour-mode row another type started adds itself to the row: an
    /// addition, which the add-only writer accepts.
    @Test func aTypeJoiningAColourModeRowIsAnAddition() throws {
        let p = try Self.fixture {
            $0["colorModeRow"] = .object(["label": .string("DFD · Architecture"), "modes": .array([.string("branch")])])
        }
        try DiagramKit.withTypes([p]) {
            let after = KitInventory.live()
            let (removed, added) = KitInventory.checkedIn.changes(to: after)
            #expect(removed.isEmpty, "\(removed)")
            #expect(added.contains("colorModeRows: dfd type fixtureOutline"), "\(added)")
            let written = try KitInventory.update(
                CanonicalJSON.data(KitInventory.checkedIn.json), to: after, replace: false)
            #expect(written == CanonicalJSON.data(after.json))
            KitChromeTests.interfaceMatches(after)
            // With the fixture in the row it reads dfd, architecture, fixtureOutline: taking
            // architecture out is still read as that one removal.
            let b = try Self.removing("architecture", fromRow: "dfd", of: after)
            #expect(after.changes(to: b).removed == ["colorModeRows: dfd type architecture"])
        }
        let a = try Self.removing("architecture", fromRow: "dfd", of: KitInventory.checkedIn)
        #expect(KitInventory.checkedIn.changes(to: a).removed == ["colorModeRows: dfd type architecture"])
    }

    /// The inventory with `type` taken out of the colour-mode row keyed `key`, found by name
    /// rather than position, so rows and members other types add later don't move it.
    static func removing(_ type: String, fromRow key: String, of inventory: KitInventory) throws -> KitInventory {
        var result = inventory
        let row = try #require(result.colorModeRows.firstIndex { $0.key == key })
        let member = try #require(result.colorModeRows[row].types.firstIndex(of: type))
        result.colorModeRows[row].types.remove(at: member)
        return result
    }

    /// A row whose first type names no colour mode shows the row's first mode as written,
    /// and the inventory check expects that.
    @Test func aRowWithoutItsTypesModeShowsItsFirstMode() throws {
        let p = try Self.fixture {
            $0["colorModeRow"] = .object([
                "label": .string("Fixture outlines"), "modes": .array([.string("type"), .string("branch")]),
            ])
        }
        try DiagramKit.withTypes([p]) {
            let row = try #require(ThemeBuilder.colorModeRows().first { $0.key == p.id })
            #expect(ThemeBuilder.shownMode(row, in: [:]) == "type")
            KitChromeTests.interfaceMatches(KitInventory.live())
        }
    }

    /// A starter id the kit already lists, built in or added, is refused when the package
    /// is added, naming it.
    @Test func anAddedStarterCantTakeAnID() throws {
        let builtIn = try #require(StarterLibrary.templates.first?.id)
        let taken = try Self.fixture { _ in
        } starter: { s, o in
            if s == "fixtureGardenPlan" { o["id"] = .string(builtIn) }
        }
        #expect(throws: DiagramKitError.self) { try DiagramKit.withTypes([taken]) {} }
        let p = try Self.fixture()
        let twin = try Self.fixture(id: "fixtureTwin") {
            $0["order"] = .number(Double(p.order + 1))
            $0["convert"] = nil
        }
        let attempts: [() throws -> Void] = [
            { try DiagramKit.withTypes([p, twin]) {} },
            { try DiagramKit.withTypes([p]) { try DiagramKit.withTypes([twin]) {} } },
        ]
        for attempt in attempts {
            do {
                try attempt()
                Issue.record("a twin's starters were added")
            } catch let e as DiagramKitError {
                #expect(
                    e.package == "fixtureTwin" && e.problems.contains { $0.contains("“fixtureReadingList”") }, "\(e)")
            }
        }
        #expect(throws: Never.self) { try DiagramKit.withTypes([p]) {} }
    }

    /// An added starter that doesn't read is left out on its own, and named; the package's
    /// other starters and the built-ins stay listed.
    @Test func anUnreadableAddedStarterIsLeftOutAlone() throws {
        let p = try Self.fixture { _ in
        } starter: { s, o in
            if s == "fixtureGardenPlan" { o["shelf"] = .string("nowhere") }
        }
        try DiagramKit.withTypes([p]) {
            let ids = StarterLibrary.templates.map(\.id)
            #expect(ids == StarterLibrary.builtInTemplates.map(\.id) + ["fixtureReadingList", "fixtureTripNotes"])
            #expect(StarterLibrary.unreadAddedStarters.map(\.0) == ["fixtureGardenPlan"])
        }
        #expect(StarterLibrary.unreadAddedStarters.isEmpty)
    }

    /// A built-in starter that doesn't read is said, with why, and the others are listed: a release
    /// build has no test to stop it.
    @Test func anUnreadableBuiltInStarterIsSaid() throws {
        let p = try Self.fixture { _ in
        } starter: { s, o in
            if s == "fixtureGardenPlan" { o["shelf"] = .string("nowhere") }
        }
        var said: [(id: String, why: String)] = []
        let listed = StarterLibrary.readable([p]) { said.append(($0, $1)) }
        #expect(listed.map(\.id) == ["fixtureReadingList", "fixtureTripNotes"])
        #expect(said.map(\.id) == ["fixtureGardenPlan"] && said.first?.why.contains("shelf") == true, "\(said)")
        #expect(throws: (any Error).self) { try StarterLibrary.load([p]) }
    }

    /// The inventory reads only when every list is there and holds only strings.
    @Test func theInventoryReadsOnlyWhenWhole() throws {
        let good = CanonicalJSON.data(KitInventory.checkedIn.json)
        #expect(try KitInventory.read(good) == KitInventory.checkedIn)
        var o = try #require(try CanonicalJSON.parse(good).objectValue)
        let bad: [(String, JSONValue?)] = [
            ("starters", .null), ("starters", .array([.string("a"), .number(1)])), ("guides", nil),
            ("colorModes", .object(["a": .number(1)])), ("colorModeRows", .array([.object(["key": .string("k")])])),
        ]
        for (key, value) in bad {
            let keep = o[key]
            o[key] = value
            #expect(throws: (any Error).self, "\(key)") { try KitInventory.read(CanonicalJSON.data(.object(o))) }
            o[key] = keep
        }
    }

    /// The writer: a file that doesn't read stops add mode; a missing file, or `--remove`,
    /// writes what the packages hold; an entry that would go is refused by name.
    @Test func theWriterStopsWhenTheFileDoesntRead() throws {
        let now = KitInventory.checkedIn
        let written = CanonicalJSON.data(now.json)
        let conflicted = Data("<<<<<<< ours\n".utf8) + written
        #expect(throws: (any Error).self) { try KitInventory.update(conflicted, to: now, replace: false) }
        #expect(try KitInventory.update(conflicted, to: now, replace: true) == written)
        #expect(try KitInventory.update(nil, to: now, replace: false) == written)
        var less = now
        less.starters.removeFirst()
        #expect(throws: KitInventory.Refusal(removed: ["starters: \(now.starters[0])"])) {
            try KitInventory.update(written, to: less, replace: false)
        }
    }
}
