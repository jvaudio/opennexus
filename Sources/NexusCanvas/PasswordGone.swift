import NexusCore
import NexusScene
import SwiftUI

/// A document that's in a live session had a password when its session files were last written, and
/// has none now (OPN-378, D877). The person says what that is before anything is read from, sent to
/// or written for the session: someone may have put a plain file in the encrypted one's place.
public struct PasswordGone: Equatable, Sendable {
    public var documentID: String
    /// Where the document is.
    public var fileURL: URL?
    /// The sealed files hold edits that were never sent.
    public var unsent: Bool

    public init(documentID: String, fileURL: URL?, unsent: Bool) {
        self.documentID = documentID
        self.fileURL = fileURL
        self.unsent = unsent
    }

    public enum Answer: CaseIterable, Sendable {
        /// Not in the session, and nothing changed: asked again at the next opening.
        case later
        /// An id of its own. The session and its sealed files stay for the real file.
        case separate
        /// Back in the session, whose files are plain from now on. The sealed ones stay sealed.
        case rejoin
    }
}

extension SessionFile {
    /// The answer to `DocumentStore.passwordGone`. Returns the session the window is in afterwards.
    @discardableResult
    public static func answer(_ answer: PasswordGone.Answer, _ controller: CanvasController) -> CollabSession? {
        let store = controller.store
        guard let asked = store.passwordGone else { return nil }
        store.passwordGone = nil
        defer { controller.onRestoreFocus?() }
        switch answer {
        case .later: return nil
        case .separate:
            CollabCenter.separate(store)
            store.onNeedsSave?()
            return nil
        case .rejoin:
            return opened(
                controller, documentID: asked.documentID, fileURL: asked.fileURL, center: controller.collabCenter,
                agreed: true)
        }
    }
}

/// The question, over the canvas: the document can be read, edited and saved behind it.
public struct PasswordGoneView: View {
    var controller: CanvasController

    public init(controller: CanvasController) { self.controller = controller }

    public var body: some View {
        if let asked = controller.store.passwordGone {
            VStack(alignment: .leading, spacing: 0) {
                Text("This document had a password, and now it doesn’t").font(.chrome(18, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(18)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text(
                        verbatim: HostDevice.current.says(
                            Loc.t(
                                "It’s in a live session. If you rejoin, the session’s content is kept on this Mac without a password. If you didn’t remove the password, someone may have replaced the file."
                            )))
                    if asked.unsent {
                        Text(
                            "Some of your edits were never sent to the session. They stay sealed with the old password, and rejoining doesn’t send them."
                        )
                    }
                }
                .font(.chrome(14))
                .fixedSize(horizontal: false, vertical: true)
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
            .fixedWidth(600)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.windowBackground))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.separator))
            .shadow(color: .black.opacity(0.18), radius: 30, y: 12)
            // Escape too: a button has one shortcut only.
            .background {
                Button("Decide Later") { SessionFile.answer(.later, controller) }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("This document had a password, and now it doesn’t")
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Rejoin Without a Password") { SessionFile.answer(.rejoin, controller) }.buttonStyle(FileButtonStyle())
        Button("Make It a Separate Document") { SessionFile.answer(.separate, controller) }
            .buttonStyle(FileButtonStyle())
        Button("Decide Later") { SessionFile.answer(.later, controller) }
            .buttonStyle(FileButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
    }
}
