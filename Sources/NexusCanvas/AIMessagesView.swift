import NexusCore
import NexusScene
import SwiftUI

#if os(macOS)
import AppKit
#endif

/// What an AI request says while the canvas, which has its own place for it, isn't what the person
/// is looking at (the Outline, the Gantt): a refusal's toast, the notice that AI can't run, and ghost
/// ideas, in words; and, wherever its chat is out of sight, that an answer has come. None of it over
/// Present: it waits for the end. The toast and the notice are the canvas's own views; only what the
/// canvas doesn't show now is shown here, so nothing is there twice.
public struct AIMessagesView: View {
    /// What there is to show.
    enum Part: Hashable, Sendable {
        case toast, notice, ideas
    }

    /// Where it's shown: over a window's content, or over the iPhone's AI panel, a sheet that covers
    /// all of that.
    public enum Place: Sendable {
        case window, panelSheet
    }

    var controller: CanvasController
    var place: Place

    public init(controller: CanvasController, place: Place = .window) {
        self.controller = controller
        self.place = place
    }

    /// What the canvas doesn't show in `mode`. The Mac's canvas has the toast over it, and over the
    /// Gantt too, and the notice and the ideas beside their topic; the Outline takes the place of all
    /// of it. The iPad's and the iPhone's canvas has the toast and the ideas, and nowhere the notice.
    static func missing(in mode: CanvasViewMode, on device: HostDevice) -> Set<Part> {
        switch (device, mode) {
        case (.mac, .canvas), (.mac, .split): []
        case (.mac, .gantt): [.notice, .ideas]
        case (_, .canvas), (_, .split): [.notice]
        case (_, .outline), (_, .gantt): [.toast, .notice, .ideas]
        }
    }

    var parts: Set<Part> {
        place == .panelSheet
            ? [.toast, .notice, .ideas] : Self.missing(in: controller.viewMode, on: .current)
    }

    public var body: some View {
        let parts = parts
        VStack(spacing: 8) {
            if parts.contains(.toast) { ToastView(controller: controller) }
            if parts.contains(.notice) { AINoticeView(controller: controller) }
            if parts.contains(.ideas) { AIIdeasCard(controller: controller) }
            AIAnswerCard(controller: controller)
            RecordingStoppedCard(controller: controller)
        }
        .environment(\.colorScheme, controller.theme.isDark ? .dark : .light)
    }
}

/// Ghost ideas as a list, where there's no canvas to draw them on: who they're from, each idea to
/// accept, and the keys that work there too (`GhostHintsView`).
struct AIIdeasCard: View {
    var controller: CanvasController

    var body: some View {
        if let g = controller.ghosts, controller.present == nil {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(g.ideas.enumerated()), id: \.offset) { i, idea in
                    Button {
                        controller.acceptGhost(i)
                    } label: {
                        Text(verbatim: idea.text)
                            .font(.chrome(14, weight: i == g.highlighted ? .semibold : .regular))
                            .foregroundStyle(i == g.highlighted ? controller.aiColor : .primary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                GhostHintsView(controller: controller)
            }
            .padding(16)
            .chromeMaterial(in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
            .shadow(color: .black.opacity(0.15), radius: 14, y: 6)
        }
    }
}

/// An answer came while its chat was out of sight: says so, and leads to it.
struct AIAnswerCard: View {
    var controller: CanvasController

    var body: some View {
        if controller.aiAnswerWaits != nil, controller.present == nil {
            HStack(spacing: 12) {
                Text(Loc.t("The answer is in the AI panel.")).font(.chrome(14))
                Button(Loc.t("Show Answer")) { controller.showAIAnswer() }
                    .buttonStyle(AIButtonStyle(fill: .black))
                Button(Loc.t("OK")) { controller.aiAnswerWaits = nil }.buttonStyle(AIButtonStyle())
            }
            .padding(12)
            .chromeMaterial(in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
            .shadow(color: .black.opacity(0.15), radius: 14, y: 6)
        }
    }
}

/// The document was locked while Record to Map listened, or the microphone stopped by itself. A card and
/// not a toast: whoever locked it, or the idle time, the person may be away when it happens.
struct RecordingStoppedCard: View {
    var controller: CanvasController

    var body: some View {
        if let why, controller.present == nil {
            HStack(spacing: 12) {
                Text(why).font(.chrome(14))
                Button(Loc.t("OK")) {
                    controller.recordingStopped = false
                    controller.recordingCutOff = false
                    controller.recordingDropped = false
                }
                .buttonStyle(AIButtonStyle(fill: .black))
            }
            .padding(12)
            .chromeMaterial(in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.separator))
            .shadow(color: .black.opacity(0.15), radius: 14, y: 6)
        }
    }

    private var why: String? {
        if controller.recordingStopped { return Loc.t("The recording was stopped because the document was locked.") }
        if controller.recordingDropped, !controller.store.isLocked {
            return Loc.t("A recording was dropped because the document was locked before it could be added.")
        }
        return controller.recordingCutOff ? Loc.t("The recording ended because the microphone stopped.") : nil
    }
}

#if os(macOS)
/// The Mac window's place for `AIMessagesView`: over the canvas and the Outline alike, at the top
/// under the canvas tabs, as big as what it says.
public final class AIMessagesHost: NSHostingView<AIMessagesView> {
    @discardableResult
    public static func install(for controller: CanvasController, over content: NSView) -> AIMessagesHost {
        let host = AIMessagesHost(rootView: AIMessagesView(controller: controller))
        host.sizingOptions = [.intrinsicContentSize]
        host.setAccessibilityLabel(Loc.t("Notification"))
        host.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(host)
        NSLayoutConstraint.activate([
            host.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            host.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor, constant: 54),
            host.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -32),
        ])
        return host
    }
}
#endif
