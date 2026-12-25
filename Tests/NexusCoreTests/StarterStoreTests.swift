import Foundation
import Synchronization
import Testing

@testable import NexusCore

/// OPN-323, D746: finding the diagram types reads no starter. A type's are read the first time
/// they're asked for, once, and what is wrong with one is said then; the others and the type stay
/// (D894). `checkedStarters` throws it.
@Suite struct StarterStoreTests {
    /// A folder of packages holding the data flow one, its starters changed by `edit` (file name
    /// to contents).
    static func folder(_ edit: (inout [String: [String: JSONValue]]) -> Void) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "starters-\(UUID().uuidString)")
        let types = try #require(DiagramKit.builtInFolder)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: types.appending(path: "dfd"), to: root.appending(path: "dfd"))
        let starters = root.appending(path: "dfd/starters")
        var files: [String: [String: JSONValue]] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: starters.path) {
            let data = try Data(contentsOf: starters.appending(path: name))
            files[name] = try JSONDecoder().decode(JSONValue.self, from: data).objectValue
        }
        let before = files
        edit(&files)
        for (name, json) in files {
            try JSONEncoder().encode(JSONValue.object(json)).write(to: starters.appending(path: name))
        }
        for name in before.keys where files[name] == nil {
            try FileManager.default.removeItem(at: starters.appending(path: name))
        }
        return root
    }

    /// Each fault a starter can have, and what is said of it.
    static let faults: [(name: String, edit: @Sendable (inout [String: [String: JSONValue]]) -> Void, says: String)] = [
        (
            "another type's", { $0["dfd.json"]?["type"] = "flowchart" },
            "starters/dfd.json: is a “flowchart” starter, not a “dfd” one"
        ),
        ("no id", { $0["dfd.json"]?["id"] = nil }, "starters/dfd.json: a starter needs an id and a type"),
        ("no type", { $0["dfd.json"]?["type"] = nil }, "starters/dfd.json: a starter needs an id and a type"),
        ("a repeated id", { $0["eventDriven.json"]?["id"] = "dfd" }, "starter ids repeat"),
        ("missing", { $0["dfd.json"] = nil }, "names “starters/dfd.json”, which isn’t in the package"),
    ]

    /// A type is found whatever its starters are like: nothing has read them.
    @Test func aBadStarterDoesntKeepItsTypeFromLoading() throws {
        for f in Self.faults {
            let root = try Self.folder(f.edit)
            defer { try? FileManager.default.removeItem(at: root) }
            let found = DiagramKit.loadAll(in: root)
            #expect(found.packages.map(\.id) == ["dfd"] && found.errors.isEmpty, "\(f.name): \(found.errors)")
        }
    }

    /// A package read whole, as one installed from elsewhere is, keeps its type and its other
    /// starters (D894), and `checkedStarters` refuses with the reason: how the tests hold the
    /// built-ins to it.
    @Test func aBadStarterIsLeftOutOfAWholeRead() throws {
        for f in Self.faults {
            let root = try Self.folder(f.edit)
            let p = try DiagramKit.load(folder: root.appending(path: "dfd"))
            try FileManager.default.removeItem(at: root)
            #expect(p.id == "dfd" && p.starterStore.isRead, "\(f.name): read before its folder went")
            let error = #expect(throws: DiagramKitError.self, "\(f.name)") { _ = try p.checkedStarters() }
            #expect(error?.package == "dfd", "\(f.name)")
            #expect(error?.problems.count == 1 && error?.problems[0].contains(f.says) == true, "\(f.name)")
            // Loading didn't use up the news: the first to ask for them hears it, and only it.
            #expect(p.starterStore.contents(saying: true).isNews, "\(f.name)")
            #expect(!p.starterStore.contents(saying: true).isNews, "\(f.name)")
            #expect(p.starters.count == 2, "\(f.name): \(p.starters.map(\.id))")
        }
    }

    /// Asking for an installed package's starters says what is wrong, and doesn't stop a debug
    /// build: the fault isn't the build's, as a built-in's is.
    @Test func aBadStarterOfAnInstalledPackageDoesntStopTheApp() throws {
        for f in Self.faults {
            let root = try Self.folder(f.edit)
            defer { try? FileManager.default.removeItem(at: root) }
            let p = try DiagramKit.load(folder: root.appending(path: "dfd"))
            #expect(p.starters.count == 2, "\(f.name)")
            #expect(!p.starterStore.contents(saying: true).isNews, "\(f.name): said by then")
        }
    }

    /// The first lookup reads no starter of any type: the types are found, put in their places
    /// and described, and each still has its starters to read.
    @Test func theFirstLookupReadsNoStarterOfAnyType() throws {
        let found = DiagramKit.loadAll(in: try #require(DiagramKit.builtInFolder))
        let placed = DiagramKit.place(found.packages)
        #expect(found.errors.isEmpty && placed.errors.isEmpty)
        #expect(placed.packages.count == DiagramKit.builtInIDs.count)
        for p in placed.packages { #expect(!p.starterStore.isRead, "\(p.id)'s starters were read") }
    }

    /// Every built-in package passes the whole read, starters, limits and all.
    @Test func everyBuiltInReadsWhole() throws {
        let types = try #require(DiagramKit.builtInFolder)
        #expect(!DiagramKit.builtIns.isEmpty)
        for p in DiagramKit.builtIns {
            let whole = try DiagramKit.load(folder: types.appending(path: p.id))
            #expect(try whole.checkedStarters() == p.starters && whole.id == p.id && whole.guide == p.guide, "\(p.id)")
        }
    }

    // MARK: Reading once

    /// The data flow package as `loadAll` finds it in a folder made by `edit`.
    static func found(_ edit: (inout [String: [String: JSONValue]]) -> Void = { _ in }) throws -> (
        package: DiagramTypePackage, root: URL
    ) {
        let root = try folder(edit)
        return (try #require(DiagramKit.loadAll(in: root).packages.first), root)
    }

    /// Finding the types reads no starter; asking for them does, and they are the ones a whole
    /// read has.
    @Test func startersAreReadWhenAskedFor() throws {
        let (p, root) = try Self.found()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!p.starterStore.isRead)
        #expect(p.guide?.id == "dfd" && !p.nodeKinds.isEmpty)
        #expect(!p.starterStore.isRead, "nothing else about the type needs them")
        let whole = try DiagramKit.load(folder: root.appending(path: "dfd"))
        #expect(whole.starterStore.isRead)
        #expect(p.starters == whole.starters && p.starters.count == 3)
        #expect(p.starterStore.isRead)
        #expect(try p.checkedStarters() == whole.starters)
    }

    /// On first use a bad starter is said, and the type's others are still there.
    @Test func aBadStarterIsSaidOnFirstUse() throws {
        for f in Self.faults {
            let (p, root) = try Self.found(f.edit)
            defer { try? FileManager.default.removeItem(at: root) }
            let error = #expect(throws: DiagramKitError.self, "\(f.name)") { _ = try p.checkedStarters() }
            #expect(error?.package == "dfd", "\(f.name)")
            #expect(error?.problems.count == 1 && error?.problems[0].contains(f.says) == true, "\(f.name)")
            #expect(p.starterStore.contents().contents.files.count == 2, "\(f.name)")
            // It is news once: `starters` reports it the first time only.
            #expect(p.starterStore.contents(saying: true).isNews && !p.starterStore.contents(saying: true).isNews)
        }
    }

    /// Asked for by many threads at once, each starter is read once and all get the same.
    @Test func manyThreadsReadThemOnce() async {
        let reads = Mutex(0)
        let store = StarterStore(count: 4) { i in
            reads.withLock { $0 += 1 }
            return DiagramTypePackage.StarterFile(id: "s\(i)", path: "starters/s\(i).json", data: Data())
        }
        #expect(!store.isRead)
        let ids = await withTaskGroup(of: [String].self) { group in
            for _ in 0..<32 { group.addTask { store.contents().contents.files.map(\.id) } }
            return await group.reduce(into: Set<[String]>()) { $0.insert($1) }
        }
        #expect(ids == [["s0", "s1", "s2", "s3"]])
        #expect(reads.withLock { $0 } == 4)
    }

    /// A manifest's path reads nothing outside its folder.
    @Test func aPathStaysInItsFolder() throws {
        let (_, root) = try Self.found()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "dfd/type.json")
        var m = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)).objectValue)
        let outside = root.appending(path: "outside.json")
        try Data(#"{"id": "x", "type": "dfd"}"#.utf8).write(to: outside)
        for path in ["../outside.json", outside.path] {
            m["starters"] = [.string(path)]
            try JSONEncoder().encode(JSONValue.object(m)).write(to: url)
            let p = try #require(DiagramKit.loadAll(in: root).packages.first)
            let error = #expect(throws: DiagramKitError.self) { _ = try p.checkedStarters() }
            #expect(error?.problems == ["type.json.starters[0]: names “\(path)”, which isn’t in the package"])
        }
    }

    /// The first lookup costs what the manifests alone do (D746): the same folder with no starter
    /// in it. The fastest of nine reads of each, in turn. In `TIMED`.
    @Test func findingTheTypesCostsTheirManifests() throws {
        let types = try #require(DiagramKit.builtInFolder)
        let bare = FileManager.default.temporaryDirectory.appending(path: "bare-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bare) }
        try FileManager.default.copyItem(at: types, to: bare)
        for p in DiagramKit.builtIns {
            try? FileManager.default.removeItem(at: bare.appending(path: "\(p.id)/starters"))
            let url = bare.appending(path: "\(p.id)/type.json")
            var m = try #require(try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url)).objectValue)
            m["starters"] = nil
            try JSONEncoder().encode(JSONValue.object(m)).write(to: url)
        }
        func milliseconds(_ body: () -> Int) -> Double {
            let start = SuspendingClock.now
            #expect(body() == DiagramKit.builtIns.count)
            let d = (SuspendingClock.now - start).components
            return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
        }
        var (shipped, manifests, whole): ([Double], [Double], [Double]) = ([], [], [])
        for _ in 0..<9 {
            shipped.append(
                milliseconds {
                    DiagramKit.loadAll(in: types).packages.count { !$0.starterStore.isRead }
                })
            manifests.append(milliseconds { DiagramKit.loadAll(in: bare).packages.count })
            whole.append(
                milliseconds {
                    DiagramKit.builtIns.count { (try? DiagramKit.load(folder: types.appending(path: $0.id))) != nil }
                })
        }
        let (a, b, c) = (shipped.min()!, manifests.min()!, whole.min()!)
        print("finding the types: \(a) ms; their manifests alone \(b) ms; with every starter read \(c) ms")
        #expect(a < b * 1.25, "\(a) ms against \(b) ms for the manifests alone")
    }
}
