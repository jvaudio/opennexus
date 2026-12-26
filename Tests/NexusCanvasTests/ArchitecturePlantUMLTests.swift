import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange

/// OPN-404: the PlantUML of the architecture sample and of every architecture starter names each service
/// by its own name, joins none to the title, and keeps every boundary.
@MainActor
@Suite struct ArchitecturePlantUMLTests {
    static func canvases() throws -> [(id: String, canvas: Canvas)] {
        let starters = StarterLibrary.templates.filter { $0.type == .architecture }
        try #require(starters.count >= 8, "\(starters.count) architecture starters")
        return [("sample", TechSamples.architecture())] + starters.map { ($0.id, $0.document().orderedCanvases[0]) }
    }

    @Test func servicesAndBoundariesAreAllThere() throws {
        var unended = 0
        for (id, c) in try Self.canvases() {
            let text = PlantUMLFormat.export(c)
            let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            #expect(lines.prefix(2) == ["@startuml", "title \(c.nodes[c.root]?.text ?? "")"], "\(id)")
            let services = c.tops.flatMap { c.subtree($0) }.filter { $0 != c.root }
            for n in services {
                let name = "\"\(c.nodes[n]?.text.replacingOccurrences(of: "\n", with: " ") ?? "")\" as \(n.rawValue)"
                #expect(lines.count { $0.hasSuffix(name) } == 1, "\(id): \(name)")
            }
            // Nothing names the title's topic.
            let words = Set(lines.dropFirst(2).flatMap { $0.components(separatedBy: " ") })
            #expect(!words.contains(c.root.rawValue), "\(id): \(text)")
            for b in c.boundaries {
                let name = "\"\(b.title.isEmpty ? " " : b.title)\" as boundary_\(b.id) {"
                #expect(lines.count { $0 == "rectangle \(name)" } == 1, "\(id): \(name)")
            }
            let ended = Set(c.relationships.flatMap { [$0.from.boundary, $0.to.boundary] }.compactMap(\.self))
            unended += c.boundaries.count { !ended.contains($0.id) }
            #expect(lines.count { $0.hasSuffix("{") } == lines.count { $0 == "}" }, "\(id)")
        }
        #expect(unended > 0, "a boundary no relationship ends on is among them")
    }
}
