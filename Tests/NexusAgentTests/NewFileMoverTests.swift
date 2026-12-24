import Foundation
import Testing

@testable import NexusAgent
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// OPN-295, D728: MCP `create_map` and `export` never replace a file, even one that appears in
/// the instant between the last check and the move. `beforeRename` is that instant.
@MainActor
@Suite(.serialized) struct NewFileMoverTests {
    nonisolated static let theirs = Data("theirs".utf8)

    func refusal(_ tools: MapTools, _ name: String, _ args: [String: JSONValue]) -> String {
        do {
            _ = try tools.call(name, args)
            return ""
        } catch { return "\(error)" }
    }

    func hidden(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".") }
    }

    @Test func createMapKeepsAFileThatArrivesJustBeforeTheMove() throws {
        let box = try Sandbox()
        defer { box.remove() }
        var tools = MapTools(policy: box.policy())
        tools.mover.beforeRename = { try? Self.theirs.write(to: $0) }
        let args: [String: JSONValue] = ["path": "New.nexusjson", "starter": "swot"]
        #expect(refusal(tools, "create_map", args) == "New.nexusjson already exists.")
        #expect(try Data(contentsOf: box.maps.appending(path: "New.nexusjson")) == Self.theirs)
        #expect(try hidden(box.maps).isEmpty, "no temporary file is left")
    }

    /// A `.nexus` package is a folder: another package, an empty folder and a plain file that
    /// arrive in its place are all kept.
    @Test func createMapKeepsAPackageThatArrivesJustBeforeTheMove() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let fm = FileManager.default
        var tools = MapTools(policy: box.policy())
        tools.mover.beforeRename = { try? fm.copyItem(at: box.plan, to: $0) }
        #expect(
            refusal(tools, "create_map", ["path": "Package.nexus", "starter": "swot"])
                == "Package.nexus already exists.")
        #expect(fm.contentsEqual(atPath: box.plan.path, andPath: box.maps.appending(path: "Package.nexus").path))
        tools.mover.beforeRename = { try? fm.createDirectory(at: $0, withIntermediateDirectories: false) }
        #expect(
            refusal(tools, "create_map", ["path": "Empty.nexus", "starter": "swot"]) == "Empty.nexus already exists.")
        #expect(try fm.contentsOfDirectory(atPath: box.maps.appending(path: "Empty.nexus").path).isEmpty)
        tools.mover.beforeRename = { try? Self.theirs.write(to: $0) }
        #expect(
            refusal(tools, "create_map", ["path": "Plain.nexus", "starter": "swot"]) == "Plain.nexus already exists.")
        #expect(try Data(contentsOf: box.maps.appending(path: "Plain.nexus")) == Self.theirs)
        #expect(try hidden(box.maps).isEmpty, "no temporary package is left")
    }

    @Test func exportKeepsAFileThatArrivesJustBeforeTheMove() throws {
        let box = try ExportScopeTests().sandbox()
        defer { box.remove() }
        var tools = MapTools(policy: box.policy())
        tools.mover.beforeRename = { try? Self.theirs.write(to: $0) }
        let p = JSONValue.string(box.plan.path)
        #expect(
            refusal(tools, "export", ["path": p, "format": "md", "out": "plan.md"])
                .hasPrefix("plan.md already exists; export never replaces a file."))
        #expect(try Data(contentsOf: box.maps.appending(path: "plan.md")) == Self.theirs)
        // zones "each": the second zone's file arrives as its turn comes; the first, already
        // moved in, is taken back out (D524).
        let names = CLIFormat.png.zoneFiles(try MapFiles.read(box.plan), canvas: nil).map(\.name)
        #expect(names.count == 2)
        tools.mover.beforeRename = { if $0.lastPathComponent == names[1] { try? Self.theirs.write(to: $0) } }
        #expect(
            refusal(tools, "export", ["path": p, "format": "png", "zones": "each", "out": "zones"])
                .hasPrefix("\(names[1]) already exists in zones"))
        let zones = box.maps.appending(path: "zones")
        #expect(try FileManager.default.contentsOfDirectory(atPath: zones.path) == [names[1]])
        #expect(try Data(contentsOf: zones.appending(path: names[1])) == Self.theirs)
        #expect(try hidden(box.maps).isEmpty, "no temporary file is left")
    }
}
