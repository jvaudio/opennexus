#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// The contents of a `.nexus` package: a manifest, one or more canvases (shown as
/// tabs), a document theme, and binary assets.
public struct DocumentModel: Equatable, Sendable {
    public static let formatName = "opennexus"
    public static let schemaVersion = 1

    public var canvases: [CanvasID: Canvas]
    /// Tab order.
    public var canvasOrder: [CanvasID]
    /// Document theme, custom colour themes and quick styles (`theme.json`).
    public var theme: JSONValue
    /// Asset files by name (content-hashed filenames under `assets/`).
    public var assets: [String: Data]
    public var encrypted: Bool
    /// Unknown manifest keys, written back unchanged, and the AI lock's `ai` (`aiLocalOnly`).
    public var manifestExtra: [String: JSONValue]
    /// AI panel chats (`ai/chats.json`). Document-level and outside undo, so undoing a map
    /// edit never loses a conversation.
    public var chats: [AIChat] = []
    /// What reading had to repair in a damaged file ("canvases/c1.json: 2 broken or
    /// repeated child links"). Not saved; the next save writes the repaired form.
    public var repairs: [String] = []
    /// Appended to new canvas, topic and element ids during a co-editing session (M46);
    /// every canvas carries it. Not stored.
    public var idSuffix = "" {
        didSet { for id in canvases.keys { canvases[id]?.idSuffix = idSuffix } }
    }

    public init(canvases: [Canvas], theme: JSONValue = .object([:]), assets: [String: Data] = [:]) {
        self.canvases = Dictionary(uniqueKeysWithValues: canvases.map { ($0.id, $0) })
        self.canvasOrder = canvases.map(\.id)
        self.theme = theme
        self.assets = assets
        self.encrypted = false
        self.manifestExtra = [:]
        self.aiLocalOnly = Self.newDocumentsStayLocal
    }

    /// AI requests for this document use only on-device models (OPN-126, OPN-173).
    /// Document-level and outside undo, like chats. Saved in the manifest as
    /// `"ai": {"localOnly": true}`, absent when false; other keys in `ai` are kept.
    ///
    /// It lives in the manifest's kept keys (`manifestExtra["ai"]`), not in a stored field of
    /// its own. That began as a workaround (PR 41): a stored `Bool` here made NexusCoreTests
    /// end with SIGBUS. The cause was the document merge overflowing a 512 KB concurrency
    /// thread's stack in debug builds, fixed in OPN-339 (`OutOfLine`); stored fields can be
    /// added again.
    public var aiLocalOnly: Bool {
        // Fails closed: anything but an absent key, null or false reads as locked, whoever
        // wrote it (the package reader writes it back as `true`).
        get {
            switch manifestExtra["ai"] {
            case nil, .null?: return false
            case .object(let ai)?:
                switch ai["localOnly"] {
                case nil, .null?, .bool(false)?: return false
                default: return true
                }
            default: return true
            }
        }
        set {
            var ai = manifestExtra["ai"]?.objectValue ?? [:]
            if newValue {
                ai["localOnly"] = .bool(true)
            } else {
                ai.removeValue(forKey: "localOnly")
                ai.removeValue(forKey: Self.lockReasonKey)
            }
            if ai.isEmpty {
                manifestExtra.removeValue(forKey: "ai")
            } else {
                manifestExtra["ai"] = .object(ai)
            }
        }
    }

    /// Why the document is locked, when it wasn't someone's choice on this copy (D878): a word
    /// beside the lock in `ai`, which readers that don't know it keep. Goes with the lock.
    public var aiLockReason: String? {
        get { manifestExtra["ai"]?.objectValue?[Self.lockReasonKey]?.stringValue }
        set {
            guard aiLocalOnly, var ai = manifestExtra["ai"]?.objectValue else { return }
            ai[Self.lockReasonKey] = newValue.map(JSONValue.string)
            manifestExtra["ai"] = .object(ai)
        }
    }
    private static let lockReasonKey = "localOnlyReason"

    /// Whether a new document starts locked to on-device AI (`aiLocalOnly`): the one place
    /// that decides it. Off: whether encrypted documents should start locked is a decision
    /// still open (docs/plans/0.6-ai-routing.md §6, item 6).
    public static let newDocumentsStayLocal = false

    /// A new document with one canvas whose root waits to be named.
    public static func blank(type: DiagramType = .mindmap, title: String = "Map 1") -> DocumentModel {
        DocumentModel(canvases: [Canvas(id: "c1", title: title, type: type)])
    }

    public var orderedCanvases: [Canvas] { canvasOrder.compactMap { canvases[$0] } }

    public mutating func apply(_ patch: Patch) {
        if let t = patch.themeAfter { theme = t }
        for (id, change) in patch.canvases {
            canvases[id] = change.after
            canvases[id]?.idSuffix = idSuffix
        }
        if let order = patch.orderAfter { canvasOrder = order.filter { canvases[$0] != nil } }
        guard !patch.nodes.isEmpty || patch.metaAfter != nil, var c = canvases[patch.canvasID] else { return }
        patch.apply(to: &c)
        canvases[patch.canvasID] = c
    }

    /// A patch that turns `self` into `after` at the canvas level (whole-canvas changes and
    /// the tab order), for merges, imports, duplicates and deletes.
    public func canvasSetPatch(to after: DocumentModel, focus: CanvasID, actionName: String) -> Patch {
        var p = Patch(canvasID: focus, actionName: actionName)
        for id in Set(canvases.keys).union(after.canvases.keys) where canvases[id] != after.canvases[id] {
            p.canvases[id] = Patch.CanvasChange(before: canvases[id], after: after.canvases[id])
        }
        if canvasOrder != after.canvasOrder {
            p.orderBefore = canvasOrder
            p.orderAfter = after.canvasOrder
        }
        if after.theme != theme {
            p.themeBefore = theme
            p.themeAfter = after.theme
        }
        return p
    }

    public func makeCanvasID() -> CanvasID {
        var i = canvases.count + 1
        while canvases[CanvasID("c\(i)\(idSuffix)")] != nil { i += 1 }
        return CanvasID("c\(i)\(idSuffix)")
    }

    /// Total topics across canvases (for the title bar's "N topics").
    public var topicCount: Int { canvases.values.reduce(0) { $0 + $1.nodes.count } }
}
