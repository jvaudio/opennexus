// swift-tools-version: 6.4
import PackageDescription

let strict: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny")
]

let package = Package(
    name: "OpenNexus",
    defaultLocalization: "en",
    platforms: [.macOS(.v27), .iOS(.v27)],
    products: [
        .library(
            name: "OpenNexusKit",
            targets: [
                "NexusCore", "NexusLayout", "NexusFormat", "NexusTheme", "NexusKeys", "NexusAI", "NexusInterchange",
                "NexusSync", "NexusReplica", "NexusScene", "NexusCanvas",
            ]
        ),
        // For the light extensions (Share, Spotlight, Widgets): the model and file format only.
        .library(name: "NexusShared", targets: ["NexusCore", "NexusFormat"]),
        .library(name: "NexusWidgetsKit", targets: ["NexusWidgetsUI"]),
        // The CLI's code, for the app's embedded `nexus` tool target.
        .library(name: "NexusAgentKit", targets: ["NexusAgent"]),
        // For OpenNexusNet.xpc only (M44): the one process that may use the network. On iOS,
        // the app itself (M47b).
        .library(name: "NexusNetKit", targets: ["NexusNet"]),
        // The iPad's canvas (M47b).
        .library(name: "NexusTouchKit", targets: ["NexusTouch"]),
        .executable(name: "nexus", targets: ["nexus"]),
    ],
    targets: [
        // Graph model, reversible edits, undo. No AppKit. Types/ holds the diagram types that
        // run on the kit, one folder per package (OPN-134): copied as folders.
        .target(name: "NexusCore", resources: [.copy("Types")], swiftSettings: strict),
        // One pure layout engine per structure.
        .target(name: "NexusLayout", dependencies: ["NexusCore"], swiftSettings: strict),
        // .nexus package read/write, canonical JSON, schema validation.
        .target(
            name: "NexusFormat",
            dependencies: ["NexusCore"],
            resources: [
                .copy("Resources/nexus.schema.json"), .copy("Resources/viewer.schema.json"),
                .copy("Resources/starter.schema.json"),
            ],
            swiftSettings: strict
        ),
        // HTTP with an allow-list and a request log, AWS SigV4, and the share destinations
        // (M44). Linked only into OpenNexusNet.xpc: the app and its extensions never link it.
        .target(name: "NexusNet", dependencies: ["NexusCore", "NexusFormat"], swiftSettings: strict),
        // Bring-your-own sync (M45): a library folder and an S3-compatible bucket, encrypted by
        // default, merged topic by topic. Platform-neutral: the bucket is reached through a
        // transport (the network service in the app, memory in tests).
        .target(name: "NexusSync", dependencies: ["NexusCore", "NexusFormat"], swiftSettings: strict),
        // Real-time co-editing (M46): the CRDT over `Patch` (registers, Kleppmann tree moves,
        // ordered places), the invite link and the room client. Platform-neutral: the relay is
        // reached through a transport (the network service in the app, memory in tests).
        .target(name: "NexusReplica", dependencies: ["NexusCore", "NexusFormat"], swiftSettings: strict),
        // Tokens, themes, node styles, contrast checks.
        .target(name: "NexusTheme", dependencies: ["NexusCore"], swiftSettings: strict),
        // Command registry, key chords, profiles, conflict detection.
        .target(name: "NexusKeys", swiftSettings: strict),
        // Import and export of other formats (.xmind, OPML, Markdown, Mermaid, PlantUML,
        // draw.io, FreeMind, MindManager, Word, CSV, JSON/YAML). Pure and headless.
        // Uses the themes to write and read Xmind styles (M18).
        .target(
            name: "NexusInterchange", dependencies: ["NexusCore", "NexusFormat", "NexusTheme"], swiftSettings: strict),
        // Thin wrappers around Apple's on-device frameworks (Foundation Models, Translation,
        // NaturalLanguage, Vision, Image Playground, SpeechAnalyzer). No network.
        .target(name: "NexusAI", dependencies: ["NexusCore"], swiftSettings: strict),
        // Scenes, text, layers and exports without AppKit or UIKit (M47a): what the Mac and
        // the iPad draw with. Text is measured and drawn by the platform's engine when one
        // is installed, CoreText otherwise.
        .target(
            name: "NexusScene",
            dependencies: ["NexusCore", "NexusLayout", "NexusTheme", "NexusFormat", "NexusInterchange"],
            // The String Catalog for every target's `Loc` strings, and MathJax (M48).
            resources: [.process("Resources"), .copy("MathJax")],
            swiftSettings: strict
        ),
        // Editing logic (the controller, documents, preferences), shared with iOS, plus the
        // Mac's AppKit canvas and panels, which compile on macOS only.
        .target(
            name: "NexusCanvas",
            dependencies: [
                "NexusCore", "NexusLayout", "NexusTheme", "NexusKeys", "NexusAI", "NexusFormat", "NexusInterchange",
                "NexusSync", "NexusReplica", "NexusScene",
            ],
            // Viewer/ holds the built interactive viewer (web/viewer-core, M43). The built-in
            // starters (M39) and guides (M41) are in their diagram types' packages, in
            // NexusCore's Types/ (OPN-136).
            resources: [.copy("Viewer")],
            swiftSettings: strict
        ),
        // The iPad's canvas (M47b): UIKit's text engine, the touch canvas, its keyboard,
        // editor and accessibility. iOS only: on the Mac its files compile to nothing.
        .target(
            name: "NexusTouch",
            dependencies: [
                "NexusCore", "NexusLayout", "NexusTheme", "NexusKeys", "NexusFormat", "NexusInterchange", "NexusScene",
                "NexusCanvas",
            ],
            swiftSettings: strict
        ),
        // The `nexus` CLI and MCP server (M9): commands, map tools, permissions. Uses the
        // canvas offscreen for exports so they match the app exactly.
        .target(
            name: "NexusAgent",
            dependencies: ["NexusCore", "NexusFormat", "NexusInterchange", "NexusScene", "NexusCanvas"],
            swiftSettings: strict
        ),
        // The widgets' SwiftUI content (the extension adds WidgetKit's container).
        .target(name: "NexusWidgetsUI", dependencies: ["NexusFormat"], swiftSettings: strict),
        .executableTarget(
            name: "nexus",
            dependencies: ["NexusAgent"],
            swiftSettings: strict
        ),

        // Whether Vision's accurate recogniser works on this Mac, for the tests that need it
        // (D752). No product has it.
        .target(name: "VisionProbe", path: "Tests/VisionProbe", swiftSettings: strict),
        // The timing tests' figures and budgets, as scripts/test-timing.py reads them (D754).
        .target(name: "TimingBudget", path: "Tests/TimingBudget", swiftSettings: strict),
        .testTarget(name: "NexusCoreTests", dependencies: ["NexusCore"]),
        // GraphFrames.txt is where the technical starters are placed, read by path.
        .testTarget(
            name: "NexusLayoutTests", dependencies: ["NexusLayout", "NexusCore", "TimingBudget"],
            exclude: ["GraphFrames.txt", "RouteGoldens"]),
        .testTarget(
            name: "NexusFormatTests",
            dependencies: ["NexusFormat"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "NexusThemeTests", dependencies: ["NexusTheme", "NexusCore"]),
        .testTarget(name: "NexusKeysTests", dependencies: ["NexusKeys"]),
        // Titles.json is the text corpus the engines are compared over. NexusCanvas brings the
        // Mac's TextKit engine to compare against.
        .testTarget(
            name: "NexusSceneTests",
            dependencies: ["NexusScene", "NexusCore", "NexusTheme", "NexusCanvas", "TimingBudget"],
            exclude: ["Titles.json", "MacMeasures.json", "Math"]),
        // The share tests run the network service in process, against stubs and Docker (M44).
        .testTarget(
            name: "NexusCanvasTests",
            dependencies: [
                "NexusCanvas", "NexusScene", "NexusFormat", "NexusWidgetsUI", "NexusNet", "NexusSync", "NexusReplica",
                "NexusAI", "TimingBudget", "VisionProbe",
            ]),
        .testTarget(
            name: "NexusNetTests", dependencies: ["NexusNet", "NexusFormat", "NexusCore"],
            resources: [.copy("Fixtures")]),
        // The live run (MinIO in Docker) goes through the real network service (M45).
        .testTarget(name: "NexusSyncTests", dependencies: ["NexusSync", "NexusFormat", "NexusCore", "NexusNet"]),
        .testTarget(name: "NexusReplicaTests", dependencies: ["NexusReplica", "NexusFormat", "NexusCore"]),
        .testTarget(name: "NexusAITests", dependencies: ["NexusAI", "NexusCore", "TimingBudget"]),
        .testTarget(
            name: "NexusAgentTests",
            dependencies: ["NexusAgent", "NexusCanvas", "NexusScene", "NexusFormat", "NexusCore"]),
        .testTarget(
            name: "NexusInterchangeTests",
            dependencies: [
                "NexusInterchange", "NexusFormat", "NexusCore", "NexusLayout", "NexusTheme", "TimingBudget",
                "VisionProbe",
            ],
            exclude: ["Fixtures", "Goldens"]
        ),
    ]
)
