import Foundation
import NexusCore
import NexusKeys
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
/// that can be done, which brings a folded copy canvas back (D782), and the editor opens again with
/// the caret where it was. Otherwise a card shows it, to copy, and what the card still holds when the
/// window goes becomes a topic (D882).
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
        guard var e = edit, !Self.hasPlace(.edit(e), in: store.canvas(canvasID)) else { return false }
        e.caret = editorSelection
        edit = nil
        mode = .select
        slash = nil
        // An empty patch is another document in this one's place (Revert To Saved, locking): what
        // was typed belonged to the one that's gone.
        if e.typed, !patch.isEmpty {
            let (id, lost) = (canvasID, e)
            store.afterChange { [weak self] in self?.keep(.edit(lost), from: id) }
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
        typedCount += 1
    }

    /// Typing a marker's description in the legend's popover.
    func typeLegend(_ text: String, for marker: String, canvas: CanvasID) {
        var typed: [String: String] = [:]
        if case .legend(canvas, let t)? = popoverDraft { typed = t } else { savePopoverDraft() }
        typed[marker] = text
        popoverDraft = .legend(canvas, typed)
        typedCount += 1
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

    /// While the card shows, letters typed on the canvas do nothing: they'd be the rest of the text
    /// it holds, and would replace the selected topic's. So do Delete, Tab and the other plain keys.
    /// Return copies the text, as the card's button does, and shortcuts with ⌘ or ⌃ work.
    func handleKeptTextKey(_ chord: KeyChord) -> KeyResult {
        if chord.modifiers.isEmpty, chord.key == .return {
            copyKeptTexts()
            return .handled
        }
        guard chord.modifiers.isDisjoint(with: [.command, .control]) else {
            return command(for: chord).map { perform($0) } == true ? .handled : .ignored
        }
        return .handled
    }

    // MARK: Closing and locking

    /// Everything typed and not yet in the document goes in: the topic being typed in, a popover's
    /// text, and what a card still shows, which becomes a topic under the central topic of the canvas
    /// in view. Before the document closes, locks, or leaves the screen.
    public func keepTypedText() {
        if mode == .edit { commitEdit() }
        savePopoverDraft()
        // Someone who may only watch can't add a topic, and a locked document takes none.
        guard !keptTexts.isEmpty, !store.fileSeal.isWithheld, store.collab?.allowsEdits != false else { return }
        let texts = keptTexts
        let point = defaultFloatingPoint()
        let added: Void? = perform("Typing") { e in
            for text in texts {
                do { try e.addChild(of: e.canvas.root, text: text) } catch {
                    _ = e.addFloating(at: CanvasPoint(x: point.x, y: point.y), text: text)
                }
            }
        }
        guard added != nil else { return }
        keptTexts = []
        showToast(Loc.t("Your text was added as a new topic"))
    }

    /// Another document took this one's place: the locked one's placeholder, or what it held once
    /// it's unlocked. Nothing that was typed shows on a locked window. What isn't in the document by
    /// then stays in memory, never on disk, until a password opens it again: a plain file read in an
    /// encrypted one's place (D877) doesn't get the text either.
    func hideOrShowTexts() {
        let sealed = isEncrypted
        if store.fileSeal.isWithheld || textsAreSecret && !sealed {
            hiddenTexts += keptTexts
            keptTexts = []
        } else if sealed, !hiddenTexts.isEmpty {
            keptTexts += hiddenTexts
            hiddenTexts = []
            textsAreSecret = true
        }
        guard store.fileSeal.isWithheld else { return }
        if let d = popoverDraft {
            hiddenTexts.append(Self.text(.draft(d)))
            popoverDraft = nil
        }
        if let e = edit {
            if e.typed { hiddenTexts.append(Self.text(.edit(e))) }
            edit = nil
            mode = .select
            slash = nil
            onEditChange?(nil)
        }
        hiddenTexts.removeAll(where: \.isEmpty)
        onLocked?()
    }

    /// The document has a password, or is losing one that its file still has.
    private var isEncrypted: Bool { store.fileSeal.key != nil || store.fileSeal.sealingKey != nil }

    // MARK: Where it goes

    /// Commits `u` on canvas `id`, bringing the canvas back if it was folded away, or else shows
    /// the text in the card.
    private func keep(_ u: Unsaved, from id: CanvasID) {
        if let c = store.canvas(id), Self.hasPlace(u, in: c) {
            if case .edit(let e) = u { return reopen(e, on: id) }
            var e = CanvasEditor(c)
            write(u, in: &e)
            let at = id == canvasID ? selection : Selection(c.root)
            let patch = e.patch(actionName: Self.actionName(u), selectionBefore: at, selectionAfter: at)
            // Turned away because the document is read-only (OPN-297), the text isn't in it.
            if patch.isEmpty || commitOwn(patch) || store.readOnlyMessage == nil { return }
        }
        if let session = collabSession, session.editFolded(id, { self.write(u, in: &$0) }) {
            if case .edit(let e) = u { reopen(e, on: id) }
            return
        }
        let text = Self.text(u)
        guard !text.isEmpty else { return }
        if keptTexts.isEmpty { textsAreSecret = false }
        if isEncrypted { textsAreSecret = true }
        keptTexts.append(text)
    }

    /// The place a person was typing in is there again, and so are they: the editor opens with the
    /// text as it was, unfinished word and all, and the caret where it was, so the next letter
    /// continues it (D882).
    private func reopen(_ e: EditSession, on id: CanvasID) {
        if id != canvasID { switchCanvas(to: id) }
        if canvas.nodes[e.node] != nil { selection = Selection(e.node) }
        selectedElement = e.element
        edit = e
        mode = .edit
        rebuildScene()
        onSceneChange?(false)
        onEditChange?(edit)
        // Only for this opening: the editor says where the caret goes from here.
        edit?.caret = nil
    }

    static func hasPlace(_ u: Unsaved, in canvas: NexusCore.Canvas?) -> Bool {
        // One whose type didn't load isn't drawn, and its read-only document would refuse what's
        // typed (OPN-297).
        guard let canvas, DiagramKit.failure(canvas.type) == nil else { return false }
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
            if case .relationship(let id)? = s.element, let found = kind(named: text, by: id, in: e.canvas) {
                return Self.setKind(id, found.kind, label: found.label, dash: found.dash, in: &e)
            }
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
