import CoreGraphics
import Foundation

/// What a browser canvas says about a string in a font: the parts of
/// `CanvasRenderingContext2D.measureText`'s `TextMetrics` the engine uses.
public struct CanvasTextMetrics: Hashable, Sendable {
    /// `width`: the advance of the whole string.
    public var width: CGFloat
    /// `fontBoundingBoxAscent`: the font's ascent, the same for any string.
    public var fontAscent: CGFloat
    /// `fontBoundingBoxDescent`, positive downwards.
    public var fontDescent: CGFloat

    public init(width: CGFloat, fontAscent: CGFloat, fontDescent: CGFloat) {
        self.width = width
        self.fontAscent = fontAscent
        self.fontDescent = fontDescent
    }
}

/// A browser canvas's text measurement: sets the 2D context's `font` to a CSS font and
/// calls `measureText`.
///
/// TODO(OPN-154): the WebAssembly host implements this over JavaScriptKit, with one
/// offscreen canvas's 2D context (`ctx.font = font; ctx.measureText(text)`), and installs
/// `CanvasTextEngine(canvas:)` with `TextEngines.install(_:)` before it builds a scene.
/// No WebAssembly Swift SDK is installed here, so nothing calls into a browser yet; the
/// tests measure with a stand-in canvas.
public protocol CanvasTextMeasuring: Sendable {
    func measureText(_ text: String, font: String) -> CanvasTextMetrics
}

/// The text engine in a browser (OPN-152): fonts are CSS fonts, and text is laid out by
/// measuring its words with a canvas and wrapping them as TextKit's string drawing does,
/// the way M47a's spike measured topics (D386). Its sizes agree with the Mac's for most
/// system-font topics but not all; the spike measured 90% for the system font and far less
/// for serif, rounded and monospaced text in Chromium, which can't reach those designs.
///
/// Not yet done, each a TODO below: formulas (left as their source), ellipsis truncation
/// (it measures only), and right-to-left text.
public struct CanvasTextEngine: TextEngine {
    public let canvas: any CanvasTextMeasuring
    private let cache = WidthCache()

    public init(canvas: any CanvasTextMeasuring) {
        self.canvas = canvas
    }

    /// What the font's metrics are asked with: they're the font's, the same for any text.
    static let metricsSample = "M"

    /// Text with no font is in Helvetica 12, as AppKit's and UIKit's is.
    static let defaultFont = "400 12px Helvetica, sans-serif"

    // MARK: Fonts

    /// The CSS font for a `SceneFont`: `[italic] <weight> <size>px <families>`. The
    /// system designs map to CSS's `ui-*` generic families where the browser has them.
    public static func css(_ f: SceneFont) -> String {
        // The font's own candidates (any of which is the font CoreText would build), then
        // the families that stand in when none of them is installed.
        var weight: Int
        let own: [String]
        let fallbacks: [String]
        switch f.face {
        case .system(let w, let design):
            weight = cssWeight(w)
            switch design {
            case .default: (own, fallbacks) = (["system-ui", "-apple-system"], ["sans-serif"])
            case .serif: (own, fallbacks) = (["ui-serif", "\"New York\""], ["serif"])
            case .rounded: (own, fallbacks) = (["ui-rounded", "\"SF Pro Rounded\""], ["system-ui", "sans-serif"])
            case .monospaced: (own, fallbacks) = (["ui-monospace", "\"SF Mono\"", "Menlo"], ["monospace"])
            }
        case .named(let names, let fallback):
            weight = cssWeight(fallback)
            (own, fallbacks) = (names.map(quoted), ["system-ui", "sans-serif"])
        case .family(let name, let managerWeight, _):
            weight = cssWeight(managerWeight: managerWeight)
            (own, fallbacks) = ([quoted(name)], ["system-ui", "sans-serif"])
        }
        var italic = false
        var cascade: [String] = []
        for c in f.changes {
            switch c {
            case .bold: weight = max(weight, 700)
            case .italic: italic = true
            case .cascade(let family): cascade.append(quoted(family))
            }
        }
        // A cascade family comes after every one of the font's own candidates, which keep
        // their order, and before the stand-ins: it's tried for the characters the font
        // lacks, as CoreText's cascade list is. CSS tries families in list order.
        let families = own + cascade + fallbacks
        let size = f.size == f.size.rounded() ? String(Int(f.size)) : String(Double(f.size))
        return (italic ? "italic " : "") + "\(weight) \(size)px " + families.joined(separator: ", ")
    }

    static func cssWeight(_ w: FontWeight) -> Int {
        switch w {
        case .regular: 400
        case .medium: 500
        case .semibold: 600
        case .bold: 700
        case .heavy: 800
        }
    }

    /// `NSFontManager`'s 0–15 weight as a CSS weight (5 is 400, 9 is 700).
    static func cssWeight(managerWeight w: Int) -> Int {
        switch w {
        case ...2: 100
        case 3: 200
        case 4: 300
        case 5: 400
        case 6: 500
        case 7, 8: 600
        case 9, 10: 700
        case 11, 12: 800
        default: 900
        }
    }

    private static func quoted(_ family: String) -> String {
        "\"" + family.replacingOccurrences(of: "\"", with: "") + "\""
    }

    public func font(_ f: SceneFont) -> Any { Self.css(f) }

    public func metrics(_ f: SceneFont) -> FontMetrics { metrics(css: Self.css(f)) }

    func metrics(css: String) -> FontMetrics {
        let m = canvas.measureText(Self.metricsSample, font: css)
        // Canvas metrics have no leading.
        return FontMetrics(ascender: m.fontAscent, descender: -m.fontDescent, leading: 0)
    }

    // MARK: Measuring

    public func boundingRect(_ text: StyledText, size: CGSize, options: TextOptions) -> CGRect {
        let wraps = options.contains(.lineFragmentOrigin)
        let lines = layout(text, width: wraps ? size.width : .greatestFiniteMagnitude)
        let width = lines.map(\.width).max() ?? 0
        let height = wraps ? lines.reduce(0) { $0 + $1.height } : (lines.first?.height ?? 0)
        return CGRect(x: 0, y: 0, width: width, height: height)
    }

    public func size(_ text: StyledText) -> CGSize {
        boundingRect(
            text, size: CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude), options: []
        )
        .size
    }

    public func lineWidth(_ text: String, font: SceneFont, kern: CGFloat) -> CGFloat {
        width(text, css: Self.css(font)) + kern * CGFloat(text.count)
    }

    // MARK: Formulas

    // TODO(OPN-154): typeset with MathJax in the page, which the viewer already loads, and
    // hand the glyphs back as `MathRun`s. Until then formulas show their source.
    public var formulaGeneration: Int { 0 }

    public func formulaBlock(
        _ source: String, base: [NSAttributedString.Key: Any], font: SceneFont, errorColor: TextColorValue
    ) -> StyledText {
        NSAttributedString(string: source, attributes: base)
    }

    public func typesetFormulas(in text: NSMutableAttributedString, font: SceneFont, errorColor: TextColorValue) {}

    // MARK: Layout

    /// A piece of one run: its text, CSS font and tracking.
    private struct Piece {
        var text: String
        var css: String
        var kern: CGFloat
    }

    private enum Token {
        case word([Piece])
        case space([Piece])
        case newline(css: String)
    }

    struct Line: Equatable {
        var width: CGFloat
        var height: CGFloat
    }

    /// Lines as TextKit's word wrapping makes them: words never split unless one alone is
    /// wider than the line, spaces hang at the end of a line (counted in its width, which is
    /// clipped to the wrap width), and a newline always breaks. A line is the paragraph's
    /// fixed height when it has one, else its tallest font's.
    func layout(_ text: StyledText, width maxWidth: CGFloat) -> [Line] {
        guard text.length > 0 else { return [] }
        let paragraph = text.attribute(TextKey.paragraph, at: 0, effectiveRange: nil) as? TextParagraph
        var lines: [Line] = []
        var lineWidth: CGFloat = 0
        var lineFonts: Set<String> = []
        var hasWord = false

        func finish(_ fallback: String) {
            if lineFonts.isEmpty { lineFonts.insert(fallback) }
            let height =
                paragraph?.lineHeight.map { CGFloat($0) }
                ?? lineFonts.map { metrics(css: $0).lineHeight }.max() ?? 0
            lines.append(Line(width: min(lineWidth, maxWidth), height: height))
            lineWidth = 0
            lineFonts = []
            hasWord = false
        }

        var lastFont = Self.defaultFont
        for token in tokens(text) {
            switch token {
            case .newline(let css):
                lineFonts.insert(css)
                finish(css)
                lastFont = css
            case .space(let pieces):
                lineWidth += width(pieces)
                for p in pieces { lineFonts.insert(p.css) }
                lastFont = pieces.last?.css ?? lastFont
            case .word(let pieces):
                let w = width(pieces)
                if hasWord, lineWidth + w > maxWidth { finish(lastFont) }
                if w > maxWidth {
                    // Too wide for any line: broken between characters.
                    for (piece, character) in pieces.flatMap({ p in p.text.map { (p, $0) } }) {
                        let cw = width(String(character), css: piece.css) + piece.kern
                        if lineWidth > 0, lineWidth + cw > maxWidth { finish(piece.css) }
                        lineWidth += cw
                        lineFonts.insert(piece.css)
                        hasWord = true
                    }
                } else {
                    lineWidth += w
                    for p in pieces { lineFonts.insert(p.css) }
                    hasWord = true
                }
                lastFont = pieces.last?.css ?? lastFont
            }
        }
        if hasWord || lineWidth > 0 || !lineFonts.isEmpty || lines.isEmpty { finish(lastFont) }
        return lines
    }

    /// The text as words, runs of spaces and newlines, each made of the pieces of the runs
    /// it spans (a word in two fonts is one word).
    private func tokens(_ text: StyledText) -> [Token] {
        enum Kind { case word, space }
        var out: [Token] = []
        var kind: Kind?
        var pieces: [Piece] = []
        func close() {
            guard let k = kind, !pieces.isEmpty else { return }
            out.append(k == .word ? .word(pieces) : .space(pieces))
            pieces = []
            kind = nil
        }
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attrs, range, _ in
            let css = attrs[TextKey.font] as? String ?? Self.defaultFont
            let kern = CGFloat((attrs[TextKey.kern] as? NSNumber)?.doubleValue ?? 0)
            let run = (text.string as NSString).substring(with: range)
            for character in run {
                if character.isNewline {
                    close()
                    out.append(.newline(css: css))
                    continue
                }
                let k: Kind = character == " " || character == "\t" ? .space : .word
                if k != kind { close() }
                kind = k
                if let last = pieces.last, last.css == css, last.kern == kern {
                    pieces[pieces.count - 1].text.append(character)
                } else {
                    pieces.append(Piece(text: String(character), css: css, kern: kern))
                }
            }
        }
        close()
        return out
    }

    private func width(_ pieces: [Piece]) -> CGFloat {
        pieces.reduce(0) { $0 + width($1.text, css: $1.css) + $1.kern * CGFloat($1.text.count) }
    }

    /// A string's advance, asked of the canvas once per string and font.
    func width(_ text: String, css: String) -> CGFloat {
        let key = WidthCache.Key(text: text, css: css)
        if let w = cache[key] { return w }
        let w = canvas.measureText(text, font: css).width
        cache[key] = w
        return w
    }

    /// Widths already asked of the canvas: a map measures the same words over and over.
    private final class WidthCache: @unchecked Sendable {
        struct Key: Hashable {
            var text: String
            var css: String
        }
        private let lock = NSLock()
        private var widths: [Key: CGFloat] = [:]
        subscript(key: Key) -> CGFloat? {
            get { lock.withLock { widths[key] } }
            set {
                lock.withLock {
                    if widths.count > 50_000 { widths.removeAll(keepingCapacity: true) }
                    widths[key] = newValue
                }
            }
        }
    }
}
