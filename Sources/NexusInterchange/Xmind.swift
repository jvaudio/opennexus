import Foundation
import NexusCore
import NexusFormat

/// `.xmind` import: Xmind 2020+ ("Zen", `content.json`) and XMind 8 (`content.xml`). The
/// migration path, so it is tolerant: anything it can't convert goes in the report.
public enum XmindFormat {
    /// Xmind stores task dates as instants; they become calendar days in `timeZone` (D149).
    public static func parse(_ data: Data, name: String, timeZone: TimeZone = .current) throws -> Imported {
        guard !data.isEmpty else { throw ImportError.empty(name) }
        let files: [String: Data]
        do {
            files = try Zip.read(data)
        } catch {
            throw ImportError.invalid(name, "\(error)")
        }
        var report = ImportReport(source: name, format: "Xmind")
        if let manifest = files["META-INF/manifest.xml"],
            String(decoding: manifest, as: UTF8.self).contains("encryption-data")
        {
            throw ImportError.encrypted(name)
        }
        if let manifest = files["manifest.json"], String(decoding: manifest, as: UTF8.self).contains("encryption") {
            throw ImportError.encrypted(name)
        }
        var assets: [String: Data] = [:]
        var sheets: [ICanvas]
        if let json = files["content.json"] {
            guard let any = try? read(json) else {
                throw ImportError.invalid(
                    name, isTooDeep(json) ? "it is nested too deep to be read" : "content.json is not valid JSON")
            }
            var z = Zen(files: files, report: report, zone: timeZone)
            if let cj = files["comments.json"] {
                if let any = try? read(cj) {
                    z.pending = XmindComments.byTopic(json: any)
                } else {
                    z.report.skip("Comments in a file that can’t be read")
                }
            }
            sheets = z.sheets(any)
            z.reportUnplaced()
            report = z.report
            assets = z.assets
        } else if let xml = files["content.xml"] {
            var x = Legacy(files: files, report: report, zone: timeZone)
            if let cx = files["comments.xml"] {
                if let root = try? XML.parse(cx, name: "comments.xml") {
                    x.pending = XmindComments.byTopic(xml: root)
                } else {
                    x.report.skip("Comments in a file that can’t be read")
                }
            }
            if let sx = files["styles.xml"] {
                if let root = try? XML.parse(sx, name: "styles.xml") {
                    x.readStyles(root)
                } else {
                    x.report.skip("Styles in a file that can’t be read")
                }
            }
            sheets = try x.sheets(xml, name: name)
            x.reportUnplaced()
            report = x.report
            assets = x.assets
        } else {
            throw ImportError.invalid(name, "no content.json or content.xml inside")
        }
        guard !sheets.isEmpty else { throw ImportError.invalid(name, "no sheets") }
        let canvases = CanvasBuilder.build(sheets, report: &report)
        return Imported(canvases: canvases, assets: assets, report: report)
    }

    /// The lists, dictionaries, texts and numbers of a JSON file. `JSONSerialization` calls itself twice for each
    /// level, and on the Mac 505 of them, which it reads, were more than a 512 KB stack holds. So `JSONValue` reads it,
    /// with a list of what is open, once `checked` has counted the levels: no more than 512.
    static func read(_ json: Data) throws -> Any {
        foundation(try JSONValue.parse(JSONValue.checked(json)))
    }

    /// A value as `JSONSerialization` gives it, made without a function that calls itself. Numbers are `NSNumber`s, so
    /// one can be asked for as a whole number, or true and false as one.
    static func foundation(_ value: JSONValue) -> Any {
        // Each value after the one it is in, and where that is.
        var parts: [(value: JSONValue, parent: Int, key: String?)] = [(value, -1, nil)]
        var at = 0
        while at < parts.count {
            switch parts[at].value {
            case .array(let list): for v in list { parts.append((v, at, nil)) }
            case .object(let object): for (k, v) in object { parts.append((v, at, k)) }
            default: break
            }
            at += 1
        }
        // From the last back, so what is in a list or a dictionary is made before it.
        var lists: [Int: [Any]] = [:]
        var dictionaries: [Int: [String: Any]] = [:]
        for i in parts.indices.reversed() {
            let made: Any
            switch parts[i].value {
            case .null: made = NSNull()
            case .bool(let b): made = NSNumber(value: b)
            case .number(let n):
                if let whole = Int64(exactly: n) { made = NSNumber(value: whole) } else { made = NSNumber(value: n) }
            case .string(let s): made = s
            case .array:
                let list: [Any] = lists.removeValue(forKey: i) ?? []
                made = Array(list.reversed())
            case .object: made = dictionaries.removeValue(forKey: i) ?? [:]
            }
            if i == 0 { return made }
            let parent = parts[i].parent
            if let key = parts[i].key {
                dictionaries[parent, default: [:]][key] = made
            } else {
                lists[parent, default: []].append(made)
            }
        }
        return NSNull()
    }

    /// Whether JSON nests more than the 512 levels that are read, three of them for each topic.
    static func isTooDeep(_ json: Data) -> Bool {
        var depth = 0
        var inString = false
        var isEscaped = false
        for byte in json {
            if inString {
                if isEscaped {
                    isEscaped = false
                } else if byte == UInt8(ascii: "\\") {
                    isEscaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
            default: break
            }
            if depth > 512 { return true }
        }
        return false
    }

    // MARK: Shared mapping

    /// Xmind marker ids → OpenNexus markers (nil: no equivalent).
    static func marker(_ id: String) -> String? { markerMatch(id)?.id }

    /// The OpenNexus marker for an Xmind one, and whether it is the same marker or only the
    /// nearest (a purple flag drawn blue), which the import reports as approximated (OPN-59).
    /// Zen files also use `c_simbol-*` ids for the symbols.
    static func markerMatch(_ id: String) -> (id: String, exact: Bool)? {
        if id.hasPrefix("priority-"), let n = Int(id.dropFirst(9)), (1...9).contains(n) {
            return ("priority-\(n)", true)
        }
        switch id {
        case "task-start": return ("progress-0", true)
        // Eighths have markers of their own (D247).
        case "task-oct": return ("progress-13", true)
        case "task-quarter": return ("progress-25", true)
        case "task-3oct": return ("progress-38", true)
        case "task-half": return ("progress-50", true)
        case "task-5oct": return ("progress-63", true)
        case "task-3quar": return ("progress-75", true)
        case "task-7oct": return ("progress-88", true)
        case "task-done": return ("progress-100", true)
        case "flag-red", "flag-orange", "flag-green", "flag-blue": return (id, true)
        case "flag-purple", "flag-dark-blue": return ("flag-blue", false)
        case "flag-dark-green": return ("flag-green", false)
        case "flag-yellow": return ("flag-orange", false)
        case "star-red", "star-blue": return (id, true)
        case "star-yellow": return ("star-gold", true)
        case "star-dark-blue": return ("star-blue", false)
        case _ where id.hasPrefix("star-"): return ("star-gold", false)
        case "symbol-question", "c_simbol-question": return ("symbol-question", true)
        case "symbol-exclam", "c_simbol-exclam": return ("symbol-exclaim", true)
        case "symbol-attention": return ("symbol-exclaim", false)
        case "symbol-right", "symbol-check", "c_simbol-right": return ("symbol-check", true)
        case "symbol-wrong", "c_simbol-wrong": return ("symbol-cross", true)
        case "symbol-minus", "c_simbol-minus": return ("symbol-cross", false)
        case "arrow-right": return ("symbol-arrow", true)
        case _ where id.hasPrefix("arrow-"): return ("symbol-arrow", false)
        case "people-red", "people-orange", "c_simbol-person": return ("people-me", false)
        case _ where id.hasPrefix("people-"): return ("people-team", false)
        default: return nil
        }
    }

    /// A topic's Xmind marker, mapped and reported.
    static func add(marker id: String, to it: inout ITopic, report: inout ImportReport) {
        guard let match = markerMatch(id) else {
            report.skip("Marker “\(id)” (no equivalent)")
            return
        }
        it.markers.append(match.id)
        if !match.exact { report.approximate("Marker “\(id)” shown as “\(match.id)”") }
    }

    static func structure(_ cls: String?) -> LayoutStructure? {
        guard let c = cls else { return nil }
        // `logic-chart` is the older spelling, still in some files.
        if c.contains("logic.left") || c.contains("logic-chart.left") { return .logicLeft }
        if c.contains("logic.right") || c.contains("logic-chart.right") { return .logicRight }
        // Xmind's default mind map (`map.unbalanced`) puts branches on both sides (D169).
        if c.contains("map.clockwise") { return .mindmapRight }
        if c.contains("map.anticlockwise") { return .mindmapLeft }
        if c.contains("map") { return .mindmapBalanced }
        if c.contains("org-chart") || c.contains("orgchart") { return .orgDown }
        if c.contains("tree.left") || c.contains("tree.right") { return .treeIndented }
        if c.contains("fishbone.rightHeaded") { return .fishboneRight }
        if c.contains("fishbone") { return .fishboneLeft }
        if c.contains("timeline.vertical") { return .timelineVertical }
        // Xmind's horizontal timeline alternates its branches above and below the axis (D251).
        if c.contains("timeline") { return .timelineAlternating }
        if c.contains("spreadsheet") || c.contains("treetable") { return .treeTable }
        if c.contains("brace.left") { return .braceLeft }
        if c.contains("brace") { return .braceRight }
        if c.contains("matrix") { return .matrix }
        return nil
    }

    /// Classes drawn only nearly as Xmind draws them, and how (OPN-59).
    static let nearStructures: [(String, String)] = [
        ("org-chart.up", "drawn downward"), ("tree.left", "drawn to the right"),
        ("timeline.horizontal.up", "drawn with branches above and below"),
        ("timeline.horizontal.down", "drawn with branches above and below"),
        ("map.floating", "drawn as a mind map"), ("spreadsheet", "drawn as a tree table"),
    ]

    /// The structure an Xmind class names, reporting a class drawn only nearly so, and one
    /// with no equivalent, whose topics take their parent's layout (OPN-59). Fishbone and
    /// spreadsheet sub-structures belong to their parent's layout: nil, and nothing lost.
    static func structure(_ cls: String?, report: inout ImportReport) -> LayoutStructure? {
        guard let c = cls, !c.isEmpty else { return nil }
        if c.contains("fishbone.structure") || c.contains("ui.structure.") { return nil }
        let short = c.hasPrefix("org.xmind.ui.") ? String(c.dropFirst(13)) : c
        guard let s = structure(c) else {
            report.approximate("Structure “\(short)” (no equivalent; laid out as its parent)")
            return nil
        }
        if let near = nearStructures.first(where: { c.contains($0.0) }) {
            report.approximate("Structure “\(short)” \(near.1)")
        }
        return s
    }

    /// Rich text as plain text: a line per paragraph, tags dropped, entities read.
    static func plainText(html: String) -> String {
        var s = html.replacingOccurrences(
            of: "<br\\s*/?>|</(p|div|li|h[1-6])>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Named entities rich-text editors write, besides `&amp;`.
    static let namedEntities: [String: String] = [
        "nbsp": "\u{A0}", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "mdash": "\u{2014}",
        "ndash": "\u{2013}", "hellip": "\u{2026}", "rsquo": "\u{2019}", "lsquo": "\u{2018}", "ldquo": "\u{201C}",
        "rdquo": "\u{201D}", "amp": "&",
    ]

    /// `&name;`, `&#8217;` and `&#x2019;` as the characters they stand for, in one pass, so
    /// `&amp;#39;` reads as the text `&#39;`. A reference to no character stays as written.
    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(12).firstIndex(of: ";"), let char = entity(after[..<semi]) {
                out += char
                rest = after[after.index(after: semi)...]
            } else {
                out += "&"
                rest = after
            }
        }
        return out + rest
    }

    static func entity(_ name: Substring) -> String? {
        guard name.hasPrefix("#") else { return namedEntities[String(name)] }
        let digits = name.dropFirst()
        let value: UInt32?
        if digits.first == "x" || digits.first == "X" {
            value = UInt32(digits.dropFirst(), radix: 16)
        } else {
            value = UInt32(digits, radix: 10)
        }
        guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return nil }
        return String(Character(scalar))
    }

    /// The hierarchy type a sheet's structure belongs to; a mind map when it names none.
    static func type(for s: LayoutStructure?) -> DiagramType {
        s.map(DiagramDescriptor.hierarchyType(for:)) ?? .mindmap
    }

    /// `(0,2)` → 0...2 (child indices). `master` (a boundary around the topic's whole
    /// branch) is handled by the callers.
    static func range(_ s: String?, count: Int) -> ClosedRange<Int>? {
        guard let s, s != "master" else { return nil }
        let nums = s.split { !$0.isNumber }.compactMap { Int($0) }
        guard nums.count == 2, nums[0] <= nums[1], nums[0] >= 0, nums[1] < count else { return nil }
        return nums[0]...nums[1]
    }

    /// The canvas's element defaults from the sheet's theme or record, then each boundary's
    /// and summary's own properties, read once the canvas colour is known (D245). The
    /// builder gives every element the defaults it doesn't set itself.
    static func elements(
        _ ic: inout ICanvas, theme: [String: Any]?, record: [String: Any]?, groups: [[String: Any]],
        summaries: [[String: Any]], report: inout ImportReport
    ) {
        let canvas = XmindStyle.canvasColor(ic.style)
        let e = XmindStyle.elementStyles(theme, record: record, canvas: canvas, report: &report)
        if !e.isEmpty {
            var style = ic.style ?? CanvasStyle()
            style.elements = e
            ic.style = style
        }
        for (i, own) in groups.enumerated() where !own.isEmpty {
            XmindStyle.apply(own, canvas: canvas, line: e.boundary.color, to: &ic.groups[i], report: &report)
        }
        for (i, own) in summaries.enumerated() where !own.isEmpty { XmindStyle.apply(own, to: &ic.summaries[i]) }
    }

    static func ext(_ path: String) -> String {
        let e = (path as NSString).pathExtension.lowercased()
        return e.isEmpty ? "png" : e
    }

    // MARK: Zen (content.json)

    struct Zen {
        let files: [String: Data]
        var report: ImportReport
        let zone: TimeZone
        var assets: [String: Data] = [:]
        var groups: [ICanvas.Group] = []
        var summaries: [ICanvas.Brace] = []
        /// Each boundary's and summary's own style properties, in the same order, read
        /// once the sheet's theme and background are known.
        var groupProps: [[String: Any]] = []
        var summaryProps: [[String: Any]] = []
        var callouts: [ICanvas.Bubble] = []
        var seenSheets = Set<String>()
        /// Comments from a separate `comments.json`, by topic id, until their topic is read.
        var pending: [String: [TopicComment]] = [:]

        mutating func reportUnplaced() {
            let n = pending.values.reduce(0) { $0 + $1.count }
            if n > 0 { report.skip("Comment on a sheet or a missing topic", n) }
        }

        mutating func sheets(_ any: Any) -> [ICanvas] {
            var out: [ICanvas] = []
            let list: [[String: Any]] =
                (any as? [[String: Any]]) ?? ((any as? [String: Any]).map { [$0] } ?? [])
            for s in list { collect(s, into: &out) }
            return out
        }

        /// Some files nest copies of a sheet under numeric keys ("0"); take each distinct one.
        mutating func collect(_ s: [String: Any], into out: inout [ICanvas]) {
            var left = [(sheet: s, nested: false)]
            while let (s, nested) = left.popLast() {
                if s["rootTopic"] != nil {
                    let id = s["id"] as? String ?? UUID().uuidString
                    if seenSheets.insert(id).inserted {
                        if nested { report.skip("Nested sheet copy (an Xmind file quirk), imported as its own canvas") }
                        out.append(sheet(s))
                    } else {
                        report.skip("Duplicate nested sheet (skipped)")
                    }
                }
                for (k, v) in s where Int(k) != nil {
                    if let d = v as? [String: Any] { left.append((d, true)) }
                }
            }
        }

        mutating func sheet(_ s: [String: Any]) -> ICanvas {
            report.sheets += 1
            groups = []
            summaries = []
            groupProps = []
            summaryProps = []
            callouts = []
            let theme = s["theme"] as? [String: Any]
            let record = Self.record(s["extensions"])
            let rt = s["rootTopic"] as? [String: Any] ?? [:]
            var root = topic(rt)
            let detached = ((rt["children"] as? [String: Any])?["detached"] as? [[String: Any]]) ?? []
            let floating = detached.map { d -> ITopic in
                var t = topic(d)
                if let p = d["position"] as? [String: Any] {
                    t.position = CanvasPoint(x: (p["x"] as? Double) ?? 0, y: (p["y"] as? Double) ?? 0)
                }
                return t
            }
            // The central topic's class is the canvas's structure (read, and reported, once).
            let structure = root.structure
            root.structure = nil
            let title = (s["title"] as? String).flatMap { $0.trimmed.isEmpty ? nil : $0 } ?? root.text
            var ic = ICanvas(title: title, root: root)
            ic.structure = structure
            ic.type = XmindFormat.type(for: structure)
            ic.floating = floating
            ic.groups = groups
            ic.summaries = summaries
            ic.callouts = callouts
            for r in (s["relationships"] as? [[String: Any]]) ?? [] {
                guard let a = r["end1Id"] as? String, let b = r["end2Id"] as? String else {
                    report.skip("Relationship to a missing topic")
                    continue
                }
                var link = ICanvas.Link(from: a, to: b, label: (r["title"] as? String) ?? "")
                link.ref = r["id"] as? String
                // Its own properties; the theme's class is the canvas's default (D245).
                if let p = Self.properties(r) { XmindStyle.apply(p, to: &link) }
                ic.links.append(link)
            }
            if theme != nil || record != nil {
                ic.style = XmindStyle.canvasStyle(theme ?? [:], sheetStyle: Self.properties(s), record: record)
            }
            XmindFormat.elements(
                &ic, theme: theme, record: record, groups: groupProps, summaries: summaryProps, report: &report)
            var kept = XmindKept()
            for e in (s["extensions"] as? [[String: Any]]) ?? [] {
                switch e["provider"] as? String ?? "" {
                // Derived from the map, and written afresh.
                case "org.xmind.ui.skeleton.structure.style", "org.xmind.ui.map.unbalanced",
                    "org.xmind.ui.branch.style", XmindStyle.provider:
                    break
                default: kept.extensions.append(e)
                }
            }
            for (k, v) in s.sorted(by: { $0.key < $1.key }) where Int(k) == nil && !Self.sheetKeys.contains(k) {
                switch k {
                case "zones":
                    // Xmind's zones aren't imported, and they'd name topics by Xmind's ids.
                    let n = (v as? [Any])?.count ?? 0
                    if n > 0 { report.skip("Xmind zone (not imported)", n) }
                case "arrangeableLayerOrder": kept.layerOrder = XmindKept.layerOrder(v, report: &report)
                default: kept.keys[k] = v
                }
            }
            kept.leaveOutDeep(&report)
            ic.extra = kept.json.map { [XmindKept.key: $0] } ?? [:]
            if let l = s["legend"] { ic.legend = XmindLegend.read(l, report: &report) }
            return ic
        }

        /// What a sheet holds that OpenNexus reads (or rewrites) itself; everything else is
        /// kept (D242). Numeric keys are nested sheet copies.
        static let sheetKeys: Set<String> = [
            "id", "class", "title", "rootTopic", "theme", "style", "relationships", "extensions", "legend",
        ]

        /// What a topic holds that OpenNexus reads itself; everything else is kept (D242).
        /// A floating topic's `position` is read and written afresh; an attached topic's
        /// isn't kept, since OpenNexus lays it out.
        static let topicKeys: Set<String> = [
            "id", "class", "title", "attributedTitle", "notes", "markers", "labels", "href", "image", "branch",
            "structureClass", "comments", "extensions", "style", "children", "boundaries", "summaries", "position",
        ]

        func text(_ t: [String: Any]) -> String {
            if let s = t["title"] as? String { return s }
            if let runs = t["attributedTitle"] as? [[String: Any]] {
                return runs.compactMap { $0["text"] as? String }.joined()
            }
            return ""
        }

        /// What is left to read of a topic and of all that hangs from it, in the file's order.
        private enum Step {
            case topic([String: Any], at: Int)
            /// A topic's boundaries, summaries and callouts, once what is under it is read.
            case elements([String: Any], at: Int, kids: [Int])
            case summary([String: Any], own: [String: Any]?, at: Int, kids: [Int])
            case callout([String: Any], at: Int)
            /// A summary or a callout whose own topic, at `topic`, is read.
            case brace(ICanvas.Brace, [String: Any], topic: Int)
            case bubble(host: String, topic: Int)
        }

        mutating func topic(_ t: [String: Any]) -> ITopic {
            var tree = TopicTree()
            let top = tree.place(under: nil)
            // Which place the topic of each summary and callout has; they are whole only at the end.
            var braces: [(index: Int, at: Int)] = []
            var bubbles: [(index: Int, at: Int)] = []
            var left = [Step.topic(t, at: top)]
            while let step = left.popLast() {
                switch step {
                case .topic(let t, let at):
                    tree[at] = own(t)
                    let children = t["children"] as? [String: Any] ?? [:]
                    let kids = ((children["attached"] as? [[String: Any]]) ?? []).map { ($0, tree.place(under: at)) }
                    left.append(.elements(t, at: at, kids: kids.map(\.1)))
                    left += kids.reversed().map { .topic($0.0, at: $0.1) }
                case .elements(let t, let at, let kids):
                    boundaries(t, of: tree[at], kids: kids.map { tree[$0].ref ?? "" })
                    let children = t["children"] as? [String: Any] ?? [:]
                    // The topics of summaries by their ids, the first with each.
                    let own = Dictionary(
                        ((children["summary"] as? [[String: Any]]) ?? []).map { ($0["id"] as? String, $0) },
                        uniquingKeysWith: { first, _ in first })
                    var next: [Step] = []
                    for s in (t["summaries"] as? [[String: Any]]) ?? [] {
                        next.append(.summary(s, own: own[s["topicId"] as? String], at: at, kids: kids))
                    }
                    for c in (children["callout"] as? [[String: Any]]) ?? [] { next.append(.callout(c, at: at)) }
                    left += next.reversed()
                case .summary(let s, let st, let at, let kids):
                    guard let r = XmindFormat.range(s["range"] as? String, count: kids.count),
                        let parent = tree[at].ref, let st
                    else {
                        report.skip("Summary with a missing range")
                        continue
                    }
                    let own = tree.place(under: nil)
                    let brace = ICanvas.Brace(
                        parent: parent, from: tree[kids[r.lowerBound]].ref ?? "",
                        to: tree[kids[r.upperBound]].ref ?? "",
                        topic: ITopic(""), ref: s["id"] as? String)
                    left += [.brace(brace, Self.properties(s) ?? [:], topic: own), .topic(st, at: own)]
                case .callout(let c, let at):
                    if let host = tree[at].ref {
                        let own = tree.place(under: nil)
                        left += [.bubble(host: host, topic: own), .topic(c, at: own)]
                    } else {
                        report.skip("Callout on a missing topic")
                    }
                case .brace(let brace, let props, let at):
                    braces.append((summaries.count, at))
                    summaries.append(brace)
                    summaryProps.append(props)
                case .bubble(let host, let at):
                    bubbles.append((callouts.count, at))
                    callouts.append(ICanvas.Bubble(host: host, topic: ITopic("")))
                }
            }
            let trees = tree.trees()
            for (i, at) in braces { summaries[i].topic = trees[at] ?? ITopic("") }
            for (i, at) in bubbles { callouts[i].topic = trees[at] ?? ITopic("") }
            return trees[top] ?? ITopic("")
        }

        /// The boundaries among a topic's own, `kids`, or around it.
        mutating func boundaries(_ t: [String: Any], of it: ITopic, kids kidRefs: [String]) {
            for b in (t["boundaries"] as? [[String: Any]]) ?? [] {
                let title = (b["title"] as? String) ?? ""
                if let r = XmindFormat.range(b["range"] as? String, count: kidRefs.count) {
                    groups.append(ICanvas.Group(refs: Array(kidRefs[r]), title: title, ref: b["id"] as? String))
                } else if let parent = it.ref, b["range"] as? String == "master" {
                    // Around the topic and its whole branch.
                    groups.append(ICanvas.Group(refs: [parent], title: title, ref: b["id"] as? String))
                } else {
                    report.skip("Boundary with a missing range")
                    continue
                }
                groupProps.append(Self.properties(b) ?? [:])
            }
        }

        /// A topic by itself, without what is under it.
        mutating func own(_ t: [String: Any]) -> ITopic {
            var it = ITopic(text(t), ref: t["id"] as? String)
            MathInterchange.read(&it)
            if let notes = t["notes"] as? [String: Any] {
                it.note = (notes["plain"] as? [String: Any])?["content"] as? String
                if it.note == nil, notes["realHTML"] != nil || notes["html"] != nil {
                    // Xmind writes plain text beside rich; without it, the text is kept.
                    if let rich = Self.richNote(notes) {
                        it.note = rich
                        report.approximate("Rich-text note kept as plain text")
                    } else {
                        report.skip("Rich-text note without text (an image or empty markup)")
                    }
                }
            }
            for m in (t["markers"] as? [[String: Any]]) ?? [] {
                guard let id = m["markerId"] as? String else { continue }
                XmindFormat.add(marker: id, to: &it, report: &report)
            }
            it.labels = (t["labels"] as? [String]) ?? []
            if let href = t["href"] as? String {
                if href.hasPrefix("xap:") {
                    attach(href, to: &it, kind: "attachment")
                } else if href.hasPrefix("xmind:#") || href.hasPrefix("#") || href.contains("://")
                    || href.hasPrefix("mailto:")
                {
                    it.link = href
                } else {
                    report.skip("Link to a local file")
                }
            }
            if t["image"] != nil, (t["image"] as? [String: Any])?["src"] as? String == nil {
                report.skip("Image without a source")
            }
            if let img = t["image"] as? [String: Any], let src = img["src"] as? String {
                if let data = file(src) {
                    let name = CanvasBuilder.assetName(data, ext: XmindFormat.ext(src))
                    assets[name] = data
                    it.image = AssetRef(asset: name, width: img["width"] as? Double, height: img["height"] as? Double)
                } else {
                    report.skip("Image that isn’t inside the file")
                }
            }
            if t["branch"] as? String == "folded" { it.folded = true }
            it.structure = XmindFormat.structure(t["structureClass"] as? String, report: &report)
            if let raw = t["comments"] {
                it.comments = XmindComments.list(raw)
                if it.comments.isEmpty, !XmindComments.isEmpty(raw) { report.skip("Comment in an unknown form") }
            }
            if let id = it.ref, let more = pending.removeValue(forKey: id) { it.comments += more }
            var kept = XmindKept()
            for e in (t["extensions"] as? [[String: Any]]) ?? [] {
                let p = e["provider"] as? String ?? ""
                if p.contains("task"), let content = e["content"] as? [String: Any] {
                    var task = it.task ?? ITask()
                    XmindTask.read(content, into: &task, zone: zone, report: &report)
                    it.task = task
                } else if p.contains("audio") {
                    report.skip("Audio note on “\(it.text)” (not imported)")
                } else if p != XmindStyle.provider {
                    // Pitch slides and other extensions travel with the topic (D242).
                    kept.extensions.append(e)
                }
            }
            for (k, v) in t where !Self.topicKeys.contains(k) { kept.keys[k] = v }
            // Kept for export back to Xmind (D242), so not lost, but not drawn here either.
            if t["numbering"] != nil { report.approximate("Numbering kept for export, not shown") }
            kept.leaveOutDeep(&report)
            it.extra = kept.json.map { [XmindKept.key: $0] } ?? [:]
            let props = Self.properties(t)
            if let record = Self.record(t["extensions"]), let own = XmindStyle.restore(record, written: props) {
                // OpenNexus's record of the topic's quick style and own style (D218).
                it.quickStyle = own.quickStyle
                it.style = own.style
            } else {
                // Xmind's quick styles are classes (D244).
                it.quickStyle = XmindStyle.quickStyle(class: t["class"])
                it.style = props.flatMap(XmindStyle.style)
            }
            return it
        }

        /// A note's text when it has no plain text: `realHTML`, or else the paragraphs of
        /// `html`; nil when neither holds any.
        static func richNote(_ notes: [String: Any]) -> String? {
            if let html = (notes["realHTML"] as? [String: Any])?["content"] as? String {
                let text = XmindFormat.plainText(html: html)
                if !text.isEmpty { return text }
            }
            let paragraphs =
                (((notes["html"] as? [String: Any])?["content"] as? [String: Any])?["paragraphs"]
                    as? [[String: Any]]) ?? []
            let text = paragraphs.map { p in
                ((p["spans"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined()
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }

        /// An object's `style.properties` (topics, relationships, boundaries, summaries).
        static func properties(_ o: [String: Any]) -> [String: Any]? {
            ((o["style"] as? [String: Any])?["properties"] as? [String: Any]).flatMap { $0.isEmpty ? nil : $0 }
        }

        /// The content of OpenNexus's style extension among `extensions` (D218).
        static func record(_ extensions: Any?) -> [String: Any]? {
            ((extensions as? [[String: Any]]) ?? []).first { $0["provider"] as? String == XmindStyle.provider }?[
                "content"] as? [String: Any]
        }

        func file(_ src: String) -> Data? {
            let path = src.hasPrefix("xap:") ? String(src.dropFirst(4)) : src
            return files[path] ?? files[path.removingPercentEncoding ?? path]
        }

        mutating func attach(_ src: String, to it: inout ITopic, kind: String) {
            guard let data = file(src) else {
                report.skip("Attachment that isn’t inside the file")
                return
            }
            let name = CanvasBuilder.assetName(data, ext: XmindFormat.ext(src))
            assets[name] = data
            it.attachments.append(AssetRef(asset: name, name: (src as NSString).lastPathComponent))
        }
    }

    // MARK: XMind 8 (content.xml)

    struct Legacy {
        let files: [String: Data]
        var report: ImportReport
        let zone: TimeZone
        var assets: [String: Data] = [:]
        var groups: [ICanvas.Group] = []
        var summaries: [ICanvas.Brace] = []
        /// Each boundary's and summary's own style properties, as in `Zen`.
        var groupProps: [[String: Any]] = []
        var summaryProps: [[String: Any]] = []
        var callouts: [ICanvas.Bubble] = []
        /// Comments from `comments.xml`, by topic id, until their topic is read.
        var pending: [String: [TopicComment]] = [:]
        /// `styles.xml`: each style's properties by id, and each theme as Zen shapes it
        /// (`{id, title, map: {properties}, centralTopic: {properties}, …}`).
        var styleProps: [String: [String: Any]] = [:]
        var themes: [String: [String: Any]] = [:]

        mutating func reportUnplaced() {
            let n = pending.values.reduce(0) { $0 + $1.count }
            if n > 0 { report.skip("Comment on a sheet or a missing topic", n) }
        }

        /// Reads XMind 8's `styles.xml`: styles hold one `*-properties` element whose
        /// attributes are the same keys Zen uses; themes name a default style per family.
        mutating func readStyles(_ root: MiniXMLElement) {
            for st in root.descendants("style") {
                guard let id = st.attr("id") else { continue }
                if st.attr("type") == "theme" { continue }
                var props: [String: Any] = [:]
                for p in st.kids() where (p.localName ?? "").hasSuffix("-properties") {
                    for a in p.attributes ?? [] { props[a.name ?? ""] = a.stringValue ?? "" }
                }
                if !props.isEmpty { styleProps[id] = props }
            }
            for st in root.descendants("style") where st.attr("type") == "theme" {
                guard let id = st.attr("id") else { continue }
                var t: [String: Any] = ["id": id, "title": st.attr("name") ?? ""]
                for d in st.descendants("default-style") {
                    guard let family = d.attr("style-family"), let sid = d.attr("style-id"), let p = styleProps[sid]
                    else { continue }
                    t[family] = ["properties": p]
                }
                themes[id] = t
            }
        }

        func style(_ e: MiniXMLElement) -> [String: Any]? { e.attr("style-id").flatMap { styleProps[$0] } }

        /// OpenNexus's style extension among an element's `<extensions>`: JSON in its
        /// `<content>` (D218).
        static func record(_ e: MiniXMLElement) -> [String: Any]? {
            guard
                let x = e.kid("extensions")?.kids("extension").first(where: {
                    $0.attr("provider") == XmindStyle.provider
                }),
                let text = x.kid("content")?.stringValue
            else { return nil }
            return (try? XmindFormat.read(Data(text.utf8))) as? [String: Any]
        }

        mutating func sheets(_ xml: Data, name: String) throws -> [ICanvas] {
            let root = try XML.parse(xml, name: name)
            return root.kids("sheet").map { sheet($0) }
        }

        mutating func sheet(_ s: MiniXMLElement) -> ICanvas {
            report.sheets += 1
            groups = []
            summaries = []
            groupProps = []
            summaryProps = []
            callouts = []
            let theme = s.attr("theme").flatMap { themes[$0] }
            let record = Self.record(s)
            let rt = s.kid("topic") ?? MiniXMLElement(name: "topic")
            var root = topic(rt)
            var floating: [ITopic] = []
            for ts in rt.kid("children")?.kids("topics") ?? [] where ts.attr("type") == "detached" {
                for d in ts.kids("topic") {
                    var t = topic(d)
                    if let p = d.kid("position") {
                        t.position = CanvasPoint(
                            x: Double(p.attr("svg:x") ?? "") ?? 0, y: Double(p.attr("svg:y") ?? "") ?? 0)
                    }
                    floating.append(t)
                }
            }
            // The central topic's class is the canvas's structure, as in Zen files.
            let structure = root.structure
            root.structure = nil
            let title = s.kid("title")?.stringValue?.trimmed ?? root.text
            var ic = ICanvas(title: title.isEmpty ? root.text : title, root: root)
            ic.structure = structure
            ic.type = XmindFormat.type(for: structure)
            ic.floating = floating
            ic.groups = groups
            ic.summaries = summaries
            ic.callouts = callouts
            for r in s.kid("relationships")?.kids("relationship") ?? [] {
                guard let a = r.attr("end1"), let b = r.attr("end2") else {
                    report.skip("Relationship to a missing topic")
                    continue
                }
                var link = ICanvas.Link(from: a, to: b, label: r.kid("title")?.stringValue ?? "")
                link.ref = r.attr("id")
                if let p = style(r) { XmindStyle.apply(p, to: &link) }
                ic.links.append(link)
            }
            if theme != nil || record != nil {
                // The sheet's own style, a map style, is its background when set, as in Zen
                // files (D213, D243).
                ic.style = XmindStyle.canvasStyle(theme ?? [:], sheetStyle: style(s), record: record)
            }
            XmindFormat.elements(
                &ic, theme: theme, record: record, groups: groupProps, summaries: summaryProps, report: &report)
            if let l = s.kid("legend") { ic.legend = XmindLegend.read(xml: l, report: &report) }
            return ic
        }

        /// What is left to read, as in `Zen`.
        private enum Step {
            case topic(MiniXMLElement, at: Int)
            case elements(MiniXMLElement, at: Int, kids: [Int])
            case summary(MiniXMLElement, own: MiniXMLElement?, at: Int, kids: [Int])
            case callout(MiniXMLElement, at: Int)
            case brace(ICanvas.Brace, [String: Any], topic: Int)
            case bubble(host: String, topic: Int)
            case unknown(Int)
        }

        mutating func topic(_ e: MiniXMLElement) -> ITopic {
            var tree = TopicTree()
            let top = tree.place(under: nil)
            var braces: [(index: Int, at: Int)] = []
            var bubbles: [(index: Int, at: Int)] = []
            var left = [Step.topic(e, at: top)]
            while let step = left.popLast() {
                switch step {
                case .topic(let e, let at):
                    tree[at] = own(e)
                    var kids: [Int] = []
                    var next: [Step] = []
                    for ts in e.kid("children")?.kids("topics") ?? [] {
                        let topics = ts.kids("topic")
                        switch ts.attr("type") {
                        case "attached":
                            for k in topics {
                                kids.append(tree.place(under: at))
                                next.append(.topic(k, at: kids[kids.count - 1]))
                            }
                        case "callout": next += topics.map { .callout($0, at: at) }
                        case "summary", "detached": break
                        default: if !topics.isEmpty { next.append(.unknown(topics.count)) }
                        }
                    }
                    left.append(.elements(e, at: at, kids: kids))
                    left += next.reversed()
                case .elements(let e, let at, let kids):
                    boundaries(e, of: tree[at], kids: kids.map { tree[$0].ref ?? "" })
                    let all = e.kid("summaries")?.kids("summary") ?? []
                    guard !all.isEmpty else { continue }
                    let topics = (e.kid("children")?.kids("topics") ?? []).filter { $0.attr("type") == "summary" }
                        .flatMap { $0.kids("topic") }
                    let own = Dictionary(topics.map { ($0.attr("id"), $0) }, uniquingKeysWith: { first, _ in first })
                    left += all.reversed().map { .summary($0, own: own[$0.attr("topic-id")], at: at, kids: kids) }
                case .summary(let s, let st, let at, let kids):
                    guard let r = XmindFormat.range(s.attr("range"), count: kids.count), let parent = tree[at].ref,
                        let st
                    else {
                        report.skip("Summary with a missing range")
                        continue
                    }
                    let own = tree.place(under: nil)
                    let brace = ICanvas.Brace(
                        parent: parent, from: tree[kids[r.lowerBound]].ref ?? "",
                        to: tree[kids[r.upperBound]].ref ?? "",
                        topic: ITopic(""), ref: s.attr("id"))
                    left += [.brace(brace, style(s) ?? [:], topic: own), .topic(st, at: own)]
                case .callout(let c, let at):
                    if let host = tree[at].ref {
                        let own = tree.place(under: nil)
                        left += [.bubble(host: host, topic: own), .topic(c, at: own)]
                    } else {
                        report.skip("Callout on a missing topic")
                    }
                case .brace(let brace, let props, let at):
                    braces.append((summaries.count, at))
                    summaries.append(brace)
                    summaryProps.append(props)
                case .bubble(let host, let at):
                    bubbles.append((callouts.count, at))
                    callouts.append(ICanvas.Bubble(host: host, topic: ITopic("")))
                case .unknown(let n): report.skip("Topics of an unknown kind", n)
                }
            }
            let trees = tree.trees()
            for (i, at) in braces { summaries[i].topic = trees[at] ?? ITopic("") }
            for (i, at) in bubbles { callouts[i].topic = trees[at] ?? ITopic("") }
            return trees[top] ?? ITopic("")
        }

        /// The boundaries among a topic's own, `kids`, or around it.
        mutating func boundaries(_ e: MiniXMLElement, of it: ITopic, kids kidRefs: [String]) {
            for b in e.kid("boundaries")?.kids("boundary") ?? [] {
                if let r = XmindFormat.range(b.attr("range"), count: kidRefs.count) {
                    let title = b.kid("title")?.stringValue ?? ""
                    groups.append(ICanvas.Group(refs: Array(kidRefs[r]), title: title, ref: b.attr("id")))
                } else if let parent = it.ref, b.attr("range") == "master" {
                    groups.append(
                        ICanvas.Group(refs: [parent], title: b.kid("title")?.stringValue ?? "", ref: b.attr("id")))
                } else {
                    report.skip("Boundary with a missing range")
                    continue
                }
                groupProps.append(style(b) ?? [:])
            }
        }

        /// A topic by itself, without what is under it.
        mutating func own(_ e: MiniXMLElement) -> ITopic {
            var it = ITopic(e.kid("title")?.stringValue ?? "", ref: e.attr("id"))
            MathInterchange.read(&it)
            if let plain = e.kid("notes")?.kid("plain")?.stringValue {
                it.note = plain
            } else if let html = e.kid("notes")?.kid("html") {
                // XMind 8 writes plain text beside the HTML; without it, the text is kept.
                let paragraphs = html.descendants("p").compactMap(\.stringValue)
                let text = (paragraphs.isEmpty ? [html.stringValue ?? ""] : paragraphs).joined(separator: "\n")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    it.note = text
                    report.approximate("Rich-text note kept as plain text")
                } else {
                    report.skip("Rich-text note without text (an image or empty markup)")
                }
            }
            for m in e.kid("marker-refs")?.kids("marker-ref") ?? [] {
                guard let id = m.attr("marker-id") else { continue }
                XmindFormat.add(marker: id, to: &it, report: &report)
            }
            it.labels = e.kid("labels")?.kids("label").compactMap { $0.stringValue?.trimmed } ?? []
            if let href = e.attr("xlink:href") {
                if href.hasPrefix("xap:") {
                    let path = String(href.dropFirst(4))
                    if let data = files[path] {
                        let name = CanvasBuilder.assetName(data, ext: XmindFormat.ext(path))
                        assets[name] = data
                        it.attachments.append(AssetRef(asset: name, name: (path as NSString).lastPathComponent))
                    } else {
                        report.skip("Attachment that isn’t inside the file")
                    }
                } else {
                    it.link = href
                }
            }
            if let img = e.kid("img"), img.attr("xhtml:src") == nil, img.attr("src") == nil {
                report.skip("Image without a source")
            }
            if e.kid("numbering") != nil { report.skip("Numbering (not imported)") }
            if let img = e.kid("img"), let src = img.attr("xhtml:src") ?? img.attr("src") {
                let path = src.hasPrefix("xap:") ? String(src.dropFirst(4)) : src
                if let data = files[path] {
                    let name = CanvasBuilder.assetName(data, ext: XmindFormat.ext(path))
                    assets[name] = data
                    it.image = AssetRef(
                        asset: name, width: Double(img.attr("svg:width") ?? ""),
                        height: Double(img.attr("svg:height") ?? ""))
                } else {
                    report.skip("Image that isn’t inside the file")
                }
            }
            if e.attr("branch") == "folded" { it.folded = true }
            if let id = it.ref, let more = pending.removeValue(forKey: id) { it.comments = more }
            it.structure = XmindFormat.structure(e.attr("structure-class"), report: &report)
            if let record = Self.record(e), let own = XmindStyle.restore(record, written: style(e)) {
                it.quickStyle = own.quickStyle
                it.style = own.style
            } else {
                it.quickStyle = XmindStyle.quickStyle(class: e.attr("class"))
                it.style = style(e).flatMap(XmindStyle.style)
            }
            for x in e.kid("extensions")?.kids("extension") ?? [] {
                if x.attr("provider")?.contains("task") == true, let content = x.kid("content") {
                    var fields: [String: Any] = [:]
                    for k in content.kids() {
                        let name = k.localName ?? k.name ?? ""
                        fields[name] =
                            k.kids().isEmpty
                            ? (k.stringValue?.trimmed ?? "")
                            : k.kids().map { g -> Any in
                                var o: [String: Any] = [:]
                                for a in g.attributes ?? [] { o[a.localName ?? a.name ?? ""] = a.stringValue ?? "" }
                                return o.isEmpty ? (g.stringValue?.trimmed ?? "") : o
                            }
                    }
                    for a in content.attributes ?? [] { fields[a.localName ?? a.name ?? ""] = a.stringValue ?? "" }
                    var task = it.task ?? ITask()
                    XmindTask.read(fields, into: &task, zone: zone, report: &report)
                    it.task = task
                } else if x.attr("provider") != XmindStyle.provider {
                    report.skip("XMind 8 extension (audio, other)")
                }
            }
            return it
        }
    }
}

/// What an Xmind sheet or topic holds that OpenNexus doesn't use, kept on the canvas or
/// node (`extra["xmind"]`) and written back by the `.xmind` export (D242): unknown keys
/// (`compactLayoutModeLevel`, `topicOverlapping`, a topic's `numbering`), extensions
/// (Pitch's `org.xmind.ui.ice-cream-pancake`), and the sheet's `arrangeableLayerOrder`,
/// whose entries name elements by id and are kept by this file's ids instead.
struct XmindKept {
    static let key = "xmind"

    var keys: [String: Any] = [:]
    var extensions: [[String: Any]] = []
    var layerOrder: [JSONValue]?

    /// Leaves out, and reports, what nests deeper than is kept. A document is opened with a parser that reads no
    /// more than 512 levels, its own among them.
    mutating func leaveOutDeep(_ report: inout ImportReport) {
        let deep = keys.filter { !XmindStyle.isShallow($0.value) }
        for k in deep.keys { keys[k] = nil }
        let kept = extensions.filter(XmindStyle.isShallow)
        let n = deep.count + extensions.count - kept.count
        extensions = kept
        if n > 0 { report.skip(Self.tooDeep, n) }
    }

    static var tooDeep: String { "Xmind data nested more than \(XmindStyle.maxNesting) levels deep" }

    /// `{"keys": {…}, "extensions": […], "layerOrder": […]}`, or nil when there's nothing.
    var json: JSONValue? {
        var o: [String: JSONValue] = [:]
        let k = keys.compactMapValues(XmindStyle.anyValue)
        if !k.isEmpty { o["keys"] = .object(k) }
        let e = extensions.compactMap(XmindStyle.jsonValue)
        if !e.isEmpty { o["extensions"] = .array(e) }
        if let layerOrder { o["layerOrder"] = .array(layerOrder) }
        return o.isEmpty ? nil : .object(o)
    }

    /// Each entry of Xmind's layer order (an id, or an object with an `id`) as
    /// `{"ref": {"sourceRef": id}, "item": …}`; the builder turns the source id into this
    /// file's element, or drops the entry (D242). An object that nests deeper than is kept keeps its place alone,
    /// which is reported.
    static func layerOrder(_ v: Any, report: inout ImportReport) -> [JSONValue] {
        ((v as? [Any]) ?? []).compactMap { item -> JSONValue? in
            if let id = item as? String { return ["ref": ["sourceRef": .string(id)]] }
            guard var o = item as? [String: Any], let id = o["id"] as? String else { return nil }
            // The export writes the element's id afresh.
            o["id"] = nil
            let item = XmindStyle.jsonValue(o)
            if item == nil { report.skip(tooDeep) }
            return ["ref": ["sourceRef": .string(id)], "item": item ?? [:]]
        }
    }
}

/// Xmind's legend (M14): visibility, position and marker descriptions (D165). Zen files
/// carry `legend` on the sheet; XMind 8 a `<legend>` element with `<marker-descriptions>`.
enum XmindLegend {
    static func read(_ v: Any, report: inout ImportReport) -> Legend? {
        guard let o = v as? [String: Any] else { return nil }
        var l = Legend()
        if let vis = o["visibility"] as? String { l.visible = vis.lowercased() != "hidden" }
        if let vis = o["visible"] as? Bool { l.visible = vis }
        if let p = o["position"] as? [String: Any], let x = XmindTask.number(p["x"] ?? 0),
            let y = XmindTask.number(p["y"] ?? 0)
        {
            l.position = CanvasPoint(x: x, y: y)
        }
        var pairs: [(String, String)] = []
        for key in ["markers", "markerDescriptions", "marker-descriptions"] {
            if let d = o[key] as? [String: Any] {
                for (id, v) in d.sorted(by: { $0.key < $1.key }) { pairs.append((id, description(v))) }
            } else if let a = o[key] as? [[String: Any]] {
                for m in a {
                    guard let id = (m["markerId"] ?? m["marker-id"] ?? m["id"]) as? String else { continue }
                    pairs.append((id, description(m)))
                }
            }
        }
        add(pairs, to: &l, report: &report)
        if o["groups"] != nil { report.skip("Legend marker group names") }
        return l
    }

    static func read(xml e: MiniXMLElement, report: inout ImportReport) -> Legend {
        var l = Legend(visible: e.attr("visibility")?.lowercased() != "hidden")
        if let p = e.kid("position"), let x = Double(p.attr("svg:x") ?? ""), let y = Double(p.attr("svg:y") ?? "") {
            l.position = CanvasPoint(x: x, y: y)
        }
        let pairs = e.descendants("marker-description").compactMap { d -> (String, String)? in
            d.attr("marker-id").map { ($0, d.attr("description") ?? d.stringValue ?? "") }
        }
        add(pairs, to: &l, report: &report)
        return l
    }

    static func description(_ v: Any) -> String {
        if let s = v as? String { return s }
        if let o = v as? [String: Any] {
            return (o["name"] ?? o["description"] ?? o["title"] ?? o["text"]) as? String ?? ""
        }
        return ""
    }

    /// Descriptions keyed by the OpenNexus marker; the first wins when two Xmind markers
    /// map to one. An empty description keeps the marker's own name.
    static func add(_ pairs: [(String, String)], to l: inout Legend, report: inout ImportReport) {
        for (id, text) in pairs {
            let t = text.trimmed
            guard !t.isEmpty else { continue }
            guard let mapped = XmindFormat.marker(id) else {
                report.skip("Legend description for marker “\(id)” (no equivalent)")
                continue
            }
            if l.markers[mapped] == nil { l.markers[mapped] = t }
        }
    }
}

/// Xmind's topic comments (M14), read tolerantly (D161). Zen files carry them on the
/// topic (`comments`) or in a top-level `comments.json`; XMind 8 in `comments.xml`
/// (`<comment object-id author time><content>`). Replies follow the comment they answer.
enum XmindComments {
    static let authorKeys = ["author", "authorName", "creator", "creatorName", "user", "userName", "name"]
    static let textKeys = ["content", "text", "body", "title", "message"]
    static let timeKeys = ["creationTime", "createdTime", "createTime", "created", "time", "date", "modifiedTime"]

    /// A `comments` value: a list of comments, one comment, or an object holding a list. Each comes before its
    /// replies.
    static func list(_ v: Any) -> [TopicComment] {
        var out: [TopicComment] = []
        var left = [v]
        while let v = left.popLast() {
            if let a = v as? [Any] {
                left += a.reversed()
            } else if let o = v as? [String: Any] {
                if textKeys.contains(where: { o[$0] != nil }) {
                    out += own(o)
                    left += ["comments", "children", "replies"].compactMap { o[$0] }
                } else if let k = ["comments", "items", "list", "data"].first(where: { o[$0] != nil }) {
                    left += [o[k]].compactMap(\.self)
                }
            } else if let s = v as? String, !s.trimmed.isEmpty {
                out.append(TopicComment(author: "", date: "", text: s.trimmed))
            }
        }
        return out
    }

    /// One comment and its replies.
    static func comment(_ o: [String: Any]) -> [TopicComment] {
        var out: [TopicComment] = own(o)
        for key in ["replies", "children", "comments"] {
            if let replies = o[key] { out += list(replies) }
        }
        return out
    }

    /// A comment without its replies; none when it has no text.
    private static func own(_ o: [String: Any]) -> [TopicComment] {
        let text =
            textKeys.lazy.compactMap { k -> String? in
                if let s = o[k] as? String { return s }
                // Rich text: {"plain": {"content": …}} or runs [{"text": …}].
                if let d = o[k] as? [String: Any] {
                    return ((d["plain"] as? [String: Any])?["content"] as? String) ?? (d["content"] as? String)
                }
                if let runs = o[k] as? [[String: Any]] { return runs.compactMap { $0["text"] as? String }.joined() }
                return nil
            }.first?.trimmed ?? ""
        let author =
            authorKeys.lazy.compactMap { k -> String? in
                if let s = o[k] as? String { return s }
                if let d = o[k] as? [String: Any] { return (d["name"] ?? d["displayName"] ?? d["email"]) as? String }
                return nil
            }.first?.trimmed ?? ""
        let date = timeKeys.lazy.compactMap { o[$0] }.compactMap(Self.date).first ?? ""
        return text.isEmpty ? [] : [TopicComment(author: author, date: date, text: text)]
    }

    static func isEmpty(_ v: Any) -> Bool {
        if let a = v as? [Any] { return a.isEmpty }
        if let o = v as? [String: Any] { return o.isEmpty }
        return (v as? String)?.trimmed.isEmpty ?? true
    }

    /// Epoch milliseconds (or seconds), or ISO 8601, as a UTC ISO 8601 string.
    static func date(_ v: Any) -> String? {
        if let s = v as? String {
            let x = s.trimmed
            if !x.isEmpty, x.allSatisfy(\.isNumber), let n = Double(x) { return epoch(n) }
            let c = TopicComment(author: "", date: x, text: "")
            return c.instant.map(TopicComment.format)
        }
        return XmindTask.number(v).flatMap(epoch)
    }

    static func epoch(_ n: Double) -> String? {
        let seconds = abs(n) < 1e11 ? n : n / 1000
        guard seconds > 0, seconds < 2.5e11 else { return nil }
        return TopicComment.format(Date(timeIntervalSince1970: seconds))
    }

    /// A top-level `comments.json`: `{topicId: [comments]}` or a list naming each topic.
    static func byTopic(json v: Any) -> [String: [TopicComment]] {
        var out: [String: [TopicComment]] = [:]
        var v = v
        while let o = v as? [String: Any], let inner = o["comments"] ?? o["items"] { v = inner }
        if let o = v as? [String: Any] {
            for (k, list) in o.sorted(by: { $0.key < $1.key }) {
                let cs = Self.list(list)
                if !cs.isEmpty { out[k, default: []] += cs }
            }
        } else if let a = v as? [[String: Any]] {
            for o in a {
                guard let id = (o["objectId"] ?? o["topicId"] ?? o["targetId"] ?? o["object-id"]) as? String else {
                    continue
                }
                out[id, default: []] += comment(o)
            }
        }
        return out
    }

    /// XMind 8's `comments.xml`.
    static func byTopic(xml root: MiniXMLElement) -> [String: [TopicComment]] {
        var out: [String: [TopicComment]] = [:]
        for c in root.descendants("comment") {
            guard let id = c.attr("object-id"), let text = (c.kid("content")?.stringValue ?? c.stringValue)?.trimmed,
                !text.isEmpty
            else { continue }
            let date = c.attr("time").flatMap { Self.date($0) } ?? ""
            out[id, default: []].append(TopicComment(author: c.attr("author")?.trimmed ?? "", date: date, text: text))
        }
        return out
    }
}

/// Xmind's task extension (`org.xmind.ui.task`, Zen; `org.xmind.ui.taskInfo`, XMind 8), read
/// tolerantly: key spellings vary between versions (D149).
enum XmindTask {
    static func read(_ c: [String: Any], into t: inout ITask, zone: TimeZone, report: inout ImportReport) {
        var duration: Double?
        for (key, value) in c.sorted(by: { $0.key < $1.key }) {
            switch key.lowercased() {
            case "status": t.done = (value as? String)?.lowercased() == "done" || t.done
            case "progress":
                if let p = number(value) { t.progress = Int(max(0, min(100, (p > 1 ? p : p * 100).rounded()))) }
            case "priority": if let p = number(value), p >= 1, p <= 9 { t.priority = Int(p) }
            case "start", "startdate", "start-date": t.start = date(value, zone: zone) ?? t.start
            case "due", "duedate", "due-date", "end", "end-date", "enddate": t.due = date(value, zone: zone) ?? t.due
            case "duration": duration = number(value)
            case "assignee", "assignees", "assigned-to", "assignedto", "owner":
                let names = self.names(value)
                if !names.isEmpty { t.owner = names.joined(separator: ", ") }
            case "dependencies", "prerequisite", "prerequisites", "predecessors":
                t.after += dependencies(value)
            case "creator", "creatorname": report.skip("Task creator")
            default: report.skip("Task field “\(key)”")
            }
        }
        if t.due == nil, let s = t.start, let ms = duration, ms > 0, ms < 3.2e11 {
            let days = max(1, Int((ms / 86_400_000).rounded()))
            t.due = s.adding(days: days - 1)
        }
    }

    static func number(_ v: Any) -> Double? {
        if let d = v as? Double, d.isFinite { return d }
        if let n = v as? NSNumber, !(v is Bool) { return n.doubleValue.isFinite ? n.doubleValue : nil }
        if let s = v as? String, let d = Double(s.trimmed), d.isFinite { return d }
        return nil
    }

    /// Epoch milliseconds (number or digits), ISO 8601 with a time, or a plain date.
    static func date(_ v: Any, zone: TimeZone) -> TaskDate? {
        if let s = v as? String {
            let x = s.trimmed
            if let d = TaskDate(String(x.prefix(10))), x.count == 10 { return d }
            if x.allSatisfy(\.isNumber), let ms = Double(x) { return epoch(ms, zone) }
            let iso = ISO8601DateFormatter()
            for o: ISO8601DateFormatter.Options in [
                [.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime],
            ] {
                iso.formatOptions = o
                if let d = iso.date(from: x) { return TaskDate(d, in: zone) }
            }
            return TaskDate(String(x.prefix(10)))
        }
        return number(v).flatMap { epoch($0, zone) }
    }

    static func epoch(_ ms: Double, _ zone: TimeZone) -> TaskDate? {
        // Anything below 1e11 is seconds (before 1973 in milliseconds), as some tools write.
        let seconds = abs(ms) < 1e11 ? ms : ms / 1000
        guard abs(seconds) < 2.5e11 else { return nil }
        return TaskDate(Date(timeIntervalSince1970: seconds), in: zone)
    }

    /// A name, one an object gives, or those in a list, lists in it too.
    static func names(_ v: Any) -> [String] {
        var out: [String] = []
        var left = [v]
        while let v = left.popLast() {
            if let s = v as? String {
                out.append(s.trimmed)
            } else if let list = v as? [Any] {
                left += list.reversed()
            } else if let o = v as? [String: Any] {
                for key in ["name", "title", "email", "id"] {
                    guard let name = o[key] as? String else { continue }
                    out.append(name.trimmed)
                    break
                }
            }
        }
        return out.filter { !$0.isEmpty }
    }

    /// Ids in a text, or the ids and objects in a list, lists in it too.
    static func dependencies(_ v: Any) -> [ITask.Dependency] {
        var out: [ITask.Dependency] = []
        // An object by itself is none.
        var left = v is [String: Any] ? [] : [v]
        while let v = left.popLast() {
            if let s = v as? String {
                out += s.split(whereSeparator: { $0 == "," || $0 == " " }).map { ITask.Dependency(ref: String($0)) }
            } else if let list = v as? [Any] {
                left += list.reversed()
            } else if let o = v as? [String: Any],
                let ref = (o["id"] ?? o["topicId"] ?? o["taskId"] ?? o["target"]) as? String
            {
                let type = DependencyType(rawValue: ((o["type"] as? String) ?? "FS").uppercased()) ?? .finishToStart
                var lag = number(o["lag"] ?? 0) ?? 0
                if abs(lag) >= 3_600_000 { lag /= 86_400_000 }
                out.append(
                    ITask.Dependency(ref: ref, type: type, lag: Int(max(-3650, min(3650, lag.rounded())))))
            }
        }
        return out
    }
}
