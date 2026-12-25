#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
import os
#endif

/// Code a diagram type's package can name (OPN-134): the rule checks behind its `rules`.
/// The manifest switches checks on and gives each a severity; the provider runs them.
public protocol DiagramRuleProvider {
    /// What a manifest's `rules.provider` says.
    static var id: String { get }
    /// The checks it can run, by id.
    static var checkIDs: [String] { get }
    /// The node kinds its code names (a fix inserts one, a check or a number looks for one). A
    /// package naming it must have each among the kinds its rules see (`DiagramKit.problems`).
    static var kinds: [NodeType] { get }
    /// The check through which it reports the connections the package refuses, or nil. When a
    /// type's rules name a provider that has one, the connection table is that provider's
    /// business and `ConnectionRules.check` leaves the type alone, so nothing is flagged twice.
    static var refusalCheck: String? { get }
}

/// A package that can't be used, and every reason why.
public struct DiagramKitError: Error, Equatable, CustomStringConvertible, Sendable {
    /// The package's folder name (or id).
    public var package: String
    public var problems: [String]

    public init(package: String, problems: [String]) {
        self.package = package
        self.problems = problems
    }

    public var description: String {
        "The “\(package)” diagram type can’t be used: \(problems.joined(separator: "; "))"
    }
}

/// The diagram types that run from packages (OPN-134, OPN-135). A package is a folder: its
/// `type.json` and the files that names. Packages are read and checked once, on first use;
/// the descriptors (`DiagramDescriptor.all`) take them in from there, so looking a type up
/// costs what it always did. The built-ins are NexusCore's `Types/`; a data-only pack (0.9)
/// goes through `load(folder:)` and the same checks.
public enum DiagramKit {
    /// The providers a package can name. Data-only packs (0.9) can name these and nothing else.
    public static var ruleProviders: [any DiagramRuleProvider.Type] { [DFDRules.self] }

    /// The inference code a package's `inference.provider` can name (OPN-136).
    public static let inferenceProviders: [DiagramInferenceProvider] = [
        .flow, .participants, .classes, .entities, .systems,
    ]

    public static func inferenceProvider(_ id: String) -> DiagramInferenceProvider? {
        inferenceProviders.first { $0.id == id }
    }

    /// The drawing code a package's `drawing` can name: decorations on typed nodes and how
    /// tree edges draw as flows. The code is NexusScene's (`SceneBuilder.drawings`, held to
    /// this list by a test); NexusCore keeps the names so a package is checked where it loads.
    public static let drawingIDs = [
        "architecture", "classDiagram", "dataFlow", "flowchart", "sequence", "swimlane", "threatModel",
    ]

    /// The drawings whose code draws a type's tree edges as flows (`TechDrawing.flow`): what
    /// can't be one edge kind, such as the flowchart's decision branches leaving sideways and
    /// the swimlane's hand-off labels. A technical type naming one may leave out `edgeKinds`
    /// by saying `drawingDrawsFlows` (OPN-136 stage C, OPN-327). NexusScene's, held to
    /// `SceneBuilder.drawings` by a test.
    public static let flowDrawingIDs = ["architecture", "flowchart", "swimlane", "threatModel"]

    /// `flowDrawingIDs` as a loader message lists them: “a, b, c or d”.
    static var flowDrawingList: String {
        flowDrawingIDs.dropLast().joined(separator: ", ") + " or " + (flowDrawingIDs.last ?? "")
    }

    /// The routers a package's `relationships.router` can name: `ranks` is NexusLayout's
    /// `RankRouter`, right-angled lines through the strips between a graph's ranks (D777).
    public static let routerIDs = ["ranks"]

    /// How `relationships.feedback` can draw a line against the flow: straight back, or looping
    /// round to come in from behind like any other (D781).
    public static let feedbackIDs = ["direct", "loop"]

    /// What `relationships.ports` can end a routed line on, besides a box's side: its rows.
    public static let portIDs = ["rows"]

    /// The theme's colour modes a package's `colorMode` can name.
    public static let colorModes = ["branch", "type", "risk"]

    /// The interface code a package's `chrome` can name: panels, cards and keys that are one
    /// kind of diagram's feature (OPN-136). The code is NexusCanvas's (`DiagramChrome.providers`,
    /// held to this list by a test), as the drawings are NexusScene's.
    public static let chromeIDs = [
        "architecture", "classDiagram", "dataFlow", "flow", "links", "sequence", "systems", "threatModel",
        "transitions",
    ]

    /// The featured Convert tiles, numbered and chosen by the digit keys 1–8.
    public static let maxFeaturedTiles = 8

    /// The drawings a package's `thumbnail` can borrow by name: each is the `thumbnailLines` of
    /// the built-in type that gives the name too (a test holds the two together). A type with a
    /// drawing of its own needs no name, so it isn't added here (D776).
    public static let thumbnailIDs = [
        "architecture", "brace", "classDiagram", "dataFlow", "erDiagram", "fishbone", "flowchart", "logic", "matrix",
        "mindmap", "org", "sequence", "stateDiagram", "swimlane", "threatModel", "timeline", "tree", "treeTable",
        "whiteboard",
    ]

    // MARK: Types added for a call

    /// The types `withTypes` adds, with the built-ins, as `DiagramDescriptor` reads them.
    struct AddedTypes: Sendable {
        let all: [DiagramDescriptor]
        let byType: [DiagramType: DiagramDescriptor]
    }

    /// Set only inside `withTypes`, for the task that called it.
    @TaskLocal static var added: AddedTypes? = nil

    /// Runs `body` with `packages` as diagram types beside the built-ins (OPN-136):
    /// `DiagramDescriptor.all` lists them and every lookup finds them, inferring, checking,
    /// laying out, drawing and exporting as for a built-in. Only `body`'s task sees them;
    /// other tasks and threads keep the built-ins, so nothing outside the call changes. For
    /// proving a type needs only its package, and for trying a pack before it's installed;
    /// the 0.9 registry merges installed packs at launch instead. Throws a `DiagramKitError`
    /// for a package that takes a type's id or order or a starter id the kit lists, or
    /// doesn't fit (`problems`). Nested, it adds to the outer call's types. Lists built once
    /// for the process (`builtIn`) never see them.
    public static func withTypes<T>(_ packages: [DiagramTypePackage], _ body: () throws -> T) throws -> T {
        var descriptors = DiagramDescriptor.all
        var added = Array((Self.added?.byType ?? [:]).values)
        // Starter ids are the picker's and `nexus new --starter`'s: one starter each. A built-in
        // that failed (`withFailures`) lists none, as in a build where it didn't load, and
        // `StarterLibrary` leaves them out the same way (`unloadedStarterIDs`).
        var starterIDs = Set(builtIns.flatMap(\.starters).map(\.id)).subtracting(unloadedStarterIDs)
            .union(addedPackages.flatMap(\.starters).map(\.id))
        for p in packages {
            var found = problems(p)
            if let other = descriptors.first(where: { $0.type == p.type }) {
                found.append("its id “\(p.id)” is already “\(other.name)”’s")
            }
            if let other = descriptors.first(where: { $0.order == p.order }) {
                found.append("its order \(p.order) is “\(other.type.rawValue)”’s")
            }
            found += placeProblems(p, beside: descriptors)
            for s in p.starters where starterIDs.contains(s.id) {
                found.append("its starter id “\(s.id)” is already listed")
            }
            guard found.isEmpty else { throw DiagramKitError(package: p.id, problems: found) }
            let d = DiagramDescriptor(package: p)
            descriptors.append(d)
            added.append(d)
            starterIDs.formUnion(p.starters.map(\.id))
        }
        let scope = AddedTypes(
            all: descriptors.sorted { $0.order < $1.order },
            byType: Dictionary(added.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first }))
        return try $added.withValue(scope) { try body() }
    }

    /// The packages the running `withTypes` calls added, in type order; empty outside them.
    /// Their starters and guides are listed beside the built-ins' while they run (OPN-330).
    public static var addedPackages: [DiagramTypePackage] {
        guard let a = added else { return [] }
        return a.all.compactMap { a.byType[$0.type]?.kit }
    }

    /// The built-in packages that loaded, in folder order.
    public static let builtIns: [DiagramTypePackage] = loadedBuiltIns.packages
    /// Why any built-in didn't load. Empty in a good build; the tests hold it to that.
    public static let builtInErrors: [DiagramKitError] = loadedBuiltIns.errors

    static let loadedBuiltIns: (packages: [DiagramTypePackage], errors: [DiagramKitError]) = {
        guard let folder = builtInFolder else {
            let missing = [DiagramKitError(package: "Types", problems: ["NexusCore’s bundle has no Types folder"])]
            #if canImport(FoundationEssentials)
            // Expected: no resource bundle without Foundation, so no built-ins until the web
            // host hands the packages over (OPN-154). Said in builtInErrors, not stopped on.
            #else
            report(missing)
            #endif
            return ([], missing)
        }
        var loaded = loadAll(in: folder)
        loaded.errors += missingBuiltIns(loaded: loaded.packages, errors: loaded.errors)
        report(loaded.errors)
        return loaded
    }()

    // MARK: Types that didn't load (OPN-297)

    /// The types the app ships, one package each in `Types/` (a test holds this to the
    /// folders). One that doesn't load is a broken build: its documents open read-only with a
    /// message naming it, never drawn as another type. A type no build ships (from a newer
    /// file) isn't among them and still reads as a mind map (D6).
    public static let builtInIDs: [DiagramType] = [
        .mindmap, .logic, .brace, .org, .tree, .treeTable, .timeline, .fishbone, .matrix, .flowchart, .swimlane,
        .dfd, .threatModel, .architecture, .sequence, .whiteboard,
        DiagramType(rawValue: "classDiagram"),  // OPN-138: a package with no code-era case
        DiagramType(rawValue: "erDiagram"),  // OPN-139
        DiagramType(rawValue: "stateDiagram"),  // OPN-140
        DiagramType(rawValue: "networkDiagram"),  // OPN-142
        DiagramType(rawValue: "c4Diagram"),  // OPN-141
    ]

    /// An error for each of `expecting` that neither loaded nor failed with an error of its
    /// own: its folder isn't in the bundle. Without this a missing folder would be silent.
    static func missingBuiltIns(
        loaded: [DiagramTypePackage], errors: [DiagramKitError], expecting: [DiagramType] = builtInIDs
    ) -> [DiagramKitError] {
        let named = Set(loaded.map(\.id) + errors.map(\.package))
        return expecting.filter { !named.contains($0.rawValue) }.map {
            DiagramKitError(package: $0.rawValue, problems: ["its package is missing"])
        }
    }

    /// Why `type` didn't load: a type the app ships with no descriptor, because its package
    /// is broken, missing or refused its place. Nil for a type that loaded, and for one no
    /// build ships.
    public static func failure(_ type: DiagramType) -> DiagramKitError? {
        if let failed, let e = failed[type] { return e }
        guard builtInIDs.contains(type), DiagramDescriptor.byType[type] == nil else { return nil }
        let errors = builtInErrors + DiagramDescriptor.placedBuiltIns.errors
        return errors.first { $0.package == type.rawValue }
            ?? errors.first { $0.package == "Types" }
            ?? DiagramKitError(package: type.rawValue, problems: ["its package didn’t load"])
    }

    /// The types of `doc`'s canvases that didn't load, once each, in tab order (canvases not
    /// in the order last). A document with any is read-only.
    public static func unloadedTypes(in doc: DocumentModel) -> [DiagramType] {
        let ordered = doc.canvasOrder.compactMap { doc.canvases[$0] }
        let rest = doc.canvases.values.filter { !doc.canvasOrder.contains($0.id) }.sorted { $0.id < $1.id }
        var out: [DiagramType] = []
        for c in ordered + rest where !out.contains(c.type) && failure(c.type) != nil { out.append(c.type) }
        return out
    }

    /// Inside `withFailures`, the ids of the starters the failed built-ins carry: none is
    /// listed, as in a build where its type didn't load, so an added type may use the id
    /// (`withTypes`) and a lookup by id finds that one (`StarterLibrary`). Empty outside.
    public static var unloadedStarterIDs: Set<String> {
        guard let failed else { return [] }
        return Set(builtIns.filter { failed[$0.type] != nil }.flatMap(\.starters).map(\.id))
    }

    /// Set only inside `withFailures`, for the task that called it.
    @TaskLocal static var failed: [DiagramType: DiagramKitError]? = nil

    /// Runs `body` as a build in which each of `errors`' packages (by folder name, the type's
    /// id) didn't load: `failure` answers with its error, and the type is in no list and has
    /// no descriptor of its own, as in a release build where it failed. Only `body`'s task
    /// sees it. For testing what a broken package does without breaking the build's own.
    public static func withFailures<T>(_ errors: [DiagramKitError], _ body: () throws -> T) rethrows -> T {
        try $failed.withValue(failures(errors)) { try body() }
    }

    nonisolated(nonsending) public static func withFailures<T>(
        _ errors: [DiagramKitError], _ body: nonisolated(nonsending) () async throws -> T
    ) async rethrows -> T {
        try await $failed.withValue(failures(errors), operation: body)
    }

    static func failures(_ errors: [DiagramKitError]) -> [DiagramType: DiagramKitError] {
        var out = failed ?? [:]
        for e in errors { out[DiagramType(rawValue: e.package)] = e }
        return out
    }

    /// `Bundle.module` traps when NexusCore's resource bundle is missing altogether, so a
    /// nil here only means a bundle that came without its `Types` folder.
    public static var builtInFolder: URL? { Bundle.module.url(forResource: "Types", withExtension: nil) }

    static let log = Logger(subsystem: "com.opennexus.core", category: "DiagramKit")

    /// A built-in that doesn't load is a broken build, never a quiet one: every problem is
    /// logged as an error, and a debug build stops on it.
    static func report(_ errors: [DiagramKitError]) {
        guard !errors.isEmpty else { return }
        for e in errors { say(e) }
        assertionFailure(errors.map(\.description).joined(separator: "\n"))
    }

    /// Logs each problem with a package.
    static func say(_ e: DiagramKitError) {
        for problem in e.problems {
            log.error("Diagram type \(e.package, privacy: .public): \(problem, privacy: .public)")
        }
    }

    /// The packages whose interface places are free: a Convert tile, a Home card or a turn
    /// at the assistant's words that an earlier package holds is refused, naming the holder,
    /// as `loadAll` refuses a repeated id or order (OPN-136 stage B).
    public static func place(
        _ packages: [DiagramTypePackage]
    ) -> (packages: [DiagramTypePackage], errors: [DiagramKitError]) {
        var taken: [DiagramDescriptor] = []
        var kept: [DiagramTypePackage] = []
        var errors: [DiagramKitError] = []
        for p in packages {
            let problems = placeProblems(p, beside: taken)
            if problems.isEmpty {
                kept.append(p)
                taken.append(DiagramDescriptor(package: p))
            } else {
                errors.append(DiagramKitError(package: p.id, problems: problems))
            }
        }
        return (kept, errors)
    }

    /// Where `p` takes an interface place one of `descriptors` holds.
    static func placeProblems(_ p: DiagramTypePackage, beside descriptors: [DiagramDescriptor]) -> [String] {
        var out: [String] = []
        let others = descriptors.filter { $0.type != p.type }
        if let tile = p.convert.tile, let order = p.convert.order,
            let other = others.first(where: { $0.convert.tile == tile && $0.convert.order == order })
        {
            out.append("its Convert tile \(tile.rawValue) \(order) is “\(other.type.rawValue)”’s")
        }
        if let order = p.convert.wordOrder, let other = others.first(where: { $0.convert.wordOrder == order }) {
            out.append("its convert wordOrder \(order) is “\(other.type.rawValue)”’s")
        }
        if let order = p.home?.order, let other = others.first(where: { $0.homeOrder == order }) {
            out.append("its Home card \(order) is “\(other.type.rawValue)”’s")
        }
        return out
    }

    static let byID: [String: DiagramTypePackage] = Dictionary(
        builtIns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    /// A built-in package by type id.
    public static func package(_ id: String) -> DiagramTypePackage? { byID[id] }

    // MARK: Loading

    /// Every package folder in `folder`, sorted by name. A package that doesn't load, or
    /// repeats another's id or order, is left out with its error. Their starters are read and
    /// checked when first asked for (OPN-323).
    public static func loadAll(in folder: URL) -> (packages: [DiagramTypePackage], errors: [DiagramKitError]) {
        #if canImport(FoundationEssentials)
        // No URL resource values in FoundationEssentials: the same listing by path (OPN-151).
        let dirs = Portable.subfolders(of: folder).sorted { $0.lastPathComponent < $1.lastPathComponent }
        #else
        let fm = FileManager.default
        let dirs =
            ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        #endif
        var packages: [DiagramTypePackage] = []
        var errors: [DiagramKitError] = []
        for dir in dirs {
            do {
                let p = try loadDeferringStarters(folder: dir)
                if let other = packages.first(where: { $0.id == p.id || $0.order == p.order }) {
                    let clash = other.id == p.id ? "id “\(p.id)”" : "order \(p.order)"
                    errors.append(
                        DiagramKitError(
                            package: dir.lastPathComponent, problems: ["has the same \(clash) as “\(other.id)”"]))
                    continue
                }
                packages.append(p)
            } catch let e as DiagramKitError {
                errors.append(e)
            } catch {
                errors.append(DiagramKitError(package: dir.lastPathComponent, problems: ["\(error)"]))
            }
        }
        return (packages, errors)
    }

    /// Reads and checks the package in `folder`, but reads no starter until `starters` is asked for
    /// (OPN-323, D746): only `type.json` and the guide it names. For the app's own packages, whose
    /// starters and sizes the tests check by `load(folder:)` and `checkedStarters`; a pack from
    /// elsewhere goes through the first.
    static func loadDeferringStarters(folder: URL) throws -> DiagramTypePackage {
        let name = folder.lastPathComponent
        let manifest = folder.appending(path: "type.json")
        guard FileManager.default.fileExists(atPath: manifest.path) else {
            throw DiagramKitError(package: name, problems: ["type.json is missing"])
        }
        let data: Data
        do {
            data = try Data(contentsOf: manifest)
        } catch {
            throw DiagramKitError(package: name, problems: ["can’t be read (\(error.localizedDescription))"])
        }
        return try decode(manifest: data, source: name, starters: .deferred) { path in
            // Only what is in the folder.
            guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
            return try? Data(contentsOf: folder.appending(path: path))
        }
    }

    /// Reads and checks the package in `folder`, starters too. A starter that can't be used is left
    /// out and the type stays (D894): `starters` says so when first asked for, and
    /// `checkedStarters` throws it.
    public static func load(folder: URL) throws -> DiagramTypePackage {
        let name = folder.lastPathComponent
        let files: [String: Data]
        do {
            files = try readFiles(folder)
        } catch let e as DiagramKitError {
            throw e
        } catch {
            throw DiagramKitError(package: name, problems: ["can’t be read (\(error.localizedDescription))"])
        }
        guard let manifest = files["type.json"] else {
            throw DiagramKitError(package: name, problems: ["type.json is missing"])
        }
        return try decode(manifest: manifest, source: name, starters: .kept) { files[$0] }
    }

    /// Reads and checks a package from its files, by path relative to its folder. Throws a
    /// `DiagramKitError` naming each problem, a bad starter's too.
    public static func decode(manifest data: Data, files: [String: Data], source: String) throws -> DiagramTypePackage {
        try decode(manifest: data, source: source, starters: .checked) { files[$0] }
    }

    static func decode(
        manifest data: Data, source: String, starters: DiagramTypePackage.StarterReading,
        file: @escaping @Sendable (String) -> Data?
    ) throws -> DiagramTypePackage {
        let p: DiagramTypePackage
        do {
            p = try DiagramTypePackage(
                manifest: DiagramTypePackage.json(data, path: "type.json"), starters: starters, file: file)
        } catch let e as ModelDecodingError {
            throw DiagramKitError(package: source, problems: [e.description])
        }
        let found = problems(p)
        guard found.isEmpty else { throw DiagramKitError(package: source, problems: found) }
        return p
    }

    /// The most files a package may hold, the largest one file may be, and the most they
    /// may weigh together: far above any built-in (the data flow package is 6 files and
    /// 13 KB), and checked from the files' sizes before any is read, so a stray folder or
    /// a huge file in a pack (0.9) is refused rather than loaded.
    public static let maxFiles = 256
    public static let maxFileBytes = 1 << 20
    public static let maxTotalBytes = 8 << 20

    /// Every file under `folder`, by path relative to it, within the limits above.
    static func readFiles(_ folder: URL) throws -> [String: Data] {
        let name = folder.lastPathComponent
        let base = folder.resolvingSymlinksInPath().path
        #if canImport(FoundationEssentials)
        // No URL resource values in FoundationEssentials: the same walk by path (OPN-151),
        // reading each folder only as it gets there, so a limit stops it as the enumerator's.
        let items = Portable.items(under: folder)
        #else
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys))
        else { return [:] }
        let items = e.lazy.compactMap { $0 as? URL }.map { url in
            let values = try? url.resourceValues(forKeys: keys)
            return (url: url, isRegularFile: values?.isRegularFile == true, size: values?.fileSize ?? 0)
        }
        #endif
        var found: [(path: String, url: URL)] = []
        var total = 0
        for (url, isRegularFile, size) in items where !url.lastPathComponent.hasPrefix(".") {
            guard isRegularFile else { continue }
            let path = url.resolvingSymlinksInPath().path
            guard path.hasPrefix(base + "/") else { continue }
            let relative = String(path.dropFirst(base.count + 1))
            guard size <= maxFileBytes else {
                throw DiagramKitError(
                    package: name, problems: ["“\(relative)” is \(size) bytes; a file may be \(maxFileBytes) at most"])
            }
            total += size
            found.append((relative, url))
            guard found.count <= maxFiles else {
                throw DiagramKitError(package: name, problems: ["has more than \(maxFiles) files"])
            }
            guard total <= maxTotalBytes else {
                throw DiagramKitError(
                    package: name, problems: ["its files come to more than \(maxTotalBytes) bytes"])
            }
        }
        var out: [String: Data] = [:]
        for f in found { out[f.path] = try Data(contentsOf: f.url) }
        return out
    }

    // MARK: Checks

    /// What's wrong with a package that read: missing required parts, and parts that don't
    /// fit together. Empty for a package that can be registered.
    public static func problems(_ p: DiagramTypePackage) -> [String] {
        var out: [String] = []
        func need(_ ok: Bool, _ problem: @autoclosure () -> String) {
            if !ok { out.append(problem()) }
        }
        func matches(_ s: String, _ pattern: String) -> Bool {
            s.range(of: pattern, options: .regularExpression) != nil
        }

        // Identity and names.
        need(p.format >= 1, "format must be 1 or more")
        need(matches(p.id, "^[a-z][A-Za-z0-9]*$"), "id “\(p.id)” must be a letter then letters and digits")
        need(matches(p.version, "^[0-9]+\\.[0-9]+\\.[0-9]+$"), "version “\(p.version)” must be major.minor.patch")
        need(!p.name.isEmpty, "a type needs a name")
        need(!p.summary.isEmpty, "a type needs a summary")
        need(!p.aliases.isEmpty, "a type needs search aliases")
        need(matches(p.tint, "^#[0-9A-Fa-f]{6}$"), "tint “\(p.tint)” must be #RRGGBB")
        need(!p.rootText.isEmpty, "a type needs the root topic’s text")

        // Layout.
        // Letters, a dot, letters: the schema's pattern, so the two agree.
        let structurePattern = "^[A-Za-z]+\\.[A-Za-z]+$"
        need(
            matches(p.layout.structure.rawValue, structurePattern),
            "layout structure “\(p.layout.structure.rawValue)” isn’t family.variant")
        let graph = [p.layout.direction == nil, p.layout.rankGap == nil, p.layout.nodeGap == nil]
        if graph.contains(false) {
            need(!graph.contains(true), "a graph layout gives its direction, rankGap and nodeGap together")
            need(["right", "down"].contains(p.layout.direction ?? "right"), "layout direction must be right or down")
            need((p.layout.rankGap ?? 1) >= 1 && (p.layout.nodeGap ?? 1) >= 1, "layout gaps must be 1 or more")
        }

        // Kinds.
        let kinds = Set(p.nodeKinds.map(\.id))
        if p.technical {
            need(!p.nodeKinds.isEmpty, "a technical type needs node kinds")
            // Not when the package says its drawing draws its flows (`drawingDrawsFlows`), or
            // when it is laid out as lifelines: a lifeline layout draws no tree edges, its
            // messages are relationships. Naming a flow drawing alone isn't enough (OPN-327): a
            // pack may name one only for its decorations.
            need(
                !p.edgeKinds.isEmpty || p.drawingDrawsFlows
                    || p.layout.structure.family == DiagramDescriptor.lifelineFamily,
                "a technical type needs an edge kind for its flows")
        }
        if p.drawingDrawsFlows {
            need(p.technical, "only a technical type’s drawing draws its flows")
            need(
                p.drawing.map(flowDrawingIDs.contains) == true,
                "drawingDrawsFlows needs a drawing that draws flows (\(flowDrawingList))")
            // The first edge kind draws tree edges when there is one, so the drawing's flow
            // code would never run.
            need(p.edgeKinds.isEmpty, "a type whose drawing draws its flows has no edge kinds")
        }
        need(kinds.count == p.nodeKinds.count, "node kind ids repeat")
        need(Set(p.nodeKinds.map(\.slug)).count == p.nodeKinds.count, "node kind slugs repeat")
        for k in p.nodeKinds {
            need(
                ![k.name, k.caption, k.slug, k.shape, k.category].contains(""),
                "node kind “\(k.id.rawValue)” needs a name, caption, slug, shape and category")
            need(!k.style.isEmpty, "node kind “\(k.id.rawValue)” needs a style")
        }
        need(Set(p.edgeKinds.map(\.id)).count == p.edgeKinds.count, "edge kind ids repeat")
        func known(_ t: NodeType?, _ field: String) {
            guard let t else { return }
            need(kinds.contains(t), "\(field) names “\(t.rawValue)”, which isn’t one of the type’s node kinds")
        }

        // Inference.
        if p.asksForNodeTypes {
            need(p.technical, "only a technical type asks for node types")
            need(p.inference != nil, "a type that asks for node types needs inference to suggest them")
        }
        if let i = p.inference {
            known(i.root, "inference.root")
            known(i.otherwise, "inference.otherwise")
            known(i.imported, "inference.imported")
            for b in i.byText {
                known(b.kind, "inference.byText")
                need(!b.words.isEmpty, "inference for “\(b.kind.rawValue)” needs words")
            }
        }

        // Connections.
        for c in p.connections {
            known(c.from, "a connection")
            known(c.to, "a connection")
            need(c.allowed || !(c.why ?? "").isEmpty, "a refused connection says why")
        }

        // Rules.
        if let r = p.rules {
            if let provider = ruleProviders.first(where: { $0.id == r.provider }) {
                for c in r.checks {
                    need(
                        provider.checkIDs.contains(c.id), "rule provider “\(r.provider)” has no check “\(c.id)”")
                }
            } else {
                need(false, "no rule provider is called “\(r.provider)”")
            }
            need(!r.checks.isEmpty, "rules switch on at least one check")
            need(Set(r.checks.map(\.id)).count == r.checks.count, "rule checks repeat")
            if let ruled = r.kinds {
                need(!ruled.isEmpty, "rules.kinds lists at least one kind")
                need(Set(ruled).count == ruled.count, "rules.kinds repeat")
                for t in ruled { known(t, "rules.kinds") }
            }
            // What the provider's code names, it must see among the kinds the rules check.
            let seen = Set(r.kinds ?? p.nodeKinds.map(\.id))
            for k in ruleProviders.first(where: { $0.id == r.provider })?.kinds ?? [] {
                need(
                    seen.contains(k),
                    "rule provider “\(r.provider)” checks “\(k.rawValue)”, which isn’t among the kinds its rules see")
            }
            // Refused connections are flagged only between kinds the rules see, so one naming
            // another kind could never be (OPN-327): the threat model without `entity` there
            // would let every entity–store flow pass unchecked. A kind the type doesn't have is
            // reported as a connection's, above.
            var unseen: [NodeType] = []
            for c in p.connections where !c.allowed {
                for k in [c.from, c.to].compactMap({ $0 })
                where kinds.contains(k) && !seen.contains(k) && !unseen.contains(k) {
                    unseen.append(k)
                }
            }
            for k in unseen {
                need(
                    false,
                    "a refused connection names “\(k.rawValue)”, which isn’t among the kinds the rules see, so it would never be flagged"
                )
            }
        }

        // Guide, starters, hints, export.
        if let g = p.guide {
            need(g.type == p.type, "the guide is for “\(g.type.rawValue)”, not “\(p.id)”")
            need(!g.steps.isEmpty, "the guide has no steps")
            for step in g.steps {
                for t in step.match.nodeTypes { known(t, "guide step “\(step.id)”") }
                if let rules = step.match.rules {
                    need(rules == p.rules?.provider, "guide step “\(step.id)” checks rules the type doesn’t have")
                }
            }
        }
        // Starters not read yet are checked when they are (`StarterStore`). Not by `starters`, which
        // would say here what is wrong with one, before anyone has asked for them.
        if p.starterStore.isRead {
            let ids = p.starterStore.contents().contents.files.map(\.id)
            need(Set(ids).count == ids.count, "starter ids repeat")
        }

        // Traits and the code they name (OPN-136).
        if let id = p.inference?.provider {
            if let provider = inferenceProvider(id) {
                // What it infers is drawn and offered as the package's kinds, so it must have them.
                for k in provider.kinds {
                    need(
                        kinds.contains(k),
                        "inference provider “\(id)” returns “\(k.rawValue)”, which isn’t one of the type’s kinds")
                }
            } else {
                need(false, "no inference provider is called “\(id)”")
            }
        }
        if let d = p.drawing {
            need(drawingIDs.contains(d), "no drawing is called “\(d)” (\(drawingIDs.joined(separator: ", ")))")
        }
        if let m = p.colorMode {
            need(colorModes.contains(m), "“\(m)” isn’t a colour mode (\(colorModes.joined(separator: ", ")))")
        }

        // The interface it names (OPN-136 stage B).
        if let c = p.chrome {
            need(chromeIDs.contains(c), "no chrome is called “\(c)” (\(chromeIDs.joined(separator: ", ")))")
        }
        // Chrome that shows a type's rules or threats needs the type to have them.
        if p.chrome == "dataFlow" {
            need(
                p.rules?.provider == DFDRules.id,
                "the dataFlow chrome shows the dfd rules’ levels and checks; the type’s rules provider must be dfd")
        }
        if p.chrome == "threatModel" {
            need(p.threats, "the threatModel chrome shows STRIDE threats; the type must declare threats: true")
        }
        if let t = p.thumbnail {
            need(thumbnailIDs.contains(t), "no thumbnail is called “\(t)”")
        }
        let cv = p.convert
        need((cv.tile == nil) == (cv.order == nil), "convert gives its tile and order together")
        // The featured tiles are numbered 1–8, and the digit keys choose them.
        need(
            cv.tile != .featured || (cv.order ?? 1) <= maxFeaturedTiles,
            "a featured Convert tile’s order is 1 to \(maxFeaturedTiles), its digit key")
        need(cv.words.isEmpty == (cv.wordOrder == nil), "convert gives its words and wordOrder together")
        need(Set(cv.words).count == cv.words.count, "convert words repeat")
        for w in cv.words {
            need(
                !w.isEmpty && w == w.lowercased() && !matches(w, "\\p{Cc}"),
                "convert word “\(w)” must be lower case, on one line")
        }
        if let row = p.colorModeRow {
            need(!row.label.isEmpty && !matches(row.label, "\\p{Cc}"), "a colour mode row needs a one-line label")
            need(!row.modes.isEmpty, "a colour mode row offers at least one mode")
            need(Set(row.modes).count == row.modes.count, "colour mode row modes repeat")
            for m in row.modes {
                need(colorModes.contains(m), "“\(m)” isn’t a colour mode (\(colorModes.joined(separator: ", ")))")
            }
            if let m = p.colorMode {
                need(row.modes.contains(m), "the colour mode row doesn’t offer the type’s colour mode “\(m)”")
            }
        }
        if let lanes = p.lanes {
            need(!lanes.isEmpty, "a type with lanes starts with at least one")
            need(Set(lanes.map(\.id)).count == lanes.count, "lane ids repeat")
            need(!lanes.contains { $0.id.isEmpty || $0.title.isEmpty }, "a lane needs an id and a title")
        }
        for (structure, spacing) in p.layout.byStructure.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let name = structure.rawValue
            need(matches(name, structurePattern), "layout byStructure “\(name)” isn’t family.variant")
            // Another variant of the type's own family: the spacing a canvas of the type gets
            // when laid out that way. Its own structure's spacing is the layout's top level.
            need(
                structure.family == p.layout.structure.family,
                "layout byStructure “\(name)” isn’t a \(p.layout.structure.family) structure; the type never uses it")
            need(structure != p.layout.structure, "layout byStructure “\(name)” is the type’s own structure")
            need(["right", "down"].contains(spacing.direction), "layout direction must be right or down")
            need(spacing.rankGap >= 1 && spacing.nodeGap >= 1, "layout gaps must be 1 or more")
        }
        need(
            !p.relationships.pillLabel.isEmpty && p.relationships.routedLine != "",
            "relationships name a label style and a line")
        if let r = p.relationships.router {
            need(routerIDs.contains(r), "no router is called “\(r)” (\(routerIDs.joined(separator: ", ")))")
            need(
                p.technical && p.layout.structure.family != DiagramDescriptor.lifelineFamily,
                "a router needs a technical type laid out as a graph")
        }
        if let f = p.relationships.feedback {
            need(feedbackIDs.contains(f), "feedback is \(feedbackIDs.joined(separator: " or ")), not “\(f)”")
            need(p.relationships.router != nil, "feedback says how a router draws lines; name a router")
        }
        if let ports = p.relationships.ports {
            need(portIDs.contains(ports), "ports is \(portIDs.joined(separator: " or ")), not “\(ports)”")
            need(p.relationships.router != nil, "ports says where a router ends lines; name a router")
            need(!p.compartments.isEmpty, "ports names rows, and this type has no compartments")
        }
        need(p.export.plantuml != "", "export.plantuml names an element")
        // Written into drawn labels and PlantUML text as they are: one line, no control characters.
        let written: [(String, String?)] = [
            ("export.plantuml", p.export.plantuml), ("relationships.pillLabel", p.relationships.pillLabel),
            ("relationships.routedLine", p.relationships.routedLine),
        ]
        for (field, value) in written {
            guard let value else { continue }
            need(!matches(value, "\\p{Cc}"), "\(field) has a control character or a line break")
        }
        for k in p.nodeKinds {
            need(k.edgeProtocol != "", "node kind “\(k.id.rawValue)” names an empty protocol")
            need(Set(k.stride).count == k.stride.count, "node kind “\(k.id.rawValue)” repeats a STRIDE category")
        }
        for h in p.hints {
            need(!h.command.isEmpty && !h.label.isEmpty, "a hint needs a command and a label")
        }
        // Compartments are kinds of the type's own, drawn inside a topic of a graph layout.
        need(Set(p.compartments).count == p.compartments.count, "compartments repeat a kind")
        for k in p.compartments {
            need(kinds.contains(k), "compartment “\(k.rawValue)” isn’t one of the type’s kinds")
        }
        need(
            p.compartments.isEmpty || (p.technical && p.layout.structure.family != DiagramDescriptor.lifelineFamily),
            "compartments need a technical type laid out as a graph")
        for e in p.edgeKinds {
            need(
                e.name.map { !$0.isEmpty && !matches($0, "\\p{Cc}") } ?? true,
                "edge kind “\(e.id)” needs a one-line name")
        }
        need(p.export.mermaid != nil, "a type says how it exports to Mermaid")
        if let m = p.export.mermaid {
            need(
                mermaidFlavours.contains(m),
                "“\(m)” isn’t a Mermaid flavour (\(mermaidFlavours.joined(separator: ", ")))")
        }
        return out
    }

    /// The Mermaid flavours a package's `export.mermaid` can name: those registered in
    /// NexusInterchange (`MermaidFormat.Flavour`), held to this list by a test.
    public static let mermaidFlavours = ["mindmap", "flowchart", "sequence", "class", "er", "state", "network", "c4"]
}
