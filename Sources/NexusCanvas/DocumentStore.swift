import Foundation
import NexusAI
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
    /// Called after every change so the document can update its change count.
    @ObservationIgnored public var onChange: ((Patch, ChangeKind) -> Void)?
    /// Called after a document change outside undo that the file must keep (the AI lock):
    /// the app's document marks itself edited, so autosave writes it.
    @ObservationIgnored public var onEditedOutsideUndo: (() -> Void)?
    /// The live session this document is in, if any (M46). The document's AI counts it as
    /// locked meanwhile (`DocumentAI`).
    @ObservationIgnored public weak var collab: (any CollabBinding)? {
        didSet { ai.session(collab != nil) }
    }
    /// The document's AI: its lock and the one router its controllers share (OPN-315).
    @ObservationIgnored public let ai: DocumentAI
    /// True while observers hear about someone else's edit: views follow it without
    /// moving this person's canvas, selection or camera.
    @ObservationIgnored public private(set) var applyingRemote = false

    /// `remote`: someone else's edit in a live session, applied outside undo.
    public enum ChangeKind: Sendable { case done, undone, redone, remote }

    public init(model: DocumentModel) {
        self.model = model
        ai = DocumentAI(localOnly: model.aiLocalOnly)
    }

    public func canvas(_ id: CanvasID) -> Canvas? { model.canvases[id] }

    /// Applies a new edit and registers it for undo.
    public func commit(_ patch: Patch) {
        guard !patch.isEmpty else { return }
        if let c = collab, !c.allowsEdits { return c.refused(patch) }
        model.apply(patch)
        revision += 1
        collab?.committed(patch, store: self)
        undoRegistrar?.register(patch, store: self)
        notify(patch, .done)
    }

    /// Someone else's edit in a live session (M46): applied and drawn, never undone here.
    public func applyRemote(_ patch: Patch) {
        guard !patch.isEmpty else { return }
        model.apply(patch)
        revision += 1
        applyingRemote = true
        defer { applyingRemote = false }
        notify(patch, .remote)
    }

    /// Applies a patch coming from the undo machinery (already inverted for undo).
    public func applyFromUndo(_ patch: Patch, kind: ChangeKind) {
        model.apply(patch)
        revision += 1
        notify(patch, kind)
    }

    /// Replaces the whole model (revert, reload from disk). Its AI lock is the new model's.
    public func replace(with model: DocumentModel) {
        self.model = model
        ai.read(localOnly: model.aiLocalOnly)
        revision += 1
        for o in observers.values { o(Patch(canvasID: model.canvasOrder.first ?? "c1")) }
    }

    /// Reads `model` in place of this one: opening, Revert To Saved, a version restored. In
    /// a live session the shared part (canvases, tab order, theme) changes as one edit, so
    /// it goes to the others and new ids keep the session's suffix (OPN-63); a view-only
    /// participant's is turned away, as every edit of theirs is. Outside a session it's
    /// `replace(with:)`. The AI lock and chats are this copy's: they follow `model` outside
    /// the session's edit.
    public func revert(to model: DocumentModel) {
        guard collab != nil else { return replace(with: model) }
        commitDocument(Loc.t("Revert"), focus: model.canvasOrder.first ?? self.model.canvasOrder.first ?? "c1") { d in
            d.canvases = model.canvases
            d.canvasOrder = model.canvasOrder
            d.theme = model.theme
            for (k, v) in model.assets where d.assets[k] == nil { d.assets[k] = v }
        }
        updateDocument {
            $0.chats = model.chats
            $0.aiLocalOnly = model.aiLocalOnly
        }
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
        // A lock set in the file elsewhere is taken; one lifted elsewhere isn't: this copy
        // stays locked until it's unlocked here (the lock fails closed).
        if disk.aiLocalOnly, !base.aiLocalOnly { setAILocalOnly(true) }
        return merge.conflicts
    }

    /// Document-level changes outside undo (chats, assets, the AI lock).
    public func updateDocument(_ body: (inout DocumentModel) -> Void) {
        body(&model)
        ai.flag(model.aiLocalOnly)
        revision += 1
    }

    /// Keeps this document's content on this device for AI, or lets it go (OPN-126): AI
    /// requests for a locked document use only on-device models. A document change like
    /// chats: outside undo, it marks the document edited and is saved in the manifest.
    public func setAILocalOnly(_ on: Bool) {
        guard model.aiLocalOnly != on else { return }
        updateDocument { $0.aiLocalOnly = on }
        onEditedOutsideUndo?()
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
