import Foundation
import NexusCore

/// A network diagram (the type that exports as Mermaid's `network` flavour, OPN-142) as a Mermaid
/// flowchart, both ways (D864). See `docs/plans/0.6-network-diagram.md`, "Mermaid".
///
/// Mermaid has no network diagram, so this is a flowchart like any other to it: a device is a
/// node, its kind a shape and a style class; a link is a line with no arrow, its kind the line's
/// look; a subnet or zone is a subgraph, its meaning a style class. A style class of ours at the
/// top (`mark`) is what tells it from a flowchart somebody wrote.
public enum MermaidNetwork {
    /// The network type: the one whose package exports as Mermaid's `network` flavour. Nil when
    /// no such package loaded.
    public static var type: DiagramType? {
        DiagramDescriptor.all.first { $0.export.mermaid == "network" }?.type
    }

    /// The style class whose definition marks a flowchart as a network.
    static let mark = "openNexusNetwork"
    /// What a style class that says a device's kind or a boundary's meaning begins with.
    static let classPrefix = "openNexus-"

    /// Each link kind's line, by its id. The fourth is dotted with a ring at each end: Mermaid
    /// has three line styles.
    static let lines: [(kind: String, line: String)] = [
        ("link", "---"), ("trunk", "==="), ("wireless", "-.-"), ("vpn", "o-.-o"),
    ]

    /// Each device kind's shape. A kind not here is a rectangle, and its class still says it.
    static let shapes: [String: (open: String, close: String)] = [
        "device": ("(", ")"), "router": ("((", "))"), "switch": ("[[", "]]"), "firewall": ("{{", "}}"),
        "lb": ("[/", "\\]"), "host": ("[", "]"), "storage": ("[(", ")]"), "client": ("([", "])"),
        "mobile": (">", "]"), "cloud": ("(((", ")))"),
    ]

    /// The boundary meanings a class can say (`Boundary.meaning`); a plain one has no class.
    static let meanings: Set<String> = ["zone", "region", "vpc", "subnet", "trust"]

    /// What a name and a text may be, as every flavour's are decided (D785).
    static let rule = MermaidNames(
        reserved: [
            "_blank", "_parent", "_self", "_top", "accdescr", "acctitle", "call", "class", "classdef", "click",
            "default", "end", "flowchart", "graph", "href", "interpolate", "linkstyle", "style", "subgraph",
        ],
        separator: "", readsLineBreaks: true)

    /// Whether a flowchart's lines, after its header, are a network's.
    static func claims(_ lines: [String]) -> Bool {
        lines.contains { $0.trimmed.prefixMatch(of: /classDef[ \t]+openNexusNetwork(?![\w\-])/) != nil }
    }

    // MARK: Export

    /// What has a name in the text: a device, or a subgraph by its group's reference.
    private enum Item: Hashable {
        case device(NodeID)
        case group(String)
    }

    /// Any canvas. Its topics are devices (its root too, where that isn't the title); its
    /// boundaries and zones are subgraphs, nested when one holds another. A topic under another
    /// is linked to it, as the canvas draws it.
    public static func export(_ c: Canvas) -> String {
        let titled = !DiagramCatalog.isTechnical(c.type) || DiagramCatalog.rootIsTitle(c.type)
        let tops = (titled ? c.nodes[c.root]?.children ?? [] : [c.root]) + c.floating
        let devices = tops.flatMap { c.subtree($0) }
        let place = Dictionary(devices.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let parents = c.parentMap()

        /// The place of a group's first device; nil for a group around none, which isn't written.
        func first(_ g: EndGroup) -> Int? {
            (g.nodes.compactMap { place[$0] } + g.groups.compactMap(first)).min()
        }
        /// What a subgraph holds, or the diagram, in the canvas's order: a group is where its
        /// first device is.
        func inside(_ nodes: [NodeID], _ groups: [EndGroup]) -> [(id: NodeID?, group: EndGroup?)] {
            var held: [(at: Int, id: NodeID?, group: EndGroup?)] = []
            for id in nodes { if let at = place[id] { held.append((at, id, nil)) } }
            for g in groups { if let at = first(g) { held.append((at, nil, g)) } }
            return held.sorted { $0.at < $1.at }.map { ($0.id, $0.group) }
        }
        let outermost = c.endGroups(all: true)
        func members(_ g: EndGroup) -> [NodeID] { g.nodes + g.groups.flatMap(members) }
        let grouped = Set(outermost.flatMap(members))
        let loose = devices.filter { !grouped.contains($0) }
        let meaning = Dictionary(
            c.boundaries.map { (c.textRef(.boundary($0.id)), $0.meaning) }, uniquingKeysWith: { a, _ in a })

        // Every device and subgraph has a name of its own: its text where that is one, else a
        // name made from it, numbered in the order they are written. What it is called is always
        // its label.
        var items: [(key: Item, name: String?, base: String)] = []
        func name(_ nodes: [NodeID], _ groups: [EndGroup]) {
            for x in inside(nodes, groups) {
                if let id = x.id {
                    let text = c.nodes[id]?.text ?? ""
                    items.append((.device(id), text, MermaidNames.base(from: text, fallback: "Device")))
                } else if let g = x.group {
                    items.append((.group(g.ref), g.title, MermaidNames.base(from: g.title, fallback: "Group")))
                    name(g.nodes, g.groups)
                }
            }
        }
        name(loose, outermost)
        let names = rule.names(items)

        func style(_ s: String) -> String? {
            s.wholeMatch(of: /[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*/) == nil ? nil : classPrefix + s
        }
        func device(_ id: NodeID) -> String {
            let kind = DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue
            let shape = kind.flatMap { shapes[$0] } ?? ("[", "]")
            let label = "\"\(rule.escaped(c.nodes[id]?.text ?? ""))\""
            return "\(names[.device(id)] ?? "")\(shape.open)\(label)\(shape.close)"
                + (kind.flatMap(style).map { ":::\($0)" } ?? "")
        }
        /// The lines of a subgraph's body, or the diagram's.
        func body(_ nodes: [NodeID], _ groups: [EndGroup]) -> [String] {
            var out: [String] = []
            for x in inside(nodes, groups) {
                if let id = x.id {
                    out.append(device(id))
                } else if let g = x.group {
                    let name = names[.group(g.ref)] ?? ""
                    out.append("subgraph \(name)[\"\(rule.escaped(g.title))\"]")
                    out += body(g.nodes, g.groups).map { "    " + $0 } + ["end"]
                    if let m = meaning[g.ref], meanings.contains(m) { out.append("class \(name) \(classPrefix)\(m)") }
                }
            }
            return out
        }

        func link(_ from: String, _ to: String, _ kind: String?, _ label: String) -> String {
            let line = lines.first { $0.kind == kind }?.line ?? "---"
            return "\(from) \(line)" + (label.isEmpty ? "" : "|\"\(rule.escaped(label))\"|") + " \(to)"
        }
        func end(_ e: RelationshipEnd) -> String? {
            e.topic.map { names[.device($0)] } ?? names[.group(c.textRef(e))]
        }

        var out = ""
        if titled, let title = c.nodes[c.root]?.text, !title.isEmpty {
            out += "---\ntitle: \(MermaidFormat.yamlScalar(title))\n---\n"
        }
        out += "flowchart TD\n    classDef \(mark) stroke-width:1px\n"
        for l in body(loose, outermost) { out += "    \(l)\n" }
        for id in devices {
            guard let p = parents[id], place[p] != nil, let a = names[.device(p)], let b = names[.device(id)] else {
                continue
            }
            out += "    \(link(a, b, nil, c.nodes[id]?.edgeLabel ?? ""))\n"
        }
        for r in c.relationships {
            guard let a = end(r.from), let b = end(r.to) else { continue }
            out += "    \(link(a, b, r.kind, r.label))\n"
        }
        return out
    }

    // MARK: Import

    /// What the import report says of a network's text that isn't kept as written.
    static var statement: String { CoreText.t("Network diagram statement") }
    static var emptyGroup: String { CoreText.t("Subnets and zones with nothing in them") }
    static var arrows: String { CoreText.t("Arrows on a network’s links (the links are kept)") }

    /// A device while its text is read.
    private struct Device {
        var text: String?
        var kind: NodeType?
        var place: Int
        /// The subgraph it is in; nil in the diagram itself.
        var parent: String?
    }

    private struct Subgraph {
        var title: String
        var meaning: String?
        var place: Int
        var parent: String?
    }

    /// Reads a network's flowchart text (its header line already read). Nil when no such type is
    /// loaded: it is then a flowchart.
    static func parse(_ lines: [String], title: String, report: inout ImportReport) -> ICanvas? {
        guard let type = self.type else { return nil }
        var reader = Reader(rest: lines.joined(separator: "\n")[...], report: report)
        reader.read()
        reader.classify()
        report = reader.report

        // A name that is a subgraph's is never a device, wherever it was first read.
        let devices = reader.devices.filter { reader.subgraphs[$0.key] == nil }
        var groups: [ICanvas.Group] = []
        /// The topics in `parent`, as placed, those of each subgraph where that is; its own
        /// group comes before the ones in it.
        func topics(in parent: String?) -> [ITopic] {
            var here: [(place: Int, ref: String, isGroup: Bool)] = []
            for (ref, d) in devices where d.parent == parent { here.append((d.place, ref, false)) }
            for (ref, s) in reader.subgraphs where s.parent == parent { here.append((s.place, ref, true)) }
            var out: [ITopic] = []
            for item in here.sorted(by: { $0.place < $1.place }) {
                if let s = reader.subgraphs[item.ref], item.isGroup {
                    let at = groups.count
                    var g = ICanvas.Group(refs: [], title: s.title, ref: item.ref)
                    g.meaning = s.meaning
                    groups.append(g)
                    let inside = topics(in: item.ref)
                    if inside.isEmpty {
                        // A boundary is around something; the ones in this one were empty too.
                        groups.removeSubrange(at...)
                        report.skip(emptyGroup)
                    } else {
                        groups[at].refs = inside.compactMap(\.ref)
                        out += inside
                    }
                } else if let d = devices[item.ref] {
                    var t = ITopic(d.text ?? item.ref, ref: item.ref)
                    t.nodeType = d.kind
                    out.append(t)
                }
            }
            return out
        }
        var root = ITopic(title)
        root.children = topics(in: nil)
        var ic = ICanvas(title: title, root: root)
        // The title isn't a device: pasting leaves it out.
        ic.synthesizedRoot = true
        ic.type = type
        ic.groups = groups
        let kinds = DiagramDescriptor[type].kit?.edgeKinds ?? []
        ic.links = reader.links.map { l in
            var link = l
            let kind = kinds.first { $0.id == l.kind } ?? kinds.first
            link.kind = kind?.id
            link.line = kind?.line
            link.ends = kind?.ends
            link.dash = kind?.dash
            link.width = kind?.width
            link.labelStyle = kind?.labelStyle
            link.color = "theme"
            return link
        }
        return ic
    }

    /// Reads statements one after another. Text in quotes is read whole, so a `;` or a bracket
    /// in it ends nothing.
    private struct Reader {
        var rest: Substring
        var report: ImportReport
        var devices: [String: Device] = [:]
        var subgraphs: [String: Subgraph] = [:]
        var links: [ICanvas.Link] = []
        /// Our classes, by what they were given to; it may be named only later.
        var classes: [(ref: String, name: String)] = []
        /// The subgraphs open here, outermost first.
        var open: [String] = []
        var place = 0

        /// A node as one statement names it.
        struct Named {
            var ref: String
            var text: String?
        }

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

        mutating func refuse() {
            report.skip(MermaidNetwork.statement)
            rest = rest.drop { $0 != "\n" }
        }

        /// Whether a whole statement ends here: at a line's end, a semicolon or a comment.
        var isAtEnd: Bool { rest.prefixMatch(of: /[ \t]*(?:\n|;|%%|$)/) != nil }

        mutating func read() {
            while true {
                rest = rest.drop { $0.isWhitespace || $0 == ";" }
                if rest.isEmpty { return }
                if !keyword(), !subgraph() { chain() }
            }
        }

        /// A statement that isn't about a device or a link: reported, but for a subgraph's end,
        /// comments and our own classes.
        mutating func keyword() -> Bool {
            if take(/%%[^\n]*/) != nil { return true }
            if take(/end(?=[ \t]*(?:\n|;|%%|$))/) != nil {
                if open.popLast() == nil { report.skip(MermaidNetwork.statement) }
                return true
            }
            if take(/direction[ \t]+(?:TB|TD|BT|LR|RL)\b[^\n;]*/) != nil {
                report.skip(StateDiagramReport.styling)
                return true
            }
            if let m = take(/classDef[ \t]+([^\s]+)[^\n]*/) {
                if m.1 != MermaidNetwork.mark { report.skip(StateDiagramReport.styling) }
                return true
            }
            if let m = take(/class[ \t]+([^\s,;]+(?:[ \t]*,[ \t]*[^\s,;]+)*)[ \t]+([\w\-]+)[^\n;]*/) {
                for ref in m.1.split(separator: ",") { style(ref.trimmed, String(m.2)) }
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

        mutating func style(_ ref: String, _ name: String) {
            if name.hasPrefix(MermaidNetwork.classPrefix) {
                classes.append((ref, String(name.dropFirst(MermaidNetwork.classPrefix.count))))
            } else {
                report.skip(StateDiagramReport.styling)
            }
        }

        /// Gives each device its kind and each subgraph its meaning, now that all are read.
        mutating func classify() {
            for (ref, name) in classes {
                if subgraphs[ref] != nil {
                    if MermaidNetwork.meanings.contains(name) {
                        subgraphs[ref]?.meaning = name
                    } else {
                        report.skip(StateDiagramReport.styling)
                    }
                } else if devices[ref] != nil {
                    devices[ref]?.kind = NodeType(rawValue: name)
                } else {
                    report.skip(StateDiagramReport.styling)
                }
            }
        }

        /// `subgraph name["Title"]`, `subgraph name [Title]`, `subgraph "Title"` or
        /// `subgraph Title`.
        mutating func subgraph() -> Bool {
            guard take(/subgraph(?![\w\-])[ \t]*/) != nil else { return false }
            place += 1
            // Never a name Mermaid reads: it has a space.
            var ref = "subgraph \(place)"
            var title = ""
            if let m = take(/([^\s\[\];"]+)[ \t]*\[[ \t]*(?:"([^"]*)"|([^\]\n]*))[ \t]*\]/) {
                ref = String(m.1)
                title = m.2.map(MermaidNetwork.decoded) ?? MermaidNetwork.decoded((m.3 ?? "").trimmed[...])
            } else if let m = take(/"([^"]*)"/) {
                title = MermaidNetwork.decoded(m.1)
            } else if let m = take(/[^\n;]+/) {
                title = MermaidNetwork.decoded(m.trimmed[...])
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
        /// anything in it is taken for a device.
        mutating func chain() {
            let known = classes.count
            guard var from = nodes() else { return refuse() }
            var named = from
            var made: [ICanvas.Link] = []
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
                            made.append(ICanvas.Link(from: a.ref, to: b.ref, label: line.label, kind: line.kind))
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
                var d = devices[n.ref] ?? Device(place: place)
                if d.parent == nil, let here = open.last, here != n.ref { d.parent = here }
                if let text = n.text { d.text = text }
                devices[n.ref] = d
            }
            links += made
            if bent > 0 { report.approximate(MermaidNetwork.arrows, bent) }
            if hidden { report.skip(StateDiagramReport.styling) }
        }

        /// Nodes joined with `&`.
        mutating func nodes() -> [Named]? {
            guard let first = node() else { return nil }
            var out = [first]
            while take(/[ \t]*&/) != nil {
                guard let next = node() else { return nil }
                out.append(next)
            }
            return out
        }

        /// A name, its shape with its text, and its classes. A hyphen is a name's unless a line
        /// begins with it (`web-1---db`).
        mutating func node() -> Named? {
            guard let m = take(/[ \t]*((?:[\p{L}\p{N}\p{M}_.\/]|-(?![\-.]))+)/) else { return nil }
            var out = Named(ref: String(m.1))
            if let m = take(/@\{((?:"[^"]*"|[^"}])*)\}/) {
                if let label = m.1.firstMatch(of: /label[ \t]*:[ \t]*"([^"]*)"/) {
                    out.text = MermaidNetwork.decoded(label.1)
                }
            } else {
                out.text = shape()
            }
            while let m = take(/:::([\w\-]+)/) { style(out.ref, String(m.1)) }
            return out
        }

        /// Mermaid's shapes, the longer openings first.
        static let brackets: [(open: String, close: [String])] = [
            ("(((", [")))"]), ("((", ["))"]), ("([", ["])"]), ("(", [")"]), ("[[", ["]]"]), ("[(", [")]"]),
            ("[/", ["/]", "\\]"]), ("[\\", ["\\]", "/]"]), ("[", ["]"]), ("{{", ["}}"]), ("{", ["}"]), (">", ["]"]),
        ]

        /// The text in a node's shape; nil, with nothing taken, when it has none.
        mutating func shape() -> String? {
            let start = rest
            for b in Self.brackets where rest.hasPrefix(b.open) {
                _ = take(b.open)
                if let m = take(/[ \t]*"([^"]*)"[ \t]*/) {
                    for close in b.close where take(close) { return MermaidNetwork.decoded(m.1) }
                } else {
                    let line = rest.prefix { $0 != "\n" }
                    let ends = b.close.compactMap { line.range(of: $0) }
                    if let end = ends.min(by: { $0.lowerBound < $1.lowerBound }) {
                        rest = rest[end.upperBound...]
                        return MermaidNetwork.decoded(String(line[..<end.lowerBound]).trimmed[...])
                    }
                }
                rest = start
            }
            return nil
        }

        /// A line between nodes: its kind by its look, whether it has an arrow or another end a
        /// link has none of, and its label (`---|label|` or `-- label ---`).
        mutating func line() -> (kind: String, isDirected: Bool, label: String)? {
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
                    label = m.1.map(MermaidNetwork.decoded) ?? MermaidNetwork.decoded((m.2 ?? "").trimmed[...])
                    ends[1] = m.3
                } else if m.4.isEmpty, drawn.hasSuffix("=="), !drawn.hasSuffix("===") {
                    guard let m = take(/[ \t]*(?:"([^"]*)"|((?:(?!==)[^\n"])+))[ \t]*={2,}([>ox]?)/) else { return nil }
                    label = m.1.map(MermaidNetwork.decoded) ?? MermaidNetwork.decoded((m.2 ?? "").trimmed[...])
                    ends[1] = m.3
                }
            } else if let m = take(/[ \t]*([<ox]?)-\.[ \t]*(?:"([^"]*)"|((?:(?!\.-)[^\n"])+))[ \t]*\.+-([>ox]?)/) {
                kind = "wireless"
                ends = [m.1, m.4]
                label = m.2.map(MermaidNetwork.decoded) ?? MermaidNetwork.decoded((m.3 ?? "").trimmed[...])
            } else {
                return nil
            }
            if label == nil, let m = take(/[ \t]*\|[ \t]*(?:"([^"]*)"|([^|\n]*))[ \t]*\|/) {
                label = m.1.map(MermaidNetwork.decoded) ?? MermaidNetwork.decoded((m.2 ?? "").trimmed[...])
            }
            if kind == "wireless", ends == ["o", "o"] { return ("vpn", false, label ?? "") }
            return (kind, ends.contains { !$0.isEmpty }, label ?? "")
        }
    }

    static func decoded(_ s: Substring) -> String { rule.decoded(String(s)) }
}

extension MermaidFormat.Flavour {
    /// A Mermaid flowchart that carries our mark, read as the network type when it's loaded
    /// (OPN-142, D864). Any other flowchart is `flowchart`'s.
    public static let network = MermaidFormat.Flavour(
        "network", opens: { $0.hasPrefix("flowchart") || $0.hasPrefix("graph") },
        claims: { MermaidNetwork.claims($0) }, write: { MermaidNetwork.export($0) },
        read: { MermaidNetwork.parse($0, title: $1, report: &$2) }, plantUML: { PlantUMLFormat.graph($0) })
}
