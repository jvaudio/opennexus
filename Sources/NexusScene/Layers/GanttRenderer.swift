import CoreGraphics
import Foundation
import NexusCore

/// Draws a `GanttLayout` into any context: the screen, a bitmap or a PDF page (D147).
public struct GanttRenderer {
    public struct Palette {
        package var background, header, grid, weekend, text, secondary, bar, barDone, progress, summary, milestone,
            arrow,
            violation, today, selection, late: CGColor

        public static var light: Palette {
            Palette(
                background: CGColor.calibratedWhite(1), header: CGColor.calibratedWhite(0.965),
                grid: CGColor.calibratedWhite(0.88),
                weekend: CGColor.calibratedWhite(0.95), text: CGColor.calibratedWhite(0.1),
                secondary: CGColor.calibratedWhite(0.38),
                bar: CGColor(srgbRed: 0.42, green: 0.62, blue: 0.9, alpha: 1),
                barDone: CGColor(srgbRed: 0.55, green: 0.75, blue: 0.6, alpha: 1),
                progress: CGColor(srgbRed: 0.12, green: 0.39, blue: 0.75, alpha: 1),
                summary: CGColor.calibratedWhite(0.25),
                milestone: CGColor(srgbRed: 0.85, green: 0.45, blue: 0.1, alpha: 1),
                arrow: CGColor.calibratedWhite(0.35),
                violation: CGColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1),
                today: CGColor(srgbRed: 0.85, green: 0.15, blue: 0.2, alpha: 1),
                selection: CGColor(srgbRed: 0.2, green: 0.5, blue: 0.95, alpha: 0.14),
                late: CGColor(srgbRed: 0.72, green: 0.1, blue: 0.1, alpha: 1))
        }

        public static var dark: Palette {
            Palette(
                background: CGColor.calibratedWhite(0.12), header: CGColor.calibratedWhite(0.16),
                grid: CGColor.calibratedWhite(0.26), weekend: CGColor.calibratedWhite(0.15),
                text: CGColor.calibratedWhite(0.93), secondary: CGColor.calibratedWhite(0.66),
                bar: CGColor(srgbRed: 0.33, green: 0.52, blue: 0.82, alpha: 1),
                barDone: CGColor(srgbRed: 0.35, green: 0.6, blue: 0.45, alpha: 1),
                progress: CGColor(srgbRed: 0.6, green: 0.78, blue: 1, alpha: 1), summary: CGColor.calibratedWhite(0.8),
                milestone: CGColor(srgbRed: 0.98, green: 0.6, blue: 0.25, alpha: 1),
                arrow: CGColor.calibratedWhite(0.7),
                violation: CGColor(srgbRed: 1, green: 0.4, blue: 0.4, alpha: 1),
                today: CGColor(srgbRed: 1, green: 0.35, blue: 0.4, alpha: 1),
                selection: CGColor(srgbRed: 0.35, green: 0.6, blue: 1, alpha: 0.22),
                late: CGColor(srgbRed: 1, green: 0.45, blue: 0.45, alpha: 1))
        }
    }

    public var layout: GanttLayout
    public var palette: Palette = .light
    public var selection: Set<NodeID> = []
    /// Bar colours by topic (the map's branch colours); others use the palette's bar.
    public var colors: [NodeID: CGColor] = [:]
    public var title: String?

    public init(layout: GanttLayout) { self.layout = layout }

    package static var font: SceneFont { .system(12) }
    package static var bold: SceneFont { .system(12, .semibold) }
    package static var small: SceneFont { .system(10.5) }

    /// Draws into a flipped context. `pin` keeps the header and table in view while
    /// scrolling (the visible rect's origin); `dirty` limits work.
    public func draw(in ctx: CGContext, dirty: CGRect, pin: CGPoint = .zero) {
        let L = layout
        let p = palette
        let size = L.size
        Shapes.fillRect(dirty, p.background, in: ctx)
        // Timeline: weekend shading, week lines, today.
        let first = max(0, Int(((dirty.minX - L.tableWidth) / L.dayWidth).rounded(.down)))
        let last = min(L.days, Int(((dirty.maxX - L.tableWidth) / L.dayWidth).rounded(.up)) + 1)
        if first < last {
            for i in first..<last {
                let d = L.origin.adding(days: i)
                let x = L.x(for: d)
                if !L.calendar.isWorking(d) || (L.scale != .day && d.weekday >= 6) {
                    Shapes.fillRect(
                        CGRect(x: x, y: dirty.minY, width: L.dayWidth, height: dirty.height), p.weekend, in: ctx)
                }
                if d.weekday == 1 || (L.scale == .month && d.components.day == 1) || L.scale == .day {
                    Shapes.fillRect(
                        CGRect(x: x, y: dirty.minY, width: 0.5, height: dirty.height),
                        d.weekday == 1 ? p.grid : p.grid.copy(alpha: 0.45)!, in: ctx)
                }
            }
        }
        // Rows: selection band, grid line, bars.
        for r in L.rows where r.frame.intersects(dirty) {
            if selection.contains(r.id) { Shapes.fillRect(r.frame, p.selection, in: ctx) }
            Shapes.fillRect(
                CGRect(x: 0, y: r.frame.maxY - 0.5, width: size.width, height: 0.5), p.grid.copy(alpha: 0.5)!, in: ctx)
            guard let b = r.bar else { continue }
            let base = colors[r.id] ?? p.bar
            switch r.kind {
            case .milestone:
                let path = CGMutablePath()
                path.move(to: CGPoint(x: b.midX, y: b.minY))
                path.addLine(to: CGPoint(x: b.maxX, y: b.midY))
                path.addLine(to: CGPoint(x: b.midX, y: b.maxY))
                path.addLine(to: CGPoint(x: b.minX, y: b.midY))
                path.closeSubpath()
                Shapes.fill(path, r.done ? p.barDone : p.milestone, in: ctx)
            case .summary:
                Shapes.fill(CGRect(x: b.minX, y: b.minY, width: b.width, height: 4), p.summary, in: ctx)
                for x in [b.minX, b.maxX - 4] {
                    let tip = CGMutablePath()
                    tip.move(to: CGPoint(x: x, y: b.minY))
                    tip.addLine(to: CGPoint(x: x + 4, y: b.minY))
                    tip.addLine(to: CGPoint(x: x + (x == b.minX ? 0 : 4), y: b.maxY + 2))
                    tip.closeSubpath()
                    Shapes.fill(tip, p.summary, in: ctx)
                }
            default:
                let rr = Shapes.roundedRect(b, radius: 4)
                Shapes.fill(rr, r.done ? p.barDone : base.copy(alpha: 0.45)!, in: ctx)
                if r.progress > 0 && !r.done {
                    ctx.saveGState()
                    Shapes.clip(to: rr, in: ctx)
                    Shapes.fillRect(
                        CGRect(x: b.minX, y: b.minY, width: b.width * CGFloat(r.progress) / 100, height: b.height),
                        base,
                        in: ctx)
                    ctx.restoreGState()
                }
                if r.late || r.inCycle {
                    Shapes.stroke(rr, r.inCycle ? p.violation : p.late, width: 1.5, in: ctx)
                }
                // The end dot (drag it onto another bar to link).
                if selection.contains(r.id) {
                    Shapes.fill(
                        Shapes.oval(in: CGRect(x: b.maxX + 3, y: b.midY - 3.5, width: 7, height: 7)), p.progress,
                        in: ctx)
                }
            }
        }
        // Dependency arrows.
        for a in L.arrows {
            let path = CGMutablePath()
            path.move(to: a.points[0])
            for q in a.points.dropFirst() { path.addLine(to: q) }
            Shapes.stroke(path, a.violated ? p.violation : p.arrow, width: 1.2, in: ctx)
            if let tip = a.points.last, let before = a.points.dropLast().last {
                let dir: CGFloat = tip.x >= before.x ? 1 : -1
                let head = CGMutablePath()
                head.move(to: tip)
                head.addLine(to: CGPoint(x: tip.x - 5 * dir, y: tip.y - 3.5))
                head.addLine(to: CGPoint(x: tip.x - 5 * dir, y: tip.y + 3.5))
                head.closeSubpath()
                Shapes.fill(head, a.violated ? p.violation : p.arrow, in: ctx)
            }
        }
        // Today.
        let tx = L.x(for: L.today) + L.dayWidth / 2
        if tx >= L.tableWidth {
            Shapes.fillRect(
                CGRect(x: tx - 0.75, y: GanttLayout.headerHeight, width: 1.5, height: size.height), p.today, in: ctx)
        }
        ctx.saveGState()
        drawHeader(top: pin.y, dirty: dirty, in: ctx)
        drawTable(left: pin.x, dirty: dirty, in: ctx)
        // The corner over both.
        Shapes.fillRect(
            CGRect(x: pin.x, y: pin.y, width: L.tableWidth, height: GanttLayout.headerHeight), p.header, in: ctx)
        var x = pin.x
        for col in L.columns {
            text(
                col.title, in: CGRect(x: x + 8, y: pin.y + 26, width: col.width - 16, height: 16), font: Self.bold,
                color: p.secondary, right: col.alignRight, ctx: ctx)
            x += col.width
        }
        if let title {
            text(
                title, in: CGRect(x: pin.x + 8, y: pin.y + 6, width: L.tableWidth - 16, height: 16), font: Self.bold,
                color: p.text, ctx: ctx)
        }
        Shapes.fillRect(
            CGRect(x: pin.x, y: pin.y + GanttLayout.headerHeight - 0.5, width: size.width, height: 0.5), p.grid, in: ctx
        )
        Shapes.fillRect(
            CGRect(x: pin.x + L.tableWidth - 0.5, y: pin.y, width: 0.5, height: size.height), p.grid, in: ctx)
        ctx.restoreGState()
    }

    private func drawHeader(top: CGFloat, dirty: CGRect, in ctx: CGContext) {
        let L = layout
        let p = palette
        Shapes.fillRect(
            CGRect(x: dirty.minX, y: top, width: dirty.width, height: GanttLayout.headerHeight), p.header, in: ctx)
        let first = max(0, Int(((dirty.minX - L.tableWidth) / L.dayWidth).rounded(.down)) - 31)
        let last = min(L.days, Int(((dirty.maxX - L.tableWidth) / L.dayWidth).rounded(.up)) + 1)
        guard first < last else { return }
        var month = Date.FormatStyle.dateTime.month(.wide).year()
        month.timeZone = TaskFormat.utc
        for i in first..<last {
            let d = L.origin.adding(days: i)
            let x = L.x(for: d)
            let c = d.components
            if c.day == 1 || i == first {
                text(
                    d.date(in: TaskFormat.utc).formatted(month),
                    in: CGRect(x: max(x, L.tableWidth) + 4, y: top + 5, width: 160, height: 16), font: Self.bold,
                    color: p.text, ctx: ctx)
                Shapes.fillRect(CGRect(x: x, y: top, width: 0.5, height: 22), p.grid, in: ctx)
            }
            switch L.scale {
            case .day:
                text(
                    "\(c.day)", in: CGRect(x: x, y: top + 27, width: L.dayWidth, height: 14), font: Self.small,
                    color: L.calendar.isWorking(d) ? p.secondary : p.secondary.copy(alpha: 0.5)!, center: true, ctx: ctx
                )
            case .week where d.weekday == 1:
                text(
                    "\(c.day)", in: CGRect(x: x + 2, y: top + 27, width: L.dayWidth * 7, height: 14),
                    font: Self.small, color: p.secondary, ctx: ctx)
            default: break
            }
        }
    }

    private func drawTable(left: CGFloat, dirty: CGRect, in ctx: CGContext) {
        let L = layout
        let p = palette
        Shapes.fillRect(
            CGRect(x: left, y: dirty.minY, width: L.tableWidth, height: dirty.height), p.background, in: ctx)
        for r in L.rows where r.frame.intersects(dirty) {
            if selection.contains(r.id) {
                Shapes.fillRect(
                    CGRect(x: left, y: r.frame.minY, width: L.tableWidth, height: r.frame.height), p.selection, in: ctx)
            }
            Shapes.fillRect(
                CGRect(x: left, y: r.frame.maxY - 0.5, width: L.tableWidth, height: 0.5), p.grid.copy(alpha: 0.5)!,
                in: ctx)
            var x = left
            for (i, col) in L.columns.enumerated() {
                var cell = CGRect(x: x + 8, y: r.frame.minY + 8, width: col.width - 16, height: 16)
                if i == 0 {
                    let indent = CGFloat(r.depth) * 14
                    if r.hasChildren {
                        text(
                            r.collapsed ? "▸" : "▾",
                            in: CGRect(x: cell.minX + indent, y: cell.minY, width: 12, height: 16),
                            font: Self.small, color: p.secondary, ctx: ctx)
                    }
                    cell.origin.x += indent + 14
                    cell.size.width -= indent + 14
                }
                let color = i == 3 && r.late ? p.late : i == 0 ? p.text : p.secondary
                text(
                    r.cells[i], in: cell, font: i == 0 && r.kind == .summary ? Self.bold : Self.font, color: color,
                    right: col.alignRight, strike: i == 0 && r.done, ctx: ctx)
                x += col.width
            }
        }
    }

    private func text(
        _ s: String, in rect: CGRect, font: SceneFont, color: CGColor, right: Bool = false, center: Bool = false,
        strike: Bool = false, ctx: CGContext
    ) {
        guard !s.isEmpty else { return }
        let para = TextParagraph(alignment: right ? .right : center ? .center : .left, lineBreak: .truncateTail)
        StyledText(s, TextAttributes(font: font, color: .fixed(color), paragraph: para, strikethrough: strike))
            .draw(with: rect, options: [.lineFragmentOrigin, .truncatesLastLine], in: ctx)
    }
}
