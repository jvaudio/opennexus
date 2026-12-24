import Foundation
import Testing

@testable import NexusCore

/// OPN-323, D746: finding the diagram types reads no starter. A type's are read the first time
/// they're asked for, once, and what is wrong with one is said then, or by `load(folder:)`, which
/// reads everything.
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

    /// Reading the package whole refuses it, with the reason: how the tests hold the built-ins to it.
    @Test func aBadStarterFailsAWholeRead() throws {
        for f in Self.faults {
            let root = try Self.folder(f.edit)
            defer { try? FileManager.default.removeItem(at: root) }
            let error = #expect(throws: DiagramKitError.self, "\(f.name)") {
                _ = try DiagramKit.load(folder: root.appending(path: "dfd"))
            }
            #expect(error?.problems.count == 1 && error?.problems[0].contains(f.says) == true, "\(f.name)")
        }
    }

    /// Every built-in package passes the whole read, starters, limits and all.
    @Test func everyBuiltInReadsWhole() throws {
        let types = try #require(DiagramKit.builtInFolder)
        #expect(!DiagramKit.builtIns.isEmpty)
        for p in DiagramKit.builtIns {
            let whole = try DiagramKit.load(folder: types.appending(path: p.id))
            #expect(whole.starters == p.starters && whole.id == p.id && whole.guide == p.guide, "\(p.id)")
        }
    }
}
