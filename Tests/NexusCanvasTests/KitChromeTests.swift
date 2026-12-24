import Foundation
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// OPN-136 stage B: NexusCanvas reads what a type shows from its descriptor and its chrome
/// (panels, cards and keys named by id) instead of switching on its id. Each lookup gives
/// every type the answer the switch or list it replaced gave, written out below as that code
/// was; and a type that is only its package joins every list of types the interface shows.
@MainActor
@Suite struct KitChromeTests {
    static let types = KitLookupTests.types

    // MARK: Every lookup answers as its switch did

    /// The conditions each site had, copied from the code before stage B, against the new
    /// lookups, for every type and for a type the switches never named.
    @Test func canvasLookupsAnswerAsTheSwitchesDid() {
        for t in Self.types + [DiagramType(rawValue: "unknownType")] {
            let chrome = DiagramChrome.of(t)
            let d = DiagramDescriptor[t]
            let name = t.rawValue
            // CanvasController+Commands.swift:213, +Diagrams.swift:395, :423 (lane moves, a
            // branch's lane, Move to Lane).
            #expect((d.lanes != nil) == (t == .swimlane), "\(name)")
            // +Diagrams.swift:382 (Tab adds a branch or a message), :523 (message keys).
            #expect(chrome.branches == (t == .flowchart || t == .swimlane), "\(name)")
            #expect(chrome.messages == (t == .sequence), "\(name)")
            // +Diagrams.swift:446, :454, :741 (protocol labels and suggestions).
            #expect(chrome.protocols == (t == .architecture), "\(name)")
            // +Diagrams.swift:547 (Copy as Mermaid writes a sequence, else a flowchart).
            #expect((d.export.mermaid == "sequence") == (t == .sequence), "\(name)")
            // +Diagrams.swift:662, DiagramOverlays.swift:487, :520, FormatPanel.swift:28, :54,
            // GuideViews.swift:229 (STRIDE suggestions, card, threat table, tab, guide ideas).
            #expect(chrome.stride == (t == .threatModel), "\(name)")
            // DiagramOverlays.swift:366, :463 (Levels panel, breadcrumb).
            #expect(chrome.levels == (t == .dfd), "\(name)")
            // DiagramOverlays.swift:421 (the rule card), with the threat table open and shut.
            for tableOpen in [false, true] {
                let now = chrome.ruleCard && !(chrome.stride && tableOpen)
                let before = t == .dfd || (t == .threatModel && !tableOpen)
                #expect(now == before, "\(name) table open: \(tableOpen)")
            }
            // FileViews.swift:450, ViewerBundle.swift:171 (the threat table in exports).
            #expect(d.threats == (t == .threatModel), "\(name)")
            // HomeView.swift:83 (a recent's detail line).
            let detail: DiagramChrome.RecentDetail? =
                switch t {
                case .threatModel: .openThreats
                case .dfd: .dataFlowCanvases
                default: nil
                }
            #expect(chrome.recentDetail == detail, "\(name)")
        }
        // The protocol lookups the architecture chrome now asks with the canvas's type.
        let kinds = Set(Self.types.flatMap { DiagramCatalog.nodeTypes(for: $0) }.map(\.id)).union(["x"])
        for k in kinds {
            let before = DiagramCatalog.icons.first { $0.id == k }?.edgeProtocol
            #expect(DiagramCatalog.defaultProtocol(for: k, in: .architecture) == before, "\(k.rawValue)")
            let suggestions = DiagramCatalog.protocolSuggestions(for: k, in: .architecture)
            #expect(suggestions == DiagramCatalog.protocolSuggestions(for: k), "\(k.rawValue)")
        }
        for text in KitLookupTests.texts {
            #expect(NodeTypeSuggester.suggest(text, for: .architecture) == NodeTypeSuggester.architecture(text))
        }
    }

    /// The slash menu (+Diagrams.swift:65): every type's kinds, then the icons it hasn't
    /// listed, except on an architecture diagram, as the old condition had it; off technical
    /// types, the short list first.
    @Test func slashMenusAreAsBefore() {
        for t in Self.types + [DiagramType(rawValue: "unknownType")] {
            let c = NexusCore.Canvas(id: "c1", title: "", type: t, rootText: "x")
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            var before = DiagramCatalog.nodeTypes(for: t).map { "\($0.slug)|\(Loc.t(t.displayName))" }
            if t != .architecture {
                for info in DiagramCatalog.icons where !before.contains(where: { $0.hasPrefix("\(info.slug)|") }) {
                    before.append("\(info.slug)|\(Loc.t("Icons"))")
                }
            }
            // Unchanged: off technical types the menu opens on artboard 17's short list.
            if !DiagramCatalog.isTechnical(t) {
                let lead = ["process", "db", "actor", "decision"]
                let first = lead.compactMap { slug in before.first { $0.hasPrefix("\(slug)|") } }
                before = first + before.filter { item in !lead.contains { item.hasPrefix("\($0)|") } }
            }
            let now = h.controller.slashItems().filter {
                if case .nodeType = $0.action { return true }
                return false
            }
            #expect(now.map { "\($0.slug)|\($0.section)" } == before, "\(t.rawValue)")
        }
    }

    /// The assistant's "convert into" (+AI.swift:275): the old table, tried in order, against
    /// every pair of its words in a request, both ways round.
    @Test func conversionWordsAreAsBefore() {
        let table: [(String, DiagramType)] = [
            ("dfd", .dfd), ("data flow", .dfd), ("flowchart", .flowchart), ("architecture", .architecture),
            ("sequence", .sequence), ("threat", .threatModel), ("org chart", .org), ("timeline", .timeline),
            ("fishbone", .fishbone), ("swimlane", .swimlane), ("mind map", .mindmap), ("logic", .logic),
        ]
        func before(_ t: String) -> DiagramType? {
            let l = t.lowercased()
            guard l.contains("into a") || l.contains("into an") || l.hasPrefix("convert") else { return nil }
            return table.first { l.contains($0.0) }?.1
        }
        let words = table.map(\.0) + ["poem", "Data Flow", "THREAT MODEL"]
        var requests = ["make a flowchart", "convert", "turn it into an outline", "Convert this into a DFD"]
        for a in words {
            for b in words { requests += ["convert into a \(a) \(b)", "make it into an \(a) with a \(b)"] }
        }
        for r in requests {
            #expect(CanvasController.conversionTarget(r) == before(r), "“\(r)”")
        }
    }

    /// Convert's tiles (+Diagrams.swift:237), Home's New cards (HomeView.swift:150), each
    /// type's card drawing (HomeView.swift:763), the colour-mode rows (ThemeSheets.swift:165,
    /// :213) and the starter picker's blanks: the lists the user sees, written out from the
    /// code before stage B. Since OPN-330 the lists a new type can join are the kit
    /// inventory's (`interfaceMatches`), which held these values when it was written.
    @Test func interfaceListsAreAsBefore() {
        // Literal: all eight are taken (`DiagramKit.maxFeaturedTiles`) and keys 1–8 choose
        // them, so a change here is a user-visible change, not a new type.
        let featured: [DiagramType] = [.mindmap, .logic, .org, .timeline, .flowchart, .dfd, .architecture, .sequence]
        #expect(CanvasController.featuredTypes == featured)
        Self.interfaceMatches(.checkedIn)
        #expect(HomeView.newTypes.allSatisfy { $0.1 == DiagramDescriptor[$0.0].name }, "cards show the type's name")
        for t in Self.types + [DiagramType(rawValue: "unknownType")] {
            let before: String =
                switch t {
                case .logic: "logic"
                case .brace: "brace"
                case .org: "org"
                case .tree: "tree"
                case .fishbone: "fishbone"
                case .matrix: "matrix"
                case .swimlane: "swimlane"
                case .flowchart: "flowchart"
                case .dfd: "dataFlow"
                case .architecture: "architecture"
                case .threatModel: "threatModel"
                case .sequence: "sequence"
                case .whiteboard: "whiteboard"
                case .treeTable: "treeTable"
                case .timeline: "timeline"
                default: "mindmap"
                }
            #expect(TypeGlyph.drawing(for: t) == before, "\(t.rawValue)")
        }
        let titles = ["branch": "Colour by branch", "type": "Colour by node type", "risk": "Colour by risk"]
        #expect(ThemeBuilder.modeTitles == titles)
        #expect(StarterLibrary.typeBlanks.map(\.id) == StarterLibrary.blanks.map(\.id))
        let g = StarterGallery(purpose: .canvas, prefs: .isolated(), role: .security)
        #expect(g.starters(in: .blank).map(\.id) == StarterLibrary.blanks.map(\.id))
    }

    /// Convert's "more" tiles, Home's New cards and the theme's colour-mode rows are the kit
    /// inventory's (OPN-330), in order: the lists a new type joins with its package.
    static func interfaceMatches(_ kit: KitInventory) {
        #expect(CanvasController.moreTypes.map(\.rawValue) == kit.convertMore)
        #expect(HomeView.newTypes.map(\.0.rawValue) == kit.homeCards)
        let rows = ThemeBuilder.colorModeRows().map {
            KitInventory.Row(key: $0.key, label: $0.label, types: $0.types, modes: $0.modes.sorted())
        }
        #expect(rows == kit.colorModeRows)
        // Each row shows its first type's own mode; a type without one, the row's first mode
        // as its package writes them (the inventory keeps them sorted, as the picker lists them).
        let shown = ThemeBuilder.colorModeRows().map { "\($0.key)=\(ThemeBuilder.shownMode($0, in: [:]))" }
        let expected = kit.colorModeRows.map { r in
            let written = DiagramDescriptor[DiagramType(rawValue: r.key)].colorModeRow?.modes ?? []
            return
                "\(r.key)=\(kit.colorModes[r.key].flatMap { r.modes.contains($0) ? $0 : nil } ?? written.first ?? "")"
        }
        #expect(shown == expected, "the type's own mode, else the row's first")
    }

    /// A recent's detail line (HomeView.swift:83) for a two-canvas document of every type,
    /// against the old switch.
    @Test func recentDetailsAreAsBefore() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "kit-chrome-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for t in Self.types + [DiagramType(rawValue: "unknownType")] {
            var c = NexusCore.Canvas(id: "c1", title: "", type: t, rootText: "x")
            if t == .threatModel {
                c = TechSamples.threatModel()
                c.id = "c1"
            }
            let doc = DocumentModel(canvases: [c, NexusCore.Canvas(id: "c2", title: "", type: t, rootText: "y")])
            let url = folder.appending(path: "\(t.rawValue).nexus")
            try NexusPackage.write(doc, to: url)
            let home = HomeModel()
            home.load([url])
            let read = try #require(home.recents.first)
            let open = read.type == .threatModel ? Self.openThreats(url) : 0
            let topics = try Self.topics(url)
            let before: String =
                switch read.type {
                case .threatModel:
                    Loc.n("Threat Model · %lld open threat", "Threat Model · %lld open threats", open)
                case .dfd: Loc.n("Data Flow · %lld canvas", "Data Flow · %lld canvases", 2)
                default:
                    "\(HomeView.typeName(read.type)) · \(Loc.n("%lld topic", "%lld topics", topics))"
                }
            #expect(read.detail == before, "\(t.rawValue)")
        }
    }

    static func openThreats(_ url: URL) -> Int {
        guard let doc = try? NexusPackage.read(from: url) else { return -1 }
        return doc.canvases.values.reduce(0) { n, c in
            n + Stride.threats(c).filter { $0.status.lowercased() == "open" }.count
        }
    }

    static func topics(_ url: URL) throws -> Int { try NexusPackage.read(from: url).topicCount }

    /// The code a package names is the code there is: the chrome and the card drawings, in
    /// NexusCore's lists and the schema alike.
    @Test func namedInterfaceMatchesItsLists() throws {
        #expect(Set(DiagramChrome.providers.keys) == Set(DiagramKit.chromeIDs))
        #expect(TypeGlyph.drawings == DiagramKit.thumbnailIDs)
        let props = try KitLookupTests.schema()["properties"]?.objectValue ?? [:]
        func list(_ v: JSONValue?) -> [String] { v?["enum"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        #expect(list(props["chrome"]) == DiagramKit.chromeIDs)
        #expect(list(props["thumbnail"]) == DiagramKit.thumbnailIDs)
        #expect(list(props["colorModeRow"]?["properties"]?["modes"]?["items"]) == DiagramKit.colorModes)
        for d in DiagramDescriptor.all {
            if let c = d.chrome { #expect(DiagramKit.chromeIDs.contains(c), "\(d.type.rawValue)") }
            if let t = d.thumbnail { #expect(DiagramKit.thumbnailIDs.contains(t), "\(d.type.rawValue)") }
        }
    }

    /// The new keys: the loader refuses bad values and says why, the schema refuses what
    /// it can (it doesn't read `dependentRequired`, and a row's mode must be the type's).
    @Test func interfaceKeysAreChecked() throws {
        func refusal(_ change: (inout [String: JSONValue]) -> Void) throws -> (loader: String, schema: Bool) {
            try KitLookupTests.refusal(change)
        }
        let chrome = try refusal { $0["chrome"] = "levels" }
        #expect(chrome.loader.contains("no chrome is called “levels”") && !chrome.schema)
        let thumbnail = try refusal { $0["thumbnail"] = "erd" }
        #expect(thumbnail.loader.contains("no thumbnail is called “erd”") && !thumbnail.schema)
        let tile = try refusal { $0["convert"] = ["tile": "top", "order": 1] }
        #expect(tile.loader.contains("“top” isn’t featured or more") && !tile.schema)
        let noOrder = try refusal { $0["convert"] = ["tile": "more"] }
        #expect(noOrder.loader.contains("convert gives its tile and order together"))
        let noWordOrder = try refusal { $0["convert"] = ["words": ["erd"]] }
        #expect(noWordOrder.loader.contains("convert gives its words and wordOrder together"))
        let upper = try refusal { $0["convert"] = ["words": ["ERD"], "wordOrder": 1] }
        #expect(upper.loader.contains("convert word “ERD” must be lower case") && !upper.schema)
        let typo = try refusal { $0["convert"] = ["tiles": "more"] }
        #expect(typo.loader.contains("type.json.convert.tiles: isn’t a key this format has") && !typo.schema)
        let home = try refusal { $0["home"] = [:] }
        #expect(home.loader.contains("type.json.home.order: is missing") && !home.schema)
        let mode = try refusal { $0["colorModeRow"] = ["label": "ERD", "modes": ["rainbow"]] }
        #expect(mode.loader.contains("“rainbow” isn’t a colour mode") && !mode.schema)
        let empty = try refusal { $0["colorModeRow"] = ["label": "ERD", "modes": []] }
        #expect(empty.loader.contains("a colour mode row offers at least one mode") && !empty.schema)
        let notOffered = try refusal {
            $0["colorMode"] = "risk"
            $0["colorModeRow"] = ["label": "ERD", "modes": ["type"]]
        }
        #expect(notOffered.loader.contains("doesn’t offer the type’s colour mode “risk”"))
        let ok = try refusal {
            $0["colorMode"] = "type"
            $0["colorModeRow"] = ["label": "ERD", "modes": ["type", "branch"]]
            $0["convert"] = ["tile": "featured", "order": 8, "words": ["schema"], "wordOrder": 3]
            $0["home"] = ["order": 2]
        }
        #expect(ok.loader == "" && ok.schema, "\(ok.loader)")
    }

    // MARK: When the data flow package didn't load

    /// Without its package the data flow diagram is a type the build doesn't know (its
    /// descriptor reads as a mind map named "dfd", as before), so its own interface goes with
    /// it: no tile, card, words, chrome or theme row; it draws a hub. Every other type's is
    /// unchanged. Before stage B these lists named the DFD in code and kept offering it.
    @Test func withoutTheDataFlowPackageItsInterfaceGoes() {
        let broken = DiagramDescriptor.builtIn.filter { $0.type != .dfd }
        let featured: [DiagramType] = [.mindmap, .logic, .org, .timeline, .flowchart, .architecture, .sequence]
        #expect(CanvasController.convertTiles(.featured, of: broken) == featured)
        // Tiles keep their numbers and digit keys: architecture stays 7, sequence 8; 6 is free.
        let numbers = featured.map { DiagramDescriptor[$0].convert.order ?? 0 }
        #expect(numbers == [1, 2, 3, 4, 5, 7, 8])
        #expect(CanvasController.featuredType(number: 7, among: broken) == .architecture)
        #expect(CanvasController.featuredType(number: 6, among: broken) == nil)
        #expect(CanvasController.convertTiles(.more, of: broken) == CanvasController.moreTypes)
        #expect(HomeView.newCards(of: broken).map(\.0) == HomeView.newTypes.map(\.0).filter { $0 != .dfd })
        #expect(CanvasController.conversionTarget("convert into a dfd", among: broken) == nil)
        #expect(CanvasController.conversionTarget("convert into a data flowchart", among: broken) == .flowchart)
        let missing = DiagramType(rawValue: "dfdWithoutItsPackage")
        #expect(DiagramChrome.of(missing) == .none && TypeGlyph.drawing(for: missing) == "mindmap")
        // The shared row is keyed by architecture, and comes after the threat model's (left so:
        // it sets the same modes; only its place in the sheet moves).
        let keys = ThemeBuilder.colorModeRows(broken).map(\.key)
        #expect(keys == ["mindmap", "threatModel", "architecture"])
    }

    /// Digit keys choose the featured tile with that number, 1–8, as they chose the tile at
    /// that place before; other digits filter.
    @Test func digitKeysChooseTheTileWithTheirNumber() {
        let featured = CanvasController.featuredTypes
        for n in 0...9 {
            let before: DiagramType? = (1...featured.count).contains(n) ? featured[n - 1] : nil
            #expect(CanvasController.featuredType(number: n) == before, "\(n)")
        }
        // The featured list at b98bd8d, as written there. Changing it changes what the Convert
        // keys 1–8 do for users: a user-visible change, not a refactor.
        let keys: [DiagramType] = [.mindmap, .logic, .org, .timeline, .flowchart, .dfd, .architecture, .sequence]
        #expect((1...8).map { CanvasController.featuredType(number: $0) } == keys)
        // The tiles show the same numbers (DiagramOverlays' tile label).
        #expect(keys.map { DiagramDescriptor[$0].convert.order ?? 0 } == Array(1...8))
    }

    /// Every card drawing and every chrome id has code behind it: each named drawing draws
    /// its own lines (only "mindmap" and an unknown name draw the hub), each chrome turns
    /// something on, and no two are the same.
    @Test func namedInterfaceHasCodeBehindIt() throws {
        let size = CGSize(width: 64, height: 44)
        let hub = TypeGlyph.path("mindmap", in: size)
        #expect(TypeGlyph.path("noSuchDrawing", in: size) == hub)
        var seen: [Path] = [hub]
        for id in TypeGlyph.drawings where id != "mindmap" {
            let p = TypeGlyph.path(id, in: size)
            #expect(!p.isEmpty && !seen.contains(p), "“\(id)” draws its own lines")
            seen.append(p)
        }
        var chromes: [DiagramChrome] = []
        for id in DiagramKit.chromeIDs {
            let c = try #require(DiagramChrome.providers[id], "\(id)")
            #expect(c != .none && !chromes.contains(c), "“\(id)” turns its own interface on")
            chromes.append(c)
        }
    }

    /// Every string in a type's data that reaches `Loc.t` (names, summaries, kind names and
    /// captions, theme
    /// row labels, key hint labels, refusal reasons) is among the strings the catalog is
    /// written from and in the catalog, so rewriting the catalog keeps them. Convert's words
    /// are matched against what the user typed and never shown; Home's cards and Convert's
    /// tiles show the type's name.
    @Test func dataDrivenLabelsAreInTheCatalogsSources() throws {
        let sources = Set(LocalizationTests.sourceStrings().keys)
        let catalog = try LocalizationTests.catalogKeys()
        for d in DiagramDescriptor.builtIn {
            var shown = [d.name, d.summary] + DiagramCatalog.nodeTypes(for: d.type).map(\.name)
            if let row = d.colorModeRow { shown.append(row.label) }
            shown += (d.kit?.hints ?? []).map(\.label) + (d.kit?.nodeKinds ?? []).map(\.caption)
            shown += ((d.ruleSource ?? d.kit)?.connections ?? []).compactMap(\.why)
            for text in shown {
                #expect(sources.contains(text), "\(d.type.rawValue): “\(text)” isn’t among the catalog’s sources")
                #expect(catalog.contains(text), "\(d.type.rawValue): “\(text)” isn’t in the catalog")
            }
        }
    }

    /// Every label the key hint bar shows, for every type and an unknown one, in each mode, is
    /// looked up: it is a catalog key and comes out accented under pseudo-localisation, so no
    /// label is a literal shown as written (OPN-326).
    @Test func everyKeyHintLabelIsLookedUpInTheCatalog() throws {
        let catalog = try LocalizationTests.catalogKeys()
        for t in Self.types + [DiagramType(rawValue: "unknownType")] {
            let c = NexusCore.Canvas(id: "c1", title: "", type: t, rootText: "x")
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            for mode in [CanvasMode.select, .edit, .connect] {
                h.controller.mode = mode
                let bar = CanvasStatusBar(controller: h.controller)
                let english = bar.hints.map(\.label)
                Loc.pseudo = true
                let shown = bar.hints.map(\.label)
                Loc.pseudo = false
                #expect(!english.isEmpty, "\(t.rawValue) \(mode)")
                for (label, pseudo) in zip(english, shown) {
                    #expect(catalog.contains(label), "\(t.rawValue) \(mode): “\(label)” isn’t in the catalog")
                    #expect(
                        pseudo == Loc.pseudolocalize(label),
                        "\(t.rawValue) \(mode): “\(label)” isn’t looked up (shows “\(pseudo)”)")
                }
            }
        }
    }

    /// The flowchart's and the swimlane's key hints are their packages' (OPN-326), worded and
    /// keyed as the bar's own arm for them was.
    @Test func flowchartAndSwimlaneHintsComeFromTheirPackages() throws {
        for t in [DiagramType.flowchart, .swimlane] {
            let hints = try #require(DiagramDescriptor[t].kit?.hints, "\(t.rawValue)")
            #expect(
                hints.map(\.command) == ["topic.addChild", "topic.addSiblingAfter", "insert.slash", "element.connect"])
            #expect(hints.map(\.label) == ["next step", "parallel step", "shape", "connect"])
        }
    }

    /// The fixture's package with `change` made to its manifest.
    static func erd(_ change: (inout [String: JSONValue]) -> Void) throws -> DiagramTypePackage {
        let data = try Data(contentsOf: KitLookupTests.fixture.appending(path: "type.json"))
        var m = try JSONDecoder().decode(JSONValue.self, from: data).objectValue ?? [:]
        change(&m)
        return try DiagramKit.decode(manifest: JSONEncoder().encode(JSONValue.object(m)), files: [:], source: "erd")
    }

    /// The fixture with the interface places it takes in these tests: a "more" tile, a Home card
    /// and a turn at Convert's words, each far past the built-ins' so a new type never needs
    /// one of them, and its words. The fixture itself holds no place, so stage A's
    /// tests can copy it under another id.
    static func placedErd(_ change: (inout [String: JSONValue]) -> Void = { _ in }) throws -> DiagramTypePackage {
        try erd {
            $0["convert"] = [
                "tile": "more", "order": 90, "words": ["erd", "table schema", "entity relationship"], "wordOrder": 90,
            ]
            $0["home"] = ["order": 90]
            change(&$0)
        }
    }

    /// The problems `withTypes` refuses `packages` with.
    static func refused(_ packages: [DiagramTypePackage]) -> [String] {
        do {
            try DiagramKit.withTypes(packages) {}
            return []
        } catch let e as DiagramKitError {
            return e.problems
        } catch {
            return ["\(error)"]
        }
    }

    /// A package can't take a Convert tile, a Home card or a turn at the assistant's words
    /// that a built-in or another package holds, and has at most eight featured tiles.
    @Test func interfacePlacesCantBeTaken() throws {
        let tile = try Self.erd { $0["convert"] = ["tile": "featured", "order": 6] }
        #expect(Self.refused([tile]) == ["its Convert tile featured 6 is “dfd”’s"])
        let words = try Self.erd { $0["convert"] = ["words": ["erd"], "wordOrder": 1] }
        #expect(Self.refused([words]) == ["its convert wordOrder 1 is “dfd”’s"])
        let home = try Self.erd { $0["home"] = ["order": 1] }
        #expect(Self.refused([home]) == ["its Home card 1 is “mindmap”’s"])
        let p = try Self.placedErd()
        let twin = try Self.placedErd {
            $0["id"] = "testErdTwo"
            $0["order"] = 91
        }
        let clashes = [
            "its Convert tile more 90 is “testErd”’s", "its convert wordOrder 90 is “testErd”’s",
            "its Home card 90 is “testErd”’s",
        ]
        #expect(Self.refused([p, twin]) == clashes)
        let ninth = try KitLookupTests.refusal { $0["convert"] = ["tile": "featured", "order": 9] }
        #expect(ninth.loader.contains("a featured Convert tile’s order is 1 to 8, its digit key"))
        // Built-ins are placed the same way when they load.
        #expect(DiagramKit.place(DiagramKit.builtIns).errors.isEmpty)
        // The threat model's, held by the legacy table until stage C batch 4, still is.
        let threat = try Self.erd { $0["convert"] = ["tile": "more", "order": 7] }
        #expect(Self.refused([threat]) == ["its Convert tile more 7 is “threatModel”’s"])
        // A built-in package's place (brace's, OPN-136 stage C) is refused the same way.
        let brace = try Self.erd { $0["convert"] = ["tile": "more", "order": 1] }
        #expect(Self.refused([brace]) == ["its Convert tile more 1 is “brace”’s"])
        // The swimlane's, held by the legacy table until stage C batch 2, still is.
        let swimlane = try Self.erd { $0["convert"] = ["tile": "more", "order": 6] }
        #expect(Self.refused([swimlane]) == ["its Convert tile more 6 is “swimlane”’s"])
    }

    /// A theme with no mode for a row's type (a theme file without it, or a type the theme's
    /// defaults don't know) shows the type's own colour mode when the row offers it, else the
    /// row's first mode, the same on every launch. A row with no modes, or one the app doesn't
    /// know, never loads (`interfaceKeysAreChecked`).
    @Test func colorModeRowsFallBackToTheTypesOwnMode() throws {
        Self.interfaceMatches(.checkedIn)
        let row = try #require(ThemeBuilder.colorModeRows().first { $0.key == "dfd" })
        #expect(ThemeBuilder.shownMode(row, in: ["dfd": "branch"]) == "branch", "the theme's own wins")
        let plain = try Self.erd { $0["colorModeRow"] = ["label": "ERD", "modes": ["branch", "type"]] }
        let typed = try Self.erd {
            $0["id"] = "testErdTwo"
            $0["order"] = 91
            $0.removeValue(forKey: "convert")
            $0.removeValue(forKey: "home")
            $0["colorMode"] = "type"
            $0["colorModeRow"] = ["label": "ERD typed", "modes": ["branch", "type"]]
        }
        try DiagramKit.withTypes([plain, typed]) {
            let rows = ThemeBuilder.colorModeRows().filter { $0.key.hasPrefix("testErd") }
            #expect(rows.map { ThemeBuilder.shownMode($0, in: [:]) } == ["branch", "type"])
        }
    }

    /// Chrome that shows rules or threats needs a type that has them.
    @Test func chromeNeedsWhatItShows() throws {
        func refusal(_ change: (inout [String: JSONValue]) -> Void) throws -> (loader: String, schema: Bool) {
            try KitLookupTests.refusal(change)
        }
        let levels = try refusal { $0["chrome"] = "dataFlow" }
        #expect(levels.loader.contains("the dataFlow chrome shows the dfd rules’ levels and checks"))
        let stride = try refusal { $0["chrome"] = "threatModel" }
        #expect(stride.loader.contains("the threatModel chrome shows STRIDE threats"))
        let ok = try refusal {
            $0["chrome"] = "threatModel"
            $0["threats"] = true
        }
        #expect(ok.loader == "" && ok.schema, "\(ok.loader)")
    }

    // MARK: A type that is only its package

    /// The entity relationship package in `KitFixtures/testErd` names its card drawing and
    /// chrome (architecture's protocols); with its tile, Home card and words added to its
    /// manifest (`placedErd`) it is listed, inside `DiagramKit.withTypes`, wherever the
    /// interface lists types, and its chrome works on its canvas.
    /// The agent's tool schemas stay the built-ins (`KitScopeTests`).
    @Test func aTypeThatIsOnlyItsPackageJoinsTheInterface() throws {
        let p = try Self.placedErd()
        let erd = p.type
        let featured = CanvasController.featuredTypes
        let more = CanvasController.moreTypes
        let home = HomeView.newTypes.map(\.0)
        let blanks = StarterLibrary.blanks.map(\.type)
        let rows = ThemeBuilder.colorModeRows()
        try DiagramKit.withTypes([p]) {
            #expect(CanvasController.featuredTypes == featured)
            #expect(CanvasController.moreTypes == more + [erd], "its tile, after the class diagram’s")
            // The built-in entity relationship type (OPN-139) answers too.
            #expect(
                CanvasController.filtered("entity") == [DiagramType(rawValue: "erDiagram"), erd],
                "Convert's search finds it")
            #expect(HomeView.newTypes.map(\.0) == home + [erd])
            #expect(HomeView.newTypes.last?.1 == "Entity Relationship")
            #expect(CanvasController.conversionTarget("convert this into a table schema") == erd)
            // The built-in entity relationship type (OPN-139) holds these words at an earlier
            // word order, "an ERD" since OPN-353.
            #expect(
                CanvasController.conversionTarget("convert this into an ERD") == DiagramType(rawValue: "erDiagram"))
            #expect(
                CanvasController.conversionTarget("convert into an entity relationship diagram")
                    == DiagramType(rawValue: "erDiagram"))
            #expect(CanvasController.conversionTarget("convert into a flowchart") == .flowchart)
            #expect(StarterLibrary.typeBlanks.map(\.type) == blanks + [erd])
            let g = StarterGallery(purpose: .canvas, prefs: .isolated(), role: .engineer)
            #expect(g.starters(in: .blank).map(\.id).last == "blank.testErd")
            #expect(TypeGlyph.drawing(for: erd) == "architecture")
            #expect(ThemeBuilder.colorModeRows() == rows, "it has no colour mode row")
            #expect(DiagramChrome.of(erd) == DiagramChrome.providers["architecture"])

            // On its canvas: its kinds first in the slash menu, then the icons; a new table's
            // edge takes the table's protocol, and editing it suggests that first.
            let c = TechSamples.canvas("Shop", type: erd, root: "Schema") { e, root in
                _ = try TechSamples.add(&e, root, "Customers")
            }
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            let slugs = h.controller.slashItems().map(\.slug)
            #expect(Array(slugs.prefix(2)) == ["table", "lookup"] && slugs.contains("db"))
            let customers = try #require(h.canvas.nodes.first { $0.value.text == "Customers" }?.key)
            #expect(h.controller.defaultProtocolLabel(for: customers, text: "Customers") == nil, "under the title")
            h.controller.select(customers)
            h.press("tab")
            h.type("orders")
            h.press("return")
            let orders = try #require(h.canvas.nodes.first { $0.value.text == "orders" }?.key)
            #expect(h.canvas.nodes[orders]?.edgeLabel == "FK")
            h.controller.beginEditingElement(.relationship(FlowGraph.treeFlowID(orders)))
            #expect(h.controller.protocolSuggestions.first == "FK")
            h.press("esc")
        }
        #expect(CanvasController.moreTypes == more && HomeView.newTypes.map(\.0) == home)
    }
}
