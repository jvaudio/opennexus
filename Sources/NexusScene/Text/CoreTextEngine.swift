import CoreGraphics
import CoreText
import Foundation
import NexusCore

/// The text engine on Apple platforms (OPN-152): fonts are built with CoreText (`Fonts`),
/// text is measured by the platform's own engine (TextKit on the Mac, UIKit's on the iPad,
/// `CoreTextGraphics` elsewhere), and formulas are typeset by MathJax (`MathText`). It is
/// what the scene builder used before fonts were put behind `TextEngine`, call for call,
/// so maps measure, draw and export as they did.
public struct CoreTextEngine: TextEngine {
    public static let shared = CoreTextEngine()

    /// Measures with this engine; nil measures with `Graphics.platform` at the time.
    /// Fonts always come from `Graphics.platform`, as they did before (NexusSceneTests
    /// compare CoreText's measurements with TextKit's over the same fonts).
    private let graphics: (any PlatformGraphics)?

    public init(measuringWith graphics: (any PlatformGraphics)? = nil) {
        self.graphics = graphics
    }

    private var platform: any PlatformGraphics { graphics ?? Graphics.platform }

    /// The `CTFont` a `SceneFont` names. Built once per font: a descriptor with a cascade
    /// list is costly, and every topic's style asks for its font several times per update.
    public static func font(_ f: SceneFont) -> CTFont {
        if let font = fonts[f] { return font }
        let font = Fonts.make(f)
        fonts[f] = font
        return font
    }

    private static let fonts = FontCache()

    /// CTFont is immutable once made, so sharing it across threads under a lock is safe.
    private final class FontCache: @unchecked Sendable {
        private let lock = NSLock()
        private var fonts: [SceneFont: CTFont] = [:]
        subscript(key: SceneFont) -> CTFont? {
            get { lock.withLock { fonts[key] } }
            set { lock.withLock { fonts[key] = newValue } }
        }
    }

    public func font(_ f: SceneFont) -> Any { Self.font(f) }

    public func metrics(_ f: SceneFont) -> FontMetrics { Fonts.metrics(Self.font(f)) }

    public func boundingRect(_ text: StyledText, size: CGSize, options: TextOptions) -> CGRect {
        if MathText.contains(text) {
            let wraps = options.contains(.lineFragmentOrigin) && size.width < 1e6
            return CGRect(origin: .zero, size: MathLayout(text, width: wraps ? size.width : nil).size)
        }
        return platform.boundingRect(text, size: size, options: options)
    }

    public func size(_ text: StyledText) -> CGSize {
        MathText.contains(text) ? MathLayout(text, width: nil).size : platform.size(text)
    }

    /// A `CTLine`'s typographic width, with CoreText's own kerning attribute.
    public func lineWidth(_ text: String, font: SceneFont, kern: CGFloat) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): Self.font(font),
            NSAttributedString.Key(kCTKernAttributeName as String): kern,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    public var formulaGeneration: Int { MathEngine.shared.generation }

    public func formulaBlock(
        _ source: String, base: [NSAttributedString.Key: Any], font: SceneFont, errorColor: TextColorValue
    ) -> StyledText {
        MathText.block(source, base: base, font: Self.font(font), errorColor: errorColor)
    }

    public func typesetFormulas(in text: NSMutableAttributedString, font: SceneFont, errorColor: TextColorValue) {
        MathText.typeset(text, font: Self.font(font), errorColor: errorColor)
    }
}

extension SceneFont {
    /// The `CTFont` this names, for code that draws with CoreText.
    public var ctFont: CTFont { CoreTextEngine.font(self) }
}

extension NodeTextStyle {
    /// The topic's font as CoreText builds it, for the Mac's and iPad's editors and the
    /// SVG writer.
    public var font: CTFont { sceneFont.ctFont }
}

extension NodeMeasurer {
    /// The measurement with a given platform engine (NexusSceneTests compares CoreText's
    /// with TextKit's).
    package static func measure(_ text: String, style: NodeTextStyle, marks: [TextMark], engine: any PlatformGraphics)
        -> CGSize
    {
        measure(text, style: style, marks: marks, engine: CoreTextEngine(measuringWith: engine))
    }
}

extension TextAttributes {
    /// Attributes in a `CTFont`, for code that builds its own CoreText fonts.
    public init(
        font: CTFont, color: TextColorValue? = nil, paragraph: TextParagraph? = nil, baselineOffset: Double? = nil,
        kern: Double? = nil, underline: Bool = false, strikethrough: Bool = false
    ) {
        self.init(
            fontValue: font, color: color, paragraph: paragraph, baselineOffset: baselineOffset, kern: kern,
            underline: underline, strikethrough: strikethrough)
    }
}

extension NSAttributedString {
    /// Styled text in one font, otherwise plain.
    public convenience init(_ string: String, font: CTFont) {
        self.init(string: string, attributes: [TextKey.font: font])
    }
}

extension String {
    /// The unwrapped size of this string in a font, as `size(withAttributes:)` gives it.
    public func size(in font: CTFont) -> CGSize {
        NSAttributedString(self, font: font).lineSize
    }

    /// The unwrapped width of this string in a font, as `size(withAttributes:)` gives it.
    public func width(in font: CTFont) -> CGFloat { size(in: font).width }
}
