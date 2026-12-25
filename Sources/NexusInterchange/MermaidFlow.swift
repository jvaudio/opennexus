import Foundation
import NexusCore

/// Any canvas as a Mermaid flowchart, and a flowchart's text as a canvas: flowcharts, swimlanes,
/// architecture and data flow diagrams and threat models (OPN-404). A network is a flowchart with
/// more to say (`MermaidNetwork`, D864); its text and theirs go through the same rule and reader.
/// See `docs/plans/0.6-mermaid-flow-names.md`.
///
/// Every label was checked with the parsers of Mermaid 10.9.8, 11.12.0, 11.17.2 and 13.0.0.
enum MermaidFlow {
    /// The words Mermaid's flowchart takes as its own where a name goes, in any case.
    static let words: Set<String> = [
        "_blank", "_parent", "_self", "_top", "accdescr", "acctitle", "call", "class", "classdef", "click",
        "default", "end", "flowchart", "graph", "href", "interpolate", "linkstyle", "style", "subgraph",
    ]

    /// What a name and a text may be (D785). A topic is named by its id, which has a hyphen when a
    /// co-editor made it (`n12-k3x9qa`). A keyword ends at a hyphen, and two begin a line.
    static let rule = MermaidNames(
        reserved: words, hyphens: true, readsLineBreaks: true,
        allows: { _, word, reserved in
            guard let hyphen = word.firstIndex(of: "-") else { return true }
            return !reserved.contains(String(word[..<hyphen])) && !word.contains("--") && !word.hasSuffix("-")
        })

    // MARK: Export

    /// The canvas's topics, joined as they are drawn. Where the central topic is the diagram's title
    /// it isn't one of them, and every boundary is a subgraph (OPN-388).
    static func export(_ c: Canvas) -> String {
        let title = DiagramCatalog.hasTitle(c.type) ? c.root : nil
        let parents = c.parentMap()
        let ids = c.tops.flatMap { c.subtree($0) }.filter { $0 != title }
        // Zones, and boundaries that relationships end on, are subgraphs holding their branches
        // (nested when one holds another), so relationships can end on them.
        let groups = c.endGroups(all: title != nil)
        var items: [(key: MermaidOutline.Item, name: String?, base: String)] = ids.map {
            (.topic($0), $0.rawValue, MermaidNames.base("N", $0))
        }
        func add(_ g: EndGroup) {
            items.append((.group(g.ref), g.ref, MermaidNames.base("G", NodeID(g.ref))))
            g.groups.forEach(add)
        }
        groups.forEach(add)
        let names = rule.names(items)

        var lines = ["flowchart TD"]
        var edges: [String] = []
        for id in ids {
            guard let n = c.nodes[id], let name = names[.topic(id)] else { continue }
            let q = "\"\(rule.escaped(n.text))\""
            let shape: String =
                switch DiagramCatalog.effectiveType(id, in: c, parents: parents) {
                case .start?, .end?: "([\(q)])"
                case .decision?: "{\(q)}"
                case .io?: "[/\(q)/]"
                default: "[\(q)]"
                }
            lines.append("    \(name)\(shape)")
            if let p = parents[id], p != title, let from = names[.topic(p)] {
                edges.append("    \(from) -->\(label(n.edgeLabel ?? "")) \(name)")
            }
        }
        func group(_ g: EndGroup, _ depth: Int) {
            let pad = String(repeating: "    ", count: depth)
            let text = g.title.isEmpty ? " " : rule.escaped(g.title)
            lines.append("\(pad)subgraph \(names[.group(g.ref)] ?? "") [\"\(text)\"]")
            lines += g.nodes.compactMap { names[.topic($0)] }.map { "\(pad)    \($0)" }
            for inner in g.groups { group(inner, depth + 1) }
            lines.append("\(pad)end")
        }
        for g in groups { group(g, 1) }
        /// A summary's own topic stands for its bracket.
        func end(_ e: RelationshipEnd) -> String? {
            guard c.has(e) else { return nil }
            let ref = c.textRef(e)
            return names[.group(ref)] ?? names[.topic(NodeID(ref))]
        }
        for r in c.relationships {
            guard let from = end(r.from), let to = end(r.to) else { continue }
            edges.append("    \(from) -.->\(label(r.label)) \(to)")
        }
        return (lines + edges).joined(separator: "\n") + "\n"
    }

    /// A line's label between its bars: as typed where every version reads it so, else in quotes.
    static func label(_ s: String) -> String {
        if s.isEmpty { return "" }
        let text = rule.escaped(s)
        let isPlain =
            text == s && s.trimmed == s && !s.unicodeScalars.contains { "()[]{}|\"<;@".unicodeScalars.contains($0) }
            && !s.contains("~~~")
        return isPlain ? "|\(s)|" : "|\"\(text)\"|"
    }

    // MARK: Import

    /// What the import report says of a flowchart's line that isn't one Mermaid reads.
    static var statement: String { CoreText.t("Flowchart statement") }

    /// The shape a node's opening brackets draw, as `MermaidFormat.graphCanvas` names it. Any other is
    /// the type's usual step.
    static let shapes: [String: String] = [
        "(((": "circle", "((": "circle", "([": "stadium", "{{": "hexagon", "{": "diamond", "[(": "cylinder",
        "[/": "parallelogram", "[\\": "parallelogram",
    ]

    /// Reads a flowchart's text (its header line already read).
    static func parse(_ lines: [String], title: String, report: inout ImportReport) -> ICanvas {
        let clicks = StateDiagramReport.clicks
        let reader = MermaidFlowReader(lines, .init(statement: statement, styling: clicks), report: report)
        report = reader.report
        var g = MermaidFormat.Graph()
        // A name that is a subgraph's is never a node, wherever it was first read.
        let nodes = reader.vertices.sorted { $0.value.place < $1.value.place }
            .filter { reader.subgraphs[$0.key] == nil }
        for (ref, v) in nodes { g.node(ref, v.text, v.shape.flatMap { shapes[$0] }) }
        g.edges = reader.links.map { ($0.from, $0.to, $0.label, ["wireless", "vpn"].contains($0.kind)) }
        g.subgraphs = Set(reader.subgraphs.keys)
        var canvas = MermaidFormat.graphCanvas(g, title: title, type: .flowchart)
        /// Whether `parent` is the subgraph `outer` or is somewhere in it.
        func isIn(_ parent: String?, _ outer: String) -> Bool {
            var at = parent
            var seen = Set<String>()
            while let here = at, seen.insert(here).inserted {
                if here == outer { return true }
                at = reader.subgraphs[here]?.parent
            }
            return false
        }
        canvas.groups = reader.subgraphs.sorted { $0.value.place < $1.value.place }.map { ref, s in
            // A subgraph with no title is written with a blank one.
            ICanvas.Group(
                refs: nodes.filter { isIn($0.value.parent, ref) }.map(\.key), title: s.title == " " ? "" : s.title,
                ref: ref)
        }
        return canvas
    }

    static func decoded(_ s: Substring) -> String { rule.decoded(String(s)) }

    /// A text in quotes. In backticks too it is Markdown to Mermaid, which doesn't draw them.
    static func quoted(_ s: Substring) -> String {
        let isMarkdown = s.count > 1 && s.hasPrefix("`") && s.hasSuffix("`")
        return decoded(isMarkdown ? s.dropFirst().dropLast() : s)
    }
}

extension Mermaid {
    /// Any canvas as a flowchart, without its title.
    public static func flowchart(_ canvas: Canvas) -> String { MermaidFlow.export(canvas) }
}

/// Reads a flowchart's statements one after another, for every kind of diagram that is one to Mermaid.
/// Text in quotes is read whole, so a `;` or a bracket in it ends nothing.
struct MermaidFlowReader {
    /// What a kind of diagram makes of a flowchart's style classes, and what it calls the rest.
    struct Dialect {
        /// What a style class that says a node's kind or a subgraph's meaning begins with; nil where
        /// none does.
        var classPrefix: String?
        /// The style class that marks the diagram, which isn't reported.
        var mark: String?
        /// The report's lines for a statement that can't be read, and for styling.
        var statement: String
        var styling: String
    }

    /// A node while its text is read.
    struct Vertex {
        var text: String?
        /// The brackets that open its shape: `((`; nil until it has one.
        var shape: String?
        var place: Int
        /// The subgraph it is in; nil in the diagram itself.
        var parent: String?
    }

    struct Subgraph {
        var title: String
        var place: Int
        var parent: String?
    }

    struct Link {
        var from: String
        var to: String
        var label: String
        /// By its look: `link`, `trunk` (thick), `wireless` (dotted) or `vpn` (dotted, ringed).
        var kind: String
    }

    var rest: Substring
    var report: ImportReport
    let dialect: Dialect
    var vertices: [String: Vertex] = [:]
    var subgraphs: [String: Subgraph] = [:]
    var links: [Link] = []
    /// How many of them have an arrow, or another end a plain line has none of.
    var arrows = 0
    /// Our classes, by what they were given to; it may be named only later.
    var classes: [(ref: String, name: String)] = []
    /// The subgraphs open here, outermost first.
    private var open: [String] = []
    private var place = 0

    /// Reads all of `lines`, those after the header.
    init(_ lines: [String], _ dialect: Dialect, report: ImportReport) {
        rest = lines.joined(separator: "\n")[...]
        self.report = report
        self.dialect = dialect
        read()
    }

    /// A node as one statement names it.
    private struct Named {
        var ref: String
        var text: String?
        var shape: String?
    }

    /// Takes `pattern` from the start of the text.
    private mutating func take<T>(_ pattern: Regex<T>) -> T? {
        guard let m = rest.prefixMatch(of: pattern) else { return nil }
        rest = rest[m.range.upperBound...]
        return m.output
    }

    private mutating func take(_ text: String) -> Bool {
        guard rest.hasPrefix(text) else { return false }
        rest = rest.dropFirst(text.count)
        return true
    }

    private mutating func refuse() {
        report.skip(dialect.statement)
        rest = rest.drop { $0 != "\n" }
    }

    /// Whether a whole statement ends here: at a line's end, a semicolon or a comment.
    private var isAtEnd: Bool { rest.prefixMatch(of: /[ \t]*(?:\n|;|%%|$)/) != nil }

    private mutating func read() {
        while true {
            rest = rest.drop { $0.isWhitespace || $0 == ";" }
            if rest.isEmpty { return }
            if !keyword(), !subgraph() { chain() }
        }
    }

    /// A statement that isn't about a node or a link: reported, but for a subgraph's end,
    /// comments and our own classes.
    private mutating func keyword() -> Bool {
        if take(/%%[^\n]*/) != nil { return true }
        if take(/end(?=[ \t]*(?:\n|;|%%|$))/) != nil {
            if open.popLast() == nil { report.skip(dialect.statement) }
            return true
        }
        if take(/direction[ \t]+(?:TB|TD|BT|LR|RL)\b[^\n;]*/) != nil {
            report.skip(dialect.styling)
            return true
        }
        if let m = take(/classDef[ \t]+([^\s]+)[^\n]*/) {
            if String(m.1) != dialect.mark { report.skip(dialect.styling) }
            return true
        }
        if let m = take(/class[ \t]+([^\s,;]+(?:[ \t]*,[ \t]*[^\s,;]+)*)[ \t]+([\w\-]+)[^\n;]*/) {
            // One line for a statement, however many it styles, where no class is ours.
            if dialect.classPrefix == nil {
                report.skip(dialect.styling)
            } else {
                for ref in m.1.split(separator: ",") { style(ref.trimmed, String(m.2)) }
            }
            return true
        }
        if take(/(?:style|linkStyle|click)[ \t]+[^\n]*/) != nil {
            report.skip(StateDiagramReport.clicks)
            return true
        }
        if take(/acc(?:Title|Descr)[ \t]*:[^\n]*/) != nil || take(/accDescr[ \t]*\{[^}]*\}?/) != nil {
            report.skip(StateDiagramReport.accessibility)
            return true
        }
        return false
    }

    /// A style class given to `ref`: kept when it is one of ours.
    private mutating func style(_ ref: String, _ name: String) {
        if let prefix = dialect.classPrefix, name.hasPrefix(prefix) {
            classes.append((ref, String(name.dropFirst(prefix.count))))
        } else {
            report.skip(dialect.styling)
        }
    }

    /// `subgraph name["Title"]`, `subgraph name [Title]`, `subgraph "Title"` or
    /// `subgraph Title`.
    private mutating func subgraph() -> Bool {
        guard take(/subgraph(?![\w\-])[ \t]*/) != nil else { return false }
        place += 1
        // Never a name Mermaid reads: it has a space.
        var ref = "subgraph \(place)"
        var title = ""
        if let m = take(/([^\s\[\];"]+)[ \t]*\[[ \t]*(?:"([^"]*)"|([^\]\n]*))[ \t]*\]/) {
            ref = String(m.1)
            title = m.2.map(MermaidFlow.quoted) ?? MermaidFlow.decoded((m.3 ?? "").trimmed[...])
        } else if let m = take(/"([^"]*)"/) {
            title = MermaidFlow.quoted(m.1)
        } else if let m = take(/[^\n;]+/) {
            title = MermaidFlow.decoded(m.trimmed[...])
            if !m.trimmed.contains(where: \.isWhitespace) { ref = m.trimmed }
        }
        if subgraphs[ref] == nil {
            subgraphs[ref] = Subgraph(title: title, place: place, parent: open.last)
        }
        open.append(ref)
        if !isAtEnd { refuse() }
        return true
    }

    /// `A["Text"]:::class --- B & C ---|label| D`. A line that isn't one is reported before
    /// anything in it is taken for a node.
    private mutating func chain() {
        let known = classes.count
        guard var from = nodes() else { return refuse() }
        var named = from
        var made: [Link] = []
        var bent = 0
        var hidden = false
        while !isAtEnd {
            let isHidden = take(/[ \t]*~{3,}/) != nil
            let line = isHidden ? nil : self.line()
            guard isHidden || line != nil, let to = nodes() else {
                classes.removeSubrange(known...)
                return refuse()
            }
            if let line {
                for a in from {
                    for b in to {
                        made.append(Link(from: a.ref, to: b.ref, label: line.label, kind: line.kind))
                        if line.isDirected { bent += 1 }
                    }
                }
            } else {
                hidden = true
            }
            named += to
            from = to
        }
        for n in named {
            place += 1
            var v = vertices[n.ref] ?? Vertex(place: place)
            if v.parent == nil, let here = open.last, here != n.ref { v.parent = here }
            if let text = n.text { (v.text, v.shape) = (text, n.shape) }
            vertices[n.ref] = v
        }
        links += made
        arrows += bent
        if hidden { report.skip(dialect.styling) }
    }

    /// Nodes joined with `&`.
    private mutating func nodes() -> [Named]? {
        guard let first = node() else { return nil }
        var out = [first]
        while take(/[ \t]*&/) != nil {
            guard let next = node() else { return nil }
            out.append(next)
        }
        return out
    }

    /// A name, its shape with its text, and its classes. A hyphen is a name's unless a line
    /// begins with it (`web-1---db`), and so are the other characters Mermaid takes there
    /// (`sw#1`, `A:x`, `A'`, OPN-397): not a `&` before a space, which joins two nodes, `:::`,
    /// which begins a class, or `%%`, a comment.
    private mutating func node() -> Named? {
        guard
            let m = take(
                /[ \t]*((?:[\p{L}\p{N}\p{M}_.\/!#$'*+,?`\\]|-(?![\-.])|&(?=[^\s&])|:(?!::)|%(?!%))+)/)
        else { return nil }
        var out = Named(ref: String(m.1))
        if let m = take(/@\{((?:"[^"]*"|[^"}])*)\}/) {
            if let label = m.1.firstMatch(of: /label[ \t]*:[ \t]*"([^"]*)"/) {
                out.text = MermaidFlow.quoted(label.1)
            }
        } else {
            (out.text, out.shape) = shape() ?? (nil, nil)
        }
        while let m = take(/:::([\w\-]+)/) {
            if dialect.classPrefix != nil { style(out.ref, String(m.1)) }
        }
        return out
    }

    /// Mermaid's shapes, the longer openings first.
    static let brackets: [(open: String, close: [String])] = [
        ("(((", [")))"]), ("((", ["))"]), ("([", ["])"]), ("(", [")"]), ("[[", ["]]"]), ("[(", [")]"]),
        ("[/", ["/]", "\\]"]), ("[\\", ["\\]", "/]"]), ("[", ["]"]), ("{{", ["}}"]), ("{", ["}"]), (">", ["]"]),
    ]

    /// The text in a node's shape and the brackets that open it; nil, with nothing taken, when it
    /// has none. Slanted sides that don't lean the same way are a trapezoid: `[/\\`.
    private mutating func shape() -> (String?, String?)? {
        let start = rest
        for b in Self.brackets where rest.hasPrefix(b.open) {
            _ = take(b.open)
            if let m = take(/[ \t]*"([^"]*)"[ \t]*/) {
                for close in b.close where take(close) {
                    return (MermaidFlow.quoted(m.1), Self.name(b.open, close))
                }
            } else {
                let line = rest.prefix { $0 != "\n" }
                let ends = b.close.compactMap { line.range(of: $0) }
                if let end = ends.min(by: { $0.lowerBound < $1.lowerBound }) {
                    rest = rest[end.upperBound...]
                    return (
                        MermaidFlow.decoded(String(line[..<end.lowerBound]).trimmed[...]),
                        Self.name(b.open, String(line[end]))
                    )
                }
            }
            rest = start
        }
        return nil
    }

    private static func name(_ open: String, _ close: String) -> String {
        open == "[/" && close == "\\]" || open == "[\\" && close == "/]" ? "[/\\" : open
    }

    /// A line between nodes: its kind by its look, whether it has an arrow or another end a
    /// link has none of, and its label (`---|label|` or `-- label ---`).
    private mutating func line() -> (kind: String, isDirected: Bool, label: String)? {
        var kind = "link"
        var ends: [Substring] = []
        var label: String?
        // An edge's own name (`A e1@--- B`).
        _ = take(/[ \t]*\w+@(?=[<ox]?[\-=])/)
        if let m = take(/[ \t]*([<ox]?)(?:-{2,}|(={2,})|(-\.+-))([>ox]?)/) {
            kind = m.2 != nil ? "trunk" : m.3 != nil ? "wireless" : "link"
            ends = [m.1, m.4]
            let drawn = m.0.trimmed
            if m.4.isEmpty, drawn.hasSuffix("--"), !drawn.hasSuffix("---"), m.3 == nil {
                guard let m = take(/[ \t]*(?:"([^"]*)"|((?:(?!--)[^\n"])+))[ \t]*-{2,}([>ox]?)/) else { return nil }
                label = m.1.map(MermaidFlow.quoted) ?? MermaidFlow.decoded((m.2 ?? "").trimmed[...])
                ends[1] = m.3
            } else if m.4.isEmpty, drawn.hasSuffix("=="), !drawn.hasSuffix("===") {
                guard let m = take(/[ \t]*(?:"([^"]*)"|((?:(?!==)[^\n"])+))[ \t]*={2,}([>ox]?)/) else { return nil }
                label = m.1.map(MermaidFlow.quoted) ?? MermaidFlow.decoded((m.2 ?? "").trimmed[...])
                ends[1] = m.3
            }
        } else if let m = take(/[ \t]*([<ox]?)-\.[ \t]*(?:"([^"]*)"|((?:(?!\.-)[^\n"])+))[ \t]*\.+-([>ox]?)/) {
            kind = "wireless"
            ends = [m.1, m.4]
            label = m.2.map(MermaidFlow.quoted) ?? MermaidFlow.decoded((m.3 ?? "").trimmed[...])
        } else {
            return nil
        }
        if label == nil, let m = take(/[ \t]*\|[ \t]*(?:"([^"]*)"|([^|\n]*))[ \t]*\|/) {
            label = m.1.map(MermaidFlow.quoted) ?? MermaidFlow.decoded((m.2 ?? "").trimmed[...])
        }
        if kind == "wireless", ends == ["o", "o"] { return ("vpn", false, label ?? "") }
        return (kind, ends.contains { !$0.isEmpty }, label ?? "")
    }
}
