import Foundation
import NexusCore
import NexusScene
import Observation

/// Records patches for undo. The app registers them with `NSUndoManager`; tests and
/// headless tools use `StackUndoRegistrar`.
@MainActor
public protocol UndoRegistrar: AnyObject {
    func register(_ patch: Patch, store: DocumentStore)
}

/// A live session bound to a document (M46): every local commit goes to it, so it can send
/// the edit's ops.
@MainActor
public protocol CollabBinding: AnyObject {
    /// False for a view-only participant: edits are turned away before they're applied.
    var allowsEdits: Bool { get }
    func committed(_ patch: Patch, store: DocumentStore)
    /// An edit was turned away (view only).
    func refused(_ patch: Patch)
}

/// A window that shows the document's chats: which it's in the middle of, and that it stays in them when
/// the file changes underneath (OPN-410).
@MainActor
protocol ChatFollower: AnyObject {
    /// An answer is still arriving in these.
    var chatsAnswering: Set<String> { get }
    /// The one the open panel shows.
    var chatInView: String? { get }
    /// The chats changed ids, old to new. `inView`: what `chatInView` was before that.
    func chatsRenamed(_ ids: [String: String], inView: String?)
}

/// The chats that a document's windows are in the middle of, as they were at one moment.
@MainActor
struct ChatsInUse {
    var windows: [(window: any ChatFollower, inView: String?)]
    var answering: Set<String>
    var inView: Set<String> { Set(windows.compactMap { $0.inView }) }
}

/// Owns the document model. Every change, including undo and redo, arrives as a
/// `Patch`, and observers (canvas controllers, outline views) are told about each one.
@MainActor
@Observable
public final class DocumentStore {
    public private(set) var model: DocumentModel
    /// Increments on every applied patch; views observe it to refresh.
    public private(set) var revision = 0
    /// Tells this open document apart on the pasteboard (zone paste, D196).
    @ObservationIgnored public let sessionID = UUID().uuidString
    @ObservationIgnored public weak var undoRegistrar: (any UndoRegistrar)?
    @ObservationIgnored private var observers: [ObjectIdentifier: (Patch) -> Void] = [:]
    @ObservationIgnored private var stepObservers: [ObjectIdentifier: (ChangeKind?) -> Void] = [:]
    /// Called after every change so the document can update its change count.
    @ObservationIgnored public var onChange: ((Patch, ChangeKind) -> Void)?
    /// The live session this document is in, if any (M46).
    @ObservationIgnored public weak var collab: (any CollabBinding)?
    /// How what's kept on disk about this document outside its own file is written, with the
    /// document's key while it has a password (D730). `SessionFile` sets it; the live session
    /// follows it.
    @ObservationIgnored public internal(set) var fileSeal: FileSeal = .plain {
        didSet { (collab as? CollabSession)?.seal = fileSeal }
    }
    /// Its password was set, changed or removed, a save has written its file so, or it was read or unlocked
    /// with one: what's kept outside the document for others to read follows (Spotlight, the widgets).
    @ObservationIgnored public var onSealChange: (() -> Void)?
    /// Something to tell the person about this document, in its window (a toast). What was said
    /// before there was a window waits for it.
    @ObservationIgnored public var onNotice: ((String) -> Void)? {
        didSet {
            guard let onNotice, !notices.isEmpty else { return }
            onNotice(notices.joined(separator: " · "))
            notices = []
        }
    }
    @ObservationIgnored private(set) var notices: [String] = []
    public func say(_ text: String) {
        if let onNotice { onNotice(text) } else if !notices.contains(text) { notices.append(text) }
    }
    /// The document's contents are being made for its own file (`SessionFile.willSave`), for
    /// the save with that ticket.
    @ObservationIgnored public var onWillSaveFile: ((SaveTicket) -> Void)?
    /// The save with that ticket went through (true) or failed (`SessionFile.wrote`).
    @ObservationIgnored public var onWroteFile: ((SaveTicket, Bool) -> Void)?
    @ObservationIgnored var savesStarted = 0
    /// The id this document had until its password changed: a copy's, shared with the original
    /// (D788). What was kept under it is copied once the file is saved.
    @ObservationIgnored var idBeforePassword: String?
    /// The window's chats are to be kept on this device in the clear, once a removed password's save
    /// has landed (`SessionFile.wrote`).
    @ObservationIgnored var chatsWait = false
    /// The document is in a live session and has lost its password, and the person hasn't said how
    /// (D877). It isn't in the session meanwhile.
    public internal(set) var passwordGone: PasswordGone?
    /// Where the document's file was when it was last opened or saved: an answer to `passwordGone` is
    /// about that file only (D880).
    @ObservationIgnored var savedAt: URL?
    /// Its id is settled in memory, and not in its file yet (D876).
    @ObservationIgnored var newID: NewID?
    /// The id it was found to have when it opened (`SessionFile.identify`), or was given since.
    @ObservationIgnored var settledID: String?
    /// The chats its file held when it was read, and those the window showed with the ones kept on this
    /// device (OPN-407).
    @ObservationIgnored var shownChats: ShownChats?
    /// The chats its file holds as far as the window knows: when it was last read, or written (OPN-410).
    @ObservationIgnored var chatsOnDisk: [AIChat]?
    /// The chats made or gone on with in this window while chats were to stay on this device (OPN-432).
    @ObservationIgnored var chatsMadeHere: Set<String> = []
    /// How many saves had been started when each of those last went on: a save that's under way hasn't got it.
    @ObservationIgnored var chatsMadeAfter: [String: Int] = [:]
    /// The id that its file has, once there is one: what's kept under it is found again.
    @ObservationIgnored var idOnDisk: String?
    /// The save whose contents are being made, and the chats that each one on its way puts into the file: the
    /// iPad may start one before the last has ended. `tookOut`: it was made after the person cleared the chats,
    /// so the file no longer has those once it's written.
    @ObservationIgnored var savingChats: SaveTicket?
    @ObservationIgnored var savedChats: [SaveTicket: (chats: [AIChat], tookOut: Bool)] = [:]
    /// The save, by its number, in which the chats couldn't be kept on this device; nil once they are (OPN-427).
    @ObservationIgnored var chatsNotKept: Int?
    /// Chats are kept for it that couldn't be read when the window asked for them, so it doesn't show them.
    @ObservationIgnored var keptChatsUnread = false
    /// The person cleared the chats, and no save has taken them out of the file yet.
    @ObservationIgnored var chatsCleared = false
    /// The chats the window shows that stay on this device, by id (D896).
    public internal(set) var heldChats: [String: HeldChat] = [:]
    /// The window's chats as they go into a file, or anywhere else but this device.
    var chatsForFile: [AIChat] {
        model.chats.compactMap { chat -> AIChat? in
            guard let held = heldChats[chat.id] else { return chat }
            return held.inFile
        }
    }
    /// Those are to be kept in the clear once a removed password's save has landed, as with `chatsWait`.
    @ObservationIgnored var heldChatsWait = false
    /// Its live session has recorded another file, which isn't found, and nothing says this is that one
    /// (D876): the person says whether it goes on in the session.
    @ObservationIgnored var missingSession: Places.Missing?
    /// Its file is the one noted for its id, told by its number on its volume (`Places`).
    @ObservationIgnored var isNotedFile = false
    /// The person said that it doesn't go back into the session its file was in (`PasswordGone.otherID`).
    @ObservationIgnored var staysSeparate = false
    /// The center it was opened with, for what's kept about it when no other is named.
    @ObservationIgnored weak var center: CollabCenter?
    /// It was just made as a copy of another document (Duplicate): it takes an id of its own once its
    /// content is read, and unlocked (D876).
    @ObservationIgnored var isNewCopy = false
    /// Something changed that isn't an undoable edit, and the person asked for it: the document is
    /// to be saved.
    @ObservationIgnored public var onNeedsSave: (() -> Void)?
    /// Conflict copies merged into this document, until a save has written their merge
    /// (OPN-325). One per document, whichever window merges (OPN-338), and it lives as long as
    /// the store, so a save that ends after the window went away still counts (round 3, i2).
    @ObservationIgnored var mergedCopyBook: MergedCopyBook?
    /// True while observers hear about someone else's edit: views follow it without
    /// moving this person's canvas, selection or camera.
    @ObservationIgnored public private(set) var applyingRemote = false

    /// Changes under way, one inside another, and what waits for them to be whole.
    @ObservationIgnored private var changing = 0
    @ObservationIgnored private var afterwards: [() -> Void] = []

    /// Runs `body`, a change of one patch or several, then what its observers left for when it's
    /// whole (`afterChange`).
    func change(_ body: () -> Void) {
        changing += 1
        body()
        changing -= 1
        guard changing == 0 else { return }
        while !afterwards.isEmpty { afterwards.removeFirst()() }
    }

    /// For an observer that answers a change with one of its own: `body` runs once every patch of
    /// this change is in and everyone has heard of it.
    func afterChange(_ body: @escaping () -> Void) {
        if changing == 0 { body() } else { afterwards.append(body) }
    }

    /// `remote`: someone else's edit in a live session, applied outside undo.
    public enum ChangeKind: Sendable { case done, undone, redone, remote }

    public init(model: DocumentModel) {
        self.model = model
    }

    public func canvas(_ id: CanvasID) -> Canvas? { model.canvases[id] }

    /// Applies a new edit and registers it for undo.
    public func commit(_ patch: Patch) {
        guard !patch.isEmpty else { return }
        if let c = collab, !c.allowsEdits { return c.refused(patch) }
        change {
            model.apply(patch)
            revision += 1
            collab?.committed(patch, store: self)
            undoRegistrar?.register(patch, store: self)
            notify(patch, .done)
            step(.done)
        }
    }

    /// Someone else's edit in a live session (M46): applied and drawn, never undone here.
    public func applyRemote(_ patch: Patch) {
        guard !patch.isEmpty else { return }
        change {
            model.apply(patch)
            revision += 1
            applyingRemote = true
            notify(patch, .remote)
            applyingRemote = false
        }
    }

    /// Applies a patch coming from the undo machinery (already inverted for undo).
    /// `endsStep`: false while more patches of the same undo step follow (a live session's
    /// step can be several); the caller then ends it with `undoStepDone`.
    public func applyFromUndo(_ patch: Patch, kind: ChangeKind, endsStep: Bool = true) {
        change {
            model.apply(patch)
            revision += 1
            notify(patch, kind)
            if endsStep { step(kind) }
        }
    }

    /// An undo step applied as several patches is done.
    public func undoStepDone(_ kind: ChangeKind) { step(kind) }

    /// Replaces the whole model (revert, reload from disk).
    public func replace(with model: DocumentModel) {
        self.model = model
        revision += 1
        for o in observers.values { o(Patch(canvasID: model.canvasOrder.first ?? "c1")) }
        step(nil)
    }

    /// The document read its file in place of what it had (Revert To Saved, a version
    /// restored), also when a live session takes that as an edit.
    public func didRead() { step(nil) }

    /// Hears each of this person's undoable steps once (done, undone, redone, however many
    /// patches it takes), and nil when the document is read or replaced whole. Someone else's
    /// edits in a live session aren't heard.
    public func observeSteps(_ owner: AnyObject, _ handler: @escaping (ChangeKind?) -> Void) {
        stepObservers[ObjectIdentifier(owner)] = handler
    }

    private func step(_ kind: ChangeKind?) {
        for o in stepObservers.values { o(kind) }
    }

    /// Reads `model` in place of this one: opening, Revert To Saved, a version restored. In
    /// a live session the shared part (canvases, tab order, theme) changes as one edit, so
    /// it goes to the others and new ids keep the session's suffix (OPN-63); a view-only
    /// participant's is turned away whole, as every edit of theirs is: the window keeps its
    /// chats and assets too, and the person is told once (OPN-309). Outside a session it's
    /// `replace(with:)`.
    public func revert(to model: DocumentModel) {
        guard let c = collab else { return replace(with: model) }
        let focus = model.canvasOrder.first ?? self.model.canvasOrder.first ?? "c1"
        guard c.allowsEdits else {
            var after = self.model
            after.canvases = model.canvases
            after.canvasOrder = model.canvasOrder
            after.theme = model.theme
            let patch = self.model.canvasSetPatch(to: after, focus: focus, actionName: Loc.t("Revert"))
            if !patch.isEmpty || self.model.chats != model.chats { c.refused(patch) }
            return
        }
        commitDocument(Loc.t("Revert"), focus: focus) { d in
            d.canvases = model.canvases
            d.canvasOrder = model.canvasOrder
            d.theme = model.theme
            for (k, v) in model.assets where d.assets[k] == nil { d.assets[k] = v }
        }
        updateDocument { $0.chats = model.chats }
    }

    /// A document-level edit (canvases added, removed or replaced, tab order) as one undo
    /// step. `focus` is the canvas to show afterwards. Assets the edit adds are kept even if
    /// it's undone (they're content-addressed and harmless).
    @discardableResult
    public func commitDocument(_ actionName: String, focus: CanvasID, _ body: (inout DocumentModel) -> Void) -> Patch {
        var after = model
        body(&after)
        let patch = model.canvasSetPatch(to: after, focus: focus, actionName: actionName)
        for (k, v) in after.assets where model.assets[k] == nil { model.assets[k] = v }
        commit(patch)
        return patch
    }

    /// The file changed on disk (an agent, the CLI, Git): merges it with this copy as one
    /// undo step. `base` is what was last read or saved. Returns what kept this copy's
    /// version because both sides changed it.
    @discardableResult
    /// `keepBoth`: where both changed the same thing, the other side is kept too, as a copy
    /// canvas titled with this suffix (otherwise this copy's side wins and is reported).
    public func mergeExternal(
        _ disk: DocumentModel, base: DocumentModel, focus: CanvasID, actionName: String = Loc.t("Change on Disk"),
        keepBoth: String? = nil
    ) -> [String] {
        var merge = DocumentMerge(base: base, current: model, disk: disk)
        if let keepBoth, !merge.clashes.isEmpty {
            let choices = Dictionary(merge.clashes.map { ($0.id, MergeClash.Choice.both) }) { a, _ in a }
            merge = DocumentMerge(base: base, current: model, disk: disk, choices: choices, copySuffix: keepBoth)
        }
        let target = merge.model.canvases[focus] != nil ? focus : (merge.model.canvasOrder.first ?? focus)
        commitDocument(actionName, focus: target) { m in
            m.canvases = merge.model.canvases
            m.canvasOrder = merge.model.canvasOrder
            m.theme = merge.model.theme
            m.assets = merge.model.assets
        }
        return merge.conflicts
    }

    /// Document-level changes outside undo (chats, assets).
    public func updateDocument(_ body: (inout DocumentModel) -> Void) {
        body(&model)
        revision += 1
    }

    private struct Following { weak var window: (any ChatFollower)? }
    @ObservationIgnored private var following: [Following] = []

    func follow(_ window: any ChatFollower) {
        following = following.filter { $0.window != nil } + [Following(window: window)]
    }

    var chatsInUse: ChatsInUse {
        let windows = following.compactMap { $0.window }
        return ChatsInUse(
            windows: windows.map { (window: $0, inView: $0.chatInView) },
            answering: Set(windows.flatMap { $0.chatsAnswering }))
    }

    /// The document's chats in place of the ones it had, some under other ids (`ids`, old to new): each
    /// window stays in the chat it was in (`inUse`, from before the change).
    func setChats(_ chats: [AIChat], ids: [String: String], inUse: ChatsInUse) {
        if chats != model.chats { updateDocument { $0.chats = chats } }
        chatsSetApart = Set(chatsSetApart.map { ids[$0] ?? $0 })
        for (window, inView) in inUse.windows { window.chatsRenamed(ids, inView: inView) }
    }

    /// Chats set apart from the file's while an answer arrived in them, until the last answer there has.
    @ObservationIgnored private var chatsSetApart: Set<String> = []

    /// An answer has arrived in a chat. If the chat was set apart from the file's, while this one arrived
    /// (`setApart`) or an earlier one, and the file's says all of it, there's one (D891), unless another answer is
    /// still arriving in it: then the last to arrive does this.
    func answered(_ id: String, setApart: Bool = true) {
        if setApart { chatsSetApart.insert(id) }
        let inUse = chatsInUse
        guard !inUse.answering.contains(id), chatsSetApart.remove(id) != nil,
            let mine = model.chats.first(where: { $0.id == id }), !mine.messages.isEmpty,
            let at = model.chats.firstIndex(where: { $0.id != id && heldChats[$0.id] == nil && $0.continues(mine) }),
            let one = model.chats[at].taking(mine)
        else { return }
        heldChats[id] = nil
        chatsMadeHere.remove(id)
        var chats = model.chats
        chats[at] = one
        setChats(chats.filter { $0.id != id }, ids: [id: one.id], inUse: inUse)
    }

    public func addObserver(_ owner: AnyObject, _ handler: @escaping (Patch) -> Void) {
        observers[ObjectIdentifier(owner)] = handler
    }

    public func removeObserver(_ owner: AnyObject) {
        observers[ObjectIdentifier(owner)] = nil
    }

    private func notify(_ patch: Patch, _ kind: ChangeKind) {
        onChange?(patch, kind)
        for o in observers.values { o(patch) }
    }
}

/// A headless undo registrar backed by `UndoStack`.
@MainActor
public final class StackUndoRegistrar: UndoRegistrar {
    public private(set) var stack = UndoStack()

    public init() {}

    public func register(_ patch: Patch, store: DocumentStore) {
        stack.record(patch)
    }

    @discardableResult
    public func undo(_ store: DocumentStore) -> Bool {
        guard let p = stack.undo() else { return false }
        store.applyFromUndo(p, kind: .undone)
        return true
    }

    @discardableResult
    public func redo(_ store: DocumentStore) -> Bool {
        guard let p = stack.redo() else { return false }
        store.applyFromUndo(p, kind: .redone)
        return true
    }
}
