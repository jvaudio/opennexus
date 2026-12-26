import Foundation
import NexusScene
import SwiftUI

extension CanvasController {
    /// The question about a waiting capture is up: not over a locked map, nor over Present, whose end it
    /// waits for.
    public var asksAboutCapture: Bool { !store.askedCaptures.isEmpty && !store.isLocked && present == nil }

    /// It waits on: Return and Escape on the canvas behind the question.
    public func keepCaptureWaiting() { answerCapture(.keepWaiting) }

    /// The answer about the first capture asked about. Taken back, it's on the clipboard, and is removed
    /// only once it is.
    func answerCapture(_ answer: AskedCapture.Answer) {
        guard let asked = store.askedCaptures.first else { return }
        store.askedCaptures.removeFirst()
        defer { if store.askedCaptures.isEmpty { onRestoreFocus?() } }
        switch answer {
        case .keepWaiting: break
        case .add:
            guard store.acting(as: self, { asked.from.put(asked.waiting, in: store) }) else { return }
            store.needsSave()
            showToast(WaitingCaptures.addedLine(1))
        case .takeBack:
            let text = asked.waiting.text
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            if let image = asked.waiting.image { pasteboard.setData(image, forType: .png) }
            guard pasteboard.string(forType: .string) == text else { return }
            asked.from.remove(asked.waiting)
            showToast(Loc.t("Copied your text"))
        }
    }
}

/// The question, over the canvas: the document can be read and edited behind it.
struct AskedCaptureView: View {
    var controller: CanvasController

    var body: some View {
        if controller.asksAboutCapture, let asked = controller.store.askedCaptures.first {
            VStack(alignment: .leading, spacing: 0) {
                Text("Does this belong in this map?").font(.chrome(18, weight: .semibold)).padding(18)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Text(
                        verbatim: Loc.f(
                            "You captured this on %@ for a map that was locked. This one may be a copy of it, or another map in its place.",
                            asked.waiting.date.formatted(date: .abbreviated, time: .shortened))
                    )
                    .font(.chrome(13)).foregroundStyle(.chromeSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        Text(verbatim: asked.waiting.text)
                            .font(.chrome(14)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                    .accessibilityLabel(Loc.t("Your text"))
                }
                .padding(20)
                Divider()
                // In one row, or one above the other on a narrow screen.
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Spacer(minLength: 0)
                        buttons
                    }
                    VStack(alignment: .trailing, spacing: 8) { buttons }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(16)
            }
            .fixedWidth(560)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.windowBackground))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.separator))
            .shadow(color: .black.opacity(0.18), radius: 30, y: 12)
            // Escape too: a button has one shortcut only.
            .background {
                Button("Keep Waiting") { controller.answerCapture(.keepWaiting) }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Does this belong in this map?")
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Copy and Remove") { controller.answerCapture(.takeBack) }.buttonStyle(FileButtonStyle())
        Button("Add to This Map") { controller.answerCapture(.add) }.buttonStyle(FileButtonStyle())
        Button("Keep Waiting") { controller.answerCapture(.keepWaiting) }
            .buttonStyle(FileButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
    }
}
