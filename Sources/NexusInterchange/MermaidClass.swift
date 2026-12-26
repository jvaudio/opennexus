import Foundation
import NexusCore

/// A class diagram (the type whose kinds draw in compartments, OPN-138) as Mermaid
/// `classDiagram` text, both ways. See `docs/plans/0.6-uml-class.md`, "Mermaid".
///
/// The class diagram's relationship kinds are Mermaid's own: `-->` association, `--|>`
/// inheritance, `..|>` realization, `..>` dependency, `o--` aggregation, `*--` composition.
/// A relationship is stored from its source (the subclass, the implementing class, the user,
/// the whole) to its target, and written that way round.
public enum MermaidClass {
    /// The arrow each kind is written with, from the relationship's source.
    public static let arrows: [(kind: String, arrow: String)] = [
        ("association", "-->"), ("inheritance", "--|>"), ("realization", "..|>"), ("dependency", "..>"),
        ("aggregation", "o--"), ("composition", "*--"),
    ]

    /// The stereotype each class kind is written with.
    public static let annotations: [(kind: NodeType, annotation: String)] = [
        ("interface", "interface"), ("abstract", "abstract"), ("enum", "enumeration"),
    ]

    /// The class diagram type: the one whose package draws compartments and exports as Mermaid's
    /// `class` flavour. Nil when no such package loaded.
    public static var type: DiagramType? {
        DiagramDescriptor.all.first { !$0.compartments.isEmpty && $0.export.mermaid == "class" }?.type
    }

    /// What a name and a text may be, as every flavour's are decided (OPN-351).
    static let rule = MermaidNames(
        reserved: [
            "_blank", "_parent", "_self", "_top", "accDescr", "accTitle", "call", "callback", "class", "classDef",
            "classDiagram", "click", "cssClass", "href", "link", "namespace", "note", "o", "style",
        ], caseSensitive: true)

    // MARK: Export

    public static func export(_ c: Canvas) -> String {
        var out = ""
        if let title = c.nodes[c.root]?.text, !title.isEmpty {
            out += "---\ntitle: \(MermaidFormat.yamlScalar(title))\n---\n"
        }
        out += "classDiagram\n"
        let parents = c.parentMap()
        let tops = c.compartmentTops
        let owners = c.compartmentOwners(parents: parents)
        // Every name is unique: a class whose name is taken, or isn't one, gets `C` and its id,
        // with a number when a class is called that too.
        let names: [NodeID: String] = rule.names(
            tops.map { top in
                (key: top, name: identifier(c.nodes[top]?.text ?? "")?.name, base: MermaidNames.base("C", top))
            })
        for top in tops {
            guard let node = c.nodes[top], let name = names[top] else { continue }
            var head = "class "
            if let n = identifier(node.text), n.name == name {
                head += n.generic.map { "\(name)~\($0)~" } ?? name
            } else {
                head += "\(name)[\"\(rule.escaped(node.text))\"]"
            }
            let kind = DiagramCatalog.effectiveType(top, in: c, parents: parents)
            let annotation = annotations.first { $0.kind == kind }?.annotation
            let members = c.subtree(top).filter { $0 != top }
            if annotation == nil && members.isEmpty {
                out += "    \(head)\n"
                continue
            }
            out += "    \(head) {\n"
            if let annotation { out += "        <<\(annotation)>>\n" }
            for m in members { out += "        \(member(c.nodes[m]?.text ?? ""))\n" }
            out += "    }\n"
        }
        for r in c.relationships {
            guard let (a, b) = r.topics, let from = names[owners[a] ?? a], let to = names[owners[b] ?? b] else {
                continue
            }
            let arrow = arrows.first { $0.kind == r.kind }?.arrow ?? "-->"
            out += "    \(from) \(arrow) \(to)" + (r.label.isEmpty ? "" : " : \(rule.escaped(r.label, .line))") + "\n"
        }
        for top in tops {
            guard let note = c.nodes[top]?.note?.text, !note.isEmpty, let name = names[top] else { continue }
            out += "    note for \(name) \"\(rule.escaped(note))\"\n"
        }
        if let note = c.nodes[c.root]?.note?.text, !note.isEmpty {
            out += "    note \"\(rule.escaped(note))\"\n"
        }
        return out
    }

    /// What `export` leaves out of a class diagram: which member a relationship ends on, once for
    /// each such end (D881). Mermaid's relationships join classes.
    static func losses(_ c: Canvas, into report: inout ExportReport) {
        guard !DiagramDescriptor[c.type].compartments.isEmpty else { return }
        for _ in MermaidFormat.endsOnRows(c) { report.skip(ClassDiagramReport.memberEnd) }
    }

    /// `Name` or `Name<T>` as Mermaid writes a class's name: the identifier and its generic. Nil
    /// for any other text, one of Mermaid's words and a generic it would misread included.
    static func identifier(_ text: String) -> (name: String, generic: String?)? {
        guard let m = text.wholeMatch(of: /([A-Za-z_][A-Za-z0-9_]*)(?:<([^<>~"\n]+)>)?/) else { return nil }
        let (name, generic) = (String(m.1), m.2.map(String.init))
        guard rule.isName(name), generic.map({ rule.escaped($0) == $0 }) ?? true else { return nil }
        return (name, generic)
    }

    /// A member's line: its generics as Mermaid writes them (`List<int>` is `List~int~`), and
    /// codes for what Mermaid would misread.
    static func member(_ s: String) -> String {
        rule.escaped(s, .member).replacing(/<([^<>]*)>/) { "~\($0.1)~" }
    }

    /// A member's text from its line. A `~` that opens it and has no partner is its visibility.
    static func memberText(_ line: String) -> String {
        let visible = line.hasPrefix("~") && line.count(where: { $0 == "~" }) % 2 == 1
        let rest = String(visible ? line.dropFirst() : line[...])
        let written = rest.replacing(/~([^~]*)~/) { "#60;\($0.1)#62;" }
        return rule.decoded(visible ? "~" + written : written)
    }

    /// `List~int~` back to `List<int>`.
    static func ungenerics(_ s: String) -> String {
        s.replacing(/~([^~]*)~/) { "<\($0.1)>" }
    }

    // MARK: Import

    /// Each arrow Mermaid has: the kind it means and whether its source is on the right
    /// (`Animal <|-- Dog`: Dog inherits Animal). Longest first, so `<|--` isn't read as `<--`.
    static let readArrows: [(arrow: String, kind: String, reversed: Bool)] = [
        ("<|--", "inheritance", true), ("--|>", "inheritance", false), ("<|..", "realization", true),
        ("..|>", "realization", false), ("*--", "composition", false), ("--*", "composition", true),
        ("o--", "aggregation", false), ("--o", "aggregation", true), ("-->", "association", false),
        ("<--", "association", true), ("..>", "dependency", false), ("<..", "dependency", true),
        ("--", "association", false), ("..", "dependency", false),
    ]

    /// Reads `classDiagram` text (its header line already read) as a class diagram. Nil when
    /// no class diagram type is loaded: the caller reads it as before.
    static func parse(_ lines: [String], title: String, report: inout ImportReport) -> ICanvas? {
        guard let type = self.type else { return nil }
        var order: [String] = []
        var text: [String: String] = [:]
        var kinds: [String: NodeType] = [:]
        var members: [String: [String]] = [:]
        var notes: [String: [String]] = [:]
        var rootNotes: [String] = []
        var links: [ICanvas.Link] = []
        // Open braces: a class's body (its name) or a namespace (nil).
        var open: [String?] = []
        var declared = Set<String>()
        func declare(_ id: String) { if declared.insert(id).inserted { order.append(id) } }
        let edgeKinds = DiagramDescriptor[type].kit?.edgeKinds ?? []
        let name = /[A-Za-z_][\w]*/
        // An arrow has a line in it (`-` or `.`), so `Dog : +bark()` isn't `D o g`.
        let relation =
            /^(?<a>[A-Za-z_]\w*)\s*(?:"(?<ca>[^"]*)"\s*)?(?<arrow>[<>|*o()]*[\-.](?:[<>|*.\-()]|o(?!\w))*)\s*(?:"(?<cb>[^"]*)"\s*)?(?<b>[A-Za-z_]\w*)\s*(?::\s*(?<label>.*))?$/

        for raw in lines {
            var l = raw.trimmed
            if l == "}" {
                _ = open.popLast()
                continue
            }
            if let current = open.last, let cls = current {
                if let a = l.wholeMatch(of: /<<\s*(.+?)\s*>>/) {
                    annotate(cls, String(a.1), &kinds, &report)
                } else if !l.isEmpty {
                    members[cls, default: []].append(memberText(l))
                }
                continue
            }
            if l.hasPrefix("namespace ") {
                report.skip(CoreText.t("Mermaid class namespaces (their classes are kept)"))
                open.append(nil)
                continue
            }
            if let m = l.wholeMatch(of: /<<\s*(.+?)\s*>>\s*([A-Za-z_]\w*)/) {
                declare(String(m.2))
                annotate(String(m.2), String(m.1), &kinds, &report)
                continue
            }
            if l.hasPrefix("class ") {
                l = String(l.dropFirst(6)).trimmed
                let opens = l.hasSuffix("{")
                if opens { l = String(l.dropLast()).trimmed }
                if let css = l.range(of: ":::") {
                    report.skip(CoreText.t("Mermaid styling and click handlers"))
                    l = String(l[..<css.lowerBound]).trimmed
                }
                guard let n = l.prefixMatch(of: name) else {
                    report.skip(CoreText.t("Class diagram statement"))
                    continue
                }
                let id = String(n.output)
                var rest = l[n.range.upperBound...].trimmed
                var generic: String?
                if let g = rest.prefixMatch(of: /~([^~]*)~/) {
                    generic = String(g.1)
                    rest = String(rest[g.range.upperBound...]).trimmed
                }
                declare(id)
                if let label = rest.wholeMatch(of: /\[\s*"?(.*?)"?\s*\]/) {
                    text[id] = rule.decoded(String(label.1))
                } else if text[id] == nil {
                    text[id] = generic.map { "\(id)<\(ungenerics($0))>" } ?? id
                }
                if opens { open.append(id) }
                continue
            }
            if let m = l.wholeMatch(of: /note\s+for\s+([A-Za-z_]\w*)\s+"(.*)"/) {
                notes[String(m.1), default: []].append(rule.decoded(String(m.2)))
                continue
            }
            if let m = l.wholeMatch(of: /note\s+"(.*)"/) {
                rootNotes.append(rule.decoded(String(m.1)))
                continue
            }
            if let m = l.wholeMatch(of: relation) {
                let arrow = String(m.arrow)
                guard let read = readArrows.first(where: { $0.arrow == arrow }) else {
                    report.skip(
                        arrow.contains("()")
                            ? CoreText.t("Lollipop interfaces")
                            : CoreText.t("Two-way relationships and arrows a class diagram doesn’t have"))
                    continue
                }
                if arrow == "--" || arrow == ".." {
                    report.approximate(CoreText.t("Plain links (kept as an association or a dependency)"))
                }
                let (a, b) = (String(m.a), String(m.b))
                declare(a)
                declare(b)
                let (from, to) = read.reversed ? (b, a) : (a, b)
                // Cardinality has no field: it reads as part of the label.
                let fromCard = read.reversed ? m.cb : m.ca
                let toCard = read.reversed ? m.ca : m.cb
                let label = m.label.map { rule.decoded(String($0).trimmed) } ?? ""
                var words: [String] = []
                if let f = fromCard { words.append(String(f)) }
                if !label.isEmpty { words.append(label) } else if fromCard != nil && toCard != nil { words.append("→") }
                if let t = toCard { words.append(String(t)) }
                var link = ICanvas.Link(from: from, to: to, label: words.joined(separator: " "), kind: read.kind)
                if let k = edgeKinds.first(where: { $0.id == read.kind }) {
                    link.line = k.line
                    link.ends = k.ends
                    link.dash = k.dash
                    link.width = k.width
                    link.labelStyle = k.labelStyle
                }
                link.color = "theme"
                links.append(link)
                continue
            }
            if let colon = l.firstIndex(of: ":"), let n = l[..<colon].trimmed.wholeMatch(of: name) {
                let id = String(n.output)
                declare(id)
                members[id, default: []].append(memberText(l[l.index(after: colon)...].trimmed))
                continue
            }
            let word = l.split(separator: " ").first.map(String.init) ?? l
            if ["direction", "style", "classDef", "cssClass", "click", "link", "callback"].contains(word) {
                report.skip(CoreText.t("Mermaid styling and click handlers"))
                continue
            }
            report.skip(CoreText.t("Class diagram statement"))
        }
        var root = ITopic(title)
        if !rootNotes.isEmpty { root.note = rootNotes.joined(separator: "\n") }
        root.children = order.map { id in
            var t = ITopic(text[id] ?? id, ref: id)
            t.nodeType = kinds[id]
            t.children = (members[id] ?? []).map { ITopic($0) }
            if let n = notes[id] { t.note = n.joined(separator: "\n") }
            return t
        }
        var ic = ICanvas(title: title, root: root)
        ic.type = type
        ic.links = links
        return ic
    }

    static func annotate(
        _ id: String, _ annotation: String, _ kinds: inout [String: NodeType], _ report: inout ImportReport
    ) {
        let a = annotation.lowercased()
        if let k = annotations.first(where: { $0.annotation == a })?.kind ?? (a == "enum" ? "enum" : nil) {
            kinds[id] = k
        } else {
            report.skip(CoreText.t("Class annotations other than interface, abstract and enumeration"))
        }
    }
}

extension MermaidFormat.Flavour {
    /// Read as the class diagram type, when it's loaded (OPN-138); as a map of classes before.
    public static let `class` = MermaidFormat.Flavour(
        "class", headers: ["classDiagram", "classDiagram-v2"], opens: { $0.hasPrefix("classdiagram") },
        write: { MermaidFormat.classDiagram($0) },
        read: {
            MermaidClass.parse($0, title: $1, report: &$2) ?? MermaidFormat.classParse($0, title: $1, report: &$2)
        }, losses: { MermaidClass.losses($0, into: &$1) })
}
