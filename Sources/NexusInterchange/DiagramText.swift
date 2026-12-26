import Foundation
import NexusCore
import NexusFormat

// MARK: Mermaid

public enum MermaidFormat {
    /// The flavour that suits the canvas type (artboard 30, "auto-chosen from type"): its
    /// descriptor's (a package's `export.mermaid`), else a mind map.
    public static func flavour(for c: Canvas) -> Flavour {
        DiagramDescriptor[c.type].export.mermaid.flatMap(Flavour.init(rawValue:)) ?? .mindmap
    }

    public static func export(_ c: Canvas, flavour: Flavour? = nil) -> String {
        (flavour ?? self.flavour(for: c)).write(c)
    }

    /// The ends of relationships on a topic inside a top-level one, once for each: a flavour that
    /// joins only those writes such an end on the box around it.
    static func endsOnRows(_ c: Canvas) -> [NodeID] {
        let tops = Set((c.nodes[c.root]?.children ?? []) + c.floating)
        // One to the central topic isn't written at all.
        return c.relationships.compactMap(\.topics).filter { $0.0 != c.root && $0.1 != c.root }
            .flatMap { [$0.0, $0.1] }.filter { !tops.contains($0) }
    }

    /// What `export` leaves out of the canvas: what the flavour says, and a relationship to the title,
    /// which is no part of the diagram in any of them (OPN-388).
    public static func report(_ c: Canvas, flavour: Flavour? = nil) -> ExportReport {
        var out = ExportReport(format: "Mermaid")
        let flavour = flavour ?? self.flavour(for: c)
        flavour.losses?(c, &out)
        // A mind map has no relationships at all.
        guard DiagramCatalog.hasTitle(c.type), flavour != .mindmap else { return out }
        let n = c.relationships.count { $0.from == .topic(c.root) || $0.to == .topic(c.root) }
        if n > 0 { out.skip(CoreText.t("Relationships to the diagram’s title"), n) }
        return out
    }

    /// What a mind map's name and text may be (D785). A topic's text stands alone where Mermaid reads it
    /// as it is, else it is in quotes after the topic's id.
    static let mindmapRule = MermaidNames(reserved: ["mindmap"], hyphens: true)

    static func safe(_ s: String) -> Bool {
        !s.isEmpty && s.rangeOfCharacter(from: CharacterSet(charactersIn: "()[]{}\"`:;#<>")) == nil && !s.contains("\n")
            && s.trimmed == s && mindmapRule.escaped(s) == s
            // The header's own word, which is one before anything but a letter, a digit or `_`.
            && s.prefixMatch(of: /(?i)mindmap(?![A-Za-z0-9_])/) == nil
    }

    static func mindmapText(_ id: NodeID, _ n: Node, root: Bool) -> String {
        // `((-))` would open with one of Mermaid's shapes, `-)`.
        let isPlain = safe(n.text) && !(root && n.text == "-")
        let text = isPlain ? n.text : "\"\(mindmapRule.escaped(n.text))\""
        let name = mindmapRule.isName(id.rawValue) ? id.rawValue : MermaidNames.base("N", id)
        if root { return "\(name)((\(text)))" }
        return isPlain ? text : "\(name)[\(text)]"
    }

    public static func mindmap(_ canvas: Canvas, from top: NodeID? = nil) -> String {
        let c = canvas.rejoined
        var out = "mindmap\n"
        c.walk(from: top ?? c.root) { id, n, d in
            out += String(repeating: "  ", count: d + 1) + mindmapText(id, n, root: d == 0) + "\n"
        }
        return out
    }

    /// Main topics become classes, everything under them their members; relationships
    /// become associations. A class diagram (a type whose kinds draw in compartments) writes
    /// its kinds, members and relationship kinds as they are (`MermaidClass`, OPN-138).
    public static func classDiagram(_ c: Canvas) -> String {
        if !DiagramDescriptor[c.type].compartments.isEmpty { return MermaidClass.export(c) }
        var out = "classDiagram\n"
        let mains = c.nodes[c.root]?.children ?? []
        func name(_ id: NodeID) -> String { "C\(id.rawValue)" }
        for m in mains {
            guard let n = c.nodes[m] else { continue }
            out += "    class \(name(m))[\"\(Mermaid.label(n.text).replacingOccurrences(of: "\"", with: "'"))\"] {\n"
            for ch in n.children { c.walk(from: ch) { _, k, _ in out += "        +\(Mermaid.label(k.text))\n" } }
            out += "    }\n"
        }
        let owner: [NodeID: NodeID] = {
            var o: [NodeID: NodeID] = [:]
            for m in mains { for id in c.subtree(m) { o[id] = m } }
            return o
        }()
        for r in c.relationships {
            guard let (from, to) = r.topics, let a = owner[from], let b = owner[to], a != b else { continue }
            out += "    \(name(a)) --> \(name(b))" + (r.label.isEmpty ? "" : " : \(Mermaid.label(r.label))") + "\n"
        }
        return out
    }

    // MARK: Front matter

    /// `s` as a YAML front-matter value: as written when YAML reads it back as the same
    /// string, else in double quotes with `\`, `"`, line breaks and other control characters
    /// escaped. Quoted: titles YAML would cut short or misread (`Orders: pending`,
    /// `Vehicles #1`, a line break) and titles it would read as something other than a
    /// string (`null`, `true`, `yes`, `123`, `1.5e3`, `.inf`). YAML reads scalars, not
    /// characters, so these are checked as scalars: `[` or `#` with a combining mark after it
    /// is one Swift character but still YAML's indicator (review of #71). Errs towards
    /// quoting: an indicator or a space with a mark on it is always quoted.
    static func yamlScalar(_ s: String) -> String {
        let indicators = Set("-?:,[]{}#&*!|>'\"%@`".unicodeScalars)
        let u = Array(s.unicodeScalars)
        func follows(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
            zip(u, u.dropFirst()).contains { $0 == a && $1 == b }
        }
        let marked = s.contains { c in
            let first = c.unicodeScalars.first!
            return c.unicodeScalars.count > 1 && (indicators.contains(first) || first.properties.isWhitespace)
        }
        let plain =
            !u.isEmpty && s.trimmed == s && !indicators.contains(u[0]) && !follows(":", " ") && !follows(" ", "#")
            && u.last != ":" && !u.contains("\"") && !u.contains("\\") && !u.contains(where: escaped) && !marked
            && !readsAsNonString(s)
        if plain { return s }
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where escaped(u): out += "\\u" + String(format: "%04X", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }

    /// Control characters and the line and paragraph separators YAML 1.1 breaks lines at.
    private static func escaped(_ u: Unicode.Scalar) -> Bool {
        u.properties.generalCategory == .control || u == "\u{2028}" || u == "\u{2029}"
    }

    /// Whether a plain YAML scalar `s` could resolve to null, a boolean, a number or a date
    /// under YAML 1.1 or 1.2. Errs towards yes: a quoted title still reads back the same.
    static func readsAsNonString(_ s: String) -> Bool {
        let keywords: Set<String> = ["~", "null", "true", "false", "yes", "no", "on", "off", "y", "n"]
        if keywords.contains(s.lowercased()) { return true }
        // Numbers (decimal, hex, octal, binary, sexagesimal, `.inf`, `.nan`) and dates all
        // start with a digit, or with a sign or a point before one.
        var rest = Substring(s)
        if let f = rest.first, "+-".contains(f) { rest = rest.dropFirst() }
        if let f = rest.first, f == "." { rest = rest.dropFirst() }
        if let f = rest.first, f.isASCII, f.isNumber { return true }
        return [".inf", ".nan"].contains(s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "+-")))
    }

    /// A YAML scalar's text: double quotes with their escapes decoded (YAML 1.2's set,
    /// `\u0053` included), single quotes with `''` for a quote, anything else as written up
    /// to a ` #` comment. Quotes and escapes are read as Unicode scalars, not characters: a
    /// combining mark after `"`, `\n` or `\u0007` joins the character before it (review of #71).
    static func yamlValue(_ s: String) -> String {
        let u = Array(s.unicodeScalars)
        if u.count >= 2, u.first == "'", u.last == "'" {
            var out = String.UnicodeScalarView()
            var body = u[1..<(u.count - 1)]
            while let c = body.popFirst() {
                out.append(c)
                if c == "'", body.first == "'" { body.removeFirst() }
            }
            return String(out)
        }
        guard u.count >= 2, u.first == "\"", u.last == "\"" else {
            guard let comment = s.range(of: " #") else { return s }
            return String(s[..<comment.lowerBound]).trimmed
        }
        let simple: [Unicode.Scalar: Unicode.Scalar] = [
            "0": "\0", "a": "\u{07}", "b": "\u{08}", "t": "\t", "\t": "\t", "n": "\n", "v": "\u{0B}",
            "f": "\u{0C}", "r": "\r", "e": "\u{1B}", " ": " ", "\"": "\"", "/": "/", "\\": "\\",
            "N": "\u{85}", "_": "\u{A0}", "L": "\u{2028}", "P": "\u{2029}",
        ]
        let hexDigits: [Unicode.Scalar: Int] = ["x": 2, "u": 4, "U": 8]
        var out = String.UnicodeScalarView()
        var body = u[1..<(u.count - 1)]
        while let c = body.popFirst() {
            guard c == "\\", let e = body.popFirst() else {
                out.append(c)
                continue
            }
            if let decoded = simple[e] {
                out.append(decoded)
            } else if let n = hexDigits[e], body.count >= n,
                let code = UInt32(String(String.UnicodeScalarView(body.prefix(n))), radix: 16),
                let scalar = Unicode.Scalar(code)
            {
                out.append(scalar)
                body = body.dropFirst(n)
            } else {
                // Not an escape YAML defines: keep it as written rather than lose the `\`.
                out.append("\\")
                out.append(e)
            }
        }
        return String(out)
    }

    // MARK: Import

    public static func parse(_ text: String, title: String, report: inout ImportReport) throws -> ICanvas {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        // Front matter (`---` … `---` before the diagram): its title names the canvas, not the file.
        let name = title
        var title = title
        if let first = lines.firstIndex(where: { !$0.trimmed.isEmpty }), lines[first].trimmed == "---",
            let end = lines[(first + 1)...].firstIndex(where: { $0.trimmed == "---" })
        {
            for l in lines[(first + 1)..<end] where l.trimmed.hasPrefix("title:") {
                let t = yamlValue(String(l.trimmed.dropFirst(6).trimmed))
                if !t.isEmpty { title = t }
            }
            lines.removeSubrange(first...end)
        }
        let body = lines.filter { !$0.trimmed.isEmpty && !$0.trimmed.hasPrefix("%%") }
        guard let head = body.first?.trimmed.lowercased() else { throw ImportError.empty(title) }
        report.sheets = 1
        // A flavour whose type isn't loaded reads nothing, and is reported as unsupported.
        var rest = Array(body.dropFirst())
        /// The lines after the header, with the comments we wrote for a flavour that reads them.
        func statements(for flavour: Flavour) -> [String] {
            guard let note = flavour.note, let start = lines.firstIndex(where: { $0.trimmed.lowercased() == head })
            else { return rest }
            return lines[(start + 1)...].filter {
                !$0.trimmed.isEmpty && (!$0.trimmed.hasPrefix("%%") || $0.trimmed.hasPrefix(note))
            }
        }
        let opened = Flavour.allCases.filter { $0.opens(head) }
        // `graph TD; A --> B`: a flowchart's statements may begin on its header's line.
        // Not in its comment: `graph TD %% note; A --> B` has none.
        if opened.contains(where: \.needsDirection), let first = body.first, let end = first.firstIndex(of: ";"),
            !first[..<end].contains("%%")
        {
            let more = first[first.index(after: end)...].trimmed
            if !more.isEmpty { rest.insert(more, at: 0) }
        }
        for flavour in opened.filter({ $0.claims?(rest) == true }) + opened.filter({ $0.claims == nil }) {
            do {
                if let canvas = try flavour.read(statements(for: flavour), title, &report) { return canvas }
            } catch ImportError.invalid(_, let why) {
                throw ImportError.invalid(name, why)
            }
        }
        throw ImportError.invalid(title, "Mermaid \(head.split(separator: " ").first ?? "") diagrams aren’t supported")
    }

    /// `id((text))`, `id[text]`, `id(text)`, `id{{text}}`, `id))text((`, or plain text.
    static func shapeText(_ s: String) -> (ref: String?, text: String, shape: String?) {
        var t = s.trimmed
        if let i = t.range(of: ":::") { t = String(t[..<i.lowerBound]).trimmed }
        let pairs: [(String, String, String)] = [
            ("((", "))", "circle"), ("))", "((", "bang"), ("{{", "}}", "hexagon"), ("([", "])", "stadium"),
            ("[(", ")]", "cylinder"), ("[/", "/]", "parallelogram"), ("[\\", "\\]", "parallelogram"),
            ("[", "]", "rect"),
            ("(", ")", "rounded"), ("{", "}", "diamond"), (">", "]", "flag"),
        ]
        for (open, close, shape) in pairs {
            if let o = t.range(of: open), t.hasSuffix(close), o.lowerBound > t.startIndex || shape != "rect" {
                let ref = String(t[..<o.lowerBound]).trimmed
                var inner = String(t[o.upperBound..<t.index(t.endIndex, offsetBy: -close.count)]).trimmed
                if inner.hasPrefix("\"") && inner.hasSuffix("\"") && inner.count >= 2 {
                    inner = String(inner.dropFirst().dropLast())
                }
                inner = inner.replacingOccurrences(of: "<br/>", with: " ").replacingOccurrences(
                    of: "#quot;", with: "\""
                )
                .replacingOccurrences(of: "#59;", with: ";").replacingOccurrences(of: "#124;", with: "|")
                return (ref.isEmpty ? nil : ref, inner, shape)
            }
        }
        return (nil, t, nil)
    }

    static func mindmapParse(_ lines: [String], title: String, report: inout ImportReport) -> ICanvas {
        var stack: [(Int, ITopic)] = []
        var tops: [ITopic] = []
        func pop(to level: Int) {
            while let last = stack.last, last.0 >= level {
                stack.removeLast()
                if stack.isEmpty { tops.append(last.1) } else { stack[stack.count - 1].1.children.append(last.1) }
            }
        }
        for l in lines {
            let t = l.trimmed
            if t.hasPrefix("::icon") {
                report.skip(CoreText.t("Mermaid icon"))
                continue
            }
            let indent = l.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            // A text in quotes is read whole, so a bracket in it ends nothing.
            let quoted = t.wholeMatch(
                of: /([^()\[\]{}"]*)[(\[{)]{1,2}[ \t]*"([^"]*)"[ \t]*[)\]}(]{1,2}(?:[ \t]*:::.*)?/)
            let s: (ref: String?, text: String, shape: String?) =
                quoted.map { ($0.1.isEmpty ? nil : $0.1.trimmed, MermaidFlow.quoted($0.2), nil) } ?? shapeText(t)
            pop(to: indent)
            stack.append((indent, ITopic(s.text, ref: s.ref)))
        }
        pop(to: Int.min)
        let root = tops.count == 1 ? tops[0] : ITopic(title, children: tops)
        var ic = ICanvas(title: root.text, root: root)
        ic.synthesizedRoot = tops.count != 1
        return ic
    }

    public struct Graph: Sendable {
        var order: [String] = []
        var text: [String: String] = [:]
        var shape: [String: String] = [:]
        var edges: [(String, String, String, Bool)] = []  // from, to, label, dotted
        var groups: [(String, [String])] = []
        /// The names of a Mermaid flowchart's subgraphs, which its edges may end on.
        var subgraphs: Set<String>?

        mutating func node(_ ref: String, _ text: String? = nil, _ shape: String? = nil) {
            // Every node has a text from the first time it is named.
            if self.text[ref] == nil { order.append(ref) }
            if text != nil || self.text[ref] == nil { self.text[ref] = text ?? self.text[ref] ?? ref }
            if let shape { self.shape[ref] = shape }
        }
    }

    /// A graph as a canvas: tree edges come from a breadth-first walk from the sources,
    /// the rest become relationships. Several sources hang off a titled root.
    static func graphCanvas(_ g: Graph, title: String, type: DiagramType) -> ICanvas {
        var incoming: [String: Int] = [:]
        let subgraphs = g.subgraphs ?? []
        for e in g.edges where e.0 != e.1 && !subgraphs.contains(e.0) { incoming[e.1, default: 0] += 1 }
        var sources = g.order.filter { incoming[$0] == nil }
        if sources.isEmpty, let first = g.order.first { sources = [first] }
        var parent: [String: (String, String)] = [:]
        var seen = Set(sources)
        var queue = sources
        var treeEdge = Set<Int>()
        // A dotted line, or one to a subgraph, is never a branch.
        var branches: [String: [Int]] = [:]
        for (i, e) in g.edges.enumerated() where !e.3 && !subgraphs.contains(e.1) {
            branches[e.0, default: []].append(i)
        }
        var next = 0
        var unreached = g.order[...]
        while next < queue.count {
            let a = queue[next]
            next += 1
            for i in branches[a] ?? [] where !seen.contains(g.edges[i].1) {
                let e = g.edges[i]
                seen.insert(e.1)
                parent[e.1] = (a, e.2)
                treeEdge.insert(i)
                queue.append(e.1)
            }
            // Unreached nodes join as extra sources.
            if next == queue.count {
                unreached = unreached.drop { seen.contains($0) }
                if let source = unreached.first {
                    seen.insert(source)
                    sources.append(source)
                    queue.append(source)
                }
            }
        }
        var children: [String: [String]] = [:]
        for ref in g.order { if let p = parent[ref] { children[p.0, default: []].append(ref) } }
        // Every topic after the one it is under, so that read backwards each comes when all of its own are
        // made. A step may be thousands from the first, too many for a function that calls itself.
        var order = sources
        var at = 0
        while at < order.count {
            order += children[order[at]] ?? []
            at += 1
        }
        var made: [String: ITopic] = [:]
        for ref in order.reversed() {
            var t = ITopic(g.text[ref] ?? ref, ref: ref)
            switch g.shape[ref] {
            case "stadium", "circle": t.nodeType = .start
            case "diamond", "hexagon": t.nodeType = .decision
            case "parallelogram": t.nodeType = .io
            case "cylinder": t.nodeType = .store
            default: t.nodeType = DiagramDescriptor[type].importKind
            }
            t.edgeLabel = parent[ref].flatMap { $0.1.isEmpty ? nil : $0.1 }
            if let own = children[ref] { t.children = own.compactMap { made.removeValue(forKey: $0) } }
            // A start step's last children are often end steps: a stadium with nothing under it is an end.
            if t.children.isEmpty, t.nodeType == .start, ref != sources.first { t.nodeType = .end }
            made[ref] = t
        }
        let tops = sources.compactMap { made[$0] }
        let root = tops.count == 1 ? tops[0] : ITopic(title, children: tops)
        let synthesized = sources.count != 1
        var ic = ICanvas(title: title, root: root)
        ic.synthesizedRoot = synthesized
        ic.type = type
        // A step joined to itself stays so in a flowchart's text.
        ic.links = g.edges.enumerated().filter {
            !treeEdge.contains($0.offset) && (g.subgraphs != nil || $0.element.0 != $0.element.1)
        }.map { ICanvas.Link(from: $0.element.0, to: $0.element.1, label: $0.element.2) }
        ic.groups = g.groups.map { ICanvas.Group(refs: $0.1, title: $0.0) }
        return ic
    }

    static func sequenceParse(_ lines: [String], title: String, report: inout ImportReport) -> ICanvas {
        var order: [String] = []
        var names: [String: String] = [:]
        var actors = Set<String>()
        var messages: [ICanvas.Link] = []
        var heading = title
        var declared = Set<String>()
        func declare(_ a: String) { if declared.insert(a).inserted { order.append(a) } }
        let msg = /^([^-<>+]+?)\s*(-->>|->>|-->|->|--x|-x|--\)|-\))\s*[+-]?([^:]+?)\s*:\s*(.*)$/
        for raw in lines {
            let l = raw.trimmed
            if l.hasPrefix("title") {
                heading = l.dropFirst(5).trimmed
                continue
            }
            if l.hasPrefix("participant ") || l.hasPrefix("actor ") {
                let isActor = l.hasPrefix("actor ")
                let rest = l.dropFirst(isActor ? 6 : 12).trimmed
                let parts = rest.components(separatedBy: " as ")
                let id = parts[0].trimmed
                declare(id)
                names[id] = parts.count > 1 ? parts[1].trimmed : id
                if isActor { actors.insert(id) }
                continue
            }
            if let m = l.wholeMatch(of: msg) {
                let a = String(m.1).trimmed
                let b = String(m.3).trimmed
                declare(a)
                declare(b)
                messages.append(
                    ICanvas.Link(from: a, to: b, label: String(m.4).trimmed, kind: m.2.hasPrefix("--") ? "return" : nil)
                )
                continue
            }
            for k in [
                "loop", "alt", "else", "opt", "par", "and", "critical", "break", "rect", "end", "Note", "note",
                "activate", "deactivate", "autonumber",
            ]
            where l.hasPrefix(k) {
                report.skip(CoreText.f("Sequence blocks, notes and activations (%@)", k))
                break
            }
        }
        var root = ITopic(heading)
        root.children = order.map {
            var t = ITopic(names[$0] ?? $0, ref: $0)
            t.nodeType = actors.contains($0) ? "actor" : .participant
            return t
        }
        var ic = ICanvas(title: heading, root: root)
        ic.type = .sequence
        ic.links = messages
        return ic
    }

    static func classParse(_ lines: [String], title: String, report: inout ImportReport) -> ICanvas {
        var order: [String] = []
        var label: [String: String] = [:]
        var members: [String: [String]] = [:]
        var links: [ICanvas.Link] = []
        var current: String?
        var declared = Set<String>()
        func declare(_ id: String) { if declared.insert(id).inserted { order.append(id) } }
        let rel =
            /^(\w+)\s*(?:"[^"]*"\s*)?(<\|--|--\|>|\*--|--\*|o--|--o|-->|<--|--|\.\.>|<\.\.|\.\.\|>|<\|\.\.|\.\.)\s*(?:"[^"]*"\s*)?(\w+)\s*(?::\s*(.*))?$/
        for raw in lines {
            let l = raw.trimmed
            if l == "}" {
                current = nil
                continue
            }
            if let c = current {
                members[c, default: []].append(l.trimmingCharacters(in: CharacterSet(charactersIn: "+-#~ ")))
                continue
            }
            if l.hasPrefix("class ") {
                var rest = l.dropFirst(6).trimmed
                let open = rest.hasSuffix("{")
                if open { rest = String(rest.dropLast()).trimmed }
                let s = shapeText(rest)
                let id = s.ref ?? s.text
                declare(id)
                label[id] = s.text
                if open { current = id }
                continue
            }
            if let m = l.wholeMatch(of: rel) {
                for id in [String(m.1), String(m.3)] { declare(id) }
                links.append(
                    ICanvas.Link(from: String(m.1), to: String(m.3), label: m.4.map { String($0).trimmed } ?? ""))
                continue
            }
            if let colon = l.firstIndex(of: ":"), !l[..<colon].trimmed.isEmpty,
                l[..<colon].trimmed.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
            {
                let id = String(l[..<colon]).trimmed
                declare(id)
                members[id, default: []].append(
                    l[l.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: "+-#~ ")))
                continue
            }
            report.skip(CoreText.t("Class diagram statement"))
        }
        var root = ITopic(title)
        root.children = order.map { id in
            var t = ITopic(label[id] ?? id, ref: id)
            t.children = (members[id] ?? []).map { ITopic($0) }
            return t
        }
        var ic = ICanvas(title: title, root: root)
        ic.links = links
        return ic
    }
}

// MARK: PlantUML

public enum PlantUMLFormat {
    /// Mind-map types as `@startmindmap`, sequences as sequence diagrams, flows as activity
    /// diagrams, and technical graphs as component diagrams.
    public static func export(_ canvas: Canvas) -> String {
        let c = canvas.rejoined
        return MermaidFormat.flavour(for: c).plantUML?(c) ?? mindmap(c)
    }

    static func clean(_ s: String) -> String { s.replacingOccurrences(of: "\n", with: " ") }

    public static func mindmap(_ c: Canvas) -> String {
        var out = "@startmindmap\n"
        let left = Set(c.nodes[c.root]?.children.enumerated().filter { $0.offset % 2 == 1 }.map(\.element) ?? [])
        let balanced = c.layout.structure == .mindmapBalanced
        var side: [NodeID: Bool] = [:]
        c.walk { id, n, d in
            if d == 1 { side[id] = balanced && left.contains(id) }
            for ch in n.children { side[ch] = side[ch] ?? side[id] ?? false }
            let mark = side[id] == true ? "-" : "*"
            out += String(repeating: mark, count: d + 1) + " " + clean(n.text) + "\n"
        }
        out += "@endmindmap\n"
        return out
    }

    static func sequence(_ c: Canvas) -> String {
        var out = "@startuml\n"
        if let t = c.nodes[c.root]?.text, !t.isEmpty { out += "title \(clean(t))\n" }
        let ps = Mermaid.participants(c)
        for (i, p) in ps.enumerated() {
            let n = c.nodes[p]!
            out += "\(n.nodeType == "actor" ? "actor" : "participant") \"\(clean(n.text))\" as P\(i + 1)\n"
        }
        let alias = Dictionary(uniqueKeysWithValues: ps.enumerated().map { ($1, "P\($0 + 1)") })
        for m in Mermaid.messages(c) {
            out +=
                "\(alias[m.from.topic!]!) \(m.kind == "return" ? "-->" : "->") \(alias[m.to.topic!]!) : \(clean(m.label))\n"
        }
        out += "@enduml\n"
        return out
    }

    static func graph(_ c: Canvas) -> String {
        var out = "@startuml\n"
        let parents = c.parentMap()
        // Where the central topic is the diagram's title it is joined to nothing, and every boundary
        // is drawn, as in Mermaid's text (D883).
        let title = DiagramCatalog.hasTitle(c.type) ? c.root : nil
        if let text = title.flatMap({ c.nodes[$0]?.text }), !text.isEmpty { out += "title \(clean(text))\n" }
        /// A name in quotes, which hold at least one character.
        func name(_ s: String) -> String { s.isEmpty ? "\" \"" : "\"\(clean(s))\"" }
        let ids = c.tops.flatMap { c.subtree($0) }.filter { $0 != title }
        func declare(_ id: NodeID, indent: String = "") {
            guard let n = c.nodes[id] else { return }
            let t = DiagramCatalog.effectiveType(id, in: c, parents: parents)
            let kind: String =
                switch t {
                case .store?, "db"?: "database"
                case .entity?, "actor"?: "actor"
                case .decision?: "agent"
                default: DiagramDescriptor[c.type].export.plantuml ?? "rectangle"
                }
            out += "\(indent)\(kind) \(name(n.text)) as \(id.rawValue)\n"
        }
        // Zones, and boundaries that relationships end on, are rectangles holding their
        // branches (nested when one holds another), so relationships can end on them.
        let groups = c.endGroups(all: title != nil)
        func members(_ g: EndGroup) -> [NodeID] { g.nodes + g.groups.flatMap(members) }
        let grouped = Set(groups.flatMap(members))
        for id in ids where !grouped.contains(id) { declare(id) }
        func group(_ g: EndGroup, _ indent: String) {
            out += "\(indent)rectangle \(name(g.title)) as \(g.ref) {\n"
            for id in g.nodes where id != title { declare(id, indent: indent + "  ") }
            for inner in g.groups { group(inner, indent + "  ") }
            out += "\(indent)}\n"
        }
        for g in groups { group(g, "") }
        for id in ids {
            guard let p = parents[id], p != title, let n = c.nodes[id] else { continue }
            out +=
                "\(p.rawValue) --> \(id.rawValue)" + (n.edgeLabel.map { $0.isEmpty ? "" : " : \(clean($0))" } ?? "")
                + "\n"
        }
        for r in c.relationships where c.has(r.from) && c.has(r.to) {
            if let title, [r.from, r.to].contains(.topic(title)) { continue }
            out +=
                "\(c.textRef(r.from)) ..> \(c.textRef(r.to))" + (r.label.isEmpty ? "" : " : \(clean(r.label))") + "\n"
        }
        out += "@enduml\n"
        return out
    }

    /// The `@startmindmap` / `@startwbs` subset (`*`/`+`/`-` depth markers, `:multiline;`)
    /// and simple sequence diagrams.
    public static func parse(_ text: String, title: String, report: inout ImportReport) throws -> ICanvas {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        report.sheets = 1
        let start = lines.first { $0.trimmed.hasPrefix("@start") }?.trimmed ?? ""
        if start.hasPrefix("@startmindmap") || start.hasPrefix("@startwbs") {
            var stack: [(Int, ITopic)] = []
            var tops: [ITopic] = []
            func pop(to level: Int) {
                while let last = stack.last, last.0 >= level {
                    stack.removeLast()
                    if stack.isEmpty { tops.append(last.1) } else { stack[stack.count - 1].1.children.append(last.1) }
                }
            }
            var multiline: (Int, [String])?
            for raw in lines {
                let l = raw.trimmed
                if var m = multiline {
                    if l.hasSuffix(";") {
                        m.1.append(String(l.dropLast()))
                        pop(to: m.0)
                        var t = ITopic(m.1.first ?? "")
                        let rest = m.1.dropFirst().joined(separator: "\n").trimmed
                        if !rest.isEmpty { t.note = rest }
                        stack.append((m.0, t))
                        multiline = nil
                    } else {
                        m.1.append(l)
                        multiline = m
                    }
                    continue
                }
                guard let ch = l.first, "*+-#".contains(ch) else {
                    if !l.isEmpty && !l.hasPrefix("@") && !l.hasPrefix("'") { report.skip("PlantUML styling") }
                    continue
                }
                let level = l.prefix { $0 == ch }.count
                var body = l.dropFirst(level)
                if body.hasPrefix("_") { body = body.dropFirst() }
                if let b = body.firstIndex(of: "]"), body.trimmed.hasPrefix("[") {
                    body = body[body.index(after: b)...]
                }
                let t = body.trimmed
                if t.hasPrefix(":") {
                    let inner = String(t.dropFirst())
                    if inner.hasSuffix(";") {
                        pop(to: level)
                        stack.append((level, ITopic(String(inner.dropLast()))))
                    } else {
                        multiline = (level, [inner])
                    }
                    continue
                }
                pop(to: level)
                stack.append((level, ITopic(t)))
            }
            pop(to: Int.min)
            let root = tops.count == 1 ? tops[0] : ITopic(title, children: tops)
            var ic = ICanvas(title: root.text, root: root)
            ic.synthesizedRoot = tops.count != 1
            return ic
        }
        if start.hasPrefix("@startuml"), lines.contains(where: { $0.contains("->") }) {
            let mermaid =
                ["sequenceDiagram"]
                + lines.compactMap { l -> String? in
                    let t = l.trimmed
                    if t.hasPrefix("@") || t.hasPrefix("'") || t.isEmpty { return nil }
                    if t.hasPrefix("title") { return t }
                    // PlantUML is `participant "Display" as Alias`; Mermaid is `participant Alias as Display`.
                    if let m = t.wholeMatch(of: /(participant|actor)\s+"?([^"]+?)"?\s+as\s+(\S+)/) {
                        return "\(m.1) \(m.3) as \(m.2)"
                    }
                    if t.hasPrefix("participant ") || t.hasPrefix("actor ") {
                        return t.replacingOccurrences(of: "\"", with: "")
                    }
                    return t.replacingOccurrences(of: " -> ", with: "->>").replacingOccurrences(
                        of: " --> ", with: "-->>"
                    )
                    .replacingOccurrences(of: " : ", with: ": ")
                }
            var r = report
            let ic = try MermaidFormat.parse(mermaid.joined(separator: "\n"), title: title, report: &r)
            report = r
            return ic
        }
        throw ImportError.invalid(title, "only PlantUML mind maps, WBS and sequence diagrams are supported")
    }
}
