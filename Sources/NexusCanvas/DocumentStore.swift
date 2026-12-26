import Foundation
import NexusAI
import NexusCore
import NexusFormat
import NexusScene
import Observation

/// Records patches for undo. The app registers them with `NSUndoManager`; tests and
/// headless tools use `StackUndoRegistrar`.
@MainActor
public protocol UndoRegistrar: AnyObject {
    func register(_ patch: Patch, store: DocumentStore)
    /// Drops every undo and redo step on `store`: it became read-only (OPN-297), and undoing
    /// would take back what made it so and let a save write over the file.
    func forgetSteps(of store: DocumentStore)
    /// Drops those, and whatever else can be undone where they're kept, such as what was typed in a
    /// text field of the document's window: the document was locked (D921).
    func forgetEverything(of store: DocumentStore)
}

extension UndoRegistrar {
    public func forgetEverything(of store: DocumentStore) { forgetSteps(of: store) }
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
    /// What the session says of the document's AI lock (D741).
    var aiLock: SessionAILock { get }
    /// This copy is locked to on-device AI: the session is told, if it isn't locked yet.
    func copyIsLocked()
    /// The document was locked by its password: the session's own undo and redo steps go (D921).
    func forgetSteps()
}

extension CollabBinding {
    /// A session that says nothing of the lock counts as locked.
    public var aiLock: SessionAILock { .unknown }
    public func copyIsLocked() {}
    public func forgetSteps() {}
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
    /// Called after a document change outside undo that the file must keep (the AI lock):
    /// the app's document marks itself edited, so autosave writes it. Called on the main
    /// actor, and isolated to it, so the document it captures stays there.
    @ObservationIgnored public var onEditedOutsideUndo: (@MainActor () -> Void)?
    /// The live session this document is in, if any (M46). The document's AI follows the lock
    /// the session carries (`DocumentAI`, D741).
    @ObservationIgnored public weak var collab: (any CollabBinding)? {
        didSet { ai.session(collab?.aiLock) }
    }
    /// The person unlocked a document whose session couldn't be checked (`doubt`).
    @ObservationIgnored private var onDoubtLifted: (() -> Void)?
    /// The lock its session left on this copy is in its file, or the person has taken it off: it
    /// needn't be remembered elsewhere (D878).
    @ObservationIgnored var onLockSettled: (() -> Void)?
    /// The document's file has the lock: it was read with it, or saved with it since.
    @ObservationIgnored var fileHasLock: Bool
    /// The first of the latest saves whose contents had the lock.
    @ObservationIgnored private var lockedSave: SaveTicket?
    /// Writes the document's own file now, and says whether that worked. The app sets it; the
    /// session's files go once it's done (D878).
    @ObservationIgnored public var onSaveNow: (@MainActor (@escaping @MainActor (Bool) -> Void) -> Void)?
    /// What the document's own file holds as far as this window knows, sealed while the document is locked. The
    /// iPad's document and the Mac's go by it.
    @ObservationIgnored public let fileBase = FileBase()
    /// How its file may be encrypted now, as last read or written; more than one while it isn't known which.
    @ObservationIgnored var fileInfos: [PackageCrypto.Info] = []
    /// A password was set here, and the file still has what it had before; also sealed, while the document is
    /// locked. Until the document locks for the first time after that, `fileSeal` says so itself.
    @ObservationIgnored var fileBefore: FileBefore?
    @ObservationIgnored var sealedBefore: FileBefore.Sealed?
    /// The document's password isn't in its file yet.
    var hasUnsavedPassword: Bool {
        if case .changing = fileSeal { true } else { fileBefore != nil }
    }
    /// The file wasn't there when it was last looked at.
    @ObservationIgnored public internal(set) var isFileAway = false
    /// The AI lock was turned off in this window, and hasn't been on since.
    @ObservationIgnored private var lockIsOffByChoice = false
    /// The AI lock was turned off here, and the document locked before that was in the file for certain.
    @ObservationIgnored var lockWasTurnedOff = false
    /// The file as it was when the window last took what it holds, or saved it.
    @ObservationIgnored var knownFile: SessionFile.KnownFile?
    /// The file is on its way here from iCloud.
    @ObservationIgnored var isComing = false
    /// It was being written, and is looked at again in a moment.
    @ObservationIgnored var looksSoon = false
    /// Whether nothing of a file is on this device, and what asks the system for it; tests have their own.
    @ObservationIgnored var isInCloudOnly: (URL) -> Bool = { CloudDownload.isAway($0) }
    @ObservationIgnored var download: @MainActor (URL) async throws -> Void = { try await CloudDownload.download($0) }
    /// Called once the file was read, and before anything is made of that (tests).
    @ObservationIgnored var onRead: (() -> Void)?
    /// Since when something else has been writing the file without a pause, or has stopped each save here.
    struct Unrest {
        var since: ContinuousClock.Instant
        var last: ContinuousClock.Instant
        var hasStoppedSave = false
    }
    @ObservationIgnored var unrest: Unrest?
    /// What time it is; tests have their own.
    @ObservationIgnored var clock: () -> ContinuousClock.Instant = { .now }
    /// The same for what the saves under way write, by their number.
    @ObservationIgnored var savingAs: [Int: PackageCrypto.Info?] = [:]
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
    /// Said once what's going on now is over, so that no other word takes its place.
    private func sayNext(_ text: String) {
        DispatchQueue.main.async { [weak self] in self?.say(text) }
    }

    /// The document has another password than the one the person set here.
    func sayPasswordDropped() {
        sayNext(
            Loc.t(
                "The password you set here isn’t in use: it wasn’t saved before the file got another one. This document has the file’s password now. You can set yours again."
            ))
    }

    /// The AI lock is back after an unlock (D929).
    func sayLockIsBack() {
        sayNext(
            Loc.t(
                "AI requests for this document use only on-device models again. You had turned that off, but it wasn’t saved before the document locked. You can turn it off again."
            ))
    }

    /// The lock was turned off here, and a change came from a copy that has it (D938).
    private func sayLockCameWithAChange() {
        sayNext(
            Loc.t(
                "AI requests for this document use only on-device models again. You had turned that off, but its file was changed somewhere else, where it’s on. You can turn it off again."
            ))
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
    /// The document's AI: its lock and the one router its controllers share (OPN-315).
    @ObservationIgnored public let ai: DocumentAI
    /// The document is in a live session and has lost its password, and the person hasn't said how
    /// (D877). It isn't in the session meanwhile.
    public internal(set) var passwordGone: PasswordGone?
    /// Where the document's file was when it was last opened or saved: an answer to `passwordGone` is
    /// about that file only (D880).
    @ObservationIgnored var savedAt: URL?
    /// The file being read into it now: AppKit says where a document lies only once it has been read. Not
    /// while it's read as a copy of the document there.
    @ObservationIgnored var readingFrom: URL?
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
    @ObservationIgnored public var onNeedsSave: (() -> Void)? {
        didSet {
            guard let onNeedsSave, needsSaveWaits else { return }
            needsSaveWaits = false
            onNeedsSave()
        }
    }
    /// It changed so before it had a window to hear of it.
    @ObservationIgnored private var needsSaveWaits = false
    func needsSave() {
        if let onNeedsSave { onNeedsSave() } else { needsSaveWaits = true }
    }
    /// Conflict copies merged into this document, until a save has written their merge
    /// (OPN-325). One per document, whichever window merges (OPN-338), and it lives as long as
    /// the store, so a save that ends after the window went away still counts (round 3, i2).
    @ObservationIgnored var mergedCopyBook: MergedCopyBook?
    /// True while observers hear that the whole model was replaced (`replace(with:)`,
    /// `seal(showing:)`): every view redraws, whichever canvas it shows.
    @ObservationIgnored public private(set) var replacingWhole = false
    /// True while observers hear about someone else's edit: views follow it without
    /// moving this person's canvas, selection or camera.
    @ObservationIgnored public private(set) var applyingRemote = false

    /// The document's content is sealed by its password, and a placeholder is shown in its place. Nothing
    /// goes into that: every edit is turned away until the password opens the document (`commit`).
    public internal(set) var isLocked = false
    /// Captures that waited for the document's password and are in it now, by id, until a save that
    /// holds them is written: they're kept until then (D922).
    @ObservationIgnored var landedCaptures: [String: LandedCapture] = [:]
    /// Those that may be for this document, or for a copy of it, or for another that lay in its place.
    var askedCaptures: [AskedCapture] = []
    /// What the person is told of an edit that is.
    static var lockedMessage: String { Loc.t("Enter the document’s password to change this") }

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

    /// A store for content in hand: its AI lock is `model`'s flag.
    public convenience init(model: DocumentModel) { self.init(model: model, onDevice: AppleEngine()) }

    /// The same, with `onDevice` standing in for Apple's model (tests).
    package init(model: DocumentModel, onDevice: any AIEngine) {
        self.model = model
        fileHasLock = model.aiLocalOnly
        ai = DocumentAI(read: model.aiLocalOnly, onDevice: onDevice)
    }

    /// A store for a document whose file isn't read yet (the app's documents, as they're made):
    /// `placeholder` shows meanwhile, and the AI lock reads as locked until real content is
    /// read (`replace(with:)`) or the document is known to be new (`contentIsNew()`).
    public init(unread placeholder: DocumentModel) {
        self.model = placeholder
        fileHasLock = false
        ai = DocumentAI(unread: ())
    }

    public func canvas(_ id: CanvasID) -> Canvas? { model.canvases[id] }

    /// The diagram types of this document's canvases that didn't load: a built-in whose
    /// package is broken or missing (OPN-297). While there's any, the document is read-only:
    /// edits are turned away, their canvases aren't drawn, and no save writes the file
    /// (`FileBaseDocument`, `TouchDocument`). Drawn as another type and saved, the document
    /// would lose what only its own type knows.
    public var unloadedTypes: [DiagramType] { DiagramKit.unloadedTypes(in: model) }

    /// What the person is told while the document is read-only, naming each type by its id
    /// (its name is in the package that didn't load); nil while it isn't.
    public var readOnlyMessage: String? { Self.readOnlyMessage(unloadedTypes) }

    static func readOnlyMessage(_ types: [DiagramType]) -> String? {
        guard !types.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: types.map { "“\($0.rawValue)”" })
        return types.count == 1
            ? Loc.f(
                "OpenNexus couldn’t load the %@ diagram type, so this document is open read-only and won’t be saved.",
                names)
            : Loc.f(
                "OpenNexus couldn’t load the %@ diagram types, so this document is open read-only and won’t be saved.",
                names)
    }

    /// Why Set Password… and Remove Password change nothing while the document is read-only:
    /// no save would write the file with the new password, so the Keychain and the key stay
    /// as they are. Nil while it isn't.
    /// Nor while its file has another password than the one known here (OPN-514): that's entered first.
    public var passwordRefusal: String? {
        if readOnlyMessage != nil { return Loc.t("This document is read only: its password stays as it is") }
        return saveRefusal
    }

    /// Who is told, with `readOnlyMessage`, when an edit is turned away because the document
    /// is read-only: each window's controller, by owner (`observeReadOnly`).
    @ObservationIgnored private var readOnlyObservers: [ObjectIdentifier: (String) -> Void] = [:]
    /// The owner whose edit is being committed (`acting(as:)`), if one said so.
    @ObservationIgnored private var actor: ObjectIdentifier?

    /// Hears each edit turned away because the document is read-only: the ones `owner` made
    /// (`acting(as:)`), and those nobody claimed (a capture, a merge from outside a window).
    public func observeReadOnly(_ owner: AnyObject, _ handler: @escaping (String) -> Void) {
        readOnlyObservers[ObjectIdentifier(owner)] = handler
    }

    /// Runs `body` as `owner`'s: an edit in it turned away is told to `owner` alone, so the
    /// toast is in the window whose edit it was, not every window on the document.
    public func acting<T>(as owner: AnyObject, _ body: () throws -> T) rethrows -> T {
        let outer = actor
        actor = ObjectIdentifier(owner)
        defer { actor = outer }
        return try body()
    }

    private func refuseReadOnly(_ why: String) {
        if let actor, let told = readOnlyObservers[actor] { return told(why) }
        for told in readOnlyObservers.values { told(why) }
    }

    /// Applies a new edit and registers it for undo. Turned away while the document is
    /// read-only (`unloadedTypes`) or locked, or view only in a live session. Returns whether it applied
    /// (an empty edit counts as applied). An edit that makes the document read-only (a change
    /// on disk bringing a type that didn't load) applies, and every undo step goes with it.
    @discardableResult
    public func commit(_ patch: Patch) -> Bool {
        guard !patch.isEmpty else { return true }
        if isLocked {
            refuseReadOnly(Self.lockedMessage)
            return false
        }
        if let why = readOnlyMessage {
            refuseReadOnly(why)
            return false
        }
        if let c = collab, !c.allowsEdits {
            c.refused(patch)
            return false
        }
        change {
            model.apply(patch)
            revision += 1
            collab?.committed(patch, store: self)
            if readOnlyMessage == nil {
                undoRegistrar?.register(patch, store: self)
            } else {
                undoRegistrar?.forgetSteps(of: self)
            }
            notify(patch, .done)
            step(.done)
        }
        return true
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

    /// Replaces the whole model with the document's content as read (opening, revert, reload
    /// from disk, a version restored, an unlock). Its AI lock is the model's on the first read;
    /// after that a read may lock it but never unlock it (`DocumentAI`): a lock the model
    /// lacks is kept, and the document is marked edited so the next save writes it.
    public func replace(with model: DocumentModel) {
        var model = model
        // Unlocked: what was put into the placeholder meanwhile isn't a step of the document's (D921).
        if ai.sealed { forgetHistory() }
        isLocked = false
        fileHasLock = model.aiLocalOnly
        let kept = ai.read(fileFlag: model.aiLocalOnly)
        let lockKept = kept != model.aiLocalOnly
        model.aiLocalOnly = kept
        if lockKept { model.aiLockReason = (ai.keptReason?.rawValue ?? self.model.aiLockReason) }
        self.model = model
        revision += 1
        // Read whole as read-only (OPN-297): no step before it may be undone over it.
        if readOnlyMessage != nil { undoRegistrar?.forgetSteps(of: self) }
        notifyReplaced()
        step(nil)
        if lockKept { onEditedOutsideUndo?() }
        tellSessionOfLock()
    }

    /// Shows `placeholder` in place of content that is sealed again (an encrypted document
    /// locked after its idle time): the AI lock reads as locked before the placeholder is in,
    /// and its flag is never used. Heard by step observers as a whole replacement. The undo and redo
    /// steps go first: each holds some of the content, and would put it over the placeholder (D921).
    public func seal(showing placeholder: DocumentModel) {
        // Not a new document's own placeholder, before anything was read.
        if ai.hasRead { isLocked = true }
        ai.contentSealed()
        forgetHistory()
        // Asked again once it's unlocked.
        askedCaptures = []
        self.model = placeholder
        revision += 1
        notifyReplaced()
        step(nil)
    }

    /// The document is locked: its chats go from what's kept to compare them with the file's and this device's.
    /// All of that is made anew when it's unlocked.
    func forgetChats() {
        (chatsOnDisk, shownChats, savedChats, savingChats) = (nil, nil, [:], nil)
        (heldChats, chatsMadeHere, chatsMadeAfter) = ([:], [], [:])
    }

    /// No step taken so far can be undone or redone, here or in the live session.
    private func forgetHistory() {
        undoRegistrar?.forgetEverything(of: self)
        collab?.forgetSteps()
    }

    /// The document is new, with no file: what the store holds is its content. Nothing once
    /// content has been read.
    public func contentIsNew() {
        ai.adoptNew(model.aiLocalOnly)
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
    /// `replace(with:)`. The AI lock is this copy's, not the session's: it follows `model` by
    /// the lock's own rule (a file may lock, never unlock) for an editor and a view-only
    /// participant alike. An editor's chats follow `model` too, outside the session's edit.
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
            // Nothing of the file is taken but its lock: a locked file locks this copy, and a
            // lock this copy holds stays, marked edited so the next save writes it.
            let kept = ai.read(fileFlag: model.aiLocalOnly)
            if kept != self.model.aiLocalOnly { updateDocument { $0.aiLocalOnly = kept } }
            if kept != model.aiLocalOnly { onEditedOutsideUndo?() }
            return
        }
        commitDocument(Loc.t("Revert"), focus: focus) { d in
            d.canvases = model.canvases
            d.canvasOrder = model.canvasOrder
            d.theme = model.theme
            for (k, v) in model.assets where d.assets[k] == nil { d.assets[k] = v }
        }
        let kept = ai.read(fileFlag: model.aiLocalOnly)
        updateDocument {
            $0.chats = model.chats
            $0.aiLocalOnly = kept
        }
        if kept != model.aiLocalOnly { onEditedOutsideUndo?() }
    }

    /// A document-level edit (canvases added, removed or replaced, tab order) as one undo
    /// step. `focus` is the canvas to show afterwards. Assets the edit adds are kept even if
    /// it's undone (they're content-addressed and harmless). Returns the edit, or nil when it
    /// was turned away (`commit`).
    @discardableResult
    public func commitDocument(_ actionName: String, focus: CanvasID, _ body: (inout DocumentModel) -> Void) -> Patch? {
        guard !isLocked else {
            refuseReadOnly(Self.lockedMessage)
            return nil
        }
        var after = model
        body(&after)
        let patch = model.canvasSetPatch(to: after, focus: focus, actionName: actionName)
        for (k, v) in after.assets where model.assets[k] == nil { model.assets[k] = v }
        return commit(patch) ? patch : nil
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
        // A read-only document has no edits of its own to keep: it shows the file as it is. Its chats
        // aren't merged here, for it or any other (`SessionFile.changedOnDisk`, OPN-410).
        if readOnlyMessage != nil {
            var disk = disk
            disk.chats = model.chats
            replace(with: disk)
            return []
        }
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
        takeLock(from: disk, base: base)
        return merge.conflicts
    }

    /// The file changed on disk: a lock set in it elsewhere is taken; one lifted elsewhere
    /// isn't: this copy stays locked until it's unlocked here (the lock fails closed, D684).
    /// `base`: what the window last read of the file, or wrote. That had the lock too when it was turned off here
    /// since: the lock is back with a change by another, as with any merge of two copies (D937, D938), and not when the
    /// file only says again what was known of it.
    func takeLock(from disk: DocumentModel, base: DocumentModel) {
        guard disk.aiLocalOnly, !model.aiLocalOnly, !ai.sealed else { return }
        let wasInFile = base.aiLocalOnly
        if wasInFile, disk.chats == chatsOnDisk ?? [], SessionFile.isSameContent(disk, base) { return }
        let wasTurnedOff = wasInFile || lockIsOffByChoice
        lockCopy()
        // After an unlock there are words of its own (`sayLockIsBack`).
        if wasTurnedOff, !lockWasTurnedOff { sayLockCameWithAChange() }
    }

    /// A file that keeps AI on the device was merged into this document, which does from here on (D937).
    func takeLockOfMergedFile() {
        guard lockCopy() else { return }
        sayNext(
            Loc.t(
                "AI requests for this document use only on-device models now, because that’s on in a file merged into it. You can turn it off."
            ))
    }

    /// Locks this copy to on-device AI because the live session or its file says so, not the
    /// control: marked edited, so the next save writes it. While the content is sealed it's
    /// kept for when it's read again. False when it was locked already.
    @discardableResult
    func lockCopy(_ why: AILockReason? = nil) -> Bool {
        if ai.sealed {
            ai.keepLockForReading(why)
            return false
        }
        guard !model.aiLocalOnly else { return false }
        updateDocument {
            $0.aiLocalOnly = true
            $0.aiLockReason = why?.rawValue
        }
        lockIsOffByChoice = false
        onEditedOutsideUndo?()
        return true
    }

    /// It isn't known whether the document's session, which this copy isn't in, is locked: it
    /// counts as locked (D878). `lifted`: the person unlocked it all the same.
    func doubt(_ why: SessionDoubt, lifted: (() -> Void)? = nil) {
        onDoubtLifted = lifted
        ai.setDoubt(why)
    }

    /// The document is in its session, which says.
    func noDoubt() {
        onDoubtLifted = nil
        ai.setDoubt(nil)
    }

    /// It isn't known what the document's own file holds now, so whether it has the lock (OPN-514): it
    /// counts as locked, whatever the session or the person says of the lock otherwise.
    func doubtFile(_ why: FileDoubt) { ai.setFileDoubt(why) }

    /// The file was read again, and its lock taken.
    func noFileDoubt() { ai.setFileDoubt(nil) }

    /// Why nothing is saved over the document's own file now, or nil: it holds something sealed with
    /// another password, and what that is, a lock among it, would be lost.
    public var saveRefusal: String? {
        switch ai.fileDoubt {
        case nil, .unread: return nil
        case _ where ai.sealed: return Self.lockedMessage
        case .changed where keepsChanging: return Self.fileKeepsChanging(on: .current)
        case .changed, .unlocking: return Self.changedMeanwhile
        case .notHere: return Self.fileIsNotHere(on: .current)
        case .sealed where isFileAway: return Self.fileIsAway(on: .current)
        case .sealed: return Self.anotherPassword
        }
    }

    /// The file has another password, which is to be asked for: not only a change that's about to be taken in.
    public var wantsFilePassword: Bool { ai.fileDoubt == .sealed && !ai.sealed }

    /// The file changed, and can't be downloaded.
    public var waitsForDownload: Bool { ai.fileDoubt == .notHere && !ai.sealed }

    /// The file changed, and nothing is known to end that soon: it can't be downloaded, or it keeps changing.
    public var waitsForFile: Bool { waitsForDownload || ai.fileDoubt == .changed && keepsChanging }

    /// Nothing is saved over the file until something is done about it: the person is told, and asked before edits
    /// are lost (D927, D929).
    public var isHeld: Bool { wantsFilePassword || waitsForFile }

    /// The file was half written when it was last looked at, or a save was stopped because it had changed, and none
    /// has got through since. The next may.
    public var isRestless: Bool { unrest != nil && !ai.sealed }

    /// That has gone on for so long that the person is told.
    private var keepsChanging: Bool {
        guard isRestless, let unrest else { return false }
        return unrest.last - unrest.since >= Self.unrestLimit
    }
    /// A sync app has most documents in place within a second or two.
    static let unrestLimit = Duration.seconds(10)
    /// With more between two changes they're two, not one that goes on.
    static let unrestPause = Duration.seconds(60)

    /// The file was found half written, or changed as a save was about to go over it.
    public func fileIsRestless(stoppedSave: Bool = false) {
        let now = clock()
        var unrest = unrest ?? Unrest(since: now, last: now)
        if now - unrest.last > Self.unrestPause { unrest = Unrest(since: now, last: now) }
        unrest.last = now
        if stoppedSave { unrest.hasStoppedSave = true }
        self.unrest = unrest
    }

    /// The file was read whole. If it has stopped a save, only one that gets through ends that.
    func fileHasSettled() {
        if unrest?.hasStoppedSave == false { unrest = nil }
    }

    static func fileKeepsChanging(on device: HostDevice) -> String {
        device == .mac
            ? Loc.t(
                "Something else keeps changing this document’s file, such as an app that syncs it. Until that stops, nothing is saved over the file. To keep what’s here now, use Save As to make another document of it."
            )
            : Loc.t(
                "Something else keeps changing this document’s file, such as an app that syncs it. Until that stops, nothing is saved over the file. To keep what’s here now, export it, or use Save Canvas as Document for each canvas."
            )
    }

    static func fileIsNotHere(on device: HostDevice) -> String {
        device == .mac
            ? Loc.t(
                "This document’s file was changed somewhere else, and that version hasn’t been downloaded from iCloud. That takes a connection. Until it’s here, nothing is saved over it. To keep what’s here now, use Save As to make another document of it."
            )
            : Loc.t(
                "This document’s file was changed somewhere else, and that version hasn’t been downloaded from iCloud. That takes a connection. Until it’s here, nothing is saved over it. To keep what’s here now, export it, or use Save Canvas as Document for each canvas."
            )
    }

    /// Save As over a file that may be the one that's gone.
    static var maybeItsOwn: String {
        Loc.t(
            "The file you chose has a password that isn’t known here. It may be this document’s own file, moved there, so it isn’t replaced. Choose another name."
        )
    }

    /// That file is gone. Nothing is saved in its place (D929), so this says where what's here can go.
    static func fileIsAway(on device: HostDevice) -> String {
        device == .mac
            ? Loc.t(
                "This document’s file was given another password somewhere else, and now it can’t be found. It may come back, so nothing is saved in its place. To keep what’s here, use Save As to make another document of it."
            )
            : Loc.t(
                "This document’s file was given another password somewhere else, and now it can’t be found. It may come back, so nothing is saved in its place. To keep what’s here, export it, or use Save Canvas as Document for each canvas."
            )
    }

    nonisolated static var changedMeanwhile: String {
        Loc.t(
            "The file was changed somewhere else. That change is added here first, and then it’s saved."
        )
    }

    nonisolated static var anotherPassword: String {
        Loc.t(
            "This document’s file was given another password somewhere else. Enter it first, so nothing is saved over what’s in the file."
        )
    }

    /// This window's content was saved while it wasn't known whether the file had the lock: into the file, or
    /// as another one, which is the document's from here on (`isAnother`). What was written has the lock, and
    /// so has the window.
    func savedInDoubt(asAnother isAnother: Bool = false) {
        guard let doubt = ai.fileDoubt else { return }
        // It came while the save was under way, whose contents know nothing of it: the file is read next.
        if !isAnother, doubt == .changed || doubt == .unlocking { return }
        lockCopy(.fileUnread)
        if isAnother || ai.fileDoubt == .unread { noFileDoubt() }
    }

    /// What `CollabCenter.separate` changes of the AI lock.
    struct LockState {
        fileprivate var doubt: SessionDoubt?
        fileprivate var localOnly: Bool
        fileprivate var lifted: (() -> Void)?
        fileprivate var settled: (() -> Void)?
    }

    var lockState: LockState {
        LockState(doubt: ai.doubt, localOnly: model.aiLocalOnly, lifted: onDoubtLifted, settled: onLockSettled)
    }

    /// The document didn't become one of its own after all (a Save As that failed). A lock it was
    /// only in doubt about isn't kept as its own, or its session would take it for one (D884): it's
    /// in doubt again, which counts as locked.
    func putBack(_ s: LockState) {
        onLockSettled = s.settled
        guard let doubt = s.doubt else { return }
        self.doubt(doubt, lifted: s.lifted)
        guard !s.localOnly, model.aiLockReason == AILockReason.sessionUnknown.rawValue else { return }
        updateDocument {
            $0.aiLocalOnly = false
            $0.aiLockReason = nil
        }
    }

    /// A save of the document's own file is starting.
    func willSaveLock(_ ticket: SaveTicket) {
        lockedSave = model.aiLocalOnly && !ai.sealed ? lockedSave ?? ticket : nil
    }

    /// That save wrote the file.
    func wroteLock(_ ticket: SaveTicket) {
        guard let first = lockedSave, ticket.number >= first.number else { return }
        fileHasLock = true
        settledLock()
    }

    private func settledLock() {
        onLockSettled?()
        onLockSettled = nil
    }

    /// A lock this copy has, however it got it, goes to everyone in its session (D741).
    private func tellSessionOfLock() {
        if model.aiLocalOnly, !ai.sealed { collab?.copyIsLocked() }
    }

    /// Document-level changes outside undo (chats, assets, the AI lock).
    public func updateDocument(_ body: (inout DocumentModel) -> Void) {
        body(&model)
        ai.flag(model.aiLocalOnly)
        revision += 1
        tellSessionOfLock()
    }

    /// Sets whether AI requests for this document use only on-device models (OPN-126): the
    /// lock control, the one way to unlock a document on this device. A document change like
    /// chats: outside undo, it marks the document edited and is saved in the manifest.
    /// Refused, as the control is, wherever the document's own flag doesn't govern
    /// (`DocumentAI.flagGoverns`): while the content is sealed (the placeholder's flag isn't
    /// the document's), in a live session, once closed. In a live session an editor may lock
    /// it, which locks every participant's copy (D741), and nobody may unlock it. Returns
    /// whether it applied.
    @discardableResult
    public func setAILocalOnly(_ on: Bool) -> Bool {
        guard ai.flagGoverns || (on && ai.canChangeLock) else { return false }
        if !on { noFileDoubt() }
        lockWasTurnedOff = false
        if !on, ai.doubt != nil {
            onDoubtLifted?()
            noDoubt()
        }
        guard model.aiLocalOnly != on else { return true }
        updateDocument { $0.aiLocalOnly = on }
        lockIsOffByChoice = !on
        onEditedOutsideUndo?()
        if !on {
            fileHasLock = false
            settledLock()
        }
        return true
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
        readOnlyObservers[ObjectIdentifier(owner)] = nil
    }

    private func notifyReplaced() {
        replacingWhole = true
        defer { replacingWhole = false }
        for o in observers.values { o(Patch(canvasID: model.canvasOrder.first ?? "c1")) }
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

    public func forgetSteps(of store: DocumentStore) {
        stack = UndoStack()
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
