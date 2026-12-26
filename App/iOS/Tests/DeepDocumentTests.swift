import Darwin
import NexusCore
import NexusFormat
import NexusScene
import SwiftUI
import Testing
import UIKit

@testable import NexusCanvas
@testable import NexusTouch

extension HostedTests {
    /// OPN-481, OPN-489: a document as deep as one may be opens in the app without using stack in step
    /// with its depth. The Mac's `DeepSceneTests` measure the scene; this is the whole of opening a file,
    /// up to its canvas and its outline on screen.
    @MainActor
    @Suite(.serialized) struct DeepDocumentTests {
        /// How deep the main thread's stack has been: the room below is filled with a pattern, and what was
        /// written over since was used. As the Mac's `StackGauge` (Tests/NexusCanvasTests), which says more.
        struct Gauge {
            static let pattern: UInt64 = 0xA5C3_5A3C_A5C3_5A3C
            static let margin: UInt = 64 << 10
            let size: Int
            let top: UInt
            let low: UInt
            let high: UInt

            init() {
                let me = pthread_self()
                size = pthread_get_stacksize_np(me)
                top = UInt(bitPattern: pthread_get_stackaddr_np(me))
                var local: UInt64 = 0
                let here = withUnsafeMutablePointer(to: &local) { UInt(bitPattern: $0) }
                low = (top - UInt(size) + Self.margin) & ~15
                high = (here - Self.margin) & ~15
                precondition(low < high && here < top, "not on the main thread, or no room left on it")
                var pattern = Self.pattern
                memset_pattern8(UnsafeMutableRawPointer(bitPattern: low)!, &pattern, Int(high - low))
            }

            var used: Int {
                var at = low
                while at < high, UnsafePointer<UInt64>(bitPattern: at)!.pointee == Self.pattern { at += 8 }
                return Int(top - at)
            }
        }

        /// Opens a map `levels` deep from its file and shows it, canvas and outline. The stack it took,
        /// from the top of the main thread's.
        func open(_ levels: Int) async throws -> Int {
            var c = NexusCore.Canvas(id: "c1", title: "Deep", rootText: "Level 0")
            for i in 1..<levels {
                c.nodes[NodeID("n\(i + 1)")] = Node(text: "Level \(i)")
                c.nodes[NodeID("n\(i)")]?.children = [NodeID("n\(i + 1)")]
            }
            c.nextSequence = levels + 1
            let url = FileManager.default.temporaryDirectory.appending(path: "deep-\(UUID().uuidString).nexus")
            try NexusPackage.write(DocumentModel(canvases: [c]), to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let ws = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let front = ws.keyWindow

            let gauge = Gauge()
            let scene = TouchScene()
            let window = UIWindow(windowScene: ws)
            window.rootViewController = UIHostingController(rootView: TouchSceneView(scene: scene))
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                front?.makeKey()
            }
            await scene.open(url)?.value
            let m = try #require(scene.document, "\(scene.error ?? "it didn't open")")
            #expect(m.controller.canvas.nodes.count == levels && m.controller.canvas.floating.isEmpty)
            #expect(m.controller.scene.nodes.count == levels, "every level is in the scene")
            for mode in [CanvasViewMode.canvas, .outline] {
                m.controller.viewMode = mode
                window.layoutIfNeeded()
                _ = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
            }
            let used = gauge.used
            print("MAIN THREAD STACK \(gauge.size >> 10) KB; a map \(levels) levels deep used \(used >> 10) KB")
            await m.document.close()
            return used
        }

        @Test func theDeepestMapOpens() async throws {
            let shallow = try await open(8)
            let deep = try await open(NexusCore.Canvas.maxDepth)
            #expect(deep < shallow + 64 << 10, "\(deep >> 10) KB of stack, and \(shallow >> 10) KB for 8 levels")
        }
    }
}
