import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat

/// OPN-353 (D776): the drawing on a type's cards is data in its package (`thumbnailLines`). Each
/// of the 19 drawings that were code draws as it did, point for point and pixel for pixel, and a
/// type brings a drawing of its own with no list or code outside its package.
@MainActor
@Suite struct ThumbnailLineTests {
    /// The cards' sizes (HomeView, the starter picker).
    static let sizes = [CGSize(width: 64, height: 44), CGSize(width: 44, height: 30), CGSize(width: 140, height: 84)]

    /// A path's steps and their numbers.
    static func steps(_ p: Path) -> (kinds: [String], numbers: [CGFloat]) {
        var kinds: [String] = []
        var numbers: [CGFloat] = []
        func add(_ kind: String, _ points: CGPoint...) {
            kinds.append(kind)
            for q in points { numbers += [q.x, q.y] }
        }
        p.forEach { e in
            switch e {
            case .move(let to): add("move", to)
            case .line(let to): add("line", to)
            case .quadCurve(let to, let control): add("quad", to, control)
            case .curve(let to, let control1, let control2): add("cubic", to, control1, control2)
            case .closeSubpath: add("close")
            }
        }
        return (kinds, numbers)
    }

    /// The path stroked as the card strokes it, at two pixels a point.
    static func pixels(_ p: Path, _ size: CGSize) throws -> Data {
        let (w, h) = (Int(size.width) * 2, Int(size.height) * 2)
        let ctx = try #require(
            CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.scaleBy(x: 2, y: 2)
        ctx.addPath(p.cgPath)
        ctx.setLineWidth(max(1.6, size.width / 40))
        ctx.strokePath()
        return Data(bytes: try #require(ctx.data), count: w * h * 4)
    }

    @Test func everyDrawingIsAsItWasInCode() throws {
        #expect(DiagramKit.thumbnailIDs.count == 19)
        for id in DiagramKit.thumbnailIDs {
            for size in Self.sizes {
                let now = TypeGlyph.path(id, in: size)
                let before = Self.before(id, in: size)
                let (a, b) = (Self.steps(now), Self.steps(before))
                #expect(a.kinds == b.kinds && !a.kinds.isEmpty, "\(id)")
                #expect(zip(a.numbers, b.numbers).allSatisfy { abs($0 - $1) < 1e-9 }, "\(id)")
                #expect(try Self.pixels(now, size) == Self.pixels(before, size), "\(id) at \(size)")
            }
        }
    }

    /// Every built-in type has a drawing of its own, no two the same.
    @Test func everyTypeDrawsItsOwn() {
        var seen: [[ThumbnailLine]] = []
        for p in DiagramKit.builtIns {
            #expect(!p.thumbnailLines.isEmpty && !seen.contains(p.thumbnailLines), "\(p.id)")
            #expect(TypeGlyph.lines(for: p.type) == p.thumbnailLines, "\(p.id)")
            seen.append(p.thumbnailLines)
        }
    }

    /// A type that gives its own lines and no name draws them; one that names another's borrows
    /// it; one with neither draws the hub.
    @Test func aTypeBringsItsDrawingInItsPackage() throws {
        let own = try KitChromeTests.erd {
            $0["thumbnail"] = nil
            $0["thumbnailLines"] = ["box 0 0 0.5 1", "line 0.5 0.5 1 0.5"]
        }
        #expect(own.thumbnail == nil)
        try DiagramKit.withTypes([own]) {
            #expect(TypeGlyph.lines(for: own.type) == own.thumbnailLines)
            var expected = Path()
            expected.addRect(CGRect(x: 0, y: 0, width: 50, height: 40))
            expected.move(to: CGPoint(x: 50, y: 20))
            expected.addLine(to: CGPoint(x: 100, y: 20))
            #expect(TypeGlyph.path(TypeGlyph.lines(for: own.type), in: CGSize(width: 100, height: 40)) == expected)
        }
        let borrowed = try KitChromeTests.erd { $0["thumbnail"] = "org" }
        try DiagramKit.withTypes([borrowed]) {
            #expect(TypeGlyph.lines(for: borrowed.type) == DiagramKit.package("org")?.thumbnailLines)
        }
        let neither = try KitChromeTests.erd { $0["thumbnail"] = nil }
        try DiagramKit.withTypes([neither]) {
            #expect(TypeGlyph.lines(for: neither.type) == DiagramKit.package("mindmap")?.thumbnailLines)
        }
    }

    /// The loader and the schema read the same strokes and refuse the same mistakes.
    @Test func strokesAreChecked() throws {
        let good = [
            "line 0 0 1 1", "line 0 0 1 1 0.5 0.25", "loop 0 0 1 0 1 1", "box 0 0 1 1", "box 0 0 1 1 0.1",
            "ellipse 0 0 1 1", "circle 0.5 0 0.5", "circle 0 0 0.5 0.25", "curve 0 0 0.5 0.5 1 0",
            "curve 0 0 0.5 0.5 1 0 0.5 0.5 0 0", "cubic 0 0 0.1 0.1 0.2 0.2 0.3 0.3",
        ]
        let bad = [
            "", "line", "line 0 0 1", "line 0 0", "line 0 0 1 1 1", "loop 0 0 1 1", "box 0 0 1", "box 0 0 1 1 0 0",
            "ellipse 0 0 1 1 0", "circle 0 0", "circle 0 0 1 1 1", "curve 0 0 1 1", "curve 0 0 1 1 1 1 0 0",
            "cubic 0 0 1 1 0 0", "arc 0 0 1 1", "line 0 0 1 2", "line 0 0 1 -1", "line 0 0 1 .5", "line 0 0 1 0.",
            "line 0 0 1 1e-1", "line 0 0 1  1", " line 0 0 1 1", "line 0 0 1 1 ", "Line 0 0 1 1", "line 0,0,1,1",
        ]
        for text in good {
            #expect(ThumbnailLine(text) != nil, "“\(text)”")
            let r = try KitLookupTests.refusal { $0["thumbnailLines"] = [.string(text)] }
            #expect(r.loader == "" && r.schema, "“\(text)” \(r.loader)")
        }
        for text in bad {
            let r = try KitLookupTests.refusal { $0["thumbnailLines"] = [.string(text)] }
            #expect(r.loader.contains("type.json.thumbnailLines[0]: “\(text)” isn’t a stroke"), "“\(text)”")
            #expect(!r.schema, "“\(text)”")
        }
    }

    /// The line drawing called `drawing`, in a card of size `s`, as `TypeGlyph` had it in code.
    static func before(_ drawing: String, in s: CGSize) -> Path {
        let w = s.width
        let h = s.height
        var p = Path()
        func box(_ x: CGFloat, _ y: CGFloat, _ bw: CGFloat, _ bh: CGFloat) {
            p.addRect(CGRect(x: x * w, y: y * h, width: bw * w, height: bh * h))
        }
        func line(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) {
            p.move(to: CGPoint(x: a.0 * w, y: a.1 * h))
            p.addLine(to: CGPoint(x: b.0 * w, y: b.1 * h))
        }
        switch drawing {
        case "logic":
            box(0.0, 0.4, 0.22, 0.2)
            for y in [0.08, 0.4, 0.72] {
                line((0.22, 0.5), (0.36, 0.5)); line((0.36, 0.5), (0.36, y + 0.1));
                line((0.36, y + 0.1), (0.5, y + 0.1))
                box(0.5, y, 0.24, 0.2)
            }
        case "brace":
            box(0.0, 0.4, 0.22, 0.2)
            p.move(to: CGPoint(x: w * 0.42, y: h * 0.06))
            p.addQuadCurve(to: CGPoint(x: w * 0.34, y: h * 0.5), control: CGPoint(x: w * 0.32, y: h * 0.1))
            p.addQuadCurve(to: CGPoint(x: w * 0.42, y: h * 0.94), control: CGPoint(x: w * 0.32, y: h * 0.9))
            for y in [0.04, 0.4, 0.76] { box(0.5, y, 0.3, 0.2) }
        case "org":
            box(0.36, 0.0, 0.28, 0.24)
            line((0.5, 0.24), (0.5, 0.42)); line((0.14, 0.42), (0.86, 0.42))
            for x in [0.02, 0.38, 0.74] { line((x + 0.12, 0.42), (x + 0.12, 0.6)); box(x, 0.6, 0.24, 0.24) }
        case "tree":
            box(0.0, 0.0, 0.3, 0.2)
            line((0.1, 0.2), (0.1, 0.9))
            for y in [0.26, 0.52, 0.78] { line((0.1, y + 0.1), (0.24, y + 0.1)); box(0.24, y, 0.36, 0.2) }
        case "fishbone":
            line((0.0, 0.5), (0.78, 0.5)); box(0.78, 0.38, 0.22, 0.24)
            for x in [0.12, 0.42] {
                line((x, 0.08), (x + 0.16, 0.5)); line((x, 0.92), (x + 0.16, 0.5))
            }
        case "matrix":
            box(0.06, 0.04, 0.88, 0.92)
            line((0.5, 0.04), (0.5, 0.96)); line((0.06, 0.5), (0.94, 0.5))
        case "swimlane":
            for y in [0.0, 0.5] { box(0.0, y, 1.0, 0.48) }
            box(0.14, 0.12, 0.22, 0.24); line((0.36, 0.24), (0.5, 0.24)); line((0.5, 0.24), (0.5, 0.62))
            box(0.5, 0.62, 0.22, 0.24)
        case "flowchart":
            p.addRoundedRect(
                in: CGRect(x: w * 0.36, y: 0, width: w * 0.28, height: h * 0.2),
                cornerSize: CGSize(width: h * 0.1, height: h * 0.1))
            line((0.5, 0.2), (0.5, 0.32))
            p.move(to: CGPoint(x: w * 0.5, y: h * 0.32))
            p.addLine(to: CGPoint(x: w * 0.62, y: h * 0.48))
            p.addLine(to: CGPoint(x: w * 0.5, y: h * 0.64))
            p.addLine(to: CGPoint(x: w * 0.38, y: h * 0.48))
            p.closeSubpath()
            line((0.38, 0.48), (0.12, 0.48)); line((0.12, 0.48), (0.12, 0.72)); box(0.02, 0.72, 0.2, 0.26)
            line((0.62, 0.48), (0.88, 0.48)); line((0.88, 0.48), (0.88, 0.72)); box(0.78, 0.72, 0.2, 0.26)
        case "dataFlow":
            box(0.02, 0.32, 0.2, 0.36)
            line((0.22, 0.5), (0.36, 0.5))
            p.addEllipse(in: CGRect(x: w * 0.36, y: h * 0.18, width: w * 0.28, height: h * 0.64))
            line((0.64, 0.5), (0.78, 0.5))
            line((0.78, 0.32), (0.98, 0.32)); line((0.78, 0.32), (0.78, 0.68)); line((0.78, 0.68), (0.98, 0.68))
        case "architecture":
            box(0.0, 0.18, 0.16, 0.2); line((0.16, 0.28), (0.3, 0.28))
            box(0.3, 0.0, 0.38, 0.96)
            for y in [0.1, 0.38, 0.66] { box(0.38, y, 0.22, 0.2) }
            line((0.68, 0.48), (0.82, 0.48)); box(0.82, 0.38, 0.16, 0.2)
        case "threatModel":
            p.move(to: CGPoint(x: w * 0.5, y: 0))
            p.addLine(to: CGPoint(x: w * 0.68, y: h * 0.48))
            p.addLine(to: CGPoint(x: w * 0.32, y: h * 0.48))
            p.closeSubpath()
            line((0.5, 0.16), (0.5, 0.32))
            box(0.04, 0.68, 0.26, 0.22); line((0.3, 0.79), (0.7, 0.79)); box(0.7, 0.68, 0.26, 0.22)
        case "classDiagram":
            // A superclass over two subclasses, each in compartments, one hollow triangle.
            box(0.3, 0.0, 0.4, 0.4); line((0.3, 0.13), (0.7, 0.13)); line((0.3, 0.27), (0.7, 0.27))
            for x in [0.0, 0.64] { box(x, 0.62, 0.36, 0.34); line((x, 0.74), (x + 0.36, 0.74)) }
            line((0.18, 0.62), (0.18, 0.52)); line((0.18, 0.52), (0.82, 0.52)); line((0.82, 0.52), (0.82, 0.62))
            line((0.5, 0.52), (0.5, 0.47))
            p.move(to: CGPoint(x: w * 0.5, y: h * 0.4))
            p.addLine(to: CGPoint(x: w * 0.56, y: h * 0.47))
            p.addLine(to: CGPoint(x: w * 0.44, y: h * 0.47))
            p.closeSubpath()
        case "erDiagram":
            // Two entities, a header over their columns, joined one (two bars) to many (a crow's foot).
            for x in [0.0, 0.64] {
                box(x, 0.16, 0.36, 0.64); line((x, 0.32), (x + 0.36, 0.32)); line((x, 0.48), (x + 0.36, 0.48))
            }
            line((0.36, 0.56), (0.64, 0.56))
            line((0.41, 0.49), (0.41, 0.63)); line((0.45, 0.49), (0.45, 0.63))
            line((0.56, 0.56), (0.64, 0.49)); line((0.56, 0.56), (0.64, 0.63))
        case "stateDiagram":
            // The start's dot, two rounded states, there and back between them, and the end's ring.
            for x in [0.2, 0.62] {
                p.addRoundedRect(
                    in: CGRect(x: w * x, y: h * 0.34, width: w * 0.24, height: h * 0.32),
                    cornerSize: CGSize(width: h * 0.1, height: h * 0.1))
            }
            p.addEllipse(in: CGRect(x: 0, y: h * 0.43, width: h * 0.14, height: h * 0.14))
            line((0.1, 0.5), (0.2, 0.5))
            line((0.44, 0.43), (0.62, 0.43)); line((0.57, 0.38), (0.62, 0.43)); line((0.57, 0.48), (0.62, 0.43))
            line((0.62, 0.57), (0.44, 0.57)); line((0.49, 0.52), (0.44, 0.57)); line((0.49, 0.62), (0.44, 0.57))
            line((0.74, 0.66), (0.74, 0.8))
            for inset in [0.0, 0.05] {
                let d = h * (0.2 - 2 * inset)
                p.addEllipse(in: CGRect(x: w * 0.74 - d / 2, y: h * (0.8 + inset), width: d, height: d))
            }
        case "sequence":
            for x in [0.05, 0.38, 0.71] { box(x, 0.0, 0.24, 0.18); line((x + 0.12, 0.18), (x + 0.12, 0.98)) }
            line((0.17, 0.45), (0.83, 0.45)); line((0.17, 0.28), (0.5, 0.28))
        case "whiteboard":
            box(0.04, 0.04, 0.32, 0.36); box(0.36, 0.2, 0.28, 0.34); box(0.12, 0.6, 0.3, 0.36)
            p.move(to: CGPoint(x: w * 0.7, y: h * 0.7))
            p.addCurve(
                to: CGPoint(x: w * 0.96, y: h * 0.7), control1: CGPoint(x: w * 0.78, y: h * 0.5),
                control2: CGPoint(x: w * 0.88, y: h * 0.9))
        case "treeTable":
            box(0.0, 0.0, 1.0, 0.96)
            line((0.0, 0.24), (1.0, 0.24)); line((0.0, 0.48), (1.0, 0.48)); line((0.0, 0.72), (1.0, 0.72))
            line((0.34, 0.0), (0.34, 0.96))
            line((0.08, 0.36), (0.2, 0.36)); line((0.14, 0.6), (0.26, 0.6)); line((0.14, 0.84), (0.26, 0.84))
        case "timeline":
            line((0.0, 0.25), (1.0, 0.25))
            for x in [0.12, 0.42, 0.72] { box(x, 0.12, 0.18, 0.26) }
            line((0.21, 0.38), (0.21, 0.92)); line((0.21, 0.92), (0.32, 0.92))
            line((0.51, 0.38), (0.51, 0.92)); line((0.51, 0.65), (0.62, 0.65)); line((0.51, 0.92), (0.62, 0.92))
        default:
            // Mind map: a hub with spokes.
            p.addEllipse(in: CGRect(x: w * 0.42, y: h * 0.38, width: w * 0.16, height: h * 0.24))
            let spokes: [((CGFloat, CGFloat), (CGFloat, CGFloat))] = [
                ((0.0, 0.1), (0.42, 0.45)), ((0.0, 0.9), (0.42, 0.55)), ((1.0, 0.1), (0.58, 0.45)),
                ((1.0, 0.9), (0.58, 0.55)),
                ((0.58, 0.5), (1.0, 0.5)),
            ]
            for (a, b) in spokes { line(a, b) }
        }
        return p
    }
}
