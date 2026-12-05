import NexusCore
import NexusScene
import SwiftUI

extension CanvasController {
    /// Why the document is read-only, shown over its canvas while it is (OPN-297): a canvas
    /// of a diagram type that didn't load. Nil while it isn't.
    public var readOnlyNotice: String? { store.readOnlyMessage }

    /// This canvas's type didn't load: it isn't drawn, as another type or at all.
    var canvasTypeDidntLoad: Bool { DiagramKit.failure(canvas.type) != nil }
}

/// The read-only notice, over the canvas for as long as the document is open (OPN-297). It
/// sits with the toasts, top centre, on the Mac and the iPad alike (`ToastView`).
struct ReadOnlyNoticeView: View {
    var controller: CanvasController

    var body: some View {
        if let text = controller.readOnlyNotice {
            Self.content(text)
                .chromeGlass(in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Loc.t("Read only"))
                .accessibilityValue(text)
                .accessibilityIdentifier("readOnlyNotice")
        }
    }

    /// The lock and the message, sized as on the canvas, without its glass (which an
    /// offscreen render can't draw).
    static func content(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "lock.fill").font(.chrome(12)).foregroundStyle(.chromeSecondary)
                .accessibilityHidden(true)
            Text(text).font(.chrome(13)).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: 560)
    }
}
