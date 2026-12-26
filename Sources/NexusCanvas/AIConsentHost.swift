import NexusAI
import NexusKeys
import NexusScene
import SwiftUI

#if os(macOS)
import AppKit

public typealias AIConsentBaseView = NSView
#else
import UIKit

public typealias AIConsentBaseView = UIView
#endif

/// Where a window shows the consent sheet (OPN-171): over everything the window's content holds,
/// so it's the same in Canvas, Outline, Split and Gantt, and with the AI panel open or closed. The
/// iPhone's AI panel is a sheet of its own and has one more.
///
/// It is the only thing that knows whether the person can see the sheet, so everything asks it:
/// a request isn't held for a sheet no host can show (`canShow`), and nothing is agreed to unless
/// the sheet for that very question is showing (`isShowing`). `agree` is private to it: only the
/// sheet's Send button and a ⌘↩ meant for the sheet reach it. A ⌘↩ is meant for it when it is a
/// press of its own, not a held key repeating, made while the focus had been in the sheet for
/// `settle`, by the event's own time: one typed for the map as the sheet came up was made before
/// that, however late it's handled. From anywhere else a press only brings the focus here.
@MainActor
public final class AIConsentHost: AIConsentBaseView {
    weak var controller: CanvasController?
    /// What the sheet on it asks; nil while there's none.
    private(set) var shown: AIConsentAsk?
    /// How long the sheet must have had the focus before a ⌘↩ agrees.
    static let settle: TimeInterval = 0.5
    /// When this view took the focus with a sheet on it, on the clock events are stamped with (the
    /// time since the device started); nil while it hasn't it.
    private(set) var focusedAt: TimeInterval?
    #if os(macOS)
    private var card: NSHostingView<AIConsentCard>?
    /// A key is on its way to what has the focus in the sheet (`takesBeforeOthers`).
    private var delivering = false
    /// What had the focus when the sheet took it.
    private weak var before: NSResponder?
    #else
    private var card: UIHostingController<AIConsentCard>?
    #endif

    public init(controller: CanvasController) {
        self.controller = controller
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        setAccessibilityRole(.group)
        #else
        backgroundColor = .clear
        #endif
        controller.addConsentHost(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var cardView: AIConsentBaseView? {
        #if os(macOS)
        card
        #else
        card?.view
        #endif
    }

    /// Whether a sheet put here now would be seen.
    var canShow: Bool {
        guard let window else { return false }
        #if os(macOS)
        // Under a sheet of the window's own, this one would have neither the mouse nor the keys.
        return !isHiddenOrHasHiddenAncestor && window.attachedSheet == nil
        #else
        var v: UIView? = self
        while let at = v {
            guard !at.isHidden, at.alpha > 0.01 else { return false }
            v = at.superview
        }
        // Not under something presented over it (Settings, the iPhone's AI panel).
        guard var top = window.rootViewController else { return true }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return isDescendant(of: top.view)
        #endif
    }

    /// Whether the sheet that asks `ask` is on the screen here.
    func isShowing(_ ask: AIConsentAsk?) -> Bool {
        guard let ask, shown == ask, let cardView, cardView.superview === self else { return false }
        return canShow && !cardView.isHidden && cardView.frame.width > 1 && cardView.frame.height > 1
            && bounds.intersects(cardView.frame)
    }

    /// Whether the keyboard is the sheet's: this view has the focus, or something in it.
    var holdsFocus: Bool {
        #if os(macOS)
        (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        #else
        isFirstResponder
        #endif
    }

    /// Shows the sheet for `ask`, in place of any it shows, and takes the focus. Whether it's on
    /// the screen now: false leaves nothing here.
    func show(_ ask: AIConsentAsk) -> Bool {
        guard canShow, let controller, let prefs = controller.store.ai.followedPrefs else { return false }
        removeCard()
        shown = ask
        put(AIConsentCard(controller: controller, ask: ask, prefs: prefs) { [weak self] in self?.agree() })
        guard isShowing(ask) else {
            removeCard()
            return false
        }
        takeFocus()
        // Also when it had the focus before there was a sheet.
        focusedAt = holdsFocus ? ProcessInfo.processInfo.systemUptime : nil
        controller.onConsentPlace?()
        return true
    }

    /// Takes the sheet down and gives the focus back to what had it.
    func hide() {
        guard shown != nil else { return }
        let held = holdsFocus
        #if os(macOS)
        let back = before
        before = nil
        removeCard()
        guard held else { return }
        if let v = back as? NSView, v.window === window, !v.isHiddenOrHasHiddenAncestor, v.acceptsFirstResponder {
            window?.makeFirstResponder(v)
        } else {
            controller?.onRestoreFocus?()
        }
        #else
        removeCard()
        guard held else { return }
        _ = resignFirstResponder()
        guard let controller else { return }
        // The view shown takes the keyboard back (`TouchDocumentModel.apply`).
        if controller.viewMode == .canvas {
            controller.onRestoreFocus?()
        } else {
            controller.onViewMode?(controller.viewMode)
        }
        #endif
    }

    private func removeCard() {
        shown = nil
        focusedAt = nil
        #if os(macOS)
        card?.removeFromSuperview()
        layer?.backgroundColor = nil
        #else
        card?.willMove(toParent: nil)
        card?.view.removeFromSuperview()
        card?.removeFromParent()
        backgroundColor = .clear
        accessibilityViewIsModal = false
        #endif
        card = nil
    }

    func takeFocus() {
        #if os(macOS)
        if !holdsFocus {
            // A text field's focus is its field editor's, which is no view to give it back to.
            let now = window?.firstResponder
            before = (now as? NSText)?.delegate as? NSView ?? now
            window?.makeFirstResponder(self)
        }
        #else
        if !isFirstResponder { _ = becomeFirstResponder() }
        #endif
    }

    public override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if shown != nil { focusedAt = ProcessInfo.processInfo.systemUptime }
        return true
    }

    public override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        focusedAt = nil
        return true
    }

    /// The Send button's, or a ⌘↩ meant for the sheet, and the only place a consent is recorded: for
    /// the provider and the host the sheet named, under the text it showed, and only while that sheet
    /// is on the screen; otherwise nothing happens. None is recorded for a request that isn't sent there:
    /// one whose canvas or topic is gone isn't made at all, and one the document's lock keeps here, or
    /// for which another provider was chosen meanwhile, starts again without it, as every request does
    /// from the beginning, and that provider is asked about in turn.
    private func agree() {
        guard let controller, let ask = controller.aiConsent, isShowing(ask) else { return }
        guard !controller.dropStaleConsent() else { return }
        let held = controller.aiHeld
        let sends = controller.wouldSend(ask)
        controller.endConsent()
        if sends, let settings = controller.store.ai.settings, settings.config(ask.provider)?.host == ask.host {
            settings.recordConsent(for: ask.provider)
        }
        controller.onSceneChange?(true)
        held?.again(controller)
    }

    /// Focus for this view itself, also from something in the sheet.
    private func takeAnew() {
        #if os(macOS)
        if holdsFocus { window?.makeFirstResponder(self) } else { takeFocus() }
        #else
        takeFocus()
        #endif
    }

    private func put(_ root: AIConsentCard) {
        #if os(macOS)
        let host = NSHostingView(rootView: root)
        let view: NSView = host
        host.sizingOptions = [.intrinsicContentSize]
        setAccessibilityLabel(AIConsentText.title(root.ask.name))
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        #else
        let host = UIHostingController(rootView: root)
        let view: UIView = host.view
        host.sizingOptions = [.intrinsicContentSize]
        view.backgroundColor = .clear
        backgroundColor = UIColor.black.withAlphaComponent(0.18)
        accessibilityViewIsModal = true
        let parent = sequence(first: self as UIResponder, next: { $0.next }).lazy.compactMap { $0 as? UIViewController }
            .first
        parent?.addChild(host)
        #endif
        card = host
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor),
            view.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, constant: -24),
            view.heightAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.heightAnchor, constant: -24),
        ])
        #if os(macOS)
        (window?.contentView ?? self).layoutSubtreeIfNeeded()
        #else
        host.didMove(toParent: parent)
        (window ?? self).layoutIfNeeded()
        UIAccessibility.post(notification: .screenChanged, argument: view)
        #endif
    }

    /// A key pressed at `time`, by the event's own stamp, while the sheet is up. ⌘↩ agrees if it's
    /// meant for the sheet (above), and otherwise does nothing but bring the focus here, a repeat not
    /// even that; Esc cancels; ↩ alone does nothing, so the ↩ that asked can't also agree; nothing
    /// else reaches the map, ⌘Z neither. False for a key that is the app's or the window's (`passes`).
    /// Only the ways an event comes in call it, with what the event says of itself.
    fileprivate func take(_ chord: KeyChord, at time: TimeInterval, isRepeat: Bool) -> Bool {
        guard let controller, shown != nil else { return false }
        switch (chord.key, chord.modifiers) {
        case (.escape, []): controller.declineToSend()
        case (.return, [.command]):
            guard !isRepeat else { break }
            if holdsFocus, let focusedAt {
                if time - focusedAt >= Self.settle { agree() }
            } else {
                takeAnew()
            }
        default: return !Self.passes(chord)
        }
        return true
    }

    /// Quit, close, hide, minimise, Settings and the next window: they don't touch the map.
    private static let passing = Set("qwhm,`".map { KeyChord([.command], .character($0)) })

    /// Whether `chord` is one of those, its modifiers too: ⇧⌘M is another command.
    private static func passes(_ chord: KeyChord) -> Bool { passing.contains(chord) }

    #if DEBUG && os(iOS)
    /// For the iPad's tests, which can't make a `UIPress`: what `pressesBegan` does with one.
    func press(_ chord: KeyChord, at time: TimeInterval, isRepeat: Bool) -> Bool {
        take(chord, at: time, isRepeat: isRepeat)
    }
    #endif

    #if os(macOS)
    /// The window's consent sheet, over `content`: installed after everything else in it.
    @discardableResult
    public static func install(for controller: CanvasController, over content: NSView) -> AIConsentHost {
        let host = AIConsentHost(controller: controller)
        host.translatesAutoresizingMaskIntoConstraints = false
        // A window offers a chord to its views from the lowest up, so the panels under the sheet would
        // have it first: this one, under them all, has it before them.
        content.addSubview(AIConsentKeys(host: host), positioned: .below, relativeTo: nil)
        content.addSubview(host, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            host.topAnchor.constraint(equalTo: content.topAnchor),
            host.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        return host
    }

    public override var acceptsFirstResponder: Bool { shown != nil }

    /// With no sheet, the window's content under it has the mouse.
    public override func hitTest(_ point: NSPoint) -> NSView? { shown == nil ? nil : super.hitTest(point) }

    public override func mouseDown(with event: NSEvent) { takeFocus() }

    public override func keyDown(with event: NSEvent) {
        guard let chord = KeyChord(event: event) else { return }
        if chord.key == .tab, let card, card.acceptsFirstResponder, window?.firstResponder === self {
            // Tab goes into the sheet, which has had the focus all along.
            let since = focusedAt
            window?.makeFirstResponder(card)
            focusedAt = since
            return
        }
        if !take(chord, at: event.timestamp, isRepeat: event.isARepeat) { super.keyDown(with: event) }
    }

    /// Chords before the menu bar's own (Add Parent Topic, Undo, Priority), which would edit the map
    /// under the sheet, whatever has the focus.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        takesBeforeOthers(event) || super.performKeyEquivalent(with: event)
    }

    /// A key while the sheet is up, before a panel under it (Find's Replace All, another sheet's ↩ and
    /// Esc) or a menu can have it. True if it goes no further. What passes the sheet, and plain typing
    /// with the focus elsewhere, does.
    fileprivate func takesBeforeOthers(_ event: NSEvent) -> Bool {
        guard shown != nil, canShow else { return false }
        guard let chord = KeyChord(event: event) else {
            // No key the app knows (⌘é): typed plainly it's text, otherwise it may be a shortcut.
            return !event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        }
        if takesFirst(chord) { return take(chord, at: event.timestamp, isRepeat: event.isARepeat) }
        guard holdsFocus else { return false }
        // The sheet's own, for the button that has the focus: sent there now, as a panel's button would
        // have it before `keyDown`.
        guard !delivering else { return true }
        delivering = true
        defer { delivering = false }
        window?.firstResponder?.keyDown(with: event)
        return true
    }

    /// Whether `chord` is the sheet's whatever has the focus. With the focus in the sheet, a key without
    /// ⌘ or ⌃ is for the button that has it; with the focus elsewhere, plain typing is for what has it.
    private func takesFirst(_ chord: KeyChord) -> Bool {
        if !chord.modifiers.isDisjoint(with: [.command, .control]) { return true }
        if holdsFocus { return false }
        if case .character = chord.key { return chord.modifiers.contains(.option) }
        return true
    }

    public override func cancelOperation(_ sender: Any?) { controller?.declineToSend() }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        controller?.consentHostMoved()
    }

    public override func viewDidHide() {
        super.viewDidHide()
        controller?.consentHostMoved()
    }
    #else
    public override var canBecomeFirstResponder: Bool { shown != nil }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { shown != nil }

    public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        // A held key begins one press only: it doesn't repeat here.
        guard let press = presses.first, let key = press.key, let chord = KeyChord(key: key),
            take(chord, at: press.timestamp, isRepeat: false)
        else { return super.pressesBegan(presses, with: event) }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        controller?.consentHostMoved()
    }
    #endif
}

#if os(macOS)
/// The consent sheet's place among those a window asks about a chord: before every other view.
private final class AIConsentKeys: NSView {
    private weak var host: AIConsentHost?

    init(host: AIConsentHost) {
        self.host = host
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { host?.takesBeforeOthers(event) ?? false }
}
#endif

#if os(iOS)
/// The consent sheet's place in a SwiftUI screen: an overlay on all of it.
public struct AIConsentLayer: View {
    var controller: CanvasController

    public init(controller: CanvasController) { self.controller = controller }

    public var body: some View {
        Host(controller: controller)
            .ignoresSafeArea()
            .allowsHitTesting(controller.aiConsent != nil && controller.present == nil)
            .accessibilityHidden(controller.aiConsent == nil || controller.present != nil)
    }

    struct Host: UIViewRepresentable {
        var controller: CanvasController
        func makeUIView(context: Context) -> AIConsentHost { AIConsentHost(controller: controller) }
        func updateUIView(_ view: AIConsentHost, context: Context) {}
    }
}
#endif

/// The consent sheet as a host shows it: scrolled where the window is too small for it.
struct AIConsentCard: View {
    var controller: CanvasController
    var ask: AIConsentAsk
    var prefs: Preferences
    /// The Send button's.
    var send: @MainActor () -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            sheet
            ScrollView { sheet }
        }
        .fixedWidth(460)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.separator))
        .shadow(color: .black.opacity(0.2), radius: 24, y: 10)
    }

    var sheet: some View { AIConsentView(controller: controller, ask: ask, prefs: prefs, send: send).padding(22) }
}

extension CanvasController {
    /// A window's place for the consent sheet, held weakly.
    struct WeakConsentHost {
        weak var host: AIConsentHost?
    }

    func addConsentHost(_ host: AIConsentHost) {
        consentHosts.removeAll { $0.host == nil }
        consentHosts.append(WeakConsentHost(host: host))
    }

    /// The host that shows the sheet for what's asked now.
    var consentShowing: AIConsentHost? {
        let ask = aiConsent
        return consentHosts.compactMap(\.host).first { $0.isShowing(ask) }
    }

    /// Shows the consent sheet for `ask`, for the request `held`, in a place where it can be
    /// seen. Without one nothing is asked, and it's false.
    func raiseConsent(_ ask: AIConsentAsk, for held: AIHeldRequest) -> Bool {
        endConsent()
        aiConsent = ask
        aiHeld = held
        guard placeConsent() else {
            endConsent()
            return false
        }
        onSceneChange?(true)
        return true
    }

    /// Puts the sheet where it can be seen, if it isn't already: the place it was in may have
    /// been covered, or closed. False when there's no such place. During Present it's nowhere, and
    /// waits for the end.
    private func placeConsent() -> Bool {
        guard let ask = aiConsent else { return false }
        if present != nil {
            consentHosts.compactMap(\.host).forEach { $0.hide() }
            return true
        }
        if consentShowing != nil { return true }
        let hosts = consentHosts.compactMap(\.host)
        hosts.forEach { $0.hide() }
        return hosts.last { $0.canShow }?.show(ask) == true
    }

    /// The sheet is gone from everywhere, and what waited for it.
    func endConsent() {
        aiConsent = nil
        aiHeld = nil
        consentHosts.compactMap(\.host).forEach { $0.hide() }
    }

    /// A host came to a window, left it or was hidden: the sheet moves to where it can be seen, or
    /// counts as cancelled. After the change that did it has finished.
    func consentHostMoved() {
        onConsentPlace?()
        guard aiConsent != nil else { return }
        Task { @MainActor [weak self] in self?.keepConsentInSight() }
    }

    /// A sheet nobody can see isn't left waiting: it moves, or counts as cancelled.
    func keepConsentInSight() {
        guard aiConsent != nil, !placeConsent() else { return }
        declineToSend()
    }

    /// A key that went to the map, the Outline or the Gantt while the sheet is up. It can't agree:
    /// A press of ⌘↩ gives the sheet the focus, Esc cancels, and nothing else reaches what's under it.
    func handleConsentKey(_ chord: KeyChord, isRepeat: Bool) -> Bool {
        keepConsentInSight()
        guard let host = consentShowing else { return true }
        if (chord.key, chord.modifiers) == (.return, [.command]) {
            if !isRepeat { host.takeFocus() }
            return true
        }
        return host.take(chord, at: 0, isRepeat: isRepeat)
    }
}
