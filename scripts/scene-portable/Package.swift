// swift-tools-version: 6.4
// NexusScene's scene builder without CoreText (OPN-152): the part of NexusScene the web's
// WebAssembly build will carry, where fonts and text measurement come from a `TextEngine`
// (`CanvasTextEngine` in a browser). `scripts/build-scene-portable.sh` builds it.
//
// Sources/* are links to the app's own targets. NexusScene leaves out what draws or needs
// Apple's text and maths: its layers, MathJax and the CoreText engine. `NO_CORETEXT` keeps
// `TextEngines.current` from falling back to `CoreTextEngine`, which isn't compiled here.
// What still ties the builder to Apple (CoreGraphics' geometry and paths, full Foundation)
// is OPN-154's to stand in for.
import PackageDescription

let strict: [SwiftSetting] = [.enableUpcomingFeature("ExistentialAny")]

let package = Package(
    name: "NexusScenePortable",
    defaultLocalization: "en",
    platforms: [.macOS(.v27)],
    targets: [
        .target(name: "NexusCore", resources: [.copy("Types")], swiftSettings: strict),
        .target(name: "NexusLayout", dependencies: ["NexusCore"], swiftSettings: strict),
        .target(name: "NexusTheme", dependencies: ["NexusCore"], swiftSettings: strict),
        .target(
            name: "NexusScene",
            dependencies: ["NexusCore", "NexusLayout", "NexusTheme"],
            exclude: [
                "Layers", "Math", "MathJax",
                "Text/CoreTextEngine.swift", "Text/CoreTextGraphics.swift", "Text/Fonts.swift",
                "Text/Graphics.swift", "Text/StyledTextDrawing.swift",
            ],
            resources: [.process("Resources")],
            swiftSettings: strict + [.define("NO_CORETEXT")]
        ),
        // Builds scenes with `CanvasTextEngine` over a stand-in canvas.
        .executableTarget(
            name: "ScenePortableCheck", dependencies: ["NexusCore", "NexusTheme", "NexusScene"], swiftSettings: strict),
    ]
)
