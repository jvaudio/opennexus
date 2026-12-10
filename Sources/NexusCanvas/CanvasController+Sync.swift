import Foundation
import NexusCore
import NexusFormat
import NexusScene
import NexusSync

/// Resolve Conflicts, Sync History… and Merge Conflicting Copies… (M45).

/// A merge whose clashes kept this document's side, offered one clash at a time: Mine,
/// Theirs or Keep Both. Applying the choices is one undo step.
public struct ResolveState: Identifiable {
    public enum Origin: Equatable {
        /// A sync merge of the document at this path.
        case sync(URL)
        /// Conflict copies, done once every queued merge is resolved.
        case copies([ConflictCopy])
    }

    public let id = UUID()
    /// "Changes from MacBook Air", "Dropbox copy from Jerry".
    public var title: String
    public var base: DocumentModel?
    public var mine: DocumentModel
    public var theirs: DocumentModel
    /// The document as the merge left it: what a choice is applied against.
    public var merged: DocumentModel
    public var clashes: [MergeClash]
    public var choices: [String: MergeClash.Choice] = [:]
    /// Keep Both's canvas title suffix ("from MacBook Air").
    public var copySuffix: String
    public var origin: Origin

    public func choice(_ c: MergeClash) -> MergeClash.Choice { choices[c.id] ?? .mine }
}

/// File › Sync History…: the document's revisions in its library.
public struct SyncHistoryState {
    public var items: [HeadRecord] = []
    public var loading = true
    public var error: String?
    public var restoring: String?
}

extension CanvasController {
    var documentURL: URL? { documentPath.map { URL(fileURLWithPath: $0) } }

    // MARK: Resolve Conflicts

    /// File › Resolve Conflicts…: this document's clashes from sync, or its conflict copies.
    public func openResolveConflicts() {
        if !conflictCopies.isEmpty {
            mergeConflictCopies()
            return
        }
        guard let url = documentURL else { return showToast(Loc.t("No conflicts to resolve")) }
        Task {
            guard let p = await syncCenter.pendingConflict(for: url) else {
                showToast(Loc.t("No conflicts to resolve"))
                return
            }
            showResolve(for: p, url: url)
        }
    }

    public func showResolve(for p: PendingConflict, url: URL) {
        let clashes = p.clashes
        guard !clashes.isEmpty else { return }
        resolveState = ResolveState(
            title: Loc.f("Changes from %@", p.theirsDevice), base: p.base, mine: p.mine, theirs: p.theirs,
            merged: p.merged, clashes: clashes, copySuffix: Loc.f("from %@", p.theirsDevice), origin: .sync(url))
    }

    public func choose(_ choice: MergeClash.Choice, for clash: MergeClash) {
        resolveState?.choices[clash.id] = choice
    }

    /// Every clash to one side (the sheet's "All Mine" / "All Theirs").
    public func chooseAll(_ choice: MergeClash.Choice) {
        guard let s = resolveState else { return }
        for c in s.clashes { resolveState?.choices[c.id] = choice }
    }

    /// Applies the choices as one undo step: what the document has now keeps edits made
    /// since the merge.
    public func applyResolution() {
        guard let s = resolveState else { return }
        if let session = collabSession, !session.canEdit {
            // Nothing can be merged here, so nothing is resolved away either (OPN-63).
            return showToast(Loc.t("This session is view only: the conflicting copies stay as they are"))
        }
        // Nor in a read-only document (OPN-297): nothing would be saved.
        if store.readOnlyMessage != nil { return showToast(Self.readOnlyCopies) }
        let resolved = DocumentMerge(
            base: s.base, current: s.mine, disk: s.theirs, choices: s.choices, copySuffix: s.copySuffix
        ).model
        // Choices that bring a canvas whose type didn't load would make the document
        // read-only, never to be saved: nothing is resolved, and the sheet stays for others.
        if !DiagramKit.unloadedTypes(in: resolved).isEmpty {
            return showToast(Loc.t("These choices bring a diagram type that didn’t load · nothing is resolved"))
        }
        if s.choices.values.contains(where: { $0 != .mine }) {
            _ = store.acting(as: self) {
                store.mergeExternal(resolved, base: s.merged, focus: canvasID, actionName: Loc.t("Resolve Conflicts"))
            }
            // A merge that left the document read-only can't be saved: nothing is resolved.
            if store.readOnlyMessage != nil {
                return showToast(Loc.t("These choices bring a diagram type that didn’t load · nothing is resolved"))
            }
            showToast(Loc.t("Resolved · ⌘Z undoes"))
        }
        finishResolve(s)
    }

    /// Closes the sheet; the clashes keep this document's side and stay listed.
    public func closeResolve() {
        resolveState = nil
        resolveQueue = []
    }

    func finishResolve(_ s: ResolveState) {
        resolveState = nil
        switch s.origin {
        case .sync(let url):
            Task { await syncCenter.clearConflict(for: url) }
        case .copies(let copies):
            if resolveQueue.isEmpty { copiesDone(copies) }
        }
        if !resolveQueue.isEmpty { resolveState = resolveQueue.removeFirst() }
    }

    // MARK: Conflict copies

    /// Copies other apps' sync left (the app looks when the document opens).
    /// A copy merged before that couldn't be moved to the Trash isn't offered again until its
    /// file changes (OPN-301, OPN-325). It's remembered only once a save holds its merge
    /// (`MergedCopyBook`), so an undone, unsaved or unwritten merge leaves it offered.
    /// The copies remembered as merged are read and hashed off the main actor (a copy may be
    /// large, or only in the cloud, and reading it downloads it), and the list is set once
    /// that's done: a copy is hidden only when its digest matches, never on a guess (OPN-338).
    /// `digest`: how a copy's bytes are read and hashed (`ConflictCopies.digest`).
    public func offerConflictCopies(
        _ copies: [ConflictCopy], digest: @escaping @Sendable (URL) -> String? = ConflictCopies.digest
    ) async {
        let merged = ConflictCopies.merged(prefs)
        let hidden = await Task.detached(priority: .userInitiated) {
            Set(copies.filter { ConflictCopies.wasMerged($0, in: merged, digest: digest) }.map(\.url))
        }.value
        conflictCopies = copies.filter { !hidden.contains($0.url) }
    }

    public func dismissConflictCopies() { conflictCopies = [] }

    /// Merges each copy into the document two ways (nothing is deleted; what differs is a
    /// clash), one undo step per copy; clashes go to Resolve Conflicts one copy at a time.
    public func mergeConflictCopies() {
        let copies = conflictCopies
        guard !copies.isEmpty else { return }
        // A view-only session copy can't take them (D377): nothing is merged, so nothing may
        // be resolved or moved to the Trash either (OPN-63).
        if let s = collabSession, !s.canEdit {
            return showToast(Loc.t("This session is view only: the conflicting copies stay as they are"))
        }
        // Nor can a read-only document (OPN-297): its edits are turned away and it's never saved.
        if store.readOnlyMessage != nil { return showToast(Self.readOnlyCopies) }
        conflictCopies = []
        let book = store.mergedCopyBook ?? MergedCopyBook(store: store, prefs: prefs)
        store.mergedCopyBook = book
        var queue: [ResolveState] = []
        var merged: [ConflictCopy] = []
        var unread: [ConflictCopy] = []
        var unloaded: [ConflictCopy] = []
        for copy in copies {
            guard let theirs = try? readCopy(copy) else {
                // Encrypted, still downloading, damaged: left where it is, still offered.
                unread.append(copy)
                continue
            }
            var copy = copy
            copy.digest = copy.isVersion ? nil : ConflictCopies.digest(copy.url)
            let mine = store.model
            let m = DocumentMerge(base: nil, current: mine, disk: theirs, copySuffix: copy.label)
            // A copy that brings a canvas whose type didn't load would make the document
            // read-only, never to be saved (OPN-297): not merged, it stays where it is.
            guard DiagramKit.unloadedTypes(in: m.model).isEmpty else {
                unloaded.append(copy)
                continue
            }
            let committed = commitDocument(Loc.t("Merge Conflicting Copy"), focus: canvasID) { d in
                d.canvases = m.model.canvases
                d.canvasOrder = m.model.canvasOrder
                d.theme = m.model.theme
                for (k, v) in m.model.assets where d.assets[k] == nil { d.assets[k] = v }
            }
            // Turned away (the refusal is said): not merged, it stays where it is.
            guard let patch = committed else {
                unloaded.append(copy)
                continue
            }
            // From here on, whether this merge is still applied (undone, redone, or read over).
            book.steps[copy.url] = MergeStep(noStep: patch.isEmpty)
            merged.append(copy)
            if !m.clashes.isEmpty {
                queue.append(
                    ResolveState(
                        title: copy.label, base: nil, mine: mine, theirs: theirs, merged: store.model,
                        clashes: m.clashes, copySuffix: copy.label, origin: .copies([])))
            }
        }
        // Finishing resolves or trashes only the copies read and merged (OPN-63).
        for i in queue.indices { queue[i].origin = .copies(merged) }
        conflictCopies = unread + unloaded
        if !unread.isEmpty {
            let names = unread.map(\.label).joined(separator: ", ")
            showToast(Loc.f("Couldn’t read the %@ · it stays as it is", names))
        }
        if !unloaded.isEmpty {
            let names = unloaded.map(\.label).joined(separator: ", ")
            showToast(Loc.f("The %@ has a diagram type that didn’t load · it stays as it is", names))
        }
        if queue.isEmpty {
            if unread.isEmpty && unloaded.isEmpty {
                showToast(Loc.n("Merged %lld copy · ⌘Z undoes", "Merged %lld copies · ⌘Z undoes", merged.count))
            }
            // After the toast: finishing says so if a copy couldn't be moved to the Trash.
            copiesDone(merged)
        } else {
            resolveState = queue.removeFirst()
            resolveQueue = queue
        }
    }

    static var readOnlyCopies: String {
        Loc.t("This document is read only: the conflicting copies stay as they are")
    }

    func copiesDone(_ copies: [ConflictCopy]) {
        onConflictCopiesMerged?(copies)
    }

    /// After merging, as the apps finish (`onConflictCopiesMerged`): the iCloud versions
    /// merged are resolved and the copies merged go to the Trash. One that can't be moved
    /// there is remembered as merged, so it isn't merged a second time, and it's said
    /// (OPN-301).
    public func finishConflictCopies(
        _ copies: [ConflictCopy], of url: URL, versions: any ConflictVersions = ICloudVersions(),
        trash: (URL) throws -> Void = ConflictCopies.moveToTrash
    ) {
        let stayed = ConflictCopies.finish(copies, of: url, versions: versions, trash: trash)
        store.mergedCopyBook?.finished(copies, stayed: stayed)
        guard !stayed.isEmpty else { return }
        let names = stayed.map(\.label).joined(separator: ", ")
        showToast(Loc.f("Couldn’t move the %@ to the Trash · it won’t be merged again", names))
    }

    // MARK: Sync History

    public func openSyncHistory() {
        guard let url = documentURL, syncCenter.isSynced(url) else {
            return showToast(Loc.t("This document isn’t in a sync library"))
        }
        syncHistory = SyncHistoryState()
        Task {
            do {
                let items = try await syncCenter.history(for: url)
                syncHistory?.items = items
            } catch {
                syncHistory?.error = String(describing: error)
            }
            syncHistory?.loading = false
        }
    }

    public func closeSyncHistory() { syncHistory = nil }

    /// Puts a revision's content in the document as one undo step.
    public func restoreRevision(_ head: HeadRecord) {
        guard let url = documentURL else { return }
        syncHistory?.restoring = head.revision
        Task {
            do {
                let m = try await syncCenter.model(for: url, revision: head)
                applyRevision(m, from: head)
                syncHistory = nil
            } catch {
                syncHistory?.restoring = nil
                syncHistory?.error = String(describing: error)
            }
        }
    }

    /// A revision with a canvas whose type didn't load isn't restored (OPN-297): the document
    /// would be read-only, never saved, and with no step to undo.
    public func applyRevision(_ m: DocumentModel, from head: HeadRecord) {
        guard DiagramKit.unloadedTypes(in: m).isEmpty || store.readOnlyMessage != nil else {
            showToast(Loc.t("This version has a diagram type that didn’t load · nothing is restored"))
            return
        }
        let restored = commitDocument(Loc.t("Restore Revision"), focus: m.canvasOrder.first ?? canvasID) { d in
            d.canvases = m.canvases
            d.canvasOrder = m.canvasOrder
            d.theme = m.theme
            for (k, v) in m.assets where d.assets[k] == nil { d.assets[k] = v }
        }
        guard restored != nil else { return }
        showToast(
            Loc.f(
                "Restored the version from %@ · ⌘Z undoes", head.date.formatted(date: .abbreviated, time: .shortened)))
    }
}
