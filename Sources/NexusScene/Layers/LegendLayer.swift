import CoreGraphics
import CoreText
import Foundation
import NexusCore
import NexusTheme
import QuartzCore

/// Draws the legend box in world coordinates, above the topics.
package final class LegendLayer: CALayer {
    package var legend: SceneLegend? {
        didSet { if legend != oldValue { refresh() } }
    }
    package var theme: Theme = .classic
    package var canvasColor = Theme.classic.canvas
    /// Selected from the keyboard or a click (M21): drawn with the selection ring.
    package var selected = false {
        didSet { if selected != oldValue { setNeedsDisplay() } }
    }

    package override init() {
        super.init()
        isOpaque = false
        needsDisplayOnBoundsChange = true
        actions = NodeLayer.noActions
    }

    package override init(layer: Any) { super.init(layer: layer) }
    package required init?(coder: NSCoder) { fatalError() }

    package func refresh() {
        isHidden = legend == nil
        if let l = legend { frame = l.rect }
        setNeedsDisplay()
    }

    package override func draw(in ctx: CGContext) {
        guard let l = legend else { return }
        if !contentsAreFlipped() {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        Self.draw(l, theme: theme, canvas: canvasColor, origin: l.rect.origin, in: ctx)
        if selected {
            let ring = Shapes.roundedRect(CGRect(origin: .zero, size: l.rect.size).insetBy(dx: 1.5, dy: 1.5), radius: 9)
            Shapes.stroke(ring, theme.ring.cgColor, width: 3, in: ctx)
        }
    }

    /// Draws into a flipped context, offset so `origin` is (0, 0).
    package static func draw(_ l: SceneLegend, theme: Theme, canvas: RGBA, origin: CGPoint, in ctx: CGContext) {
        let box = CGRect(origin: .zero, size: l.rect.size).insetBy(dx: 0.5, dy: 0.5)
        let path = Shapes.roundedRect(box, radius: 10)
        // An opaque card in the slide's (or canvas's) own colour: whatever passes under it
        // is covered, never drawn through the rows (D263).
        Shapes.fill(path, canvas.alpha(1).cgColor, in: ctx)
        Shapes.fill(path, theme.ink.alpha(0.06).cgColor, in: ctx)
        Shapes.stroke(path, theme.ink.alpha(0.22).cgColor, width: 1, in: ctx)
        let ink = TextColorValue.fixed(theme.ink.cgColor)
        let ink2 = TextColorValue.fixed(theme.ink2.cgColor)
        StyledText(Loc.t("Legend"), TextAttributes(font: SceneLegend.titleFont, color: ink))
            .draw(at: CGPoint(x: SceneLegend.padding, y: SceneLegend.padding + 2), in: ctx)
        for r in l.rows {
            let rr = r.rect.offsetBy(dx: -origin.x, dy: -origin.y)
            if let label = r.label {
                let s = StyledText(label, TextAttributes(font: SceneLegend.labelFont, color: ink))
                let pill = CGRect(x: rr.minX, y: rr.midY - 9, width: ceil(s.lineSize.width) + 16, height: 18)
                Shapes.fill(Shapes.roundedRect(pill, radius: 9), theme.ink.alpha(0.1).cgColor, in: ctx)
                s.draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 2), in: ctx)
                continue
            }
            var x = rr.minX
            if let m = r.marker {
                drawMarker(m, in: CGRect(x: x, y: rr.midY - 9, width: 18, height: 18), context: ctx)
                x += SceneLegend.glyph
            }
            StyledText(r.text, TextAttributes(font: SceneLegend.font, color: r.marker == nil ? ink2 : ink))
                .draw(at: CGPoint(x: x, y: rr.midY - 8), in: ctx)
        }
    }

    /// A marker as topics draw it: a coloured disc with its glyph. `flipped` says the
    /// context's y axis points down.
    package static func drawMarker(_ id: String, in r: CGRect, context ctx: CGContext, flipped: Bool = true) {
        if id.hasPrefix("priority-"), let n = Int(id.dropFirst(9)) {
            NodeLayer.drawPriority(n, in: r, context: ctx, flipped: flipped)
            return
        }
        let mk = MarkerLibrary.marker(id)
        Shapes.fill(Shapes.oval(in: r), RGBA(hex: mk?.color ?? "#8A8A96").cgColor, in: ctx)
        if let pie = mk?.pie {
            drawPie(pie, in: r, context: ctx)
            return
        }
        StyledText(
            mk?.glyph ?? "•",
            TextAttributes(font: Fonts.system(10.5, .bold), color: .system(.white), paragraph: .centered)
        ).draw(in: r.offsetBy(dx: 0, dy: 2), context: ctx, flipped: flipped)
    }
}

extension LegendLayer {
    /// The pie's radius and ring, as fractions of the marker's disc: the size of ◑.
    package static let pieRadius = 0.24
    package static let pieLine = 1.0 / 16

    /// A progress marker's pie, drawn like the ◑ glyph: a white ring, filled clockwise
    /// from twelve o'clock (D247). The context is flipped.
    package static func drawPie(_ fraction: Double, in r: CGRect, context ctx: CGContext) {
        let c = CGPoint(x: r.midX, y: r.midY)
        let radius = r.width * pieRadius
        let white = Graphics.platform.color(.white)
        let ring = Shapes.oval(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        Shapes.stroke(ring, white, width: r.width * pieLine, in: ctx)
        let wedge = CGMutablePath()
        wedge.move(to: c)
        wedge.addArc(
            center: c, radius: radius, startAngle: -.pi / 2, endAngle: (-90 + 360 * CGFloat(fraction)) * .pi / 180,
            clockwise: false)
        wedge.closeSubpath()
        Shapes.fill(wedge, white, in: ctx)
    }
}
