import Foundation
import NexusCore

/// A state machine (the type that exports as Mermaid's `state` flavour, OPN-140) as Mermaid
/// `stateDiagram-v2` text, both ways. See `docs/plans/0.6-state-diagram.md`, "Mermaid".
///
/// A state is a topic and a transition a relationship from one state to the next, its label
/// UML's `event [guard] / action` as typed. The start and the end are Mermaid's `[*]`, and a
/// boundary is a composite state. A topic under another (from an outline or a conversion) is
/// a transition too: that is how the canvas draws it.
public enum MermaidState {
    /// The state machine type: the one whose package exports as Mermaid's `state` flavour.
    /// Nil when no such package loaded.
    public static var type: DiagramType? {
        DiagramDescriptor.all.first { $0.export.mermaid == "state" }?.type
    }

    /// The style classes that mark a start or an end `[*]` can't stand for: one with another
    /// name, a second one, one with a note, or one its transitions run the wrong way through.
    static let startClass = "openNexusStart"
    static let endClass = "openNexusEnd"

    /// The kinds Mermaid writes as a stereotype, `state Paid <<choice>>`.
    static let stereotypes: Set<String> = ["choice", "fork", "join"]

    /// What a name and a text may be, as every flavour's are decided (OPN-351).
    static let rule = MermaidNames(
        // `root` is the name Mermaid's renderer gives the whole diagram.
        reserved: [
            "accdescr", "acctitle", "as", "class", "classdef", "click", "default", "href", "note", "root", "scale",
            "state", "statediagram", "style",
        ],
        separator: "", readsLineBreaks: true, codes: { MermaidNames.codesInState($0, $1) },
        allows: { name, _, _ in !name.hasSuffix("_start") && !name.hasSuffix("_end") && !name.hasPrefix("__") })

    // MARK: Export

    /// Something a transition ends on: a state, or the composite state a boundary is.
    private enum End: Hashable {
        case state(NodeID)
        case group(String)
    }

    private struct Transition {
        var from: End
        var to: End
        var label: String
    }

    /// Any canvas. Its topics are states (its root too, where that is a step and not the
    /// title); its boundaries and zones are composite states, nested when one holds another.
    public static func export(_ c: Canvas) -> String {
        let titled = !DiagramCatalog.isTechnical(c.type) || DiagramCatalog.rootIsTitle(c.type)
        let tops = (titled ? c.nodes[c.root]?.children ?? [] : [c.root]) + c.floating
        let states = tops.flatMap { c.subtree($0) }
        let known = Set(states)
        let place = Dictionary(states.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let parents = c.parentMap()

        // Composite states: each group's parent and its first state's place, and each state's
        // group. A group around nothing has no states to hold, so it isn't written.
        var groups: [String: EndGroup] = [:]
        var outer: [String: String] = [:]
        var first: [String: Int] = [:]
        var home: [NodeID: String] = [:]
        func walk(_ g: EndGroup, in parent: String?) {
            for n in g.nodes where known.contains(n) { home[n] = g.ref }
            for inner in g.groups { walk(inner, in: g.ref) }
            let places = g.nodes.compactMap { place[$0] } + g.groups.compactMap { first[$0.ref] }
            guard let least = places.min() else { return }
            groups[g.ref] = g
            outer[g.ref] = parent
            first[g.ref] = least
        }
        for g in c.endGroups(all: true) { walk(g, in: nil) }

        func end(_ e: RelationshipEnd) -> End? {
            if let n = e.topic { return known.contains(n) ? .state(n) : nil }
            let ref = c.textRef(e)
            return groups[ref] == nil ? nil : .group(ref)
        }
        func scope(_ e: End) -> String? {
            switch e {
            case .state(let n): home[n]
            case .group(let g): outer[g]
            }
        }

        var transitions: [Transition] = []
        for id in states {
            guard let p = parents[id], known.contains(p) else { continue }
            transitions.append(Transition(from: .state(p), to: .state(id), label: c.nodes[id]?.edgeLabel ?? ""))
        }
        for r in c.relationships {
            guard let a = end(r.from), let b = end(r.to) else { continue }
            transitions.append(Transition(from: a, to: b, label: r.label))
        }

        // The starts and ends `[*]` stands for: the first of its kind in its composite state,
        // called what an import calls it, with nothing `[*]` can't hold.
        var kinds: [NodeID: NodeType] = [:]
        for id in states { kinds[id] = DiagramCatalog.effectiveType(id, in: c, parents: parents) }
        func note(_ id: NodeID) -> String {
            (c.nodes[id]?.note?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var marks = Set<NodeID>()
        var taken = Set<String>()
        for id in states {
            guard let kind = kinds[id], kind == .start || kind == .end else { continue }
            let me = End.state(id)
            let mine = transitions.filter { $0.from == me || $0.to == me }
            let fits = mine.allSatisfy { t in
                kind == .start
                    ? t.from == me && t.to != me && scope(t.to) == scope(me)
                    : t.to == me && t.from != me && scope(t.from) == scope(me)
            }
            guard c.nodes[id]?.text == (kind == .start ? startText : endText), !mine.isEmpty, fits, note(id).isEmpty,
                taken.insert("\(kind.rawValue) \(home[id] ?? "")").inserted
            else { continue }
            marks.insert(id)
        }

        // Every other state and composite state has a name of its own: its text where that is
        // one, else a name made from it, its text then its description.
        let named = states.filter { !marks.contains($0) }.map { (End.state($0), c.nodes[$0]?.text ?? "", "State") }
        let boxes = groups.values.sorted { (first[$0.ref] ?? 0, $0.ref) < (first[$1.ref] ?? 0, $1.ref) }
            .map { (End.group($0.ref), $0.title, "Group") }
        let names: [End: String] = rule.names(
            (named + boxes).map { end, text, fallback in
                (key: end, name: text, base: MermaidNames.base(from: text, fallback: fallback))
            })
        func ref(_ e: End) -> String { names[e] ?? "[*]" }

        /// A state's lines before any transition; none for one that is only its name.
        func declaration(_ id: NodeID) -> [String] {
            let text = c.nodes[id]?.text ?? ""
            let name = ref(.state(id))
            let kind = kinds[id]?.rawValue ?? ""
            if stereotypes.contains(kind) {
                return ["state \(name) <<\(kind)>>"] + (name == text ? [] : ["\(name) : \(rule.escaped(text, .line))"])
            }
            var out = name == text ? [] : ["state \"\(rule.escaped(text))\" as \(name)"]
            if kinds[id] == .start || kinds[id] == .end {
                if out.isEmpty { out = [name] }
                out.append("class \(name) \(kinds[id] == .start ? startClass : endClass)")
            }
            return out
        }

        // A transition inside one composite state is written in its body, any other in the
        // diagram's: Mermaid moves a state into the last composite state that names it, but
        // never out of one.
        var inScope: [String?: [Transition]] = [:]
        for t in transitions {
            inScope[scope(t.from) == scope(t.to) ? scope(t.from) : nil, default: []].append(t)
        }

        /// The lines of a composite state's body, or the diagram's (nil).
        func body(_ g: String?) -> [String] {
            var inside: [(place: Int, end: End)] = []
            for id in states where home[id] == g { inside.append((place[id] ?? 0, .state(id))) }
            // Two groups never start at one state here: one would hold the other.
            for r in groups.keys.sorted() where outer[r] == g { inside.append((first[r] ?? 0, .group(r))) }
            let members = inside.sorted { $0.place < $1.place }.map(\.end)
            let here = Set(members)
            func lines(_ e: End) -> [String] {
                switch e {
                case .state(let id):
                    return marks.contains(id) ? [] : declaration(id)
                case .group(let r):
                    let title = groups[r]?.title ?? ""
                    let name = ref(e)
                    let head = title == name ? "state \(name) {" : "state \"\(rule.escaped(title))\" as \(name) {"
                    return [head] + body(r).map { "    " + $0 } + ["}"]
                }
            }
            func line(_ t: Transition) -> String {
                "\(ref(t.from)) --> \(ref(t.to))" + (t.label.isEmpty ? "" : " : \(rule.escaped(t.label, .line))")
            }
            func isMark(_ e: End, _ kind: NodeType) -> Bool {
                guard case .state(let id) = e else { return false }
                return marks.contains(id) && kinds[id] == kind
            }
            var out: [String] = []
            var rest = inScope[g] ?? []
            // An import puts the start first and every other state where it is first declared
            // or, if it never is, first named. When the transitions name the states in order,
            // they are enough; when not, each state is declared.
            var order = members.filter { !lines($0).isEmpty }
            var seen = Set(order)
            for e in rest.flatMap({ [$0.from, $0.to] }) where here.contains(e) && seen.insert(e).inserted {
                order.append(e)
            }
            func startFirst(_ list: [End]) -> [End] {
                list.filter { isMark($0, .start) } + list.filter { !isMark($0, .start) }
            }
            if startFirst(order) == startFirst(members) {
                out += members.flatMap(lines)
            } else {
                for e in members where !isMark(e, .start) {
                    if isMark(e, .end) {
                        // The end is where its transitions are: here, unless it's last anyway.
                        guard e != members.last else { continue }
                        out += rest.filter { $0.to == e }.map(line)
                        rest.removeAll { $0.to == e }
                    } else {
                        let own = lines(e)
                        out += own.isEmpty ? [ref(e)] : own
                    }
                }
            }
            out += rest.map(line)
            for e in members {
                guard case .state(let id) = e, !note(id).isEmpty else { continue }
                out.append("note right of \(ref(e)) : \(rule.escaped(note(id), .line))")
            }
            return out
        }

        var out = ""
        if titled, let title = c.nodes[c.root]?.text, !title.isEmpty {
            out += "---\ntitle: \(MermaidFormat.yamlScalar(title))\n---\n"
        }
        out += "stateDiagram-v2\n"
        let marked = Set(states.filter { !marks.contains($0) }.compactMap { kinds[$0] })
        if marked.contains(.start) { out += "    classDef \(startClass) fill:black,color:white\n" }
        if marked.contains(.end) { out += "    classDef \(endClass) fill:white,stroke:black,stroke-width:4px\n" }
        for l in body(nil) { out += "    \(l)\n" }
        if titled, !note(c.root).isEmpty { out += "    note \"\(rule.escaped(note(c.root), .note))\" as DiagramNote\n" }
        return out
    }

    /// What an imported `[*]` is called.
    static let startText = "Start"
    static let endText = "End"

    // MARK: Import

    /// A state while its text is read.
    private struct Draft {
        var ref: String
        var kind: NodeType?
        /// Its descriptions, decoded: the first names it, any others are lines under that.
        var text: [String] = []
        var note: [String] = []
        /// Where it was declared, else first named.
        var place: Int
        var declared = false
        /// The composite state it is in; nil in the diagram itself.
        var parent: String?
        var isComposite = false
    }

    /// Reads `stateDiagram` text (its header line already read) as a state machine. Nil when
    /// no such type is loaded: the caller reports the diagram as unsupported.
    static func parse(_ lines: [String], title: String, report: inout ImportReport) throws -> ICanvas? {
        guard let type = self.type else { return nil }
        var reader = Reader(rest: lines.joined(separator: "\n")[...], report: report)
        reader.read()
        if reader.isTooDeep {
            throw ImportError.invalid(
                title, "its composite states are more than \(MermaidFlowReader.maxDepth) deep")
        }
        report = reader.report

        let edge = DiagramDescriptor[type].kit?.edgeKinds.first
        // A composite state with nothing in it is a state.
        let holders = Set(reader.states.values.compactMap(\.parent))
        func isGroup(_ d: Draft) -> Bool { d.isComposite && holders.contains(d.ref) }
        func isStart(_ d: Draft) -> Bool { d.ref.hasPrefix("[*] start") }
        guard !MermaidNesting.isTooDeep(holders, parent: { reader.states[$0]?.parent }) else {
            throw ImportError.invalid(title, "its composite states are more than \(MermaidNesting.maxDepth) deep")
        }
        var held: [String?: [Draft]] = [:]
        for d in reader.states.values { held[d.parent, default: []].append(d) }
        func text(_ d: Draft) -> String { d.text.isEmpty ? d.ref : d.text.joined(separator: "\n") }
        // The states in each composite one, start first and then as placed, where that is; a composite
        // state's own group comes before the ones in it.
        var groups: [ICanvas.Group] = []
        var topics: [ITopic] = []
        MermaidNesting.walk { parent in
            (held[parent] ?? []).sorted { a, b in
                isStart(a) != isStart(b) ? isStart(a) : a.place < b.place
            }.map { .init(ref: $0.ref, place: $0.place, isGroup: isGroup($0)) }
        } visit: { ref in
            guard let d = reader.states[ref] else { return }
            var t = ITopic(text(d), ref: ref)
            t.nodeType = d.kind
            if !d.note.isEmpty { t.note = d.note.joined(separator: "\n") }
            topics.append(t)
        } enter: { ref in
            groups.append(ICanvas.Group(refs: [], title: reader.states[ref].map(text) ?? ref, ref: ref))
            return .init(group: groups.count - 1, first: topics.count)
        } leave: { ref, at in
            groups[at.group].refs = topics[at.first...].compactMap(\.ref)
            if reader.states[ref]?.note.isEmpty == false { report.skip(StateDiagramReport.compositeNote) }
        }
        var root = ITopic(title)
        root.children = topics
        if !reader.notes.isEmpty { root.note = reader.notes.joined(separator: "\n") }
        var ic = ICanvas(title: title, root: root)
        ic.type = type
        ic.groups = groups
        ic.links = reader.links.map { l in
            var link = l
            link.kind = edge?.id
            link.line = edge?.line
            link.ends = edge?.ends
            link.dash = edge?.dash
            link.width = edge?.width
            link.labelStyle = edge?.labelStyle
            link.color = "theme"
            return link
        }
        return ic
    }

    /// Reads statements one after another, as Mermaid's lexer does: several may share a line
    /// (`state Active { A --> B }`).
    private struct Reader {
        var rest: Substring
        var report: ImportReport
        var states: [String: Draft] = [:]
        var links: [ICanvas.Link] = []
        var notes: [String] = []
        /// The composite states open here, outermost first.
        var open: [String] = []
        var place = 0
        /// Whether more composite states are open at once than are read (D908).
        var isTooDeep = false

        /// Takes `pattern` from the start of the text.
        mutating func take<T>(_ pattern: Regex<T>) -> T? {
            guard let m = rest.prefixMatch(of: pattern) else { return nil }
            rest = rest[m.range.upperBound...]
            return m.output
        }

        mutating func skipLine() { rest = rest.drop { $0 != "\n" } }

        /// `: text`, to the end of the line or a semicolon; nil when there is no text.
        mutating func colonText() -> String? {
            guard let m = take(/[ \t]*:((?:#\w+;|[^\n;])*)/) else { return nil }
            let text = String(m.1).trimmed
            return text.isEmpty ? nil : MermaidState.rule.decoded(text)
        }

        mutating func refuse() {
            report.skip(StateDiagramReport.statement)
            skipLine()
        }

        /// What follows a whole statement: the end of its line, a semicolon, a closing brace
        /// or a comment. Anything else on the line is reported.
        mutating func finish() {
            if rest.prefixMatch(of: /[ \t]*(?:\n|;|\}|%%|$)/) == nil { refuse() }
        }

        /// Notes a state named here; `declared` where the statement is about it. A name is
        /// one state in the whole diagram, in the last composite state that names it.
        mutating func name(_ ref: String, declared: Bool = false, kind: NodeType? = nil) {
            place += 1
            var d = states[ref] ?? Draft(ref: ref, place: place, parent: open.last)
            if declared, !d.declared {
                d.place = place
                d.declared = true
            }
            if let kind { d.kind = kind }
            if let here = open.last, d.parent != here, !holds(ref, here) { d.parent = here }
            states[ref] = d
        }

        /// Whether `ref` is `inner` or a composite state around it.
        mutating func holds(_ ref: String, _ inner: String) -> Bool {
            var at: String? = inner
            for _ in 0...MermaidNesting.maxDepth {
                guard let x = at else { return false }
                if x == ref { return true }
                at = states[x]?.parent
            }
            // Too many to be read, so there is no need to go on.
            if at != nil { isTooDeep = true }
            return false
        }

        /// `[*]`: the start or the end of the composite state it is in.
        mutating func mark(start: Bool) -> String {
            // Never a name Mermaid reads: it has a space.
            let ref = "[*] \(start ? "start" : "end") \(open.last ?? "")"
            name(ref, kind: start ? .start : .end)
            states[ref]?.text = [start ? MermaidState.startText : MermaidState.endText]
            return ref
        }

        /// `[*]` or a state's name, and any `:::class` after it. `[*]` where a transition
        /// starts is the start, elsewhere the end.
        mutating func end(from: Bool) -> String? {
            let ref: String
            if take(/\[\*\]/) != nil {
                ref = mark(start: from)
            } else if let m = take(/[^:\s\-{};"]+/) {
                ref = String(m)
                name(ref)
            } else {
                return nil
            }
            if take(/:::[ \t]*[\w\-]+/) != nil { report.skip(StateDiagramReport.styling) }
            return ref
        }

        mutating func read() {
            while !isTooDeep {
                rest = rest.drop { $0.isWhitespace || $0 == ";" }
                if rest.isEmpty { return }
                if !keyword(), !stateStatement(), !noteStatement() { transition() }
            }
        }

        /// A statement that isn't about a state: reported, but for the braces and comments,
        /// and the classes the export marks a start or an end with.
        mutating func keyword() -> Bool {
            if take(/%%[^\n]*/) != nil { return true }
            if take(/\}/) != nil {
                _ = open.popLast()
                return true
            }
            if take(/--(?!>)-*/) != nil {
                report.skip(StateDiagramReport.regions)
                return true
            }
            if take(/(?:direction[ \t]+(?:TB|TD|BT|LR|RL)\b|hide empty description\b|scale[ \t]+\d)[^\n]*/) != nil {
                report.skip(StateDiagramReport.styling)
                return true
            }
            if let m = take(/(?:classDef|style)[ \t]+([^\s:]+)[^\n]*/) {
                if m.1 != MermaidState.startClass, m.1 != MermaidState.endClass {
                    report.skip(StateDiagramReport.styling)
                }
                return true
            }
            if let m = take(/class[ \t]+([^\s,]+(?:[ \t]*,[ \t]*[^\s,]+)*)[ \t]+(\w+)[^\n]*/) {
                let kind: NodeType? =
                    m.2 == MermaidState.startClass ? .start : m.2 == MermaidState.endClass ? .end : nil
                if let kind {
                    for ref in m.1.split(separator: ",") { name(ref.trimmed, kind: kind) }
                } else {
                    report.skip(StateDiagramReport.styling)
                }
                return true
            }
            if take(/click[ \t]+[^\n]*/) != nil {
                report.skip(StateDiagramReport.clicks)
                return true
            }
            if take(/acc(?:Title|Descr)[ \t]*:[^\n]*/) != nil || take(/accDescr[ \t]*\{[^}]*\}?/) != nil {
                report.skip(StateDiagramReport.accessibility)
                return true
            }
            return false
        }

        /// `state Name`, `state "Text" as Name`, either with `<<choice>>`, a description or a
        /// body in braces after it.
        mutating func stateStatement() -> Bool {
            guard take(/(?i)state[ \t]+(?![ \t]*(?:-->|:))/) != nil else { return false }
            let ref: String
            var text: String?
            if let m = take(/"([^"]*)"[ \t]*as[ \t]+([^\s{}:<\[;]+)/) {
                text = MermaidState.rule.decoded(String(m.1))
                ref = String(m.2)
            } else if let m = take(/[^\s{}:<\[;"]+/) {
                ref = String(m)
            } else {
                refuse()
                return true
            }
            var kind: NodeType?
            if let m = take(/[ \t]*(?:<<|\[\[)(\w+)(?:>>|\]\])/) {
                if MermaidState.stereotypes.contains(m.1.lowercased()) {
                    kind = NodeType(rawValue: m.1.lowercased())
                } else {
                    report.skip(StateDiagramReport.statement)
                }
            }
            name(ref, declared: true, kind: kind)
            if let text { states[ref]?.text.append(text) }
            if let more = colonText() { states[ref]?.text.append(more) }
            if take(/[ \t]*\{/) != nil {
                guard open.count < MermaidFlowReader.maxDepth else {
                    isTooDeep = true
                    return true
                }
                states[ref]?.isComposite = true
                open.append(ref)
            } else {
                finish()
            }
            return true
        }

        /// `note right of Name : text`, the same over several lines to `end note`, and
        /// `note "text" as Name`, which is about the diagram.
        mutating func noteStatement() -> Bool {
            if let m = take(/(?i)note[ \t]+"([^"]*)"[ \t]*as[ \t]+[^\n]*/) {
                notes.append(MermaidState.rule.decoded(String(m.1)))
                return true
            }
            guard let m = take(/(?i)note[ \t]+(?:left|right)[ \t]+of[ \t]+([^:\s\-{};"]+)/) else { return false }
            let ref: String
            if m.1 == "[*]" {
                ref = mark(start: true)
            } else {
                ref = String(m.1)
                name(ref)
            }
            if let text = colonText() {
                states[ref]?.note.append(text)
                finish()
            } else if let m = take(/(?i)[ \t]*\n((?:[^\n]*\n)*?)[ \t]*end note\b/) {
                let lines = m.1.split(separator: "\n").map { MermaidState.rule.decoded($0.trimmed) }
                states[ref]?.note.append(lines.joined(separator: "\n"))
            } else {
                refuse()
            }
            return true
        }

        /// `A --> B : label`, `A : description` or `A`. A line that is none of them is
        /// reported before anything in it is taken for a state.
        mutating func transition() {
            let shape = /(?:\[\*\]|[^:\s\-{};"]+)[ \t]*(?:-->|:|\n|;|\}|%%|$)/
            guard rest.prefixMatch(of: shape) != nil, let from = end(from: true) else { return refuse() }
            if take(/[ \t]*-->[ \t]*/) != nil {
                guard let to = end(from: false) else { return refuse() }
                links.append(ICanvas.Link(from: from, to: to, label: colonText() ?? ""))
            } else if let text = colonText() {
                // `[*]` is a start with no name here to give the text to.
                if from.hasPrefix("[*]") {
                    report.skip(StateDiagramReport.statement)
                } else {
                    states[from]?.text.append(text)
                }
            } else {
                name(from, declared: true)
            }
            finish()
        }
    }
}

extension MermaidFormat.Flavour {
    /// `stateDiagram-v2` and the older `stateDiagram` alike, read as the state machine type, when
    /// it's loaded (OPN-140).
    public static let state = MermaidFormat.Flavour(
        "state", headers: ["stateDiagram", "stateDiagram-v2"], opens: { $0.hasPrefix("statediagram") },
        write: { MermaidState.export($0) },
        read: { try MermaidState.parse($0, title: $1, report: &$2) })
}
