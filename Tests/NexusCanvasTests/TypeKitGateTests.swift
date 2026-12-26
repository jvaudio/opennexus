import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange
@testable import NexusScene

/// The type kit's exit gate (D776): adding a diagram type touches no shared `switch`. And the
/// places a type or a Mermaid flavour reaches the interface without a hand edit (OPN-353).
@MainActor
@Suite struct TypeKitGateTests {
    /// Every diagram type's id, every Mermaid flavour and every card drawing's name.
    static var names: Set<String> {
        Set(DiagramKit.builtInIDs.map(\.rawValue) + DiagramDescriptor.builtIn.map(\.type.rawValue))
            .union(MermaidFormat.Flavour.allCases.map(\.rawValue)).union(DiagramKit.thumbnailIDs)
    }

    /// A switch whose cases share a word with a type but aren't about types.
    struct Unrelated: Hashable {
        var file: String
        var subject: String
        var names: Set<String>
        var why: String
    }

    static let unrelated: [Unrelated] = [
        Unrelated(
            file: "NexusLayout/BranchLines.swift", subject: "family",
            names: ["brace", "fishbone", "logic", "matrix", "mindmap", "org", "timeline", "tree", "treeTable"],
            why: "layout families: the first half of a package's layout.structure"),
        Unrelated(
            file: "NexusLayout/Structures.swift", subject: "structure.family",
            names: ["fishbone", "matrix", "timeline", "treeTable"], why: "layout families"),
        Unrelated(
            file: "NexusLayout/TreeLayout.swift", subject: "family", names: ["fishbone", "mindmap", "timeline"],
            why: "layout families"),
        Unrelated(
            file: "NexusLayout/TreeLayout.swift", subject: "s.family",
            names: ["matrix", "timeline", "tree", "treeTable"], why: "layout families"),
        Unrelated(
            file: "NexusInterchange/XmindExport.swift", subject: "s", names: ["matrix", "treeTable"],
            why: "layout structures, as Xmind names them"),
        Unrelated(
            file: "NexusCanvas/Starters.swift", subject: "self", names: ["architecture"],
            why: "a starter category and collection"),
        Unrelated(
            file: "NexusCore/Descriptors.swift", subject: "self", names: ["architecture"], why: "a starter category"),
        Unrelated(
            file: "NexusCanvas/PresentStrip.swift", subject: "id", names: ["timeline"], why: "a button of the strip"),
        Unrelated(
            file: "NexusInterchange/MermaidState.swift", subject: "e", names: ["state"],
            why: "what a transition ends on: a state or a composite one"),
        Unrelated(
            file: "NexusInterchange/Xmind.swift", subject: "step", names: ["brace"],
            why: "a step of the reader's walk: a summary's or a callout's own topic"),
        Unrelated(
            file: "NexusScene/Layers/DecorRenderer.swift", subject: "d", names: ["brace"], why: "a shape drawn"),
        Unrelated(
            file: "NexusScene/Math/MathSVGReader.swift", subject: "name", names: ["matrix"], why: "an SVG transform"),
    ]

    /// No `switch` in `Sources/` has a case for a diagram type, a Mermaid flavour or a card
    /// drawing. One that only shares a word is listed in `unrelated` with what it is about, and
    /// an entry there that no longer matches fails too, so the list can't hide a new case.
    @Test func noSwitchNamesAType() throws {
        let root = KitLookupTests.repo.appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 100, "the sources are read")
        var found: [Unrelated: Set<String>] = [:]
        var naming: [String] = []
        for url in files {
            let code = try String(contentsOf: url, encoding: .utf8)
            guard code.contains("switch") else { continue }
            let file = String(url.path.dropFirst(root.path.count + 1))
            for hit in SwitchScan.hits(in: code, naming: Self.names) {
                if let u = Self.unrelated.first(where: {
                    $0.file == file && $0.subject == hit.subject && $0.names.contains(hit.name)
                }) {
                    found[u, default: []].insert(hit.name)
                } else {
                    naming.append("\(file): switch \(hit.subject) has a case for “\(hit.name)”")
                }
            }
        }
        #expect(
            naming.isEmpty,
            "a type registers what it needs (docs/adding-a-diagram-type.md): \(Set(naming).sorted())")
        for u in Self.unrelated {
            #expect(found[u] == u.names, "\(u.file), switch \(u.subject): not as listed (\(u.why))")
        }
    }

    /// The scan finds each way a case can name one, and nothing else.
    @Test func theScanReadsSwitchesOnly() {
        func hits(_ code: String) -> [String] {
            SwitchScan.hits(in: code, naming: ["dfd", "class", "tree"]).map { "\($0.subject) \($0.name)" }
        }
        #expect(hits("switch t { case .dfd: 1; default: 2 }") == ["t dfd"])
        #expect(hits("switch c.type {\ncase .mindmap,\n  .dfd: a()\n}") == ["c.type dfd"])
        #expect(hits("switch t { case DiagramType.dfd: 1; case .`class`?: 2 }") == ["t dfd", "t class"])
        #expect(hits(#"switch t.id { case "tree", "x": 1 }"#) == ["t.id tree"])
        #expect(hits("switch (a, b) { case (.dfd, _): 1 }") == ["(a,b) dfd"])
        #expect(hits(#"switch f(x) { case .a: if y { g() }; case "dfd": 2 }"#) == ["f(x) dfd"])
        #expect(hits("switch a { case .x: switch b { case .dfd: 1 }; case .tree: 2 }") == ["b dfd", "a tree"])
        #expect(hits(#"switch a { case .x: s.match(/"{/); case .dfd: 1 }"#) == ["a dfd"])
        let others = [
            "switch a { case .x: .dfd }", "enum E { case dfd, tree }", "if case .dfd = t {}",
            "switch a { case .x: if case .dfd = t { b() } }", "switch a { case .x where t == .dfd: 1 }",
            "// switch t { case .dfd: 1 }", #"let s = "switch t { case .dfd: 1 }""#, "[.dfd: 1, .tree: 2]",
            "switch a { case .dfds: 1 }", #"switch a { case .x: f("\(g("}"))"); case .y: .dfd }"#,
        ]
        for code in others { #expect(hits(code).isEmpty, "\(code)") }
    }

    // MARK: Flavours

    /// The exporter's flavours, the names a package may use and the schema's are one list.
    @Test func theFlavourListsAgree() throws {
        let flavours = MermaidFormat.Flavour.allCases.map(\.rawValue)
        #expect(Set(flavours) == Set(DiagramKit.mermaidFlavours) && flavours.count == DiagramKit.mermaidFlavours.count)
        let schema = try KitLookupTests.schema()["properties"]?["export"]?["properties"]?["mermaid"]?["enum"]
        #expect(schema?.arrayValue?.compactMap(\.stringValue) == DiagramKit.mermaidFlavours)
        for f in MermaidFormat.Flavour.allCases { #expect(MermaidFormat.Flavour(rawValue: f.rawValue) == f) }
        #expect(MermaidFormat.Flavour(rawValue: "gantt") == nil)
    }

    /// Settings › Export offers every flavour, after "Auto from type" (`er` was missing).
    @Test func everyFlavourIsInSettings() throws {
        let row = try #require(SettingsSchema.allRows.first { $0.2.key == "export.flavour" }?.2)
        guard case .menu(let options) = row.kind else {
            Issue.record("the flavour is a menu")
            return
        }
        #expect(options.map(\.value) == ["auto"] + MermaidFormat.Flavour.allCases.map(\.rawValue))
    }

    // MARK: Words and suggestions

    /// "Convert into an ERD" finds the entity relationship diagram; a word with those letters
    /// in it ("overdue") doesn't.
    @Test func anERDIsAWordToConvertBy() {
        let er = DiagramType(rawValue: "erDiagram")
        for request in ["convert into an ERD", "Turn this into an erd please", "convert to ERD"] {
            #expect(CanvasController.conversionTarget(request) == er, "“\(request)”")
        }
        #expect(CanvasController.conversionTarget("convert the overdue tasks into a poem") == nil)
        #expect(CanvasController.conversionTarget("convert the overdue tasks into a timeline") == .timeline)
    }

    /// A second type with the threat model's chrome and STRIDE letters of its own gets its
    /// suggestions from them, one at a time and across the canvas, as its STRIDE tab lists them.
    @Test func strideSuggestionsAreTheTypesOwn() throws {
        let p = try Self.assetThreats()
        try DiagramKit.withTypes([p]) {
            var c = TechSamples.threatModel()
            c.type = p.type
            let asset = try #require(c.nodes.first { $0.value.nodeType == .asset }?.key)
            let process = try #require(c.nodes.first { $0.value.nodeType == .process }?.key)
            #expect(Stride.applicable(to: .asset, in: p.type) == [.spoofing, .elevation])
            #expect(Stride.suggestions(for: asset, in: c).map(\.0) == [.spoofing, .elevation])
            #expect(Stride.suggestions(for: process, in: c).isEmpty, "its processes have no letters")
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            let before = Stride.threats(h.canvas).count
            h.controller.suggestStrideEverywhere()
            #expect(Stride.threats(h.canvas).count == before + 2)
            #expect(Stride.threats(h.canvas).filter { $0.element == asset }.count == 2)
        }
    }

    /// The threat model's package as another type, whose assets have STRIDE letters and whose
    /// other kinds have none.
    static func assetThreats() throws -> DiagramTypePackage {
        let data = try Data(contentsOf: ArchitectureSequencePackageTests.types.appending(path: "threatModel/type.json"))
        var m = try JSONDecoder().decode(JSONValue.self, from: data).objectValue ?? [:]
        for key in ["guide", "starters", "convert", "home", "colorModeRow"] { m[key] = nil }
        m["id"] = "testThreats"
        m["order"] = 90
        m["nodeKinds"] = .array(
            (m["nodeKinds"]?.arrayValue ?? []).map { kind in
                var k = kind.objectValue ?? [:]
                k["stride"] = nil
                if k["id"]?.stringValue == "asset" { k["stride"] = ["S", "E"] }
                return .object(k)
            })
        return try DiagramKit.decode(manifest: JSONEncoder().encode(JSONValue.object(m)), files: [:], source: "test")
    }

    // MARK: Strings

    /// A relationship's end caps are named by catalog strings, on their tooltips and to
    /// VoiceOver.
    @Test func endCapsAreNamedInTheCatalog() throws {
        let catalog = try LocalizationTests.catalogKeys()
        let caps = (RelationshipSection.caps + RelationshipSection.cardinalityCaps).map(\.0)
        for cap in caps {
            let name = RelationshipSection.capName(cap)
            #expect(catalog.contains(name), "“\(name)” isn’t in the catalog")
        }
        #expect(Set(caps.map { RelationshipSection.capName($0) }).count == caps.count)
        Loc.pseudo = true
        defer { Loc.pseudo = false }
        #expect(caps.allSatisfy { RelationshipSection.capName($0).hasPrefix("⟦") }, "looked up, not written")
    }
}
