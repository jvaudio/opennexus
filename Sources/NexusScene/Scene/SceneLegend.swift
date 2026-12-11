import CoreGraphics
import Foundation
import NexusCore

extension MarkerLibrary {
    /// A marker's own name, shown in the legend unless the canvas describes it (M14).
    public static func name(_ id: String) -> String {
        if id.hasPrefix("priority-"), let n = Int(id.dropFirst(9)) { return Loc.f("Priority %lld", n) }
        switch id {
        case "progress-0": return Loc.t("Not started")
        case "progress-13": return Loc.t("One eighth done")
        case "progress-25": return Loc.t("Quarter done")
        case "progress-38": return Loc.t("Three eighths done")
        case "progress-50": return Loc.t("Half done")
        case "progress-63": return Loc.t("Five eighths done")
        case "progress-75": return Loc.t("Three quarters done")
        case "progress-88": return Loc.t("Seven eighths done")
        case "progress-100": return Loc.t("Done")
        case "flag-red": return Loc.t("Red flag")
        case "flag-orange": return Loc.t("Orange flag")
        case "flag-green": return Loc.t("Green flag")
        case "flag-blue": return Loc.t("Blue flag")
        case "star-gold": return Loc.t("Gold star")
        case "star-red": return Loc.t("Red star")
        case "star-blue": return Loc.t("Blue star")
        case "symbol-question": return Loc.t("Question")
        case "symbol-exclaim": return Loc.t("Important")
        case "symbol-check": return Loc.t("Yes")
        case "symbol-cross": return Loc.t("No")
        case "symbol-arrow": return Loc.t("Next")
        case "people-me": return Loc.t("Me")
        case "people-team": return Loc.t("Team")
        case "people-external": return Loc.t("External")
        default: return id
        }
    }

    /// Library order (priority, progress, flags, stars, symbols, people), then the rest.
    package static func order(_ ids: [String]) -> [String] {
        let all = groups.flatMap(\.markers).map(\.id)
        let known = all.filter(ids.contains)
        return known + ids.filter { !all.contains($0) }
    }
}

/// The legend as drawn (M14): a box beside the map, or where it was dragged.
public struct SceneLegend: Equatable {
    public struct Row: Equatable {
        /// A marker id, or nil for a label row.
        public var marker: String?
        public var label: String?
        /// The marker's description (its own name unless the canvas gives one).
        public var text: String
        /// World coordinates.
        public var rect: CGRect
    }
    public var rect: CGRect
    public var rows: [Row]
    /// No stored position: placed beside the map, and it follows the map's edge.
    public var automatic: Bool

    package static let padding: CGFloat = 12
    package static let titleHeight: CGFloat = 24
    package static let rowHeight: CGFloat = 22
    package static let glyph: CGFloat = 26
    package static var font: SceneFont { .system(12) }
    package static var titleFont: SceneFont { .system(12, .semibold) }
    package static var labelFont: SceneFont { .system(11, .medium) }

    /// Lays the legend out beside `content` (the rest of the scene), or at its position.
    /// `among` keeps only the markers and labels those topics carry, in the canvas
    /// legend's order and with its names, and leaves an empty legend empty (a slide's
    /// corner legend, D233).
    @MainActor
    package static func make(
        _ legend: Legend, canvas: NexusCore.Canvas, content: CGRect, among: Set<NodeID>? = nil
    ) -> SceneLegend {
        var used = canvas.legendContents
        if let among {
            let on = among.compactMap { canvas.nodes[$0] }
            let markers = Set(on.flatMap(\.markers))
            let labels = Set(on.flatMap(\.labels))
            used = (used.markers.filter(markers.contains), used.labels.filter(labels.contains))
        }
        var rows: [Row] = []
        for m in MarkerLibrary.order(used.markers) {
            rows.append(Row(marker: m, text: legend.markers[m] ?? MarkerLibrary.name(m), rect: .zero))
        }
        for l in used.labels { rows.append(Row(label: l, text: l, rect: .zero)) }
        if rows.isEmpty, among == nil { rows.append(Row(text: Loc.t("No markers or labels yet"), rect: .zero)) }
        func width(_ s: String, _ f: SceneFont) -> CGFloat { ceil(s.width(in: f)) }
        var w = max(140, width(Loc.t("Legend"), titleFont))
        for r in rows {
            w = max(
                w, r.label != nil ? width(r.text, labelFont) + 16 : (r.marker != nil ? glyph : 0) + width(r.text, font))
        }
        w += padding * 2
        let h = padding * 2 + titleHeight + CGFloat(rows.count) * rowHeight
        let auto = legend.position == nil
        let origin =
            legend.position.map { CGPoint(x: $0.x, y: $0.y) }
            ?? (content.isNull ? .zero : CGPoint(x: content.maxX + 48, y: content.minY))
        for i in rows.indices {
            rows[i].rect = CGRect(
                x: origin.x + padding, y: origin.y + padding + titleHeight + CGFloat(i) * rowHeight,
                width: w - padding * 2, height: rowHeight)
        }
        return SceneLegend(rect: CGRect(x: origin.x, y: origin.y, width: w, height: h), rows: rows, automatic: auto)
    }

    /// "Legend: Priority 1, Urgent. Red flag. Label Q4." for VoiceOver.
    public var spoken: String {
        let parts = rows.map { r -> String in
            if let l = r.label { return Loc.f("Label %@", l) }
            if let m = r.marker, r.text != MarkerLibrary.name(m) { return MarkerLibrary.name(m) + ", " + r.text }
            return r.text
        }
        return Loc.t("Legend") + ": " + parts.joined(separator: ". ") + "."
    }
}
