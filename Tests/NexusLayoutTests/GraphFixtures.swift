import CoreGraphics
import Foundation

@testable import NexusCore
@testable import NexusLayout

/// A graph as `GraphLayout` takes it, with where it was placed before lines were routed.
/// `GraphFrames.txt` holds one for each starter whose type is laid out in ranks.
struct GraphFixture {
    var name = ""
    var type = ""
    var sizes: [NodeID: CGSize] = [:]
    var order: [NodeID] = []
    var edges: [(NodeID, NodeID)] = []
    var options = GraphLayout.Options()
    var frames: [NodeID: NodeFrame] = [:]
    var bands: [CGRect] = []

    /// A line for every edge, as the scene draws one for each.
    var links: [RankRouter.Link] {
        edges.enumerated().map { RankRouter.Link(id: "e\($0)", from: $1.0, to: $1.1) }
    }

    func layout(routed: Bool) -> GraphLayout.Result {
        GraphLayout.layout(nodes: sizes, order: order, edges: edges, links: routed ? links : [], options: options)
    }

    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "GraphFrames.txt")

    static func all() throws -> [GraphFixture] {
        var out: [GraphFixture] = []
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
            let f = line.split(separator: " ").map(String.init)
            func number(_ i: Int) -> CGFloat { CGFloat(Double(f[i])!) }
            if f[0] == "graph" {
                var g = GraphFixture(name: f[1], type: f[2])
                g.options.direction = f[3] == "down" ? .down : .right
                g.options.rankGap = number(4)
                g.options.nodeGap = number(5)
                g.options.laneCount = Int(f[6])!
                if g.options.laneCount > 0 { g.options.lanes = [:] }
                out.append(g)
                continue
            }
            let at = out.count - 1
            switch f[0] {
            case "node":
                let id = NodeID(f[1])
                out[at].order.append(id)
                out[at].sizes[id] = CGSize(width: number(2), height: number(3))
                if f[4] != "-1" { out[at].options.groups[id] = Int(f[4])! }
                if f[5] != "-1" { out[at].options.lanes?[id] = Int(f[5])! }
            case "edge": out[at].edges.append((NodeID(f[1]), NodeID(f[2])))
            case "frame":
                let id = NodeID(f[1])
                out[at].frames[id] = NodeFrame(
                    center: CGPoint(x: number(2), y: number(3)), size: out[at].sizes[id]!,
                    side: out[at].options.direction == .down ? .down : .right, depth: Int(f[4])!)
            case "band":
                out[at].bands.append(CGRect(x: number(1), y: number(2), width: number(3), height: number(4)))
            default: throw CocoaError(.fileReadCorruptFile)
            }
        }
        return out
    }

    /// Writes the frames and bands the layout gives now in place of those in the file.
    static func regenerate() throws {
        var lines: [String] = []
        var graphs = try all()[...]
        func finish() {
            guard let g = graphs.first else { return }
            let r = g.layout(routed: false)
            for id in g.order {
                let f = r.frames[id]!
                lines.append("frame \(id) \(f.center.x) \(f.center.y) \(f.depth)")
            }
            for b in r.bands { lines.append("band \(b.origin.x) \(b.origin.y) \(b.width) \(b.height)") }
            graphs.removeFirst()
        }
        var inGraph = false
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init) {
            if line.hasPrefix("frame ") || line.hasPrefix("band ") { continue }
            if line.hasPrefix("graph ") {
                if inGraph { finish() }
                inGraph = true
            }
            lines.append(line)
        }
        finish()
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}
