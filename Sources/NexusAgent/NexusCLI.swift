import Foundation
import NexusCanvas
import NexusCore
import NexusFormat
import NexusInterchange
import NexusScene

/// The `nexus` command line (README §8; artboard 40). Hand-written argument parsing: no
/// package dependencies, so builds never need the network (D89).
@MainActor
public enum NexusCLI {
    public struct IO {
        public var out: (Data) -> Void
        public var err: (String) -> Void
        public var readLine: () -> String?
        public var stdoutIsTerminal: Bool
        public init(
            out: @escaping (Data) -> Void, err: @escaping (String) -> Void, readLine: @escaping () -> String?,
            stdoutIsTerminal: Bool
        ) {
            self.out = out
            self.err = err
            self.readLine = readLine
            self.stdoutIsTerminal = stdoutIsTerminal
        }
        func print(_ s: String) { out(Data((s + "\n").utf8)) }
    }

    /// Where `nexus mcp` looks for the settings OpenNexus writes.
    public struct Environment {
        public var cwd: URL
        public var home: URL
        public var variables: [String: String]
        /// The team that signed this binary (it shares the app's App Group).
        public var team: String?
        /// This binary's path, for the Git settings `nexus git setup` writes.
        public var executable: String?
        /// How `export` puts a file where there was none.
        var mover = NewFileMover()
        public init(cwd: URL, home: URL, variables: [String: String], team: String?, executable: String? = nil) {
            self.cwd = cwd
            self.home = home
            self.variables = variables
            self.team = team
            self.executable = executable
        }
    }

    public static let usage = """
        usage: nexus <command> [options]

          validate <file>                     Check a .nexus or .nexusjson file against the schema.
          read <file> [--canvas <id|title>]   Print a map as an outline with topic ids, task fields
                 [--tasks]                    and comments (--tasks: only topics with task fields).
          export <file> --to <format>         Export a canvas. Text goes to stdout; files go beside
                 [--canvas <id|title>]        the map unless --out is given.
                 [--out <path>] [--scale <n>]
                 [--force]                    Replace files that already exist (refused otherwise).
                 [--branch <topic>]           Only the branch from a topic (id, "A > B" or title):
                                              \(CLIFormat.names(\.exportsBranch)).
                 [--zone <id|title>]          Only one zone and its topics: \(CLIFormat.names(\.exportsZone)).
                 [--zones each|pages]         Every zone, a file each in the --out folder (default
                                              "<map> – Zones"), or one PDF with a page per zone.
                 [--no-notes] [--no-comments] html: every canvas unless --canvas is given; leave
                 [--attachments]              notes or comments out, embed attachments, and keep
                 [--layouts saved|both]       only the layout as saved or Everything too (default).
                                              Formats: \(CLIFormat.names())
          new "<title>" [--type <type>]       Create a map (mindmap, flowchart, dfd, architecture, …),
                 [--starter <id>]             or one from a starter: its topics, titled "<title>".
                 [--out <path>]
          starters                            List the starters: id, diagram type and name; yours
                                              (saved or installed in OpenNexus) last.
          starter install <file>              Install a .nexusstarter or .nexusstarters pack into
                 [--replace|--keep-both]      My Starters; one you have already needs either flag.
          import <file> [--out <path>]        Convert Xmind, OPML, Markdown, Mermaid, … to .nexus.
                 [--viewer-copy]              Also save the map's viewer copy, a .nexusjson included.
          bundle <file|->                     Print a viewer bundle: a map's viewer copy, or a file
                 [--structure <structure>]    as import reads it (- reads Markdown from stdin), each
                 [--title <text>]             Markdown topic with its line. --structure lays it out
                                              as mindmap.balanced, logic.right, org.down, ….
          mcp [--config <agent.json>]         Run the MCP server on stdio (enable it in OpenNexus ›
                                              Settings › Integrations).
          git setup                           In a Git repository: merge maps topic by topic and diff
                                              them as outlines (.gitattributes and git config).
          git textconv <file>                 Print a map file as an outline, one topic per line.
          merge-driver %O %A %B %P            Git's merge driver (set up by git setup): exits 1
                                              when both branches changed the same topic.
          --version, --help

        """

    public static func run(_ args: [String], io: IO, env: Environment) -> Int32 {
        // For scripts/check-resource-bundles.sh: where this process finds its resource bundles.
        if env.variables["NEXUS_DEBUG_BUNDLES"] == "1" {
            io.err("bundles: main \(Bundle.main.bundleURL.path)\n")
            io.err("bundles: NexusCore \(DiagramKit.builtInFolder?.path ?? "none")\n")
            io.err("bundles: NexusFormat \(SchemaValidator.bundledSchemaURL?.path ?? "none")\n")
        }
        guard let command = args.first else {
            io.err(usage)
            return 64
        }
        var rest = Array(args.dropFirst())
        do {
            switch command {
            case "--help", "-h", "help":
                io.print(usage)
                return 0
            case "--version", "-v":
                io.print("nexus \(MCPServer.serverVersion) (OpenNexus)")
                return 0
            case "validate": return try validate(&rest, io: io, env: env)
            case "read": return try read(&rest, io: io, env: env)
            case "export": return try export(&rest, io: io, env: env)
            case "new": return try new(&rest, io: io, env: env)
            case "starters": return starters(io: io, env: env)
            case "starter": return try starter(&rest, io: io, env: env)
            case "import": return try importFile(&rest, io: io, env: env)
            case "bundle": return try bundle(&rest, io: io, env: env)
            case "mcp": return try mcp(&rest, io: io, env: env)
            case "git": return try git(&rest, io: io, env: env)
            case "merge-driver": return try mergeDriver(&rest, io: io, env: env)
            default:
                io.err("nexus: unknown command “\(command)”\n\n" + usage)
                return 64
            }
        } catch let e as UsageError {
            io.err("nexus \(command): \(e.message)\n")
            return 64
        } catch {
            io.err("nexus \(command): \(error)\n")
            return 1
        }
    }

    struct UsageError: Error { var message: String }

    /// Removes `--name value` from args.
    static func option(_ name: String, _ args: inout [String]) throws -> String? {
        guard let i = args.firstIndex(of: name) else { return nil }
        guard i + 1 < args.count else { throw UsageError(message: "\(name) needs a value") }
        let v = args[i + 1]
        args.removeSubrange(i...(i + 1))
        return v
    }

    /// Removes `--name` from args; true when it was there.
    static func flag(_ name: String, _ args: inout [String]) -> Bool {
        guard let i = args.firstIndex(of: name) else { return false }
        args.remove(at: i)
        return true
    }

    static func file(_ path: String, _ env: Environment) -> URL {
        let p = (path as NSString).expandingTildeInPath
        return p.hasPrefix("/") ? URL(fileURLWithPath: p) : env.cwd.appending(path: p)
    }

    static func positional(_ args: [String], _ what: String) throws -> String {
        guard args.count == 1, let a = args.first, !a.hasPrefix("--") else {
            throw UsageError(message: args.isEmpty ? "missing \(what)" : "unexpected \(args.joined(separator: " "))")
        }
        return a
    }

    /// "1 canvas", "2 canvases": a count with its noun, as the CLI's English output says it.
    static func counted(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

    // MARK: validate

    /// The summary `validate` prints after "valid": "1 canvas, 1 topic" (D257).
    static func contentSummary(_ doc: DocumentModel) -> String {
        "\(counted(doc.canvases.count, "canvas", "canvases")), \(counted(doc.topicCount, "topic", "topics"))"
    }

    /// Checks the files as they are on disk (not a re-serialisation), then each canvas.
    public static func validationIssues(_ url: URL) throws -> (issues: [String], summary: String) {
        if url.pathExtension.lowercased() == "nexusjson" {
            let data = try Data(contentsOf: url)
            let doc = try DocumentJSON.parse(data, name: url.lastPathComponent)
            var issues =
                doc.repairs.map { "needs repair: \($0)" }
                + doc.orderedCanvases.flatMap { c in c.validate().map { "\(c.id.rawValue): \($0)" } }
            // The viewer copy (M43), when the file carries one.
            if let render = (try? CanonicalJSON.parse(data))?.objectValue?["render"] {
                issues += SchemaValidator.viewer.validate(render).map { "render: \($0)" }
            }
            return (issues, contentSummary(doc))
        }
        let files = NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate]))
        if PackageCrypto.isEncrypted(files) {
            let issues = SchemaValidator.bundled.validate(package: files.filter { $0.key == "manifest.json" })
            return (issues.map(\.description), "encrypted; contents not checked without the password")
        }
        var issues = SchemaValidator.bundled.validate(package: files).map(\.description)
        if let copy = files["render/viewer.json"] {
            if let v = try? CanonicalJSON.parse(copy) {
                issues += SchemaValidator.viewer.validate(v).map { "render/viewer.json: \($0)" }
            } else {
                issues.append("render/viewer.json is not valid JSON.")
            }
        }
        do {
            let doc = try NexusPackage.read(files: files)
            issues += doc.repairs.map { "needs repair: \($0)" }
            for c in doc.orderedCanvases { issues += c.validate().map { "canvases/\(c.id.rawValue).json: \($0)" } }
            return (issues, contentSummary(doc))
        } catch {
            return (issues + ["\(error)"], "")
        }
    }

    static func validate(_ args: inout [String], io: IO, env: Environment) throws -> Int32 {
        let url = file(try positional(args, "file"), env)
        let (issues, summary) = try validationIssues(url)
        if issues.isEmpty {
            io.print("\(url.lastPathComponent): valid (\(summary))")
            return 0
        }
        issues.forEach { io.print("\(url.lastPathComponent): \($0)") }
        return 1
    }

    // MARK: read

    /// The same outline as the MCP `read_map` tool, or with `--tasks` a task list:
    /// "Design [n3] ☐ — owner Ana · start 2026-11-02 · …".
    static func read(_ args: inout [String], io: IO, env: Environment) throws -> Int32 {
        let canvasRef = try option("--canvas", &args)
        let tasksOnly = args.contains("--tasks")
        args.removeAll { $0 == "--tasks" }
        let url = file(try positional(args, "file"), env)
        let doc = try MapFiles.read(url)
        var ids = doc.canvasOrder
        if let canvasRef {
            do { ids = [try MapTools.canvasID(["canvas": .string(canvasRef)], in: doc)] } catch {
                throw UsageError(message: "\(error)")
            }
        }
        let canvases = ids.compactMap { doc.canvases[$0] }
        guard tasksOnly else {
            io.print(canvases.map(MapTools.outline).joined(separator: "\n\n"))
            return 0
        }
        var lines: [String] = []
        for c in canvases {
            lines.append("# \(c.title.isEmpty ? "Canvas" : c.title) (\(c.id.rawValue) · \(c.type.rawValue))")
            for top in c.tops {
                c.walk(from: top) { id, n, _ in
                    guard let task = MapTools.taskLine(c, id) else { return }
                    let box = n.todo?.done == true ? "☑" : "☐"
                    lines.append(
                        "- \(n.text.replacingOccurrences(of: "\n", with: " ")) [\(id.rawValue)] \(box) — \(task)")
                }
            }
        }
        io.print(lines.joined(separator: "\n"))
        return 0
    }

    // MARK: export

    static func export(_ args: inout [String], io: IO, env: Environment) throws -> Int32 {
        guard let to = try option("--to", &args) ?? option("--format", &args) else {
            throw UsageError(message: "--to <format> is required")
        }
        guard let format = CLIFormat(name: to) else {
            throw UsageError(
                message: "unknown format “\(to)”; use \(CLIFormat.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let canvasRef = try option("--canvas", &args)
        let out = try option("--out", &args) ?? option("-o", &args)
        let scale = try option("--scale", &args).map { s -> Double in
            guard let v = Double(s), v > 0, v <= 8 else { throw UsageError(message: "--scale must be between 0 and 8") }
            return v
        }
        let branch = try option("--branch", &args)
        let zone = try option("--zone", &args)
        let zones = try option("--zones", &args)
        let noNotes = flag("--no-notes", &args)
        let noComments = flag("--no-comments", &args)
        let attachments = flag("--attachments", &args)
        let force = flag("--force", &args)
        let layouts = try option("--layouts", &args)
        if format != .html, noNotes || noComments || attachments || layouts != nil {
            throw UsageError(message: "--no-notes, --no-comments, --attachments and --layouts are for --to html")
        }
        let url = file(try positional(args, "file"), env)
        let doc = try MapFiles.read(url)
        let cid: CanvasID
        let scope: ExportScope
        let html: ExportState.HTMLOptions
        do {
            cid = try MapTools.canvasID(canvasRef.map { ["canvas": .string($0)] } ?? [:], in: doc)
            scope = try ExportScope.parse(
                branch: branch, zone: zone, zones: zones, format: format, in: doc.canvases[cid]!)
            html = try .from(
                canvasNamed: canvasRef != nil, notes: noNotes ? false : nil, comments: noComments ? false : nil,
                attachments: attachments ? true : nil, layouts: layouts)
        } catch {
            throw UsageError(message: "\(error)")
        }
        if scope == .eachZone {
            return try exportZones(doc, cid, format, url: url, out: out, scale: scale, force: force, io, env)
        }
        guard let data = format.export(doc, canvas: cid, scope: scope, scale: scale, html: html) else {
            io.err("nexus export: couldn't export \(format.rawValue)\n")
            return 1
        }
        if out == "-" || (out == nil && format.isText) {
            io.out(data)
            return 0
        }
        // Beside the map, named as the app names a branch or zone export ("Plan – Pricing").
        let suffix = scope.nameSuffix(in: doc.canvases[cid]!)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let beside =
            suffix.isEmpty
            ? url.deletingPathExtension().appendingPathExtension(format.fileExtension)
            : url.deletingLastPathComponent().appending(
                path: url.deletingPathExtension().lastPathComponent + suffix + "." + format.fileExtension)
        let target = out.map { file($0, env) } ?? beside
        guard force || refusals([target], io).isEmpty else { return 1 }
        return try write([(target, data)], force: force, io, env) ? 0 : 1
    }

    /// Writes an export's files and prints their paths. Without `--force` nothing is replaced,
    /// not even a file that appears after the check (OPN-362): all the files are written or none.
    static func write(_ files: [(url: URL, data: Data)], force: Bool, _ io: IO, _ env: Environment) throws -> Bool {
        if force {
            for f in files { try MapFiles.write(f.data, to: f.url) }
        } else {
            do { try env.mover.write(files) } catch let blocked as NewFileMover.Blocked {
                guard blocked.error is NewFileMover.Exists else { throw blocked.error }
                refuse(blocked.url, io)
                return false
            }
        }
        for f in files { io.print(f.url.path) }
        return true
    }

    static func refuse(_ url: URL, _ io: IO) {
        io.err("nexus export: \(url.path) already exists (use --force to replace it)\n")
    }

    /// The export's files that are already there, each named on stderr: without `--force`,
    /// nothing is written over them (OPN-294, D729).
    static func refusals(_ targets: [URL], _ io: IO) -> [URL] {
        let taken = targets.filter { FileManager.default.fileExists(atPath: $0.path) }
        for t in taken { refuse(t, io) }
        return taken
    }

    /// `--zones each`: a file per zone in the `--out` folder (made if needed), or in
    /// "<map> – Zones" beside the map. Prints each file's path. If any is already there,
    /// none is written without `--force`.
    static func exportZones(
        _ doc: DocumentModel, _ cid: CanvasID, _ format: CLIFormat, url: URL, out: String?, scale: Double?, force: Bool,
        _ io: IO, _ env: Environment
    ) throws -> Int32 {
        guard out != "-" else { throw UsageError(message: "--zones each writes a file per zone; give a folder") }
        let folder =
            out.map { file($0, env) }
            ?? url.deletingLastPathComponent().appending(
                path: url.deletingPathExtension().lastPathComponent + " – Zones")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), !isDir.boolValue {
            throw UsageError(message: "\(folder.path) is a file; --zones each needs a folder")
        }
        let files = format.zoneFiles(doc, canvas: cid, scale: scale)
        guard !files.isEmpty else {
            io.err("nexus export: couldn't export \(format.rawValue)\n")
            return 1
        }
        let targets = files.map { folder.appending(path: $0.name) }
        guard force || refusals(targets, io).isEmpty else { return 1 }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try write(zip(targets, files.map(\.data)).map { ($0, $1) }, force: force, io, env) ? 0 : 1
    }

    // MARK: new and import

    static func new(_ args: inout [String], io: IO, env: Environment) throws -> Int32 {
        let typeName = try option("--type", &args)
        let starterID = try option("--starter", &args)
        guard typeName == nil || starterID == nil else {
            throw UsageError(message: "use --type or --starter, not both")
        }
        let starter: Starter
        if let starterID {
            guard let s = StarterLibrary.starter(starterID, mine: myStarters(env: env)) else {
                throw UsageError(message: "unknown starter “\(starterID)”; nexus starters lists them")
            }
            starter = s
        } else {
            let type = DiagramType(rawValue: typeName ?? "mindmap")
            guard MapTools.types.contains(type), let s = StarterLibrary.starter("blank.\(type.rawValue)") else {
                throw UsageError(message: "unknown type; use \(MapTools.types.map(\.rawValue).joined(separator: ", "))")
            }
            starter = s
        }
        let out = try option("--out", &args)
        let title = try positional(args, "title")
        var doc = starter.document(prefs: .isolated())
        if let id = doc.canvasOrder.first, let root = doc.canvases[id]?.root {
            // A template keeps its own topics; a blank map's central topic is the title.
            if starter.isBlank { doc.canvases[id]?.nodes[root]?.text = title }
            doc.canvases[id]?.title = title
        }
        let safe = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let target = out.map { file($0, env) } ?? env.cwd.appending(path: "\(safe).nexus")
        guard !FileManager.default.fileExists(atPath: target.path) else {
            io.err("nexus new: \(target.path) already exists\n")
            return 1
        }
        try MapFiles.write(doc, to: target)
        io.print(target.path)
        return 0
    }

    /// The user's own starters, where the app keeps them (M50): $OPENNEXUS_STARTERS, the
    /// App Group (when this binary is signed by the app's team), then the app's container.
    public static func myStarters(env: Environment) -> MyStarters {
        if let v = env.variables["OPENNEXUS_STARTERS"], !v.isEmpty { return MyStarters(folder: file(v, env)) }
        var candidates: [URL] = []
        if let team = env.team { candidates.append(AppGroup.container(team: team, home: env.home)) }
        candidates.append(
            env.home.appending(
                path: "Library/Containers/com.opennexus.OpenNexus/Data/Library/Application Support/OpenNexus"))
        // The first place the app has run, else the App Group.
        let base = candidates.first { FileManager.default.fileExists(atPath: $0.path) } ?? candidates[0]
        return MyStarters(folder: base.appending(path: "Starters"))
    }

    /// One starter per line: id, diagram type and name, in columns. Blank starters first,
    /// the user's own last.
    static func starters(io: IO, env: Environment) -> Int32 {
        let all = StarterLibrary.all + myStarters(env: env).all
        let idWidth = (all.map(\.id.count).max() ?? 0) + 2
        let typeWidth = (all.map(\.type.rawValue.count).max() ?? 0) + 2
        for s in all {
            io.print(
                s.id.padding(toLength: idWidth, withPad: " ", startingAt: 0)
                    + s.type.rawValue.padding(toLength: typeWidth, withPad: " ", startingAt: 0) + s.name)
        }
        return 0
    }

    /// `nexus starter install <file> [--replace|--keep-both]` (M50).
    static func starter(_ args: inout [String], io: IO, env: Environment) throws -> Int32 {
        guard args.first == "install" else { throw UsageError(message: "use: nexus starter install <file>") }
        args.removeFirst()
        let replace = flag("--replace", &args)
        let keepBoth = flag("--keep-both", &args)
        guard !(replace && keepBoth) else { throw UsageError(message: "use --replace or --keep-both, not both") }
        let url = file(try positional(args, "file"), env)
        let incoming: [Starter]
        do {
            // Mapped, so an oversized file is refused without being read.
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            incoming = try StarterFile.read(data, name: url.lastPathComponent)
        } catch let r as StarterFile.Refusal {
            io.err("nexus starter install: \(r.message)\n")
            return 1
        }
        let mine = myStarters(env: env)
        let clashes = mine.clashes(incoming)
        if !clashes.isEmpty && !replace && !keepBoth {
            io.err(
                "nexus starter install: you already have \(clashes.map { "“\($0.name)” (\($0.id))" }.joined(separator: ", ")); "
                    + "use --replace or --keep-both\n")
            return 1
        }
        for s in try mine.install(incoming, clash: replace ? .replace : .keepBoth) { io.print("\(s.id)  \(s.name)") }
        return 0
    }

    static func importFile(_ args: inout [String], io: IO, env: Environment) throws -> Int32 {
        let out = try option("--out", &args)
        let viewerCopy = flag("--viewer-copy", &args)
        let url = file(try positional(args, "file"), env)
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let imported =
            isDir.boolValue
            ? try Interchange.importFile(
                name: url.lastPathComponent,
                files: NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate])))
            : try Interchange.importFile(name: url.lastPathComponent, data: Data(contentsOf: url))
        let doc = DocumentModel(canvases: imported.canvases, assets: imported.assets)
        let target = out.map { file($0, env) } ?? url.deletingPathExtension().appendingPathExtension("nexus")
        guard !FileManager.default.fileExists(atPath: target.path) else {
            io.err("nexus import: \(target.path) already exists (use --out)\n")
            return 1
        }
        try MapFiles.write(doc, to: target, prefs: viewerCopy ? withViewerCopy() : .shared)
        let r = imported.report
        let extras = [
            r.tasks > 0 ? "\(r.tasks) tasks" : nil, r.dependencies > 0 ? "\(r.dependencies) dependencies" : nil,
            r.comments > 0 ? "\(r.comments) comments" : nil,
        ]
        .compactMap { $0 }.map { " · " + $0 }.joined()
        io.print(
            "\(target.path)\n\(r.canvases) canvases · \(r.topics) topics\(extras) · \(r.notConverted) not converted")
        for item in r.lines { io.print("  · \(item)") }
        // Converted, but not as it was: as the app's report says (D733).
        for item in r.approximationLines { io.print("  ~ \(item)") }
        return 0
    }

    /// The Files settings with the viewer copy on, single-file documents included.
    static func withViewerCopy() -> Preferences {
        let p = Preferences.isolated()
        p.set("files.viewerCopy", true)
        p.set("files.viewerCopyJSON", true)
        return p
    }

    // MARK: bundle

    /// The structures `bundle --structure` takes: the tree layouts a note can have.
    static let structures: [LayoutStructure] = [
        .mindmapBalanced, .mindmapRight, .mindmapLeft, .logicRight, .logicLeft, .braceRight, .braceLeft, .orgDown,
        .treeDown, .treeIndented, .timelineHorizontal, .timelineVertical, .timelineAlternating, .fishboneLeft,
        .fishboneRight, .matrix, .treeTable,
    ]

    /// A viewer bundle on stdout (M49, Obsidian): a map's viewer copy as the app saves it, or
    /// a file read as `import` reads it (Markdown from stdin with `-`). Markdown topics keep
    /// their source lines, as the first canvas's `lines`.
    static func bundle(_ args: inout [String], io: IO, env: Environment) throws -> Int32 {
        let structure = try option("--structure", &args).map(LayoutStructure.init(rawValue:))
        let title = try option("--title", &args)
        if let structure, !structures.contains(structure) {
            throw UsageError(
                message:
                    "unknown structure “\(structure.rawValue)”; use \(structures.map(\.rawValue).joined(separator: ", "))"
            )
        }
        let path = try positional(args, "file")
        let url = path == "-" ? nil : file(path, env)
        var doc: DocumentModel
        var lines: [NodeID: Int] = [:]
        if let url, ["nexus", "nexusjson"].contains(url.pathExtension.lowercased()) {
            guard structure == nil, title == nil else {
                throw UsageError(message: "--structure and --title are for files to read, not maps")
            }
            doc = try MapFiles.read(url)
            guard !doc.encrypted else {
                io.err("nexus bundle: \(url.lastPathComponent) is encrypted; it opens only in OpenNexus\n")
                return 1
            }
        } else {
            let imported: Imported
            if let url {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                let name = title.map { $0 + "." + url.pathExtension } ?? url.lastPathComponent
                imported =
                    isDir.boolValue
                    ? try Interchange.importFile(
                        name: name, files: NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate])))
                    : try Interchange.importFile(name: name, data: Data(contentsOf: url), sourceLines: true)
            } else {
                var text: [String] = []
                while let l = io.readLine() { text.append(l) }
                imported = try Interchange.importFile(
                    name: (title ?? "Note") + ".md", data: Data(text.joined(separator: "\n").utf8), sourceLines: true)
            }
            doc = DocumentModel(canvases: imported.canvases, assets: imported.assets)
            for id in doc.canvasOrder {
                if let structure { doc.canvases[id]?.layout.structure = structure }
                if id == doc.canvasOrder.first { lines = MarkdownFormat.takeSourceLines(&doc.canvases[id]!) }
            }
        }
        guard case .object(var b)? = ViewerCopy.bundle(doc) else {
            io.err("nexus bundle: couldn't draw the map\n")
            return 1
        }
        if !lines.isEmpty, case .array(var canvases)? = b["canvases"], case .object(var first)? = canvases.first {
            first["lines"] = .object(
                Dictionary(uniqueKeysWithValues: lines.map { ($0.key.rawValue, JSONValue.number(Double($0.value))) }))
            canvases[0] = .object(first)
            b["canvases"] = .array(canvases)
        }
        io.out(Data((CanonicalJSON.compact(.object(b)) + "\n").utf8))
        return 0
    }

    // MARK: mcp

    /// The policy file: --config, $OPENNEXUS_AGENT_CONFIG, the App Group (when this binary
    /// is signed by the app's team), then the app's own container.
    public static func policyURL(config: String?, env: Environment) -> URL? {
        if let config { return file(config, env) }
        if let v = env.variables["OPENNEXUS_AGENT_CONFIG"], !v.isEmpty { return file(v, env) }
        var candidates: [URL] = []
        if let team = env.team {
            candidates.append(AppGroup.container(team: team, home: env.home).appending(path: AgentPolicy.fileName))
        }
        candidates.append(
            env.home.appending(
                path:
                    "Library/Containers/com.opennexus.OpenNexus/Data/Library/Application Support/OpenNexus/\(AgentPolicy.fileName)"
            ))
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static let offMessage =
        "The OpenNexus MCP server is off. Turn it on in OpenNexus › Settings › Integrations › Local MCP server, and allow at least one folder."

    public static func serverConfig(config: String?, env: Environment) -> MCPServer.Config {
        guard let url = policyURL(config: config, env: env) else { return .disabled(offMessage) }
        guard let policy = try? AgentPolicy.read(from: url) else {
            return .disabled("Couldn't read OpenNexus's agent settings at \(url.path).")
        }
        return policy.enabled ? .enabled(policy) : .disabled(offMessage)
    }

    static func mcp(_ args: inout [String], io: IO, env: Environment) throws -> Int32 {
        let config = try option("--config", &args)
        guard args.isEmpty else { throw UsageError(message: "unexpected \(args.joined(separator: " "))") }
        let server = MCPServer(
            config: serverConfig(config: config, env: env), input: io.readLine,
            output: { io.out(Data(($0 + "\n").utf8)) }, log: { io.err("nexus mcp: \($0)\n") },
            starters: myStarters(env: env))
        if case .disabled(let why) = server.config { io.err("nexus mcp: \(why)\n") }
        server.run()
        return 0
    }
}
