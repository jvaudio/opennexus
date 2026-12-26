import Foundation
import NexusCore
import NexusFormat
import NexusInterchange
import NexusReplica
import NexusScene

#if os(macOS)
import AppKit
#endif

/// What a document does for its live session, on the Mac (`NexusDocument`) and the iPad
/// (`TouchDocument`, `TouchDocumentModel`) alike: they pass on events and nothing else, so
/// the rule for what the session takes the file to hold (`CollabSession`, OPN-63) lives in
/// one place, and the tests drive the same calls.
@MainActor
public enum SessionFile {
    /// The document opened from its file: back into its session, if it's in one, and
    /// attached to its window. `agreed`: the person said to go on without the password it had (D877).
    @discardableResult
    public static func opened(
        _ controller: CanvasController, documentID: String?, fileURL: URL?, center: CollabCenter = .shared,
        agreed: Bool = false
    ) -> CollabSession? {
        guard let documentID else { return nil }
        let store = controller.store
        store.savedAt = fileURL
        store.center = center
        // Before anything is read or written for that id (D876).
        identify(store, at: fileURL, center: center, agreed: agreed)
        let id = self.documentID(store) ?? documentID
        if store.newID != nil || id != documentID { showKeptChats(store) }
        settle(store, fileURL: fileURL)
        defer { sayKept(store, center: center) }
        guard let s = center.resume(store: store, documentID: id, fileURL: fileURL, agreed: agreed) else {
            if !agreed { askAboutSession(store, id, at: fileURL, center: center) }
            // A copy of the session's file, or the same file in a second window: said so.
            if let note = center.takeNote() { controller.showToast(note) }
            return nil
        }
        controller.attach(s)
        return s
    }

    /// A session was attached to the window (started, joined or resumed): where its file is.
    public static func attached(_ s: CollabSession, fileURL: URL?) {
        s.documentIsAt(fileURL)
    }

    /// The model as written: AI chats go in the file, on this device, or nowhere
    /// (Settings › Privacy & Data › Keep AI chats). On this device they're sealed as what a live
    /// session keeps is (D730). `fileURL`: the document's own file.
    public static func modelForSaving(_ store: DocumentStore, documentID: String, fileURL: URL?, prefs: Preferences)
        -> DocumentModel
    {
        var doc = contents(store, documentID: documentID, fileURL: fileURL, prefs: prefs)
        // Wherever it goes: nobody knows whether the file has the lock (OPN-514).
        if store.ai.fileDoubt != nil, !doc.aiLocalOnly {
            doc.aiLocalOnly = true
            doc.aiLockReason = AILockReason.fileUnread.rawValue
        }
        // The first contents after `willSave` are what that save writes; a snapshot's come at other times.
        if let ticket = store.savingChats {
            store.savedChats[ticket] = (doc.chats, tookOut: store.chatsCleared)
            store.savingChats = nil
        }
        return doc
    }

    /// The file's own chats, for a save that can't keep them on this device: not those the person cleared.
    private static func chatsToLeave(_ store: DocumentStore) -> [AIChat] {
        store.chatsCleared ? [] : store.chatsOnDisk ?? []
    }

    private static func contents(_ store: DocumentStore, documentID: String, fileURL: URL?, prefs: Preferences)
        -> DocumentModel
    {
        var doc = store.model
        doc.encrypted = store.fileSeal.key != nil
        if let new = store.newID, !takeAlong(store) {
            // The file keeps the id it has, and nothing is kept under either: the next save tries again.
            doc.manifestExtra["documentID"] = .string(new.inFile)
            switch prefs.string("privacy.keepChats") {
            case "mac": doc.chats = chatsToLeave(store)
            case "none": doc.chats = []
            default: doc.chats = store.chatsForFile
            }
            store.say(
                Loc.t("Couldn’t copy this document’s AI chats and recovery snapshots · the next save tries again"))
            return doc
        }
        // With a new id nothing is kept under it yet but the copies, so the window's chats go with them: sealed
        // as the file is about to be, also when its password changes with this save.
        let seal = (store.newID == nil ? store.fileSeal : store.fileSeal.key.map(FileSeal.key) ?? .plain)
            .forSession(at: fileURL)
        switch prefs.string("privacy.keepChats") {
        case "mac":
            if case .removing = store.fileSeal {
                // Nothing sealed is written over (D863), and nothing plain is written while the file
                // still has its password. The file's own stay in it until they're kept here (OPN-436).
                store.chatsWait = true
                doc.chats = chatsToLeave(store)
            } else {
                readUnreadChats(store)
                doc.chats = store.model.chats
                let kept = ChatStore.save(doc.chats, documentID: documentID, seal: seal)
                sayIfNotKept(store, kept)
                // The file's own may be nowhere else, so they stay in it until they're kept here (OPN-427).
                doc.chats = kept ? [] : chatsToLeave(store)
            }
        case "none":
            doc.chats = []
        default:
            guard !store.heldChats.isEmpty else { break }
            // Chats kept here before stay here, with what was said in them since (D896).
            if case .removing = store.fileSeal {
                store.heldChatsWait = true
            } else {
                keepHeldChats(store, documentID, seal)
            }
            doc.chats = store.chatsForFile
        }
        return doc
    }

    /// A save is starting. `inPlace`: it writes the document's own file (not a copy kept
    /// elsewhere, such as an autosave beside it while changes wait to be kept or discarded).
    /// Returns the save's ticket, to hand to `wrote` when it ends.
    @discardableResult
    public static func willSave(_ store: DocumentStore, inPlace: Bool) -> SaveTicket? {
        guard inPlace else { return nil }
        store.savesStarted += 1
        let ticket = SaveTicket(number: store.savesStarted)
        store.savingChats = ticket
        store.savingAs[ticket.number] = .some(store.fileSeal.key?.info)
        store.onWillSaveFile?(ticket)
        store.willSaveLock(ticket)
        session(store)?.fileWillSave(store.model)
        return ticket
    }

    /// A save of the document's own file has ended: written, or failed. `ticket`: what its
    /// `willSave` returned; nil for a save that made no contents (an end without a start),
    /// which is ignored. The Mac says so from `FileBase.finished`, the iPad from its
    /// `UIDocument` save's completion (round 3 of the review of #37, i1).
    /// The first save to write the file with its new password, or without its removed one, is
    /// followed by what's kept beside it (D730, D788). After a removal that's what the window holds,
    /// in files of its own; what's sealed on disk stays as it is (D863). `fileURL`: where the file is.
    public static func wrote(
        _ store: DocumentStore, ok: Bool, ticket: SaveTicket?, fileURL: URL? = nil, center: CollabCenter? = nil
    ) {
        guard let ticket else { return }
        store.onWroteFile?(ticket, ok)
        let info = store.savingAs.removeValue(forKey: ticket.number) ?? nil
        let saved = store.savedChats.removeValue(forKey: ticket)
        guard ok else { return }
        store.fileInfos = info.map { [$0] } ?? []
        store.lockWasTurnedOff = false
        // Unless that was a save from before the password was set.
        func isBefore(_ before: PackageCrypto.Info?) -> Bool {
            before.map { info?.isSameKey(as: $0) == true } ?? (info == nil)
        }
        if let before = store.fileBefore, !isBefore(before.key?.info) { store.fileBefore = nil }
        if let before = store.sealedBefore, !isBefore(before.info) { store.sealedBefore = nil }
        WaitingCaptures.saved(store, ticket)
        store.wroteLock(ticket)
        store.savedInDoubt()
        if let fileURL { store.savedAt = fileURL }
        if let saved {
            // The file has these now, whenever an earlier save is heard of.
            store.savedChats = store.savedChats.filter { $0.key.number > ticket.number }
            store.chatsOnDisk = saved.chats
            if saved.tookOut { store.chatsCleared = false }
            // One that stays here since this save's contents were made: the file has what it wrote of it.
            // Another device's change may have given that id to another chat meanwhile.
            for chat in saved.chats where store.heldChats[chat.id] != nil {
                guard store.model.chats.contains(where: { $0.id == chat.id && $0.continues(chat) }) else { continue }
                store.heldChats[chat.id] = HeldChat(inFile: chat)
            }
            // Nor did it write what was said under "This Mac" after it started. While the file held no chats,
            // nothing held that back yet; it holds some now (D896).
            for chat in store.model.chats where store.chatsMadeHere.contains(chat.id) {
                guard !saved.chats.isEmpty, store.heldChats[chat.id] == nil,
                    store.chatsMadeAfter[chat.id, default: 0] >= ticket.number
                else { continue }
                store.heldChats[chat.id] = HeldChat(
                    inFile: saved.chats.first { $0.id == chat.id && chat.continues($0) })
            }
            // What went into the file is the file's from here on.
            let written = Set(saved.chats.map(\.id)).filter { store.heldChats[$0] == nil }
            store.chatsMadeHere.subtract(written)
        }
        let center = center ?? store.center
        // Its file has the id now.
        let taken = store.newID
        if taken?.copied != nil {
            store.newID = nil
            // What the window shows is kept under it from here on.
            if let id = documentID(store) { store.shownChats?.id = id }
        }
        let wasSettled = store.fileSeal.isSettled
        // Last, when all of it is as it is now.
        defer { if !wasSettled, store.fileSeal.isSettled { store.onSealChange?() } }
        switch store.fileSeal {
        case .removing(let old, let after) where ticket.number > after:
            store.fileSeal = .plain
            settleAfterChange(store, from: old, fileURL: fileURL, center: center)
        case .changing(let old, let new, let after) where ticket.number > after:
            store.fileSeal = .key(new)
            settleAfterChange(store, from: old, fileURL: fileURL, center: center)
        default: break
        }
        guard store.newID == nil, let id = documentID(store) else { return }
        store.idOnDisk = id
        SideFiles.claim(id, fileURL)
        if let fileURL {
            store.settledID = id
            let center = center ?? .shared
            let places = center.places
            // The session that had this place waits for an answer.
            let was = taken.flatMap { $0.asks != nil && center.record($0.source) != nil ? $0.source : nil }
            // It was saved here, so the next question doesn't say that another device did it.
            let why: PasswordGone.Why? = taken?.asks == .replaced ? .savedSince : taken?.asks
            let earlier = taken.flatMap { new in
                new.kind == .follows
                    ? ((places[new.source]?.earlier ?? []) + [new.source]).filter { $0 != id } : nil
            }
            places.note(
                id, fileURL, tag: store.fileSeal.key?.info.tag,
                was: store.staysSeparate ? nil : was ?? places[id]?.was, why: why, earlier: earlier,
                missing: store.missingSession)
            if earlier != nil { sayKept(store, center: center) }
        }
    }

    /// That save went through. `written`: what it wrote, when known.
    public static func saved(_ store: DocumentStore, to url: URL?, inPlace: Bool, written: DocumentModel? = nil) {
        guard inPlace else { return }
        session(store)?.fileSaved(to: url, written: written)
    }

    /// The document read its file: opening, or while open (Revert To Saved, a version
    /// restored, a reload). `key`: what it was decrypted with, if it's encrypted (D730).
    /// Chats kept on this device aren't in the file, so they're put back, whichever way the file
    /// was opened: without them the next save would write none over them (OPN-348's follow-ups). Those in
    /// the file, saved where chats are kept in the document, are shown with them (OPN-407).
    /// `keptChats`: those kept for a document id, as for `unlocked`. `fileURL`: the document's file, if
    /// it's known by now.
    public static func read(
        _ store: DocumentStore, _ doc: DocumentModel, key: PackageCrypto.Key? = nil, fileURL: URL? = nil,
        keptChats: ((String) -> [AIChat])? = nil
    ) {
        // What was read may be an older version, which says nothing of the file (OPN-514).
        defer { settleFileDoubt(store, at: fileURL ?? store.savedAt) }
        // A version may have another password than the file.
        if let key {
            store.fileInfos.append(key.info)
            if store.hasUnsavedPassword, store.fileSeal.key?.info.isSameKey(as: key.info) != true {
                store.sayPasswordDropped()
            }
            store.fileBefore = nil
        }
        // Its content is here again: in a live session it comes in as an edit.
        store.isLocked = false
        defer {
            WaitingCaptures.current.landWaiting(in: store, at: fileURL ?? store.savedAt ?? store.readingFrom)
        }
        let old = store.fileSeal.sealingKey
        let wasSealed = isSealed(store)
        defer { if isSealed(store) != wasSealed { store.onSealChange?() } }
        // What the window is in the middle of goes on (OPN-410). A view-only one keeps its map, and all its
        // chats beside the file's.
        let (window, held, made) = (store.model.chats, store.heldChats, store.chatsMadeHere)
        let inUse = store.chatsInUse
        let isViewOnly = session(store)?.allowsEdits == false
        let going = window.filter { isViewOnly || inUse.answering.contains($0.id) || inUse.inView.contains($0.id) }
        if let key {
            // Asked about the plain file this one takes the place of (D880).
            store.passwordGone = nil
            store.fileSeal = .key(key)
            // A version from before the password was changed: what the session keeps follows.
            if let s = session(store), old?.info != key.info { s.center?.reseal(s, from: old) }
        } else if store.fileSeal.isWithheld {
            if let s = session(store) {
                // Its window locked, so it had a password, and the file has none now: it leaves the
                // session, with what's kept as it was, until the person says what that is (D877).
                store.passwordGone = PasswordGone(
                    documentID: s.documentID, fileURL: s.fileURL, unsent: !s.client.saved.outbox.isEmpty)
                s.center?.detach(s)
            }
            store.fileSeal = .plain
        }
        if let s = session(store) { s.fileReverted(doc) } else { store.replace(with: doc) }
        noteChatsInFile(store, doc)
        identify(store, at: fileURL ?? store.savedAt, center: store.center ?? .shared)
        if let key, let old, old.info != key.info {
            // A version with another password: what's kept beside it follows, as when it's changed.
            settle(store, fileURL: fileURL, change: .init(old: old))
        } else if key != nil, let fileURL {
            // Maybe a version from before the password was removed: what was kept in the clear since
            // is sealed, and is what the window shows.
            settle(store, fileURL: fileURL)
        } else if key == nil, doc.encrypted {
            // Only a single file says so and opens without a key: Set Password did that before
            // D787. It isn't written again for it; the next save leaves the claim out.
            store.say(Loc.t("This file isn’t encrypted: single-file documents (.nexusjson) can’t have a password"))
        }
        if !going.isEmpty {
            store.chatsMadeHere = made.intersection(going.map(\.id))
            mergeChats(store, window: going, held: held, inUse: inUse, file: doc.chats, keptChats)
        }
        putBackChats(store, keptChats)
        // The window has others than those of the file and the kept ones (`showKeptChats`).
        if !going.isEmpty { store.shownChats?.shown = [] }
        takeOwnID(store, center: .shared)
        if key != nil, fileURL != nil { sayKept(store, center: nil) }
        store.didRead()
    }

    /// A document just made as a copy has been read, with the chats kept for the original: from here on
    /// it's a document of its own (D876). Not while it's locked: its id is sealed with it.
    /// The AI lock of the original's session stays with it (D878).
    private static func takeOwnID(_ store: DocumentStore, center: CollabCenter) {
        guard store.isNewCopy, !store.fileSeal.isWithheld else { return }
        store.isNewCopy = false
        guard let id = documentID(store) else { return CollabCenter.separate(store) }
        CollabCenter.separate(store, lock: center.lockForCopy(of: id))
    }

    /// The file was just read, and holds the chats of `doc`.
    private static func noteChatsInFile(_ store: DocumentStore, _ doc: DocumentModel) {
        store.shownChats = ShownChats(id: nil, inFile: doc.chats, shown: store.model.chats)
        store.heldChats = [:]
        (store.chatsOnDisk, store.chatsMadeHere, store.chatsCleared) = (doc.chats, [], false)
        store.idOnDisk = if case .string(let id)? = doc.manifestExtra["documentID"] { id } else { nil }
    }

    /// The open document's file holds other chats now: another device saved it (OPN-410). They're shown
    /// beside the window's, and go with its next save, as D891 says of two sets. The map has been merged by
    /// now. A chat that's gone from the file stays in the window: nobody says whether it was cleared, or the
    /// other device never had it (D904).
    private static func chatsChangedOnDisk(
        _ store: DocumentStore, _ file: [AIChat], _ keptChats: ((String) -> [AIChat])? = nil
    ) {
        guard file != store.chatsOnDisk ?? [] else { return }
        (store.chatsOnDisk, store.chatsCleared) = (file, false)
        guard !file.isEmpty else {
            // What stays here goes on staying here, and nothing of it is in the file.
            store.heldChats = store.heldChats.mapValues { _ in HeldChat(inFile: nil) }
            return
        }
        mergeChats(
            store, window: store.model.chats, held: store.heldChats, inUse: store.chatsInUse, file: file, keptChats)
    }

    /// Another version of the document is being merged into this one, and goes then: its chats go beside the
    /// window's, as those of a changed file do (OPN-559).
    static func takeChats(_ store: DocumentStore, from version: DocumentModel) {
        guard !version.chats.isEmpty else { return }
        let before = store.model.chats
        mergeChats(
            store, window: before, held: store.heldChats, inUse: store.chatsInUse, file: version.chats, nil)
        if store.model.chats != before { store.onNeedsSave?() }
    }

    // MARK: Chats the person changes (OPN-434)

    /// The person's own change to the chats: a question, its answer, a title, one deleted. It isn't an edit of
    /// the map, so nothing goes into undo, but it's saved all the same. Chats that go into the document make it
    /// one that needs saving. Those that stay on this device are kept at once, and the file isn't written for
    /// them; where that can't be done, they're kept with the document's next save, which is asked for.
    /// A read-only document (OPN-297) is never saved: they're in its window only, and nothing is written or
    /// asked for.
    static func editChats(_ store: DocumentStore, prefs: Preferences, _ body: (inout [AIChat]) -> Void) {
        let before = store.model.chats
        store.updateDocument { body(&$0.chats) }
        // A locked document's window has a placeholder, and nothing is written for it (D730).
        guard !store.fileSeal.isWithheld else { return }
        let now = store.model.chats
        // One with nothing in it says nothing yet.
        let changed = now.filter { !$0.messages.isEmpty && !before.contains($0) }
        let deleted = before.contains { chat in !chat.messages.isEmpty && !now.contains { $0.id == chat.id } }
        guard deleted || !changed.isEmpty else { return }
        switch prefs.string("privacy.keepChats") {
        case "none": return
        case "mac":
            // It stays here whatever the setting says later, as long as the file holds chats (D896, OPN-432).
            let onDisk = store.chatsOnDisk ?? []
            for chat in changed {
                store.chatsMadeHere.insert(chat.id)
                store.chatsMadeAfter[chat.id] = store.savesStarted
                guard !onDisk.isEmpty, store.heldChats[chat.id] == nil else { continue }
                store.heldChats[chat.id] = HeldChat(inFile: onDisk.first { $0.id == chat.id && chat.continues($0) })
            }
            if !deleted, keepAtOnce(store) { return }
        default:
            if !deleted, changed.allSatisfy({ store.heldChats[$0.id] != nil }), keepAtOnce(store) { return }
        }
        guard store.readOnlyMessage == nil else { return }
        store.onNeedsSave?()
    }

    /// Whether some of the document's chats may be nowhere but in its window, though it's saved: they couldn't be
    /// kept on this device, or a second file has no id of its own to keep them under yet. `losesChats` tells.
    /// Never those of a locked document, which aren't shown, or of a read-only one, whose closing asks nothing.
    public static func mayLoseChats(_ store: DocumentStore) -> Bool {
        !store.fileSeal.isWithheld && store.readOnlyMessage == nil
            && (store.chatsNotKept != nil || store.newID != nil)
    }

    /// Whether chats are lost if the document, as last saved, closes now: they're neither in its file nor kept on
    /// this device, and one more try doesn't keep them. They're never put into the file without the person
    /// saying so (D906), so the app asks before it closes.
    public static func losesChats(_ store: DocumentStore, prefs: Preferences) -> Bool {
        let setting = prefs.string("privacy.keepChats")
        guard mayLoseChats(store), setting != "none" else { return false }
        let lost = chatsNowhere(store)
        guard !lost.isEmpty else {
            store.chatsNotKept = nil
            return false
        }
        // Under "This Mac" every one of them is to be kept here, also one that was asked before the setting said so.
        if keepAtOnce(store, also: setting == "mac" ? lost : []), chatsNowhere(store).isEmpty { return false }
        // Asked now, and again at the next closing if the person keeps it open.
        store.chatsNotKept = store.chatsNotKept ?? store.savesStarted
        return true
    }

    /// The window's chats that are neither in its file nor kept on this device.
    private static func chatsNowhere(_ store: DocumentStore) -> Set<String> {
        let there = (store.chatsOnDisk ?? []) + keptHere(store, nil).chats
        let lost = store.model.chats.filter { chat in
            !chat.messages.isEmpty && !there.contains { $0.continues(chat) }
        }
        return Set(lost.map(\.id))
    }

    /// Settings › Clear AI Chats, in an open document: its next save writes none, nor brings back any that
    /// couldn't be read, or removed, when they were cleared.
    public static func clearChats(_ store: DocumentStore) {
        store.updateDocument { $0.chats = [] }
        (store.keptChatsUnread, store.chatsCleared) = (false, true)
        // A save that's under way still writes them.
        for ticket in store.savedChats.keys { store.savedChats[ticket]?.tookOut = false }
        (store.heldChats, store.chatsMadeHere) = ([:], [])
    }

    /// Writes the chats that stay on this device, without a save of the document. Not while that would be under
    /// an id its file doesn't have, or while its password is changing, or before the person has said which
    /// document it is: the save does it then. Nor for a read-only document. False when they weren't written.
    /// `also`: others to keep with them.
    private static func keepAtOnce(_ store: DocumentStore, also: Set<String> = []) -> Bool {
        guard store.readOnlyMessage == nil, store.newID == nil, !store.isNewCopy, store.passwordGone == nil,
            store.missingSession == nil, store.fileSeal.isSettled, let url = store.savedAt, let id = documentID(store),
            id == store.idOnDisk
        else { return false }
        let stay = store.chatsMadeHere.union(store.heldChats.keys).union(also)
        let kept = keepChats(store, stay, id, store.fileSeal.forSession(at: url))
        if kept { SideFiles.claim(id, url) }
        return kept
    }

    /// Whether the file's chat is that one, and says all of it.
    private static func says(_ inFile: AIChat, _ chat: AIChat) -> Bool {
        inFile.continues(chat) && (inFile.id == chat.id || !chat.messages.isEmpty)
    }

    /// The document's chats are the window's and the file's. Those kept on this device stay out of a file that
    /// holds chats (D896), also when it held none until now, and one of them that's `held` stays so.
    private static func mergeChats(
        _ store: DocumentStore, window: [AIChat], held: [String: HeldChat], inUse: ChatsInUse,
        file: [AIChat], _ keptChats: ((String) -> [AIChat])?
    ) {
        let before = store.shownChats
        // Which of the window's are kept here, and what the file would have to say for it to have them.
        var here: [String: AIChat] = [:]
        let made = file.isEmpty ? [] : store.chatsMadeHere
        for chat in window where held[chat.id] != nil || made.contains(chat.id) && !chat.messages.isEmpty {
            here[chat.id] = chat
        }
        for chat in file.isEmpty ? [] : keptHere(store, keptChats).chats {
            // It was in the file when that was read, or the person has put it into the document since.
            if before?.inFile.contains(where: { says($0, chat) }) == true { continue }
            let shown = window.filter { $0.continues(chat) }
            let now =
                shown.first { $0.id == chat.id } ?? shown.first { here[$0.id] == nil && !chat.messages.isEmpty }
            if let now, here[now.id] == nil { here[now.id] = chat }
        }
        let (chats, ids) = AIChat.merging(
            window: window, file: file, canvases: Set(store.model.canvases.keys), answering: inUse.answering,
            inView: inUse.inView)
        var stays: [String: HeldChat] = [:]
        for (old, chat) in here {
            let id = ids[old] ?? old
            let inFile = file.first { $0.id == id }
            if let inFile, inFile.continues(chat) { continue }
            stays[id] = HeldChat(inFile: inFile)
        }
        // Those that the file had before, or the person put into the document, count as the file's still.
        let were = window.filter { chat in
            before?.inFile.contains { $0.id == chat.id && chat.continues($0) } == true
        }
        let files = Set(file.map(\.id)).union(were.map { ids[$0.id] ?? $0.id })
        let unchanged = before.map { $0.shown == window } ?? false
        store.heldChats = stays
        store.chatsMadeHere = Set(store.chatsMadeHere.map { ids[$0] ?? $0 })
        store.setChats(chats, ids: ids, inUse: inUse)
        store.shownChats = ShownChats(
            id: before?.id, inFile: chats.filter { stays[$0.id] == nil && files.contains($0.id) },
            shown: unchanged ? chats : before?.shown ?? [])
    }

    /// The chats couldn't be kept on this device: said in the window, once for each save. The next one
    /// writes them all again (OPN-427).
    private static func sayIfNotKept(_ store: DocumentStore, _ kept: Bool) {
        guard !kept else { return store.chatsNotKept = nil }
        guard store.chatsNotKept != store.savesStarted else { return }
        store.chatsNotKept = store.savesStarted
        store.say(
            HostDevice.current.says(
                Loc.t("Couldn’t keep this document’s AI chats on this Mac · the next save tries again")))
    }

    /// When the file holds chats, those kept on this device are shown and stay here: they aren't written into
    /// it until the person says so (D896). They were made when chats were to stay on this device, and a file
    /// that has been handed on can't be called back. A file without any takes them, as it always has.
    private static func holdBack(_ kept: [AIChat], _ store: DocumentStore) {
        let inFile = store.shownChats?.inFile ?? []
        let chats = store.model.chats
        var held = store.heldChats.filter { id, _ in chats.contains { $0.id == id } }
        for chat in kept where !inFile.isEmpty {
            // The file says all of it already.
            if inFile.contains(where: { says($0, chat) }) { continue }
            let shown = chats.filter { $0.continues(chat) }
            guard let now = shown.first(where: { $0.id == chat.id }) ?? shown.first(where: { held[$0.id] == nil })
            else { continue }
            held[now.id] = HeldChat(inFile: inFile.first { $0.id == now.id && now.continues($0) })
        }
        if held != store.heldChats { store.heldChats = held }
    }

    /// What was said since in the chats that stay on this device is kept with them.
    private static func keepHeldChats(_ store: DocumentStore, _ documentID: String, _ seal: FileSeal) {
        guard !seal.isWithheld else { return }
        keepChats(store, Set(store.heldChats.keys), documentID, seal)
    }

    /// Those of the window's chats, as they are now, beside the others that are kept.
    @discardableResult
    private static func keepChats(
        _ store: DocumentStore, _ ids: Set<String>, _ documentID: String, _ seal: FileSeal
    ) -> Bool {
        let before = ChatStore.load(documentID: documentID, seal: seal)
        let now = AIChat.updating(before, with: store.model.chats.filter { ids.contains($0.id) })
        let kept = now == before || ChatStore.save(now, documentID: documentID, seal: seal)
        // These are kept, but one that couldn't be earlier may still be nowhere: that isn't forgotten.
        if !kept || chatsNowhere(store).isEmpty { sayIfNotKept(store, kept) }
        return kept
    }

    /// The person said that the chats kept on this device go into the document. What's kept here stays too.
    static func addKeptChats(_ store: DocumentStore) {
        guard !store.heldChats.isEmpty else { return }
        (store.heldChats, store.chatsMadeHere) = ([:], [])
        store.shownChats?.inFile = store.model.chats
        store.onNeedsSave?()
    }

    /// The AI chats kept on this device (Settings › Privacy & Data › Keep AI chats) go beside those the
    /// window has: a file saved elsewhere may hold some, and neither set takes the other's place (OPN-407).
    /// Those that are there already aren't added again.
    private static func putBackChats(_ store: DocumentStore, _ keptChats: ((String) -> [AIChat])?) {
        let (id, here) = keptHere(store, keptChats)
        guard let id else { return }
        let chats = AIChat.merging(here, into: store.model.chats, canvases: Set(store.model.canvases.keys))
        if chats != store.model.chats { store.updateDocument { $0.chats = chats } }
        holdBack(here, store)
        store.keptChatsUnread = keptChats == nil && ChatStore.isUnreadable(documentID: id, seal: store.fileSeal)
        store.shownChats = ShownChats(id: id, inFile: store.shownChats?.inFile ?? [], shown: chats)
    }

    /// Before the window's chats are written in place of all that's kept here: those that couldn't be read
    /// earlier are shown first, if they can be now. While they can't, `ChatStore` writes nothing over them.
    private static func readUnreadChats(_ store: DocumentStore) {
        if store.keptChatsUnread { putBackChats(store, nil) }
    }

    /// The chats kept on this device for the document, and the id they're kept under: until a second file
    /// has an id of its own on disk, that's the one it had.
    private static func keptHere(
        _ store: DocumentStore, _ keptChats: ((String) -> [AIChat])?
    ) -> (id: String?, chats: [AIChat]) {
        guard var id = documentID(store) else { return (nil, []) }
        func kept(_ id: String) -> [AIChat] {
            keptChats?(id) ?? ChatStore.load(documentID: id, seal: store.fileSeal)
        }
        var chats: [AIChat]
        if let new = store.newID, new.copied == nil {
            id = new.source
            chats = kept(id)
            // Its own from before, beside those kept since.
            if new.kind == .follows { chats = AIChat.merging(kept(new.id), into: chats) }
        } else {
            chats = kept(id)
        }
        return (id, chats)
    }

    /// Which document it is was settled after it was read: the window shows the chats kept for that one,
    /// and not those of the id its file says. A window that has had others since keeps all of them.
    private static func showKeptChats(_ store: DocumentStore) {
        let source = store.newID.flatMap { $0.copied == nil ? $0.source : nil } ?? documentID(store)
        if let before = store.shownChats, before.id != source, store.model.chats == before.shown {
            store.updateDocument { $0.chats = before.inFile }
            store.heldChats = [:]
        }
        putBackChats(store, nil)
    }

    /// The document read an encrypted file it has no password for yet: nothing about it is
    /// written until it's unlocked (D730). `inWindow`: the document is open (Revert To Saved, a
    /// version restored), so it locks as an idle one does: its content leaves the window, which
    /// shows this placeholder, and the app asks for the password.
    public static func openedLocked(_ store: DocumentStore, inWindow placeholder: DocumentModel? = nil) {
        guard let placeholder else {
            store.isLocked = true
            return store.fileSeal = .withheld
        }
        // What the window holds is what was read, so a password set here goes with what it was set for.
        if store.hasUnsavedPassword { store.sayPasswordDropped() }
        locked(store, placeholder: placeholder)
        store.sealedBefore = nil
        session(store)?.reverting = true
        store.onSealChange?()
    }

    /// The key in memory, if it's the one for an encrypted file with these parameters: reading
    /// the file again needs no password then, also when it was removed and the file hasn't been
    /// saved without it yet.
    public static func keyInMemory(_ store: DocumentStore, for info: PackageCrypto.Info) -> PackageCrypto.Key? {
        [store.fileSeal.sealingKey, store.fileSeal.key].compactMap { $0 }
            .first { $0.info.salt == info.salt && $0.info.iterations == info.iterations }
    }

    /// The document read its encrypted file again (Revert To Saved, a version restored) and the
    /// key in memory opens it, whatever Touch ID and the Keychain say. Returns what it read, or
    /// nil, with nothing changed, when that key isn't the file's.
    public static func readWithKeyInMemory(
        _ store: DocumentStore, _ files: [String: Data], fileURL: URL? = nil,
        keptChats: ((String) -> [AIChat])? = nil
    ) throws -> DocumentModel? {
        guard let info = PackageCrypto.info(files), let key = keyInMemory(store, for: info),
            let opened = try? PackageCrypto.decrypt(files, with: key)
        else { return nil }
        let doc = try NexusPackage.read(files: opened)
        read(store, doc, key: key, fileURL: fileURL, keptChats: keptChats)
        return doc
    }

    /// The document was given a password, another password, or (`key` nil) none (D730). Its file
    /// is saved first: what's kept beside it stays as it is until then, and follows in `wrote`
    /// (D788). A new document has no file, so it follows at once. `store.onNotice` hears which
    /// recovery snapshots couldn't (D786).
    /// `fileURL`: the document's own file. Ignored while the document is locked: its file keeps
    /// the password it has. A single file can't have one (D787). False when nothing changed.
    /// A copy of a document gets an id of its own here, so nothing kept for the original changes.
    @discardableResult
    public static func passwordChanged(
        _ store: DocumentStore, to key: PackageCrypto.Key?, fileURL: URL?, center: CollabCenter? = nil
    ) -> Bool {
        guard !store.fileSeal.isWithheld, key == nil || !isSingleFile(fileURL) else { return false }
        let old = store.fileSeal.sealingKey
        guard key != nil || store.fileSeal.key != nil else { return false }
        if session(store) == nil, let id = documentID(store), SideFiles.areAnothers(id, fileURL) {
            // It takes sealed copies along to a new password.
            store.idBeforePassword = key == nil ? nil : store.idBeforePassword ?? id
            CollabCenter.separate(store)
        }
        if let key, fileURL == nil {
            store.fileSeal = .key(key)
            settleAfterChange(store, from: old, fileURL: nil, center: center)
        } else if let key {
            markUnanswered(store, key, fileURL: fileURL, center: center ?? .shared)
            store.passwordGone = nil
            store.fileSeal = .changing(old: old, new: key, after: store.savesStarted)
        } else if let old {
            store.fileSeal = .removing(old, after: store.savesStarted)
        } else {
            // A first password taken back before it was saved.
            store.fileSeal = .plain
        }
        store.onSealChange?()
        return true
    }

    /// A password set, or changed again, before the question about a lost one has its answer: it isn't
    /// one, so the next opening asks (D880). Said before the save with it, which may be the last. Also when
    /// the Keychain can't say whether there's a question: that's told once it can (OPN-424).
    private static func markUnanswered(
        _ store: DocumentStore, _ key: PackageCrypto.Key, fileURL: URL?, center: CollabCenter
    ) {
        guard session(store) == nil, let id = documentID(store),
            center.isUnanswered(id, store.fileSeal) || center.versions(id) == nil && center.keepsSession(id),
            center.isSessionsFile(fileURL, id)
        else { return }
        center.passwordSet(id, key, before: store.fileSeal.sealingKey)
    }

    private static func documentID(_ store: DocumentStore) -> String? {
        if case .string(let id)? = store.model.manifestExtra["documentID"] { id } else { nil }
    }

    // MARK: What's kept beside a document (D786, D788, D863)

    private static func settleAfterChange(
        _ store: DocumentStore, from old: PackageCrypto.Key?, fileURL: URL?, center: CollabCenter?
    ) {
        reseal(store, from: old, fileURL: fileURL, center: center)
        let done = settle(store, fileURL: fileURL, change: .init(old: old))
        // Never after a removal: what's kept is still sealed with it, and so may a copy be (OPN-385).
        if done, store.newID == nil, store.fileSeal.key != nil, let old,
            !keepsAny(store, sealedWith: old.info, center: center)
        {
            RememberedPasswords.current.forget(old.info)
        }
        if store.chatsWait, let id = documentID(store) {
            readUnreadChats(store)
            sayIfNotKept(store, ChatStore.save(store.model.chats, documentID: id, seal: store.fileSeal))
            // The file still has its own: another save takes them out, or tries again to keep them (OPN-436).
            if store.chatsOnDisk?.isEmpty == false { store.onNeedsSave?() }
        }
        if store.heldChatsWait, let id = documentID(store) { keepHeldChats(store, id, store.fileSeal) }
        (store.chatsWait, store.heldChatsWait) = (false, false)
        // What a new password has sealed again is shown in its new form: nothing to say of the old.
        if done, store.fileSeal.key != nil, let id = documentID(store) {
            SideFiles.mention(hidden(store, id, center: center), id)
        }
        sayKept(store, center: center)
    }

    /// Whether a file that's kept, or another document's own, is still sealed with that key, whichever
    /// document it's of (D876). The names of chats and snapshots say so, and the headers of session files.
    private static func keepsAny(
        _ store: DocumentStore, sealedWith info: PackageCrypto.Info, center: CollabCenter?
    ) -> Bool {
        guard let id = documentID(store) else { return false }
        let center = center ?? session(store)?.center ?? .shared
        return ChatStore.keepsAny(sealedWith: info) || SnapshotStore.keepsAny(sealedWith: info, documentID: id)
            || center.keepsAny(sealedWith: info)
            // The document it's a copy of has that password too, whatever is kept beside it.
            || center.places.others(than: id, haveTag: info.tag)
    }

    /// What's kept beside a document with a password is sealed with it: when it opens (`change` nil),
    /// and after the password was set or changed. True when all of it could be.
    @discardableResult
    static func settle(_ store: DocumentStore, fileURL: URL?, change: PasswordChange? = nil) -> Bool {
        // Not before its first save with a new id: what's kept is the other document's until then.
        guard store.newID == nil, store.fileSeal.isSettled, let id = documentID(store),
            let key = store.fileSeal.key
        else { return true }
        let another = SideFiles.areAnothers(id, fileURL)
        let shown = ChatStore.load(documentID: id, seal: store.fileSeal)
        var chats = ChatStore.settle(documentID: id, key: key, another: another, change: change)
        var left = SnapshotStore.settle(documentID: id, key: key, another: another, change: change)
        if let source = store.idBeforePassword {
            // A copy with a new id: what it kept under it until the save, above, and now what it had.
            if chats == .nothingToTake {
                chats = ChatStore.settle(documentID: id, key: key, another: another, change: change, from: source)
            }
            let copied = SnapshotStore.settle(
                documentID: id, key: key, another: another, change: change, from: source)
            left.unwritten += copied.unwritten
            store.idBeforePassword = nil
        }
        if chats == .taken {
            // They may have been sealed from a later file than the one that was shown.
            if store.model.chats == shown { store.updateDocument { $0.chats = store.shownChats?.inFile ?? [] } }
            putBackChats(store, nil)
        }
        sayUnconverted(store, left)
        return chats != .failed && left == .init()
    }

    /// The files kept for the document that it isn't shown.
    private static func hidden(_ store: DocumentStore, _ id: String, center: CollabCenter?) -> [String] {
        let key = store.fileSeal.key
        return ChatStore.hidden(id, for: key) + SnapshotStore.hidden(documentID: id, for: key)
            + (center?.hiddenFiles(id, sealed: key != nil) ?? [])
    }

    /// Something is kept for the document that isn't shown: said once for each new set of such files,
    /// so nobody takes them for lost (D790, D863).
    static func sayKept(_ store: DocumentStore, center: CollabCenter?) {
        guard store.newID == nil, store.fileSeal.isSettled, let id = documentID(store) else { return }
        // Those of the ids this file had here before, which no document has now (D876).
        let earlier = (center ?? store.center)?.places[id]?.earlier ?? []
        let key = store.fileSeal.key
        func all() -> [String] {
            hidden(store, id, center: center)
                + earlier.flatMap { ChatStore.hidden($0, for: key) + SnapshotStore.hidden(documentID: $0, for: key) }
        }
        guard SideFiles.mention(all(), id) else { return }
        if let key { for id in [id] + earlier { SnapshotStore.keepHidden(documentID: id, for: key) } }
        SideFiles.mention(all(), id)
        store.say(keptNotShown)
    }

    static var keptNotShown: String {
        Loc.t(
            "Earlier AI chats, recovery snapshots or session files of this document are kept, sealed with a password it had before. They aren’t shown."
        )
    }

    static func sayUnconverted(_ store: DocumentStore, _ left: SnapshotStore.Unconverted) {
        func names(_ list: [RecoverySnapshot]) -> String {
            list.map { $0.date.formatted(date: .abbreviated, time: .shortened) }.joined(separator: ", ")
        }
        var lines: [String] = []
        if !left.setAside.isEmpty {
            lines.append(Loc.f("Couldn’t open these recovery snapshots, set aside: %@", names(left.setAside)))
        }
        if !left.unwritten.isEmpty {
            lines.append(
                Loc.f("Couldn’t convert these recovery snapshots, kept as they were: %@", names(left.unwritten)))
        }
        if !lines.isEmpty { store.say(lines.joined(separator: " · ")) }
    }

    // MARK: Single files (D787)

    /// A `.nexusjson`: read by people, scripts and version control, so always in the clear.
    public static func isSingleFile(_ url: URL?) -> Bool { url?.pathExtension.lowercased() == "nexusjson" }

    /// Set Password on a single file: the reason it's refused, and what to do instead.
    public static var noPasswordForSingleFile: String {
        Loc.t(
            "A single-file document (.nexusjson) is readable by anyone who has the file, so it can’t have a password. Save it as an OpenNexus document (.nexus), then set the password."
        )
    }

    /// Writing a document that has a password as a single file.
    public struct SingleFileRefusal: LocalizedError {
        public var errorDescription: String? {
            Loc.t(
                "This document has a password, and a single-file document (.nexusjson) is readable by anyone who has the file. Save it as an OpenNexus document (.nexus), or remove the password first."
            )
        }
    }

    /// Before a document's contents are made for a single file: throws while it has a password,
    /// locked or not.
    public static func checkSingleFile(_ store: DocumentStore) throws {
        if store.fileSeal.key != nil || store.fileSeal.isWithheld { throw SingleFileRefusal() }
    }

    /// What the session keeps on disk, written again as `store.fileSeal` now says. Also for a
    /// document that isn't in its session at the moment (the network is off).
    private static func reseal(
        _ store: DocumentStore, from old: PackageCrypto.Key?, fileURL: URL?, center: CollabCenter?
    ) {
        if let s = session(store) {
            s.center?.reseal(s, from: old)
            // Also when nothing could be written yet: the session's state is still to come.
            if old != nil, s.sessionSeal.sealingKey == nil { s.center?.passwordRemoved(s.documentID) }
        } else if case .string(let id)? = store.model.manifestExtra["documentID"] {
            let center = center ?? .shared
            if store.fileSeal.sealingKey == nil {
                // Removed outside the session: said in the Keychain, so nobody is asked (D877). Not for
                // a file that may be a copy of the session's.
                if let old, center.isCertainlySessionsFile(fileURL, id, old) { center.passwordRemoved(id) }
            } else if store.missingSession != nil
                || center.isUnanswered(id, store.fileSeal)
                || old == nil && center.wasSealed(id)
            {
                // A password set on a plain file that may have taken the encrypted one's place, and the
                // person hasn't said so (D877, D880), or on one that may be a copy of the session's file
                // (D876): what's kept waits for the answer.
                return
            } else if center.isSessionsFile(fileURL, id) {
                center.convertFiles(id, to: store.fileSeal.forSession(at: fileURL), from: old)
            }
        }
    }

    /// An encrypted document locked: its content left memory, and `placeholder` is shown in
    /// its place until it's unlocked. A live session leaves the window alone meanwhile: the
    /// others' edits wait in its replica, not in the placeholder (OPN-286).
    /// The placeholder keeps the document's id, so closing the document while it's locked
    /// still finds its session (OPN-347).
    /// The session writes what it has, then the key goes: nothing is written for the session
    /// until the unlock (D730).
    /// A new password whose save hasn't landed is taken as the document's: what's kept beside it is
    /// sealed with it now, so nothing is left in the clear (D790). `fileURL`: where the file is.
    /// What's known of the file is sealed with the document's key, for the merge after the unlock, and its chats
    /// go. A live session keeps its own copy of the map, which the others' edits go into meanwhile.
    public static func locked(_ store: DocumentStore, placeholder: DocumentModel, fileURL: URL? = nil) {
        if case .changing(let old, let new, _) = store.fileSeal {
            // The file still has the old one, and the unlock is to know it (OPN-514).
            store.fileBefore = store.fileBefore ?? FileBefore(key: old)
            store.fileSeal = .key(new)
            reseal(store, from: old, fileURL: fileURL, center: nil)
            settle(store, fileURL: fileURL, change: .init(old: old))
        }
        session(store)?.lock()
        store.fileBase.seal(with: store.fileSeal.key ?? store.fileSeal.sealingKey, inSession: session(store) != nil)
        if let before = store.fileBefore { store.sealedBefore = store.fileSeal.key.map(before.sealed) }
        store.fileBefore = nil
        store.forgetChats()
        ViewerCopy.forget()
        store.fileSeal = .withheld
        // No key stays in memory (D730).
        store.newID?.keys = []
        var placeholder = placeholder
        if let id = store.model.manifestExtra["documentID"] { placeholder.manifestExtra["documentID"] = id }
        // Sealed, not read: the AI lock reads as locked while the placeholder is shown, and the
        // placeholder's own flag is never used (routing R2).
        store.seal(showing: placeholder)
    }

    /// The document was unlocked: `doc` is what it held when it locked. In a live session the
    /// window then takes the session's state, so edits the others made while it was locked
    /// aren't lost or written over (OPN-286).
    /// `rejoin`: the window's controller, for a document that was opened locked and so isn't
    /// in its session yet. `keptChats`: the AI chats kept on this device for a document id
    /// (Settings › Privacy & Data › Keep AI chats). Returns the session the window is in afterwards.
    /// `key`: what it was unlocked with. An encrypted document handed over without one has
    /// nothing written for its session (D730).
    @discardableResult
    public static func unlocked(
        _ store: DocumentStore, _ doc: DocumentModel, key: PackageCrypto.Key? = nil,
        rejoin controller: CanvasController? = nil, fileURL: URL? = nil,
        center: CollabCenter = .shared, keptChats: ((String) -> [AIChat])? = nil
    ) -> CollabSession? {
        defer { WaitingCaptures.current.landWaiting(in: store, at: fileURL ?? store.savedAt) }
        // It can say which document it is now.
        defer { store.onSealChange?() }
        store.fileSeal = key.map(FileSeal.key) ?? (doc.encrypted ? .withheld : .plain)
        if let key { store.fileInfos.append(key.info) }
        store.fileBefore = store.sealedBefore.flatMap { before in key.flatMap { FileBefore(before, with: $0) } }
        store.sealedBefore = nil
        // A window that locked again reads back what it held, which its file may not have yet.
        let (open, inFile) = (store.ai.hasRead, store.fileHasLock)
        store.replace(with: doc)
        if open { store.fileHasLock = inFile }
        noteChatsInFile(store, doc)
        identify(store, at: fileURL, center: center)
        // Maybe a version from before the password was removed, as in `read`.
        if let fileURL { settle(store, fileURL: fileURL) }
        // Chats kept on this device were left out of the sealed files: back, as on opening (OPN-349).
        putBackChats(store, keptChats)
        takeOwnID(store, center: center)
        if let s = session(store) {
            s.unlock()
            // It locked on reverting to `doc`: that's an edit of this window's, as in `read`.
            if s.reverting {
                s.reverting = false
                s.fileReverted(doc)
                putBackChats(store, keptChats)
            }
            // What arrived while it was locked is written now, with the key it was unlocked
            // with, which may be another version's (D730).
            s.center?.reseal(s, from: nil)
            if fileURL != nil { sayKept(store, center: s.center) }
            return s
        }
        // Opened locked: the session couldn't be found before; it can now (OPN-347).
        guard let controller, let id = documentID(store) else { return nil }
        return opened(controller, documentID: id, fileURL: fileURL, center: center)
    }

    /// The file changed on disk while open. Its chats go beside the window's (OPN-410), also in a live session,
    /// which shares none, and in a view-only one. Returns the clashes that kept this copy's version
    /// (for the window's "Updated from disk" toast), or nil when nothing was merged here and
    /// the session said what happened instead.
    public static func changedOnDisk(
        _ store: DocumentStore, _ disk: DocumentModel, base: DocumentModel, focus: CanvasID
    ) -> [String]? {
        defer { chatsChangedOnDisk(store, disk.chats) }
        if let s = session(store) { return s.fileChanged(disk, base: base, focus: focus) }
        return store.mergeExternal(disk, base: base, focus: focus)
    }

    /// What a change to the open document's file did in its window.
    public enum DiskChange: Equatable, Sendable {
        /// The file says what the window knew.
        case nothing
        /// Only its AI lock changed. One set elsewhere is taken; one lifted there isn't (D684).
        case lock
        /// Only its AI chats changed, and maybe its lock: they're beside the window's.
        case chats
        /// Merged as one undo step, with the clashes that kept this copy's version.
        case merged([String])
        /// The session dealt with it, and said so.
        case session
    }

    /// What the open document's file holds, now that the file presenter says it changed. Nil when it can't be
    /// read, or is sealed with another key than those in memory: nothing is taken from it then, and no
    /// remembered password is tried (D788, D790). What follows from that is `changed`'s.
    public static func changedFile(_ store: DocumentStore, at url: URL) -> DocumentModel? {
        if case .document(let doc) = opened(store, onDisk(at: url)) { doc } else { nil }
    }

    /// The file presenter says that the file changed, and `disk` is what it holds now; the Mac and the iPad
    /// alike. `base`: what the window knew it to hold. The apps take `disk` for the new base unless this says
    /// `nothing`, so whatever else is to be learned from it, whichever part changed, comes first here.
    public static func diskChanged(
        _ store: DocumentStore, _ disk: DocumentModel, base: DocumentModel, focus: CanvasID
    ) -> DiskChange {
        // Only once its lock is taken (OPN-514).
        defer { store.noFileDoubt() }
        // Once `disk` is the base, a lock that wasn't taken from it never would be.
        store.takeLock(from: disk, base: base)
        if store.lockWasTurnedOff, disk.aiLocalOnly { store.sayLockIsBack() }
        store.lockWasTurnedOff = false
        guard disk.canvases != base.canvases || disk.canvasOrder != base.canvasOrder || disk.theme != base.theme
        else {
            guard disk.chats != store.chatsOnDisk ?? [] else {
                return disk.aiLocalOnly == base.aiLocalOnly ? .nothing : .lock
            }
            chatsChangedOnDisk(store, disk.chats)
            return .chats
        }
        guard let conflicts = changedOnDisk(store, disk, base: base, focus: focus) else { return .session }
        return .merged(conflicts)
    }

    /// Whether both have the same canvases, tab order and theme, as they'd be written: one that was written here and
    /// one that was read of it are.
    static func isSameContent(_ a: DocumentModel, _ b: DocumentModel) -> Bool { Reopening.sameShared(a, b) }

    /// The iPad starts closing the document; its last save is still to come. Returns the
    /// session, to hand to `closed` when the close is done.
    public static func closing(documentID: String?, center: CollabCenter = .shared) -> CollabSession? {
        guard let documentID, let s = center.sessions[documentID] else { return nil }
        s.closing = true
        return s
    }

    /// The document closed. `confirmedWrite`: its last save is known to be done (the iPad
    /// says so only when closing). `session`: the one `closing` returned; if the document
    /// was opened again meanwhile, that window has the session now and nothing happens.
    public static func closed(
        documentID: String?, confirmedWrite: Bool = false, session: CollabSession? = nil,
        center: CollabCenter = .shared
    ) {
        guard let documentID else { return }
        if let session {
            guard center.sessions[documentID] === session || center.sessions[documentID] == nil else { return }
        }
        // A window that wasn't in the session has said nothing about its files (D877).
        let wasIn = session != nil || center.sessions[documentID] != nil
        center.suspend(documentID)
        if confirmedWrite, wasIn { center.confirmFileWrite(documentID) }
    }

    static func session(_ store: DocumentStore) -> CollabSession? { store.collab as? CollabSession }
}

/// The chats a window showed when they were last put together (`SessionFile.putBackChats`).
struct ShownChats {
    /// The id whose kept ones are among them; nil when none were looked for yet.
    var id: String?
    /// Those the file held.
    var inFile: [AIChat]
    var shown: [AIChat]
}

/// A chat kept on this device that the window shows, and that isn't written into the file (D896).
public struct HeldChat: Equatable, Sendable {
    /// What the file has of it: an earlier part, or nothing.
    var inFile: AIChat?
}

/// One save of a document's own file, from its contents being made to its end.
public struct SaveTicket: Hashable, Sendable {
    let number: Int
}

/// The iPad's saves (`UIDocument`), each paired with the ticket of the contents made for it,
/// so a save's end hands `SessionFile.wrote` that save's own ticket (round 3 of the review of
/// #37, i1). `TouchDocument` calls `begin` as a save starts, `made` when it makes contents,
/// `called` once `UIDocument`'s save has returned, and `ended` when the save is done.
@MainActor
public final class DocumentSaves {
    /// One save, from its start to its end, and the ticket of the contents made for it. Read
    /// and written on the main actor only.
    public final class Save: @unchecked Sendable {
        var ticket: SaveTicket?
        /// What it writes, for the document's `FileBase`.
        var base: FileBase.Save?
    }

    /// The save whose `super.save` is running: `UIDocument` makes its contents then,
    /// synchronously, on the calling queue.
    var current: Save?

    public nonisolated init() {}

    public func begin() -> Save {
        let save = Save()
        current = save
        return save
    }

    /// Contents were made (`ticket` nil: a locked document's, which make none). They go with
    /// the save making them; contents made outside a save go with none, so no save's end
    /// takes their ticket.
    public func made(_ ticket: SaveTicket?) {
        current?.ticket = ticket
    }

    /// The same, with what they hold, which the file is taken to hold once the save has written it.
    public func made(_ base: FileBase.Save) {
        made(base.ticket)
        current?.base = base
    }

    /// `UIDocument`'s save has returned: its contents are made.
    public func called(_ save: Save) {
        if current === save { current = nil }
    }

    /// The save ended: the ticket of the contents it made, if any.
    public func ended(_ save: Save) -> SaveTicket? { save.ticket }

    /// The save ended, and `store` hears of it all. A session hears only at closing (`SessionFile.closed`).
    public func ended(_ save: Save, ok: Bool, store: DocumentStore, fileURL: URL, _ check: SaveCheck) {
        SessionFile.wrote(store, ok: ok, ticket: ended(save), fileURL: fileURL)
        // Nothing lands for it, so what the saves before it wrote is let go here.
        if !ok { check.landed() }
        guard let base = save.base else { return }
        store.fileBase.ended(base, ok: ok)
        if ok { SessionFile.landed(store, at: fileURL, check) }
    }
}

/// What a document knows its own file holds: the base for merging a change made to the file
/// elsewhere (M9, and a live session's `fileChanged`). Moved by reads, and by a save only once
/// it has written the document's own file, to what that save wrote (OPN-63): a copy saved
/// elsewhere, or an autosave kept aside while changes wait to be kept or discarded, isn't the
/// file. Each save carries its own handle, so two saves under way at once don't mix.
/// While the document is locked all of it is sealed with the key the document had (D921's rule).
@MainActor
public final class FileBase {
    /// Nil also while the document is locked.
    public private(set) var model: DocumentModel?
    /// The same while the document is locked.
    private var sealed: [String: Data]?
    private struct Running { weak var save: Save? }
    private var running: [Running] = []

    public init(_ model: DocumentModel? = nil) { self.model = model }

    /// The file was read (opened, reverted, merged from disk).
    public func read(_ model: DocumentModel) { (self.model, sealed) = (model, nil) }

    /// One save, from start to finish.
    public final class Save {
        public let inPlace: Bool
        /// What it writes, taken when the contents are made. Nil from a lock until the unlock.
        public internal(set) var written: DocumentModel?
        /// Its contents were made.
        var isMade = false
        /// `written` while the document is locked, and once more for its live session, which has the map in the
        /// clear all the same and has to be told what the file holds.
        fileprivate var sealed: [String: Data]?
        fileprivate var forSession: DocumentModel?
        /// Its ticket, from `SessionFile.willSave`.
        var ticket: SaveTicket?
        /// The file had changed by the time the contents were made, so they weren't put in its place.
        var refusal: SaveCheck.Refusal?
        init(inPlace: Bool) { self.inPlace = inPlace }
    }

    /// A save starting. `inPlace`: it writes the document's own file.
    public func begin(inPlace: Bool) -> Save {
        let save = Save(inPlace: inPlace)
        running = running.filter { $0.save != nil } + [Running(save: save)]
        return save
    }

    /// The save makes the contents to write (NSDocument's `fileWrapper`): what it writes is
    /// the store's model now, and a live session hears of it.
    public func writing(_ save: Save?, store: DocumentStore) {
        guard let save else { return }
        save.written = store.model
        save.isMade = true
        save.ticket = SessionFile.willSave(store, inPlace: save.inPlace)
    }

    /// The save finished. Only one that wrote the document's own file moves the base.
    public func finished(_ save: Save, ok: Bool, store: DocumentStore, url: URL?) {
        if save.inPlace, save.isMade { SessionFile.wrote(store, ok: ok, ticket: save.ticket, fileURL: url) }
        guard ended(save, ok: ok) else { return }
        SessionFile.saved(store, to: url, inPlace: true, written: save.written ?? save.forSession)
    }

    /// The same for the base alone. Whether the save wrote the file.
    @discardableResult
    func ended(_ save: Save, ok: Bool) -> Bool {
        running.removeAll { $0.save == nil || $0.save === save }
        guard ok, save.inPlace, save.isMade else { return false }
        if let written = save.written {
            read(written)
        } else if model == nil, let written = save.sealed {
            // The document has locked since, and still is.
            sealed = written
        }
        return true
    }

    /// A save of the document's own file has made its contents, and no word of its end has come.
    public var isSaving: Bool {
        running.contains { $0.save.map { $0.inPlace && $0.isMade } ?? false }
    }

    /// The document locks: what's here, and what the saves under way write, is sealed with its key. What can't
    /// be sealed goes.
    func seal(with key: PackageCrypto.Key?, inSession: Bool) {
        func sealing(_ model: DocumentModel) -> [String: Data]? {
            key.flatMap { try? PackageCrypto.encrypt(NexusPackage.files(for: model), with: $0) }
        }
        if let model { (self.model, sealed) = (nil, sealing(model)) }
        for save in running.compactMap(\.save) {
            guard let written = save.written else { continue }
            (save.written, save.sealed) = (nil, sealing(written))
            if inSession { save.forSession = written }
        }
    }

    /// The document was unlocked with that key. What another one sealed isn't known any more.
    func open(with key: PackageCrypto.Key) {
        func opening(_ files: [String: Data]) -> DocumentModel? {
            (try? PackageCrypto.decrypt(files, with: key)).flatMap { try? NexusPackage.read(files: $0) }
        }
        if model == nil { model = sealed.flatMap(opening) }
        sealed = nil
        for save in running.compactMap(\.save) where save.written == nil {
            (save.written, save.sealed) = (save.forSession ?? save.sealed.flatMap(opening), nil)
            save.forSession = nil
        }
    }

    /// A lock that the file is found to have next is taken, also if it had one when it was last known.
    func forgetLock() { model?.aiLocalOnly = false }
}

#if os(macOS)
/// The Mac's document as far as its file is concerned: its store, and the `FileBase` its saves
/// move. `NexusDocument` is one; the tests save one through AppKit, as the app does (OPN-303).
open class FileBaseDocument: NSDocument {
    /// Unread until the file is read (or the document is new): its AI lock reads as locked.
    public let store = DocumentStore(unread: .blank())
    /// What the file holds, moved only by reads and by saves that write the file (OPN-63).
    public var fileBase: FileBase { store.fileBase }
    /// The save making its contents now (each save has its own), and its operation.
    private var currentSave: FileBase.Save?
    private var currentOperation: NSDocument.SaveOperationType?
    /// Looks at the file once more just before a save is put in its place (OPN-527).
    let saveCheck = SaveCheck()
    /// The last save that started writes the document's own file.
    private var currentIsOwn = false

    /// The type of a single-file document (`.nexusjson`).
    public nonisolated static let singleFileType = "com.opennexus.json-document"

    /// Whether a save writes the store's model (not while an encrypted document is locked:
    /// it's written back exactly as it was read).
    open var savesStoreModel: Bool { lockedFiles == nil }

    /// An encrypted package waiting for its password (the window shows the unlock prompt): what every
    /// save writes until then.
    public nonisolated(unsafe) var lockedFiles: [String: Data]?
    /// How that compares with the file. Whoever sets `lockedFiles` says it.
    public nonisolated(unsafe) var held = HeldContent.unsaved

    open override func save(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        // A document of a type that didn't load writes nothing (OPN-297): a save the person
        // asked for is refused with the reason, an autosave ends having written nothing.
        if let why = store.readOnlyMessage {
            let autosave = saveOperation == .autosaveInPlaceOperation || saveOperation == .autosaveElsewhereOperation
            return completionHandler(autosave ? nil : Self.readOnlyError(why))
        }
        let inPlace =
            saveOperation == .saveOperation || saveOperation == .saveAsOperation
            || saveOperation == .autosaveInPlaceOperation
        var isOwn = inPlace && SessionFile.isOwnFile(fileURL, url)
        if isOwn, saveOperation == .saveAsOperation, store.ai.fileDoubt == .sealed, let fileURL,
            !SessionFile.isSamePlace(fileURL, url), SessionFile.isGone(fileURL)
        {
            // The document's file is gone, and could be this one. If it's another, the person has said that it
            // may be replaced.
            guard !SessionFile.hasAnotherPassword(store, at: url) else {
                return completionHandler(Self.readOnlyError(DocumentStore.maybeItsOwn))
            }
            isOwn = false
        }
        // The file was given another password elsewhere: nothing goes over it until that opens it (OPN-514).
        // AppKit's own autosave stops without a word; otherwise the password is asked for, or the reason said.
        // A change that's only waiting to be taken in is saved with, a moment later: nobody is asked.
        if isOwn, lockedFiles == nil, store.saveRefusal != nil, !store.isHeld {
            return completionHandler(CocoaError(.userCancelled))
        }
        if isOwn, let why = store.saveRefusal {
            store.isFileAway = SessionFile.isGone(url)
            if autosavingIsImplicitlyCancellable || askForFilePassword() {
                return completionHandler(CocoaError(.userCancelled))
            }
            return completionHandler(Self.readOnlyError(store.saveRefusal ?? why))
        }
        // What a locked window holds is in the file, or was: there's nothing to write, and it may be older.
        // With the file gone it's nowhere else, so nobody is told that it was saved.
        if isOwn, lockedFiles != nil, held != .unsaved {
            return completionHandler(SessionFile.isGone(url) ? SessionFile.NothingSaved() : nil)
        }
        // Save As makes another document of the window (D876): an id of its own, with the chats the
        // window has, and the file left behind keeps its id and what's kept beside it. A new
        // document's first save isn't one, and a window in a live session stays the session's.
        let before = store.model.manifestExtra["documentID"]
        let isCopy =
            saveOperation == .saveAsOperation && before != nil && store.collab == nil && savesStoreModel
            && fileURL.map { CollabCenter.match($0, url) != .same || !isOwn && store.ai.fileDoubt == .sealed } == true
        let (asked, missing) = (store.passwordGone, store.missingSession)
        let lock = store.lockState
        if isCopy { CollabCenter.separate(store) }
        // A live session learns what the document's own file holds (OPN-63): only saves that
        // write it count, not a copy saved or autosaved elsewhere.
        let save = fileBase.begin(inPlace: inPlace)
        currentSave = save
        currentOperation = saveOperation
        currentIsOwn = isOwn
        let isImplicit = autosavingIsImplicitlyCancellable
        let check = isOwn ? fileURL.map { SessionFile.fileCheck(store, at: $0, sealed: lockedFiles) } : nil
        let number = check.map(saveCheck.begin)
        let ended: ((any Error)?) -> Void = { [weak self] error in
            guard let self else { return completionHandler(error) }
            if let number { self.saveCheck.ended(number) }
            if self.currentSave === save {
                self.currentSave = nil
                self.currentOperation = nil
            }
            // It wasn't written, so the window is still the file it was, and what was asked about it holds.
            if isCopy, error != nil {
                if case .string(let id)? = before {
                    self.store.newID?.id = id
                    if self.store.settledID != nil { self.store.settledID = id }
                }
                self.store.updateDocument { $0.manifestExtra["documentID"] = before }
                self.store.passwordGone = asked
                self.store.missingSession = missing
                self.store.putBack(lock)
            }
            self.fileBase.finished(save, ok: error == nil, store: self.store, url: url)
            if error == nil, inPlace { SessionFile.landed(self.store, at: url, self.saveCheck) }
            // Nothing lands for a failed one, so what the saves before it wrote is let go here.
            if error != nil { self.saveCheck.landed() }
            // Another file is the document's now.
            if error == nil, saveOperation == .saveAsOperation, !isOwn { self.store.savedInDoubt(asAnother: true) }
            if error == nil {
                self.systemRefusals = 0
            } else if isOwn, save.refusal == nil, let error, Self.isRefusedAsChanged(error) {
                self.systemRefusals += 1
                // What AppKit offers with it, Save Anyway, goes over the other's change and its AI lock. So it's
                // taken as a change that was found here. If that doesn't help, the person is told, without the offer.
                guard self.systemRefusals == 1 else {
                    return completionHandler(Self.readOnlyError(error.localizedDescription))
                }
                save.refusal = .changed
                self.store.doubtFile(.changed)
            }
            // As when it's known before the save: the password is asked for, or the reason said.
            if save.refusal == .anotherPassword, let why = self.store.saveRefusal {
                let asked = self.askForFilePassword()
                return completionHandler(asked || isImplicit ? CocoaError(.userCancelled) : Self.readOnlyError(why))
            }
            if save.refusal == .changed {
                self.store.fileIsRestless(stoppedSave: true)
                // Once AppKit is done with this save: reading the file waits for its turn.
                DispatchQueue.main.async { [weak self] in self?.takeChange() }
                // It has been so for a while: as when that's known before the save.
                if self.store.isHeld, !isImplicit, let why = self.store.saveRefusal {
                    let asked = self.askForFilePassword()
                    return completionHandler(asked ? CocoaError(.userCancelled) : Self.readOnlyError(why))
                }
                if self.lockedFiles == nil { self.store.say(DocumentStore.changedMeanwhile) }
                return completionHandler(CocoaError(.userCancelled))
            }
            completionHandler(error)
        }
        if isOwn {
            // Before AppKit compares the file's date with the one it knows, and refuses, or asks whether to save
            // anyway: a change is taken in first, and a file that's known here has a date that AppKit knows.
            do { try checkFile(fileURL, nil, save) } catch { return ended(error) }
            if let fileURL, SessionFile.isChanged(store, at: fileURL, saveCheck) != nil { noteFileDate() }
        }
        super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: ended)
    }

    /// How often in a row AppKit has refused to save over a file it takes for changed.
    private var systemRefusals = 0

    /// AppKit's refusal of a file with another date than the document's (seen on macOS 27, not documented).
    static func isRefusedAsChanged(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == 67000
    }

    /// AppKit knows the file by the date it has now. `SaveCheck` tells whether it's still the one that's known.
    private func noteFileDate() {
        guard let fileURL else { return }
        // A place of its own: a URL keeps the values that were read of it until the main thread's next turn.
        let place = URL(filePath: fileURL.path(percentEncoded: false))
        let values = try? place.resourceValues(forKeys: [.contentModificationDateKey])
        if let date = values?.contentModificationDate { fileModificationDate = date }
    }

    /// A save is about to be asked for: a change to the file that the system hasn't told of is taken in first, so
    /// that the save has both. Not during a save, whose own check finds it.
    public func takeUnreported() {
        guard let fileURL, saveCheck.isIdle, takesUnreported, store.ai.fileDoubt != .sealed else { return }
        // When it can't be told, it's read too.
        guard SessionFile.isChanged(store, at: fileURL, saveCheck) == false else { return mergeFromDisk() }
        // Its date is another only because AppKit wasn't told.
        noteFileDate()
    }
    /// Off while a document that's locking saves: what it holds is sealed by then, and a change found now is for
    /// the unlock.
    public var takesUnreported = true

    /// AppKit's timer, closing and quitting save through this one (`save(to:)` comes after it).
    open override func autosave(
        withImplicitCancellability autosavingIsImplicitlyCancellable: Bool,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        takeUnreported()
        super.autosave(
            withImplicitCancellability: autosavingIsImplicitlyCancellable, completionHandler: completionHandler)
    }

    /// File › Save: AppKit looks at the file's date here, and asks, before `save(to:)`.
    open override func save(
        withDelegate delegate: Any?, didSave didSaveSelector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        takeUnreported()
        super.save(withDelegate: delegate, didSave: didSaveSelector, contextInfo: contextInfo)
    }

    /// The change that stopped a save is taken in, and the document is to be saved again: AppKit does.
    private func takeChange() {
        mergeFromDisk()
        guard lockedFiles == nil, store.ai.fileDoubt == nil else { return }
        updateChangeCount(.changeDone)
    }

    /// The file changed, or may have: what it holds is taken. The app says what that did.
    open func mergeFromDisk() { takeFile(fileOnDisk(), focus: store.model.canvasOrder.first ?? "c1") }

    /// A read-only document (OPN-297) is never marked edited, so nothing waits to be saved and
    /// closing it asks nothing. Clearing the mark goes through (Revert To Saved, a document
    /// that became read-only while edited).
    open override func updateChangeCount(_ change: NSDocument.ChangeType) {
        guard store.readOnlyMessage == nil || change == .changeCleared else { return }
        super.updateChangeCount(change)
    }

    /// Why a save the person asked for wrote nothing: the document is read-only.
    static func readOnlyError(_ why: String) -> NSError {
        NSError(domain: "com.opennexus.document", code: 297, userInfo: [NSLocalizedDescriptionKey: why])
    }

    /// AppKit is making a document from another's contents: Duplicate, which reads them, and opens the
    /// window, before it returns.
    private static var duplicating = false

    /// The settings that say where its chats are kept.
    open var chatPrefs: Preferences { .shared }

    /// Whether closing it now, as saved, loses chats.
    open var losesChatsOnClosing: Bool { fileURL != nil && SessionFile.losesChats(store, prefs: chatPrefs) }

    /// AppKit saves it first if it's edited, and asks what it asks. Then the app does, if chats would be lost.
    open override func canClose(
        withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        let check = ClosingCheck(delegate as AnyObject, shouldCloseSelector, contextInfo)
        super.canClose(withDelegate: check, shouldClose: ClosingCheck.answered, contextInfo: nil)
    }

    /// Asks whether it closes all the same, though chats are lost.
    open func askToLoseChats(_ answer: @escaping @MainActor (Bool) -> Void) {
        let alert = LosingChats.alert(quitting: false)
        guard let window = windowForSheet else { return answer(alert.runModal() == .alertSecondButtonReturn) }
        alert.beginSheetModal(for: window) { r in
            MainActor.assumeIsolated { answer(r == .alertSecondButtonReturn) }
        }
    }

    /// File › Duplicate: a document of its own from the start (D876).
    open override func duplicate() throws -> NSDocument {
        Self.duplicating = true
        defer { Self.duplicating = false }
        return try super.duplicate()
    }

    nonisolated open override func read(from url: URL, ofType typeName: String) throws {
        try MainActor.assumeIsolated {
            if Self.duplicating { store.isNewCopy = true }
            store.readingFrom = Self.duplicating ? nil : url
            defer { store.readingFrom = nil }
            // What a locked window held isn't the document any more, unless what's read is locked too,
            // which says so itself. Kept, every save would write it over what's edited next (D880).
            let locked = lockedFiles
            lockedFiles = nil
            // An older version, which lies elsewhere, says nothing of the file.
            let isFile = !Self.duplicating && (fileURL.map { SessionFile.isSamePlace($0, url) } ?? true)
            let look = SessionFile.KnownFile(at: url)
            do {
                try super.read(from: url, ofType: typeName)
            } catch {
                lockedFiles = locked
                throw error
            }
            if isFile { SessionFile.knows(store, look) }
            // AppKit has said where it lies by now, unless it's just opening.
            if lockedFiles == nil { SessionFile.settleFileDoubt(store, at: fileURL) }
        }
    }

    // MARK: Changes made elsewhere (OPN-514)
    // Nothing here waits on the main thread for the file: not for AppKit's own save, which goes on there.

    /// Asks for the password that the file was given elsewhere, or says that the file can't be downloaded, with what
    /// can be done about either; and says whether it could. The app does.
    open func askForFilePassword() -> Bool { false }
    /// The hint of that password, as the file was found.
    public private(set) var filePasswordHint: String?
    /// The file as it was just before it was last looked into.
    private var look: SessionFile.KnownFile?

    /// What the document's own file holds now. Never waits for a save (`SessionFile.look`).
    public func fileOnDisk() -> SessionFile.OnDisk {
        look = nil
        guard let url = fileURL else { return .missing }
        let found = SessionFile.look(store, at: url) { [weak self] in self?.mergeFromDisk() }
        look = found.look
        return found.file
    }

    /// The file changed, or may have: what it holds is merged with the window's edits, and its AI lock taken.
    /// Nil when nothing came of it: the document is locked, or the file can't be opened (`saveRefusal`).
    @discardableResult
    public func takeFile(_ file: SessionFile.OnDisk, focus: CanvasID) -> SessionFile.DiskChange? {
        if let sealed = lockedFiles {
            if let files = SessionFile.changedWhileLocked(store, file, held: held, sealed: sealed) {
                lockedFiles = files
                SessionFile.knows(store, look)
            }
            noteFileDate()
            return nil
        }
        guard let base = fileBase.model, let disk = SessionFile.changed(store, file) else {
            filePasswordHint = SessionFile.passwordHint(file)
            // As it is, it can't be read: that's all there is to know of it.
            if case .unread? = store.ai.fileDoubt { SessionFile.knows(store, look) }
            // What may be saved over it is said here, by the doubt: AppKit isn't to ask besides.
            noteFileDate()
            return nil
        }
        SessionFile.knows(store, look)
        let wasClean = !isDocumentEdited
        let change = SessionFile.diskChanged(store, disk, base: base, focus: focus)
        if change != .nothing { fileBase.read(disk) }
        noteFileDate()
        if case .merged(let conflicts) = change, wasClean, conflicts.isEmpty { updateChangeCount(.changeCleared) }
        return change
    }

    /// Opens a locked document with its password. The window then holds what the file holds now, with what
    /// was edited here and not saved, before any request can be sent or any save written. Returns the
    /// encryption that the password opened, and what the file changed in the window.
    /// `rejoin`: as for `SessionFile.unlocked`.
    public func openLocked(password: String, rejoin controller: CanvasController? = nil, focus: CanvasID) throws
        -> (PackageCrypto.Info, SessionFile.DiskChange?)?
    {
        guard let sealed = lockedFiles else { return nil }
        let (file, held) = (fileOnDisk(), self.held)
        let opened = try SessionFile.unseal(
            sealed, held, file, password: password, before: store.sealedBefore?.info)
        lockedFiles = nil
        let unchanged = held == .unsaved ? nil : SessionFile.unchangedBase(store, file, look, opened: opened)
        fileBase.open(with: opened.key)
        store.lockWasTurnedOff =
            held == .unsaved && fileBase.model?.aiLocalOnly == true && !opened.doc.aiLocalOnly
        if held != .unsaved || fileBase.model == nil {
            // It was all in the file, or read in place of what that holds.
            fileBase.read(unchanged ?? opened.doc)
        } else if case .document(let disk) = SessionFile.opened(file, with: opened.key),
            SessionFile.isSameMap(disk, opened.doc)
        {
            // The save it was locked with is in the file, though no word of it came. Or there was nothing to save.
            fileBase.read(disk)
        }
        // Whether the file's lock was turned on since can't be told from what was known of it: the save may have
        // been in between. So one that's there now counts, also if it was turned off here and that wasn't saved.
        if held == .unsaved { fileBase.forgetLock() }
        SessionFile.willUnlock(store)
        // A document opened locked joins its live session now, as on opening (OPN-347).
        SessionFile.unlocked(store, opened.doc, key: opened.key, rejoin: controller, fileURL: fileURL)
        if let unchanged {
            if SessionFile.unlockedUnchanged(store, unchanged) { updateChangeCount(.changeDone) }
            noteFileDate()
            return (opened.key.info, nil)
        }
        let before = store.revision
        let change = takeFile(file, focus: focus)
        return (opened.key.info, store.revision == before ? nil : change)
    }

    /// Opens the file, which was given another password while the document was open, with that password: it's
    /// the document's from here on, and the file's content is merged with the window's. Nil when the file
    /// had no other password after all.
    public func openFile(password: String, focus: CanvasID) throws -> (PackageCrypto.Info?, SessionFile.DiskChange?) {
        let file = fileOnDisk()
        guard let opened = try SessionFile.takePassword(store, password, of: file, fileURL: fileURL) else {
            return (nil, takeFile(file, focus: focus))
        }
        return (opened.key.info, takeFile(.document(opened.doc), focus: focus))
    }

    /// Never written off the main thread: the base's bookkeeping in `write` needs the main actor.
    nonisolated open override func canAsynchronouslyWrite(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType
    ) -> Bool { false }

    /// What this save writes, taken as its contents are made; the base moves to it once it's
    /// done, and only if it writes the document's own file (`save(to:)`). Only the save's own
    /// write counts: the first of its operation. Another write landing before its completion
    /// (Duplicate's, a Save To) can't put a later model on it (review of #27, OPN-300).
    nonisolated open override func write(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        originalContentsURL absoluteOriginalContentsURL: URL?
    ) throws {
        try MainActor.assumeIsolated {
            if typeName == Self.singleFileType { try SessionFile.checkSingleFile(store) }
            let save = saveOperation == currentOperation ? currentSave : nil
            if savesStoreModel, let save, !save.isMade { fileBase.writing(save, store: store) }
            // Also when another save has started since: these go nowhere else.
            let isOwn = saveOperation == .saveOperation || saveOperation == .autosaveInPlaceOperation
            let own = isOwn || saveOperation == currentOperation && currentIsOwn ? fileURL : nil
            try checkFile(own, absoluteOriginalContentsURL, save)
            try super.write(
                to: url, ofType: typeName, for: saveOperation, originalContentsURL: absoluteOriginalContentsURL)
            // AppKit has it written beside the file, and puts it in the file's place next (OPN-527).
            if own != nil || saveOperation == .saveAsOperation { saveCheck.wrote(at: url) }
            try checkFile(own, absoluteOriginalContentsURL, save)
        }
    }

    /// Stops a save of the document's own file when that was changed meanwhile.
    private func checkFile(_ url: URL?, _ original: URL?, _ save: FileBase.Save?) throws {
        guard let url else { return }
        do {
            try saveCheck.run(original: original)
        } catch {
            let refusal = saveCheck.takeRefusal()
            save?.refusal = refusal
            if refusal == .anotherPassword {
                store.doubtFile(.sealed)
                filePasswordHint = SessionFile.passwordHint(SessionFile.onDisk(at: url))
            } else {
                store.doubtFile(.changed)
            }
            throw error
        }
    }
}
#endif
