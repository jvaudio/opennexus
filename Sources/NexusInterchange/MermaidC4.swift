import Foundation
import NexusCore

/// A C4 diagram (the type that exports as Mermaid's `c4` flavour, OPN-141) as Mermaid's
/// `C4Context`, `C4Container` or `C4Component`, both ways (D747). See
/// `docs/plans/0.6-c4-diagram.md`, "Mermaid".
///
/// Mermaid gives an element's name, technology and description an argument each. Here they are
/// the lines of one text, as C4 draws them (`ElementText`), and a relationship's technology ends
/// its label (`RelationshipText`), so nothing is added to the saved model (D771).
public enum MermaidC4 {
    /// The C4 type: the one whose package exports as Mermaid's `c4` flavour. Nil when no such
    /// package loaded.
    public static var type: DiagramType? {
        DiagramDescriptor.all.first { $0.export.mermaid == "c4" }?.type
    }

    /// Mermaid's word for each kind of element, by the kind's id.
    static let elements: [(kind: NodeType, macro: String)] = [
        ("person", "Person"), ("externalPerson", "Person_Ext"), ("system", "System"),
        ("externalSystem", "System_Ext"), ("container", "Container"), ("db", "ContainerDb"),
        ("queue", "ContainerQueue"), ("externalContainer", "Container_Ext"), ("component", "Component"),
        ("externalComponent", "Component_Ext"),
    ]

    /// The architecture icons that are a person or somebody else's system. Any other kind of
    /// another type is written as a container.
    static let icons: [NodeType: String] = ["actor": "Person", "saas": "System_Ext"]

    /// Mermaid's word for each boundary C4 has, by its meaning. Any other boundary is a
    /// `Boundary` with its meaning as its type.
    static let boundaries: [(meaning: String, macro: String)] = [
        ("enterprise", "Enterprise_Boundary"), ("system", "System_Boundary"), ("container", "Container_Boundary"),
    ]

    /// The other meanings a `Boundary`'s type can say.
    static let meanings: Set<String> = ["group", "zone", "region", "vpc", "subnet", "trust"]

    /// What a name and a text may be, as every flavour's are decided (D785). Mermaid puts the whole
    /// diagram in a boundary it calls `global`.
    static let rule = MermaidNames(
        reserved: ["global"], caseSensitive: true, separator: "", codesColonPairs: false)
    /// The `title` line, which ends at a `#` to Mermaid 11.
    static let titleRule = MermaidNames(reserved: [], alwaysCoded: ["#"])

    /// What a comment that holds a relationship Mermaid can't draw begins with.
    static let note = "%% OpenNexus: "

    /// The tag that marks a relationship with no arrowheads, which Mermaid draws with one: it has no
    /// other kind (OPN-399).
    static let lineTag = "openNexus-line"

    // MARK: Text

    /// An element's text in its parts: its name on the first line, its technology in brackets on
    /// the second (a container's or a component's), and its description under them.
    struct ElementText: Equatable {
        var name: String
        var technology = ""
        var description = ""

        init(name: String, technology: String = "", description: String = "") {
            self.name = name
            self.technology = technology
            self.description = description
        }

        /// `text` in its parts; all of it the name where the parts wouldn't make it again.
        init(_ text: String, hasTechnology: Bool) {
            let text = text.replacingOccurrences(of: "\r\n", with: "\n")
            var rest = text.components(separatedBy: "\n")[...]
            name = rest.removeFirst()
            if hasTechnology, let line = rest.first, line.hasPrefix("["), line.hasSuffix("]"), line.count > 2 {
                technology = String(line.dropFirst().dropLast())
                rest.removeFirst()
            }
            description = rest.joined(separator: "\n")
            if self.text != text { self = ElementText(name: text) }
        }

        var text: String {
            var lines = [name]
            if !technology.isEmpty { lines.append("[\(technology)]") }
            if !description.isEmpty { lines.append(description) }
            return lines.joined(separator: "\n")
        }
    }

    /// A relationship's label in its parts: `Reads from [JDBC]`.
    struct RelationshipText: Equatable {
        var label: String
        var technology = ""

        init(label: String, technology: String = "") {
            self.label = label
            self.technology = technology
        }

        /// `text` in its parts; all of it the label unless it ends in brackets.
        init(_ text: String) {
            self.init(label: text)
            guard text.hasSuffix("]") else { return }
            // Back to the bracket that opens the last one.
            var depth = 0
            guard
                let open = text.indices.reversed().first(where: { i in
                    if text[i] == "]" { depth += 1 }
                    if text[i] == "[" { depth -= 1 }
                    return depth == 0
                })
            else { return }
            let inside = String(text[text.index(after: open)...].dropLast())
            let before = text[..<open]
            let parts = RelationshipText(
                label: String(before.hasSuffix(" ") ? before.dropLast() : before), technology: inside)
            if !inside.isEmpty, !inside.contains(where: \.isNewline), parts.text == text { self = parts }
        }

        var text: String {
            technology.isEmpty ? label : label.isEmpty ? "[\(technology)]" : "\(label) [\(technology)]"
        }
    }

    // MARK: Export

    /// Any canvas. Its topics are elements (its root too, where that isn't the title); its
    /// boundaries and zones are boundaries, nested when one holds another. A topic under another
    /// is related to it, as the canvas draws it.
    public static func export(_ c: Canvas) -> String {
        let outline = MermaidOutline(c)
        let parents = c.parentMap()
        var macros: [NodeID: String] = [:]
        var texts: [NodeID: ElementText] = [:]
        for id in outline.topics {
            let kind = DiagramCatalog.effectiveType(id, in: c, parents: parents)
            let macro =
                elements.first { $0.kind == kind }?.macro ?? kind.flatMap { icons[$0] } ?? "Container"
            macros[id] = macro
            texts[id] = ElementText(c.nodes[id]?.text ?? "", hasTechnology: hasTechnology(macro))
        }
        let meaning = Dictionary(
            c.boundaries.map { (c.textRef(.boundary($0.id)), $0.meaning) }, uniquingKeysWith: { a, _ in a })
        let names = rule.names(outline.items(topic: "Element", group: "Boundary") { texts[$0]?.name ?? "" })

        /// A quoted argument for each text, those after the last that isn't empty left out.
        func arguments(_ texts: [String]) -> String {
            let used = texts.prefix((texts.lastIndex { !$0.isEmpty } ?? -1) + 1)
            return used.map { $0.isEmpty ? ", \"\"" : ", \"\(rule.escaped($0))\"" }.joined()
        }
        func element(_ id: NodeID) -> String {
            guard let macro = macros[id], let t = texts[id] else { return "" }
            let rest = hasTechnology(macro) ? [t.technology, t.description] : [t.description]
            let name = t.name.isEmpty ? "" : rule.escaped(t.name)
            return "\(macro)(\(names[.topic(id)] ?? ""), \"\(name)\"\(arguments(rest)))"
        }
        var used = Set(macros.values)
        /// The lines of a boundary's body, or the diagram's.
        func body(_ nodes: [NodeID], _ groups: [EndGroup]) -> [String] {
            var out: [String] = []
            for x in outline.inside(nodes, groups) {
                if let id = x.id {
                    out.append(element(id))
                } else if let g = x.group {
                    let means = meaning[g.ref] ?? "group"
                    let macro = boundaries.first { $0.meaning == means }?.macro
                    let head = "\(names[.group(g.ref)] ?? ""), \"\(rule.escaped(g.title))\""
                    out.append(macro.map { "\($0)(\(head)) {" } ?? "Boundary(\(head)\(arguments([means]))) {")
                    out += body(g.nodes, g.groups).map { "    " + $0 } + ["}"]
                    used.insert(macro ?? "Boundary")
                }
            }
            return out
        }

        var relationships: [Line] = []
        for id in outline.topics {
            guard let p = parents[id], let a = names[.topic(p)], let b = names[.topic(id)] else { continue }
            relationships.append(Line(macro: "Rel", from: a, to: b, text: c.nodes[id]?.edgeLabel ?? ""))
        }
        for r in c.relationships {
            let ends = [r.from, r.to].map { e in e.topic.map { names[.topic($0)] } ?? names[.group(c.textRef(e))] }
            guard let a = ends[0], let b = ends[1] else { continue }
            // The arrow is what says which way it goes, whichever end was drawn first.
            let arrows = r.ends.map { $0 != "none" }
            var line = Line(macro: arrows == [true, true] ? "BiRel" : "Rel", from: a, to: b, text: r.label)
            if arrows == [true, false] { (line.from, line.to) = (b, a) }
            line.hasNoArrow = arrows == [false, false]
            // Mermaid 11 draws nothing of a diagram with a relationship that ends on a boundary, so
            // that one is a comment, which `parse` reads back.
            line.isNote = r.from.topic == nil || r.to.topic == nil
            relationships.append(line)
        }
        let lines =
            body(outline.loose, outline.groups)
            + Line.apart(relationships).map { l in
                let t = RelationshipText(l.text)
                let tag = l.hasNoArrow ? ", $tags=\"\(lineTag)\"" : ""
                return (l.isNote ? note : "")
                    + "\(l.macro)(\(l.from), \(l.to), \"\(rule.escaped(t.label))\"\(arguments([t.technology]))\(tag))"
            }
        // Mermaid refuses a diagram with nothing in it.
        var heading: [String] = []
        if let title = outline.title, !title.isEmpty || lines.isEmpty {
            heading = ["title \(titleRule.escaped(title, .line))"]
        }
        let level =
            used.contains { $0.hasPrefix("Component") }
            ? "C4Component" : used.contains { $0.hasPrefix("Container") } ? "C4Container" : "C4Context"
        return level + "\n" + (heading + lines).map { "    \($0)\n" }.joined()
    }

    /// A relationship as it is written.
    private struct Line {
        var macro: String
        var from: String
        var to: String
        var text: String
        var hasNoArrow = false
        var isNote = false

        /// Mermaid 11 draws one relationship from an element to another, the last of them. So a
        /// second is written from its other end, as `Rel_Back`, when nothing else runs that way
        /// (OPN-397). A third stays as it is: Mermaid 13 draws it.
        static func apart(_ lines: [Line]) -> [Line] {
            var lines = lines
            var taken: [[String]: Int] = [:]
            for (i, l) in lines.enumerated() where !l.isNote {
                // `BiRel` has no form from the other end that keeps which was first.
                if let at = taken[[l.from, l.to]], lines[at].macro == "BiRel" || l.macro != "BiRel" { continue }
                taken[[l.from, l.to]] = i
            }
            for (i, l) in lines.enumerated() where !l.isNote && l.macro == "Rel" {
                guard taken[[l.from, l.to]] != i, taken[[l.to, l.from]] == nil else { continue }
                taken[[l.to, l.from]] = i
                (lines[i].macro, lines[i].from, lines[i].to) = ("Rel_Back", l.to, l.from)
            }
            return lines
        }
    }

    /// Whether Mermaid's word takes a technology before the description.
    static func hasTechnology(_ macro: String) -> Bool {
        macro.hasPrefix("Container") || macro.hasPrefix("Component")
    }

    // MARK: Import

    /// What the import report says of a C4 diagram's text that isn't kept as written.
    static var statement: String { CoreText.t("C4 diagram statement") }
    static var shapes: String { CoreText.t("C4 database and queue shapes (the elements are kept)") }
    static var boundaryTypes: String { CoreText.t("C4 boundary types (the boundaries are kept)") }
    static var extras: String { CoreText.t("C4 sprites, tags and links") }
    static var relationshipNotes: String { CoreText.t("Descriptions on C4 relationships") }
    static var boundaryNotes: String { CoreText.t("Descriptions on C4 boundaries") }
    static var otherArguments: String { CoreText.t("Other C4 arguments") }

    /// Reads a C4 diagram's text (its header line already read). Nil when no such type is loaded.
    static func parse(_ lines: [String], title: String, report: inout ImportReport) throws -> ICanvas? {
        guard let type = self.type else { return nil }
        var reader = Reader(rest: lines.joined(separator: "\n")[...], report: report)
        reader.read()
        if reader.isTooDeep {
            throw ImportError.invalid(title, "its boundaries are more than \(MermaidFlowReader.maxDepth) deep")
        }
        report = reader.report

        // What is in each boundary, and under nil what is in none, as placed.
        var held: [String?: [MermaidNesting.Item]] = [:]
        for (ref, e) in reader.elements { held[e.parent, default: []].append(.init(ref: ref, place: e.place)) }
        for (ref, b) in reader.boundaries {
            held[b.parent, default: []].append(.init(ref: ref, place: b.place, isGroup: true))
        }
        guard !MermaidNesting.isTooDeep(reader.boundaries.keys, parent: { reader.boundaries[$0]?.parent }) else {
            throw ImportError.invalid(title, "its boundaries are more than \(MermaidNesting.maxDepth) deep")
        }
        // The topics as placed, those of each boundary where that is; its own group comes before the ones
        // in it.
        var groups: [ICanvas.Group] = []
        var topics: [ITopic] = []
        MermaidNesting.walk { parent in
            (held[parent] ?? []).sorted { $0.place < $1.place }
        } visit: { ref in
            guard let e = reader.elements[ref] else { return }
            var t = ITopic(e.text, ref: ref)
            t.nodeType = e.kind
            topics.append(t)
        } enter: { ref in
            var g = ICanvas.Group(refs: [], title: reader.boundaries[ref]?.title ?? "", ref: ref)
            g.meaning = reader.boundaries[ref]?.meaning
            groups.append(g)
            return .init(group: groups.count - 1, first: topics.count)
        } leave: { _, at in
            groups[at.group].refs = topics[at.first...].compactMap(\.ref)
        }
        let title = reader.title.flatMap { $0.isEmpty ? nil : $0 } ?? title
        var root = ITopic(title)
        root.children = topics
        var ic = ICanvas(title: title, root: root)
        // The title isn't an element: pasting leaves it out.
        ic.synthesizedRoot = true
        ic.type = type
        ic.groups = groups
        let kinds = DiagramDescriptor[type].kit?.edgeKinds ?? []
        ic.links = reader.links.map { l in
            var link = l
            let kind = kinds.first { $0.id == l.kind } ?? kinds.first
            link.kind = kind?.id
            link.line = kind?.line
            link.ends = l.ends ?? kind?.ends
            link.dash = kind?.dash
            link.width = kind?.width
            link.labelStyle = kind?.labelStyle
            link.color = "theme"
            return link
        }
        return ic
    }

    private struct Element {
        var text: String
        var kind: NodeType
        var place: Int
        /// The boundary it is in; nil in the diagram itself.
        var parent: String?
    }

    private struct Box {
        var title: String
        var meaning: String
        var place: Int
        var parent: String?
    }

    /// Reads statements one after another. Text in quotes is read whole, so a bracket, a comma
    /// or a line break in it ends nothing.
    private struct Reader {
        var rest: Substring
        var report: ImportReport
        var title: String?
        /// Elements and boundaries by the name they have in the text. An element and a boundary may
        /// have the same one.
        var elements: [String: Element] = [:]
        var boundaries: [String: Box] = [:]
        var links: [ICanvas.Link] = []
        /// The boundaries open here, outermost first.
        var open: [String] = []
        var place = 0
        /// Whether more boundaries are open at once than are read (D908).
        var isTooDeep = false

        /// Takes `pattern` from the start of the text.
        mutating func take<T>(_ pattern: Regex<T>) -> T? {
            guard let m = rest.prefixMatch(of: pattern) else { return nil }
            rest = rest[m.range.upperBound...]
            return m.output
        }

        mutating func take(_ text: String) -> Bool {
            guard rest.hasPrefix(text) else { return false }
            rest = rest.dropFirst(text.count)
            return true
        }

        mutating func read() {
            while !isTooDeep {
                rest = rest.drop(while: \.isWhitespace)
                if rest.isEmpty { return }
                let start = rest
                if take(MermaidC4.note) {
                    note()
                    continue
                }
                if !keyword(), !statement() {
                    report.skip(MermaidC4.statement)
                    rest = start.drop { $0 != "\n" }
                }
            }
        }

        /// The rest of a comment of ours: one relationship, on its own line. Anybody can write one, so
        /// anything else in it is reported and changes nothing (OPN-399).
        mutating func note() {
            let line = rest.prefix { $0 != "\n" }
            let after = rest[line.endIndex...]
            let known = (links, report)
            rest = line
            if line.prefixMatch(of: /(?:Bi)?Rel[ \t]*\(/) == nil || !statement() || !rest.allSatisfy(\.isWhitespace) {
                (links, report) = known
                report.skip(MermaidC4.statement)
            }
            rest = after
        }

        /// A line that isn't an element, a boundary or a relationship.
        mutating func keyword() -> Bool {
            if take(/%%[^\n]*/) != nil { return true }
            if take("}") { return open.popLast() != nil }
            if let m = take(/title(?:[ \t]+([^\n]*))?(?=\n|$)/) {
                title = MermaidC4.titleRule.decoded((m.1.map(String.init) ?? "").trimmed)
                return true
            }
            if take(/accDescription[ \t][^\n]*/) != nil || take(/acc(?:Title|Descr)[ \t]*:[^\n]*/) != nil
                || take(/accDescr[ \t]*\{[^}]*\}?/) != nil
            {
                report.skip(StateDiagramReport.accessibility)
                return true
            }
            if take(/direction[ \t]+(?:TB|BT|LR|RL)\b[^\n]*/) != nil {
                report.skip(StateDiagramReport.styling)
                return true
            }
            return false
        }

        /// `Name(argument, …)`, and a boundary's `{`. False when it isn't one Mermaid has, or can't be
        /// read.
        mutating func statement() -> Bool {
            guard let name = take(/([A-Za-z_][A-Za-z0-9_]*)[ \t]*\(/).map({ String($0.1) }),
                let arguments = arguments()
            else { return false }
            if name.hasPrefix("Update") {
                guard ["UpdateElementStyle", "UpdateRelStyle", "UpdateLayoutConfig"].contains(name) else {
                    return false
                }
                report.skip(StateDiagramReport.styling)
                return true
            }
            if let m = name.wholeMatch(of: /(Person|System|Container|Component)(Db|Queue)?(_Ext)?/) {
                return element(name, nearest: "\(m.1)\(m.3 ?? "")", arguments)
            }
            let own = MermaidC4.boundaries.map(\.macro)
            if (own + ["Boundary", "Deployment_Node", "Node", "Node_L", "Node_R"]).contains(name) {
                return boundary(name, arguments)
            }
            return relationship(name, arguments)
        }

        /// An argument: its text, and its name when it has one (`$techn="Java"`).
        struct Argument {
            var name: String?
            var value: String
        }

        /// The arguments up to the closing parenthesis, which is taken; nil when it isn't there.
        mutating func arguments() -> [Argument]? {
            var out: [Argument] = []
            while true {
                rest = rest.drop(while: \.isWhitespace)
                if take(")") { return out }
                if let m = take(/"([^"]*)"/) {
                    out.append(Argument(value: MermaidC4.rule.decoded(String(m.1))))
                } else if let m = take(/\$([^=,)"\s]*)[ \t]*=[ \t]*"([^"]*)"/) {
                    out.append(Argument(name: String(m.1), value: MermaidC4.rule.decoded(String(m.2))))
                } else if let m = take(/[^,)"\n]*/) {
                    out.append(Argument(value: MermaidC4.rule.decoded(m.trimmed)))
                }
                rest = rest.drop(while: \.isWhitespace)
                if take(",") { continue }
                return take(")") ? out : nil
            }
        }

        /// Each argument by what it is: its own name, else that of its place in `slots`. `named` have
        /// no place. Sprites, tags and links are reported, and so is any it has no name for.
        mutating func fields(_ arguments: [Argument], _ slots: [String], named: [String] = []) -> [String: String] {
            var out: [String: String] = [:]
            for (i, a) in arguments.enumerated() {
                if let name = a.name ?? (i < slots.count ? slots[i] : nil), (slots + named).contains(name) {
                    out[name] = a.value
                } else if !a.value.isEmpty {
                    report.skip(MermaidC4.otherArguments)
                }
            }
            for name in ["sprite", "tags", "link"] where out[name]?.isEmpty == false { report.skip(MermaidC4.extras) }
            return out
        }

        static let tail = ["sprite", "tags", "link"]

        mutating func element(_ macro: String, nearest: String, _ arguments: [Argument]) -> Bool {
            guard let kind = MermaidC4.elements.first(where: { $0.macro == macro || $0.macro == nearest }) else {
                return false
            }
            let exact = MermaidC4.elements.first { $0.macro == macro }
            let hasTechnology = MermaidC4.hasTechnology(macro)
            let f = fields(arguments, ["alias", "label"] + (hasTechnology ? ["techn"] : []) + ["descr"] + Self.tail)
            guard let ref = f["alias"], !ref.isEmpty else { return false }
            if exact == nil { report.approximate(MermaidC4.shapes) }
            var text = ElementText(
                name: f["label"] ?? ref, technology: Self.line(f["techn"] ?? ""), description: f["descr"] ?? "")
            // The first line is the name, so with more under it the name is one line.
            if !text.technology.isEmpty || !text.description.isEmpty { text.name = Self.line(text.name) }
            place += 1
            elements[ref] = Element(
                text: text.text, kind: (exact ?? kind).kind, place: elements[ref]?.place ?? place, parent: open.last)
            return true
        }

        /// `s` on one line.
        static func line(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ") }

        mutating func boundary(_ macro: String, _ arguments: [Argument]) -> Bool {
            guard take(/\s*\{/) != nil else { return false }
            guard open.count < MermaidFlowReader.maxDepth else {
                isTooDeep = true
                return true
            }
            let own = MermaidC4.boundaries.first { $0.macro == macro }?.meaning
            let isNode = macro.contains("Node")
            let f = fields(
                arguments,
                ["alias", "label"] + (own == nil ? ["type"] : []) + (isNode ? ["descr", "sprite"] : [])
                    + ["tags", "link"], named: ["descr", "sprite"])
            if f["descr"]?.isEmpty == false { report.skip(MermaidC4.boundaryNotes) }
            let ref = f["alias"] ?? ""
            var meaning = own ?? "group"
            if own == nil, let type = f["type"]?.lowercased(), !["", "boundary"].contains(type) {
                if MermaidC4.meanings.contains(type) || MermaidC4.boundaries.contains(where: { $0.meaning == type }) {
                    meaning = type
                } else {
                    report.approximate(MermaidC4.boundaryTypes)
                }
            } else if isNode {
                report.approximate(MermaidC4.boundaryTypes)
            }
            place += 1
            // Opened again, it is the same one, where it was.
            boundaries[ref] = Box(
                title: f["label"] ?? ref, meaning: meaning, place: boundaries[ref]?.place ?? place,
                parent: boundaries[ref] == nil ? open.last : boundaries[ref]?.parent)
            open.append(ref)
            return true
        }

        mutating func relationship(_ macro: String, _ arguments: [Argument]) -> Bool {
            let index = macro == "RelIndex" ? ["index"] : []
            guard !index.isEmpty || macro.wholeMatch(of: /BiRel|Rel(?:_(?:U|Up|D|Down|L|Left|R|Right|Back))?/) != nil
            else { return false }
            let hasNoArrow = arguments.contains { $0.name == "tags" && $0.value == MermaidC4.lineTag }
            let f = fields(
                arguments.filter { !hasNoArrow || $0.name != "tags" },
                index + ["from", "to", "label", "techn", "descr"] + Self.tail)
            guard let from = f["from"], let to = f["to"], !from.isEmpty, !to.isEmpty else { return false }
            let text = RelationshipText(label: f["label"] ?? "", technology: Self.line(f["techn"] ?? "")).text
            let isBack = macro == "Rel_Back"
            var link = ICanvas.Link(
                from: isBack ? to : from, to: isBack ? from : to, label: text,
                kind: macro == "BiRel" ? "twoWay" : "relationship")
            if hasNoArrow { link.ends = ["none", "none"] }
            links.append(link)
            if f["descr"]?.isEmpty == false { report.skip(MermaidC4.relationshipNotes) }
            // Which side of the first element the second goes.
            if macro.hasPrefix("Rel_"), !isBack { report.skip(StateDiagramReport.styling) }
            return true
        }
    }
}

extension MermaidFormat.Flavour {
    /// Mermaid's C4 diagrams, read as the C4 type when it's loaded (OPN-141, D747). `C4Dynamic` and
    /// `C4Deployment` are other diagrams, and stay unsupported.
    public static let c4 = MermaidFormat.Flavour(
        "c4", headers: ["C4Context", "C4Container", "C4Component"],
        opens: { ["c4context", "c4container", "c4component"].contains($0) }, note: MermaidC4.note,
        write: { MermaidC4.export($0) }, read: { try MermaidC4.parse($0, title: $1, report: &$2) },
        plantUML: { PlantUMLFormat.graph($0) })
}
