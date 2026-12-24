import Foundation
import PDFKit
import Testing

@testable import NexusAgent
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// M27: `nexus export` and the MCP `export` tool take a branch, a zone, or every zone
/// (a file each, or a PDF page each), like the export sheet (D227).
@MainActor
@Suite(.serialized) struct ExportScopeTests {
    /// The launch plan with two zones on its first canvas: "Ideas" around "Parking lot" ›
    /// "Later idea" and "Q3/Q4: plan" around "Someday".
    func sandbox() throws -> Sandbox {
        let box = try Sandbox()
        var doc = try MapFiles.read(box.plan)
        let id = doc.canvasOrder[0]
        var c = doc.canvases[id]!
        var undo = UndoStack()
        try c.edit("Zones", undo: &undo) { e in
            let lot = e.addFloating(at: CanvasPoint(x: 2000, y: 1400), text: "Parking lot")
            _ = try e.addChild(of: lot, text: "Later idea")
            let someday = e.addFloating(at: CanvasPoint(x: 2600, y: 1400), text: "Someday")
            _ = e.addZone(
                title: "Ideas", origin: CanvasPoint(x: 1960, y: 1340), width: 320, height: 200, members: [lot])
            _ = e.addZone(
                title: "Q3/Q4: plan", origin: CanvasPoint(x: 2560, y: 1340), width: 280, height: 200,
                members: [someday])
        }
        doc.canvases[id] = c
        try MapFiles.write(doc, to: box.plan)
        return box
    }

    func run(_ args: [String], in dir: URL) -> (Int32, String, String, Data) {
        let out = CLITests.Capture()
        let io = NexusCLI.IO(
            out: { out.out.append($0) }, err: { out.err += $0 }, readLine: { nil }, stdoutIsTerminal: false)
        let status = NexusCLI.run(args, io: io, env: .init(cwd: dir, home: dir, variables: [:], team: nil))
        return (status, String(decoding: out.out, as: UTF8.self), out.err, out.out)
    }

    func pngSize(_ data: Data) -> (Int, Int)? {
        guard data.count > 24, data.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]) else { return nil }
        func be(_ at: Int) -> Int { data[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (be(16), be(20))
    }

    // MARK: nexus export

    @Test func branchScope() throws {
        let box = try sandbox()
        defer { box.remove() }
        let (s1, md, _, _) = run(["export", box.plan.path, "--to", "md", "--branch", "Pricing"], in: box.root)
        #expect(s1 == 0 && md.contains("Pro") && md.contains("Free tier"))
        #expect(!md.contains("Channels") && !md.contains("Launch plan"), "\(md)")
        let (s2, txt, _, _) = run(
            ["export", box.plan.path, "--to", "txt", "--branch", "Launch plan > Pricing"], in: box.root)
        #expect(s2 == 0 && txt.hasPrefix("Pricing\n\tFree tier\n"))
        // A visual branch goes beside the map, named as the app names it.
        let (s3, path, err, _) = run(["export", box.plan.path, "--to", "png", "--branch", "Pricing"], in: box.root)
        #expect(s3 == 0, "\(err)")
        let file = box.maps.appending(path: "Launch plan – Pricing.png")
        #expect(path.trimmingCharacters(in: .newlines) == file.path)
        let branch = try #require(pngSize(try Data(contentsOf: file)))
        _ = run(["export", box.plan.path, "--to", "png"], in: box.root)
        let whole = try #require(pngSize(try Data(contentsOf: box.maps.appending(path: "Launch plan.png"))))
        #expect(branch.0 < whole.0, "the branch is a crop of the canvas")
        // Formats without a branch scope say which have one.
        let (s4, _, bad, _) = run(["export", box.plan.path, "--to", "mermaid", "--branch", "Pricing"], in: box.root)
        #expect(s4 == 64 && bad.contains("md, opml, txt, svg, png, jpeg, pdf"), "\(bad)")
        #expect(run(["export", box.plan.path, "--to", "md", "--branch", "Nope"], in: box.root).0 == 64)
    }

    @Test func zoneScope() throws {
        let box = try sandbox()
        defer { box.remove() }
        let (s1, svg, err, _) = run(["export", box.plan.path, "--to", "svg", "--zone", "Ideas"], in: box.root)
        #expect(s1 == 0, "\(err)")
        #expect(svg.contains("Parking lot") && svg.contains("Later idea") && !svg.contains("Someday"))
        #expect(!svg.contains("Pricing"), "only the zone and its topics")
        // By id too, and to a file named after the zone (made safe for a file name).
        let (s2, path, _, _) = run(["export", box.plan.path, "--to", "pdf", "--zone", "z2"], in: box.root)
        #expect(s2 == 0)
        #expect(
            path.trimmingCharacters(in: .newlines) == box.maps.appending(path: "Launch plan – Q3-Q4- plan.pdf").path)
        let (s3, _, bad, _) = run(["export", box.plan.path, "--to", "md", "--zone", "Ideas"], in: box.root)
        #expect(s3 == 64 && bad.contains("svg, png, jpeg, pdf"))
        #expect(run(["export", box.plan.path, "--to", "png", "--zone", "Nowhere"], in: box.root).0 == 64)
        let (s4, _, both, _) = run(
            ["export", box.plan.path, "--to", "png", "--zone", "Ideas", "--branch", "Pricing"], in: box.root)
        #expect(s4 == 64 && both.contains("only one"))
    }

    @Test func eachZoneAsItsOwnFile() throws {
        let box = try sandbox()
        defer { box.remove() }
        let (s1, out, err, _) = run(
            ["export", box.plan.path, "--to", "png", "--zones", "each", "--out", "zones"], in: box.root)
        #expect(s1 == 0, "\(err)")
        let folder = box.root.appending(path: "zones")
        let names = ["Ideas.png", "Q3-Q4- plan.png"]
        #expect(out.split(separator: "\n").map(String.init) == names.map { folder.appending(path: $0).path })
        for n in names { #expect(pngSize(try Data(contentsOf: folder.appending(path: n))) != nil) }
        // Without --out, a folder beside the map.
        let (s2, beside, _, _) = run(["export", box.plan.path, "--to", "svg", "--zones", "each"], in: box.root)
        #expect(s2 == 0)
        let dir = box.maps.appending(path: "Launch plan – Zones")
        #expect(beside.split(separator: "\n").first.map(String.init) == dir.appending(path: "Ideas.svg").path)
        let ideas = try String(contentsOf: dir.appending(path: "Ideas.svg"), encoding: .utf8)
        #expect(ideas.contains("Parking lot") && !ideas.contains("Someday"))
        // A page per zone: one PDF.
        let (s3, pdf, _, _) = run(["export", box.plan.path, "--to", "pdf", "--zones", "pages"], in: box.root)
        #expect(s3 == 0)
        let file = box.maps.appending(path: "Launch plan – Zones.pdf")
        #expect(pdf.trimmingCharacters(in: .newlines) == file.path)
        #expect(PDFDocument(url: file)?.pageCount == 2)
        // Refusals: pages needs pdf, stdout can't hold several files, a canvas needs zones.
        #expect(run(["export", box.plan.path, "--to", "png", "--zones", "pages"], in: box.root).0 == 64)
        #expect(run(["export", box.plan.path, "--to", "png", "--zones", "each", "--out", "-"], in: box.root).0 == 64)
        #expect(run(["export", box.plan.path, "--to", "png", "--zones", "all"], in: box.root).0 == 64)
        #expect(
            run(["export", box.plan.path, "--to", "png", "--zones", "each", "--canvas", "c2"], in: box.root).0 == 64)
    }

    @Test func noScopeIsUnchanged() throws {
        let box = try sandbox()
        defer { box.remove() }
        let doc = try MapFiles.read(box.plan)
        let (_, md, _, _) = run(["export", box.plan.path, "--to", "md"], in: box.root)
        #expect(Data(md.utf8) == CLIFormat.md.export(doc, canvas: doc.canvasOrder[0]))
        #expect(NexusCLI.usage.contains("--zones each|pages") && NexusCLI.usage.contains("--branch <topic>"))
        let (_, help, _, _) = run(["--help"], in: box.root)
        #expect(help.contains("--zone <id|title>"))
    }

    /// OPN-294, D729: `nexus export` refuses to write over a file unless `--force` is given:
    /// the `--out` file, the one beside the map, and any of the `--zones each` files, checked
    /// before any is written.
    @Test func exportRefusesToReplaceAFileWithoutForce() throws {
        let box = try sandbox()
        defer { box.remove() }
        let fm = FileManager.default
        let theirs = Data("theirs".utf8)
        func refusal(_ urls: [URL]) -> String {
            urls.map { "nexus export: \($0.path) already exists (use --force to replace it)\n" }.joined()
        }
        // --out.
        let out = box.root.appending(path: "plan.md")
        try theirs.write(to: out)
        let toOut = ["export", box.plan.path, "--to", "md", "--out", "plan.md"]
        let (s1, printed, err, _) = run(toOut, in: box.root)
        #expect(s1 == 1 && printed.isEmpty && err == refusal([out]), "\(s1) \(printed) \(err)")
        #expect(try Data(contentsOf: out) == theirs)
        let (s2, path, _, _) = run(toOut + ["--force"], in: box.root)
        #expect(s2 == 0 && path == out.path + "\n")
        #expect(try String(contentsOf: out, encoding: .utf8).contains("Pricing"))
        // Beside the map: the whole canvas, and a branch under its own name.
        let beside: [(extra: [String], name: String)] = [
            ([], "Launch plan.png"), (["--branch", "Pricing"], "Launch plan – Pricing.png"),
        ]
        for (extra, name) in beside {
            let file = box.maps.appending(path: name)
            try theirs.write(to: file)
            let args = ["export", box.plan.path, "--to", "png"] + extra
            let (refused, _, why, _) = run(args, in: box.root)
            #expect(refused == 1 && why == refusal([file]), "\(refused) \(why)")
            #expect(try Data(contentsOf: file) == theirs)
            #expect(run(args + ["--force"], in: box.root).0 == 0)
            #expect(pngSize(try Data(contentsOf: file)) != nil, "\(name) is replaced")
        }
        // --zones each: the last zone's file is there, so the first isn't written either.
        let zones = box.root.appending(path: "zones")
        let files = ["Ideas.png", "Q3-Q4- plan.png"].map { zones.appending(path: $0) }
        try fm.createDirectory(at: zones, withIntermediateDirectories: true)
        try theirs.write(to: files[1])
        let each = ["export", box.plan.path, "--to", "png", "--zones", "each", "--out", "zones"]
        let (s3, wrote, one, _) = run(each, in: box.root)
        #expect(s3 == 1 && wrote.isEmpty && one == refusal([files[1]]), "\(s3) \(wrote) \(one)")
        #expect(try fm.contentsOfDirectory(atPath: zones.path) == ["Q3-Q4- plan.png"])
        #expect(try Data(contentsOf: files[1]) == theirs)
        // Every file in the way is named.
        try theirs.write(to: files[0])
        #expect(run(each, in: box.root).2 == refusal(files))
        #expect(run(each + ["--force"], in: box.root).0 == 0)
        for f in files { #expect(pngSize(try Data(contentsOf: f)) != nil, "\(f.lastPathComponent) is replaced") }
        // Text to stdout replaces nothing, so a file beside the map doesn't matter.
        try theirs.write(to: box.maps.appending(path: "Launch plan.md"))
        #expect(run(["export", box.plan.path, "--to", "md"], in: box.root).0 == 0)
        #expect(NexusCLI.usage.contains("[--force]"))
    }

    // MARK: MCP export

    @Test func mcpExportsBranchesAndZones() throws {
        let box = try sandbox()
        defer { box.remove() }
        let p = JSONValue.string(box.plan.path)
        let s = Session(
            .enabled(box.policy()),
            [
                Session.initialize,
                Session.call(2, "export", ["path": p, "format": "opml", "branch": "Pricing"]),
                Session.call(3, "export", ["path": p, "format": "svg", "zone": "zone:Ideas"]),
                Session.call(4, "export", ["path": p, "format": "png", "zone": "z1"]),
                Session.call(5, "export", ["path": p, "format": "jpeg", "zones": "each", "out": "zones"]),
                Session.call(6, "export", ["path": p, "format": "pdf", "zones": "pages", "out": "zones.pdf"]),
                Session.call(7, "export", ["path": p, "format": "png", "zones": "each"]),
                Session.call(8, "export", ["path": p, "format": "csv", "zone": "Ideas"]),
                Session.call(9, "export", ["path": p, "format": "png", "zones": "each", "out": "/tmp/escape"]),
                Session.request(10, "tools/list"),
            ])
        _ = s.run()
        #expect(s.text(2).contains("Free tier") && !s.text(2).contains("Channels"))
        #expect(s.text(3).contains("Parking lot") && !s.text(3).contains("Someday"))
        let image = s.response(4)?["result"]?["content"]?.arrayValue?.first
        #expect(image?["type"] == "image")
        let zones = box.maps.appending(path: "zones")
        #expect(s.text(5).hasPrefix("Wrote 2 files to \(zones.path)"), "\(s.text(5))")
        for n in ["Ideas.jpg", "Q3-Q4- plan.jpg"] {
            #expect(FileManager.default.fileExists(atPath: zones.appending(path: n).path), "\(n)")
        }
        #expect(PDFDocument(url: box.maps.appending(path: "zones.pdf"))?.pageCount == 2)
        #expect(s.isError(7) && s.text(7).contains("give “out”"))
        #expect(s.isError(8) && s.text(8).contains("svg, png, jpeg, pdf"))
        #expect(s.isError(9) && s.text(9).contains("outside the allowed folders"))
        let export = s.response(10)?["result"]?["tools"]?.arrayValue?.first { $0["name"] == "export" }
        let props = export?["inputSchema"]?["properties"]
        #expect(props?["branch"] != nil && props?["zone"] != nil && props?["zones"]?["enum"] == ["each", "pages"])
    }

    /// OPN-285: the MCP export never replaces a file: one already there (refused before
    /// anything is asked), one that arrives while the user is asked, and among zones "each",
    /// one zone's file, already there or arriving, so that none of the export's is left.
    @Test func mcpExportNeverReplacesAFile() throws {
        let box = try sandbox()
        defer { box.remove() }
        let fm = FileManager.default
        let p = JSONValue.string(box.plan.path)
        let theirs = Data("# Theirs\n".utf8)
        func refusal(_ tools: MapTools, _ args: [String: JSONValue]) -> String {
            do {
                _ = try tools.call("export", args)
                return ""
            } catch { return "\(error)" }
        }
        func hidden(_ dir: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(".") }
        }
        // A file that's there: refused, the user isn't asked, the file is untouched.
        let mine = box.maps.appending(path: "plan.md")
        try theirs.write(to: mine)
        var asked = 0
        let counting = MapTools(policy: box.policy(files: .ask)) { _ in
            asked += 1
            return true
        }
        #expect(
            refusal(counting, ["path": p, "format": "md", "out": "plan.md"])
                == "plan.md already exists; export never replaces a file. Choose another “out”, or remove it first.")
        #expect(asked == 0, "nothing to approve")
        #expect(try Data(contentsOf: mine) == theirs)
        // A file that appears while the user is asked is kept, not replaced.
        let late = box.maps.appending(path: "late.svg")
        let asking = MapTools(policy: box.policy(files: .ask)) { _ in
            try? theirs.write(to: late)
            return true
        }
        #expect(refusal(asking, ["path": p, "format": "svg", "out": "late.svg"]).hasPrefix("late.svg already exists"))
        #expect(try Data(contentsOf: late) == theirs, "the file that arrived is untouched")
        #expect(hidden(box.maps).isEmpty, "no temporary file is left: \(hidden(box.maps))")
        // zones "each" with one zone's file already in the folder: none is written.
        let doc = try MapFiles.read(box.plan)
        let names = CLIFormat.png.zoneFiles(doc, canvas: nil).map(\.name)
        #expect(names.count == 2)
        let tools = MapTools(policy: box.policy())
        let zones = box.maps.appending(path: "zones")
        try fm.createDirectory(at: zones, withIntermediateDirectories: true)
        try theirs.write(to: zones.appending(path: names[0]))
        #expect(
            refusal(tools, ["path": p, "format": "png", "zones": "each", "out": "zones"])
                == "\(names[0]) already exists in zones; export never replaces a file. Choose another “out”, or remove it first."
        )
        #expect(try fm.contentsOfDirectory(atPath: zones.path) == [names[0]])
        #expect(try Data(contentsOf: zones.appending(path: names[0])) == theirs)
        // The last zone's file arrives while the user is asked: it's kept, and the files this
        // export had already moved in are taken back out.
        let racing = box.maps.appending(path: "racing")
        let racer = MapTools(policy: box.policy(files: .ask)) { _ in
            try? fm.createDirectory(at: racing, withIntermediateDirectories: true)
            try? theirs.write(to: racing.appending(path: names[1]))
            return true
        }
        #expect(
            refusal(racer, ["path": p, "format": "png", "zones": "each", "out": "racing"])
                .hasPrefix("\(names[1]) already exists in racing"))
        #expect(try fm.contentsOfDirectory(atPath: racing.path) == [names[1]])
        #expect(try Data(contentsOf: racing.appending(path: names[1])) == theirs)
        // With nothing in the way, every zone is written, as before.
        #expect(refusal(tools, ["path": p, "format": "png", "zones": "each", "out": "fresh"]) == "")
        let fresh = box.maps.appending(path: "fresh")
        #expect(try Set(fm.contentsOfDirectory(atPath: fresh.path)) == Set(names))
    }
}
