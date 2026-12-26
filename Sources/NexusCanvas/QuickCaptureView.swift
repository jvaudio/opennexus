import NexusFormat
import NexusScene
import SwiftUI

#if os(macOS)
import AppKit
#endif

/// Quick Capture (✦N from any app, artboard 33): one field on a glass panel. ↩ saves,
/// ⇥ / ⇧⇥ choose the map, ⌥↩ adds a line, Esc closes. On iOS a widget opens it as a sheet
/// (M47c).
@MainActor
@Observable
public final class QuickCaptureModel {
    public var text = ""
    public var targets: CaptureTargets
    /// Shown briefly after saving ("Saved to Inbox map").
    public var saved: String?
    /// Why it isn't in the map: it waits for the map's password, or it couldn't be added.
    public var problem: String?
    @ObservationIgnored public var onSave: (String, CaptureTargets.Target) -> Void = { _, _ in }
    @ObservationIgnored public var onClose: () -> Void = {}

    @ObservationIgnored private let prefs: Preferences

    public init(targets: CaptureTargets, prefs: Preferences = .shared) {
        self.targets = targets
        self.prefs = prefs
    }

    public func save() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return onClose() }
        problem = nil
        saved = Loc.f("Saved to %@", destination(of: t).title)
        text = ""
        onSave(t, targets.current)
    }

    /// Where `text` goes: into the Inbox, whichever map is chosen, when it's too long for a map of its own (D914).
    private func destination(of text: String) -> CaptureTargets.Target {
        let multiline = prefs.string("integrations.captureMultiline")
        guard case .inbox? = CaptureComposer.compose(text, multiline: multiline) else { return targets.current }
        return targets.targets.first { $0.url == nil } ?? targets.current
    }

    /// What became of `text`, saved for the map called `name`. What isn't kept is put back in the field,
    /// on lines of its own above whatever was typed since.
    public func landed(_ landing: CaptureLanding, _ text: String, in name: String) {
        guard let line = landing.line(name) else { return }
        (saved, problem) = (nil, line)
        if landing == .refused { self.text = self.text.isEmpty ? text : text + "\n" + self.text }
    }
}

#if os(macOS)
public struct QuickCaptureView: View {
    @Bindable var model: QuickCaptureModel
    @FocusState private var focused: Bool

    public init(model: QuickCaptureModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ApertureMark(opticalSize: .boost(1.5), decorative: true).frame(width: 20, height: 20)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                TextField("Jot an idea", text: $model.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.chrome(21, weight: .regular))
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit { model.save() }
                    .onKeyPress(.tab, phases: .down) { press in
                        if press.modifiers.contains(.shift) { model.targets.previous() } else { model.targets.next() }
                        return .handled
                    }
                    .onExitCommand { model.onClose() }
                    .accessibilityLabel("Quick Capture")
            }
            HStack(spacing: 6) {
                Text("→").foregroundStyle(.chromeSecondary)
                Text(model.problem ?? model.saved ?? targetLine)
                    .foregroundStyle(
                        model.problem != nil
                            ? Color.orange : model.saved == nil ? Color.primary.opacity(0.75) : Color.green
                    )
                    .lineLimit(model.problem == nil ? 1 : 2)
                Spacer(minLength: 12)
                Text("↩ save · ⇥ choose map").foregroundStyle(.chromeSecondary)
            }
            .font(.chrome(13))
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .frame(width: 560, alignment: .leading)
        .chromeGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onAppear { focused = true }
        .onChange(of: model.text) { if !model.text.isEmpty { model.saved = nil } }
    }

    /// "Inbox map · Product ideas": the target, then the next one ⇥ would pick.
    var targetLine: String {
        var t = model.targets
        let current = t.current.title
        t.next()
        return t.targets.count > 1 ? "\(current) · \(t.current.title)" : current
    }
}
#endif
