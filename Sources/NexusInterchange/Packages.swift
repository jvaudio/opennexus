import CryptoKit
import Foundation
import NexusCore
import NexusFormat

// MARK: draw.io

public enum DrawIOFormat {
    /// A node's box and colours, from the canvas layout (falls back to a simple grid).
    public struct Frame: Sendable, Equatable {
        public var x, y, width, height: Double
        public var fill: String?
        public var stroke: String?
        public var shape: String?
        public init(
            x: Double, y: Double, width: Double, height: Double, fill: String? = nil, stroke: String? = nil,
            shape: String? = nil
        ) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.fill = fill
            self.stroke = stroke
            self.shape = shape
        }
    }

    public static func export(_ canvas: Canvas, frames: [NodeID: Frame] = [:]) -> String {
        let c = canvas.rejoined
        var cells = ["    <mxCell id=\"0\"/>", "    <mxCell id=\"1\" parent=\"0\"/>"]
        var row = 0
        var fallback: [NodeID: Frame] = [:]
        c.walk { id, n, d in
            fallback[id] = Frame(
                x: Double(d) * 220, y: Double(row) * 60, width: max(120, Double(n.text.count) * 8), height: 40)
            row += 1
        }
        for id in c.floating { fallback[id] = Frame(x: 0, y: Double(row) * 60, width: 140, height: 40); row += 1 }
        // Branches under floating, summary and callout topics, so relationships can reach them.
        for top in c.tops.dropFirst() {
            c.walk(from: top) { id, n, d in
                guard fallback[id] == nil else { return }
                fallback[id] = Frame(
                    x: Double(d) * 220, y: Double(row) * 60, width: max(120, Double(n.text.count) * 8), height: 40)
                row += 1
            }
        }
        let parents = c.parentMap()
        let ids = [c.root] + c.tops.flatMap { c.subtree($0) }.filter { $0 != c.root }
        // Zones first so they sit behind their topics; relationships can end on them.
        for z in c.zones {
            var x = z.origin.x
            var y = z.origin.y
            var w = z.width
            var h = z.height
            if z.autoResize {
                let fs = z.members.flatMap { c.subtree($0) }.compactMap { frames[$0] ?? fallback[$0] }
                if let x0 = fs.map(\.x).min(), let y0 = fs.map(\.y).min(), let x1 = fs.map({ $0.x + $0.width }).max(),
                    let y1 = fs.map({ $0.y + $0.height }).max()
                {
                    let (r, b) = (max(x + w, x1 + 24), max(y + h, y1 + 24))
                    (x, y) = (min(x, x0 - 24), min(y, y0 - 44))
                    (w, h) = (r - x, b - y)
                }
            }
            let style = [
                "rounded=1", "arcSize=4", "whiteSpace=wrap", "html=1", "fillColor=none", "verticalAlign=top",
                "align=left", "spacingLeft=12", "fontStyle=1", "strokeColor=\(z.color ?? "#7A4CC2")",
            ]
            cells.append(
                "    <mxCell id=\"\(c.textRef(.zone(z.id)))\" value=\"\(XML.escape(z.title))\" style=\"\(style.joined(separator: ";"))\(z.frame == "dashed" ? ";dashed=1" : "");\" vertex=\"1\" parent=\"1\">\n"
                    + "      <mxGeometry x=\"\(fmt(x))\" y=\"\(fmt(y))\" width=\"\(fmt(w))\" height=\"\(fmt(h))\" as=\"geometry\"/>\n    </mxCell>"
            )
        }
        // Boundaries that relationships end on get a cell behind their branches too (D182).
        // On a network they are the diagram's subnets and zones, so each has one (OPN-142).
        // So has each on any type whose central topic is its title: an architecture diagram's VPCs
        // (OPN-388).
        let links = DiagramDescriptor[c.type].drawsLinks
        let titled = DiagramCatalog.hasTitle(c.type)
        if links || titled { cells += allBoundaries(c) { frames[$0] ?? fallback[$0] } }
        let ended = Set(c.relationships.flatMap { [$0.from.boundary, $0.to.boundary] }.compactMap(\.self))
        for b in c.boundaries where !links && !titled && ended.contains(b.id) {
            let fs = b.nodes.flatMap { c.subtree($0) }.compactMap { frames[$0] ?? fallback[$0] }
            guard let x0 = fs.map(\.x).min(), let y0 = fs.map(\.y).min(), let x1 = fs.map({ $0.x + $0.width }).max(),
                let y1 = fs.map({ $0.y + $0.height }).max()
            else { continue }
            let band = b.title.isEmpty ? 0.0 : 20
            cells.append(
                boundaryCell(
                    c.textRef(.boundary(b.id)), b,
                    Frame(x: x0 - 16, y: y0 - 16 - band, width: x1 - x0 + 32, height: y1 - y0 + 32 + band)))
        }
        for id in ids {
            guard let n = c.nodes[id], let f = frames[id] ?? fallback[id] else { continue }
            // A diagram's title is words over it, not a shape in it.
            if titled, id == c.root {
                cells.append(
                    "    <mxCell id=\"\(id.rawValue)\" value=\"\(XML.escape(n.text))\" style=\"text;html=1;fontSize=20;fontStyle=1;align=left;verticalAlign=middle;\" vertex=\"1\" parent=\"1\">\n"
                        + "      <mxGeometry x=\"\(fmt(f.x))\" y=\"\(fmt(f.y))\" width=\"\(fmt(f.width))\" height=\"\(fmt(f.height))\" as=\"geometry\"/>\n    </mxCell>"
                )
                continue
            }
            var style = ["whiteSpace=wrap", "html=1"]
            let type = DiagramCatalog.effectiveType(id, in: c, parents: parents)
            switch f.shape ?? type?.rawValue {
            case "diamond"?, "decision"?: style.append("rhombus")
            case "stadium"?, "start"?, "end"?: style += ["rounded=1", "arcSize=50"]
            case "cylinder"?, "store"?, "db"?: style.append("shape=cylinder3")
            case "parallelogram"?, "io"?: style.append("shape=parallelogram")
            case "circle"?, "ellipse"?: style.append("ellipse")
            default: style.append("rounded=1")
            }
            style.append("fillColor=\(f.fill ?? (id == c.root ? "#1D1D22" : "#FFFFFF"))")
            style.append("strokeColor=\(f.stroke ?? "#5850EC")")
            if id == c.root && f.fill == nil { style.append("fontColor=#FFFFFF") }
            cells.append(
                "    <mxCell id=\"\(id.rawValue)\" value=\"\(XML.escape(n.text))\" style=\"\(style.joined(separator: ";"));\" vertex=\"1\" parent=\"1\">\n"
                    + "      <mxGeometry x=\"\(fmt(f.x))\" y=\"\(fmt(f.y))\" width=\"\(fmt(f.width))\" height=\"\(fmt(f.height))\" as=\"geometry\"/>\n    </mxCell>"
            )
        }
        var e = 0
        for id in ids {
            guard let p = parents[id], let n = c.nodes[id] else { continue }
            if titled, p == c.root { continue }
            e += 1
            if links {
                // A device under another is linked to it, as the type's first kind.
                var r = Relationship(id: "e\(e)", from: p, to: id, label: n.edgeLabel ?? "")
                DiagramDescriptor[c.type].kit?.edgeKinds.first?.apply(to: &r)
                cells.append(link(r.id, p.rawValue, id.rawValue, r))
                continue
            }
            cells.append(
                edge("e\(e)", p.rawValue, id.rawValue, n.edgeLabel ?? "", dashed: false, color: frames[id]?.stroke))
        }
        for r in c.relationships where c.has(r.from) && c.has(r.to) {
            e += 1
            cells.append(
                links
                    ? link("e\(e)", c.textRef(r.from), c.textRef(r.to), r)
                    : edge("e\(e)", c.textRef(r.from), c.textRef(r.to), r.label, dashed: true, color: nil))
        }
        let name = XML.escape(c.title.isEmpty ? "Page-1" : c.title)
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <mxfile host="OpenNexus">
              <diagram name="\(name)" id="\(c.id.rawValue)">
                <mxGraphModel grid="1" gridSize="10" page="0">
                  <root>
            \(cells.map { "  " + $0.replacingOccurrences(of: "\n", with: "\n  ") }.joined(separator: "\n"))
                  </root>
                </mxGraphModel>
              </diagram>
            </mxfile>

            """
    }

    static func fmt(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    static func boundaryCell(_ ref: String, _ b: Boundary, _ f: Frame) -> String {
        let style = [
            "rounded=1", "arcSize=8", "whiteSpace=wrap", "html=1", "fillColor=none", "verticalAlign=top",
            "align=left", "spacingLeft=8", "dashed=1", "strokeColor=\(b.color ?? "#5850EC")",
        ]
        return
            "    <mxCell id=\"\(ref)\" value=\"\(XML.escape(b.title))\" style=\"\(style.joined(separator: ";"));\" vertex=\"1\" parent=\"1\">\n"
            + "      <mxGeometry x=\"\(fmt(f.x))\" y=\"\(fmt(f.y))\" width=\"\(fmt(f.width))\" height=\"\(fmt(f.height))\" as=\"geometry\"/>\n    </mxCell>"
    }

    /// Every boundary, ended on or not (OPN-142, OPN-388), the outer ones first so they sit behind:
    /// each around its topics and around the boxes of the boundaries wholly inside it.
    static func allBoundaries(_ c: Canvas, frame: (NodeID) -> Frame?) -> [String] {
        let members = c.boundaries.map { Set($0.nodes.flatMap { c.subtree($0) }) }
        // Smallest first; of two around the same topics, the later is the inner one.
        let inward = c.boundaries.indices.sorted { (members[$0].count, $1) < (members[$1].count, $0) }
        var boxes: [(index: Int, box: Frame)] = []
        for i in inward {
            let inner = boxes.filter { members[$0.index].isSubset(of: members[i]) }.map(\.box)
            let held = members[i].compactMap(frame) + inner
            guard let x0 = held.map(\.x).min(), let y0 = held.map(\.y).min(),
                let x1 = held.map({ $0.x + $0.width }).max(), let y1 = held.map({ $0.y + $0.height }).max()
            else { continue }
            let band = c.boundaries[i].title.isEmpty ? 0.0 : 20
            boxes.append(
                (i, Frame(x: x0 - 16, y: y0 - 16 - band, width: x1 - x0 + 32, height: y1 - y0 + 32 + band)))
        }
        return boxes.reversed().map { i, box in
            boundaryCell(c.textRef(.boundary(c.boundaries[i].id)), c.boundaries[i], box)
        }
    }

    /// A network's link (OPN-142): its dash, width and ends as drawn, straight unless it has
    /// another line here.
    static func link(_ id: String, _ a: String, _ b: String, _ r: Relationship) -> String {
        func cap(_ i: Int) -> String { i < r.ends.count && r.ends[i] != "none" ? "classic" : "none" }
        var style = ["html=1", "startArrow=\(cap(0))", "endArrow=\(cap(1))", "strokeWidth=\(fmt(r.width))"]
        if r.line == "elbow" { style.append("edgeStyle=orthogonalEdgeStyle") }
        if r.dash != "solid" { style.append("dashed=1") }
        if r.dash == "dotted" { style.append("dashPattern=1 3") }
        return
            "    <mxCell id=\"\(id)\" value=\"\(XML.escape(r.label))\" style=\"\(style.joined(separator: ";"));\" edge=\"1\" parent=\"1\" source=\"\(XML.escape(a))\" target=\"\(XML.escape(b))\">\n"
            + "      <mxGeometry relative=\"1\" as=\"geometry\"/>\n    </mxCell>"
    }

    static func edge(_ id: String, _ a: String, _ b: String, _ label: String, dashed: Bool, color: String?) -> String {
        var style = ["edgeStyle=orthogonalEdgeStyle", "curved=1", "html=1", "endArrow=\(dashed ? "classic" : "none")"]
        if dashed { style.append("dashed=1") }
        if let color { style.append("strokeColor=\(color)") }
        return
            "    <mxCell id=\"\(id)\" value=\"\(XML.escape(label))\" style=\"\(style.joined(separator: ";"));\" edge=\"1\" parent=\"1\" source=\"\(XML.escape(a))\" target=\"\(XML.escape(b))\">\n"
            + "      <mxGeometry relative=\"1\" as=\"geometry\"/>\n    </mxCell>"
    }

    /// Plain or compressed (`deflate` + base64 + URL-encoded) diagrams; one canvas per page.
    public static func parse(_ data: Data, name: String, report: inout ImportReport) throws -> [ICanvas] {
        let root = try XML.parse(data, name: name)
        var models: [(String, MiniXMLElement)] = []
        if root.localName == "mxGraphModel" {
            models = [(name, root)]
        } else {
            for (i, d) in root.kids("diagram").enumerated() {
                let title = d.attr("name") ?? "Page \(i + 1)"
                if let m = d.kid("mxGraphModel") {
                    models.append((title, m))
                } else if let text = d.stringValue?.trimmed, !text.isEmpty {
                    guard let raw = Data(base64Encoded: text),
                        let inflated = try? (raw as NSData).decompressed(using: .zlib) as Data,
                        let xml = String(data: inflated, encoding: .utf8)?.removingPercentEncoding,
                        let m = try? XML.parse(Data(xml.utf8), name: name)
                    else {
                        report.skip("Page “\(title)” couldn’t be decompressed")
                        continue
                    }
                    models.append((title, m))
                }
            }
        }
        report.sheets = models.count
        return models.map { canvas($0.0, $0.1, report: &report) }
    }

    static func plain(_ html: String) -> String {
        var s = html.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<div>", with: "\n")
        s = s.replacing(/<[^>]+>/, with: "")
        return s.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").trimmed
    }

    static func canvas(_ title: String, _ m: MiniXMLElement, report: inout ImportReport) -> ICanvas {
        var g = MermaidFormat.Graph()
        let cells = m.kid("root")?.kids("mxCell") ?? m.descendants("mxCell")
        // Cells wrapped in <object>/<UserObject> carry the label on the wrapper.
        let wrapped = (m.kid("root")?.kids() ?? []).filter { $0.localName == "object" || $0.localName == "UserObject" }
        var all: [(id: String, value: String, cell: MiniXMLElement)] = cells.compactMap { c in
            c.attr("id").map { ($0, c.attr("value") ?? "", c) }
        }
        for w in wrapped {
            if let id = w.attr("id"), let c = w.kid("mxCell") { all.append((id, w.attr("label") ?? "", c)) }
        }
        var containers = Set<String>()
        for (id, value, c) in all where c.attr("vertex") == "1" {
            let style = c.attr("style") ?? ""
            if style.contains("swimlane") || style.contains("container=1") || style.contains("group") {
                containers.insert(id)
                g.groups.append((plain(value), []))
                continue
            }
            let shape: String? =
                style.contains("rhombus")
                ? "diamond"
                : style.contains("ellipse")
                    ? "stadium"
                    : style.contains("cylinder") ? "cylinder" : style.contains("parallelogram") ? "parallelogram" : nil
            let text = plain(value)
            if text.isEmpty && style.contains("text") { continue }
            g.node(id, text, shape)
            if let p = c.attr("parent"), containers.contains(p), let gi = g.groups.indices.last {
                g.groups[gi].1.append(id)
            }
        }
        for (_, value, c) in all where c.attr("edge") == "1" {
            guard let a = c.attr("source"), let b = c.attr("target"), g.text[a] != nil, g.text[b] != nil else {
                report.skip("Connector without both ends")
                continue
            }
            g.edges.append((a, b, plain(value), (c.attr("style") ?? "").contains("dashed=1")))
        }
        let flow = g.shape.values.contains { $0 == "diamond" || $0 == "stadium" }
        return MermaidFormat.graphCanvas(g, title: title, type: flow ? .flowchart : .mindmap)
    }
}

// MARK: FreeMind / Freeplane

public enum FreeMindFormat {
    static func icon(_ b: String) -> String? {
        if b.hasPrefix("full-"), let n = Int(b.dropFirst(5)), (1...9).contains(n) { return "priority-\(n)" }
        switch b {
        case "help": return "symbol-question"
        case "messagebox_warning", "yes": return "symbol-exclaim"
        case "button_ok": return "symbol-check"
        case "button_cancel", "stop-sign": return "symbol-cross"
        case "flag", "flag-red": return "flag-red"
        case "flag-green": return "flag-green"
        case "flag-orange", "flag-yellow": return "flag-orange"
        case "flag-blue": return "flag-blue"
        case "bookmark", "star": return "star-gold"
        case "forward", "back", "up", "down": return "symbol-arrow"
        default: return nil
        }
    }

    public static func parse(_ data: Data, name: String, report: inout ImportReport) throws -> ICanvas {
        let root = try XML.parse(data, name: name)
        guard root.localName == "map", let top = root.kid("node") else {
            throw ImportError.invalid(name, "no FreeMind map")
        }
        var links: [ICanvas.Link] = []
        var groups: [ICanvas.Group] = []
        func topic(_ e: MiniXMLElement) -> ITopic {
            var text = e.attr("TEXT") ?? ""
            var t = ITopic("", ref: e.attr("ID"))
            for rc in e.kids("richcontent") {
                let body = DrawIOFormat.plain(rc.xmlString)
                if rc.attr("TYPE") == "NOTE" {
                    t.note = body
                } else if rc.attr("TYPE") == "NODE" || rc.attr("TYPE") == nil {
                    text = body
                }
                if rc.attr("TYPE") == "DETAILS" { t.note = (t.note.map { $0 + "\n\n" } ?? "") + body }
            }
            t.text = text
            t.link = e.attr("LINK")
            t.folded = e.attr("FOLDED") == "true"
            for i in e.kids("icon") {
                guard let b = i.attr("BUILTIN") else { continue }
                if let m = icon(b) { t.markers.append(m) } else { report.skip("Icon “\(b)” (no equivalent)") }
            }
            for a in e.kids("arrowlink") {
                if let to = a.attr("DESTINATION"), let from = t.ref {
                    links.append(ICanvas.Link(from: from, to: to, label: a.attr("MIDDLE_LABEL") ?? ""))
                }
            }
            for a in e.kids("attribute") {
                if let n = a.attr("NAME"), let v = a.attr("VALUE") { t.labels.append("\(n): \(v)") }
            }
            if e.kid("hook") != nil { report.skip("FreeMind plug-in data") }
            return t
        }
        /// A topic's cloud, after those of the topics under it.
        func cloud(_ e: MiniXMLElement) {
            if e.kid("cloud") != nil, let r = e.attr("ID") { groups.append(ICanvas.Group(refs: [r])) }
        }
        let r = TopicTree.read([top], under: { $0.kids("node") }, topic: topic, leave: cloud)[0]
        report.sheets = 1
        var ic = ICanvas(title: r.text, root: r)
        ic.links = links
        ic.groups = groups
        return ic
    }
}

// MARK: MindManager (.mmap)

public enum MindManagerFormat {
    public static func parse(
        _ data: Data, name: String, timeZone: TimeZone = .current, report: inout ImportReport
    ) throws -> ICanvas {
        guard !data.isEmpty else { throw ImportError.empty(name) }
        let files = try Zip.read(data)
        guard let doc = files["Document.xml"] else { throw ImportError.invalid(name, "no Document.xml inside") }
        let root = try XML.parse(doc, name: name)
        guard let top = root.kid("OneTopic")?.kid("Topic") else { throw ImportError.invalid(name, "no central topic") }
        func topic(_ e: MiniXMLElement) -> ITopic {
            var t = ITopic(e.kid("Text")?.attr("PlainText") ?? "", ref: e.attr("OId"))
            if let n = e.kid("NotesGroup")?.kid("NotesXhtmlData") {
                t.note = n.attr("PreviewPlainText") ?? DrawIOFormat.plain(n.xmlString)
            }
            t.link = e.kid("Hyperlink")?.attr("Url")
            if let task = e.kid("Task") { MindManagerTask.read(task, into: &t, zone: timeZone, report: &report) }
            for icon in e.kid("IconsGroup")?.descendants("Icon") ?? [] {
                let type = icon.attr("IconType") ?? ""
                if let n = Int(type.filter(\.isNumber)), type.contains("Prio"), (1...9).contains(n) {
                    t.markers.append("priority-\(n)")
                } else if !type.isEmpty {
                    report.skip("Icon “\(type.split(separator: ":").last ?? "")” (no equivalent)")
                }
            }
            t.labels = e.kid("TextLabels")?.descendants("TextLabel").compactMap { $0.attr("TextLabelName") } ?? []
            if e.kid("Image") != nil { report.skip("Topic image") }
            return t
        }
        func topics(_ tops: [MiniXMLElement]) -> [ITopic] {
            TopicTree.read(tops, under: { $0.kid("SubTopics")?.kids("Topic") ?? [] }, topic: topic)
        }
        let r = topics([top])[0]
        var ic = ICanvas(title: r.text, root: r)
        ic.floating = topics(root.kid("FloatingTopics")?.kids("Topic") ?? [])
        for rel in root.descendants("Relationship") {
            let refs = rel.descendants("ObjectReference").compactMap { $0.attr("OIdRef") }
            guard refs.count == 2 else { continue }
            // A task dependency drawn as a relationship: the first end waits for nothing,
            // the second waits for the first (D208).
            if let dep = MindManagerTask.dependency(rel, predecessor: refs[0]) {
                let added = ic.updateTopic(ref: refs[1]) { t in
                    var task = t.task ?? ITask()
                    task.done = task.done || t.todo == true
                    task.after.append(dep)
                    t.task = task
                }
                if !added { report.skip("Task dependency on a missing topic") }
                continue
            }
            ic.links.append(ICanvas.Link(from: refs[0], to: refs[1]))
        }
        if root.descendants("Boundary").count > 0 { report.skip("Boundary", root.descendants("Boundary").count) }
        report.sheets = 1
        return ic
    }
}

/// MindManager's task info (`<ap:Task>`), read tolerantly like Xmind's (D149, D208).
enum MindManagerTask {
    /// Start, due, duration, progress, resources, priority and dependencies. A topic with
    /// only a percentage of 0 or 100 stays a plain to-do.
    static func read(_ e: MiniXMLElement, into t: inout ITopic, zone: TimeZone, report: inout ImportReport) {
        var task = ITask()
        var isTask = false
        var duration: (Double, String)?
        for a in e.attributes ?? [] {
            guard let key = a.localName ?? a.name, let value = a.stringValue?.trimmed, !value.isEmpty else { continue }
            switch key.lowercased() {
            case "taskpercentage", "percentage", "percentcomplete", "progress":
                guard let v = Double(value) else { continue }
                let p = Int(max(0, min(100, v.rounded())))
                t.todo = p >= 100
                task.done = p >= 100
                if p > 0 && p < 100 {
                    task.progress = p
                    isTask = true
                }
            case "taskpriority", "priority":
                if let n = Int(value.filter(\.isNumber)), (1...9).contains(n),
                    !t.markers.contains(where: {
                        $0.hasPrefix("priority-")
                    })
                {
                    t.markers.append("priority-\(n)")
                }
            case "startdate", "start", "startdatetime":
                task.start = XmindTask.date(value, zone: zone) ?? task.start
                isTask = isTask || task.start != nil
            case "duedate", "due", "duedatetime", "enddate", "finishdate", "deadline":
                task.due = XmindTask.date(value, zone: zone) ?? task.due
                isTask = isTask || task.due != nil
            case "resources", "resource", "owner", "assignedto":
                let names = value.split(whereSeparator: { $0 == ";" || $0 == "," }).map(\.trimmed).filter {
                    !$0.isEmpty
                }
                if !names.isEmpty {
                    task.owner = names.joined(separator: ", ")
                    isTask = true
                }
            case "duration":
                if let v = Double(value.filter { $0.isNumber || $0 == "." }) {
                    duration = (v, e.attr("DurationUnit") ?? e.attr("DurationType") ?? value)
                }
            case "durationunit", "durationtype", "efforttype", "milestone": continue
            default: report.skip("Task field “\(key)”")
            }
        }
        for d in e.kids() {
            guard let ref = d.attr("OIdRef") ?? d.attr("TopicOIdRef") ?? d.kid("ObjectReference")?.attr("OIdRef")
            else { continue }
            if ["dependency", "predecessor", "taskdependency"].contains((d.localName ?? "").lowercased()) {
                task.after.append(ITask.Dependency(ref: ref, type: type(d), lag: lag(d)))
                isTask = true
            }
        }
        // A duration in working days (MindManager plans on a Monday-to-Friday week).
        if let (v, unit) = duration, v > 0 {
            let u = unit.lowercased()
            let days =
                u.contains("week") ? v * 5 : u.contains("hour") ? v / 8 : u.contains("min") ? v / 480 : v
            let n = max(1, Int(days.rounded(.up)))
            let cal = WorkCalendar()
            if task.due == nil, let s = task.start {
                task.due = cal.finish(start: s, days: n)
            } else if task.start == nil, let d = task.due {
                task.start = cal.shift(cal.snapBack(d), by: -(n - 1))
            }
            isTask = true
        }
        if isTask { t.task = task }
    }

    /// FS, SS, FF or SF from `Type`/`DependencyType` in any spelling MindManager uses
    /// ("FS", "FinishToStart", "urn:mindjet:FinishToStart", "finish-to-start").
    static func type(_ e: MiniXMLElement) -> DependencyType {
        let raw =
            (e.attr("Type") ?? e.attr("DependencyType") ?? e.attr("LinkType") ?? "FS").lowercased()
            .split(separator: ":").last.map(String.init)?.replacingOccurrences(of: "-", with: "") ?? "fs"
        switch raw {
        case "ss", "starttostart": return .startToStart
        case "ff", "finishtofinish": return .finishToFinish
        case "sf", "starttofinish": return .startToFinish
        default: return .finishToStart
        }
    }

    static func lag(_ e: MiniXMLElement) -> Int {
        guard let raw = e.attr("Lag") ?? e.attr("LagDays"),
            let v = Double(raw.filter { $0.isNumber || $0 == "-" || $0 == "." })
        else { return 0 }
        return Int(max(-3650, min(3650, v.rounded())))
    }

    /// A relationship that MindManager marks as a task dependency: a `Dependency` element
    /// inside it, or a `DependencyType` / `Dependency="true"` attribute.
    static func dependency(_ rel: MiniXMLElement, predecessor: String) -> ITask.Dependency? {
        if let d = rel.descendants("Dependency").first ?? rel.descendants("TaskDependency").first {
            return ITask.Dependency(ref: predecessor, type: type(d), lag: lag(d))
        }
        if rel.attr("DependencyType") != nil || ["true", "1"].contains(rel.attr("Dependency")?.lowercased() ?? "") {
            return ITask.Dependency(ref: predecessor, type: type(rel), lag: lag(rel))
        }
        return nil
    }
}

// MARK: MindNode

public enum MindNodeFormat {
    /// A value of a property list's XML, read where it is. `PropertyListSerialization` calls itself for each level,
    /// and so does letting go of what it makes (OPN-482).
    private struct Value {
        let element: MiniXMLElement

        /// The value of a dictionary's key.
        subscript(key: String) -> Value? {
            guard element.localName == "dict" else { return nil }
            var isNext = false
            for e in element.kids() {
                if e.localName == "key" { isNext = e.stringValue == key } else if isNext { return Value(element: e) }
            }
            return nil
        }

        var string: String? { element.localName == "string" ? element.stringValue ?? "" : nil }
        var dictionaries: [Value] {
            element.localName == "array" ? element.kids("dict").map(Value.init) : []
        }
        /// A number, or 1 and 0 for true and false.
        var number: Int? {
            switch element.localName {
            case "true": 1
            case "false": 0
            case "integer": element.stringValue.flatMap { Int($0.trimmed) }
            case "real": element.stringValue.flatMap { Double($0.trimmed) }.flatMap(Int.init(exactly:))
            default: nil
            }
        }
    }

    /// The property list's top value. One that isn't XML, which is known by its header, or in the oldest form
    /// by not beginning as XML, is read by Foundation and written as XML first.
    private static func contents(_ data: Data) -> Value? {
        var xml = data
        let start = data.prefix(64).first { !" \t\r\n".utf8.contains($0) }
        if data.starts(with: Data("bplist".utf8)) || start == UInt8(ascii: "{") || start == UInt8(ascii: "(") {
            guard let any = try? PropertyListSerialization.propertyList(from: data, format: nil),
                let written = try? PropertyListSerialization.data(fromPropertyList: any, format: .xml, options: 0)
            else { return nil }
            xml = written
        }
        return MiniXML.parse(xml)?.kids().first.map(Value.init)
    }

    /// A `.mindnode` package (`contents.xml` property list) or its zipped single-file form.
    public static func parse(files: [String: Data], name: String, report: inout ImportReport) throws -> [ICanvas] {
        guard let plist = files["contents.xml"] ?? files.first(where: { $0.key.hasSuffix("/contents.xml") })?.value,
            let top = contents(plist), top.element.localName == "dict"
        else { throw ImportError.invalid(name, "no MindNode contents") }
        let map = top["mindMap"].flatMap { $0.element.localName == "dict" ? $0 : nil } ?? top
        func topic(_ n: Value) -> ITopic {
            var t = ITopic(
                DrawIOFormat.plain(n["title"]?["text"]?.string ?? n["title"]?.string ?? ""), ref: n["nodeID"]?.string)
            if let note = n["note"]?["text"]?.string { t.note = DrawIOFormat.plain(note) }
            if let done = n["task"], done.element.localName == "dict" { t.todo = done["state"]?.number == 1 }
            t.link = n["link"]?.string
            t.folded = n["folded"]?.number == 1
            return t
        }
        report.sheets = 1
        let tops = TopicTree.read(
            map["mainNodes"]?.dictionaries ?? [], under: { $0["subnodes"]?.dictionaries ?? [] }, topic: topic)
        guard !tops.isEmpty else { throw ImportError.invalid(name, "no topics") }
        var out = [ICanvas(title: tops[0].text, root: tops[0])]
        out[0].floating = Array(tops.dropFirst())
        for c in map["crossConnections"]?.dictionaries ?? [] {
            if let a = c["startNodeID"]?.string, let b = c["endNodeID"]?.string {
                out[0].links.append(ICanvas.Link(from: a, to: b, label: c["title"]?["text"]?.string ?? ""))
            }
        }
        return out
    }
}

// MARK: Word (.docx)

public enum WordFormat {
    /// A typeset formula (M48): an SVG with a PNG fallback, its size and its depth below the
    /// baseline in points.
    public struct Formula: Sendable {
        public var svg: Data
        public var png: Data
        public var width: Double
        public var height: Double
        public var depth: Double

        public init(svg: Data, png: Data, width: Double, height: Double, depth: Double) {
            self.svg = svg
            self.png = png
            self.width = width
            self.height = height
            self.depth = depth
        }
    }

    /// Typesets a formula's TeX, display or inline, for text `size` points tall; nil
    /// leaves it as its source.
    public typealias Typesetter = (_ source: String, _ display: Bool, _ size: Double) -> Formula?

    /// Headings for the outline (Title for the central topic), notes as paragraphs, and an
    /// optional diagram image after the title. With `typeset`, `/math` topics, and with
    /// `textMath` the `$…$` and `$$…$$` in titles and notes, are vector images (M48).
    public static func export(
        _ doc: DocumentModel, canvases: [Canvas]? = nil, images: [CanvasID: (png: Data, width: Int, height: Int)] = [:],
        typeset: Typesetter? = nil, textMath: Bool = true
    ) -> Data {
        var body = ""
        var rels = ""
        var media: [(String, Data)] = []
        // Each formula once, however often it's used: its relationships and size.
        var placed: [String: (png: String, svg: String, f: Formula)] = [:]
        var drawings = 0
        let sizes = ["Title": 26.0, "Heading1": 18, "Heading2": 15, "Heading3": 13, "Heading4": 12]
        func formula(_ source: String, display: Bool, size: Double) -> String? {
            let key = "\(display ? "D" : "I")\(size) \(source)"
            if placed[key] == nil {
                guard let f = typeset?(source, display, size) else { return nil }
                let n = placed.count + 1
                media.append(("formula\(n).png", f.png))
                media.append(("formula\(n).svg", f.svg))
                rels +=
                    "<Relationship Id=\"rIdMathPng\(n)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/formula\(n).png\"/><Relationship Id=\"rIdMathSvg\(n)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/formula\(n).svg\"/>"
                placed[key] = ("rIdMathPng\(n)", "rIdMathSvg\(n)", f)
            }
            guard let p = placed[key] else { return nil }
            drawings += 1
            let id = 1000 + drawings
            let cx = Int((p.f.width * 12_700).rounded())
            let cy = Int((p.f.height * 12_700).rounded())
            // Word sits an inline picture on the baseline; the run is lowered by the depth.
            let lower = Int((p.f.depth * 2).rounded())
            return
                "<w:r>\(lower > 0 ? "<w:rPr><w:position w:val=\"-\(lower)\"/></w:rPr>" : "")<w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/><wp:docPr id=\"\(id)\" name=\"Formula \(drawings)\" descr=\"\(XML.escape(source))\"/><a:graphic xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\"><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:nvPicPr><pic:cNvPr id=\"\(id)\" name=\"Formula \(drawings)\"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"\(p.png)\"><a:extLst><a:ext uri=\"{96DAC541-7B7A-43D3-8B79-37D633B846F1}\"><asvg:svgBlip xmlns:asvg=\"http://schemas.microsoft.com/office/drawing/2016/SVG/main\" r:embed=\"\(p.svg)\"/></a:ext></a:extLst></a:blip><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
        }
        func run(_ text: String) -> String {
            "<w:r><w:t xml:space=\"preserve\">\(XML.escape(text, attribute: false))</w:t></w:r>"
        }
        /// One line's runs: text, and with `typeset` its formulas as pictures.
        func runs(_ line: String, size: Double) -> String {
            guard typeset != nil, textMath else { return run(line) }
            let scan = MathMarkup.scan(line)
            guard !scan.formulas.isEmpty || !scan.escapes.isEmpty else { return run(line) }
            let ns = line as NSString
            let br = "<w:r><w:br/></w:r>"
            var out = ""
            var at = 0
            // A display formula has a line of its own, as on the canvas: the spaces beside
            // it go, and it breaks from the text before and after it.
            var afterDisplay = false
            func text(_ upTo: Int, beforeDisplay: Bool = false) {
                var s = Substring(ns.substring(with: NSRange(location: at, length: upTo - at)))
                if afterDisplay { s = s.drop { $0 == " " || $0 == "\t" } }
                if beforeDisplay { while s.last == " " || s.last == "\t" { s = s.dropLast() } }
                if afterDisplay, !s.isEmpty || beforeDisplay { out += br }
                afterDisplay = false
                if !s.isEmpty { out += run(s.replacingOccurrences(of: "\\$", with: "$")) }
            }
            for f in scan.formulas {
                let r = formula(f.source, display: f.display, size: size)
                text(f.range.location, beforeDisplay: f.display && r != nil)
                if let r {
                    if f.display, !out.isEmpty, !out.hasSuffix(br) { out += br }
                    out += r
                    afterDisplay = f.display
                } else {
                    out += run(ns.substring(with: f.range))
                }
                at = f.range.location + f.range.length
            }
            text(ns.length)
            return out
        }
        func para(_ text: String, style: String? = nil, indent: Int = 0, math: Bool = false) -> String {
            var p = "<w:p>"
            if style != nil || indent > 0 {
                p += "<w:pPr>" + (style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? "")
                if indent > 0 { p += "<w:ind w:left=\"\(indent * 360)\"/>" }
                p += "</w:pPr>"
            }
            let size = style.flatMap { sizes[$0] } ?? 11
            if math, let r = formula(text.trimmed, display: true, size: size) { return p + r + "</w:p>" }
            for (i, line) in text.components(separatedBy: "\n").enumerated() {
                if i > 0 { p += "<w:r><w:br/></w:r>" }
                p += runs(line, size: size)
            }
            return p + "</w:p>"
        }
        for (ci, c) in (canvases ?? doc.orderedCanvases).enumerated() {
            if ci > 0 { body += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" }
            if let img = images[c.id] {
                let rid = "rIdImg\(media.count + 1)"
                media.append(("image\(media.count + 1).png", img.png))
                rels +=
                    "<Relationship Id=\"\(rid)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/image\(media.count).png\"/>"
                // Fit 6.5 in wide.
                let cx = 5_943_600
                let cy = Int(Double(cx) * Double(img.height) / Double(max(img.width, 1)))
                body += para(c.nodes[c.root]?.text ?? c.title, style: "Title")
                body += """
                    <w:p><w:r><w:drawing><wp:inline><wp:extent cx="\(cx)" cy="\(cy)"/><wp:docPr id="\(media.count)" name="Diagram \(media.count)" descr="\(XML.escape(c.title))"/><a:graphic xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:nvPicPr><pic:cNvPr id="\(media.count)" name="image\(media.count).png"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="\(rid)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
                    """
            }
            c.walk { _, n, d in
                let math = n.textFormat == "math"
                if d == 0 {
                    if images[c.id] == nil { body += para(n.text, style: "Title", math: math) }
                } else if d <= 6 {
                    body += para(n.text, style: "Heading\(d)", math: math)
                } else {
                    body += para(math ? n.text : "• " + n.text, indent: d - 6, math: math)
                }
                if let note = n.note?.text, !note.trimmed.isEmpty { body += para(note.trimmed, indent: max(d - 6, 0)) }
            }
            // Comments as an appendix after each canvas's outline (M14, D162).
            var comments: [(String, TopicComment)] = []
            c.walk { _, n, _ in comments += n.comments.map { (n.text, $0) } }
            if !comments.isEmpty {
                body += para("Comments", style: "Heading1")
                for (topic, cm) in comments {
                    let who = [cm.author, String(cm.date.prefix(10))].filter { !$0.isEmpty }.joined(separator: " · ")
                    body += para(topic + (who.isEmpty ? "" : " · " + who), style: "CommentHead")
                    body += para(cm.text.trimmed, indent: 1)
                }
            }
        }
        let ns =
            "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\""
        var z = ZipWriter()
        z.add(
            "[Content_Types].xml",
            """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>\(placed.isEmpty ? "" : "<Default Extension=\"svg\" ContentType=\"image/svg+xml\"/>")<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/><Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>
            """)
        z.add(
            "_rels/.rels",
            """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/></Relationships>
            """)
        let title = (canvases ?? doc.orderedCanvases).first.map { $0.title } ?? ""
        z.add(
            "docProps/core.xml",
            """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>\(XML.escape(title, attribute: false))</dc:title></cp:coreProperties>
            """)
        z.add(
            "word/_rels/document.xml.rels",
            """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>\(rels)</Relationships>
            """)
        var styles =
            "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:rPr><w:sz w:val=\"22\"/></w:rPr></w:style>"
        styles +=
            "<w:style w:type=\"paragraph\" w:styleId=\"Title\"><w:name w:val=\"Title\"/><w:basedOn w:val=\"Normal\"/><w:pPr><w:spacing w:after=\"240\"/></w:pPr><w:rPr><w:b/><w:sz w:val=\"52\"/></w:rPr></w:style>"
        styles +=
            "<w:style w:type=\"paragraph\" w:styleId=\"CommentHead\"><w:name w:val=\"Comment Heading\"/><w:basedOn w:val=\"Normal\"/><w:pPr><w:keepNext/><w:spacing w:before=\"120\"/></w:pPr><w:rPr><w:b/></w:rPr></w:style>"
        for (i, size) in [36, 30, 26, 24, 22, 22].enumerated() {
            styles +=
                "<w:style w:type=\"paragraph\" w:styleId=\"Heading\(i + 1)\"><w:name w:val=\"heading \(i + 1)\"/><w:basedOn w:val=\"Normal\"/><w:pPr><w:keepNext/><w:spacing w:before=\"240\" w:after=\"80\"/><w:outlineLvl w:val=\"\(i)\"/></w:pPr><w:rPr><w:b/><w:sz w:val=\"\(size)\"/></w:rPr></w:style>"
        }
        z.add(
            "word/styles.xml",
            "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<w:styles \(ns)>\(styles)</w:styles>")
        z.add(
            "word/document.xml",
            "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<w:document \(ns)><w:body>\(body)<w:sectPr><w:pgSz w:w=\"12240\" w:h=\"15840\"/><w:pgMar w:top=\"1440\" w:right=\"1440\" w:bottom=\"1440\" w:left=\"1440\"/></w:sectPr></w:body></w:document>"
        )
        for (n, d) in media { z.add("word/media/\(n)", d) }
        return z.finish()
    }

    /// Headings and lists become the tree; other paragraphs notes.
    public static func parse(_ data: Data, name: String, report: inout ImportReport) throws -> ICanvas {
        guard !data.isEmpty else { throw ImportError.empty(name) }
        let files = try Zip.read(data)
        guard let xml = files["word/document.xml"] else { throw ImportError.invalid(name, "no word/document.xml") }
        let root = try XML.parse(xml, name: name)
        var md: [String] = []
        // Body paragraphs only: table cells are reported, not imported as notes.
        for p in root.kid("body")?.kids("p") ?? root.descendants("p") {
            let text = p.descendants("t").compactMap(\.stringValue).joined()
            if text.trimmed.isEmpty { continue }
            let style = p.kid("pPr")?.kid("pStyle")?.attr("w:val") ?? ""
            if style == "Title" {
                md.append("# " + text)
            } else if style.lowercased().hasPrefix("heading"), let n = Int(style.filter(\.isNumber)) {
                md.append(String(repeating: "#", count: min(n + 1, 6)) + " " + text)
            } else if let lvl = p.kid("pPr")?.kid("numPr")?.kid("ilvl")?.attr("w:val").flatMap(Int.init) {
                md.append(String(repeating: "  ", count: lvl) + "- " + text)
            } else if p.kid("pPr")?.kid("numPr") != nil || style.lowercased().contains("list") {
                md.append("- " + text)
            } else {
                md.append(text)
            }
        }
        if !root.descendants("drawing").isEmpty {
            report.skip("Image in the document", root.descendants("drawing").count)
        }
        if !root.descendants("tbl").isEmpty { report.skip("Table", root.descendants("tbl").count) }
        report.sheets = 1
        return MarkdownFormat.parse(md.joined(separator: "\n"), title: name, report: &report)
    }
}

// MARK: CSV

public enum CSVFormat {
    static func field(_ s: String) -> String {
        s.contains(",") || s.contains("\"") || s.contains("\n")
            ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    /// Threat table on threat models (element, STRIDE category, risk, mitigation, status);
    /// a task list everywhere else, with M11's planning columns. `tasksOnly` lists only
    /// to-dos (on any canvas).
    public static func export(_ c: Canvas, tasksOnly: Bool = false) -> String {
        let threats = Stride.threats(c)
        if !tasksOnly, DiagramDescriptor[c.type].threats || !threats.isEmpty { return Stride.csv(threats) }
        var out = "Topic,Path,Status,Priority,Owner,Start,Due,Working days,Progress,Depends on,Labels,Note\n"
        let cal = c.workCalendar
        c.walk { id, n, d in
            guard d > 0, !tasksOnly || n.todo != nil else { return }
            let path = c.path(to: id).compactMap { c.nodes[$0]?.text }.joined(separator: " › ")
            let t = n.todo
            let span = c.span(of: id, calendar: cal)
            let deps = (t?.after ?? []).compactMap { dep -> String? in
                guard let name = c.nodes[dep.task]?.text else { return nil }
                return name + TaskText.dependencySuffix(dep)
            }
            out +=
                [
                    n.text, path, t.map { $0.done ? "done" : "open" } ?? "", n.priority.map { "P\($0)" } ?? "",
                    t?.owner ?? "", t?.start?.description ?? "", t?.due?.description ?? "",
                    span.map { "\($0.workingDays)" } ?? "", t == nil ? "" : "\(c.progress(of: id))%",
                    deps.joined(separator: "; "), n.labels.joined(separator: "; "), n.note?.text ?? "",
                ]
                .map(field).joined(separator: ",") + "\n"
        }
        return out
    }
}

/// Short text forms shared by the CSV, ICS and Gantt.
public enum TaskText {
    /// "" for finish-to-start with no lag, else " (SS +1)".
    public static func dependencySuffix(_ d: TaskDependency) -> String {
        if d.type == .finishToStart && d.lag == 0 { return "" }
        let lag = d.lag == 0 ? "" : d.lag > 0 ? " +\(d.lag)" : " \(d.lag)"
        return " (\(d.type.rawValue)\(lag))"
    }
}

/// Calendar export (RFC 5545): one all-day event per dated task (D148).
public enum ICSFormat {
    /// `now` stamps every event (DTSTAMP), so tests pass a fixed date.
    public static func export(_ c: Canvas, now: Date = Date()) -> String {
        var lines = [
            "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//OpenNexus//Tasks//EN", "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH", "X-WR-CALNAME:" + text(c.title.isEmpty ? (c.nodes[c.root]?.text ?? "") : c.title),
        ]
        let stamp = utc(now)
        let salt = SHA256.hash(data: Data((c.id.rawValue + "\u{0}" + c.title).utf8)).prefix(4)
            .map { String(format: "%02x", $0) }.joined()
        let cal = c.workCalendar
        var rows: [(NodeID, Node)] = []
        for top in c.tops { c.walk(from: top) { id, n, _ in rows.append((id, n)) } }
        for (id, n) in rows {
            guard let t = n.todo, let span = c.span(of: id, calendar: cal) else { continue }
            let path = c.path(to: id).dropLast().compactMap { c.nodes[$0]?.text }.joined(separator: " › ")
            var about: [String] = []
            if !path.isEmpty { about.append(path) }
            if let o = t.owner { about.append("Owner: \(o)") }
            about.append("Progress: \(c.progress(of: id))%")
            let deps = t.after.compactMap { d in c.nodes[d.task].map { $0.text + TaskText.dependencySuffix(d) } }
            if !deps.isEmpty { about.append("After: " + deps.joined(separator: ", ")) }
            if let note = n.note?.text, !note.isEmpty { about.append("\n" + note) }
            lines += [
                "BEGIN:VEVENT",
                "UID:\(c.id.rawValue)-\(id.rawValue)-\(salt)@opennexus",
                "DTSTAMP:\(stamp)",
                "DTSTART;VALUE=DATE:\(compact(span.start))",
                "DTEND;VALUE=DATE:\(compact(span.finish.adding(days: 1)))",
                "SUMMARY:" + text((t.done ? "✓ " : "") + (span.milestone ? "◆ " : "") + n.text),
                "DESCRIPTION:" + text(about.joined(separator: "\n")),
            ]
            if !n.labels.isEmpty { lines.append("CATEGORIES:" + n.labels.map(text).joined(separator: ",")) }
            if let p = n.priority { lines.append("PRIORITY:\(p)") }
            lines += ["TRANSP:TRANSPARENT", "END:VEVENT"]
        }
        lines.append("END:VCALENDAR")
        return lines.map(fold).joined(separator: "\r\n") + "\r\n"
    }

    static func compact(_ d: TaskDate) -> String { d.description.replacingOccurrences(of: "-", with: "") }

    static func utc(_ d: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ", c.year ?? 1970, c.month ?? 1, c.day ?? 1, c.hour ?? 0, c.minute ?? 0,
            c.second ?? 0)
    }

    /// TEXT escaping: backslash, semicolon, comma and newlines.
    static func text(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    /// Folds a content line at 75 octets, never inside a UTF-8 sequence or an escape.
    static func fold(_ line: String) -> String {
        var out = ""
        var octets = 0
        var pending = ""
        for ch in line {
            pending.append(ch)
            if ch == "\\" && pending == "\\" { continue }
            let n = pending.utf8.count
            if octets + n > 75 {
                out += "\r\n "
                octets = 1
            }
            out += pending
            octets += n
            pending = ""
        }
        out += pending
        return out
    }
}
