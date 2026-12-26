import CoreGraphics
import CoreText
import Foundation
import NexusCore
import NexusLayout
import NexusTheme
@preconcurrency import QuartzCore

/// Boundary outlines (FMT-2: 9 shapes).
package enum BoundaryShapes {
    /// `radius` rounds the default (rounded) shape.
    package static func path(_ shape: String, in r: CGRect, radius: CGFloat = 14) -> CGPath {
        switch shape {
        case "rectangle", "corners":
            if shape == "corners" {
                let p = CGMutablePath()
                let k = min(18, r.width / 4, r.height / 4)
                for (o, dx, dy) in [
                    (CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                    (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0), (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0),
                ] {
                    p.move(to: CGPoint(x: o.x + k * dx, y: o.y))
                    p.addLine(to: o)
                    p.addLine(to: CGPoint(x: o.x, y: o.y + k * dy))
                }
                return p
            }
            return CGPath(rect: r, transform: nil)
        case "stadium":
            let k = min(r.width, r.height) / 2
            return CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)
        case "ellipse":
            return CGPath(ellipseIn: r.insetBy(dx: -r.width * 0.06, dy: -r.height * 0.1), transform: nil)
        case "wave":
            let p = CGMutablePath()
            let amp: CGFloat = 5
            let n = max(2, Int(r.width / 48))
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            for i in 0..<n {
                let x0 = r.minX + r.width * CGFloat(i) / CGFloat(n)
                let x1 = r.minX + r.width * CGFloat(i + 1) / CGFloat(n)
                p.addQuadCurve(
                    to: CGPoint(x: x1, y: r.minY),
                    control: CGPoint(x: (x0 + x1) / 2, y: r.minY + (i % 2 == 0 ? -amp : amp) * 2))
            }
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            for i in (0..<n).reversed() {
                let x0 = r.minX + r.width * CGFloat(i + 1) / CGFloat(n)
                let x1 = r.minX + r.width * CGFloat(i) / CGFloat(n)
                p.addQuadCurve(
                    to: CGPoint(x: x1, y: r.maxY),
                    control: CGPoint(x: (x0 + x1) / 2, y: r.maxY + (i % 2 == 0 ? amp : -amp) * 2))
            }
            p.closeSubpath()
            return p
        case "scallop":
            let p = CGMutablePath()
            let bump: CGFloat = 16
            let nx = max(2, Int(r.width / bump))
            let ny = max(2, Int(r.height / bump))
            let sx = r.width / CGFloat(nx)
            let sy = r.height / CGFloat(ny)
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            for i in 0..<nx {
                p.addQuadCurve(
                    to: CGPoint(x: r.minX + sx * CGFloat(i + 1), y: r.minY),
                    control: CGPoint(x: r.minX + sx * (CGFloat(i) + 0.5), y: r.minY - 7))
            }
            for i in 0..<ny {
                p.addQuadCurve(
                    to: CGPoint(x: r.maxX, y: r.minY + sy * CGFloat(i + 1)),
                    control: CGPoint(x: r.maxX + 7, y: r.minY + sy * (CGFloat(i) + 0.5)))
            }
            for i in 0..<nx {
                p.addQuadCurve(
                    to: CGPoint(x: r.maxX - sx * CGFloat(i + 1), y: r.maxY),
                    control: CGPoint(x: r.maxX - sx * (CGFloat(i) + 0.5), y: r.maxY + 7))
            }
            for i in 0..<ny {
                p.addQuadCurve(
                    to: CGPoint(x: r.minX, y: r.maxY - sy * CGFloat(i + 1)),
                    control: CGPoint(x: r.minX - 7, y: r.maxY - sy * (CGFloat(i) + 0.5)))
            }
            p.closeSubpath()
            return p
        case "polygon":
            let k = min(22, r.width / 6)
            let p = CGMutablePath()
            p.addLines(between: [
                CGPoint(x: r.minX + k, y: r.minY), CGPoint(x: r.maxX - k, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
                CGPoint(x: r.maxX - k, y: r.maxY), CGPoint(x: r.minX + k, y: r.maxY), CGPoint(x: r.minX, y: r.midY),
            ])
            p.closeSubpath()
            return p
        default:  // rounded, dashed
            let k = min(radius, r.width / 2, r.height / 2)
            return CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil)
        }
    }

    /// Diagonal hatching for medium and low trust (never colour alone).
    package static func hatch(in r: CGRect, dense: Bool) -> CGPath {
        let p = CGMutablePath()
        let step: CGFloat = dense ? 7 : 12
        var x = r.minX - r.height
        while x < r.maxX {
            p.move(to: CGPoint(x: x, y: r.maxY))
            p.addLine(to: CGPoint(x: x + r.height, y: r.minY))
            x += step
        }
        return p
    }
}

/// One relationship: line, caps, label chip, selection halo.
package final class RelationshipLayer: CALayer {
    package let halo = CAShapeLayer()
    package let line = CAShapeLayer()
    package let startCap = CAShapeLayer()
    package let endCap = CAShapeLayer()
    package let labelBack = CAShapeLayer()
    package let label = TextLayer()
    package let flag = CAShapeLayer()
    package let flagText = TextLayer()
    /// Where the label is, or would be: its editor opens there.
    package var labelRect: CGRect = .zero
    /// A label is drawn there, so a click on it is on the line.
    package var hasLabel = false
    package var hitPath: CGPath?

    /// How far `p` is from the line's label or the line, whichever is nearer; nil when a click
    /// there isn't on either.
    package func distance(to p: CGPoint) -> CGFloat? {
        if hasLabel, labelRect.contains(p) { return 0 }
        guard let hitPath, hitPath.contains(p), let path = line.path else { return nil }
        return RelationshipGeometry.distance(from: p, to: path)
    }

    /// The same for a finger, which is on the line or its label anywhere within `slop` of it.
    package func distance(to p: CGPoint, slop: CGFloat) -> CGFloat? {
        guard let path = line.path else { return nil }
        var best = CGFloat.infinity
        if hasLabel {
            let r = labelRect
            best = hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
        }
        if path.boundingBoxOfPath.insetBy(dx: -slop, dy: -slop).contains(p) {
            best = min(best, RelationshipGeometry.distance(from: p, to: path))
        }
        return best <= slop ? best : nil
    }

    package override init() {
        super.init()
        for l in [halo, line, startCap, endCap, labelBack] as [CAShapeLayer] {
            l.fillColor = nil
            l.lineCap = .round
            l.lineJoin = .round
            l.actions = NodeLayer.noActions
            addSublayer(l)
        }
        label.actions = NodeLayer.noActions
        addSublayer(label)
        for l in [flag, flagText] as [CALayer] {
            l.actions = NodeLayer.noActions
            l.isHidden = true
            addSublayer(l)
        }
        actions = NodeLayer.noActions
    }

    package override init(layer: Any) { super.init(layer: layer) }
    package required init?(coder: NSCoder) { fatalError() }
}

/// Owns and updates every element layer on the canvas.
@MainActor
package final class ElementRenderer {
    /// Settings › Appearance › Glow trail on new edges, and Flow dots in Present mode.
    package var glowTrail = true
    package var flowDots = true
    package let zonesLayer = CALayer()
    package let boundariesLayer = CALayer()
    package let summariesLayer = CALayer()
    package let relationshipsLayer = CALayer()
    /// Boundary titles that can't get out from under lines, over them on a backing (D913).
    package let titlesLayer = CALayer()
    /// What an export draws behind the canvas, where that isn't the canvas's own colour.
    package var backdrop: RGBA?
    package let pointersLayer = CALayer()
    package let overlayLayer = CALayer()

    package private(set) var relLayers: [String: RelationshipLayer] = [:]

    /// Present's flow slides draw their relationship on (M42), as a new one does.
    package func drawOn(relationship id: String, at begin: CFTimeInterval) {
        guard let l = relLayers[id]?.line else { return }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.beginTime = begin
        draw.fillMode = .backwards
        draw.duration = Motion.connectDraw
        draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
        l.add(draw, forKey: "present.draw")
    }
    private var flaggedFlows = Set<String>()
    private var boundaryLayers: [String: CALayer] = [:]
    private var titleLayers: [String: CALayer] = [:]
    private var boundaryTitles: [String: BoundaryTitle] = [:]
    private var summaryLayers: [String: CAShapeLayer] = [:]
    private var zoneLayers: [String: CALayer] = [:]
    private var pointerLayers: [String: CAShapeLayer] = [:]
    private var hintLayers: [RelationshipEnd: CALayer] = [:]
    private let preview = CAShapeLayer()
    private let guides = CAShapeLayer()
    private let guideLabel = TextLayer()
    private var scene = Scene()
    /// The element whose text the editor overlay is drawing (its own text hides).
    package var editingElement: ElementRef?
    /// Zones selected with the selected one (D228), drawn selected too.
    package var selectedZones: Set<String> = []
    package var textScale: CGFloat = 2
    private var drawnRelationships = Set<String>()

    package init() {
        for l in [
            zonesLayer, boundariesLayer, summariesLayer, relationshipsLayer, titlesLayer, pointersLayer, overlayLayer,
        ] {
            l.actions = NodeLayer.noActions
        }
        preview.fillColor = nil
        preview.lineDashPattern = [5, 4]
        preview.lineWidth = 2
        preview.actions = NodeLayer.noActions
        overlayLayer.addSublayer(preview)
        guides.fillColor = nil
        guides.lineDashPattern = [4, 3]
        guides.lineWidth = 1
        guides.strokeColor = RGBA(hex: "#E2408C").cgColor
        guides.actions = NodeLayer.noActions
        overlayLayer.addSublayer(guides)
        guideLabel.actions = NodeLayer.noActions
        overlayLayer.addSublayer(guideLabel)
    }

    // MARK: Sync

    package func update(
        scene: Scene, selected: ElementRef?, connect: ConnectState?, frame: (NodeID) -> CGRect?,
        animated: Bool
    ) {
        self.scene = scene
        let theme = scene.theme
        syncZones(scene, selected: selected)
        syncBoundaries(scene, selected: selected)
        syncSummaries(scene, selected: selected)
        syncRelationships(scene, selected: selected, frame: frame, animated: animated)
        syncPointers(scene, frame: frame)
        syncConnect(connect, theme: theme, frame: frame)
    }

    /// Per-frame geometry for things tied to animated topic frames.
    package func updateGeometry(selected: ElementRef?, connect: ConnectState?, frame: (NodeID) -> CGRect?) {
        let frames = scene.topicFrames
        for r in scene.relationships {
            guard let l = relLayers[r.relationship.id], let a = rect(r.relationship.from, frame),
                let b = rect(r.relationship.to, frame)
            else { continue }
            layoutRelationship(l, r, a, b, selected: selected == .relationship(r.relationship.id), frames: frames)
        }
        syncPointers(scene, frame: frame)
        layoutConnect(connect, frame: frame)
    }

    private func syncZones(_ scene: Scene, selected: ElementRef?) {
        var seen = Set<String>()
        for (i, z) in scene.zones.enumerated() {
            seen.insert(z.zone.id)
            let l = zoneLayers[z.zone.id] ?? makeGroup(in: zonesLayer) { zoneLayers[z.zone.id] = $0 }
            l.zPosition = CGFloat(i)
            let shape = l.sublayers![0] as! CAShapeLayer
            let title = l.sublayers![1] as! TextLayer
            let rect = z.rect
            let radius: CGFloat = z.zone.frame == "square" ? 2 : 14
            shape.path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            shape.fillColor = z.color.alpha(0.06).cgColor
            let on = selected == .zone(z.zone.id) || selectedZones.contains(z.zone.id)
            shape.strokeColor = (on ? scene.theme.ring : z.color.alpha(0.6)).cgColor
            shape.lineWidth = on ? 2.5 : 1.5
            shape.lineDashPattern = z.zone.frame == "dashed" ? [5, 4] : nil
            let caret = z.zone.collapsed ? "▸" : "▾"
            var t = "\(caret) \(z.zone.title)"
            let detail =
                z.zone.collapsed
                ? " · " + Loc.f("%lld hidden", z.hidden) : z.zone.autoResize ? " · " + Loc.t("auto-size") : ""
            let s = NSMutableAttributedString(
                t, TextAttributes(font: Fonts.system(13, .semibold), color: .fixed(z.color.cgColor)))
            s.append(
                StyledText(detail, TextAttributes(font: Fonts.system(13), color: .fixed(z.color.alpha(0.7).cgColor))))
            t = s.string
            title.attributed = s
            title.contentsScale = textScale
            title.frame = CGRect(x: rect.minX + 14, y: rect.minY + 10, width: max(10, rect.width - 28), height: 20)
        }
        for (id, l) in zoneLayers where !seen.contains(id) {
            l.removeFromSuperlayer()
            zoneLayers[id] = nil
        }
    }

    private func makeGroup(in parent: CALayer, _ store: (CALayer) -> Void) -> CALayer {
        let g = CALayer()
        g.actions = NodeLayer.noActions
        let shape = CAShapeLayer()
        shape.actions = NodeLayer.noActions
        g.addSublayer(shape)
        let title = TextLayer()
        title.actions = NodeLayer.noActions
        g.addSublayer(title)
        let hatch = CAShapeLayer()
        hatch.actions = NodeLayer.noActions
        hatch.fillColor = nil
        g.addSublayer(hatch)
        parent.addSublayer(g)
        store(g)
        return g
    }

    private func syncBoundaries(_ scene: Scene, selected: ElementRef?) {
        var seen = Set<String>()
        var backed = Set<String>()
        boundaryTitles = scene.boundaryTitles()
        for b in scene.boundaries {
            seen.insert(b.boundary.id)
            let g =
                boundaryLayers[b.boundary.id] ?? makeGroup(in: boundariesLayer) { boundaryLayers[b.boundary.id] = $0 }
            let shape = g.sublayers![0] as! CAShapeLayer
            let title = g.sublayers![1] as! TextLayer
            let hatch = g.sublayers![2] as! CAShapeLayer
            let bd = b.boundary
            let path = BoundaryShapes.path(bd.shape, in: b.rect, radius: CGFloat(bd.drawnCornerRadius))
            shape.path = path
            let on = selected == .boundary(bd.id)
            shape.fillColor = bd.shape == "corners" ? nil : b.color.alpha(bd.drawnFillOpacity).cgColor
            shape.strokeColor = (on ? scene.theme.ring : b.color).cgColor
            let width = CGFloat(bd.drawnWidth)
            shape.lineWidth = on ? width + 1.5 : width
            let dash = bd.drawnDash
            shape.lineDashPattern =
                switch dash {
                case "dashed": [6, 4]
                case "fine": [3, 3]
                case "dotted": [1.5, 3.5]
                default: nil
                }
            shape.lineCap = dash == "dotted" ? .round : .butt
            // Trust level adds a pattern: high = none, medium = hatch, low = dense hatch.
            if let level = b.hatchLevel {
                hatch.isHidden = false
                hatch.path = BoundaryShapes.hatch(in: b.rect, dense: level == "low")
                hatch.strokeColor = b.color.alpha(0.18).cgColor
                hatch.lineWidth = 1
                let mask = CAShapeLayer()
                mask.path = path
                hatch.mask = mask
            } else {
                hatch.isHidden = true
            }
            let (text, technical) = b.title
            title.isHidden = text.isEmpty
            title.attributed = StyledText(
                text,
                TextAttributes(
                    font: SceneBoundary.titleFont(technical: technical), color: .fixed(b.color.cgColor),
                    kern: technical ? 1.2 : nil))
            title.contentsScale = textScale
            title.frame = CGRect(x: b.rect.minX + 12, y: b.rect.minY + 6, width: max(10, b.rect.width - 24), height: 16)
            guard let place = boundaryTitles[bd.id] else { continue }
            if place.isBacked {
                // Drawn over the lines instead, with the canvas's colour behind it.
                title.isHidden = true
                let over = titleLayers[bd.id] ?? makeGroup(in: titlesLayer) { titleLayers[bd.id] = $0 }
                let back = over.sublayers![0] as! CAShapeLayer
                back.path = CGPath(
                    roundedRect: place.backing, cornerWidth: BoundaryTitle.cornerRadius,
                    cornerHeight: BoundaryTitle.cornerRadius, transform: nil)
                back.fillColor = (backdrop ?? scene.canvasColor).cgColor
                let copy = over.sublayers![1] as! TextLayer
                copy.attributed = title.attributed
                copy.contentsScale = textScale
                // A point more than the text is wide: narrower and it would wrap.
                copy.frame = CGRect(
                    x: place.rect.minX, y: place.rect.minY, width: place.rect.width + 1, height: place.rect.height)
                over.mask = place.outsideLabels.map {
                    let mask = CAShapeLayer()
                    mask.path = $0
                    return mask
                }
                backed.insert(bd.id)
            } else if place.rect.minX != title.frame.minX {
                title.frame.origin.x = place.rect.minX
                title.frame.size.width = max(10, b.rect.maxX - 12 - place.rect.minX)
            }
        }
        for (id, l) in boundaryLayers where !seen.contains(id) {
            l.removeFromSuperlayer()
            boundaryLayers[id] = nil
        }
        for (id, l) in titleLayers where !backed.contains(id) {
            l.removeFromSuperlayer()
            titleLayers[id] = nil
        }
    }

    private func syncSummaries(_ scene: Scene, selected: ElementRef?) {
        var seen = Set<String>()
        for s in scene.summaries {
            seen.insert(s.summary.id)
            let l =
                summaryLayers[s.summary.id]
                ?? {
                    let c = CAShapeLayer()
                    c.fillColor = nil
                    c.lineCap = .round
                    c.lineJoin = .round
                    c.actions = NodeLayer.noActions
                    summariesLayer.addSublayer(c)
                    summaryLayers[s.summary.id] = c
                    return c
                }()
            l.path = Self.bracket(s.bracket, side: s.side, shape: s.summary.bracket)
            let on = selected == .summary(s.summary.id)
            l.strokeColor = (on ? scene.theme.ring : s.color).cgColor
            l.lineWidth = on ? s.summary.width + 1.5 : s.summary.width
        }
        for (id, l) in summaryLayers where !seen.contains(id) {
            l.removeFromSuperlayer()
            summaryLayers[id] = nil
        }
    }

    /// A curly brace opening toward the range.
    /// The summary bracket in `r`, opening toward the range. Built in (along, across)
    /// terms: along runs the length of the range, across from the range (0) to the topic.
    package static func bracket(_ r: CGRect, side: Side, shape: String = "curly") -> CGPath {
        let down = side == .down
        let length = down ? r.width : r.height
        let depth = down ? r.height : r.width
        func pt(_ along: CGFloat, _ across: CGFloat) -> CGPoint {
            switch side {
            case .down: CGPoint(x: r.minX + along, y: r.minY + across)
            case .left: CGPoint(x: r.maxX - across, y: r.minY + along)
            default: CGPoint(x: r.minX + across, y: r.minY + along)
            }
        }
        let mid = depth / 2
        let half = length / 2
        let p = CGMutablePath()
        switch shape {
        case "square":
            p.move(to: pt(0, 0))
            p.addLine(to: pt(0, mid))
            p.addLine(to: pt(length, mid))
            p.addLine(to: pt(length, 0))
            p.move(to: pt(half, mid))
            p.addLine(to: pt(half, depth))
        case "round":
            p.move(to: pt(0, 0))
            p.addQuadCurve(to: pt(length, 0), control: pt(half, depth * 2))
        case "line":
            p.move(to: pt(0, mid))
            p.addLine(to: pt(length, mid))
            p.move(to: pt(half, mid))
            p.addLine(to: pt(half, depth))
        default:  // curly
            let k = min(depth, 10, length / 4)
            p.move(to: pt(0, 0))
            p.addQuadCurve(to: pt(k, mid), control: pt(0, mid))
            p.addLine(to: pt(half - k, mid))
            p.addQuadCurve(to: pt(half, depth), control: pt(half, mid))
            p.addQuadCurve(to: pt(half + k, mid), control: pt(half, mid))
            p.addLine(to: pt(length - k, mid))
            p.addQuadCurve(to: pt(length, 0), control: pt(length, mid))
        }
        return p
    }

    private func syncRelationships(_ scene: Scene, selected: ElementRef?, frame: (NodeID) -> CGRect?, animated: Bool) {
        var seen = Set<String>()
        let frames = self.scene.topicFrames
        for r in scene.relationships {
            let id = r.relationship.id
            seen.insert(id)
            let isNew = relLayers[id] == nil
            let l =
                relLayers[id]
                ?? {
                    let n = RelationshipLayer()
                    relationshipsLayer.addSublayer(n)
                    relLayers[id] = n
                    return n
                }()
            guard let a = rect(r.relationship.from, frame), let b = rect(r.relationship.to, frame) else { continue }
            layoutRelationship(l, r, a, b, selected: selected == .relationship(id), frames: frames)
            if isNew && animated && !drawnRelationships.contains(id) {
                // The edge draws on from source to target, with a brief glow trail.
                let draw = CABasicAnimation(keyPath: "strokeEnd")
                draw.fromValue = 0
                draw.toValue = 1
                draw.duration = Motion.connectDraw
                draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
                l.line.add(draw, forKey: "draw")
            }
            if isNew && animated && !drawnRelationships.contains(id) && glowTrail {
                l.line.shadowColor = r.color.cgColor
                l.line.shadowRadius = 5
                l.line.shadowOffset = .zero
                let glow = CABasicAnimation(keyPath: "shadowOpacity")
                glow.fromValue = 0.9
                glow.toValue = 0
                glow.duration = Motion.connectDraw
                l.line.add(glow, forKey: "glow")
            }
            drawnRelationships.insert(id)
            // A newly broken rule shakes its flow once (artboard 20).
            if r.flagged && !flaggedFlows.contains(id) && animated {
                let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
                shake.values = [0, -7, 7, -5, 5, -2, 0]
                shake.duration = Motion.errorShake
                l.add(shake, forKey: "shake")
            }
        }
        flaggedFlows = Set(scene.relationships.filter(\.flagged).map(\.relationship.id))
        for (id, l) in relLayers where !seen.contains(id) {
            l.removeFromSuperlayer()
            relLayers[id] = nil
        }
    }

    private func layoutRelationship(
        _ l: RelationshipLayer, _ r: SceneRelationship, _ a: CGRect, _ b: CGRect,
        selected: Bool, frames: [CGRect]
    ) {
        let rel = r.relationship
        let g = scene.geometry(of: r, from: a, to: b, frames: frames)
        let w = CGFloat(rel.width) * (r.glow ? 2 : 1)
        l.opacity = Float(r.opacity)
        l.line.path = g.path
        l.line.strokeColor = (r.glow ? scene.theme.ai : r.color).cgColor
        l.line.lineWidth = w
        if r.glow {
            l.line.shadowColor = scene.theme.ai.cgColor
            l.line.shadowOpacity = 0.9
            l.line.shadowRadius = 6
            l.line.shadowOffset = .zero
        } else if l.line.animation(forKey: "glow") == nil {
            l.line.shadowOpacity = 0
        }
        l.line.lineDashPattern =
            switch rel.dash {
            case "dashed": [NSNumber(value: Double(w) * 3), NSNumber(value: Double(w) * 2.5)]
            case "dotted": [0.01, NSNumber(value: Double(w) * 2.4)]
            default: nil
            }
        // Present's step flow: dots travel along it.
        if r.glow && flowDots {
            l.line.lineDashPattern = [0.01, NSNumber(value: Double(w) * 3)]
            l.line.lineCap = .round
            if l.line.animation(forKey: "flow") == nil {
                let a = CABasicAnimation(keyPath: "lineDashPhase")
                a.fromValue = 0
                a.toValue = -Double(w) * 3 * 4
                a.duration = 0.9
                a.repeatCount = .infinity
                l.line.add(a, forKey: "flow")
            }
        } else {
            l.line.removeAnimation(forKey: "flow")
        }
        l.halo.path = g.path
        l.halo.strokeColor = scene.theme.ringSoft.cgColor
        l.halo.lineWidth = w + 8
        l.halo.isHidden = !selected
        for (cap, kind, tip, angle) in [
            (l.startCap, rel.ends.first ?? "none", g.start, g.startAngle),
            (l.endCap, rel.ends.last ?? "arrow", g.end, g.endAngle),
        ] {
            let (path, filled) = RelationshipGeometry.cap(kind, at: tip, angle: angle, width: w)
            cap.path = path
            cap.isHidden = path == nil
            cap.strokeColor = r.color.cgColor
            cap.lineWidth = w
            cap.fillColor =
                filled
                ? r.color.cgColor
                : (RelationshipGeometry.hollowCaps.contains(kind) ? scene.canvasColor.cgColor : nil)
        }
        l.hitPath = g.path.copy(strokingWithWidth: max(12, w + 10), lineCap: .round, lineJoin: .round, miterLimit: 4)
        // Label chip, nudged off any topic it would cover.
        let text = rel.label
        let t = Scene.labelAt(rel)
        l.hasLabel = !text.isEmpty
        guard !text.isEmpty || selected else {
            l.label.isHidden = true
            l.labelBack.isHidden = true
            l.labelRect = CGRect(origin: g.point(at: t), size: .zero).insetBy(dx: -30, dy: -11)
            return
        }
        let font = Scene.labelFont(rel)
        let ink = rel.labelStyle == "pill" ? Contrast.adjusted(RGBA(hex: "#17171C"), on: r.color) : r.color
        let attr = StyledText(
            text.isEmpty ? " " : text,
            TextAttributes(
                font: font,
                color: .fixed((rel.labelStyle == "pill" ? ink : Contrast.adjusted(ink, on: scene.canvasColor)).cgColor),
                paragraph: .centered))
        let size = CGSize(width: ceil(attr.lineSize.width) + 18, height: 22)
        let rect = scene.labelRect(of: r, g, size: size, frames: frames)
        l.labelRect = rect
        // Plain labels keep a canvas-coloured chip so the line doesn't strike through them.
        l.labelBack.isHidden = false
        l.labelBack.path = CGPath(
            roundedRect: rect, cornerWidth: rel.labelStyle == "boxed" ? 4 : 11,
            cornerHeight: rel.labelStyle == "boxed" ? 4 : 11, transform: nil)
        l.labelBack.fillColor = (rel.labelStyle == "pill" ? r.color : scene.canvasColor).cgColor
        l.labelBack.strokeColor =
            selected ? scene.theme.ring.cgColor : rel.labelStyle == "boxed" ? r.color.cgColor : nil
        l.labelBack.lineWidth = selected ? 2 : 1
        l.label.isHidden = text.isEmpty || editingElement == .relationship(rel.id)
        l.label.attributed = attr
        l.label.contentsScale = textScale
        l.label.frame = rect.insetBy(dx: 4, dy: 3).offsetBy(dx: 0, dy: 0)
        // A rule violation: red boxed chip with a "!" badge (artboard 20).
        if r.flagged {
            l.labelBack.isHidden = false
            l.labelBack.fillColor = scene.theme.critical.alpha(0.12).cgColor
            l.labelBack.strokeColor = scene.theme.critical.cgColor
            l.labelBack.lineWidth = 1.5
            l.labelBack.path = CGPath(
                roundedRect: rect.insetBy(dx: 0, dy: 0).union(rect.offsetBy(dx: 18, dy: 0)), cornerWidth: 5,
                cornerHeight: 5, transform: nil)
            l.flag.isHidden = false
            l.flag.path = CGPath(
                ellipseIn: CGRect(x: rect.maxX + 18 - 22, y: rect.midY - 8, width: 16, height: 16), transform: nil)
            l.flag.fillColor = scene.theme.critical.cgColor
            l.flagText.isHidden = false
            l.flagText.attributed = StyledText(
                "!", TextAttributes(font: Fonts.system(11, .heavy), color: .system(.white), paragraph: .centered))
            l.flagText.contentsScale = textScale
            l.flagText.frame = CGRect(x: rect.maxX + 18 - 22, y: rect.midY - 7, width: 16, height: 15)
            l.flagText.setNeedsDisplay()
            l.labelRect = rect.union(rect.offsetBy(dx: 18, dy: 0))
        } else {
            l.flag.isHidden = true
            l.flagText.isHidden = true
        }
    }

    /// A callout's tail, from the bubble's edge to the host's edge.
    package static func calloutTail(host: CGRect, bubble: CGRect) -> CGPath {
        let hc = CGPoint(x: host.midX, y: host.midY)
        let bc = CGPoint(x: bubble.midX, y: bubble.midY)
        let tip = RelationshipGeometry.clip(hc, host, toward: bc, pad: 2)
        let base = RelationshipGeometry.clip(bc, bubble, toward: hc, pad: -6)
        let dx = tip.x - base.x
        let dy = tip.y - base.y
        let len = max(hypot(dx, dy), 1)
        let half: CGFloat = 7
        let p = CGMutablePath()
        p.move(to: CGPoint(x: base.x - dy / len * half, y: base.y + dx / len * half))
        p.addLine(to: tip)
        p.addLine(to: CGPoint(x: base.x + dy / len * half, y: base.y - dx / len * half))
        p.closeSubpath()
        return p
    }

    private func syncPointers(_ scene: Scene, frame: (NodeID) -> CGRect?) {
        var seen = Set<String>()
        for k in scene.callouts {
            guard let host = frame(k.callout.host), let bubble = frame(k.callout.topic),
                let n = scene.nodes[k.callout.topic]
            else { continue }
            seen.insert(k.callout.id)
            let l =
                pointerLayers[k.callout.id]
                ?? {
                    let c = CAShapeLayer()
                    c.actions = NodeLayer.noActions
                    c.lineJoin = .round
                    pointersLayer.addSublayer(c)
                    pointerLayers[k.callout.id] = c
                    return c
                }()
            l.path = Self.calloutTail(host: host, bubble: bubble)
            l.fillColor = n.appearance.fill.representative?.cgColor ?? RGBA(hex: "#FFF6D6").cgColor
            l.strokeColor = n.appearance.borderColor.cgColor
            l.lineWidth = CGFloat(n.appearance.borderWidth)
        }
        for (id, l) in pointerLayers where !seen.contains(id) {
            l.removeFromSuperlayer()
            pointerLayers[id] = nil
        }
    }

    // MARK: Connect mode

    private var lastConnect: ConnectState?

    private func syncConnect(_ c: ConnectState?, theme: Theme, frame: (NodeID) -> CGRect?) {
        let fresh = c?.source != lastConnect?.source
        lastConnect = c
        guard let c else {
            for l in hintLayers.values { l.removeFromSuperlayer() }
            hintLayers.removeAll()
            preview.isHidden = true
            return
        }
        let visible = Set(c.matches.map(\.end))
        for cand in c.candidates {
            let show = visible.contains(cand.end) && c.matchedHints
            if show {
                let chip =
                    hintLayers[cand.end]
                    ?? {
                        let g = CALayer()
                        g.actions = NodeLayer.noActions
                        g.cornerRadius = 5
                        let t = TextLayer()
                        t.actions = NodeLayer.noActions
                        g.addSublayer(t)
                        overlayLayer.addSublayer(g)
                        hintLayers[cand.end] = g
                        if fresh {
                            // Chips pop in nearest-first, 40 ms apart.
                            let pop = CABasicAnimation(keyPath: "transform.scale")
                            pop.fromValue = 0.2
                            pop.toValue = 1
                            pop.duration = 0.18
                            pop.beginTime =
                                CACurrentMediaTime() + min(Double(cand.rank) * Motion.connectHintStagger, 0.6)
                            pop.fillMode = .backwards
                            g.add(pop, forKey: "pop")
                        }
                        return g
                    }()
                let on = c.target?.end == cand.end
                chip.backgroundColor = (on ? theme.amber : RGBA(hex: "#FFE3A3")).cgColor
                chip.borderColor = RGBA(hex: "#17171C").alpha(0.15).cgColor
                chip.borderWidth = 0.5
                let t = chip.sublayers![0] as! TextLayer
                let attr = StyledText(
                    cand.hint,
                    TextAttributes(
                        font: Fonts.mono(11, .bold),
                        color: .fixed(CGColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)),
                        paragraph: .centered))
                t.attributed = attr
                t.contentsScale = textScale
                let w = max(18, ceil(attr.lineSize.width) + 8)
                chip.bounds = CGRect(x: 0, y: 0, width: w, height: 18)
                t.frame = CGRect(x: 0, y: 2, width: w, height: 14)
            } else if let chip = hintLayers[cand.end] {
                chip.removeFromSuperlayer()
                hintLayers[cand.end] = nil
            }
        }
        preview.strokeColor = theme.amber.cgColor
        layoutConnect(c, frame: frame)
    }

    private func layoutConnect(_ c: ConnectState?, frame: (NodeID) -> CGRect?) {
        guard let c else { return }
        for (end, chip) in hintLayers {
            if let r = rect(end, frame) { chip.position = CGPoint(x: r.minX + 2, y: r.minY + 2) }
        }
        if let t = c.target, let a = rect(c.source, frame), let b = rect(t.end, frame) {
            let g = RelationshipGeometry.make(
                Relationship(id: "", from: c.source, to: t.end, line: "straight"), from: a, to: b)
            let (s, e) = (g.start, g.end)
            let p = CGMutablePath()
            // To the topic it starts from: the loop it will draw.
            let loops = c.source == t.end
            if loops {
                p.addPath(g.path)
            } else {
                p.move(to: s)
                p.addLine(to: e)
            }
            let angle = loops ? g.endAngle : atan2(e.y - s.y, e.x - s.x)
            if let (cap, _) = RelationshipGeometry.cap(
                "filled-arrow", at: e, angle: angle, width: 2) as (CGPath?, Bool)?, let cap
            {
                p.addPath(cap)
            }
            preview.path = p
            preview.isHidden = false
        } else {
            preview.isHidden = true
        }
    }

    /// Moves a zone's frame while it is dragged (members move with their springs, and
    /// relationships to the zone follow on the next `updateGeometry`).
    package func offsetZone(_ id: String, by d: CGSize) {
        zoneLayers[id]?.setAffineTransform(CGAffineTransform(translationX: d.width, y: d.height))
        zoneOffsets[id] = d == .zero ? nil : d
    }

    private var zoneOffsets: [String: CGSize] = [:]

    /// A relationship end's rectangle: its topic's (animated) frame, its zone's frame
    /// moved by any drag in progress, or a boundary's or summary bracket's rectangle.
    package func rect(_ end: RelationshipEnd, _ frame: (NodeID) -> CGRect?) -> CGRect? {
        switch end {
        case .topic(let id): return frame(id) ?? scene.foldedRows[id].flatMap(frame)
        case .zone(let id):
            guard let r = scene.rect(of: end) else { return nil }
            let d = zoneOffsets[id] ?? .zero
            return r.offsetBy(dx: d.width, dy: d.height)
        case .boundary, .summary: return scene.rect(of: end)
        }
    }

    // MARK: Smart guides

    package func showGuides(_ lines: [(CGPoint, CGPoint)], label: String?, at point: CGPoint?) {
        let p = CGMutablePath()
        for (a, b) in lines {
            p.move(to: a)
            p.addLine(to: b)
        }
        guides.path = p
        guides.isHidden = lines.isEmpty
        if let label, let point {
            guideLabel.isHidden = false
            let attr = StyledText(
                label, TextAttributes(font: Fonts.mono(10, .semibold), color: .system(.white), paragraph: .centered))
            guideLabel.attributed = attr
            guideLabel.backgroundColor = RGBA(hex: "#E2408C").cgColor
            guideLabel.cornerRadius = 4
            guideLabel.contentsScale = textScale
            let w = ceil(attr.lineSize.width) + 10
            guideLabel.frame = CGRect(x: point.x - w / 2, y: point.y - 8, width: w, height: 16)
        } else {
            guideLabel.isHidden = true
        }
    }

    // MARK: Hit testing and editor anchors

    /// The line a click at `p` is on, or a finger's within `slop` of. Lines run as near as 8
    /// points apart, nearer than a click has to be: the nearest, and of two as near the later in
    /// the canvas, which is drawn over the other.
    private func line(at p: CGPoint, slop: CGFloat = 0) -> ElementRef? {
        var nearest: (id: String, distance: CGFloat)?
        for r in scene.relationships {
            let id = r.relationship.id
            guard let l = relLayers[id], let d = slop > 0 ? l.distance(to: p, slop: slop) : l.distance(to: p)
            else { continue }
            if nearest.map({ d <= $0.distance }) ?? true { nearest = (id, d) }
        }
        return nearest.map { .relationship($0.id) }
    }

    /// `slop`: how far from a line, in canvas points, still counts as on it, for a finger. What is
    /// right under the finger comes first, then the nearest line, then the zone all of it is in.
    package func hitTest(_ p: CGPoint, slop: CGFloat = 0) -> ElementRef? {
        if let l = line(at: p) { return l }
        for s in scene.summaries where s.bracket.insetBy(dx: -8, dy: -4).contains(p) { return .summary(s.summary.id) }
        for z in scene.zones.reversed()
        where CGRect(x: z.rect.minX, y: z.rect.minY, width: z.rect.width, height: 34).contains(p) {
            return .zone(z.zone.id)
        }
        for b in scene.boundaries.reversed() where b.rect.contains(p) {
            let inner = b.rect.insetBy(dx: 10, dy: 10)
            let titleBar = CGRect(x: b.rect.minX, y: b.rect.minY, width: b.rect.width, height: 26)
            if !inner.contains(p) || titleBar.contains(p) { return .boundary(b.boundary.id) }
        }
        if slop > 0, let l = line(at: p, slop: slop) { return l }
        for z in scene.zones.reversed() where z.rect.contains(p) { return .zone(z.zone.id) }
        return nil
    }

    /// Where the label / title editor sits for an element (world coordinates).
    package func editorRect(for ref: ElementRef) -> CGRect? {
        switch ref {
        case .relationship(let id):
            guard let l = relLayers[id] else { return nil }
            return l.labelRect.insetBy(dx: -20, dy: 0)
        case .zone(let id):
            guard let z = scene.zones.first(where: { $0.zone.id == id }) else { return nil }
            return CGRect(x: z.rect.minX + 26, y: z.rect.minY + 10, width: max(140, z.rect.width - 60), height: 20)
        case .boundary(let id):
            guard let b = scene.boundaries.first(where: { $0.boundary.id == id }) else { return nil }
            let x = boundaryTitles[id]?.rect.minX ?? b.rect.minX + 12
            return CGRect(x: x, y: b.rect.minY + 4, width: max(140, b.rect.maxX - 12 - x), height: 18)
        default:
            return nil
        }
    }
}

extension BoundaryTitle {
    /// What of a backed title is drawn where labels stand on it: all but them, their outline included.
    package var outsideLabels: CGPath? {
        guard !labels.isEmpty else { return nil }
        return labels.reduce(CGPath(rect: backing.insetBy(dx: -2, dy: -2), transform: nil)) { path, label in
            let hole = label.rect.insetBy(dx: -0.5, dy: -0.5)
            let radius = min(label.cornerRadius + 0.5, hole.width / 2, hole.height / 2)
            return path.subtracting(
                CGPath(roundedRect: hole, cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
    }
}
