import CoreGraphics
import Foundation

/// Text with styles, as a Foundation attributed string whose attributes every engine
/// understands. Fonts are the text engine's (`TextEngine.font(_:)`: `CTFont`s on Apple
/// platforms), colours `CGColor`s or `SystemColor`s, paragraphs
/// `TextParagraph`s; the remaining keys share their names and values with AppKit's,
/// UIKit's and CoreText's (`NSFont`, `NSBaselineOffset`, `NSKern`, `NSUnderline`,
/// `NSStrikethrough`, `NSLink`).
public typealias StyledText = NSAttributedString

public enum TextKey {
    /// The text engine's font (`TextEngine.font(_:)`): a `CTFont` on Apple platforms.
    public static let font = NSAttributedString.Key("NSFont")
    /// A `CGColor`, or a `SystemColor`'s raw value as a `String`.
    public static let color = NSAttributedString.Key("OpenNexusColor")
    /// The run's highlight behind the glyphs: a `CGColor`.
    public static let background = NSAttributedString.Key("OpenNexusBackground")
    /// A `TextParagraph`.
    public static let paragraph = NSAttributedString.Key("OpenNexusParagraph")
    /// Points up from the baseline (a number).
    public static let baselineOffset = NSAttributedString.Key("NSBaselineOffset")
    /// Extra space after each glyph (a number).
    public static let kern = NSAttributedString.Key("NSKern")
    /// 1 for a single underline.
    public static let underline = NSAttributedString.Key("NSUnderline")
    /// 1 for a single strikethrough.
    public static let strikethrough = NSAttributedString.Key("NSStrikethrough")
    /// A link (a `String` or `URL`).
    public static let link = NSAttributedString.Key("NSLink")
    /// A typeset formula, on the U+FFFC that stands for it: a `MathRun`.
    public static let math = NSAttributedString.Key("OpenNexusMath")
    /// Over the source of a formula MathJax couldn't typeset: its message (a `String`).
    public static let mathError = NSAttributedString.Key("OpenNexusMathError")
}

/// A paragraph's alignment, line breaking and fixed line height. A class so attributed
/// strings compare it by value (`isEqual`) and share instances.
public final class TextParagraph: NSObject, Sendable {
    public enum Alignment: Int, Sendable { case left, center, right }
    public enum LineBreak: Int, Sendable { case wordWrap, truncateTail }

    public let alignment: Alignment
    public let lineBreak: LineBreak
    /// Both the minimum and maximum line height, when set.
    public let lineHeight: Double?

    public init(alignment: Alignment = .left, lineBreak: LineBreak = .wordWrap, lineHeight: Double? = nil) {
        self.alignment = alignment
        self.lineBreak = lineBreak
        self.lineHeight = lineHeight
    }

    public static let centered = TextParagraph(alignment: .center)

    public override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? TextParagraph else { return false }
        return o.alignment == alignment && o.lineBreak == lineBreak && o.lineHeight == lineHeight
    }

    public override var hash: Int {
        var h = Hasher()
        h.combine(alignment)
        h.combine(lineBreak)
        h.combine(lineHeight)
        return h.finalize()
    }
}

/// A colour for text: fixed, or a system colour resolved where it's drawn.
public enum TextColorValue: Sendable {
    case fixed(CGColor)
    case system(SystemColor)

    /// The attribute value stored under `TextKey.color`.
    public var attribute: Any {
        switch self {
        case .fixed(let c): c
        case .system(let s): s.rawValue
        }
    }

    /// Reads a `TextKey.color` value back.
    public init?(attribute: Any?) {
        if let s = attribute as? String, let sc = SystemColor(rawValue: s) {
            self = .system(sc)
        } else if let a = attribute, CFGetTypeID(a as CFTypeRef) == CGColor.typeID {
            self = .fixed(a as! CGColor)
        } else {
            return nil
        }
    }

}

/// Builds attribute dictionaries the way AppKit code wrote them.
public struct TextAttributes {
    public var values: [NSAttributedString.Key: Any] = [:]

    /// Attributes in a font from the installed text engine.
    public init(
        font: SceneFont, color: TextColorValue? = nil, paragraph: TextParagraph? = nil, baselineOffset: Double? = nil,
        kern: Double? = nil, underline: Bool = false, strikethrough: Bool = false
    ) {
        self.init(
            fontValue: TextEngines.current.font(font), color: color, paragraph: paragraph,
            baselineOffset: baselineOffset, kern: kern, underline: underline, strikethrough: strikethrough)
    }

    /// Attributes in a font value an engine made (`TextEngine.font(_:)`).
    package init(
        fontValue: Any, color: TextColorValue?, paragraph: TextParagraph?, baselineOffset: Double?, kern: Double?,
        underline: Bool, strikethrough: Bool
    ) {
        values[TextKey.font] = fontValue
        if let color { values[TextKey.color] = color.attribute }
        if let paragraph { values[TextKey.paragraph] = paragraph }
        if let baselineOffset { values[TextKey.baselineOffset] = baselineOffset }
        if let kern { values[TextKey.kern] = kern }
        if underline { values[TextKey.underline] = 1 }
        if strikethrough { values[TextKey.strikethrough] = 1 }
    }
}

extension NSAttributedString {
    /// Styled text with one set of attributes.
    public convenience init(_ string: String, _ a: TextAttributes) {
        self.init(string: string, attributes: a.values)
    }

    /// Styled text in one font from the installed text engine, otherwise plain.
    public convenience init(_ string: String, font: SceneFont) {
        self.init(string: string, attributes: [TextKey.font: TextEngines.current.font(font)])
    }

    /// Whether styled text holds a typeset formula (and so is laid out as formulas are).
    public var containsFormulas: Bool {
        guard length > 0, (string as NSString).range(of: "\u{FFFC}").location != NSNotFound else { return false }
        var found = false
        enumerateAttribute(TextKey.math, in: NSRange(location: 0, length: length)) { v, _, stop in
            if v != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
}

extension String {
    /// The unwrapped size of this string in a font, measured by the installed text engine.
    public func size(in font: SceneFont) -> CGSize {
        // One engine for the font and the measuring, even if another is installed meanwhile.
        let engine = TextEngines.current
        return engine.size(NSAttributedString(string: self, attributes: [TextKey.font: engine.font(font)]))
    }

    /// The unwrapped width of this string in a font, measured by the installed text engine.
    public func width(in font: SceneFont) -> CGFloat { size(in: font).width }
}
