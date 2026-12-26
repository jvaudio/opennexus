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
    static let rule = MermaidNames(reserved: MermaidFlow.words, separator: "", readsLineBreaks: true)

    /// Whether a flowchart's lines, after its header, are a network's.
    static func claims(_ lines: [String]) -> Bool {
        // Asked of every flowchart, so the pattern is made once and few lines get to it.
        let ours = /classDef[ \t]+openNexusNetwork(?![\w\-])/
        return lines.contains { $0.contains(mark) && $0.trimmed.prefixMatch(of: ours) != nil }
    }

    // MARK: Export

    /// Any canvas. Its topics are devices (its root too, where that isn't the title); its
    /// boundaries and zones are subgraphs, nested when one holds another. A topic under another
    /// is linked to it, as the canvas draws it.
    public static func export(_ c: Canvas) -> String {
        let outline = MermaidOutline(c, writesEmpty: true)
        let devices = outline.topics
        let parents = c.parentMap()
        let meaning = Dictionary(
            c.boundaries.map { (c.textRef(.boundary($0.id)), $0.meaning) }, uniquingKeysWith: { a, _ in a })

        // Every device and subgraph has a name of its own: its text where that is one, else a
        // name made from it, numbered in the order they are written. What it is called is always
        // its label.
        let names = rule.names(outline.items(topic: "Device", group: "Group") { c.nodes[$0]?.text ?? "" })

        func style(_ s: String) -> String? {
            s.wholeMatch(of: /[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*/) == nil ? nil : classPrefix + s
        }
        func device(_ id: NodeID) -> String {
            let kind = DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue
            let shape = kind.flatMap { shapes[$0] } ?? ("[", "]")
            let label = "\"\(rule.escaped(c.nodes[id]?.text ?? ""))\""
            return "\(names[.topic(id)] ?? "")\(shape.open)\(label)\(shape.close)"
                + (kind.flatMap(style).map { ":::\($0)" } ?? "")
        }
        /// The lines of a subgraph's body, or the diagram's.
        func body(_ nodes: [NodeID], _ groups: [EndGroup]) -> [String] {
            var out: [String] = []
            for x in outline.inside(nodes, groups) {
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
            e.topic.map { names[.topic($0)] } ?? names[.group(c.textRef(e))]
        }

        var out = ""
        if let title = outline.title, !title.isEmpty {
            out += "---\ntitle: \(MermaidFormat.yamlScalar(title))\n---\n"
        }
        out += "flowchart TD\n    classDef \(mark) stroke-width:1px\n"
        for l in body(outline.loose, outline.groups) { out += "    \(l)\n" }
        for id in devices {
            guard let p = parents[id], let a = names[.topic(p)], let b = names[.topic(id)] else { continue }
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

    /// Reads a network's flowchart text (its header line already read). Nil when no such type is
    /// loaded: it is then a flowchart.
    static func parse(_ lines: [String], title: String, report: inout ImportReport) throws -> ICanvas? {
        guard let type = self.type else { return nil }
        let words = MermaidFlowReader.Dialect(
            classPrefix: classPrefix, mark: mark, statement: statement, styling: StateDiagramReport.styling)
        let reader = try MermaidFlowReader(lines, words, title: title, report: report)
        report = reader.report
        if reader.arrows > 0 { report.approximate(arrows, reader.arrows) }

        // A name that is a subgraph's is never a device, wherever it was first read.
        let devices = reader.vertices.filter { reader.subgraphs[$0.key] == nil }
        // Each device's kind and each subgraph's meaning, now that all are read.
        var kinds: [String: NodeType] = [:]
        var meaning: [String: String] = [:]
        for (ref, name) in reader.classes {
            if reader.subgraphs[ref] != nil, meanings.contains(name) {
                meaning[ref] = name
            } else if devices[ref] != nil {
                kinds[ref] = NodeType(rawValue: name)
            } else {
                report.skip(StateDiagramReport.styling)
            }
        }
        // What is in each subgraph, and under nil what is in none, as placed.
        var held: [String?: [(place: Int, ref: String, isGroup: Bool)]] = [:]
        for (ref, d) in devices { held[d.parent, default: []].append((d.place, ref, false)) }
        for (ref, s) in reader.subgraphs { held[s.parent, default: []].append((s.place, ref, true)) }
        var groups: [ICanvas.Group] = []
        var topics: [ITopic] = []
        // The topics as placed, those of each subgraph where that is; its own group comes before the
        // ones in it. A list of what is still to do, not a function that calls itself: a hundred
        // subgraphs deep, that ran out of a background thread's stack.
        enum Step {
            case enter(ref: String, isGroup: Bool)
            /// The end of a subgraph, whose group and first topic are these.
            case leave(group: Int, first: Int)
        }
        func steps(in parent: String?) -> [Step] {
            (held[parent] ?? []).sorted { $0.place > $1.place }.map { .enter(ref: $0.ref, isGroup: $0.isGroup) }
        }
        var todo = steps(in: nil)
        while let step = todo.popLast() {
            switch step {
            case .enter(let ref, isGroup: true):
                var g = ICanvas.Group(refs: [], title: reader.subgraphs[ref]?.title ?? "", ref: ref)
                g.meaning = meaning[ref]
                todo.append(.leave(group: groups.count, first: topics.count))
                todo += steps(in: ref)
                groups.append(g)
            case .enter(let ref, isGroup: false):
                var t = ITopic(devices[ref]?.text ?? ref, ref: ref)
                t.nodeType = kinds[ref]
                topics.append(t)
            case .leave(let group, let first):
                if first == topics.count {
                    // A boundary is around something; the ones in this one were empty too.
                    groups.removeSubrange(group...)
                    report.skip(emptyGroup)
                } else {
                    groups[group].refs = topics[first...].compactMap(\.ref)
                }
            }
        }
        var root = ITopic(title)
        root.children = topics
        var ic = ICanvas(title: title, root: root)
        // The title isn't a device: pasting leaves it out.
        ic.synthesizedRoot = true
        ic.type = type
        ic.groups = groups
        let lineKinds = DiagramDescriptor[type].kit?.edgeKinds ?? []
        ic.links = reader.links.map { l in
            var link = ICanvas.Link(from: l.from, to: l.to, label: l.label)
            let kind = lineKinds.first { $0.id == l.kind } ?? lineKinds.first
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
}

extension MermaidFormat.Flavour {
    /// A Mermaid flowchart that carries our mark, read as the network type when it's loaded
    /// (OPN-142, D864). Any other flowchart is `flowchart`'s.
    public static let network = MermaidFormat.Flavour(
        "network", headers: MermaidFormat.flowHeaders, needsDirection: true,
        opens: { $0.hasPrefix("flowchart") || $0.hasPrefix("graph") },
        claims: { MermaidNetwork.claims($0) },
        write: { MermaidNetwork.export($0) },
        read: { try MermaidNetwork.parse($0, title: $1, report: &$2) }, plantUML: { PlantUMLFormat.graph($0) })
}
