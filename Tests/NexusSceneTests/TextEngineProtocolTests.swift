import CoreText
import Foundation
import NexusCore
import NexusTheme
import Testing

@testable import NexusScene

/// Fonts and measurement behind `TextEngine` (OPN-152): the CoreText engine builds the
/// fonts the builder built itself before, and the browser's engine wraps as TextKit does.
@Suite struct TextEngineProtocolTests {
    /// What `NodeTextStyle.font` built before fonts went behind `TextEngine`, step by step.
    static func before(_ style: NodeTextStyle, cjk: String?) -> CTFont {
        let size = CGFloat(style.fontSize)
        var f: CTFont
        switch style.code ? "mono" : style.family {
        case "system", "": f = Fonts.system(size, style.fontWeight)
        case "mono": f = Fonts.mono(size, style.fontWeight)
        case "serif": f = Fonts.system(size, style.fontWeight, design: .serif)
        case "rounded": f = Fonts.system(size, style.fontWeight, design: .rounded)
        case "hand":
            let heavy = style.weight == .bold || style.weight == .heavy || style.weight == .semibold
            f =
                Fonts.named(heavy ? "Noteworthy-Bold" : "Noteworthy-Light", size: size)
                ?? Fonts.named("ChalkboardSE-Regular", size: size) ?? Fonts.system(size, style.fontWeight)
        default:
            f =
                Fonts.family(style.family, weight: NodeTextStyle.managerWeight(style.weight), size: size)
                ?? Fonts.system(size, style.fontWeight)
        }
        if style.italic { f = Fonts.adding(.traitItalic, to: f) }
        if let cjk { f = Fonts.cascading(f, to: cjk) }
        return f
    }

    static let weights: [NodeTypography.Weight] = [.regular, .medium, .semibold, .bold, .heavy]

    static func describe(_ f: CTFont) -> String {
        "\(CTFontCopyPostScriptName(f)) \(CTFontGetSize(f)) \(CTFontGetSymbolicTraits(f).rawValue)"
    }

    /// Every family the format panel offers kinds of, at every weight, upright and italic,
    /// with and without a CJK fallback: the same font, by CoreText's own equality.
    @Test func sceneFontsResolveToTheFontsBuiltBefore() {
        let families = ["system", "mono", "serif", "rounded", "hand", "Georgia", "Avenir Next", "No Such Family"]
        var style = NodeTextStyle(typography: .for(.main), monospaced: false)
        var count = 0
        for family in families {
            for weight in Self.weights {
                for italic in [false, true] {
                    for cjk in [nil, "PingFang SC"] as [String?] {
                        style.family = family
                        style.weight = weight
                        style.italic = italic
                        style.fontSize = 15
                        var spec = style.sceneFont
                        if spec.changes.last.map({ if case .cascade = $0 { true } else { false } }) == true {
                            spec.changes.removeLast()
                        }
                        if let cjk { spec = spec.cascading(to: cjk) }
                        let now = CoreTextEngine.font(spec)
                        let then = Self.before(style, cjk: cjk)
                        #expect(
                            CFEqual(now, then),
                            "\(family) \(weight) italic \(italic) \(cjk ?? "-"): \(Self.describe(now)) against \(Self.describe(then))"
                        )
                        count += 1
                    }
                }
            }
        }
        #expect(count == families.count * Self.weights.count * 4)
    }

    /// A mark's bold or italic goes on the font of the text where the mark starts, the
    /// topic's own or an earlier mark's, and covers the whole mark, as it did when the font
    /// was read back from the text. So an italic mark starting inside a bold one is bold
    /// italic to its end, past the bold mark's.
    ///
    /// In Helvetica Neue, whose regular, bold, italic and bold italic are four faces: the
    /// system font's medium weight has no separate bold face, so with it the marks can't be
    /// told apart.
    @Test func marksBuildOnEarlierMarks() {
        var style = NodeTextStyle(typography: .for(.main), monospaced: false)
        style.family = "Helvetica Neue"
        style.weight = .regular
        let marks = [
            TextMark(start: 0, length: 6, bold: true), TextMark(start: 3, length: 6, italic: true),
        ]
        let s = style.attributed("abcdefghij", marks: marks, color: .fixed(CGColor(gray: 0, alpha: 1)))
        let base = style.font
        let bold = Fonts.adding(.traitBold, to: base)
        let italic = Fonts.adding(.traitItalic, to: base)
        let boldItalic = Fonts.adding(.traitItalic, to: bold)
        // Four faces, or this test proves nothing.
        let faces = [base, bold, italic, boldItalic].map { CTFontCopyPostScriptName($0) as String }
        #expect(Set(faces).count == 4, "\(faces)")
        func font(at i: Int) -> CTFont { s.attribute(TextKey.font, at: i, effectiveRange: nil) as! CTFont }
        #expect(CFEqual(font(at: 0), bold))
        #expect(CFEqual(font(at: 3), boldItalic))
        // Past the bold mark, still the italic mark's bold italic.
        #expect(CFEqual(font(at: 7), boldItalic))
        #expect(CFEqual(font(at: 8), boldItalic))
        #expect(CFEqual(font(at: 9), base))
    }

    /// A technical caption's width is a `CTLine`'s, tracked 1.2.
    @Test func lineWidthIsCoreTextsTrackedLine() {
        let caption = "HTTPS · 443"
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): Fonts.mono(9.5, .medium),
            NSAttributedString.Key(kCTKernAttributeName as String): 1.2,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: attributes))
        let a = CoreTextEngine.shared.lineWidth(caption, font: .mono(9.5, .medium), kern: 1.2)
        let b = CTLineGetTypographicBounds(line, nil, nil, nil)
        #expect(Double(a) == b)
    }

    @Test func metricsAreCoreTexts() {
        for f in [SceneFont.system(14), .mono(11, .bold), .system(20, .heavy, design: .rounded)] {
            let m = CoreTextEngine.shared.metrics(f)
            #expect(m.ascender == CTFontGetAscent(f.ctFont))
            #expect(m.descender == -CTFontGetDescent(f.ctFont))
            #expect(m.lineHeight == Fonts.lineHeight(f.ctFont))
        }
    }

    // MARK: The browser's engine

    /// Every character 0.6 em wide; ascent 0.8 em, descent 0.2.
    struct FixedCanvas: CanvasTextMeasuring {
        func measureText(_ text: String, font: String) -> CanvasTextMetrics {
            let size = font.split(separator: " ").first { $0.hasSuffix("px") }.flatMap { Double($0.dropLast(2)) } ?? 0
            return CanvasTextMetrics(
                width: 0.6 * size * Double(text.count), fontAscent: 0.8 * size, fontDescent: 0.2 * size)
        }
    }

    static let canvas = CanvasTextEngine(canvas: FixedCanvas())

    @Test func fontsAreCSS() {
        #expect(CanvasTextEngine.css(.system(14)) == "400 14px system-ui, -apple-system, sans-serif")
        #expect(
            CanvasTextEngine.css(.mono(10.5, .semibold)) == "600 10.5px ui-monospace, \"SF Mono\", Menlo, monospace")
        #expect(
            CanvasTextEngine.css(SceneFont.system(12, design: .serif).bold.italic)
                == "italic 700 12px ui-serif, \"New York\", serif")
        #expect(
            CanvasTextEngine.css(SceneFont(.family("Avenir Next", weight: 9, fallback: .bold), size: 13))
                == "700 13px \"Avenir Next\", system-ui, sans-serif")
        #expect(
            CanvasTextEngine.css(
                SceneFont(.named(["Noteworthy-Light", "ChalkboardSE-Regular"], fallback: .regular), size: 16)
                    .cascading(to: "PingFang SC"))
                == "400 16px \"Noteworthy-Light\", \"ChalkboardSE-Regular\", \"PingFang SC\", system-ui, sans-serif")
        #expect(
            CanvasTextEngine.css(SceneFont.system(14).cascading(to: "PingFang SC"))
                == "400 14px system-ui, -apple-system, \"PingFang SC\", sans-serif")
    }

    @Test func canvasEngineWrapsWordsAsTextKitDoes() {
        let e = Self.canvas
        let font = e.font(.system(10))
        func rect(_ s: String, width: CGFloat, lineHeight: Double? = nil) -> CGRect {
            var attrs: [NSAttributedString.Key: Any] = [TextKey.font: font]
            if let lineHeight { attrs[TextKey.paragraph] = TextParagraph(lineHeight: lineHeight) }
            return e.boundingRect(
                NSAttributedString(string: s, attributes: attrs), size: CGSize(width: width, height: 1e9),
                options: [.lineFragmentOrigin])
        }
        // 6 px a character; a line is 8 + 2 = 10 px.
        #expect(rect("one two", width: 1000) == CGRect(x: 0, y: 0, width: 42, height: 10))
        // "one " hangs its space on the first line, clipped to the wrap width.
        #expect(rect("one two", width: 30) == CGRect(x: 0, y: 0, width: 24, height: 20))
        #expect(rect("one two", width: 30, lineHeight: 17).height == 34)
        // A word wider than the line breaks between characters.
        #expect(rect("abcdefghij", width: 30) == CGRect(x: 0, y: 0, width: 30, height: 20))
        #expect(rect("one\ntwo", width: 1000).height == 20)
        // Unwrapped, one line however long.
        let one = e.size(NSAttributedString(string: "one two three", attributes: [TextKey.font: font]))
        #expect(one == CGSize(width: 78, height: 10))
        #expect(e.lineWidth("ABC", font: .mono(10), kern: 1.2) == 18 + 3.6)
    }

    /// The topic measurer runs on the browser's engine: fonts from it, and its balanced
    /// wrapping over its widths.
    @Test @MainActor func topicsMeasureWithTheCanvasEngine() {
        var style = NodeTextStyle(typography: .for(.sub), monospaced: false)
        style.maxWidth = 100
        style.lineHeight = 18
        let e = Self.canvas
        let px = 0.6 * style.fontSize
        let short = NodeMeasurer.measure("Plan", style: style, marks: [], engine: e)
        #expect(short == CGSize(width: ceil(4 * px), height: 18))
        // Twenty characters don't fit in 100: two balanced lines of ten.
        let long = NodeMeasurer.measure("aaaa bbbb cccc dddd e", style: style, marks: [], engine: e)
        #expect(long.height == 36)
        #expect(long.width < 100)
        let attr = style.attributed("x", marks: [], color: .fixed(CGColor(gray: 0, alpha: 1)), engine: e)
        #expect(
            attr.attribute(TextKey.font, at: 0, effectiveRange: nil) as? String == e.font(style.sceneFont) as? String)
    }
}
