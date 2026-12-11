import CoreGraphics
import Foundation

/// The colours that follow the system's appearance (light, dark, more contrast) and so
/// can only be resolved by the platform, at draw time.
public enum SystemColor: String, Sendable, CaseIterable {
    case label, secondaryLabel, accent, teal, red, gray, white, clear
}

/// How text is laid out when measured or drawn in a rect (TextKit's string drawing options).
public struct TextOptions: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// Wrap to the rect's width and stack lines from its top.
    public static let lineFragmentOrigin = TextOptions(rawValue: 1 << 0)
    /// Use the font's leading in line heights.
    public static let fontLeading = TextOptions(rawValue: 1 << 1)
    /// End the last line that fits with an ellipsis.
    public static let truncatesLastLine = TextOptions(rawValue: 1 << 2)
}

/// Everything the scene builder asks of a platform's text (OPN-152): its fonts, their
/// metrics, how much room styled text takes, and formulas typeset into text. The builder
/// names fonts as `SceneFont`s and never sees a platform's font object, so it builds
/// wherever an engine is installed.
///
/// - `CoreTextEngine` (Mac and iPad, and the CLI and tests): fonts are CoreText's, text is
///   measured by the installed `PlatformGraphics` (TextKit on the Mac, UIKit's on the
///   iPad, CoreText elsewhere) and formulas by MathJax through `MathText`.
/// - `CanvasTextEngine` (browser): fonts are CSS fonts and text is measured with a canvas's
///   `measureText`.
///
/// Styled text carries `font(_:)`'s value under `TextKey.font`, so an engine reads back
/// only fonts it made itself.
public protocol TextEngine: Sendable {
    /// The value styled text carries under `TextKey.font` for a font.
    func font(_ f: SceneFont) -> Any
    /// The font's vertical metrics.
    func metrics(_ f: SceneFont) -> FontMetrics
    /// `boundingRect(with:options:)`. Text with typeset formulas is laid out as it's drawn.
    func boundingRect(_ text: StyledText, size: CGSize, options: TextOptions) -> CGRect
    /// `size()`: one line, unwrapped.
    func size(_ text: StyledText) -> CGSize
    /// One line's typographic width, with `kern` added after each character (a technical
    /// caption's tracking).
    func lineWidth(_ text: String, font: SceneFont, kern: CGFloat) -> CGFloat

    /// Moves on each time a formula finishes typesetting, so a size measured while a
    /// formula still showed its source gives way.
    var formulaGeneration: Int { get }
    /// Text in `/math`: the whole source as one display formula, on `base`'s attributes.
    func formulaBlock(
        _ source: String, base: [NSAttributedString.Key: Any], font: SceneFont, errorColor: TextColorValue
    ) -> StyledText
    /// Typesets the `$…$` and `$$…$$` in `text`, set in `font`.
    func typesetFormulas(in text: NSMutableAttributedString, font: SceneFont, errorColor: TextColorValue)
}

/// The text engine every scene in this process builds with.
public enum TextEngines {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var installed: (any TextEngine)?
    nonisolated(unsafe) private static var installs = 0

    /// The engine installed, else the platform's own: CoreText's where there is one.
    public static var current: any TextEngine { installation.engine }

    /// The current engine and how many installs there have been, read together, so what's
    /// measured with an engine can be told from what was measured with an earlier one.
    public static var installation: (engine: any TextEngine, revision: Int) {
        let (e, revision) = lock.withLock { (installed, installs) }
        return (e ?? platformEngine, revision)
    }

    private static var platformEngine: any TextEngine {
        // NO_CORETEXT: scripts/build-scene-portable.sh builds the builder without CoreText on a Mac.
        #if canImport(CoreText) && !NO_CORETEXT
        return CoreTextEngine.shared
        #else
        // TODO(OPN-154): the WebAssembly host installs a `CanvasTextEngine` before it builds
        // a scene. Until then there's no engine to fall back on.
        preconditionFailure("No text engine: install one with TextEngines.install(_:) before building a scene")
        #endif
    }

    /// Installs an engine for every scene in this process (later calls replace it; nil
    /// goes back to the platform's own).
    public static func install(_ e: (any TextEngine)?) {
        lock.withLock {
            installed = e
            installs += 1
        }
    }
}
