import Foundation
import NexusCore
import Testing

@testable import NexusAI

// OPN-314 (temporary, removed before the pull request): the changed latency test's verdict on the
// real engine with 600 ms added to every request. It must fail.

@Suite struct GhostLatencyProbe {
    @Test(.enabled(if: AppleEngine().availability == .ready)) func sixHundredMillisecondsSlowerFails() async throws {
        let request = AIRequest(
            action: .ideas, outline: "Launch plan\n- Pricing\n- Risks", anchorPath: "Launch plan › Risks",
            anchorText: "Risks", existingChildren: ["Competitor response"])
        let engine = AppleEngine()
        engine.prewarm()
        var latencies: [Duration] = []
        for _ in 0..<6 {
            let start = SuspendingClock.now
            try await Task.sleep(for: .milliseconds(600), clock: .suspending)
            var first: Duration?
            for try await _ in engine.ideas(request) where first == nil { first = SuspendingClock.now - start }
            latencies.append(try #require(first))
        }
        let judged = latencies.dropFirst()
        print("probe slowed: warm-up \(latencies[0]), then \(Array(judged))")
        #expect(judged.sorted()[2] < .milliseconds(1500), "\(Array(judged))")
    }
}
