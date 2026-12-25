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
    /// It was given another password before the question was answered, which doesn't answer it (D880).
    public var hasNewPassword: Bool
    /// There's a record of the session to rejoin with. Without one (deleted, say) it's still asked
    /// before another session starts in its place (D880).
    public var canRejoin: Bool
    /// The file's id now, when it was changed elsewhere: `documentID` is the one it had here, whose
    /// session it was in (D876).
    public var otherID: String?
    /// False when only the id changed, and there's no password to ask about.
    public var lostPassword: Bool
    /// What to say when only the file is in doubt.
    public var why: Why

    /// Why it isn't known whether the file goes on in the session.
    public enum Why: String, Codable, Sendable {
        /// Its id was changed on another device or by another app.
        case changedElsewhere
        /// Another file was at this place when it was in the session, and is still on this device.
        case replaced
        /// The same, and it was saved here with an id of its own before the question had an answer.
        case savedSince
        /// The session's file isn't found, and this one is somewhere else.
        case notFound
    }

    public init(
        documentID: String, fileURL: URL?, unsent: Bool, hasNewPassword: Bool = false, canRejoin: Bool = true,
        otherID: String? = nil, lostPassword: Bool = true, why: Why = .changedElsewhere
    ) {
        self.documentID = documentID
        self.fileURL = fileURL
        self.unsent = unsent
        self.hasNewPassword = hasNewPassword
        self.canRejoin = canRejoin
        self.otherID = otherID
        self.lostPassword = lostPassword
        self.why = why
    }

    var title: String {
        if !lostPassword { return Loc.t("This document was in a live session here") }
        return hasNewPassword
            ? Loc.t("This document lost its password, and has a new one")
            : Loc.t("This document had a password, and now it doesn’t")
    }

    var explanation: String {
        if !lostPassword { return doubt }
        if !canRejoin {
            return Loc.t(
                "It was in a live session, but this Mac has no record of it to rejoin with. To start another session, make this a separate document. If you didn’t remove the password, someone may have replaced the file."
            )
        }
        return hasNewPassword
            ? Loc.t(
                "It’s in a live session. If you rejoin, this file’s content goes into the session. If you didn’t remove the old password, someone may have replaced the file."
            )
            : Loc.t(
                "It’s in a live session. If you rejoin, the session’s content is kept on this Mac without a password. If you didn’t remove the password, someone may have replaced the file."
            )
    }

    private var doubt: String {
        switch why {
        case .changedElsewhere:
            Loc.t(
                "Its file has been saved as another document since, on another device or by another app. If you rejoin, it goes back into the session."
            )
        case .replaced:
            Loc.t(
                "The file that was in the session is still on this Mac, and this one is in its place. If you rejoin, this file goes into the session instead. If it’s a copy, make it a separate document."
            )
        case .savedSince:
            Loc.t(
                "This file took the place of the one that was in the session, and has been saved here since. If you rejoin, this file goes into the session instead. If it’s a copy, make it a separate document."
            )
        case .notFound:
            Loc.t(
                "The file that was in the session can’t be found on this Mac, and this one may be a copy of it. If you rejoin, this file goes into the session instead. If it’s a copy, make it a separate document."
            )
        }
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
        let id: String? = if case .string(let s)? = store.model.manifestExtra["documentID"] { s } else { nil }
        store.passwordGone = nil
        defer { controller.onRestoreFocus?() }
        // The window is another file by now (Save As): the answer isn't about it. If there's something
        // to ask about this one, it's asked (D880).
        guard id == asked.otherID ?? asked.documentID, samePlace(asked.fileURL, store.savedAt) else {
            return opened(controller, documentID: id, fileURL: store.savedAt, center: controller.collabCenter)
        }
        switch answer {
        case .later: return nil
        case .separate:
            // Locked if the session was, or if that isn't known (D888): the file's own flag is what
            // someone who replaced the file controls. The person can turn it off afterwards.
            let lock = controller.collabCenter.lockForCopy(of: asked.documentID)
            if let own = asked.otherID {
                // It has one of its own already.
                store.staysSeparate = true
                controller.collabCenter.places.forgetWas(own)
                CollabCenter.keep(lock, in: store)
                CollabCenter.leaveDoubt(store)
            } else {
                // One that may be a copy of the session's file takes along what it may keep (D876); a plain
                // one in an encrypted one's place gets nothing (D877).
                CollabCenter.separate(store, lock: lock, from: asked.lostPassword ? nil : asked.documentID)
            }
            store.onNeedsSave?()
            return nil
        case .rejoin:
            guard asked.canRejoin else { return nil }
            if asked.otherID != nil { takeBack(store, asked.documentID) }
            return opened(
                controller, documentID: asked.documentID, fileURL: asked.fileURL, center: controller.collabCenter,
                agreed: true)
        }
    }

    private static func samePlace(_ a: URL?, _ b: URL?) -> Bool {
        func path(_ u: URL?) -> String? {
            u?.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
        }
        return path(a) == path(b)
    }
}

/// The question, over the canvas: the document can be read, edited and saved behind it.
public struct PasswordGoneView: View {
    var controller: CanvasController

    public init(controller: CanvasController) { self.controller = controller }

    public var body: some View {
        if let asked = controller.store.passwordGone {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: asked.title).font(.chrome(18, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(18)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: HostDevice.current.says(asked.explanation))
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
                        buttons(asked)
                    }
                    VStack(alignment: .trailing, spacing: 8) { buttons(asked) }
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
            .accessibilityLabel(Text(verbatim: asked.title))
        }
    }

    @ViewBuilder private func buttons(_ asked: PasswordGone) -> some View {
        if asked.canRejoin {
            Button(asked.hasNewPassword || !asked.lostPassword ? Loc.t("Rejoin") : Loc.t("Rejoin Without a Password")) {
                SessionFile.answer(.rejoin, controller)
            }
            .buttonStyle(FileButtonStyle())
        }
        Button("Make It a Separate Document") { SessionFile.answer(.separate, controller) }
            .buttonStyle(FileButtonStyle())
        Button("Decide Later") { SessionFile.answer(.later, controller) }
            .buttonStyle(FileButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
    }
}
