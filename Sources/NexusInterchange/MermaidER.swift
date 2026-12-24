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
        // Every name is unique: an entity whose name is taken, or isn't one Mermaid reads,
        // gets `E` and its id (other characters as `_`), with a number when an entity is
        // called that too; its text is then its alias, `E1["Order line"]`.
        var names: [NodeID: String] = [:]
        var used = Set<String>()
        let literal = Set(tops.compactMap { c.nodes[$0]?.text }.filter(isName))
        for top in tops {
            let text = c.nodes[top]?.text ?? ""
            var name = isName(text) ? text : ""
            if name.isEmpty || used.contains(name) {
                let safe = String(top.rawValue.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
                name = "E\(safe)"
                var n = 2
                while used.contains(name) || literal.contains(name) {
                    name = "E\(safe)_\(n)"
                    n += 1
                }
            }
            names[top] = name
            used.insert(name)
        }
        for top in tops {
            guard let node = c.nodes[top], let name = names[top] else { continue }
            let head = node.text == name ? name : "\(name)[\"\(quoted(node.text))\"]"
            let columns = c.subtree(top).filter { $0 != top }
            if columns.isEmpty {
                out += "    \(head)\n"
                continue
            }
            out += "    \(head) {\n"
            for col in columns { out += "        \(attribute(c.nodes[col]?.text ?? ""))\n" }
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

    /// An entity name Mermaid reads without quotes.
    static func isName(_ s: String) -> Bool { s.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_\-]*/) != nil }

    /// A type or a column name as Mermaid reads it.
    static func isWord(_ s: String) -> Bool { s.wholeMatch(of: /[*A-Za-z_][A-Za-z0-9_\-\[\]()]*/) != nil }

    /// A column's line: as typed when it is Mermaid's (`int id PK "comment"`, keys written
    /// `PK, FK`); otherwise a string column named after it, the text kept as its comment.
    static func attribute(_ text: String) -> String {
        let line = oneLine(text)
        if var col = ERColumn(line), isWord(col.type), isWord(col.name) {
            col.comment = col.comment.map(quoted)
            return col.text
        }
        var name = String(line.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "_" })
        if name.isEmpty { name = "column" }
        if let f = name.first, !f.isLetter, f != "_" { name = "_" + name }
        return ERColumn(type: "string", name: name, comment: quoted(line)).text
    }

    /// A relationship's label: a word as it is, anything else quoted (`""` when empty).
    static func role(_ label: String) -> String {
        let l = oneLine(label)
        return isName(l) ? l : "\"\(quoted(l))\""
    }

    static func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    static func quoted(_ s: String) -> String { oneLine(s).replacingOccurrences(of: "\"", with: "#quot;") }

    // MARK: Import

    /// An entity at the start of `s`: its name (a word, or quoted), its alias (`p[Person]`,
    /// `a["Customer Account"]`) and the text after them.
    static func entity(at s: Substring) -> (name: String, alias: String?, rest: Substring)? {
        let pattern =
            /^(?:"(?<q>[^"]+)"|(?<w>[\p{L}\p{N}_\-]+))(?:\[\s*(?:"(?<aq>[^"]*)"|(?<a>[^\]"]*?))\s*\])?/
        guard let m = s.prefixMatch(of: pattern) else { return nil }
        let name = String(m.q ?? m.w ?? "")
        let alias = (m.aq ?? m.a).map { decode(String($0)) }
        return (name, alias, s[m.range.upperBound...])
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
        func declare(_ name: String, _ alias: String? = nil) {
            if !order.contains(name) { order.append(name) }
            if let alias { text[name] = alias }
        }
        // A body's text: its columns, or the text as it is when it isn't columns.
        func body(_ entity: String, _ s: Substring) {
            let s = s.trimmed
            guard !s.isEmpty else { return }
            columns[entity, default: []] += attributes(s)?.map(\.text) ?? [decode(s)]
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
            let l = raw.trimmed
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
            // `accTitle: …`, `accDescr: …` and `accDescr { … }` over any number of lines.
            // Only with its `:` or `{`: `accTitle-log` is an entity.
            if let acc = l.prefixMatch(of: /^(?:accTitle\s*:|accDescr\s*(?::|(?<brace>\{)))/) {
                report.skip("Mermaid accessibility title and description")
                if acc.brace != nil, !l.hasSuffix("}") { inDescription = true }
                continue
            }
            if let (name, alias, following) = entity(at: Substring(l)) {
                var rest = following
                // `CUSTOMER:::important`: a style class.
                if let css = rest.prefixMatch(of: /\s*:::\s*[\w\-]+/) {
                    report.skip("Mermaid styling and direction")
                    rest = rest[css.range.upperBound...]
                }
                let after = rest.trimmed
                if after.isEmpty {
                    declare(name, alias)
                    continue
                }
                // `NAME {`, `NAME {}` or `NAME { int id PK }`: columns may share the brace's line.
                if after.hasPrefix("{") {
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
                        report.skip("Mermaid styling and direction")
                        label = label[css.range.upperBound...]
                    }
                    var role = label.trimmed
                    if role.hasPrefix(":") { role = String(role.dropFirst()).trimmed }
                    if role.count >= 2, role.hasPrefix("\""), role.hasSuffix("\"") {
                        role = String(role.dropFirst().dropLast())
                    }
                    let kind = edgeKinds.first { $0.ends == notation.ends }
                    var link = ICanvas.Link(from: name, to: other.name, label: decode(role), kind: kind?.id)
                    link.ends = notation.ends
                    link.dash = notation.dash
                    link.line = kind?.line ?? "straight"
                    link.width = kind?.width
                    link.labelStyle = kind?.labelStyle
                    link.color = "theme"
                    links.append(link)
                    continue
                }
            }
            let word = l.split(separator: " ").first.map(String.init) ?? l
            if ["direction", "style", "classDef", "class"].contains(word) {
                report.skip("Mermaid styling and direction")
            } else {
                report.skip("ER diagram statement")
            }
        }
        // A block the text never closed.
        if let entity = open { close(entity) }
        var root = ITopic(title)
        root.children = order.map { name in
            var t = ITopic(text[name] ?? name, ref: name)
            t.children = (columns[name] ?? []).map { ITopic($0) }
            return t
        }
        var ic = ICanvas(title: title, root: root)
        ic.type = type
        ic.links = links
        return ic
    }

    /// The attributes in an entity body's text, as Mermaid's grammar reads them: each a type,
    /// a name, keys and a quoted comment, separated by spaces or line breaks, so one line may
    /// hold several (`int id PK "who" string name`). Comments are read, then decoded, so an
    /// encoded quote stays in the comment. Nil when the text isn't attributes.
    static func attributes(_ s: String) -> [ERColumn]? {
        // Words and quoted comments, each marked when a comma came before it.
        var tokens: [(text: String, quoted: Bool, comma: Bool)] = []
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
                tokens.append((String(s[s.index(after: i)..<close]), true, comma))
                comma = false
                i = s.index(after: close)
            } else {
                let end = s[i...].firstIndex { $0 == " " || $0 == "\t" || $0 == "," || $0 == "\"" } ?? s.endIndex
                tokens.append((String(s[i..<end]), false, comma))
                comma = false
                i = end
            }
        }
        var out: [ERColumn] = []
        var t = 0
        while t < tokens.count {
            guard t + 1 < tokens.count else { return nil }
            let (type, name) = (tokens[t], tokens[t + 1])
            guard !type.quoted, !name.quoted, !type.comma, !name.comma else { return nil }
            var col = ERColumn(type: type.text, name: name.text)
            t += 2
            // Keys follow the name, commas only between them.
            while t < tokens.count, !tokens[t].quoted, !(col.keys.isEmpty && tokens[t].comma),
                ERColumn.keyWords.contains(tokens[t].text.uppercased())
            {
                col.keys.append(tokens[t].text.uppercased())
                t += 1
            }
            if t < tokens.count, tokens[t].quoted, !tokens[t].comma {
                col.comment = decode(tokens[t].text)
                t += 1
            }
            if t < tokens.count, tokens[t].comma { return nil }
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

    static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "#quot;", with: "\"").replacingOccurrences(of: "<br/>", with: " ")
    }
}
