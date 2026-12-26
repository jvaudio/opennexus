import Darwin
import Foundation
import NexusCanvas
import NexusInterchange
import NexusScene
import SwiftUI
import Testing
import UIKit

@testable import NexusTouch

extension HostedTests {
    /// OPN-459, D916: the longest chain an import takes is also drawn, on the main thread, whose stack is
    /// smaller on an iPad than on the Mac.
    @MainActor
    @Suite(.serialized) struct LongImportTests {
        /// The main thread's stack as the system and as Foundation give it, which can differ. Not `async`: what
        /// thread code is on can't be asked there.
        func printStackSize() throws {
            try #require(Thread.isMainThread)
            let system = pthread_get_stacksize_np(pthread_self())
            let foundation = Thread.main.stackSize
            print("MAIN THREAD STACK pthread \(system >> 10) KB, Thread.main \(foundation >> 10) KB")
        }

        /// A file with a chain at the limit is imported as Home's Import… does it (`TouchScene.land`), and the
        /// window draws it. The stack's size is printed because a simulator is not a device: it runs as a process
        /// of the Mac's, and what it gives the main thread says nothing sure of an iPad's 1 MB.
        @Test func aChainAtTheLimitIsShown() async throws {
            try printStackSize()
            let n = LongestChain.limit
            let url = FileManager.default.temporaryDirectory.appending(path: "chain-\(UUID().uuidString).mmd")
            let text = "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
            try Data(text.utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }

            let scene = TouchScene()
            let ws = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let front = ws.keyWindow
            let window = UIWindow(windowScene: ws)
            window.rootViewController = UIHostingController(rootView: TouchSceneView(scene: scene))
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                front?.makeKey()
            }

            await scene.importFile(url).value
            await scene.landing?.value
            #expect(scene.error == nil, "\(scene.error ?? "")")
            let m = try #require(scene.document, "the import is on screen")
            #expect(m.controller.importReport?.topics == n)
            window.layoutIfNeeded()
            _ = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(m.controller.scene.nodes.count == n, "every step is in the scene")

            let file = m.document.fileURL
            await m.document.close()
            try? FileManager.default.removeItem(at: file)
        }
    }
}
