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

    /// The rename itself: it moves a file and a folder into a free place, and refuses with
    /// `EEXIST` when a file, a folder or an empty folder is there. It is the exclusive rename
    /// that answers here, not the fallback.
    @Test func theExclusiveRenameTakesFilesAndFolders() throws {
        let box = try Sandbox()
        defer { box.remove() }
        let fm = FileManager.default
        let file = box.root.appending(path: "file")
        let folder = box.root.appending(path: "folder.nexus")
        let empty = box.root.appending(path: "empty")
        try Data("mine".utf8).write(to: file)
        try fm.copyItem(at: box.plan, to: folder)
        try fm.createDirectory(at: empty, withIntermediateDirectories: false)
        for (from, to) in [(file, folder), (file, empty), (folder, file), (folder, empty), (folder, box.plan)] {
            #expect(
                NewFileMover.exclusiveRename(from, to) == EEXIST, "\(from.lastPathComponent) → \(to.lastPathComponent)")
        }
        #expect(try Data(contentsOf: file) == Data("mine".utf8))
        #expect(fm.contentsEqual(atPath: folder.path, andPath: box.plan.path))
        #expect(try fm.contentsOfDirectory(atPath: empty.path).isEmpty)
        let (newFile, newFolder) = (box.root.appending(path: "file 2"), box.root.appending(path: "folder 2.nexus"))
        #expect(NewFileMover.exclusiveRename(file, newFile) == 0)
        #expect(NewFileMover.exclusiveRename(folder, newFolder) == 0)
        #expect(!fm.fileExists(atPath: file.path) && !fm.fileExists(atPath: folder.path))
        #expect(try Data(contentsOf: newFile) == Data("mine".utf8))
        #expect(fm.contentsEqual(atPath: newFolder.path, andPath: box.plan.path))
    }

    /// OPN-362: `nexus export` without `--force` keeps a file that arrives after its check, and of
    /// several files writes all or none; `--force` replaces.
    @Test func theCommandLinesExportKeepsAFileThatArrivesJustBeforeTheMove() throws {
        let box = try Sandbox()
        defer { box.remove() }
        final class Said { var out = "", err = "" }
        func export(_ extra: [String], arriving name: String) -> (Int32, Said) {
            let said = Said()
            let io = NexusCLI.IO(
                out: { said.out += String(decoding: $0, as: UTF8.self) }, err: { said.err += $0 },
                readLine: { nil }, stdoutIsTerminal: false)
            var env = NexusCLI.Environment(cwd: box.root, home: box.root, variables: [:], team: nil)
            env.mover.beforeRename = { if $0.lastPathComponent == name { try? Self.theirs.write(to: $0) } }
            return (NexusCLI.run(["export", box.plan.path] + extra, io: io, env: env), said)
        }
        let one = box.root.appending(path: "plan.md")
        let toOne = ["--to", "md", "--out", "plan.md"]
        let (status, said) = export(toOne, arriving: "plan.md")
        #expect(status == 1 && said.out.isEmpty)
        #expect(said.err == "nexus export: \(one.path) already exists (use --force to replace it)\n", "\(said.err)")
        #expect(try Data(contentsOf: one) == Self.theirs)
        #expect(try hidden(box.root).isEmpty, "no temporary file is left")
        #expect(export(toOne + ["--force"], arriving: "").0 == 0)
        #expect(try Data(contentsOf: one) != Self.theirs)
    }

    /// D728: a volume without the exclusive rename still gets its files, by the check and then
    /// a rename, and one already there is still refused. Any other failure isn't retried.
    @Test(arguments: [ENOTSUP, EINVAL]) func aVolumeWithoutTheExclusiveRenameFallsBack(_ code: Int32) throws {
        let box = try Sandbox()
        defer { box.remove() }
        var tools = MapTools(policy: box.policy())
        tools.mover.rename = { _, _ in code }
        for name in ["Free.nexus", "Free.nexusjson"] {
            #expect(refusal(tools, "create_map", ["path": .string(name), "starter": "swot"]) == "")
            #expect(try MapFiles.read(box.maps.appending(path: name)).orderedCanvases[0].title == "Free")
        }
        tools.mover.beforeRename = { try? Self.theirs.write(to: $0) }
        #expect(
            refusal(tools, "create_map", ["path": "Taken.nexusjson", "starter": "swot"])
                == "Taken.nexusjson already exists.")
        #expect(try Data(contentsOf: box.maps.appending(path: "Taken.nexusjson")) == Self.theirs)
        tools.mover.beforeRename = { _ in }
        tools.mover.rename = { _, _ in EACCES }
        #expect(
            refusal(tools, "create_map", ["path": "Denied.nexusjson", "starter": "swot"])
                .hasPrefix("Couldn't write Denied.nexusjson"))
        #expect(!FileManager.default.fileExists(atPath: box.maps.appending(path: "Denied.nexusjson").path))
        #expect(try hidden(box.maps).isEmpty, "no temporary file is left")
    }
}
