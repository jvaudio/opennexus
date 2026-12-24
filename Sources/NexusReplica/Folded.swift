import CryptoKit
import Foundation
import NexusCore
import NexusFormat

/// Copy canvases folded into a newer one (D782). The device that folds one can't know what
/// someone offline has written on it, and an edit to a canvas that isn't placed is kept in the
/// state but shown nowhere. So a folded canvas is marked, in its own settings, with the canvas
/// that took its place and a digest of what it held. Wherever an edit and the mark meet, on
/// either device and in either order, the digest no longer fits, and the canvas is placed
/// again as it is now. The mark is an ordinary register, so neither the ops nor the relay's
/// protocol changes, and a canvas removed any other way has none and stays removed.
extension Replica {
    /// The setting that holds the mark. It's never part of the document (`buildMeta`).
    static let foldedKey = "folded"

    struct Folded: Equatable {
        /// The canvas that took its place.
        var into: CanvasID
        /// What it held, as `digest` says it.
        var held: String
    }

    func folded(_ c: CanvasID) -> Folded? {
        guard let o = state.canvases[c]?.meta[Self.foldedKey]?.value?.objectValue,
            let into = o["into"]?.stringValue, let held = o["held"]?.stringValue
        else { return nil }
        return Folded(into: CanvasID(into), held: held)
    }

    /// Every canvas marked now.
    func foldedCanvases() -> [CanvasID: Folded] {
        var out: [CanvasID: Folded] = [:]
        for c in state.canvases.keys { out[c] = folded(c) }
        return out
    }

    /// What the canvas holds in the state, whether it's placed or not.
    func digest(_ c: CanvasID) -> String {
        guard let canvas = buildCanvas(c, cache: nil, rebuild: []) else { return "" }
        let hash = SHA256.hash(data: Data(CanonicalJSON.compact(canvas.json).utf8))
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    /// Marks canvases a local edit has just removed: each one's id, with that of the canvas its
    /// content was folded into. Part of the edit, so undoing it takes the mark away.
    mutating func markFolded(_ canvases: [CanvasID: CanvasID], _ group: inout Group) {
        for (c, into) in canvases.sorted(by: { $0.key < $1.key }) where state.canvasPlaces[c]?.position == nil {
            let mark: JSONValue = .object(["into": .string(into.rawValue), "held": .string(digest(c))])
            emit(.set(.canvas(c, Self.foldedKey), mark), &group)
        }
    }

    /// After ops arrived: the folded canvases that hold something they didn't when they were
    /// folded. `placing`: they're placed again, beside the canvas that took their place, and the
    /// ops for that are returned to be sent (not from a participant who may only watch).
    /// `before`: the marks before the ops, so one that someone else has brought back in the same
    /// ops is known too.
    mutating func bringBack(before: [CanvasID: Folded], placing: Bool) -> (canvases: [CanvasID], ops: [Op]) {
        var back: [CanvasID] = []
        var group = Group(canvas: doc.canvasOrder.first ?? "c1", actionName: "")
        for c in state.dirty.structure.union(state.dirty.nodes.keys).sorted() {
            let mark = folded(c)
            let placed = state.canvasPlaces[c]?.position != nil
            if let mark, !placed {
                guard placing, digest(c) != mark.held else { continue }
                let key = position(beside: mark.into)
                emit(.place(.canvas(c), key), &group)
                emit(.set(.canvas(c, Self.foldedKey), nil), &group)
                back.append(c)
            } else if mark != nil, placed, placing {
                // Placed by something else (its tab moved, offline): it isn't folded any more.
                emit(.set(.canvas(c, Self.foldedKey), nil), &group)
            } else if mark == nil, placed, let was = before[c], digest(c) != was.held {
                back.append(c)
            }
        }
        return (back, group.ops.map(\.op))
    }

    /// An edit that was still being typed when its copy canvas was folded away (OPN-382), made on
    /// what the state holds of the canvas. It then holds something it didn't when it was folded,
    /// so it's placed again, here and wherever the ops arrive, as for an edit that comes late.
    /// Like that one, it isn't an undo step. Nil when the canvas wasn't folded, or nothing changed.
    mutating func editFolded(_ c: CanvasID, _ edit: (inout CanvasEditor) throws -> Void) -> Changes? {
        guard false, let mark = folded(c), state.canvasPlaces[c]?.position == nil,
            let before = buildCanvas(c, cache: nil, rebuild: [])
        else { return nil }
        var editor = CanvasEditor(before)
        do { try edit(&editor) } catch { return nil }
        guard editor.canvas != before else { return nil }
        var group = Group(canvas: c, actionName: "")
        diffCanvas(c, before: before, after: editor.canvas, nodes: nil, meta: true, &group)
        emit(.place(.canvas(c), position(beside: mark.into)), &group)
        // `diffCanvas` clears the mark with the settings, as it isn't one of the canvas's.
        if folded(c) != nil { emit(.set(.canvas(c, Self.foldedKey), nil), &group) }
        var out = materialize()
        out.back = [c]
        out.ops = group.ops.map(\.op)
        return out
    }

    /// A place in the tab order right after `canvas`, or after the one that took its place in
    /// turn; at the end when neither is there.
    private mutating func position(beside canvas: CanvasID) -> String {
        var target = canvas
        var seen: Set<CanvasID> = []
        while state.canvasPlaces[target]?.position == nil, seen.insert(target).inserted, let next = folded(target) {
            target = next.into
        }
        let order = presentCanvases()
        let at = order.firstIndex(of: target) ?? order.count - 1
        let left = order.indices.contains(at) ? state.canvasPlaces[order[at]]?.position : nil
        let right = order.indices.contains(at + 1) ? state.canvasPlaces[order[at + 1]]?.position : nil
        return Position.between(left, right, stamp: clock.tick())
    }
}
