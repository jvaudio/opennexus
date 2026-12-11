import CoreGraphics
import Foundation

/// System font weights, as AppKit and UIKit name them.
public enum FontWeight: Int, Hashable, Sendable, CaseIterable {
    case regular, medium, semibold, bold, heavy
}

/// The system font's designs.
public enum FontDesign: Hashable, Sendable {
    case `default`, serif, rounded, monospaced
}

/// A font as the scene names it: which face to ask for, at what size, and what to do to
/// it, rather than a platform's font object (OPN-152). The text engine (`TextEngine`)
/// turns it into the platform's font: a `CTFont` on the Mac and iPad, a CSS font in the
/// browser. The changes apply in order, so a spec built step by step resolves to the font
/// those steps made one at a time with CoreText.
public struct SceneFont: Hashable, Sendable {
    public enum Face: Hashable, Sendable {
        /// The system font at a weight and design.
        case system(FontWeight, FontDesign)
        /// The first of these PostScript names that's installed; else the system font at
        /// `fallback`.
        case named([String], fallback: FontWeight)
        /// The member of a family nearest a weight on `NSFontManager`'s 0–15 scale (5 is
        /// regular, 9 bold); else the system font at `fallback`.
        case family(String, weight: Int, fallback: FontWeight)
    }

    public enum Change: Hashable, Sendable {
        /// The bold face of the font's family, or the font itself if there is none (as
        /// `NSFontManager.convert(_:toHaveTrait:)` does).
        case bold
        /// The italic face, likewise.
        case italic
        /// Falls back to a family for scripts the font lacks (Chinese, Japanese, Korean).
        case cascade(String)
    }

    public var face: Face
    public var size: CGFloat
    public var changes: [Change]

    public init(_ face: Face, size: CGFloat, changes: [Change] = []) {
        self.face = face
        self.size = size
        self.changes = changes
    }

    /// The system font at a weight and design.
    public static func system(_ size: CGFloat, _ weight: FontWeight = .regular, design: FontDesign = .default)
        -> SceneFont
    {
        SceneFont(.system(weight, design), size: size)
    }

    /// The monospaced system font.
    public static func mono(_ size: CGFloat, _ weight: FontWeight = .regular) -> SceneFont {
        system(size, weight, design: .monospaced)
    }

    /// This font with its bold face, else itself.
    public var bold: SceneFont { with(.bold) }

    /// This font with its italic face, else itself.
    public var italic: SceneFont { with(.italic) }

    /// This font, falling back to a family for scripts it lacks.
    public func cascading(to family: String) -> SceneFont { with(.cascade(family)) }

    private func with(_ c: Change) -> SceneFont {
        var f = self
        f.changes.append(c)
        return f
    }
}

/// A font's vertical metrics, in points: ascender (positive), descender (negative) and
/// leading, as AppKit reports them.
public struct FontMetrics: Hashable, Sendable {
    public var ascender: CGFloat
    public var descender: CGFloat
    public var leading: CGFloat

    public init(ascender: CGFloat, descender: CGFloat, leading: CGFloat) {
        self.ascender = ascender
        self.descender = descender
        self.leading = leading
    }

    /// TextKit's default line height for the font (`NSLayoutManager.defaultLineHeight`):
    /// its ascent, descent and leading, each rounded.
    public var lineHeight: CGFloat { ascender.rounded() + (-descender).rounded() + leading.rounded() }
}
