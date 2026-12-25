import AppKit
import Carbon.HIToolbox
import NexusCore
import NexusKeys

@testable import NexusCanvas
@testable import NexusScene

/// Runs the main run loop for `seconds` of the time the Mac is awake: a sleep in the middle
/// doesn't use the wait up, as a deadline on the wall clock would (D734).
@MainActor
func runMainLoop(for seconds: Double) {
    let end = SuspendingClock.now + .seconds(seconds)
    while SuspendingClock.now < end {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: (end - SuspendingClock.now) / .seconds(1)))
    }
}

/// A real canvas in an offscreen window, driven by synthesized key events through the
/// same `keyDown` path the app uses (minus the menu bar, so the registry fallback is
/// exercised too).
@MainActor
final class CanvasHarness {
    let store: DocumentStore
    let undo = StackUndoRegistrar()
    let controller: CanvasController
    let host: CanvasHostView
    let window: NSWindow

    /// `onDevice` stands in for Apple's model behind the document's own router.
    init(
        model: DocumentModel = .blank(), width: CGFloat = 1440, height: CGFloat = 860,
        onDevice: (any AIEngine)? = nil
    ) {
        store = onDevice.map { DocumentStore(model: model, onDevice: $0) } ?? DocumentStore(model: model)
        store.undoRegistrar = undo
        controller = CanvasController(store: store)
        // The controller reaches the platform through its host (M47a): a memory one here.
        controller.host = MemoryCanvasHost()
        // Themes render as named, whatever the Mac's appearance (deterministic goldens).
        let prefs = Preferences.isolated()
        prefs.set("appearance.followSystem", false)
        controller.prefs = prefs
        host = CanvasHostView(controller: controller)
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        host.canvasView.reduceMotionOverride = true
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        window.makeFirstResponder(host.canvasView)
    }

    var canvas: Canvas { controller.canvas }

    func text(_ id: NodeID) -> String { canvas.nodes[id]?.text ?? "∅" }

    /// Sends one chord, e.g. `"tab"`, `"shift+return"`, `"opt+cmd+up"`.
    /// `after`: stamped that many seconds from now. `isRepeat`: a held key's.
    func press(_ spec: String, after: TimeInterval = 0, isRepeat: Bool = false) {
        guard let e = event(spec, after: after, isRepeat: isRepeat) else { return }
        (window.firstResponder as? NSResponder ?? host.canvasView).keyDown(with: e)
    }

    /// The same, as the window offers a ⌘-chord to its views before the menu bar and `keyDown` get
    /// it. Whether one of them took it.
    func pressEquivalent(_ spec: String, after: TimeInterval = 0, isRepeat: Bool = false) -> Bool {
        event(spec, after: after, isRepeat: isRepeat).map { window.performKeyEquivalent(with: $0) } ?? false
    }

    private func event(_ spec: String, after: TimeInterval, isRepeat: Bool) -> NSEvent? {
        guard let chord = KeyChord(spec), let code = chord.keyCode else { fatalError("bad key \(spec)") }
        let chars: String =
            switch chord.key {
            case .character(let c): String(c)
            case .tab: "\t"
            case .return: "\r"
            case .escape: "\u{1B}"
            case .space: " "
            case .delete: "\u{7F}"
            case .up: "\u{F700}"
            case .down: "\u{F701}"
            case .left: "\u{F702}"
            case .right: "\u{F703}"
            default: ""
            }
        return event(
            chars: chars, keyCode: code, flags: chord.eventModifierFlags, after: after, isRepeat: isRepeat)
    }

    /// The US key a shifted punctuation character is typed on.
    static let shifted: [Character: Character] = [
        "+": "=", "_": "-", "*": "8", "(": "9", ")": "0", "|": "\\", ">": ".", "<": ",", ":": ";", "~": "`",
        "\"": "'", "{": "[", "}": "]", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "?": "/",
    ]

    /// Types printable text one key at a time, on the key a US keyboard types it with.
    func type(_ text: String) {
        for ch in text {
            let s = String(ch)
            let lower = s.lowercased()
            let base = Self.shifted[ch].map(String.init) ?? lower
            let code = KeyChord.ansi.first { String($0.value) == base }?.key ?? kVK_Space
            let flags: NSEvent.ModifierFlags = s != base ? [.shift] : []
            guard let e = event(chars: s, keyCode: UInt16(code), flags: flags) else { continue }
            (window.firstResponder as? NSResponder ?? host.canvasView).keyDown(with: e)
        }
    }

    private func event(
        chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags, after: TimeInterval = 0, isRepeat: Bool = false
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime + after, windowNumber: window.windowNumber, context: nil,
            characters: chars, charactersIgnoringModifiers: chars, isARepeat: isRepeat, keyCode: keyCode)
    }

    /// Captures the window as the compositor draws it (for visual review). Shows the
    /// window briefly, lets Core Animation commit, then uses `screencapture`.
    func snapshot(to url: URL) {
        window.setFrameOrigin(NSPoint(x: 40, y: 40))
        window.orderFrontRegardless()
        runMainLoop(for: 0.6)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", url.path]
        try? p.run()
        p.waitUntilExit()
    }

    /// Renders the canvas layer tree offscreen (no window server needed), at `scale`.
    func renderOffscreen(scale: CGFloat = 1) -> NSBitmapImageRep? {
        host.layoutSubtreeIfNeeded()
        let size = host.canvasView.bounds.size
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0),
            let ctx = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        let cg = ctx.cgContext
        cg.scaleBy(x: scale, y: scale)
        // Offscreen, AppKit has not flipped the hosted layer tree; flip it so text and
        // shadows render as they do on screen, then flip the bitmap to match.
        let root = host.canvasView.sceneLayer
        root.isGeometryFlipped = true
        root.layoutIfNeeded()
        func redraw(_ l: CALayer) {
            if l is TextLayer { l.setNeedsDisplay(); l.displayIfNeeded() }
            l.sublayers?.forEach(redraw)
        }
        redraw(root)
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        host.canvasView.sceneLayer.render(in: cg)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
