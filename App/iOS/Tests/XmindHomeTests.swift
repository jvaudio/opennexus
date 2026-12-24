import NexusCanvas
import NexusCore
import NexusInterchange
import NexusScene
import SwiftUI
import Testing
import UIKit
import Vision

@testable import NexusTouch

extension HostedTests {
    /// OPN-292: the iPad and iPhone Home offers Open Xmind File… as the Mac's does (OPN-56),
    /// through the same importer and the same import report. The
    /// document picker itself is the system's; these tests stand in for its answer.
    @MainActor
    @Suite(.serialized) struct XmindHomeTests {
        static let fixtures = repoRoot.appending(path: "Tests/NexusInterchangeTests/Fixtures")

        /// Home shows its Xmind entry only where the app sets `onOpenXmind`; the iPad's
        /// opens the picker.
        @Test func homeOffersOpenXmindFile() {
            let scene = TouchScene()
            #expect(scene.home.onOpenXmind != nil, "the iPad wires Home's Xmind entry")
            #expect(!scene.openingXmind)
            scene.home.onOpenXmind?()
            #expect(scene.openingXmind, "the entry opens the .xmind picker")
        }

        /// What the picker returns opens as a new map on its first canvas, with the import
        /// report the Mac shows for the same file.
        @Test(arguments: ["zen.xmind", "xmind8.xmind"]) func aPickedFileOpensWithItsReport(_ name: String) async throws
        {
            let url = Self.fixtures.appending(path: name)
            var expected: [Imported] = []
            XmindSwitch.open([url], into: { expected.append($0) }, failed: { Issue.record("\($0): \($1)") })
            let want = try #require(expected.first)

            let scene = TouchScene()
            scene.openXmind(url)
            let end = SuspendingClock.now + .seconds(10)
            while scene.document?.controller.importReport == nil, scene.error == nil, SuspendingClock.now < end {
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(scene.error == nil, "\(scene.error ?? "")")
            let m = try #require(scene.document, "the file opens as a document")
            let c = m.controller
            let report = try #require(c.importReport, "with its import report")
            #expect(report == want.report)
            #expect(report.format == "Xmind" && report.source == name)
            #expect(c.canvasID == c.store.model.canvasOrder.first, "on its first canvas")
            #expect(XmindSwitch.converted(report).contains(Loc.n("%lld topic", "%lld topics", report.topics)))
            #expect(m.document.fileURL.lastPathComponent.hasSuffix(".nexus"), "saved as a map in the library")

            let file = m.document.fileURL
            await m.document.close()
            try? FileManager.default.removeItem(at: file)
        }

        /// Anything else the picker could be talked into is refused with a reason.
        @Test func aFileThatIsntXmindIsRefused() async {
            let scene = TouchScene()
            let reading = scene.openXmind(Self.fixtures.appending(path: "outline.opml"))
            #expect(scene.busy, "the window shows it's busy while the file is read")
            await reading.value
            #expect(!scene.busy)
            #expect(scene.document == nil)
            #expect(scene.error?.contains("outline.opml") == true, "\(scene.error ?? "nil")")
        }

        /// Home, rendered offscreen at the iPad's narrowest full-screen width and the
        /// smallest iPhone's: the entry is there and reads in full, beside Import…
        /// Read with Vision, so skipped while its recogniser is down (D752).
        @Test(
            .enabled(if: VisionProbe.passed, Comment(rawValue: VisionProbe.comment)),
            arguments: [("ipad", CGSize(width: 834, height: 1194)), ("iphone", CGSize(width: 375, height: 667))])
        func theEntryShowsOnHome(_ name: String, _ size: CGSize) async throws {
            let scene = TouchScene()
            let window = UIWindow(
                windowScene: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!)
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = UIHostingController(
                rootView: TouchSceneView(scene: scene)
                    .environment(\.horizontalSizeClass, name == "iphone" ? .compact : .regular))
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300), clock: .suspending)
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            window.isHidden = true
            if let dir = ProcessInfo.processInfo.environment["NEXUS_SNAPSHOT_DIR"] {
                try image.pngData()?.write(to: URL(fileURLWithPath: dir).appending(path: "home-xmind-\(name).png"))
            }

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try VisionProbe.perform(request, on: try #require(image.cgImage))
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            // Each on one line: on the iPhone the title and both buttons once wrapped.
            #expect(lines.contains { $0.contains("Open Xmind File") }, "\(name): \(lines)")
            #expect(lines.contains { $0.contains("Import") }, "\(name): \(lines)")
            #expect(lines.contains { $0.hasPrefix("Good ") }, "\(name): the greeting on one line: \(lines)")
        }
    }
}
