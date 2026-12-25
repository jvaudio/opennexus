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
/// the sheet for that very question is showing (`isShowing`). ⌘↩ agrees only as a key this view
/// takes, which it does only while the focus is in the sheet; from anywhere else the first ⌘↩
/// brings the focus here.
@MainActor
public final class AIConsentHost: AIConsentBaseView {
    weak var controller: CanvasController?
    /// What the sheet on it asks; nil while there's none.
    private(set) var shown: AIConsentAsk?
    #if os(macOS)
    private var card: NSHostingView<AIConsentCard>?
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
        put(AIConsentCard(controller: controller, ask: ask, prefs: prefs))
        guard isShowing(ask) else {
            removeCard()
            return false
        }
        takeFocus()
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

    /// A key while the focus is in the sheet. ⌘↩ agrees; Esc cancels; ↩ alone does nothing, so the
    /// ↩ that asked can't also agree; nothing else reaches the map. False for a key that isn't
    /// the sheet's (another ⌘-chord).
    @discardableResult
    func take(_ chord: KeyChord) -> Bool {
        guard let controller, shown != nil else { return false }
        switch (chord.key, chord.modifiers) {
        case (.escape, []): controller.declineToSend()
        case (.return, [.command]):
            if holdsFocus { controller.agreeToSend() } else { takeFocus() }
        default: return !chord.modifiers.contains(.command)
        }
        return true
    }

    #if os(macOS)
    /// The window's consent sheet, over `content`: installed after everything else in it.
    @discardableResult
    public static func install(for controller: CanvasController, over content: NSView) -> AIConsentHost {
        let host = AIConsentHost(controller: controller)
        host.translatesAutoresizingMaskIntoConstraints = false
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
            window?.makeFirstResponder(card)
            return
        }
        if !take(chord) { super.keyDown(with: event) }
    }

    /// ⌘↩ before the menu bar's own (Add Parent Topic), which would edit the map under the sheet.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard shown != nil, canShow, let chord = KeyChord(event: event), chord == KeyChord([.command], .return)
        else { return super.performKeyEquivalent(with: event) }
        return take(chord)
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
        guard let key = presses.first?.key, let chord = KeyChord(key: key), take(chord) else {
            return super.pressesBegan(presses, with: event)
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        controller?.consentHostMoved()
    }
    #endif
}

#if os(iOS)
/// The consent sheet's place in a SwiftUI screen: an overlay on all of it.
public struct AIConsentLayer: View {
    var controller: CanvasController

    public init(controller: CanvasController) { self.controller = controller }

    public var body: some View {
        Host(controller: controller)
            .ignoresSafeArea()
            .allowsHitTesting(controller.aiConsent != nil)
            .accessibilityHidden(controller.aiConsent == nil)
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

    var sheet: some View { AIConsentView(controller: controller, ask: ask, prefs: prefs).padding(22) }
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
    /// been covered, or closed. False when there's no such place.
    private func placeConsent() -> Bool {
        guard let ask = aiConsent else { return false }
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
    /// ⌘↩ gives the sheet the focus, Esc cancels, and nothing else reaches what's under it.
    func handleConsentKey(_ chord: KeyChord) -> Bool {
        keepConsentInSight()
        guard let host = consentShowing else { return true }
        if (chord.key, chord.modifiers) == (.return, [.command]) {
            host.takeFocus()
            return true
        }
        return host.take(chord)
    }
}
