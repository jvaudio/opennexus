import Foundation
import Testing

@testable import NexusAgent
@testable import NexusCore

/// The agent's tool schemas list the built-in diagram types, and a `DiagramKit.withTypes`
/// scope (OPN-136) can't leave its types in them, whether they're first read inside it or out.
@MainActor
@Suite struct KitScopeTests {
    @Test func toolTypesAreTheBuiltIns() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "NexusCanvasTests/KitFixtures/testErd")
        let p = try DiagramKit.load(folder: folder)
        let builtIns = DiagramDescriptor.builtIn.map(\.type)
        try DiagramKit.withTypes([p]) {
            #expect(DiagramDescriptor.all.contains { $0.type == p.type })
            #expect(MapTools.types == builtIns, "read inside a scope")
        }
        #expect(MapTools.types == builtIns && !MapTools.types.contains(p.type), "and outside")
    }
}
