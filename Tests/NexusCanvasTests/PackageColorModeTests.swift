import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat

/// OPN-321: a type's colour mode comes from its package, for a type added as a package as for
/// a built-in, and a theme that names a mode for the type (one saved in a document) keeps it.
@MainActor
@Suite struct PackageColorModeTests {
    static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "KitFixtures/testRiskMap")

    /// The 16 built-in types' colour modes before OPN-321, written out: nil is no mode.
    static let builtInModes: [String: String?] = [
        "mindmap": "branch", "logic": nil, "brace": nil, "org": nil, "tree": nil, "timeline": nil,
        "fishbone": nil, "matrix": nil, "treeTable": nil, "flowchart": nil, "swimlane": nil, "sequence": nil,
        "dfd": "type", "architecture": "type", "threatModel": "risk", "whiteboard": nil,
    ]
    /// What every built-in theme stored as its `colorModes` before OPN-321, and the class and
    /// entity relationship diagrams' (OPN-138, OPN-139), which their packages name: a type
    /// added since joins this list.
    static let storedModes = [
        "mindmap": "branch", "dfd": "type", "architecture": "type", "threatModel": "risk", "classDiagram": "type",
        "erDiagram": "type",
    ]

    /// The fixture loads, fits and is canonical: a type that is only its package.
    @Test func theFixtureIsOnlyItsPackage() throws {
        let p = try DiagramKit.load(folder: Self.fixture)
        #expect(DiagramKit.problems(p).isEmpty, "\(DiagramKit.problems(p))")
        let data = try Data(contentsOf: Self.fixture.appending(path: "type.json"))
        let json = try CanonicalJSON.parse(data)
        let v = SchemaValidator(schema: try KitLookupTests.schema())
        #expect(v.validate(json).isEmpty, "\(v.validate(json))")
        #expect(CanonicalJSON.data(json) == data, "canonical")
        #expect(p.colorMode == "risk" && p.colorModeRow == nil)
        #expect(!DiagramDescriptor.builtIn.contains { $0.type == p.type })
    }

    /// Added as a package, the type takes the mode its package names in every theme, with no
    /// code naming it; outside the scope it has none again.
    @Test func anAddedTypeGetsItsPackagesColorMode() throws {
        let p = try DiagramKit.load(folder: Self.fixture)
        let risk = p.type
        #expect(Theme.classic.colorMode(for: risk) == nil, "not a type outside the scope")
        try DiagramKit.withTypes([p]) {
            #expect(DiagramDescriptor.colorModes[risk.rawValue] == "risk")
            for theme in Theme.builtIn {
                #expect(theme.colorMode(for: risk) == "risk", "\(theme.id)")
            }
            // A theme saved before the type was added has no mode for it: it takes the package's.
            let saved = try ThemeCodec.decode(ThemeCodec.encode(Theme.paper))
            #expect(saved.colorModes[risk.rawValue] == nil && saved.colorMode(for: risk) == "risk")
        }
        #expect(Theme.classic.colorMode(for: risk) == nil, "and none after")
        #expect(DiagramDescriptor.colorModes[risk.rawValue] == nil)
    }

    /// A theme saved in a document with a mode for a type keeps it over the type's package, for
    /// an added type and a built-in.
    @Test func aThemesSavedModeWins() throws {
        let p = try DiagramKit.load(folder: Self.fixture)
        let risk = p.type
        var mine = Theme.classic
        mine.id = "mine"
        mine.name = "Mine"
        mine.colorModes[risk.rawValue] = "branch"
        mine.colorModes["threatModel"] = "type"
        let library = StyleLibrary(json: .object(["themes": .array([try JSONValue(encoding: mine)])]))
        let saved = Theme.named("mine", custom: library.themes)
        #expect(saved.id == "mine")
        try DiagramKit.withTypes([p]) {
            #expect(saved.colorMode(for: risk) == "branch")
            #expect(saved.colorMode(for: .threatModel) == "type")
            #expect(saved.colorMode(for: .dfd) == "type", "the rest are the package's")
            #expect(Theme.classic.colorMode(for: .threatModel) == "risk")
        }
        #expect(saved.colorMode(for: risk) == "branch", "outside the scope too")
    }

    /// Every built-in type keeps the mode it had, in every built-in theme, and the themes store
    /// what they stored (so a theme file saved now reads as one saved before).
    @Test func builtInColorModesAreUnchanged() {
        let types = Set(DiagramDescriptor.builtIn.map(\.type.rawValue))
        #expect(Set(Self.builtInModes.keys).isSubset(of: types), "every pinned type is built in")
        for theme in Theme.builtIn {
            #expect(theme.colorModes == Self.storedModes, "\(theme.id)")
            for (id, mode) in Self.builtInModes {
                #expect(theme.colorMode(for: DiagramType(rawValue: id)) == mode, "\(theme.id) \(id)")
            }
        }
        #expect(DiagramDescriptor.colorModes == Self.storedModes)
        for (id, mode) in Self.builtInModes {
            #expect(DiagramDescriptor[DiagramType(rawValue: id)].colorMode == mode, "\(id)")
        }
    }
}

extension JSONValue {
    fileprivate init<T: Encodable>(encoding value: T) throws {
        self = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }
}
