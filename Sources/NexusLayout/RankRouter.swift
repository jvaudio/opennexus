import CoreGraphics
import NexusCore

/// Right-angled lines for a layered layout, routed through the strips between its ranks (D777;
/// `docs/plans/0.6-edge-routing-design.md`).
///
/// Every node sits in a rank, so the strip between two ranks (a *channel*) is known to be
/// empty. A line leaves its node into a channel, runs along it, and goes straight through any
/// rank it passes at a place no node covers. `plan` decides everything across the flow (where
/// each line meets its nodes, where it passes each rank, and which track it takes in each
/// channel) and so how wide each channel must be; `place` turns that into points once the
/// ranks have positions.
///
/// The same input gives the same routes to the bit on every device: between entry and exit all
/// coordinates are whole numbers of half points, nothing iterates a dictionary or set, and
/// every order ends in an index.
///
/// Inside, `u` runs along the flow and `v` across it. "Ahead" is the side of a node later ranks
/// are on, "behind" the other. Channel `c` is the strip before rank `c`; channels 0 and
/// `rankCount` are outside the graph.
public enum RankRouter {
    /// How a line against the flow is drawn: straight back, or leaving ahead and coming in
    /// from behind like any other (D781).
    public enum Feedback: Sendable { case direct, loop }

    public struct Node: Sendable {
        public var id: NodeID
        public var rank: Int
        /// Its extent across the flow, on the half-point grid.
        public var across: ClosedRange<CGFloat>
        /// Extra room kept before and after it across the flow (a caption).
        public var clearance: (before: CGFloat, after: CGFloat)

        public init(
            id: NodeID, rank: Int, across: ClosedRange<CGFloat>, clearance: (before: CGFloat, after: CGFloat) = (0, 0)
        ) {
            self.id = id
            self.rank = rank
            self.across = across
            self.clearance = clearance
        }
    }

    public struct Link: Sendable {
        public var id: String
        public var from: NodeID
        public var to: NodeID
        /// A fixed place across the flow for an end (an ER row); nil spreads it.
        public var fromPort: CGFloat?
        public var toPort: CGFloat?
        /// The straight run its caps need at each end.
        public var stub: CGFloat
        /// The label's size, and how far along the line it wants to be. Not used yet: labels
        /// get their room in a later slice (OPN-146).
        public var label: CGSize?
        public var labelAt: CGFloat

        public init(
            id: String, from: NodeID, to: NodeID, fromPort: CGFloat? = nil, toPort: CGFloat? = nil,
            stub: CGFloat = 16, label: CGSize? = nil, labelAt: CGFloat = 0.5
        ) {
            self.id = id
            self.from = from
            self.to = to
            self.fromPort = fromPort
            self.toPort = toPort
            self.stub = stub
            self.label = label
            self.labelAt = labelAt
        }
    }

    public struct Options: Sendable {
        public var direction: GraphLayout.Direction
        public var feedback: Feedback = .direct
        /// The gap between ranks, and the widest it may grow; past that, tracks close up.
        public var rankGap: CGFloat
        public var maxChannel: CGFloat

        public init(direction: GraphLayout.Direction, rankGap: CGFloat) {
            self.direction = direction
            self.rankGap = rankGap
            maxChannel = 6 * rankGap
        }
    }

    /// Everything decided before the ranks are placed: ports, corridors and tracks.
    public struct Plan: Sendable {
        /// How wide each channel should be, `0...rankCount`.
        public internal(set) var channelWidths: [CGFloat] = []
        /// Links left sharing a line because no order or port separates them.
        public internal(set) var unresolved = 0
        var rankCount = 0
    }
}

extension RankRouter {
    // Tests first: nothing is routed yet (OPN-203).
    public static func plan(nodes: [Node], links: [Link], options: Options) -> Plan {
        var plan = Plan()
        plan.rankCount = (nodes.map(\.rank).max() ?? -1) + 1
        plan.channelWidths = Array(repeating: options.rankGap, count: plan.rankCount + 1)
        return plan
    }

    public static func place(
        _ plan: Plan, ranks: [ClosedRange<CGFloat>], along: [ClosedRange<CGFloat>]
    ) -> [String: Route] { [:] }
}
