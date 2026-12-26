import Foundation
import NexusCore
import NexusScene

/// Why a document counts as locked to on-device AI, besides someone here turning that on (D878).
/// Kept in the file beside the lock (`DocumentModel.aiLockReason`), so it still says so later.
public enum AILockReason: String, Sendable {
    /// Someone in its live session locked it.
    case session
    /// Its live session is over for this copy, which couldn't tell whether someone had.
    case sessionUnknown
    /// The document's file couldn't be read once it had changed, and this copy was saved in its place
    /// (OPN-514).
    case fileUnread
}

/// Why it isn't known whether a document's live session is locked, while this copy isn't in that
/// session (D878). It counts as locked. It isn't written to the file: the session may yet say.
public enum SessionDoubt: Equatable, Sendable {
    /// The document is or has been in a session that can't be resumed now.
    case unresumed
    /// The session is in another window on the same document.
    case otherWindow
}

/// What this device remembers of a document's live session, for the AI lock (D878). It's in the
/// Keychain, by document id, and not with the session's files: it's what's left when those are
/// gone, can't be opened or were altered, and it can be written while the document's content is
/// sealed. It holds none of the content.
enum SessionLockMemory: String {
    /// The document is in a session, as far as this device knows.
    case open
    /// The same, and the person has unlocked this copy since the session was last here.
    case lifted
    /// The session is over for this copy, which is locked, and its file doesn't say so yet. The
    /// reason follows from which.
    case owed
    case owedUnknown
    /// The session is over for this copy, which had everything up to the end and wasn't locked. Its
    /// files are about to go.
    case ended

    var reason: AILockReason { self == .owed ? .session : .sessionUnknown }
}

extension CollabCenter {
    static func lockAccount(_ documentID: String) -> String { "collab-lock:\(documentID)" }

    func remember(_ documentID: String, _ memory: SessionLockMemory?) {
        if let memory {
            _ = share.secrets.storeSecret(Data(memory.rawValue.utf8), Self.lockAccount(documentID))
        } else {
            share.secrets.deleteSecret(Self.lockAccount(documentID))
        }
    }

    /// The document isn't in its session: nothing says it was in one, or it can't be resumed. This
    /// is the one place that decides what its AI lock is then. Anything that doesn't say how the
    /// session ended leaves it in doubt.
    func settleLock(_ store: DocumentStore, _ documentID: String, fileURL: URL?) {
        switch share.secrets.lookUp(Self.lockAccount(documentID)) {
        case .missing:
            if hasTraces(documentID) { doubt(store, documentID, fileURL: fileURL) }
        case .failed: doubt(store, documentID, fileURL: fileURL)
        case .found(let data):
            switch SessionLockMemory(rawValue: String(decoding: data, as: UTF8.self)) {
            case .lifted?: break
            case .ended?:
                removeFiles(documentID)
                remember(documentID, nil)
            case .owed?: owe(store, documentID, .owed)
            case .owedUnknown?: owe(store, documentID, .owedUnknown)
            case .open?, nil: doubt(store, documentID, fileURL: fileURL)
            }
        }
    }

    /// From before the memory was kept: the session's files, or its invite, say there was one.
    private func hasTraces(_ documentID: String) -> Bool {
        ["json", "replica"].contains { ext in
            FileManager.default.fileExists(atPath: file(documentID, ext).path(percentEncoded: false))
        } || share.secrets.hasSecret(Self.account(documentID))
    }

    /// What's known of the AI lock of the session that document is or has been in, for a copy that
    /// gets an id of its own (Duplicate, a snapshot opened as a copy, D876; a document made a separate
    /// one, D888): nothing is remembered under that one. Changes nothing.
    func lockForCopy(of documentID: String) -> SessionAILock {
        if let s = sessions[documentID] { return s.aiLock }
        switch share.secrets.lookUp(Self.lockAccount(documentID)) {
        case .missing: return hasTraces(documentID) ? .unknown : .unlocked(canLock: true)
        case .failed: return .unknown
        case .found(let data):
            switch SessionLockMemory(rawValue: String(decoding: data, as: UTF8.self)) {
            case .lifted?, .ended?: return .unlocked(canLock: true)
            case .owed?: return .locked(sent: true)
            case .owedUnknown?, .open?, nil: return .unknown
            }
        }
    }

    /// Counts as locked until its session can say, or the person unlocks it.
    func doubt(_ store: DocumentStore, _ documentID: String, fileURL: URL?) {
        store.doubt(.unresumed) { [weak self, weak store] in
            guard let self, let store else { return }
            // A copy of the session's file is a document of its own from here: unlocking it says
            // nothing of the original.
            guard isSessionsFile(fileURL, documentID) else {
                return Self.separate(store, from: fileURL == nil ? nil : documentID)
            }
            // Nor does it if this file may have taken the original's place, and the person hasn't said
            // what became of the password (D877), or may be a copy of one that isn't found (D876).
            guard store.missingSession == nil,
                !isUnanswered(documentID, store.fileSeal.forSession(at: fileURL))
            else { return }
            remember(documentID, .lifted)
        }
    }

    /// The window says why its document counts as locked (`takeNote`).
    func addDoubtNote(_ store: DocumentStore) {
        guard let why = store.ai.sessionDoubtNote else { return }
        note = [note, why].compactMap { $0 }.joined(separator: " · ")
    }

    /// Locks the copy, and remembers that until its file says so too.
    func owe(_ store: DocumentStore, _ documentID: String, _ memory: SessionLockMemory) {
        // Its file may say so by now: another save was in time. That the window has the lock isn't
        // enough: it may have come from here, and not be saved (D884).
        if store.fileHasLock { return remember(documentID, nil) }
        store.lockCopy(memory.reason)
        store.onLockSettled = { [weak self] in self?.remember(documentID, nil) }
    }
}

extension DocumentAI {
    /// What the person is told of the doubt.
    var doubtNote: String? {
        switch fileDoubt {
        case nil: break
        case .sealed:
            return Loc.t(
                "This document’s file has another password now. Until you enter it, AI requests use only on-device models."
            )
        case .unread, .changed, .notHere, .unlocking:
            return Loc.t(
                "This document’s file couldn’t be read after it changed, so its AI requests use only on-device models, in case someone turned this on"
            )
        }
        return sessionDoubtNote
    }

    /// Its session's part of it.
    var sessionDoubtNote: String? {
        switch doubt {
        case nil: nil
        case .unresumed:
            Loc.t(
                "This document’s live session can’t be checked now, so its AI requests use only on-device models, in case someone in it turned this on. You can turn this off."
            )
        case .otherWindow:
            Loc.t(
                "This document’s live session is in another window, so in this one its AI requests use only on-device models"
            )
        }
    }
}
