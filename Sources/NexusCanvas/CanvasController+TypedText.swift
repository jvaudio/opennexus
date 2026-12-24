import Foundation
import NexusCore
import NexusScene
import SwiftUI

/// What's typed in a popover and not yet in the document, with the canvas it was opened on.
/// `CanvasController` holds it, not only the popover, so it can be saved while the popover is
/// still open: the system can discard an iPad window without closing it.
enum PopoverDraft: Equatable, Sendable {
    case note(CanvasID, NodeID, String)
    /// Descriptions typed so far, by marker.
    case legend(CanvasID, [String: String])

    var canvas: CanvasID {
        switch self {
        case .note(let c, _, _), .legend(let c, _): c
        }
    }
}

/// Text a person is typing is never dropped (OPN-382). When someone else's change, an undo or the
/// file takes away the topic or the canvas it was being typed in, it's committed all the same where
/// that can be done, which brings a folded copy canvas back (D782). Otherwise a card shows it, to
/// copy.
extension CanvasController {
    /// Text not in the document yet, and what it belongs to.
    enum Unsaved {
        case edit(EditSession)
        case draft(PopoverDraft)
    }

    /// Before the view follows `patch`: ends the editor if its topic or canvas is gone. The text
    /// itself waits until the change is whole, since a later patch of it can put the place back.
    /// True when the editor was ended, so the views have to hear.
    func endEditingWithoutAPlace(_ patch: Patch) -> Bool {
        guard let e = edit, !Self.hasPlace(.edit(e), in: store.canvas(canvasID)) else { return false }
        edit = nil
        mode = .select
        slash = nil
        // An empty patch is another document in this one's place (Revert To Saved, locking): what
        // was typed belonged to the one that's gone.
        if e.typed, !patch.isEmpty {
            let id = canvasID
            store.afterChange { [weak self] in self?.keep(.edit(e), from: id) }
        }
        return true
    }

    /// The popover's text goes into the document. Each popover calls this as it goes away, and
    /// `TypedText.keep` before a document closes or the app leaves the screen.
    public func savePopoverDraft() {
        guard let d = popoverDraft else { return }
        popoverDraft = nil
        keep(.draft(d), from: d.canvas)
    }

    /// Typing in the note's popover.
    func typeNote(_ text: String, on node: NodeID, canvas: CanvasID) {
        if case .note(canvas, node, _)? = popoverDraft {} else { savePopoverDraft() }
        popoverDraft = .note(canvas, node, text)
    }

    /// Typing a marker's description in the legend's popover.
    func typeLegend(_ text: String, for marker: String, canvas: CanvasID) {
        var typed: [String: String] = [:]
        if case .legend(canvas, let t)? = popoverDraft { typed = t } else { savePopoverDraft() }
        typed[marker] = text
        popoverDraft = .legend(canvas, typed)
    }

    public func closeKeptTexts() {
        keptTexts = []
        onRestoreFocus?()
    }

    public func copyKeptTexts() {
        pasteboard.clearContents()
        pasteboard.setString(keptTexts.joined(separator: "\n\n"), forType: .string)
        closeKeptTexts()
        showToast(Loc.t("Copied your text"))
    }

    // MARK: Where it goes

    /// Commits `u` on canvas `id`, bringing the canvas back if it was folded away, or else shows
    /// the text in the card.
    private func keep(_ u: Unsaved, from id: CanvasID) {
        if let c = store.canvas(id), Self.hasPlace(u, in: c) {
            var e = CanvasEditor(c)
            write(u, in: &e)
            let at = id == canvasID ? selection : Selection(c.root)
            let patch = e.patch(actionName: Self.actionName(u), selectionBefore: at, selectionAfter: at)
            if !patch.isEmpty { store.commit(patch) }
            return goBack(u, to: id)
        }
        if let session = collabSession, session.editFolded(id, { self.write(u, in: &$0) }) {
            return goBack(u, to: id)
        }
        let text = Self.text(u)
        if !text.isEmpty { keptTexts.append(text) }
    }

    /// The canvas a person was typing on is there again, and so are they.
    private func goBack(_ u: Unsaved, to id: CanvasID) {
        guard case .edit(let e) = u, id != canvasID else { return }
        switchCanvas(to: id)
        select(e.node)
    }

    static func hasPlace(_ u: Unsaved, in canvas: NexusCore.Canvas?) -> Bool {
        guard let canvas else { return false }
        switch u {
        case .draft(.legend): return true
        case .draft(.note(_, let node, _)): return canvas.nodes[node] != nil
        case .edit(let e):
            switch e.element {
            case .relationship(let r)? where r.hasPrefix("t:"):
                return canvas.nodes[NodeID(String(r.dropFirst(2)))] != nil
            case .relationship(let r)?: return canvas.relationships.contains { $0.id == r }
            case .boundary(let b)?: return canvas.boundaries.contains { $0.id == b }
            case .zone(let z)?: return canvas.zones.contains { $0.id == z }
            default: return canvas.nodes[e.node] != nil
            }
        }
    }

    private static func actionName(_ u: Unsaved) -> String {
        switch u {
        case .edit(let e): e.element.flatMap { elementTextAction($0) } ?? "Typing"
        case .draft(.note): Loc.t("Note")
        case .draft(.legend): Loc.t("Legend Description")
        }
    }

    /// Writes the text where it was being typed, as committing it there does.
    private func write(_ u: Unsaved, in e: inout CanvasEditor) {
        switch u {
        case .edit(let s):
            let text = Self.text(u)
            if let element = s.element { return Self.setElementText(element, text, in: &e) }
            guard !text.isEmpty else { return }
            let marks = s.marks.filter { !$0.isPlain && $0.length > 0 && $0.start + $0.length <= text.utf16.count }
            e.setText(s.node, umlAutoFormat ? Self.formatUMLMember(text) : text)
            e.update(s.node) { $0.marks = marks }
        case .draft(.note(_, let node, let text)):
            e.update(node) { $0.note = text.isEmpty ? nil : Note(text: text) }
        case .draft(.legend(_, let typed)):
            let described = e.canvas.legend?.markers ?? [:]
            let changes = typed.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.value != described[$0.key] ?? "" }
            guard !changes.isEmpty else { return }
            e.updateMeta { c in
                var l = c.legend ?? Legend()
                for (marker, text) in changes { l.markers[marker] = text.isEmpty ? nil : text }
                c.legend = l
            }
        }
    }

    private static func text(_ u: Unsaved) -> String {
        switch u {
        case .edit(let e): e.text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .draft(.note(_, _, let text)): text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .draft(.legend(_, let typed)):
            typed.sorted { $0.key < $1.key }.map { $0.value.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }
}

extension CollabSession {
    /// Text still being typed on a copy canvas when it was folded away (`Replica.editFolded`).
    /// False when it wasn't folded, or this window can't edit the session now.
    func editFolded(_ canvas: CanvasID, _ edit: (inout CanvasEditor) throws -> Void) -> Bool {
        guard pending == nil, !locked, client.editFolded(canvas, edit) else { return false }
        scheduleView()
        return true
    }
}

/// Text that lost its place while it was being typed, to copy.
struct KeptTextView: View {
    var controller: CanvasController

    var body: some View {
        if !controller.keptTexts.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Your text was kept").font(.chrome(18, weight: .semibold)).padding(18)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Text("The place you were typing in was removed. Copy your text to use it somewhere else.")
                        .font(.chrome(13)).foregroundStyle(.chromeSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        Text(verbatim: controller.keptTexts.joined(separator: "\n\n"))
                            .font(.chrome(14)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                    .accessibilityLabel(Loc.t("Your text"))
                }
                .padding(20)
                Divider()
                HStack {
                    Spacer()
                    // No Esc here: it's how typing ends, so it could be on its way when the card appears,
                    // and would throw the text away. Return at worst copies it.
                    Button("Close") { controller.closeKeptTexts() }.buttonStyle(FileButtonStyle())
                    Button("Copy") { controller.copyKeptTexts() }
                        .buttonStyle(FileButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                }
                .padding(16)
            }
            .fixedWidth(500)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.windowBackground))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.separator))
            .shadow(color: .black.opacity(0.18), radius: 30, y: 12)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Your text was kept")
        }
    }
}
