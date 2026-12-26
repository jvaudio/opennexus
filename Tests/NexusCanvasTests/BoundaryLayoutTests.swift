import CoreGraphics
import Foundation
import Testing

@testable import NexusCore
@testable import NexusLayout
@testable import NexusScene
@testable import NexusTheme

/// Boundaries in a layout by ranks (OPN-400, D886): each box holds its own topics only, and two boxes
/// meet only where one is inside the other.
@MainActor
@Suite struct BoundaryLayoutTests {
    typealias Base = RouteSceneTests

    /// Each boundary's topics, by its id.
    static func topics(_ c: Canvas) -> [String: Set<NodeID>] {
        Dictionary(
            uniqueKeysWithValues: c.boundaries.map { b in
                (b.id, Set(b.nodes.flatMap { c.subtree($0, includeFolded: false) }))
            })
    }

    /// Topics in a boundary they don't belong to, the canvas's title among them, and boundaries that
    /// meet, neither holding all of the other's topics.
    static func faults(_ s: Scene, _ c: Canvas) -> [String] {
        let inside = topics(c)
        var out: [String] = []
        for (i, b) in s.boundaries.enumerated() {
            let own = inside[b.boundary.id]!
            for id in s.order where !own.contains(id) && s.nodes[id]!.frame.rect.intersects(b.rect) {
                out.append("\(c.nodes[id]!.text) is in \(b.boundary.title)")
            }
            for o in s.boundaries[(i + 1)...] where o.rect.intersects(b.rect) {
                let others = inside[o.boundary.id]!
                if own.isSubset(of: others) || others.isSubset(of: own) { continue }
                out.append("\(b.boundary.title) meets \(o.boundary.title)")
            }
        }
        return out
    }

    /// Whether any of `path`, a line of straight pieces and curves, is inside `rect`.
    static func passes(_ path: CGPath, _ rect: CGRect) -> Bool {
        var at = CGPoint.zero
        var hit = false
        func piece(_ b: CGPoint) {
            // The part of the piece inside, by each side in turn.
            var (from, to) = (CGFloat(0), CGFloat(1))
            for (a, d, low, high) in [
                (at.x, b.x - at.x, rect.minX, rect.maxX), (at.y, b.y - at.y, rect.minY, rect.maxY),
            ] {
                if d == 0 {
                    if a <= low || a >= high { to = -1 }
                } else {
                    from = max(from, min((low - a) / d, (high - a) / d))
                    to = min(to, max((low - a) / d, (high - a) / d))
                }
            }
            if from < to { hit = true }
            at = b
        }
        path.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: at = q[0]
            case .addLineToPoint: piece(q[0])
            case .addQuadCurveToPoint, .addCurveToPoint:
                let isCubic = e.pointee.type == .addCurveToPoint
                let (a, b, d) = (at, q[0], isCubic ? q[2] : q[1])
                let c = isCubic ? q[1] : b
                for i in 1...40 {
                    let t = CGFloat(i) / 40
                    let u = 1 - t
                    let w: [CGFloat] =
                        isCubic ? [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t] : [u * u, 2 * u * t, 0, t * t]
                    let x = w[0] * a.x + w[1] * b.x + w[2] * c.x + w[3] * d.x
                    let y = w[0] * a.y + w[1] * b.y + w[2] * c.y + w[3] * d.y
                    piece(CGPoint(x: x, y: y))
                }
            default: break
            }
        }
        return hit
    }

    /// How many times a line passes through a boundary neither of its ends is in.
    static func crossings(_ s: Scene, _ c: Canvas) -> Int {
        let inside = topics(c)
        var count = 0
        for r in s.relationships {
            guard let (from, to) = r.relationship.topics, s.rect(of: r.relationship.from) != nil,
                s.rect(of: r.relationship.to) != nil
            else { continue }
            let path = Base.drawn(s, r).path
            for b in s.boundaries where !inside[b.boundary.id]!.contains(from) && !inside[b.boundary.id]!.contains(to) {
                if passes(path, b.rect) { count += 1 }
            }
        }
        return count
    }

    /// Whether line `r` could keep out of every boundary neither of its ends is in: whether there is a
    /// way from one end to the other that
    /// - goes only with the flow, from rank to rank, never back;
    /// - moves across the flow only in the gaps between ranks;
    /// - in each rank it passes is in no such boundary's box; and
    /// - in each gap moves through no such box that spans both ranks beside the gap.
    ///
    /// Topics and other lines are left out of account: there is always a way round those. This is what
    /// "avoidable" means in D913, and a line that could must.
    static func couldKeepOut(_ r: SceneRelationship, _ s: Scene, _ c: Canvas) -> Bool {
        let owners = c.compartmentOwners()
        let (from, to) = r.relationship.topics!
        var ends = [from, to].map { s.nodes[owners[$0] ?? $0]!.frame }
        ends.sort { $0.depth < $1.depth }
        let down = DiagramDescriptor[c.type].spacing(for: c.layout.structure).direction == "down"
        func across(_ r: CGRect) -> (low: CGFloat, high: CGFloat) { down ? (r.minX, r.maxX) : (r.minY, r.maxY) }
        let inside = topics(c)
        let boxes = s.boundaries.compactMap { b -> (first: Int, last: Int, low: CGFloat, high: CGFloat)? in
            let own = inside[b.boundary.id]!
            let ranks = own.filter { owners[$0] == nil }.compactMap { s.nodes[$0]?.frame.depth }
            guard !own.contains(from), !own.contains(to), let first = ranks.min(), let last = ranks.max() else {
                return nil
            }
            return (first, last, across(b.rect).low, across(b.rect).high)
        }
        /// What is free across the flow between the boxes that span both ranks.
        func free(_ rank: Int, and other: Int) -> [(low: CGFloat, high: CGFloat)] {
            var out: [(low: CGFloat, high: CGFloat)] = []
            var at = -CGFloat.infinity
            for b in boxes.sorted(by: { $0.low < $1.low }) where b.first <= rank && b.last >= other {
                if b.low > at { out.append((at, b.low)) }
                at = max(at, b.high)
            }
            return out + [(at, .infinity)]
        }
        func meet(_ a: (low: CGFloat, high: CGFloat), _ b: (low: CGFloat, high: CGFloat)) -> Bool {
            a.low < b.high && b.low < a.high
        }
        // Rank by rank, the stretches the line can be in.
        var can = [across(ends[0].rect)]
        for rank in ends[0].depth..<ends[1].depth {
            let next = rank + 1 == ends[1].depth ? [across(ends[1].rect)] : free(rank + 1, and: rank + 1)
            let between = free(rank, and: rank + 1)
            can = next.filter { n in between.contains { b in meet(b, n) && can.contains { meet(b, $0) } } }
        }
        return ends[0].depth < ends[1].depth && !can.isEmpty
    }

    /// 300 seeded diagrams of each routed type: a line goes through a boundary neither of its ends is
    /// in only when it can't help it (`couldKeepOut`), and the routing gate holds on the first 60. How
    /// many can't is printed (D886, D913).
    @Test(arguments: DiagramDescriptor.all.filter { $0.relationships.router != nil }.map(\.type))
    func noLineGoesThroughABoundaryItCanAvoid(_ type: DiagramType) {
        var state: UInt64 = 400
        var (lines, can, through) = (0, 0, 0)
        var wrong: [String] = []
        for i in 0..<300 {
            let c = Self.random(type, &state)
            let s = Base.scene(c)
            let inside = Self.topics(c)
            for r in s.relationships where r.route != nil {
                lines += 1
                let (from, to) = r.relationship.topics!
                let path = Base.drawn(s, r).path
                let hits = s.boundaries.filter { b in
                    let own = inside[b.boundary.id]!
                    return !own.contains(from) && !own.contains(to) && Self.passes(path, b.rect)
                }
                if hits.isEmpty { continue }
                through += hits.count
                guard Self.couldKeepOut(r, s, c) else { continue }
                can += 1
                wrong.append("\(i): \(c.nodes[from]!.text) to \(c.nodes[to]!.text)")
            }
            // The gate takes several times as long as the rest.
            if i >= 60 { continue }
            // An entity's crow's feet are wider than the room labels leave for caps: three of these
            // diagrams had a label on one before lines kept off boundaries, and have it still.
            let faults = Base.gateFaults(s, c).filter {
                $0 != "it has no lines" && !(type == "erDiagram" && $0.contains(" on a cap of "))
            }
            #expect(faults.isEmpty, "\(type.rawValue) \(i): \(faults)")
        }
        print("unavoidable crossings: \(type.rawValue), \(through) by \(lines) lines; \(can) avoidable")
        #expect(wrong.count == 0, "\(type.rawValue): \(wrong.prefix(3))")
    }

    /// What is drawn over a boundary's title without a backing between them, by a measure of its own:
    /// lines, their caps and labels, and boundaries inside. And titles that aren't in their box.
    static func overTitles(_ s: Scene) -> [String] {
        var out: [String] = []
        let titles = s.boundaryTitles()
        for b in s.boundaries where !b.title.text.isEmpty {
            guard let title = titles[b.boundary.id] else {
                out.append("“\(b.title.text)” isn't drawn")
                continue
            }
            if title.rect.minX < b.rect.minX + 11.99 || title.rect.maxX > b.rect.maxX - 11.99
                || title.rect.minY != b.rect.minY + 6 || title.rect.maxY > b.rect.maxY
            {
                out.append("“\(b.title.text)” is out of its box")
            }
            if title.isBacked { continue }
            for r in s.relationships {
                guard s.rect(of: r.relationship.from) != nil, s.rect(of: r.relationship.to) != nil else { continue }
                if passes(Base.drawn(s, r).path, title.rect) {
                    out.append("\(r.relationship.id) over “\(b.title.text)”")
                }
                let over = RouteLabelSceneTests.caps(s, r) + [RouteLabelSceneTests.chip(s, r)].compactMap { $0 }
                if over.contains(where: title.rect.intersects) {
                    out.append("an end or label of \(r.relationship.id) over “\(b.title.text)”")
                }
            }
            for o in s.boundaries where o.level < b.level && o.rect.intersects(title.rect) {
                out.append("\(o.boundary.id) over “\(b.title.text)”")
            }
        }
        return out
    }

    /// How many backed titles meet a label. One that does has nowhere else to go, and knows every label it
    /// meets: what is otherwise is a fault.
    static func backedTitlesOnLabels(_ s: Scene) -> (count: Int, faults: [String]) {
        let chips = s.relationships.compactMap { RouteLabelSceneTests.chip(s, $0) }
        let titles = s.boundaryTitles()
        var (count, faults) = (0, [String]())
        for b in s.boundaries {
            guard let title = titles[b.boundary.id], title.isBacked else { continue }
            let hidden = chips.filter { $0.intersects(title.backing.insetBy(dx: 0.01, dy: 0)) }
            guard !hidden.isEmpty else { continue }
            count += 1
            let clear = stride(from: b.rect.minX + 12, through: b.rect.maxX - 12 - title.rect.width, by: 1)
                .contains { x in
                    let at = title.backing.offsetBy(dx: x - title.rect.minX, dy: 0).insetBy(dx: -1.5, dy: 0)
                    return !chips.contains(where: at.intersects)
                }
            if clear { faults.append("“\(b.title.text)” could stay off a label") }
            if title.labels.count != hidden.count {
                faults.append("“\(b.title.text)” knows \(title.labels.count) of the \(hidden.count) labels it meets")
            }
        }
        return (count, faults)
    }

    /// Nothing is drawn over a title's letters (OPN-416, D913): 60 seeded diagrams of each type laid out
    /// in ranks. How many titles slid, and how many have a backing for the lines under them, is printed.
    /// A title's backing covers no label it could stay off. The few it can't are drawn over it: nearly all
    /// on flowcharts, whose labels stand where a line enters a box hardly wider than its title.
    @Test(arguments: types + ["erDiagram"]) func nothingIsDrawnOverATitle(_ type: DiagramType) {
        var state: UInt64 = 416
        var (all, slid, backed, onLabels) = (0, 0, 0, 0)
        for i in 0..<60 {
            let c = Self.random(type, &state)
            let s = Base.scene(c)
            let over = Self.overTitles(s)
            #expect(over.isEmpty, "\(type.rawValue) \(i): \(over)")
            let labels = Self.backedTitlesOnLabels(s)
            #expect(labels.faults.isEmpty, "\(type.rawValue) \(i): \(labels.faults)")
            onLabels += labels.count
            for (id, title) in s.boundaryTitles() {
                all += 1
                let b = s.boundaries.first { $0.boundary.id == id }!
                if title.isBacked { backed += 1 } else if title.rect.minX != b.rect.minX + 12 { slid += 1 }
            }
        }
        let most = type == .flowchart ? 20 : 2
        #expect(onLabels <= most, "\(type.rawValue): \(onLabels) backed titles meet a label")
        print("titles: \(type.rawValue), \(all); \(slid) slid, \(backed) backed, \(onLabels) of those over a label")
    }

    /// A title as wide as its box can't slide out from under a line, so it has a backing, and stays put.
    @Test func aTitleWithNowhereToGoIsBacked() throws {
        let s = Base.scene(RouteSamples.titleUnderALine())
        let b = try #require(s.boundaries.first)
        let title = try #require(s.boundaryTitles()[b.boundary.id])
        #expect(title.isBacked && title.rect.minX == b.rect.minX + 12)
        #expect(Self.overTitles(s).isEmpty)
    }

    /// A title with a clear place along its box's edge is there, and has no backing (D913).
    @Test func aTitleWithRoomBesideALineSlides() throws {
        let c = RouteSamples.titleBesideALine()
        let s = Base.scene(c)
        let b = try #require(s.boundaries.first)
        let title = try #require(s.boundaryTitles()[b.boundary.id])
        let start = title.rect.offsetBy(dx: b.rect.minX + 12 - title.rect.minX, dy: 0)
        let under = s.relationships.filter { Self.passes(Base.drawn(s, $0).path, start) }
        #expect(under.count == 1, "a line comes in where the title starts")
        #expect(title.rect.minX > start.minX && !title.isBacked && title.labels.isEmpty)
        #expect(Self.overTitles(s).isEmpty)
        // No further than it must: the line and its cap are less than 40 wide.
        let x = Base.drawn(s, try #require(under.first)).end.x
        #expect(title.rect.minX > x && title.rect.minX < x + 40)
    }

    /// Titles are placed once for a scene, whoever asks and however often, and again for another.
    @Test func titlesArePlacedOncePerScene() {
        let c = RouteSamples.c4Boundaries()
        let s = Base.scene(c)
        #expect(s.titleStore.placings == 0, "not before they are drawn")
        let first = s.boundaryTitles()
        let copy = s
        #expect(copy.boundaryTitles() == first && s.boundaryTitles() == first)
        #expect(s.titleStore.placings == 1 && copy.titleStore.placings == 1)
        let other = Base.scene(Base.edit(c) { $0.setText(Base.node(c, "API"), "A much longer name for the API") })
        _ = other.boundaryTitles()
        #expect(other.titleStore.placings == 1 && other.titleStore !== s.titleStore)
        var changed = s
        changed.placeTitlesAgain()
        #expect(changed.titleStore.placings == 0 && s.titleStore.placings == 1)
    }

    /// A canvas of `type` with random topics, a few of them under others, and links between any of
    /// them; boundaries round some, some with more inside them, and topics in none.
    /// `topics`: how many, or 6 to 20. `parts`: how many boundaries side by side in each, four deep;
    /// with none, one now and then.
    nonisolated static func random(
        _ type: DiagramType, _ state: inout UInt64, topics: Int? = nil, parts: Int = 0
    ) -> Canvas {
        func next(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(n))
        }
        var c = Canvas(id: "c1", title: "Random", type: type, rootText: "Random")
        var undo = UndoStack()
        let kinds = DiagramDescriptor[type].kit?.edgeKinds ?? []
        try! c.edit("Sample", undo: &undo) { e in
            var tops: [NodeID] = []
            var all: [NodeID] = []
            for i in 0..<(topics ?? 6 + next(15)) {
                let under = !tops.isEmpty && next(6) == 0 ? all[next(all.count)] : e.canvas.root
                let id = try e.addChild(of: under, text: String(repeating: "Name", count: 1 + next(3)) + " \(i)")
                all.append(id)
                if under == e.canvas.root { tops.append(id) }
            }
            func link(_ a: NodeID, _ b: NodeID) {
                let r = e.connect(a, to: b, label: ["", "", "uses", "sends mail with"][next(4)])
                guard let kind = kinds.isEmpty ? nil : kinds[next(kinds.count)] else { return }
                e.updateRelationship(r) {
                    $0.kind = kind.id
                    kind.apply(to: &$0)
                }
            }
            for i in 1..<all.count where next(5) > 0 { link(all[next(i)], all[i]) }
            for _ in 0..<next(all.count / 2 + 1) {
                let (a, b) = (all[next(all.count)], all[next(all.count)])
                if a != b { link(a, b) }
            }
            var number = 0
            func surround(_ topics: [NodeID], _ depth: Int = 0) throws {
                number += 1
                let b = try e.addBoundary(around: topics, title: next(4) == 0 ? "" : "Boundary \(number)")
                let meaning = ["zone", "subnet", "group"][next(3)]
                e.updateBoundary(b) { $0.meaning = meaning }
                if parts > 0 {
                    guard depth < 3, topics.count > 1 else { return }
                    var inner: [[NodeID]] = Array(repeating: [], count: parts + 1)
                    for id in topics { inner[next(parts + 1)].append(id) }
                    for some in inner.dropFirst() where !some.isEmpty { try surround(some, depth + 1) }
                    return
                }
                guard topics.count > 1, next(2) == 0 else { return }
                let some = topics.filter { _ in next(2) == 0 }
                if !some.isEmpty { try surround(some) }
            }
            // Which each is in, the first being none.
            let groups = 2 + next(4)
            var members: [[NodeID]] = Array(repeating: [], count: groups)
            for id in tops { members[next(groups)].append(id) }
            for topics in members.dropFirst() where !topics.isEmpty { try surround(topics) }
        }
        return c
    }

    /// Any diagram laid out in ranks but a swimlane, whose lanes place its topics.
    nonisolated static let types: [DiagramType] = [
        "c4Diagram", "networkDiagram", .architecture, .threatModel, .dfd, .flowchart, "stateDiagram", "classDiagram",
    ]

    /// 300 seeded C4 and network diagrams, and 60 of each other type.
    @Test(arguments: types) func aBoundaryHoldsOnlyItsOwn(_ type: DiagramType) {
        var state: UInt64 = 400
        let count = type == "c4Diagram" || type == "networkDiagram" ? 300 : 60
        var (nested, loose) = (0, 0)
        var wrong: [String] = []
        for i in 0..<count {
            let c = Self.random(type, &state)
            let s = Base.scene(c)
            let faults = Self.faults(s, c)
            if !faults.isEmpty { wrong.append("\(i): \(faults)") }
            if s.boundaries.contains(where: { $0.level > 0 }) { nested += 1 }
            let held = Self.topics(c).values.reduce(into: Set<NodeID>()) { $0.formUnion($1) }
            if c.nodes.count - 1 > held.count { loose += 1 }
        }
        print(
            "boundaries: \(type.rawValue), \(wrong.count) of \(count) wrong; \(nested) with one in another, "
                + "\(loose) with topics in none")
        #expect(wrong.count == 0, "\(type.rawValue), \(wrong.count) of \(count), the first: \(wrong.first ?? "")")
        #expect(nested > count / 3 && loose > count / 2)
    }

    /// A laptop beside a router isn't in the router's zone, though the zone's servers stand under it
    /// (OPN-415).
    @Test func aDeviceStandsOutsideAZoneItIsNotIn() throws {
        let c = RouteSamples.zonedNetwork()
        let s = Base.scene(c)
        let zone = try #require(s.boundaries.first).rect
        #expect(!s.nodes[Base.node(c, "Laptop")]!.frame.rect.intersects(zone))
        for name in ["Router", "Web server", "Mail server"] {
            #expect(zone.contains(s.nodes[Base.node(c, name)]!.frame.rect), "\(name)")
        }
        #expect(Self.faults(s, c).isEmpty)
    }

    /// A system inside an enterprise keeps its place in it, with the customer outside both.
    @Test func nestedBoundariesStayNested() throws {
        let c = RouteSamples.c4Boundaries()
        let s = Base.scene(c)
        #expect(Self.faults(s, c).isEmpty, "\(Self.faults(s, c))")
        let bank = try #require(s.boundaries.first { $0.boundary.title == "Big Bank" })
        let system = try #require(s.boundaries.first { $0.boundary.title == "Internet banking" })
        #expect(bank.level == 1 && system.level == 0 && bank.rect.contains(system.rect))
        #expect(!bank.rect.intersects(s.nodes[Base.node(c, "Customer")]!.frame.rect))
        #expect(!system.rect.intersects(s.nodes[Base.node(c, "Mainframe")]!.frame.rect))
    }

    /// Whether `c`'s boundaries are apart without being kept so, and the topics that then stand
    /// elsewhere than its scene has them: there should be none.
    static func laidOutWithout(_ c: Canvas) -> (isApart: Bool, moved: [String]) {
        let s = Base.scene(c)
        let title = DiagramCatalog.rootIsTitle(c.type) ? c.root : nil
        let input = SceneBuilder(measurer: NodeMeasurer()).techInput(
            c, sizes: s.nodes.mapValues(\.frame.size), included: s.order.filter { $0 != title },
            parents: c.parentMap(), env: StyleEnvironment(theme: .classic, canvasStyle: c.style), types: s.nodeTypes)
        var options = input.graph.options
        options.boundaries = []
        let frames = GraphLayout.layout(
            nodes: input.graph.sizes, order: input.graph.order, edges: input.graph.edges, links: input.links,
            options: options
        ).frames
        let down = options.direction == .down
        let boxes = input.graph.options.boundaries.map { b in
            let topics = CGRect.enclosing(b.nodes.map { frames[$0]!.rect })
            let (x, y) = down ? (b.across, b.along) : (b.along, b.across)
            let rect = CGRect(
                x: topics.minX - x.before, y: topics.minY - y.before, width: topics.width + x.before + x.after,
                height: topics.height + y.before + y.after)
            return (topics: Set(b.nodes), rect: rect)
        }
        let isApart = boxes.enumerated().allSatisfy { i, b in
            frames.allSatisfy { b.topics.contains($0.key) || !$0.value.rect.intersects(b.rect) }
                && boxes[(i + 1)...].allSatisfy {
                    !$0.rect.intersects(b.rect) || $0.topics.isSubset(of: b.topics) || b.topics.isSubset(of: $0.topics)
                }
        }
        return (isApart, frames.filter { s.nodes[$0.key]?.frame.rect != $0.value.rect }.map { c.nodes[$0.key]!.text })
    }

    /// Boundaries round many others reach far past their topics: two of them in ranks with only
    /// another topic's rank between, and nothing in the way there, keep apart too.
    @Test(arguments: types) func boundariesRoundManyOthersKeepApart(_ type: DiagramType) {
        for count in [6, 9, 14] {
            let c = Self.farApart(type, count)
            let s = Base.scene(c)
            let depths = c.boundaries.prefix(2).map { s.nodes[$0.nodes[0]]!.frame.depth }
            #expect(depths[1] == depths[0] + 2 && s.boundaries.count == 2 * count + 2)
            let faults = Self.faults(s, c)
            #expect(faults.isEmpty, "\(type.rawValue), \(count) in each: \(faults)")
        }
    }

    /// Two boundaries round `count` topics each, every topic with a boundary of its own: the second's
    /// follow the first's two ranks later, and the topic between stands to the side, over many more.
    static func farApart(_ type: DiagramType, _ count: Int) -> Canvas {
        var c = Canvas(id: "c1", title: "Far", type: type, rootText: "Start")
        c = Base.edit(c) { e in
            // Under a title every topic is the title's own, linked to the one before it: on a class
            // diagram what is under a topic is a row of its box.
            let root = e.canvas.root
            let isTitle = DiagramCatalog.rootIsTitle(type)
            func add(_ parent: NodeID, _ text: String) -> NodeID {
                let id = try! e.addChild(of: isTitle ? root : parent, text: text)
                if isTitle && parent != root { e.connect(parent, to: id) }
                return id
            }
            let start = isTitle ? add(root, "First") : root
            let above = (0..<count).map { add(start, "Above \($0)") }
            let between = add(add(start, "Beside"), "Between")
            let below = (0..<count).map { add(between, "Below \($0)") }
            for i in 0..<(4 * count + 2) { _ = add(between, "Other \(i)") }
            for (a, b) in zip(above, below) { e.connect(a, to: b) }
            _ = try! e.addBoundary(around: above, title: "Above")
            _ = try! e.addBoundary(around: below, title: "Below")
            for id in above + below { _ = try! e.addBoundary(around: [id], title: "One") }
        }
        return c
    }

    /// 40 topics in boundaries four deep, three side by side in each: 60 flowcharts, whose ranks are
    /// the closest, and 15 of each other type.
    @Test(arguments: types) func aBoundaryRoundManyHoldsOnlyItsOwn(_ type: DiagramType) {
        var state: UInt64 = 409
        var wrong: [String] = []
        var most = 0
        let count = type == .flowchart ? 60 : 15
        for i in 0..<count {
            let c = Self.random(type, &state, topics: 40, parts: 3)
            let s = Base.scene(c)
            let faults = Self.faults(s, c)
            if !faults.isEmpty { wrong.append("\(i): \(faults)") }
            most = max(most, s.boundaries.map(\.level).max() ?? 0)
        }
        #expect(wrong.count == 0, "\(type.rawValue), \(wrong.count) of \(count), the first: \(wrong.first ?? "")")
        #expect(most >= 12, "\(most) inside one")
    }

    /// A diagram whose boundaries are apart already is laid out as it is without them. The starters
    /// are `BoundaryStarterTests`'s.
    @Test func whatIsApartStays() {
        for (name, c) in [
            ("architecture", TechSamples.architecture()), ("data flow", TechSamples.dfd()),
            ("threat model", TechSamples.threatModel()),
        ] {
            let without = Self.laidOutWithout(c)
            #expect(without.isApart && without.moved.isEmpty, "\(name): \(without)")
        }
        #expect(!Self.laidOutWithout(RouteSamples.zonedNetwork()).isApart, "this one isn't")
    }

    /// Two boundaries that share a topic, neither holding the other's, can't both be kept apart: the
    /// larger is, and nothing goes wrong.
    @Test func boundariesThatShareATopicAreLaidOut() {
        var c = RouteSamples.c4()
        c = Base.edit(c) { e in
            for names in [["API", "Database", "Mainframe"], ["API", "Mail system"]] {
                _ = try! e.addBoundary(around: names.map { Base.node(e.canvas, $0) }, title: names[1])
            }
        }
        let s = Base.scene(c)
        #expect(s.boundaries.count == 2)
        #expect(Self.faults(s, c).allSatisfy { $0.contains("Mail system") }, "\(Self.faults(s, c))")
    }
}
