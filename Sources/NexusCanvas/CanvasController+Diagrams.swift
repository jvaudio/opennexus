import CoreGraphics
import Foundation
import NexusCore
import NexusKeys
import NexusLayout
import NexusScene
import NexusTheme

// MARK: Slash menu

public enum SlashAction: Equatable, Sendable {
    case nodeType(NodeType)
    case textFormat(String)
    /// `/chem`: an equation holding `\ce{}`, the caret inside it (M48).
    case chemistry
    case todo, note, link, image, audio, sticker, label
    case boundary, summary, callout, zone
    /// A boundary with a meaning (`Boundary.meaning`), its title opened: a network's subnet or
    /// security zone (OPN-142), a C4 diagram's system boundary (OPN-141).
    case boundaryOf(meaning: String)

    /// Whether it makes something around or beside the topic, which can't be done while the topic's
    /// name is being edited (D883).
    var isElement: Bool {
        switch self {
        case .boundary, .boundaryOf, .summary, .callout, .zone: true
        default: false
        }
    }
}

public struct SlashItem: Identifiable, Equatable, Sendable {
    public var id: String { slug }
    public var title: String
    public var slug: String
    public var section: String
    /// An icon id from the technical set, or a short glyph.
    public var icon: String?
    public var glyph: String
    public var action: SlashAction
}

public struct SlashState: Equatable, Sendable {
    public var node: NodeID
    public var query: String
    public var highlighted: Int = 0
    /// Opened by typing `/` at the start of an empty topic (vs. `/` in Select mode).
    public var inEditor: Bool
}

extension DiagramChrome.BoundaryKind {
    /// Its name in the slash menu.
    var title: String {
        switch self {
        case .subnet: Loc.t("Subnet")
        case .zone: Loc.t("Zone")
        case .enterprise: Loc.t("Enterprise boundary")
        case .system: Loc.t("System boundary")
        case .container: Loc.t("Container boundary")
        }
    }

    /// Its name beside the others in the format panel, under "Meaning".
    var name: String {
        switch self {
        case .subnet: Loc.t("Subnet")
        case .zone: Loc.t("Zone")
        case .enterprise: Loc.t("Enterprise")
        case .system: Loc.t("System")
        case .container: Loc.t("Container")
        }
    }
}

// MARK: Convert

public struct ConvertState: Equatable, Sendable {
    public enum Step: Sendable { case pick, confirm }
    public var step: Step = .pick
    public var filter = ""
    public var highlighted: DiagramType
    /// "Confirm node types": first-level branches and their (suggested or chosen) types.
    public var rows: [NodeID] = []
    public var proposals: [NodeID: NodeType] = [:]
    public var suggested: Set<NodeID> = []
    public var confirmIndex = 0
}

extension CanvasController {
    // MARK: Slash

    func slashItems() -> [SlashItem] {
        var out: [SlashItem] = []
        let type = canvas.type
        for info in DiagramCatalog.nodeTypes(for: type) {
            out.append(
                SlashItem(
                    title: Loc.t(info.name), slug: info.slug, section: Loc.t(type.displayName), icon: info.icon,
                    glyph: String(info.name.prefix(1)), action: .nodeType(info.id)))
        }
        // The type's own boundaries. `/zone` is a network's security zone, so the free-standing
        // Zone below isn't offered under the same slug; its command (⌥⌘Z) still adds one.
        let boundaries = diagramChrome.boundaryKinds
        for kind in boundaries {
            out.append(
                SlashItem(
                    title: kind.title, slug: kind.slug, section: Loc.t(type.displayName), icon: nil, glyph: "▢",
                    action: .boundaryOf(meaning: kind.rawValue)))
        }
        // The icon slugs work everywhere (artboard 13: /client, /db …); a type whose own kinds
        // are the icons (architecture) has listed them all above.
        for info in DiagramCatalog.icons where !out.contains(where: { $0.slug == info.slug }) {
            out.append(
                SlashItem(
                    title: Loc.t(info.name), slug: info.slug, section: Loc.t("Icons"), icon: info.icon, glyph: "",
                    action: .nodeType(info.id)))
        }
        let content: [(String, String, String, SlashAction)] = [
            (Loc.t("Equation"), "math", "∑", .textFormat("math")),
            (Loc.t("Chemistry"), "chem", "⚗", .chemistry),
            (Loc.t("Code block"), "code", "{}", .textFormat("code")),
            (Loc.t("Plain text"), "text", "T", .textFormat("plain")), ("To-do", "todo", "☐", .todo),
            (Loc.t("Note"), "note", "≡", .note), (Loc.t("Link"), "link", "↗", .link),
            (Loc.t("Image"), "image", "▣", .image),
            (Loc.t("Audio note"), "audio", "♪", .audio), (Loc.t("Sticker"), "sticker", "☺", .sticker),
            (Loc.t("Label"), "label", "#", .label),
            (Loc.t("Boundary"), "boundary", "▢", .boundary), (Loc.t("Summary"), "summary", "}", .summary),
            (Loc.t("Callout"), "callout", "💬", .callout), (Loc.t("Zone"), "zone", "▭", .zone),
        ]
        for (title, slug, glyph, action) in content
        where !boundaries.contains(where: { $0.slug == slug }) {
            out.append(
                SlashItem(title: title, slug: slug, section: Loc.t("Insert"), icon: nil, glyph: glyph, action: action))
        }
        // On a mind map the menu opens on artboard 17's short list (process, database,
        // actor, decision, note, code, equation) rather than 32 icons, so the content items
        // show without typing.
        if !DiagramCatalog.isTechnical(type) {
            let lead = ["process", "db", "actor", "decision", "note", "code", "math"]
            let first = lead.compactMap { slug in out.first { $0.slug == slug } }
            out = first + out.filter { !lead.contains($0.slug) }
        }
        return slash?.inEditor == true ? out.filter { !$0.action.isElement } : out
    }

    /// Items matching the query: slug prefix first, then title words, then anywhere.
    public var slashResults: [SlashItem] {
        guard let q = slash?.query.lowercased(), !q.isEmpty else { return slashItems() }
        let items = slashItems()
        let prefix = items.filter { $0.slug.hasPrefix(q) }
        let words = items.filter { i in
            !prefix.contains(i) && i.title.lowercased().split(separator: " ").contains { $0.hasPrefix(q) }
        }
        let rest = items.filter { i in
            !prefix.contains(i) && !words.contains(i) && (i.slug.contains(q) || i.title.lowercased().contains(q))
        }
        return prefix + words + rest
    }

    /// `/` in Select mode.
    public func openSlash() {
        selectedElement = nil
        slash = SlashState(node: selection.primary, query: "", inEditor: false)
    }

    public func closeSlash() { slash = nil }

    /// Typing `/…` at the start of an empty topic opens (and filters) the menu.
    func updateSlashFromEditor(_ text: String) {
        guard let e = edit, e.element == nil, slashOnEmptyNode else {
            if slash?.inEditor == true { slash = nil }
            return
        }
        if text.hasPrefix("/"), !text.contains(" "), !text.contains("\n"),
            (canvas.nodes[e.node]?.text.isEmpty ?? true)
                || slash != nil || e.pendingInput == "/" || text.count <= 1
        {
            let q = String(text.dropFirst())
            if slash == nil {
                slash = SlashState(node: e.node, query: q, inEditor: true)
            } else if slash?.query != q {
                slash?.query = q
                slash?.highlighted = 0
            }
        } else if slash?.inEditor == true {
            slash = nil
        }
    }

    func handleSlashKey(_ chord: KeyChord, characters: String?) -> Bool {
        let results = slashResults
        switch chord.key {
        case .escape:
            slash = nil
            return true
        case .up:
            slash?.highlighted = max(0, (slash?.highlighted ?? 0) - 1)
            return true
        case .down:
            slash?.highlighted = min(max(results.count - 1, 0), (slash?.highlighted ?? 0) + 1)
            return true
        case .return, .tab:
            let i = slash?.highlighted ?? 0
            if i < results.count { applySlash(results[i]) } else { slash = nil }
            return true
        case .delete:
            if slash?.inEditor == false {
                if slash?.query.isEmpty ?? true { slash = nil } else { slash?.query.removeLast() }
                slash?.highlighted = 0
            }
            return slash?.inEditor == false
        default:
            guard slash?.inEditor == false, chord.modifiers.subtracting(.shift).isEmpty, let c = characters,
                !c.isEmpty, c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
            else { return slash?.inEditor == false }
            slash?.query += c
            slash?.highlighted = 0
            return true
        }
    }

    /// Keys the editor routes here while the slash menu is open over it.
    public func handleEditorSlashKey(_ chord: KeyChord) -> Bool {
        guard slash?.inEditor == true else { return false }
        switch chord.key {
        case .escape, .up, .down, .return, .tab: return handleSlashKey(chord, characters: nil)
        default: return false
        }
    }

    public func applySlash(_ item: SlashItem) {
        guard let s = slash else { return }
        let id = s.node
        slash = nil
        if s.inEditor {
            // Drop the typed `/query`; the topic keeps editing.
            edit?.text = ""
            onEditorReplaceText?("")
        }
        switch item.action {
        case .nodeType(let t):
            perform(Loc.t("Node Type")) { $0.update(id) { $0.nodeType = t } }
        case .textFormat(let f):
            perform(f == "math" ? Loc.t("Equation") : f == "code" ? Loc.t("Code Block") : Loc.t("Plain Text")) {
                $0.update(id) { $0.textFormat = f == "plain" ? nil : f }
            }
        case .chemistry:
            let typed = s.inEditor ? "" : canvas.nodes[id]?.text ?? ""
            let text = "\\ce{\(typed)}"
            perform(Loc.t("Chemistry")) {
                $0.update(id) {
                    $0.textFormat = "math"
                    $0.text = text
                }
            }
            if s.inEditor {
                edit?.text = text
                onEditorReplaceText?(text)
            } else {
                beginEditing(id)
            }
            onEditorCaret?((text as NSString).length - 1)
        case .todo: perform("To-do") { $0.update(id) { $0.todo = $0.todo == nil ? Todo(done: false) : nil } }
        case .note: onRequest?(.note(id))
        case .link: onRequest?(.link(id))
        case .image: onRequest?(.image(id))
        case .audio: onRequest?(.audio(id))
        case .sticker: onRequest?(.stickers(id))
        case .label: onRequest?(.labels(id))
        // Offered in Select mode only.
        case .boundary: if mode == .select { addBoundary() }
        case .summary: if mode == .select { addSummary() }
        case .callout: if mode == .select { addCallout() }
        case .zone: if mode == .select { addZone() }
        case .boundaryOf(let meaning): if mode == .select { addBoundary(meaning: meaning) }
        }
        rebuildScene()
        onSceneChange?(true)
    }

    // MARK: Convert (⌥⌘T)

    /// The eight tiles on artboard 10, numbered 1–8: each type's `convert` tile, in its order.
    public static var featuredTypes: [DiagramType] { convertTiles(.featured) }
    /// The tiles under them.
    public static var moreTypes: [DiagramType] { convertTiles(.more) }

    /// The featured tile a digit key chooses: the one whose `convert.order` is the digit, so
    /// a tile keeps its number when another type is missing.
    static func featuredType(
        number n: Int, among descriptors: [DiagramDescriptor] = DiagramDescriptor.all
    ) -> DiagramType? {
        descriptors.first { $0.convert.tile == .featured && $0.convert.order == n }?.type
    }

    static func convertTiles(
        _ tile: DiagramTypePackage.Convert.Tile, of descriptors: [DiagramDescriptor] = DiagramDescriptor.all
    ) -> [DiagramType] {
        descriptors.filter { $0.convert.tile == tile }
            .sorted { ($0.convert.order ?? 0, $0.order) < ($1.convert.order ?? 0, $1.order) }
            .map(\.type)
    }

    public var convertResults: [DiagramType] {
        let all = Self.featuredTypes + Self.moreTypes
        guard let f = convert?.filter.lowercased(), !f.isEmpty else { return all }
        return all.filter { $0.displayName.lowercased().contains(f) || $0.rawValue.lowercased().contains(f) }
    }

    public func openConvert() {
        if mode == .edit { commitEdit() }
        if mode == .connect { cancelConnect() }
        slash = nil
        let current = canvas.type
        let first = Self.featuredTypes.first { $0 != current } ?? .mindmap
        convert = ConvertState(highlighted: first)
    }

    public func closeConvert() { convert = nil }

    func handleConvertKey(_ chord: KeyChord, characters: String?) -> Bool {
        guard var s = convert else { return false }
        if s.step == .confirm {
            switch chord.key {
            case .escape: s.step = .pick
            case .up: s.confirmIndex = max(0, s.confirmIndex - 1)
            case .down: s.confirmIndex = min(max(s.rows.count - 1, 0), s.confirmIndex + 1)
            case .left, .right:
                if s.confirmIndex < s.rows.count {
                    let row = s.rows[s.confirmIndex]
                    let options = DiagramCatalog.nodeTypes(for: s.highlighted).map(\.id)
                    let cur = options.firstIndex(of: s.proposals[row] ?? options[0]) ?? 0
                    let next = (cur + (chord.key == .left ? options.count - 1 : 1)) % max(options.count, 1)
                    s.proposals[row] = options[next]
                    s.suggested.remove(row)
                }
            case .return:
                convert = nil
                performConvert(s.highlighted, nodeTypes: s.proposals)
                return true
            default: return true
            }
            convert = s
            return true
        }
        let results = convertResults
        let i = results.firstIndex(of: s.highlighted) ?? 0
        switch chord.key {
        case .escape:
            convert = nil
            return true
        case .left: s.highlighted = results[max(0, i - 1)]
        case .right: s.highlighted = results[min(results.count - 1, i + 1)]
        case .up: s.highlighted = results[max(0, i - 4)]
        case .down: s.highlighted = results[min(results.count - 1, i + 4)]
        case .return:
            chooseConvertType(s.highlighted)
            return true
        case .delete:
            if !s.filter.isEmpty { s.filter.removeLast() }
        default:
            guard chord.modifiers.subtracting(.shift).isEmpty, let c = characters, !c.isEmpty,
                c.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
            else { return true }
            if s.filter.isEmpty, let n = Int(c), let t = Self.featuredType(number: n) {
                convert = s
                chooseConvertType(t)
                return true
            }
            s.filter += c
            if let first = Self.filtered(s.filter).first { s.highlighted = first }
        }
        convert = s
        return true
    }

    static func filtered(_ f: String) -> [DiagramType] {
        let all = featuredTypes + moreTypes
        let q = f.lowercased()
        return q.isEmpty ? all : all.filter { $0.displayName.lowercased().contains(q) }
    }

    /// ↩ on a tile: hierarchy types convert now; technical ones confirm node types first.
    public func chooseConvertType(_ t: DiagramType) {
        guard var s = convert else { return }
        s.highlighted = t
        if DiagramCatalog.asksForNodeTypes(t) {
            let rows = canvas.nodes[canvas.root]?.children ?? []
            s.rows = rows
            s.proposals = [:]
            s.suggested = []
            for r in rows {
                guard let n = canvas.nodes[r] else { continue }
                if let existing = n.nodeType, DiagramCatalog.nodeTypes(for: t).contains(where: { $0.id == existing }) {
                    s.proposals[r] = existing
                } else {
                    s.proposals[r] = NodeTypeSuggester.suggest(n.text, for: t)
                    s.suggested.insert(r)
                }
            }
            s.confirmIndex = 0
            s.step = .confirm
            convert = s
            return
        }
        convert = nil
        performConvert(t, nodeTypes: [:])
    }

    public func setConvertProposal(_ row: NodeID, _ t: NodeType) {
        convert?.proposals[row] = t
        convert?.suggested.remove(row)
    }

    /// One undoable step; the view morphs over 600 ms (artboard 10).
    public func performConvert(_ t: DiagramType, nodeTypes: [NodeID: NodeType]) {
        morphSerial += 1
        perform(Loc.f("Convert to %@", Loc.t(t.displayName))) { $0.convert(to: t, nodeTypes: nodeTypes) }
        showToast(Loc.f("Converted to %@ · ⌘Z returns", Loc.t(t.displayName)))
        onReveal?(selection.primary)
    }

    /// The canvas as it would look after converting (live previews).
    public func previewScene(for t: DiagramType) -> Scene {
        var editor = CanvasEditor(canvas)
        var types: [NodeID: NodeType] = [:]
        if DiagramCatalog.asksForNodeTypes(t) {
            for r in canvas.nodes[canvas.root]?.children ?? [] where canvas.nodes[r]?.nodeType == nil {
                types[r] = NodeTypeSuggester.suggest(canvas.nodes[r]?.text ?? "", for: t)
            }
        }
        editor.convert(to: t, nodeTypes: types)
        return builder.build(editor.canvas, env: styleEnvironment)
    }

    // MARK: Technical keys

    /// Tab on technical canvases. Returns true when handled.
    func techAddChild() -> Bool {
        let id = selection.primary
        let c = canvas
        let chrome = DiagramChrome.of(c.type)
        let lanes = DiagramDescriptor[c.type].lanes != nil
        if chrome.branches {
            guard DiagramCatalog.effectiveType(id, in: c) == .decision else { return false }
            // A decision's branches open their edge label pre-filled: "Yes", then "No".
            let count = c.nodes[id]?.children.count ?? 0
            let label = count == 0 ? "Yes" : count == 1 ? "No" : ""
            guard
                let child = perform(
                    Loc.t("Add Branch"), selectionAfter: { Selection($0) },
                    { e -> NodeID in
                        let n = try e.addChild(of: id)
                        e.update(n) {
                            $0.edgeLabel = label.isEmpty ? nil : label
                            if lanes { $0.lane = c.nodes[id]?.lane }
                        }
                        return n
                    })
            else { return true }
            if label.isEmpty {
                beginEditing(child, selectAll: true)
            } else {
                selection = Selection(child)
                beginEditingElement(.relationship(FlowGraph.treeFlowID(child)))
                edit?.then = child
                onEditChange?(edit)
            }
            return true
        }
        if chrome.messages {
            guard c.parent(of: id) == c.root else { return false }
            addMessage(from: id, after: nil)
            return true
        }
        return addNextMember() || addTransition()
    }

    /// Tab on a state (`DiagramChrome.transitions`, OPN-140): a new state and the transition to
    /// it, one undo step, with the transition's label open (`event [guard] / action`) and the
    /// state's name after it. On a network, the same with a device and its link (OPN-142), and on
    /// a C4 diagram with an element and its relationship (OPN-141). False on the title, whose Tab
    /// adds a state on its own.
    func addTransition() -> Bool {
        let id = selection.primary
        let c = canvas
        guard diagramChrome.transitions, id != c.root, let node = c.nodes[id], [.topic, .floating].contains(node.kind),
            let kind = drawnRelationshipKinds.first
        else { return false }
        let added = perform(
            Loc.t("Add Topic"), selectionAfter: { (r: (NodeID, String)) in Selection(r.0) },
            { e -> (NodeID, String) in
                let next = try e.addChild(of: c.root)
                let transition = e.connect(id, to: next)
                e.updateRelationship(transition) { Self.draw(&$0, as: kind) }
                return (next, transition)
            })
        guard let (next, transition) = added else { return true }
        sayRefusal(of: transition)
        beginEditingElement(.relationship(transition))
        edit?.then = next
        onEditChange?(edit)
        return true
    }

    /// Tab on a member of a box of compartments (a class's attribute or method): the next
    /// member, a sibling row in the same class, not a member of the member. False elsewhere.
    func addNextMember() -> Bool {
        guard DiagramChrome.of(canvas.type).members, canvas.compartmentOwners()[selection.primary] != nil else {
            return false
        }
        addSibling(before: false)
        return true
    }

    /// ⌥↑ / ⌥↓: move a step to the lane above or below (swimlanes). In a swimlane whose
    /// lanes are columns (`swimlane.columns`, OPN-60) ⌥← / ⌥→ move it to the lane on the
    /// left or right instead (`columns`), and ⌥↑ / ⌥↓ do nothing; in rows, the reverse.
    public func moveLane(_ delta: Int, columns: Bool = false) {
        let c = canvas
        guard DiagramDescriptor[c.type].lanes != nil, !c.diagram.lanes.isEmpty,
            columns == (c.layout.structure == .swimlaneColumns)
        else { return }
        let lanes = c.diagram.lanes
        let ids = selection.nodes
        perform(Loc.t("Move to Lane")) { e in
            for id in ids {
                // Effective lane: own, else inherited.
                var cur: NodeID? = id
                var lane: String?
                while let x = cur, lane == nil {
                    lane = e.canvas.nodes[x]?.lane
                    cur = e.canvas.parent(of: x)
                }
                let i = lanes.firstIndex { $0.id == lane } ?? 0
                let j = min(max(i + delta, 0), lanes.count - 1)
                e.update(id) { $0.lane = lanes[j].id }
            }
        }
    }

    /// Architecture: an edge into a newly named node defaults to its protocol.
    func defaultProtocolLabel(for id: NodeID, text: String) -> String? {
        let c = canvas
        guard DiagramChrome.of(c.type).protocols, let n = c.nodes[id], n.edgeLabel == nil, let p = c.parent(of: id),
            p != c.root
        else { return nil }
        let t = n.nodeType ?? NodeTypeSuggester.suggest(text, for: c.type)
        return DiagramCatalog.defaultProtocol(for: t, in: c.type)
    }

    /// Suggestions under an edge label while it's edited: an architecture edge's protocols
    /// (artboard 22), or a class diagram relationship's kinds (OPN-138).
    public var protocolSuggestions: [String] {
        guard let e = edit, case .relationship(let rid)? = e.element else { return [] }
        if diagramChrome.relationshipKinds {
            guard !rid.hasPrefix("t:") else { return [] }
            let all = relationshipKinds.map { Loc.t($0.name ?? $0.id) }
            let q = e.text.lowercased().trimmingCharacters(in: .whitespaces)
            return q.isEmpty ? all : all.filter { $0.lowercased().hasPrefix(q) }
        }
        guard diagramChrome.protocols else { return [] }
        let target: NodeID? =
            rid.hasPrefix("t:")
            ? NodeID(String(rid.dropFirst(2))) : canvas.relationships.first { $0.id == rid }?.to.topic
        let t = target.flatMap { DiagramCatalog.effectiveType($0, in: canvas) }
        let all = DiagramCatalog.protocolSuggestions(for: t, in: canvas.type)
        let q = e.text.lowercased()
        return q.isEmpty ? all : all.filter { $0.lowercased().hasPrefix(q) || $0.lowercased().contains(q) }
    }

    /// The suggestions on show, five at most, with their places in `protocolSuggestions`:
    /// the window moves with ↑ ↓ so the highlighted one stays in view (a class diagram has
    /// six relationship kinds).
    public var visibleSuggestions: [(index: Int, text: String)] {
        let list = protocolSuggestions
        let size = 5
        let start = max(0, min((suggestionIndex ?? 0) - size + 1, list.count - size))
        return (start..<min(list.count, start + size)).map { ($0, list[$0]) }
    }

    /// ↑ ↓ ↩ over the protocol suggestions; returns true when handled.
    public func handleSuggestionKey(_ chord: KeyChord) -> Bool {
        let list = protocolSuggestions
        guard !list.isEmpty, chord.modifiers.isEmpty else { return false }
        switch chord.key {
        case .down:
            suggestionIndex = min(list.count - 1, (suggestionIndex ?? -1) + 1)
            return true
        case .up:
            guard let i = suggestionIndex else { return false }
            suggestionIndex = i == 0 ? nil : i - 1
            return true
        case .return:
            guard let i = suggestionIndex, i < list.count else { return false }
            suggestionIndex = nil
            edit?.text = list[i]
            suggestionPicked = true
            defer { suggestionPicked = false }
            commitEdit()
            return true
        default:
            return false
        }
    }

    // MARK: Relationship kinds

    /// The edge kinds a relationship on this canvas can be (`DiagramChrome.relationshipKinds`).
    public var relationshipKinds: [DiagramTypePackage.EdgeKind] { Self.relationshipKinds(on: canvas.type) }

    static func relationshipKinds(on type: DiagramType) -> [DiagramTypePackage.EdgeKind] {
        DiagramChrome.of(type).relationshipKinds ? DiagramDescriptor[type].kit?.edgeKinds ?? [] : []
    }

    /// The edge kinds a relationship on this canvas is drawn as, chosen or not: those above, and
    /// a state machine's transition or a network's links (`DiagramChrome.transitions`).
    var drawnRelationshipKinds: [DiagramTypePackage.EdgeKind] {
        diagramChrome.transitions ? DiagramDescriptor[canvas.type].kit?.edgeKinds ?? [] : relationshipKinds
    }

    /// Makes a new relationship one of `kind`, in the theme's colour. A kind that leaves the dash
    /// open (an entity relationship's cardinality) starts solid: identifying, Mermaid's `--`
    /// (OPN-139).
    nonisolated static func draw(_ r: inout Relationship, as kind: DiagramTypePackage.EdgeKind) {
        kind.apply(to: &r)
        r.kind = kind.id
        r.color = "theme"
        if kind.dash == nil { r.dash = "solid" }
    }

    /// The kind `text` names, and the label left after it: a kind's name (in English or as
    /// shown), its id, or a Mermaid class diagram arrow (`--|>`), alone or before a label
    /// (`*-- wheels`). Among kinds whose ends are cardinalities (an entity relationship
    /// diagram's, OPN-139), Mermaid's cardinality (`||--o{`, `}|..|{ uses`, `1 to 0+`) names
    /// the kind with those ends, and its line gives the dash: solid when identifying (`--`),
    /// dashed when not (`..`). Nil when it names none: the text is a label.
    public static func relationshipKind(
        _ text: String, among kinds: [DiagramTypePackage.EdgeKind]
    ) -> (kind: DiagramTypePackage.EdgeKind, label: String?, dash: String?)? {
        let t = text.trimmingCharacters(in: .whitespaces)
        let lower = t.lowercased()
        for k in kinds {
            let names = [k.id, k.name, k.name.map(Loc.t)].compactMap { $0?.lowercased() }
            if names.contains(lower) { return (k, nil, nil) }
        }
        func label(_ rest: Substring) -> String? {
            let rest = rest.trimmingCharacters(in: .whitespaces)
            let label = rest.hasPrefix(":") ? rest.dropFirst().trimmingCharacters(in: .whitespaces) : rest
            return label.isEmpty ? nil : label
        }
        // Longest arrows first, so `..|>` isn't read as `..>`.
        for (arrow, id) in relationshipArrows.sorted(by: { $0.key.count > $1.key.count }) where t.hasPrefix(arrow) {
            guard let k = kinds.first(where: { $0.id == id }) else { continue }
            return (k, label(t.dropFirst(arrow.count)), nil)
        }
        if let (notation, rest) = ERRelationshipNotation.prefix(of: Substring(t)),
            let k = kinds.first(where: { $0.ends == notation.ends })
        {
            return (k, label(rest), notation.dash)
        }
        return nil
    }

    /// The Mermaid class diagram arrow for each kind, written from the relationship's source.
    public static let relationshipArrows: [String: String] = [
        "-->": "association", "--|>": "inheritance", "..|>": "realization", "..>": "dependency",
        "o--": "aggregation", "*--": "composition",
    ]

    /// Makes relationship `id` of `kind`: its line, dash, width, ends and label style. Its
    /// colour stays as it is (a new relationship's is set when it's drawn). `dash`, where the
    /// kind leaves it open, is the one typed (an entity relationship's `..`).
    func setRelationshipKind(_ id: String, _ kind: DiagramTypePackage.EdgeKind, label: String?, dash: String? = nil) {
        perform(Loc.t("Relationship Kind")) { Self.setKind(id, kind, label: label, dash: dash, in: &$0) }
    }

    static func setKind(
        _ id: String, _ kind: DiagramTypePackage.EdgeKind, label: String?, dash: String?, in e: inout CanvasEditor
    ) {
        e.updateRelationship(id) {
            kind.apply(to: &$0)
            $0.kind = kind.id
            if kind.dash == nil, let dash { $0.dash = dash }
            if let label { $0.label = label }
        }
    }

    // MARK: Sequence

    public var sequenceParticipants: [NodeID] { canvas.nodes[canvas.root]?.children ?? [] }

    /// A message from `from` to the next participant on its right (adding one if needed),
    /// inserted after `after` in time, with its label open.
    public func addMessage(from: NodeID, to target: NodeID? = nil, after: String?, kind: String = "message") {
        let ps = sequenceParticipants
        guard let i = ps.firstIndex(of: from) else { return }
        let next: NodeID? = target ?? (i + 1 < ps.count ? ps[i + 1] : nil)
        let rid = perform("Message") { e -> String in
            let to = try next ?? e.addChild(of: e.canvas.root, text: "Participant")
            e.connect(from, to: to)
            let id = e.canvas.relationships.last!.id
            e.updateRelationship(id) {
                $0.kind = kind
                $0.line = "straight"
                $0.dash = kind == "return" ? "dashed" : "solid"
                $0.ends = ["none", kind == "return" ? "arrow" : "filled-arrow"]
                $0.color = "theme"
            }
            if let after, let ai = e.canvas.relationships.firstIndex(where: { $0.id == after }) {
                e.updateMeta { c in
                    let r = c.relationships.removeLast()
                    c.relationships.insert(r, at: ai + 1)
                }
            }
            return id
        }
        if let rid {
            beginEditingElement(.relationship(rid))
        }
    }

    /// Keys on a selected sequence message.
    func sequenceMessageKey(_ chord: KeyChord, _ id: String) -> KeyResult? {
        guard diagramChrome.messages, let r = canvas.relationships.first(where: { $0.id == id })?.topics else {
            return nil
        }
        let messages = Mermaid.messages(canvas)
        let i = messages.firstIndex { $0.id == id } ?? 0
        let mods = chord.modifiers
        switch chord.key {
        case .tab where mods.isEmpty:
            addMessage(from: r.to, after: id)
        case .return where mods == [.option]:
            addMessage(from: r.to, to: r.from, after: id, kind: "return")
        case .return where mods.isEmpty:
            addMessage(from: r.from, to: r.to, after: id)
        case .up where mods.isEmpty:
            if i > 0 { selectElement(.relationship(messages[i - 1].id)) }
        case .down where mods.isEmpty:
            if i + 1 < messages.count { selectElement(.relationship(messages[i + 1].id)) }
        default:
            return nil
        }
        return .handled
    }

    public func copyMermaid() {
        // The text Export › Mermaid would write as the sheet opens (OPN-299): the type's
        // flavour unless Settings or the last export chose one, through the same
        // `exportText`, so Copy and Export can't drift apart.
        let state = ExportState.remembered(.mermaid, prefs: prefs)
        guard let text = exportText(state) else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        showToast(done(Loc.t("Copied as Mermaid"), mermaidReport(state)))
    }

    // MARK: DFD

    public var violations: [DFDRules.Violation] { scene.violations }

    /// The card shows the focused violation, else the first error.
    public var shownViolation: DFDRules.Violation? {
        let v = scene.violations.filter { $0.severity == .error }
        return v.first { $0.id == focusedViolation } ?? v.first
    }

    public func focusViolation(_ id: String?) {
        focusedViolation = id
        if let v = scene.violations.first(where: { $0.id == id }) {
            switch v.subject {
            case .flow(let f): selectElement(.relationship(f))
            case .node(let n): select(n)
            }
        }
    }

    public func applyFix(_ fix: DFDRules.Fix, violation: String) {
        let next = perform(fix == .ignore ? Loc.t("Ignore Rule") : Loc.t("Fix Flow")) { e -> NodeID? in
            try e.apply(fix, violation: violation)
        }
        focusedViolation = nil
        if let n = next ?? nil {
            selectElement(nil)
            beginEditing(n, selectAll: true)
        }
    }

    /// ⌘. on a DFD process: open (or create) its next level. Levels are the data flow rules'
    /// code, so they open wherever a type's own package runs them.
    func drillIntoProcess() -> Bool {
        let c = canvas
        guard DiagramDescriptor[c.type].ruleSource?.rules?.provider == DFDRules.id else { return false }
        let id = selection.primary
        guard DiagramCatalog.effectiveType(id, in: c) == .process, let node = c.nodes[id] else { return false }
        if let sub = node.subCanvas, store.canvas(sub) != nil {
            switchCanvas(to: sub)
            return true
        }
        let number = DFDRules.numbers(c)[id] ?? "1.0"
        let prefix = number.hasSuffix(".0") ? String(number.dropLast(2)) : number
        let newID = store.model.makeCanvasID()
        var level = Canvas(id: newID, title: "\(number) \(node.text)", type: c.type, rootText: node.text)
        level.diagram.parent = LevelLink(canvas: c.id, node: id)
        level.diagram.levelNumber = prefix
        // Seed with the process's neighbours (as context) and one sub-process.
        let g = FlowGraph(c)
        var undo = UndoStack()
        level.edit("Seed", undo: &undo) { e in
            let sub = try! e.addChild(of: e.canvas.root, text: "\(node.text) detail")
            e.update(sub) { $0.nodeType = .process }
            for f in g.flows where f.to == id || f.from == id {
                let other = f.to == id ? f.from : f.to
                guard let on = c.nodes[other], let ot = g.types[other] else { continue }
                let ctx = try! e.addChild(of: f.to == id ? e.canvas.root : sub, text: on.text)
                e.update(ctx) {
                    $0.nodeType = ot == .process ? .entity : ot
                    if f.to != id { $0.edgeLabel = f.label.isEmpty ? nil : f.label }
                }
                if f.to == id {
                    // An inbound flow feeds the sub-process.
                    e.connect(ctx, to: sub)
                    let rid = e.canvas.relationships.last!.id
                    e.updateRelationship(rid) {
                        $0.label = f.label
                        $0.line = "elbow"
                        $0.dash = "solid"
                        $0.ends = ["none", "filled-arrow"]
                    }
                }
            }
        }
        // The level canvas and the process's link to it are one undo step.
        let here = canvasID
        let added = commitDocument(Loc.t("Drill Into Process"), focus: here) { d in
            d.canvases[level.id] = level
            d.canvasOrder.append(level.id)
            d.canvases[here]?.nodes[id]?.subCanvas = newID
        }
        // Turned away: handled (the refusal is said), with no level to climb into.
        guard added != nil else { return true }
        switchCanvas(to: newID)
        showToast(Loc.f("Level %@ · ⌘[ climbs back", prefix))
        return true
    }

    /// Breadcrumb: Context › Level 1 › 2.0 Authorize payment.
    public var levelPath: [(id: CanvasID, title: String)] {
        var out: [(CanvasID, String)] = []
        var cur: Canvas? = canvas
        while let c = cur {
            out.insert((c.id, c.diagram.parent == nil ? "Level 1" : c.title), at: 0)
            cur = c.diagram.parent.flatMap { store.canvas($0.canvas) }
        }
        return out
    }

    /// Climb to the parent level (⌘[ on a drilled DFD).
    func climbLevel() -> Bool {
        guard let p = canvas.diagram.parent, store.canvas(p.canvas) != nil else { return false }
        switchCanvas(to: p.canvas)
        select(p.node)
        return true
    }

    // MARK: Threat model

    public var strideSuggestionsForSelection: [(Stride, String, String)] {
        guard diagramChrome.stride else { return [] }
        return Stride.suggestions(for: selection.primary, in: canvas)
    }

    public func acceptStride(_ s: Stride, _ title: String, _ risk: String, on element: NodeID? = nil) {
        let target = element ?? selection.primary
        perform(Loc.t("Add Threat")) {
            try $0.addThreat(on: target, category: s, title: title, risk: risk, suggested: true)
        }
    }

    /// ⌃⇧↩ on a threat-model element: accept every suggestion.
    func acceptAllStride() -> Bool {
        let all = strideSuggestionsForSelection
        guard !all.isEmpty else { return false }
        let target = selection.primary
        perform(Loc.t("Accept Suggested Threats")) { e in
            for (s, t, r) in all { try e.addThreat(on: target, category: s, title: t, risk: r, suggested: true) }
        }
        showToast(Loc.n("%lld STRIDE threat added", "%lld STRIDE threats added", all.count))
        return true
    }

    /// ✦ Suggest STRIDE threats across the canvas (the toolbar button).
    public func suggestStrideEverywhere() {
        let g = FlowGraph(canvas)
        var added = 0
        let c = canvas
        perform(Loc.t("Suggest STRIDE Threats")) { e in
            for id in g.elements where !Stride.applicable(to: g.types[id], in: c.type).isEmpty {
                for (s, t, r) in Stride.suggestions(for: id, in: c) {
                    try e.addThreat(on: id, category: s, title: t, risk: r, suggested: true)
                    added += 1
                }
            }
        }
        showToast(
            added == 0
                ? Loc.t("Every element is covered")
                : Loc.n("✦ %lld threat suggested", "✦ %lld threats suggested", added))
    }

    public func setThreatField(_ id: NodeID, _ key: String, _ value: String) {
        perform(Loc.t("Threat")) { $0.setThreatField(id, key, value) }
    }

    public func toggleColorByRisk() {
        perform(Loc.t("Colour by Risk")) { $0.updateMeta { $0.diagram.colorByRisk.toggle() } }
    }

    public var threats: [Stride.Threat] { Stride.threats(canvas) }

    public func exportThreatsCSV(_ rows: [Stride.Threat]) {
        onSaveText?("\(canvas.title) threats.csv", Stride.csv(rows))
    }

    public func copyThreatsMarkdown(_ rows: [Stride.Threat]) {
        pasteboard.clearContents()
        pasteboard.setString(Stride.markdown(rows), forType: .string)
        showToast(Loc.t("Copied threat table as Markdown"))
    }

    // MARK: Icon library (⇧⌘Y)

    /// What a library tile carries when dragged: the icon's slug behind a prefix, so other
    /// text dropped on the canvas is left alone.
    public static let iconDragPrefix = "opennexus-icon:"

    /// The icon a dragged string names, if it's a library tile's.
    public static func draggedIcon(_ string: String) -> NodeTypeInfo? {
        guard string.hasPrefix(iconDragPrefix) else { return nil }
        let slug = String(string.dropFirst(iconDragPrefix.count))
        return DiagramCatalog.icons.first { $0.slug == slug }
    }

    /// ↩ in the library: insert as a child of the selection; dropped from the library, as a
    /// child of the topic it lands on (artboard 22).
    public func insertIcon(_ info: NodeTypeInfo, under target: NodeID? = nil) {
        let parent = target ?? selection.primary
        let label = diagramChrome.protocols ? DiagramCatalog.defaultProtocol(for: info.id, in: canvas.type) : nil
        let c = canvas
        if let id = perform(
            Loc.f("Insert %@", Loc.t(info.name)), selectionAfter: { Selection($0) },
            { e -> NodeID in
                let n = try e.addChild(of: parent, text: info.name.lowercased())
                e.update(n) {
                    $0.nodeType = info.id
                    if parent != c.root { $0.edgeLabel = label }
                }
                return n
            })
        {
            beginEditing(id, selectAll: true)
        }
    }
}
