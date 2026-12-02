import Foundation
import NexusCore
import NexusFormat

/// Reopening a document that's in a session (OPN-63). The replica kept in the container
/// is the session's truth (D372), but the file may have changed while the document was
/// closed: by an agent, the CLI, Git, another app or a sync service. Those edits have no
/// stamps, so they're found by comparing the file with what the session last knew was in
/// it (`base`, kept beside the replica), and merged into the replica's state three ways.
///
/// - The file is as the session last knew it (or behind the replica after a crash): the
///   replica's state stands, as before.
/// - The file was edited and the edits don't touch what the session changed since: they're
///   merged in, and go to the others as this participant's edit.
/// - Both changed the same things: the session's side stays where it is, and the file's
///   side is kept beside it as a conflict copy (a canvas titled "… (suffix)"), so nothing
///   is lost and nothing is picked silently.
public struct Reopening: Sendable {
    public enum Kind: String, Equatable, Sendable {
        /// Nothing was edited elsewhere: the replica's state is the document.
        case unchanged
        /// Edits made elsewhere merged cleanly.
        case merged
        /// Edits made elsewhere clashed with the session's: both kept.
        case keptBoth
    }

    public var kind: Kind
    /// The document to adopt: the replica's canvases, tab order and theme with the file's
    /// edits merged in (and conflict copies added). Assets are the replica's and the file's.
    public var model: DocumentModel
    /// What both sides changed differently (the session's side kept, the file's copied).
    public var clashes: [MergeClash]
    /// The conflict-copy canvases added for clashes: each one's id, with the id of the canvas
    /// it's a copy of (`DocumentMerge.copiedFrom`).
    public var copiedFrom: [CanvasID: CanvasID] = [:]
    /// Both changed the document's theme differently: the session's is kept (a theme has
    /// no copy to keep beside it).
    public var themeClash: Bool

    /// - Parameters:
    ///   - file: the document as just read from its file.
    ///   - base: what the session last knew was in the file; nil when it doesn't know (a
    ///     session from before this was kept), which makes the merge two-way: whatever only
    ///     one side has is kept and every difference is a clash.
    ///   - replica: the replica's document.
    ///   - copySuffix: the title suffix of a conflict copy's canvas.
    public init(file: DocumentModel, base: DocumentModel?, replica: DocumentModel, copySuffix: String) {
        let file = Self.normalized(file)
        let replica = Self.normalized(replica)
        let base = base.map(Self.normalized)
        guard Self.shared(file) != Self.shared(base ?? replica) else {
            self.init(kind: .unchanged, model: replica)
            return
        }
        let first = DocumentMerge(base: base, current: replica, disk: file)
        var m = first
        if !first.clashes.isEmpty {
            let choices = Dictionary(first.clashes.map { ($0.id, MergeClash.Choice.both) }) { a, _ in a }
            m = DocumentMerge(base: base, current: replica, disk: file, choices: choices, copySuffix: copySuffix)
        }
        var themeClash = false
        if let base, file.theme != base.theme, replica.theme != base.theme, file.theme != replica.theme {
            themeClash = true
        }
        if base == nil, file.theme != replica.theme { themeClash = true }
        var model = replica
        model.canvases = m.model.canvases
        model.canvasOrder = m.model.canvasOrder
        model.theme = m.model.theme
        for (k, v) in file.assets where model.assets[k] == nil { model.assets[k] = v }
        // The file only caught up with the session (it was saved after `base` was kept):
        // nothing in it is new.
        if first.clashes.isEmpty, !themeClash, Self.shared(model) == Self.shared(replica) {
            self.init(kind: .unchanged, model: replica)
            return
        }
        self.init(
            kind: first.clashes.isEmpty && !themeClash ? .merged : .keptBoth, model: model, clashes: first.clashes,
            themeClash: themeClash)
        copiedFrom = m.copiedFrom
    }

    init(kind: Kind, model: DocumentModel, clashes: [MergeClash] = [], themeClash: Bool = false) {
        self.kind = kind
        self.model = model
        self.clashes = clashes
        self.themeClash = themeClash
    }

    /// The shared part of a document as canonical text: tab order, canvases and theme.
    static func shared(_ d: DocumentModel) -> String {
        var out = CanonicalJSON.compact(.array(d.canvasOrder.map { .string($0.rawValue) }))
        for id in d.canvases.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            if let c = d.canvases[id] { out += "\n" + CanonicalJSON.compact(c.json) }
        }
        return out + "\n" + CanonicalJSON.compact(d.theme)
    }

    /// Each canvas read back from its own JSON, so a file's copy and the replica's compare
    /// by content, as the merge does.
    static func normalized(_ d: DocumentModel) -> DocumentModel {
        var out = d
        for (id, c) in d.canvases {
            if var n = try? Canvas(json: c.json, path: id.rawValue) {
                n.idSuffix = c.idSuffix
                out.canvases[id] = n
            }
        }
        return out
    }

    /// Whether two documents hold the same canvases, tab order and theme.
    public static func sameShared(_ a: DocumentModel, _ b: DocumentModel) -> Bool {
        shared(normalized(a)) == shared(normalized(b))
    }

    /// Which base to merge `file` against. `next` is what a save of the file was about to
    /// write when the session last heard of it (kept until the save is known to be done):
    /// a file that holds it was written by that save. A file that holds neither, after a save
    /// that wasn't confirmed, can't be placed: nil, so the merge is two-way and every
    /// difference is kept both ways rather than either side picked.
    public static func chooseBase(file: DocumentModel, base: DocumentModel?, next: DocumentModel?) -> DocumentModel? {
        let f = shared(normalized(file))
        if let next, shared(normalized(next)) == f { return next }
        if let base, shared(normalized(base)) == f { return base }
        return next == nil ? base : nil
    }

    // MARK: The base, kept beside the replica

    /// What the session last knew was in the file, as kept in the container: the tab
    /// order, canvases and theme (assets aren't needed to merge).
    public static func encodeBase(_ d: DocumentModel) -> Data {
        let ids = d.canvases.keys.sorted { $0.rawValue < $1.rawValue }
        let o: JSONValue = .object([
            "format": .string("opennexus-session-file"), "version": .number(1),
            "order": .array(d.canvasOrder.map { .string($0.rawValue) }),
            "canvases": .array(ids.compactMap { d.canvases[$0]?.json }), "theme": d.theme,
        ])
        return Data(CanonicalJSON.compact(o).utf8)
    }

    public static func decodeBase(_ data: Data) -> DocumentModel? {
        guard let o = try? CanonicalJSON.parse(data).objectValue, o["format"] == .string("opennexus-session-file"),
            case .array(let cs)? = o["canvases"], case .array(let order)? = o["order"]
        else { return nil }
        var canvases: [Canvas] = []
        for (i, c) in cs.enumerated() {
            guard let canvas = try? Canvas(json: c, path: "canvases[\(i)]") else { return nil }
            canvases.append(canvas)
        }
        var d = DocumentModel(canvases: canvases, theme: o["theme"] ?? .object([:]))
        d.canvasOrder = order.compactMap { $0.stringValue.map(CanvasID.init(rawValue:)) }
        return d
    }
}
