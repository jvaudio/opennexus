import CoreGraphics
import Foundation
import NexusCore
import NexusTheme

/// Text attributes for a node. The same attributes are used to measure, to draw, and
/// to configure the text editor, so a node never wraps differently from how it was
/// measured (P0's "Team / s" artefact, README §14).
public struct NodeTextStyle: Hashable, Sendable {
    public var fontSize: Double
    public var weight: NodeTypography.Weight
    public var lineHeight: Double
    /// system, serif, mono, rounded, hand, or a family name.
    public var family: String
    public var italic: Bool
    public var maxWidth: Double
    /// leading, center, trailing
    public var align: String
    public var underline: Bool
    public var strikethrough: Bool
    public var code: Bool
    /// plain (nil), math or code: how the topic's text is typeset (`/math`, `/code`).
    public var format: String?
    public var language: String?
    /// Typeset `$…$` and `$$…$$` in plain text (Settings › Editing › Typeset math in text, M48).
    public var typesetsMath = false

    public init(typography t: NodeTypography, monospaced: Bool) {
        fontSize = t.fontSize
        weight = t.weight
        lineHeight = t.lineHeight
        family = monospaced ? "mono" : "system"
        italic = false
        maxWidth = t.maxWidth
        align = "center"
        underline = false
        strikethrough = false
        code = false
    }

    public init(appearance a: NodeAppearance) {
        fontSize = a.fontSize
        weight = a.fontWeight
        lineHeight = a.lineHeight
        family = a.font
        italic = a.italic
        maxWidth = a.maxWidth
        align = a.align
        underline = a.underline
        strikethrough = a.strikethrough
        code = a.code
    }

    public var fontWeight: FontWeight {
        switch weight {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }

    /// The topic's font: its face, italic if asked, and the CJK fallback from Settings.
    /// The engine builds it (and `CoreTextEngine` builds each face once).
    public var sceneFont: SceneFont {
        let fallback = fontWeight
        var f: SceneFont
        switch code ? "mono" : family {
        case "system", "": f = .system(fontSize, fallback)
        case "mono": f = .mono(fontSize, fallback)
        case "serif": f = .system(fontSize, fallback, design: .serif)
        case "rounded": f = .system(fontSize, fallback, design: .rounded)
        case "hand":
            // A handwriting face that ships with macOS and iOS (no bundled font needed).
            let heavy = weight == .bold || weight == .heavy || weight == .semibold
            f = SceneFont(
                .named([heavy ? "Noteworthy-Bold" : "Noteworthy-Light", "ChalkboardSE-Regular"], fallback: fallback),
                size: fontSize)
        default:
            f = SceneFont(.family(family, weight: Self.managerWeight(weight), fallback: fallback), size: fontSize)
        }
        if italic { f = f.italic }
        // Settings › Appearance › CJK font: Chinese, Japanese and Korean text falls back to it.
        if let cjk = Self.cjkFamily { f = f.cascading(to: cjk) }
        return f
    }

    /// Set from Settings (nil keeps the system's CJK fallback).
    nonisolated(unsafe) public static var cjkFamily: String?

    public static func managerWeight(_ w: NodeTypography.Weight) -> Int {
        switch w {
        case .regular: 5
        case .medium: 6
        case .semibold: 8
        case .bold: 9
        case .heavy: 11
        }
    }

    public var paragraphStyle: TextParagraph {
        let a: TextParagraph.Alignment =
            switch align {
            case "leading": .left
            case "trailing": .right
            default: .center
            }
        return TextParagraph(alignment: a, lineBreak: .wordWrap, lineHeight: lineHeight)
    }

    /// Baseline shift that centres glyphs in a line box taller than the font's own line
    /// (TextKit puts the extra height above the glyphs).
    public var baselineOffset: Double { baselineOffset(in: TextEngines.current) }

    /// The baseline shift with a given engine's metrics.
    public func baselineOffset(in engine: any TextEngine) -> Double {
        let m = engine.metrics(sceneFont)
        let natural = m.ascender - m.descender + m.leading
        return max(0, (lineHeight - natural) / 2)
    }

    /// The title with its rich-text runs applied over the base attributes. Formulas become
    /// typeset runs (M48); `highlights` (search matches) are ranges of `text`, marked
    /// before formulas replace their source. A formula with an error shows its source in
    /// `errorColor`.
    public func attributed(
        _ text: String, marks: [TextMark], color: TextColorValue, linkColor: TextColorValue? = nil,
        errorColor: TextColorValue = .system(.red), highlights: [NSRange] = [],
        engine: any TextEngine = TextEngines.current
    ) -> StyledText {
        let font = sceneFont
        if format == "math" {
            return engine.formulaBlock(
                text, base: attributes(color: color, engine: engine), font: font, errorColor: errorColor)
        }
        if format == "code" {
            return CodeText.render(
                text, size: CGFloat(fontSize) * 0.92, color: color, paragraph: paragraphStyle, engine: engine)
        }
        let s = NSMutableAttributedString(string: text, attributes: attributes(color: color, engine: engine))
        let length = (text as NSString).length
        // Each character's font, so a mark builds on the marks before it, as it did when it
        // read the font back from the text.
        var fonts: [SceneFont] = []
        for m in marks {
            let r = NSRange(location: max(0, m.start), length: max(0, min(m.length, length - m.start)))
            guard r.length > 0, r.location < length else { continue }
            if m.bold || m.italic {
                if fonts.isEmpty { fonts = Array(repeating: font, count: length) }
                var f = fonts[r.location]
                if m.bold { f = f.bold }
                if m.italic { f = f.italic }
                for i in r.location..<(r.location + r.length) { fonts[i] = f }
                s.addAttribute(TextKey.font, value: engine.font(f), range: r)
            }
            if m.underline { s.addAttribute(TextKey.underline, value: 1, range: r) }
            if m.strikethrough { s.addAttribute(TextKey.strikethrough, value: 1, range: r) }
            if let link = m.link {
                s.addAttribute(TextKey.link, value: link, range: r)
                s.addAttribute(TextKey.underline, value: 1, range: r)
                if let linkColor { s.addAttribute(TextKey.color, value: linkColor.attribute, range: r) }
            }
        }
        for r in highlights where r.location + r.length <= length {
            s.addAttribute(TextKey.background, value: Self.highlight, range: r)
        }
        if typesetsMath { engine.typesetFormulas(in: s, font: font, errorColor: errorColor) }
        return s
    }

    /// Search matches' highlight behind the text (artboard 47).
    public static let highlight = CGColor(srgbRed: 1, green: 0.86, blue: 0.3, alpha: 0.75)

    public func attributes(color: TextColorValue, engine: any TextEngine = TextEngines.current)
        -> [NSAttributedString.Key: Any]
    {
        var a: [NSAttributedString.Key: Any] = [
            TextKey.font: engine.font(sceneFont), TextKey.paragraph: paragraphStyle, TextKey.color: color.attribute,
            TextKey.baselineOffset: baselineOffset(in: engine),
        ]
        if underline { a[TextKey.underline] = 1 }
        if strikethrough { a[TextKey.strikethrough] = 1 }
        return a
    }
}

/// Measures node text and caches the result.
@MainActor
public final class NodeMeasurer {
    private struct Key: Hashable {
        var text: String
        var style: NodeTextStyle
        var marks: [TextMark]
        /// For text with maths, the engine's generation: a size measured with a formula's
        /// source gives way once the formula is typeset.
        var math: Int
        /// `TextEngines.installation`'s revision: a size measured with one engine isn't
        /// another's, formula or not.
        var engine: Int
    }

    private var cache: [Key: CGSize] = [:]
    public private(set) var hits = 0
    public private(set) var misses = 0

    public init() {}

    public func clearCache() {
        cache.removeAll()
        widths.removeAll()
    }

    private struct WidthKey: Hashable {
        var text: String
        var font: SceneFont
        var engine: Int
    }

    private var widths: [WidthKey: CGFloat] = [:]

    /// One line's width in a font, remembered.
    package func width(of text: String, in font: SceneFont) -> CGFloat {
        let key = WidthKey(text: text, font: font, engine: TextEngines.installation.revision)
        if let w = widths[key] { return w }
        let w = text.width(in: font)
        if widths.count > 20_000 { widths.removeAll(keepingCapacity: true) }
        widths[key] = w
        return w
    }

    /// `Scene.labelSize`, remembered: a canvas's labels are measured at every edit.
    package func labelSize(_ r: Relationship) -> CGSize {
        Scene.labelSize(textWidth: width(of: r.label, in: Scene.labelFont(r)))
    }

    /// Size of the text block (not including padding).
    public func textSize(_ text: String, style: NodeTextStyle, marks: [TextMark] = []) -> CGSize {
        let (engine, revision) = TextEngines.installation
        let math =
            style.format == "math" || (style.typesetsMath && MathMarkup.mayContain(text))
            ? engine.formulaGeneration : -1
        let key = Key(text: text, style: style, marks: marks, math: math, engine: revision)
        if let s = cache[key] {
            hits += 1
            return s
        }
        misses += 1
        let s = Self.measure(text, style: style, marks: marks, engine: engine)
        if cache.count > 20_000 { cache.removeAll(keepingCapacity: true) }
        cache[key] = s
        return s
    }

    /// Uses the installed text engine, which measures with the platform's string drawing
    /// (TextKit on the Mac), the same engine that draws node text and backs the editor.
    public static func measure(_ text: String, style: NodeTextStyle, marks: [TextMark] = []) -> CGSize {
        measure(text, style: style, marks: marks, engine: TextEngines.current)
    }

    /// The same measurement with a given engine.
    package static func measure(_ text: String, style: NodeTextStyle, marks: [TextMark], engine: any TextEngine)
        -> CGSize
    {
        let string = text.isEmpty ? " " : text
        let attr = style.attributed(string, marks: marks, color: .fixed(CGColor(gray: 0, alpha: 1)), engine: engine)
        let options: TextOptions = [.lineFragmentOrigin, .fontLeading]
        if attr.containsFormulas {
            // Formulas: laid out as they're drawn. A line can't break inside a formula, so
            // one wider than the topic widens it.
            let unwrapped = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            var size = engine.boundingRect(attr, size: unwrapped, options: options).size
            if size.width > style.maxWidth {
                size =
                    engine.boundingRect(
                        attr, size: CGSize(width: style.maxWidth, height: .greatestFiniteMagnitude), options: options
                    ).size
            }
            return CGSize(width: ceil(max(size.width, 1)), height: ceil(size.height))
        }
        // Natural width first, so short titles never wrap.
        let natural = engine.boundingRect(
            attr, size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: options)
        let width = min(ceil(natural.width), style.maxWidth)
        func fit(_ w: CGFloat) -> (CGRect, CGFloat) {
            let r = engine.boundingRect(
                attr, size: CGSize(width: w, height: .greatestFiniteMagnitude), options: options)
            return (r, max(1, (r.height / style.lineHeight).rounded()))
        }
        var (fitted, lines) = fit(width)
        if lines > 1 {
            // Balanced wrapping: the narrowest width that keeps the same line count, so a
            // long topic never ends on a lone word.
            var lo = max(1, width / lines)
            var hi = width
            while hi - lo > 2 {
                let mid = ((lo + hi) / 2).rounded(.down)
                if fit(mid).1 <= lines { hi = mid } else { lo = mid }
            }
            // Never narrower than the longest word: a word broken in two still makes the same
            // number of lines ("Workaroun / d available?" in a compact diamond).
            let words = string.split(whereSeparator: \.isWhitespace)
            let font = attr.length > 0 ? attr.attributes(at: 0, effectiveRange: nil) : [:]
            let longest =
                words.map {
                    ceil(
                        engine.boundingRect(
                            NSAttributedString(string: String($0), attributes: font),
                            size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                            options: options
                        ).width)
                }.max() ?? 0
            if hi < longest { hi = min(width, longest) }
            (fitted, lines) = fit(hi)
        }
        return CGSize(width: ceil(max(fitted.width, 1)), height: lines * style.lineHeight)
    }
}
