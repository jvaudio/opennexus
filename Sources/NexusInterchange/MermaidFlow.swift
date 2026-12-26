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
    static func export(_ canvas: Canvas) -> String {
        let c = canvas.rejoined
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
            // By what it is, since a topic's id may be a zone's name in the text (`zone_z1`).
            let ref = c.textRef(e)
            return e.zone == nil && e.boundary == nil ? names[.topic(NodeID(ref))] : names[.group(ref)]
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

    /// Reads a flowchart's text (its header line already read). Throws on one too large to be a diagram.
    static func parse(_ lines: [String], title: String, report: inout ImportReport) throws -> ICanvas {
        let words = MermaidFlowReader.Dialect(
            statement: statement, namesStatements: true, styling: StateDiagramReport.clicks)
        let reader = try MermaidFlowReader(lines, words, title: title, report: report)
        report = reader.report
        var g = MermaidFormat.Graph()
        // A name that is a subgraph's is never a node, wherever it was first read.
        let nodes = reader.vertices.sorted { $0.value.place < $1.value.place }
            .filter { reader.subgraphs[$0.key] == nil }
        for (ref, v) in nodes { g.node(ref, v.text, v.shape.flatMap { shapes[$0] }) }
        g.edges = reader.links.map { ($0.from, $0.to, $0.label, ["wireless", "vpn"].contains($0.kind)) }
        g.subgraphs = Set(reader.subgraphs.keys)
        var canvas = MermaidFormat.graphCanvas(g, title: title, type: .flowchart)
        // Each node is in its subgraph and in every one around that, `maxDepth` at the most.
        var held: [String: [String]] = [:]
        for (ref, v) in nodes {
            var at = v.parent
            while let here = at {
                held[here, default: []].append(ref)
                at = reader.subgraphs[here]?.parent
            }
        }
        canvas.groups = reader.subgraphs.sorted { $0.value.place < $1.value.place }.map { ref, s in
            // A subgraph with no title is written with a blank one.
            ICanvas.Group(refs: held[ref] ?? [], title: s.title == " " ? "" : s.title, ref: ref)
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
/// Text in quotes is read whole, so a `;` or a bracket in it ends nothing. A statement that can't be
/// read is left out by itself: what shares its line is kept (D907).
///
/// The text may be anybody's, so the time it takes grows with its length and no faster: nothing here
/// looks through the rest of the text, or of a line, once for each statement.
struct MermaidFlowReader {
    /// The most subgraphs one inside another. Each needs room for its title and edge around the last,
    /// so nobody can read a diagram anywhere near this deep, and a boundary lists every topic in it.
    static let maxDepth = 100
    /// The most lines. `A & B --> C & D` is four, so a short text can ask for billions; Mermaid itself
    /// stops at 500 unless told otherwise.
    static let maxLinks = 50_000
    /// How many statements that can't be read are named in the report; the rest are counted.
    static let maxNamed = 20

    /// What a kind of diagram makes of a flowchart's style classes, and what it calls the rest.
    struct Dialect {
        /// What a style class that says a node's kind or a subgraph's meaning begins with; nil where
        /// none does.
        var classPrefix: String?
        /// The style class that marks the diagram, which isn't reported.
        var mark: String?
        /// The report's lines for a statement that can't be read, and for styling.
        var statement: String
        /// Whether the report has such a statement's own text.
        var namesStatements = false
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
        /// How many it is in, and itself.
        var depth: Int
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
    private let patterns = Patterns()
    /// Where the statement being read begins.
    private var start: Substring.Index
    private var refused = 0
    /// Why the text can't be a diagram, once that is known.
    private var tooLarge: String?
    /// Where a search for the end of something found none, by what it looked for: another that starts
    /// there needn't look.
    private var missed: [String: Range<Substring.Index>] = [:]

    /// Reads all of `lines`, those after the header.
    init(_ lines: [String], _ dialect: Dialect, title: String, report: ImportReport) throws {
        rest = lines.joined(separator: "\n")[...]
        start = rest.startIndex
        self.report = report
        self.dialect = dialect
        read()
        if let tooLarge { throw ImportError.invalid(title, tooLarge) }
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

    /// Leaves out the statement being read, up to its end, and reports it.
    private mutating func refuse() {
        skipStatement()
        refused += 1
        guard dialect.namesStatements, refused <= Self.maxNamed else { return report.skip(dialect.statement) }
        let text = rest.base[start..<rest.startIndex].trimmed
        report.skip(CoreText.f("Flowchart statement: %@", text.count > 60 ? text.prefix(60) + "…" : text))
    }

    /// The grammar's pieces. Made once for a text: a pattern is compiled where it is written.
    private struct Patterns {
        let comment = /%%[^\n]*/
        let end = /end(?=[ \t]*(?:\n|;|%%|$))/
        let direction = /direction[ \t]+(?:TB|TD|BT|LR|RL)\b[^\n;]*/
        let classDef = /classDef[ \t]+([^\s;]+)/
        let classes = /class[ \t]+([^\s,;]+(?:[ \t]*,[ \t]*[^\s,;]+)*)[ \t]+([\w\-]+)[^\n;]*/
        let styling = /(style|linkStyle|click)[ \t]+/
        let accessibility = /acc(?:Title|Descr)[ \t]*:[^\n]*/
        let description = /accDescr[ \t]*\{[^}]*\}?/
        let subgraph = /subgraph(?![\w\-])[ \t]*/
        let quoted = /"([^"]*)"/
        let title = /[^\n;]+/
        let titled = /([^\s\[\];"]+)[ \t]*\[/
        let quotedTitle = /[ \t]*"([^"]*)"[ \t]*\]/
        let hidden = /[ \t]*~{3,}/
        let and = /[ \t]*&/
        let name = /[ \t]*((?:[\p{L}\p{N}\p{M}_.\/!#$'*+,?`\\]|-(?![\-.])|&(?=[^\s&])|:(?!::)|%(?!%))+)/
        let label = /label[ \t]*:[ \t]*"([^"]*)"/
        let classOf = /:::([\w\-]+)/
        let quotedText = /[ \t]*"([^"]*)"[ \t]*/
        let edgeName = /[ \t]*\w+@(?=[<ox]?[\-=])/
        let line = /[ \t]*([<ox]?)(?:-{2,}|(={2,})|(-\.+-))([>ox]?)/
        let thinEnd = /-{2,}([>ox]?)/
        let thickEnd = /={2,}([>ox]?)/
        let dotted = /[ \t]*([<ox]?)-\./
        let dottedEnd = /\.+-([>ox]?)/
        let quotedLabel = /[ \t]*\|[ \t]*"([^"]*)"[ \t]*\|/
        let bar = /[ \t]*\|/
    }

    /// Goes to the end of a statement: its line's, or a `;` that isn't in quotes. `hasCodes`: nor one
    /// that ends a character code (`#35;`), which a style's `#f00;` isn't.
    private mutating func skipStatement(hasCodes: Bool = true) {
        var i = rest.startIndex
        var quotesClose = true
        /// Whether the characters before this one are a code's.
        var inCode = false
        while i < rest.endIndex, rest[i] != "\n" {
            let c = rest[i]
            if c == ";", !(hasCodes && inCode && rest[rest.index(before: i)] != "#") { break }
            inCode = c == "#" || (inCode && (c == "_" || c.isLetter || c.isNumber))
            i = rest.index(after: i)
            if c == "\"", quotesClose {
                let end = rest[i...].firstIndex { $0 == "\"" || $0 == "\n" } ?? rest.endIndex
                quotesClose = end < rest.endIndex && rest[end] == "\""
                if quotesClose { i = rest.index(after: end) }
            }
        }
        rest = rest[i...]
    }

    /// Takes the text up to the first of `ends` on this line, and it; nil, with nothing taken, when there
    /// is none, or a quote comes first where text can't have one.
    private mutating func take(upTo ends: [String], quotes: Bool = true) -> (text: Substring, end: String)? {
        let key = ends.joined(separator: " ") + (quotes ? "" : " \"")
        if missed[key]?.contains(rest.startIndex) == true { return nil }
        let firsts = ends.compactMap(\.first)
        var i = rest.startIndex
        while i < rest.endIndex, rest[i] != "\n", quotes || rest[i] != "\"" {
            if firsts.contains(rest[i]), let end = ends.first(where: { rest[i...].hasPrefix($0) }) {
                let text = rest[..<i]
                rest = rest[i...].dropFirst(end.count)
                return (text, end)
            }
            i = rest.index(after: i)
        }
        missed[key] = rest.startIndex..<i
        return nil
    }

    /// Whether a whole statement ends here: at a line's end, a semicolon or a comment.
    private var isAtEnd: Bool {
        let next = rest.drop { $0 == " " || $0 == "\t" }
        return next.first.map { $0 == "\n" || $0 == ";" } ?? true || next.hasPrefix("%%")
    }

    /// The next character but blanks. Asked before a pattern that can't begin with it is tried.
    private var next: Character? { rest.first { $0 != " " && $0 != "\t" } }

    private mutating func read() {
        while tooLarge == nil {
            rest = rest.drop { $0.isWhitespace || $0 == ";" }
            if rest.isEmpty { return }
            start = rest.startIndex
            if !keyword(), !subgraph() { chain() }
        }
    }

    /// A statement that isn't about a node or a link: reported, but for a subgraph's end,
    /// comments and our own classes.
    private mutating func keyword() -> Bool {
        // The letters they begin with: most statements are none of these.
        guard let first = rest.first, "%edcsla".contains(first) else { return false }
        if take(patterns.comment) != nil { return true }
        if take(patterns.end) != nil {
            if open.popLast() == nil { refuse() }
            return true
        }
        if take(patterns.direction) != nil {
            report.skip(dialect.styling)
            return true
        }
        if let m = take(patterns.classDef) {
            skipStatement(hasCodes: false)
            if String(m.1) != dialect.mark { report.skip(dialect.styling) }
            return true
        }
        if let m = take(patterns.classes) {
            // One line for a statement, however many it styles, where no class is ours.
            if dialect.classPrefix == nil {
                report.skip(dialect.styling)
            } else {
                for ref in m.1.split(separator: ",") { style(ref.trimmed, String(m.2)) }
            }
            return true
        }
        if let m = take(patterns.styling) {
            skipStatement(hasCodes: m.1 == "click")
            report.skip(StateDiagramReport.clicks)
            return true
        }
        if take(patterns.accessibility) != nil || take(patterns.description) != nil {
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
        guard take(patterns.subgraph) != nil else { return false }
        place += 1
        // Never a name Mermaid reads: it has a space.
        var ref = "subgraph \(place)"
        var title = ""
        if let (name, text) = titled() {
            ref = name
            title = text
        } else if let m = take(patterns.quoted) {
            title = MermaidFlow.quoted(m.1)
        } else if let m = take(patterns.title) {
            title = MermaidFlow.decoded(m.trimmed[...])
            // A title of nothing but blanks names nothing: it keeps the name made up for it.
            if !m.trimmed.isEmpty, !m.trimmed.contains(where: \.isWhitespace) { ref = m.trimmed }
        }
        // How deep the text is here, and how deep the subgraph is: one may be opened again in itself, or
        // further out than it was first named.
        let depth = 1 + (open.last.flatMap { subgraphs[$0]?.depth } ?? 0)
        guard open.count < Self.maxDepth, subgraphs[ref] != nil || depth <= Self.maxDepth else {
            tooLarge = "its subgraphs are more than \(Self.maxDepth) deep"
            return true
        }
        if subgraphs[ref] == nil {
            subgraphs[ref] = Subgraph(title: title, place: place, parent: open.last, depth: depth)
        }
        open.append(ref)
        if !isAtEnd { refuse() }
        return true
    }

    /// A subgraph's `name["Title"]` or `name [Title]`.
    private mutating func titled() -> (name: String, title: String)? {
        let start = rest
        guard let name = take(patterns.titled) else { return nil }
        if let m = take(patterns.quotedTitle) { return (String(name.1), MermaidFlow.quoted(m.1)) }
        if let text = take(upTo: ["]"])?.text { return (String(name.1), MermaidFlow.decoded(text.trimmed[...])) }
        rest = start
        return nil
    }

    /// `A["Text"]:::class --- B & C ---|label| D`. A line that isn't one is reported before
    /// anything in it is taken for a node.
    private mutating func chain() {
        let known = classes.count
        guard var from = nodes() else {
            classes.removeSubrange(known...)
            return refuse()
        }
        var named = from
        var made: [Link] = []
        var bent = 0
        var hidden = false
        while !isAtEnd {
            let isHidden = next == "~" && take(patterns.hidden) != nil
            let line = isHidden ? nil : self.line()
            guard isHidden || line != nil, let to = nodes() else {
                classes.removeSubrange(known...)
                return refuse()
            }
            if let line {
                guard links.count + made.count + from.count * to.count <= Self.maxLinks else {
                    tooLarge = "it has more than \(Self.maxLinks) lines"
                    return
                }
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
        while next == "&", take(patterns.and) != nil {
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
                patterns.name)
        else { return nil }
        var out = Named(ref: String(m.1))
        if let data = shapeData() {
            if let label = data.firstMatch(of: patterns.label) {
                out.text = MermaidFlow.quoted(label.1)
            }
        } else {
            (out.text, out.shape) = shape() ?? (nil, nil)
        }
        while rest.hasPrefix(":::"), let m = take(patterns.classOf) {
            style(out.ref, String(m.1))
        }
        return out
    }

    /// What is in a node's `@{ shape: rect, label: "Text" }`, which may be on several lines.
    private mutating func shapeData() -> Substring? {
        guard rest.hasPrefix("@{"), missed["@{"]?.contains(rest.startIndex) != true else { return nil }
        let inside = rest.dropFirst(2)
        var i = inside.startIndex
        while i < inside.endIndex, inside[i] != "}" {
            let isQuote = inside[i] == "\""
            i = inside.index(after: i)
            if isQuote {
                guard let end = inside[i...].firstIndex(of: "\"") else { break }
                i = inside.index(after: end)
            }
        }
        guard i < inside.endIndex, inside[i] == "}" else {
            missed["@{"] = rest.startIndex..<i
            return nil
        }
        rest = inside[inside.index(after: i)...]
        return inside[..<i]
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
            if next == "\"", let m = take(patterns.quotedText) {
                for close in b.close where take(close) {
                    return (MermaidFlow.quoted(m.1), Self.name(b.open, close))
                }
            } else if let (text, close) = take(upTo: b.close) {
                return (MermaidFlow.decoded(text.trimmed[...]), Self.name(b.open, close))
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
        // A bracket that wasn't closed: no line begins with one.
        guard let next, !"[({".contains(next) else { return nil }
        // An edge's own name (`A e1@--- B`).
        _ = take(patterns.edgeName)
        if let m = take(patterns.line) {
            kind = m.2 != nil ? "trunk" : m.3 != nil ? "wireless" : "link"
            ends = [m.1, m.4]
            let drawn = m.0.trimmed
            if m.4.isEmpty, drawn.hasSuffix("--"), !drawn.hasSuffix("---"), m.3 == nil {
                guard let (text, end) = middle("--", patterns.thinEnd) else { return nil }
                label = text
                ends[1] = end
            } else if m.4.isEmpty, drawn.hasSuffix("=="), !drawn.hasSuffix("===") {
                guard let (text, end) = middle("==", patterns.thickEnd) else { return nil }
                label = text
                ends[1] = end
            }
        } else if let m = take(patterns.dotted), let (text, end) = middle(".-", patterns.dottedEnd) {
            kind = "wireless"
            ends = [m.1, end]
            label = text
        } else {
            return nil
        }
        if label == nil, let m = take(patterns.quotedLabel) {
            label = MermaidFlow.quoted(m.1)
        } else if label == nil {
            let start = rest
            if take(patterns.bar) != nil, let text = take(upTo: ["|"])?.text {
                label = MermaidFlow.decoded(text.trimmed[...])
            } else {
                rest = start
            }
        }
        if kind == "wireless", ends == ["o", "o"] { return ("vpn", false, label ?? "") }
        return (kind, ends.contains { !$0.isEmpty }, label ?? "")
    }
    /// The label in a line's middle, `-- label ---`, and the line's far end.
    private mutating func middle(_ rejoins: String, _ far: Regex<(Substring, Substring)>) -> (String, Substring)? {
        if let m = take(patterns.quotedText) { return take(far).map { (MermaidFlow.quoted(m.1), $0.1) } }
        let start = rest
        guard let text = take(upTo: [rejoins], quotes: false)?.text, !text.isEmpty else { return nil }
        // What the text came up to begins the rest of the line.
        rest = start[text.endIndex...]
        return take(far).map { (MermaidFlow.decoded(text.trimmed[...]), $0.1) }
    }
}
