import Foundation
import NexusCore

/// An entity relationship diagram (the type whose kinds draw in compartments and that exports
/// as Mermaid's `er` flavour, OPN-139) as Mermaid `erDiagram` text, both ways. See
/// `docs/plans/0.6-er-diagram.md`, "Mermaid".
///
/// An entity is a top-level topic and its columns the topics under it, one attribute line
/// each (`int id PK`). A relationship's cardinality is its end caps and whether it is
/// identifying its dash (`ERRelationshipNotation`), so `CUSTOMER ||--o{ ORDER : places` is a
/// relationship from CUSTOMER to ORDER with caps exactly-one and zero-or-more, solid.
public enum MermaidER {
    /// The entity relationship type: the one whose package draws compartments and exports as
    /// Mermaid's `er` flavour. Nil when no such package loaded.
    public static var type: DiagramType? {
        DiagramDescriptor.all.first { !$0.compartments.isEmpty && $0.export.mermaid == "er" }?.type
    }

    /// What a name and a text may be, as every flavour's are decided (OPN-351).
    static let rule = MermaidNames(
        reserved: [
            "accdescr", "acctitle", "class", "classdef", "end", "erdiagram", "many", "one", "style", "subgraph", "to",
        ],
        hyphens: true,
        // A name's quotes may hold neither `%` nor `\`, and a row's lexer reads from one `~` to
        // the last, in a comment too.
        alwaysCoded: ["%", "\\", "~"],
        allows: { _, word, reserved in
            // A keyword ends at a hyphen, so `to-do` is `to` and then `-do`; `u-` is a cardinality.
            // The accessibility keywords need a colon or a brace: `accTitle-log` is a name.
            guard let hyphen = word.firstIndex(of: "-") else { return true }
            let start = String(word[..<hyphen])
            return start != "u" && (!reserved.contains(start) || start.hasPrefix("acc"))
        })

    // MARK: Export

    /// Any canvas: its main and floating topics are entities, everything under one its
    /// columns. A relationship's caps that aren't cardinalities read as exactly one to zero
    /// or more; a line that isn't solid as non-identifying.
    public static func export(_ c: Canvas) -> String {
        var out = ""
        if let title = c.nodes[c.root]?.text, !title.isEmpty {
            out += "---\ntitle: \(MermaidFormat.yamlScalar(title))\n---\n"
        }
        out += "erDiagram\n"
        let tops = (c.nodes[c.root]?.children ?? []) + c.floating
        var owners: [NodeID: NodeID] = [:]
        for top in tops { for id in c.subtree(top) { owners[id] = top } }
        // Every name is unique: an entity whose name is taken, or isn't one Mermaid reads, gets
        // `E` and its id, with a number when an entity is called that too; its text is then its
        // alias, `E1["Order line"]`.
        let names: [NodeID: String] = rule.names(
            tops.map { (key: $0, name: c.nodes[$0]?.text, base: MermaidNames.base("E", $0)) })
        for top in tops {
            guard let node = c.nodes[top], let name = names[top] else { continue }
            let head = node.text == name ? name : "\(name)[\"\(rule.escaped(node.text))\"]"
            let columns = c.subtree(top).filter { $0 != top }
            if columns.isEmpty {
                out += "    \(head)\n"
                continue
            }
            out += "    \(head) {\n"
            for col in columns {
                // A row picked as a primary key is one, whether its text says so or not.
                let picked = c.nodes[col]?.nodeType == .primaryKey
                out += "        \(attribute(c.nodes[col]?.text ?? "", key: picked))\n"
            }
            out += "    }\n"
        }
        for r in c.relationships {
            guard let (a, b) = r.topics, let from = names[owners[a] ?? a], let to = names[owners[b] ?? b] else {
                continue
            }
            out += "    \(from) \(ERRelationshipNotation(r).mermaid) \(to) : \(role(r.label))\n"
        }
        return out
    }

    /// What `export` leaves out: which column a relationship ends on, once for each such end
    /// (D780). Mermaid's relationships join entities.
    static func losses(_ c: Canvas, into report: inout ExportReport) {
        for _ in MermaidFormat.endsOnRows(c) { report.skip(ERDiagramReport.columnEnd) }
    }

    /// Whether a column's type or name is a word to Mermaid as it is. One of its keys isn't,
    /// alone or before anything but a letter, a digit or `_`.
    static func isWord(_ s: String) -> Bool {
        let u = Array(s.unicodeScalars)
        guard let first = u.first, first == "*" || isWordScalar(first), !("0"..."9").contains(first), !isKey(s)
        else { return false }
        return u.allSatisfy { isWordScalar($0) || "-[]().,*".unicodeScalars.contains($0) }
    }

    private static func isWordScalar(_ u: Unicode.Scalar) -> Bool {
        u.isASCII ? MermaidNames.isWord(u) : u.value >= 0xC0 && !u.properties.isWhitespace
    }

    private static func isKey(_ s: String) -> Bool {
        let u = Array(s.unicodeScalars)
        return ERColumn.keyWords.contains(s.prefix(2).uppercased()) && (u.count == 2 || !MermaidNames.isWord(u[2]))
    }

    /// Whether a type is one to Mermaid as it is: a word, one that may be missing (`string?`),
    /// or a generic (`List~int~`).
    static func isType(_ s: String) -> Bool {
        if isWord(s) || (s.hasSuffix("?") && isWord(String(s.dropLast()))) { return true }
        return s.count(where: { $0 == "~" }) > 1 && !isKey(s)
            && s.unicodeScalars.allSatisfy { MermaidNames.isWord($0) || $0 == "~" }
    }

    /// A column's line: as typed when it is a type, a name, keys (written `PK, FK`) and a
    /// comment. Where Mermaid doesn't read its type or name as a word it has the nearest ones, and
    /// its own begin its comment (`written`). Otherwise a string column named after it, the text
    /// kept as its comment. `key`: a primary key even if the
    /// text doesn't say so.
    static func attribute(_ text: String, key: Bool = false) -> String {
        // Line breaks are spaces but in the comment.
        let quote = text.firstIndex(of: "\"") ?? text.endIndex
        let line = oneLine(String(text[..<quote])) + String(text[quote...])
        var col: ERColumn
        if let read = ERColumn(line) {
            col = read
            col.comment = col.comment.map(quoted)
            if !isType(col.type) || !isWord(col.name) { col = written(read) }
        } else {
            let name = nearest(oneLine(text), fallback: "column")
            col = ERColumn(type: "string", name: name, comment: quoted(text))
        }
        if key, !col.isPrimaryKey { col.keys.insert("PK", at: 0) }
        return col.text
    }

    /// A relationship's label: a word as it is, anything else quoted (`""` when empty).
    static func role(_ label: String) -> String { rule.isName(label) ? label : "\"\(quoted(label))\"" }

    static func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    /// A label or a comment, which Mermaid lets be empty.
    static func quoted(_ s: String) -> String { s.isEmpty ? "" : rule.escaped(s) }

    // MARK: Import

    /// An entity at the start of `s`: its name (a word, dots included, or quoted), its alias
    /// (`p[Person]`, `a ["Customer Account"]`) and the text after them.
    static func entity(at s: Substring) -> (name: String, alias: String?, rest: Substring)? {
        let name: String
        var rest: Substring
        if let m = s.prefixMatch(of: /"([^"]+)"/) {
            name = String(m.1)
            rest = s[m.range.upperBound...]
        } else {
            let word = s.prefix { c in
                c.isASCII ? c.isLetter || c.isNumber || "_-*.".contains(c) : !c.isWhitespace
            }
            guard let first = word.first, first != "." else { return nil }
            name = String(word)
            rest = s[word.endIndex...]
        }
        guard let m = rest.prefixMatch(of: /[ \t]*\[\s*(?:"(?<aq>[^"]*)"|(?<a>[^\]"]*?))\s*\]/) else {
            return (name, nil, rest)
        }
        rest = rest[m.range.upperBound...]
        return (name, (m.aq ?? m.a).map { rule.decoded(String($0)) }, rest)
    }

    /// The name of the subgraph a line opens (`subgraph sales`, `subgraph sales [Sales team]`).
    static func subgraph(_ line: String) -> String? {
        guard let m = line.prefixMatch(of: /(?i)subgraph[ \t]+/),
            let head = entity(at: line[m.range.upperBound...])
        else { return nil }
        let after = head.rest.trimmed
        return after.isEmpty || after == ";" || (after.hasPrefix("[") && after.hasSuffix("]")) ? head.name : nil
    }

    /// Reads `erDiagram` text (its header line already read) as an entity relationship
    /// diagram. Nil when no such type is loaded: the caller reports Mermaid ER as unsupported.
    static func parse(_ lines: [String], title: String, report: inout ImportReport) -> ICanvas? {
        guard let type = self.type else { return nil }
        let edgeKinds = DiagramDescriptor[type].kit?.edgeKinds ?? []
        var order: [String] = []
        var text: [String: String] = [:]
        var columns: [String: [String]] = [:]
        var links: [ICanvas.Link] = []
        var open: String?
        // The open block's lines, read together when it closes: Mermaid's lexer takes a line
        // break in a block as a space, so `int id` and `PK` on the next line are one column.
        var block: [Substring] = []
        // Whether the open block is inside a quoted comment, which may hold `}` and line breaks.
        var quoted = false
        var inDescription = false
        // Subgraphs: the names of all, how many are open here, and the entities that have a
        // statement of their own and so aren't a subgraph's name in a relationship.
        var subgraphs = Set<String>()
        var depth = 0
        var own = Set<String>()
        var declared = Set<String>()
        func declare(_ name: String, _ alias: String? = nil) {
            if declared.insert(name).inserted { order.append(name) }
            if let alias { text[name] = alias }
        }
        // A body's text: its columns, or the text as it is when it isn't columns.
        func body(_ entity: String, _ s: Substring) {
            let s = s.trimmed
            guard !s.isEmpty else { return }
            columns[entity, default: []] += attributes(s)?.map(\.text) ?? [rule.decoded(s)]
        }
        // A block's lines: their columns read as one text, or line by line when they aren't
        // columns together (each line's text kept as it is when it isn't columns).
        func close(_ entity: String) {
            let whole = block.map { $0.trimmed }.filter { !$0.isEmpty }.joined(separator: " ")
            if let cols = attributes(whole) {
                columns[entity, default: []] += cols.map(\.text)
            } else {
                for line in block { body(entity, line) }
            }
            block = []
            open = nil
            quoted = false
        }
        for raw in lines {
            var l = raw.trimmed
            if inDescription {
                if l.hasSuffix("}") { inDescription = false }
                continue
            }
            if let entity = open {
                let line = Substring(l)
                if let end = closingBrace(line, quoted: &quoted) {
                    block.append(line[..<end])
                    close(entity)
                } else {
                    block.append(line)
                }
                continue
            }
            if let name = subgraph(l) {
                report.skip(ERDiagramReport.subgraph)
                subgraphs.insert(name)
                depth += 1
                continue
            }
            // `end` closes a subgraph, after a statement on its line too. One that closes
            // nothing isn't Mermaid's, and no entity.
            if let m = l.wholeMatch(of: /(?i)(?:(.*)[ \t])?end/), depth > 0 || m.1 == nil {
                if depth == 0 { report.skip(ERDiagramReport.statement) } else { depth -= 1 }
                l = m.1.map { $0.trimmed } ?? ""
                if l.isEmpty { continue }
            }
            // `accTitle: …`, `accDescr: …` and `accDescr { … }` over any number of lines.
            // Only with its `:` or `{`: `accTitle-log` is an entity.
            if let acc = l.prefixMatch(of: /^(?:accTitle\s*:|accDescr\s*(?::|(?<brace>\{)))/) {
                report.skip(ERDiagramReport.accessibility)
                if acc.brace != nil, !l.hasSuffix("}") { inDescription = true }
                continue
            }
            if let (name, alias, following) = entity(at: Substring(l)) {
                var rest = following
                // `CUSTOMER:::important`: a style class.
                if let css = rest.prefixMatch(of: /\s*:::\s*[\w\-]+/) {
                    report.skip(ERDiagramReport.styling)
                    rest = rest[css.range.upperBound...]
                }
                let after = rest.trimmed
                if after.isEmpty {
                    own.insert(name)
                    declare(name, alias)
                    continue
                }
                // `NAME {`, `NAME {}` or `NAME { int id PK }`: columns may share the brace's line.
                if after.hasPrefix("{") {
                    own.insert(name)
                    declare(name, alias)
                    let inside = Substring(after).dropFirst()
                    open = name
                    if let end = closingBrace(inside, quoted: &quoted) {
                        block = [inside[..<end]]
                        close(name)
                    } else {
                        block = [inside]
                    }
                    continue
                }
                if let (notation, tail) = ERRelationshipNotation.prefix(of: Substring(after)),
                    let other = entity(at: Substring(tail.trimmed))
                {
                    declare(name, alias)
                    declare(other.name, other.alias)
                    var label = other.rest
                    // `B:::vip : owns`: the target's style class isn't its label.
                    if let css = label.prefixMatch(of: /\s*:::\s*[\w\-]+/) {
                        report.skip(ERDiagramReport.styling)
                        label = label[css.range.upperBound...]
                    }
                    var role = label.trimmed
                    if role.hasPrefix(":") { role = String(role.dropFirst()).trimmed }
                    if role.count >= 2, role.hasPrefix("\""), role.hasSuffix("\"") {
                        role = String(role.dropFirst().dropLast())
                    }
                    let kind = edgeKinds.first { $0.ends == notation.ends }
                    var link = ICanvas.Link(from: name, to: other.name, label: rule.decoded(role), kind: kind?.id)
                    link.ends = notation.ends
                    link.dash = notation.dash
                    link.line = kind?.line ?? "elbow"
                    link.width = kind?.width
                    link.labelStyle = kind?.labelStyle
                    link.color = "theme"
                    links.append(link)
                    continue
                }
            }
            let word = l.split(separator: " ").first.map(String.init) ?? l
            if ["direction", "style", "classDef", "class"].contains(word) {
                report.skip(ERDiagramReport.styling)
            } else {
                report.skip(ERDiagramReport.statement)
            }
        }
        // A block the text never closed.
        if let entity = open { close(entity) }
        // A relationship to a subgraph has nothing here to end on.
        subgraphs.subtract(own)
        links.removeAll { link in
            guard subgraphs.contains(link.from) || subgraphs.contains(link.to) else { return false }
            report.skip(ERDiagramReport.statement)
            return true
        }
        var root = ITopic(title)
        root.children = order.filter { !subgraphs.contains($0) }.map { name in
            var t = ITopic(text[name] ?? rule.decoded(name), ref: name)
            t.children = (columns[name] ?? []).map { ITopic($0) }
            return t
        }
        var ic = ICanvas(title: title, root: root)
        ic.type = type
        ic.links = links
        return ic
    }

    /// A column whose type or name isn't a word to Mermaid (`int pk`, `List<int> 2nd`): the nearest that
    /// are, with its own at the start of the comment, in coded backticks: `int _pk PK "#96;int pk#96;"`.
    /// Mermaid 11.17 and later read a word in backticks; 10.9 and 11.12 refuse it (OPN-404).
    static func written(_ col: ERColumn) -> ERColumn {
        let own = "#96;\(rule.escaped(col.type, .word)) \(rule.escaped(col.name, .word))#96;"
        return ERColumn(
            type: oldWord(col.type), name: oldWord(col.name), keys: col.keys,
            comment: own + (col.comment.map { " \(quoted($0))" } ?? ""))
    }

    /// The column whose own type and name begin its comment as it is written; any other as it is.
    private static func own(_ col: ERColumn, comment: String?) -> ERColumn {
        guard let m = comment?.wholeMatch(of: /#96;([^ ]+) ([^ ]+)#96;(?: (.*))?/.dotMatchesNewlines()) else {
            return col
        }
        let read = ERColumn(
            type: rule.decoded(String(m.1)), name: rule.decoded(String(m.2)), keys: col.keys,
            comment: m.3.map { rule.decoded(String($0)) })
        let (type, name) = (oldWord(read.type), oldWord(read.name))
        return (type, name) == (col.type, col.name) && ERColumn(read.text) == read ? read : col
    }

    /// `s` where every version of Mermaid reads it as a word, else the nearest that is.
    private static func oldWord(_ s: String) -> String {
        s.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_\-\[\]()]*/) != nil && !isKey(s) ? s : nearest(s, fallback: "_")
    }

    /// `s` with `_` for each character but ASCII letters and digits, and before a digit or a key.
    private static func nearest(_ s: String, fallback: String) -> String {
        var name = String(s.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "_" })
        if name.isEmpty { name = fallback }
        if let f = name.first, (!f.isLetter && f != "_") || isKey(name) { name = "_" + name }
        return name
    }

    /// The attributes in an entity body's text, as Mermaid's grammar reads them: each a type,
    /// a name, keys and a quoted comment, separated by spaces or line breaks, so one line may
    /// hold several (`int id PK "who" string name`). Comments are read, then decoded, so an
    /// encoded quote stays in the comment. A type or name in backticks may be anything (one of
    /// Mermaid's keys, `2nd`), but nil when a column's text couldn't hold it, a space in it for
    /// one, and nil when the text isn't attributes.
    static func attributes(_ s: String) -> [ERColumn]? {
        // Words, words in backticks and quoted comments, each marked when a comma came before it.
        enum Mark { case word, ticked, quoted }
        var tokens: [(text: String, mark: Mark, comma: Bool)] = []
        var i = s.startIndex
        var comma = false
        while i < s.endIndex {
            let ch = s[i]
            if ch == " " || ch == "\t" {
                i = s.index(after: i)
            } else if ch == "," {
                comma = true
                i = s.index(after: i)
            } else if ch == "\"" {
                guard let close = s[s.index(after: i)...].firstIndex(of: "\"") else { return nil }
                tokens.append((String(s[s.index(after: i)..<close]), .quoted, comma))
                comma = false
                i = s.index(after: close)
            } else if ch == "`", let close = s[s.index(after: i)...].firstIndex(of: "`") {
                tokens.append((rule.decoded(String(s[s.index(after: i)..<close])), .ticked, comma))
                comma = false
                i = s.index(after: close)
            } else {
                let end = min(ERColumn.wordEnd(s[i...]), s[i...].firstIndex(of: "\"") ?? s.endIndex)
                tokens.append((String(s[i..<end]), .word, comma))
                comma = false
                i = end
            }
        }
        var out: [ERColumn] = []
        var t = 0
        while t < tokens.count {
            guard t + 1 < tokens.count else { return nil }
            let (type, name) = (tokens[t], tokens[t + 1])
            guard type.mark != .quoted, name.mark != .quoted, !type.comma, !name.comma else { return nil }
            var col = ERColumn(type: type.text, name: name.text)
            t += 2
            // Keys follow the name, commas only between them.
            while t < tokens.count, tokens[t].mark == .word, !(col.keys.isEmpty && tokens[t].comma),
                ERColumn.keyWords.contains(tokens[t].text.uppercased())
            {
                col.keys.append(tokens[t].text.uppercased())
                t += 1
            }
            if t < tokens.count, tokens[t].mark == .quoted, !tokens[t].comma {
                col.comment = rule.decoded(tokens[t].text)
                col = own(col, comment: tokens[t].text)
                t += 1
            }
            if t < tokens.count, tokens[t].comma { return nil }
            if type.mark == .ticked || name.mark == .ticked, ERColumn(col.text) != col { return nil }
            out.append(col)
        }
        return out
    }

    /// Where a block closes in `s`: its first `}` outside a quoted comment. `quoted` carries
    /// whether a comment is open from one line to the next.
    static func closingBrace(_ s: Substring, quoted: inout Bool) -> Substring.Index? {
        for i in s.indices {
            if s[i] == "\"" {
                quoted.toggle()
            } else if s[i] == "}", !quoted {
                return i
            }
        }
        return nil
    }
}

extension MermaidFormat.Flavour {
    /// Read as the entity relationship type, when it's loaded (OPN-139).
    public static let er = MermaidFormat.Flavour(
        "er", headers: ["erDiagram"], opens: { $0.hasPrefix("erdiagram") }, write: { MermaidER.export($0) },
        read: { MermaidER.parse($0, title: $1, report: &$2) }, losses: { MermaidER.losses($0, into: &$1) })
}
