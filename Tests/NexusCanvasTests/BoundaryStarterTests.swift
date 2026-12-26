import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusScene

/// Every starter and sample with boundaries, laid out in ranks (OPN-400, D886): its boundaries hold
/// only their own topics, and how many times a line goes through one neither of its ends is in.
@MainActor
@Suite struct BoundaryStarterTests {
    /// How often that is, at most. Lines aren't kept out of boundaries yet: what is left is the
    /// router's to avoid, and a line that needn't go round shouldn't. None may rise.
    static let crossings: [String: Int] = [
        "c4Components": 0, "c4Containers": 0, "dmzNetwork": 0, "homeNetwork": 0, "kubernetes": 0,
        "mobileThreatModel": 1, "networkSegmentation": 0, "siteVpn": 0, "systemDesign": 0, "threeTier": 0,
        "webThreatModel": 0, "zeroTrust": 1,
        "sample architecture": 0, "sample C4": 0, "sample data flow": 0, "sample network": 0,
        "sample threat model": 0,
    ]

    static func diagrams() -> [(name: String, canvas: Canvas)] {
        var out: [(name: String, canvas: Canvas)] = [
            ("sample architecture", TechSamples.architecture()), ("sample C4", RouteSamples.c4Boundaries()),
            ("sample data flow", TechSamples.dfd()), ("sample network", RouteSamples.zonedNetwork()),
            ("sample threat model", TechSamples.threatModel()),
        ]
        for s in StarterLibrary.templates where DiagramCatalog.isTechnical(s.type) {
            for c in s.document().orderedCanvases where !c.boundaries.isEmpty { out.append((s.id, c)) }
        }
        return out
    }

    @Test func boundariesHoldTheirOwnAndFewLinesCrossThem() {
        let all = Self.diagrams()
        #expect(Set(all.map(\.name)) == Set(Self.crossings.keys), "each has a count here")
        for (name, c) in all {
            let s = RouteSceneTests.scene(c)
            let faults = BoundaryLayoutTests.faults(s, c)
            let count = BoundaryLayoutTests.crossings(s, c)
            print("boundary crossings: \(name) (\(c.type.rawValue)): \(count), \(faults.count) faults")
            #expect(faults.isEmpty, "\(name): \(faults)")
            #expect(count == Self.crossings[name], "\(name)")
        }
    }

    /// The ones whose boundaries are apart anyway are laid out as if they weren't kept so, to the
    /// point: a document that had no fault looks as it did.
    @Test func whatIsApartStays() {
        var moved: [String] = []
        for (name, c) in Self.diagrams() {
            let without = BoundaryLayoutTests.laidOutWithout(c)
            guard without.isApart else {
                moved.append(name)
                continue
            }
            #expect(without.moved.isEmpty, "\(name): \(without.moved)")
        }
        #expect(moved.sorted() == ["sample C4", "sample network", "zeroTrust"], "what wasn't apart")
    }
}
