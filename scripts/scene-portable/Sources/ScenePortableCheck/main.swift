// Builds scenes with the browser's text engine (OPN-152): NexusScene's builder compiled
// without CoreText, measuring through `CanvasTextEngine` over a stand-in canvas, as a page
// will over a real one. A debug build, so assertions are on. `scripts/build-scene-portable.sh`
// runs it after the build; it stops with an error naming each failure, if any.
import CoreGraphics
import Foundation
import NexusCore
import NexusScene
import NexusTheme

/// A canvas whose every character advances 0.6 em, with an ascent of 0.8 em and a descent
/// of 0.2: enough to check that sizes come from it and wrap as they should.
final class StandInCanvas: CanvasTextMeasuring, @unchecked Sendable {
    /// Each character's advance, in ems.
    let advance: Double
    init(advance: Double = 0.6) { self.advance = advance }

    private let lock = NSLock()
    private var calls = 0
    var asked: Int { lock.withLock { calls } }

    func measureText(_ text: String, font: String) -> CanvasTextMetrics {
        lock.withLock { calls += 1 }
        // "[italic] <weight> <size>px <families>"
        let size = font.split(separator: " ").first { $0.hasSuffix("px") }.flatMap { Double($0.dropLast(2)) } ?? 12
        return CanvasTextMetrics(width: advance * size * Double(text.count), fontAscent: 0.8 * size, fontDescent: 0.2 * size)
    }
}

var failures: [String] = []
@MainActor func check(_ ok: Bool, _ what: String) {
    if !ok { failures.append(what) }
}

let canvas = StandInCanvas()
TextEngines.install(CanvasTextEngine(canvas: canvas))

// The engine installed is the one the builder measures with, and its fonts are CSS.
let font = TextEngines.current.font(.system(14, .semibold))
check(font as? String == "600 14px system-ui, -apple-system, sans-serif", "the system font as CSS: \(font)")
check("Hello".width(in: .mono(10)) == 30, "five characters at 10 px: \("Hello".width(in: .mono(10)))")

// A map: a central topic, a short one, a long one that wraps, and one in a named family.
var editor = CanvasEditor(DocumentModel.blank().canvases["c1"]!)
let root = editor.canvas.root
let short = try editor.addChild(of: root, text: "Plan")
let long = try editor.addChild(of: root, text: String(repeating: "Quarterly review of the roadmap ", count: 4))
let named = try editor.addChild(of: root, text: "Noted")
let env = StyleEnvironment(theme: .classic, canvasStyle: editor.canvas.style)
// Top-level code runs on the main actor, as the builder's measurer must.
let scene = SceneBuilder(measurer: NodeMeasurer()).build(editor.canvas, env: env)

check(canvas.asked > 0, "the builder never asked the canvas")
check(scene.nodes.count == editor.canvas.nodes.count, "\(scene.nodes.count) of \(editor.canvas.nodes.count) topics placed")
for (id, n) in scene.nodes {
    check(n.frame.rect.width > 0 && n.frame.rect.height > 0, "topic \(id) has no size: \(n.frame.rect)")
}
if let s = scene.nodes[short]?.frame.rect, let l = scene.nodes[long]?.frame.rect, let n = scene.nodes[named]?.frame.rect {
    check(l.width > s.width, "the long topic isn't wider than the short one: \(l.width) ≤ \(s.width)")
    check(l.height > s.height, "the long topic didn't wrap: \(l.height) ≤ \(s.height)")
    check(n.width > s.width, "five characters aren't wider than four: \(n.width) ≤ \(s.width)")
} else {
    failures.append("a topic is missing from the scene")
}
check(!scene.bounds.isNull, "the scene has no bounds")

// A measurer kept across an install measures again with the new engine, plain text included.
let measurer = NodeMeasurer()
let style = NodeTextStyle(typography: NodeTypography.for(.sub), monospaced: false)
let before = measurer.textSize("Plan", style: style)
TextEngines.install(CanvasTextEngine(canvas: StandInCanvas(advance: 0.9)))
let after = measurer.textSize("Plan", style: style)
check(after.width > before.width, "a size measured before an install was kept: \(before.width) then \(after.width)")
check(measurer.textSize("Plan", style: style) == after && measurer.hits == 1, "the same engine's size wasn't reused")
TextEngines.install(CanvasTextEngine(canvas: canvas))

if failures.isEmpty {
    print("ScenePortableCheck: \(scene.nodes.count) topics laid out with the canvas engine (\(canvas.asked) measurements)")
} else {
    for f in failures { print("ScenePortableCheck: \(f)") }
    exit(1)
}
