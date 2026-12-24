/// One stroke of the drawing on a type's cards (Home, recents, the starter picker), as a
/// package's `thumbnailLines` writes it (OPN-353, D776): a word and its numbers, each from 0
/// to 1. `x` and widths are fractions of the card's width, `y` and heights of its height, so a
/// drawing fits a card of any shape. NexusCanvas's `TypeGlyph` strokes them.
public enum ThumbnailLine: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public var x: Double
        public var y: Double

        public init(_ x: Double, _ y: Double) {
            self.x = x
            self.y = y
        }
    }

    public struct Box: Sendable, Equatable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
    }

    /// `line x y x y …`: straight from each point to the next. `loop` closes it.
    case line([Point], closed: Bool)
    /// `box x y width height [corner]`: the corner's radius is a fraction of the card's height.
    case box(Box, corner: Double)
    /// `ellipse x y width height`: inside that box.
    case ellipse(Box)
    /// `circle x top diameter [right]`: round on any card, so its diameter is a fraction of the
    /// card's height. It is centred on `x`, or `right` of it by a fraction of the height.
    case circle(x: Double, top: Double, diameter: Double, right: Double)
    /// `curve x y, control, x y …`: quadratic, each step a control point and an end.
    case curve([Point])
    /// `cubic x y, control, control, x y …`: each step two control points and an end.
    case cubic([Point])

    /// The words, with how many numbers each takes: at least `least`, then `step` more at a time
    /// up to `most`. The schema's pattern says the same.
    static let forms: [String: (least: Int, step: Int, most: Int)] = [
        "line": (4, 2, .max), "loop": (6, 2, .max), "box": (4, 1, 5), "ellipse": (4, 1, 4), "circle": (3, 1, 4),
        "curve": (6, 4, .max), "cubic": (8, 6, .max),
    ]

    /// Reads one stroke; nil for anything the format doesn't have.
    public init?(_ text: String) {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard let word = parts.first, let form = Self.forms[word] else { return nil }
        let n = parts.dropFirst().compactMap(Self.number)
        guard n.count == parts.count - 1, n.count >= form.least, n.count <= form.most,
            (n.count - form.least).isMultiple(of: form.step)
        else { return nil }
        let points = stride(from: 0, to: n.count - 1, by: 2).map { Point(n[$0], n[$0 + 1]) }
        let box = n.count >= 4 ? Box(x: n[0], y: n[1], width: n[2], height: n[3]) : nil
        if word == "line" || word == "loop" {
            self = .line(points, closed: word == "loop")
        } else if word == "curve" {
            self = .curve(points)
        } else if word == "cubic" {
            self = .cubic(points)
        } else if word == "circle" {
            self = .circle(x: n[0], top: n[1], diameter: n[2], right: n.count > 3 ? n[3] : 0)
        } else if let box {
            self = word == "box" ? .box(box, corner: n.count > 4 ? n[4] : 0) : .ellipse(box)
        } else {
            return nil
        }
    }

    /// `0`, `1` or a decimal between them, written `0.25`.
    private static func number(_ s: String) -> Double? {
        if s == "0" { return 0 }
        if s == "1" { return 1 }
        guard s.hasPrefix("0."), s.count > 2, s.dropFirst(2).allSatisfy({ ("0"..."9").contains($0) }) else {
            return nil
        }
        return Double(s)
    }
}
