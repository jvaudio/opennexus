import CoreGraphics
import Foundation
import NexusCore

/// The Gantt's geometry: a table of tasks on the left and a timeline on the right, in
/// points, top-left origin. Pure, so the view, the exports and the tests share it (D147).
public struct GanttLayout {
    public enum Kind: Equatable, Sendable { case task, milestone, summary, undated }

    public struct Row: Equatable {
        public var id: NodeID
        public var depth: Int
        public var kind: Kind
        public var hasChildren: Bool
        public var collapsed: Bool
        /// The row's band.
        public var frame: CGRect
        /// The bar (or the milestone's diamond box), in timeline coordinates.
        public var bar: CGRect?
        public var progress: Int
        public var done: Bool
        public var late: Bool
        /// Part of a dependency loop.
        public var inCycle: Bool
        public var cells: [String]
    }

    public struct Arrow: Equatable {
        public var from: NodeID
        public var to: NodeID
        public var points: [CGPoint]
        /// The successor starts or finishes before the dependency allows.
        public var violated: Bool
    }

    public struct Column: Equatable {
        public var title: String
        public var width: CGFloat
        public var alignRight: Bool
    }

    public static let rowHeight: CGFloat = 30
    public static let headerHeight: CGFloat = 46
    public static let barHeight: CGFloat = 16
    /// Room under the last row (the status pill sits there on screen).
    public static let bottomPad: CGFloat = 64

    public static var columns: [Column] {
        [
            Column(title: Loc.t("Task"), width: 230, alignRight: false),
            Column(title: Loc.t("Owner"), width: 96, alignRight: false),
            Column(title: Loc.t("Start"), width: 70, alignRight: false),
            Column(title: Loc.t("Due"), width: 70, alignRight: false),
            Column(title: Loc.t("Days"), width: 44, alignRight: true),
            Column(title: "%", width: 44, alignRight: true),
        ]
    }

    public let schedule: TaskSchedule
    public let columns: [Column]
    public let tableWidth: CGFloat
    public let rows: [Row]
    public let arrows: [Arrow]
    /// First day drawn on the timeline (a Monday).
    public let origin: TaskDate
    public let days: Int
    public let dayWidth: CGFloat
    public let today: TaskDate
    public let scale: GanttScale
    public let calendar: WorkCalendar

    public var size: CGSize {
        CGSize(
            width: tableWidth + CGFloat(days) * dayWidth,
            height: Self.headerHeight + CGFloat(rows.count) * Self.rowHeight + Self.bottomPad)
    }

    public init(
        canvas c: Canvas, collapsed: Set<NodeID> = [], scale: GanttScale = .day, today: TaskDate,
        only: Set<NodeID>? = nil
    ) {
        let s = TaskSchedule(c)
        schedule = s
        self.today = today
        self.scale = scale
        calendar = s.calendar
        dayWidth = scale.dayWidth
        columns = Self.columns
        tableWidth = columns.reduce(0) { $0 + $1.width }
        // The span: every bar plus today, padded, from a Monday.
        let lo = min(s.range?.start ?? today, today).adding(days: -7)
        let hi = max(s.range?.finish ?? today.adding(days: 21), today).adding(days: scale == .month ? 60 : 21)
        origin = lo.adding(days: -(lo.weekday - 1))
        days = hi.day - origin.day + 1
        var out: [Row] = []
        let visible = s.visibleRows(collapsed: collapsed).filter { only?.contains($0.id) ?? true }
        let origin = origin
        let dayWidth = dayWidth
        let tableWidth = tableWidth
        func x(_ d: TaskDate) -> CGFloat { tableWidth + CGFloat(d.day - origin.day) * dayWidth }
        for (i, r) in visible.enumerated() {
            let y = Self.headerHeight + CGFloat(i) * Self.rowHeight
            let frame = CGRect(x: 0, y: y, width: tableWidth + CGFloat(days) * dayWidth, height: Self.rowHeight)
            let n = c.nodes[r.id]
            let span = s.displaySpan(r.id)
            let kind: Kind =
                r.isSummary ? .summary : span == nil ? .undated : span!.milestone ? .milestone : .task
            var bar: CGRect?
            if let span {
                let mid = y + Self.rowHeight / 2
                switch kind {
                case .milestone:
                    let cx = x(span.finish) + dayWidth / 2
                    bar = CGRect(x: cx - 8, y: mid - 8, width: 16, height: 16)
                case .summary:
                    bar = CGRect(
                        x: x(span.start), y: mid - 4, width: x(span.finish.adding(days: 1)) - x(span.start), height: 8)
                default:
                    bar = CGRect(
                        x: x(span.start), y: mid - Self.barHeight / 2,
                        width: max(dayWidth, x(span.finish.adding(days: 1)) - x(span.start)), height: Self.barHeight)
                }
            }
            let t = n?.todo
            let late = t.map { !$0.done } == true && (span?.finish).map { $0 < today } == true && kind != .summary
            let progress = r.isSummary ? Self.summaryProgress(r.id, c, s) : c.progress(of: r.id)
            var cells = [n?.text ?? "", t?.owner ?? ""]
            cells.append(span.map { TaskFormat.day($0.start, today: today) } ?? "")
            cells.append(span.map { TaskFormat.day($0.finish, today: today) } ?? "")
            cells.append(span.map { $0.milestone ? "◆" : "\($0.workingDays)" } ?? "")
            cells.append(t != nil || span != nil ? "\(progress)%" : "")
            out.append(
                Row(
                    id: r.id, depth: r.depth, kind: kind, hasChildren: r.hasChildren,
                    collapsed: collapsed.contains(r.id), frame: frame, bar: bar, progress: progress,
                    done: t?.done == true, late: late, inCycle: s.cycle.contains(r.id), cells: cells))
        }
        rows = out
        // Dependency arrows between drawn bars, from the side the kind names.
        let byID = Dictionary(uniqueKeysWithValues: out.map { ($0.id, $0) })
        var arrows: [Arrow] = []
        for e in s.edges {
            guard let a = byID[e.from]?.bar, let b = byID[e.to]?.bar else { continue }
            let fromEnd = e.type == .finishToStart || e.type == .finishToFinish
            let toStart = e.type == .finishToStart || e.type == .startToStart
            let p0 = CGPoint(x: fromEnd ? a.maxX : a.minX, y: a.midY)
            let p1 = CGPoint(x: toStart ? b.minX : b.maxX, y: b.midY)
            let out0: CGFloat = fromEnd ? 8 : -8
            let in1: CGFloat = toStart ? -8 : 8
            var pts = [p0, CGPoint(x: p0.x + out0, y: p0.y)]
            if (toStart && p0.x + out0 <= p1.x + in1) || (!toStart && p0.x + out0 >= p1.x + in1) {
                pts.append(CGPoint(x: p0.x + out0, y: p1.y))
            } else {
                let between = b.midY > a.midY ? b.midY - Self.rowHeight / 2 : b.midY + Self.rowHeight / 2
                pts += [
                    CGPoint(x: p0.x + out0, y: between), CGPoint(x: p1.x + in1, y: between),
                    CGPoint(x: p1.x + in1, y: p1.y),
                ]
            }
            pts.append(p1)
            arrows.append(Arrow(from: e.from, to: e.to, points: pts, violated: s.violations.contains(e)))
        }
        self.arrows = arrows
    }

    package static func summaryProgress(_ id: NodeID, _ c: Canvas, _ s: TaskSchedule) -> Int {
        // Weighted by working days over the tasks below.
        var total = 0
        var done = 0
        for top in [id] {
            c.walk(from: top) { d, n, depth in
                guard depth > 0, n.todo != nil else { return }
                let w = max(1, s.spans[d]?.workingDays ?? 1)
                total += w
                done += w * c.progress(of: d)
            }
        }
        return total == 0 ? 0 : done / total
    }

    public func x(for d: TaskDate) -> CGFloat { tableWidth + CGFloat(d.day - origin.day) * dayWidth }

    /// The day under a timeline x.
    public func date(atX x: CGFloat) -> TaskDate {
        origin.adding(days: Int(((x - tableWidth) / dayWidth).rounded(.down)))
    }

    public func row(atY y: CGFloat) -> Row? {
        let i = Int(((y - Self.headerHeight) / Self.rowHeight).rounded(.down))
        return rows.indices.contains(i) && y >= Self.headerHeight ? rows[i] : nil
    }
}
