import AppKit
import Foundation
import NexusInterchange
import NexusKeys
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusScene

/// The kit's packages as files (OPN-134): each matches the published schema and is
/// canonical, its guide and starters match theirs, its hints name real commands and its
/// words are in the string catalog. And the data flow diagram, run from its package
/// (OPN-135), draws, guides and starts as it did.
@MainActor
@Suite(.serialized) struct DiagramKitPackageTests {
    static let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let types = repo.appending(path: "Sources/NexusCore/Types")

    static func validator(_ name: String) throws -> SchemaValidator {
        SchemaValidator(schema: try CanonicalJSON.parse(Data(contentsOf: repo.appending(path: "schema/\(name)"))))
    }

    /// Every built-in package's files match their schemas and are canonical.
    @Test func packagesMatchThePublishedSchemas() throws {
        let schemaData = try Data(contentsOf: Self.repo.appending(path: "schema/diagram-type.schema.json"))
        #expect(CanonicalJSON.data(try CanonicalJSON.parse(schemaData)) == schemaData, "the schema is canonical")
        let manifestSchema = SchemaValidator(schema: try CanonicalJSON.parse(schemaData))
        let guideSchema = try Self.validator("guide.schema.json")
        let starterSchema = try Self.validator("starter.schema.json")
        let folders = try FileManager.default.contentsOfDirectory(at: Self.types, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        #expect(folders.map(\.lastPathComponent).sorted() == DiagramKit.builtIns.map(\.id).sorted())
        for folder in folders {
            let p = try #require(DiagramKit.package(folder.lastPathComponent), "\(folder.lastPathComponent)")
            func check(_ path: String, _ v: SchemaValidator) throws {
                let data = try Data(contentsOf: folder.appending(path: path))
                let json = try CanonicalJSON.parse(data)
                #expect(v.validate(json).isEmpty, "\(p.id)/\(path): \(v.validate(json))")
                #expect(CanonicalJSON.data(json) == data, "\(p.id)/\(path) is canonical")
            }
            try check("type.json", manifestSchema)
            if p.guide != nil { try check("guide.json", guideSchema) }
            for s in p.starters {
                try check(s.path, starterSchema)
                #expect(s.path == "starters/\(s.id).json", "a starter's file is named after its id")
            }
        }
    }

    /// The schema refuses what the loader refuses.
    @Test func schemaRefusesBadPackages() throws {
        let v = try Self.validator("diagram-type.schema.json")
        let good = try CanonicalJSON.parse(Data(contentsOf: Self.types.appending(path: "dfd/type.json")))
        func valid(_ change: (inout [String: JSONValue]) -> Void) -> Bool {
            var m = good.objectValue ?? [:]
            change(&m)
            return v.validate(.object(m)).isEmpty
        }
        #expect(valid { _ in })
        #expect(!valid { $0["colour"] = "violet" }, "unknown keys are typos")
        #expect(!valid { $0["format"] = 2 }, "a newer format")
        #expect(!valid { $0.removeValue(forKey: "name") }, "a name is required")
        #expect(!valid { $0["category"] = "learning" }, "learning is a shelf, not a category")
        #expect(!valid { $0["layout"] = ["structure": "graph"] }, "structures are family.variant")
        #expect(!valid { $0["rules"] = ["provider": "uml", "checks": [["id": "x", "severity": "error"]]] })
        #expect(
            !valid {
                var kinds = $0["nodeKinds"]?.arrayValue ?? []
                var k = kinds[0].objectValue ?? [:]
                k["look"] = "blob"
                kinds[0] = .object(k)
                $0["nodeKinds"] = .array(kinds)
            }, "looks are listed")
        #expect(
            !valid {
                var kinds = $0["nodeKinds"]?.arrayValue ?? []
                var k = kinds[0].objectValue ?? [:]
                k["style"] = .object([:])
                kinds[0] = .object(k)
                $0["nodeKinds"] = .array(kinds)
            }, "a kind's style isn't empty")
    }

    /// Hints name real commands, and every word a package shows is in the string catalog.
    @Test func hintsNameCommandsAndWordsAreLocalisable() throws {
        let registry = CommandRegistry.standard
        let catalog = try LocalizationTests.catalogKeys()
        for p in DiagramKit.builtIns {
            for h in p.hints {
                #expect(registry[CommandID(rawValue: h.command)] != nil, "\(p.id): \(h.command)")
                #expect(catalog.contains(h.label), "\(p.id): “\(h.label)”")
            }
            for c in p.connections {
                if let why = c.why { #expect(catalog.contains(why), "\(p.id): “\(why)”") }
            }
            for text in [p.name, p.summary] + p.nodeKinds.map(\.name) {
                #expect(catalog.contains(text), "\(p.id): “\(text)”")
            }
        }
    }

    /// The guide and starters the library shows are the package's.
    @Test func guideAndStartersComeFromThePackage() throws {
        let p = try #require(DiagramKit.package("dfd"))
        #expect(GuideLibrary.guide(for: .dfd) == p.guide)
        #expect(GuideLibrary.all.filter { $0.type == .dfd }.count == 1)
        for s in p.starters {
            let starter = try #require(StarterLibrary.starter(s.id), "\(s.id)")
            #expect(starter.type == .dfd)
        }
        #expect(StarterLibrary.templates.filter { $0.type == .dfd }.map(\.id).sorted() == p.starters.map(\.id).sorted())
        #expect(StarterLibrary.starter("blank.dfd")?.name == "Data Flow")
    }

    /// The style layer each data flow kind adds, before the kit (the look switch).
    static func before(_ info: NodeTypeInfo) -> TopicStyle {
        var t = TopicStyle()
        t.shape = info.shape
        t.fill = "solid"
        t.borderWidth = 1.5
        t.border = "solid"
        t.shadow = "none"
        t.fontWeight = "medium"
        switch info.look {
        case .entity:
            t.shape = "rectangle"
            t.fillColor = "entity"
            t.borderColor = "entityLine"
            t.borderWidth = 2
            t.shadow = "hard"
            t.shadowColor = "entityLine"
            t.fontWeight = "semibold"
        case .process:
            t.shape = "pill"
            t.fillColor = "process"
            t.borderColor = "processLine"
            t.borderWidth = 2
        case .store:
            t.shape = "rectangle"
            t.fillColor = "store"
            t.borderColor = "storeLine"
            t.border = "none"
            t.align = "left"
        default:
            break
        }
        return t
    }

    /// Shapes: the kinds draw as they did, on a data flow diagram and a threat model.
    @Test func dataFlowKindsDrawAsBefore() {
        for diagram in [DiagramType.dfd, .threatModel] {
            for info in DiagramCatalog.nodeTypes(for: diagram) where [.entity, .process, .store].contains(info.look) {
                #expect(
                    SceneBuilder.typeLayer(info, diagram: diagram) == Self.before(info),
                    "\(diagram.rawValue): \(info.id.rawValue)")
            }
        }
    }

    /// Flows, layout direction, rule flags and the Mermaid flavour on artboard 20's DFD.
    @Test func dataFlowCanvasDrawsAndChecksAsBefore() {
        let h = CanvasHarness(model: DocumentModel(canvases: [TechSamples.dfd()]))
        let scene = h.controller.scene
        // Flagged flows are redrawn dashed and red; the rest as the default branch drew them.
        let flows = scene.relationships.filter { $0.isVirtual && !$0.flagged }
        #expect(flows.count >= 6)
        for f in flows {
            let r = f.relationship
            #expect(r.line == "elbow" && r.dash == "solid" && r.width == 1.5, "\(r.id)")
            #expect(r.ends == ["none", "filled-arrow"] && r.labelStyle == "plain", "\(r.id)")
            #expect(f.color == h.controller.styleEnvironment.theme.arrow, "\(r.id)")
        }
        #expect(scene.violations.contains { $0.rule == .touchesProcess && $0.severity == .error })
        #expect(scene.relationships.contains { $0.flagged })
        #expect(MermaidFormat.flavour(for: h.canvas) == .flowchart)
        #expect(DiagramDescriptor[.dfd].kit?.layout.rankGap == 120)
    }
}
