import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusInterchange

/// Temporary (OPN-296): reads the three-page deck many times at once, to see what Vision
/// does under load. Removed before the pull request.
@MainActor
@Suite struct ImageImportStressTests {
    @Test func manyReadsAtOnce() async throws {
        let data = try ImageToMapTests.deck()
        for round in 0..<3 {
            let results = await withTaskGroup(of: String.self) { group in
                for i in 0..<8 {
                    group.addTask {
                        let steps = ImageToMapTests.Steps()
                        do {
                            let read = try ImageOutline.read(data, name: "deck.pdf") { done, total in
                                steps.note("page \(done) of \(total)")
                            }
                            let titles = read.outlines.map(\.canvas.title)
                            return "read \(i): ok \(titles) \(steps.log)"
                        } catch {
                            return "read \(i): FAILED \(error) \(steps.log)"
                        }
                    }
                }
                var all: [String] = []
                for await r in group { all.append(r) }
                return all
            }
            for r in results { print("stress round \(round) \(r)") }
            #expect(!results.contains { $0.contains("FAILED") }, "\(results.filter { $0.contains("FAILED") })")
        }
    }
}
