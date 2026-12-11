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
        if let col = ERColumn(line), isWord(col.type), isWord(col.name) { return col.text }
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
        func declare(_ name: String, _ alias: String? = nil) {
            if !order.contains(name) { order.append(name) }
            if let alias { text[name] = alias }
        }
        for raw in lines {
            let l = raw.trimmed
            if let entity = open {
                if l == "}" {
                    open = nil
                } else if !l.isEmpty {
                    columns[entity, default: []].append(ERColumn(decode(l))?.text ?? decode(l))
                }
                continue
            }
            if var (name, alias, rest) = entity(at: Substring(l)) {
                // `CUSTOMER:::important`: a style class.
                if let css = rest.prefixMatch(of: /\s*:::\s*[\w\-]+/) {
                    report.skip("Mermaid styling and direction")
                    rest = rest[css.range.upperBound...]
                }
                let after = rest.trimmed
                if after.isEmpty || after == "{" || after.replacingOccurrences(of: " ", with: "") == "{}" {
                    declare(name, alias)
                    if after == "{" { open = name }
                    continue
                }
                if let (notation, tail) = ERRelationshipNotation.prefix(of: Substring(after)),
                    let other = entity(at: Substring(tail.trimmed))
                {
                    declare(name, alias)
                    declare(other.name, other.alias)
                    var label = other.rest.trimmed
                    if label.hasPrefix(":") { label = String(label.dropFirst()).trimmed }
                    if label.count >= 2, label.hasPrefix("\""), label.hasSuffix("\"") {
                        label = String(label.dropFirst().dropLast())
                    }
                    let kind = edgeKinds.first { $0.ends == notation.ends }
                    var link = ICanvas.Link(from: name, to: other.name, label: decode(label), kind: kind?.id)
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
            } else if ["accTitle", "accDescr", "accTitle:", "accDescr:"].contains(word) {
                report.skip("Mermaid accessibility title and description")
            } else {
                report.skip("ER diagram statement")
            }
        }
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

    static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "#quot;", with: "\"").replacingOccurrences(of: "<br/>", with: " ")
    }
}
