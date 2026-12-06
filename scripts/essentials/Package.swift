// swift-tools-version: 6.2
// NexusCore against FoundationEssentials alone (OPN-151): the Foundation the web's
// WebAssembly core can carry without ICU's data. `scripts/build-essentials.sh` builds it.
// Sources/NexusCore is a link to the app's own NexusCore, without its resources (the
// built-in types), which need a bundle.
//
// swift-foundation is built from source for the Mac, at the release that matches the
// toolchain (Xcode 27's Swift 6.4.2), so no SDK is installed. Move the revision with Xcode.
import PackageDescription

let package = Package(
    name: "NexusCoreEssentials",
    platforms: [.macOS("26")],
    dependencies: [
        // The swift-6.4.2-RELEASE tag.
        .package(
            url: "https://github.com/swiftlang/swift-foundation", revision: "e4049b2d77e2d5d70c4cfcc99fd5eca32e1bcb06")
    ],
    targets: [
        .target(
            name: "NexusCore",
            dependencies: [.product(name: "FoundationEssentials", package: "swift-foundation")],
            exclude: ["Types"],
            swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
        ),
        // Runs the stand-ins and the bundle-less paths, which only this build compiles.
        .executableTarget(
            name: "EssentialsCheck",
            dependencies: ["NexusCore", .product(name: "FoundationEssentials", package: "swift-foundation")]
        ),
    ]
)
