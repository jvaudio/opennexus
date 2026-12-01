import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange

/// OPN-59: the Xmind import corpus (`Fixtures/xmind-corpus`, sources in its README). Every
/// file imports; the log lists, per file, what the importer reported as not converted and
/// what went missing without a word (counted from the file's own content.json or
/// content.xml), then which losses are the most common across the corpus.
@Suite struct XmindCorpusTests {
    static let folder = testDir.appending(path: "Fixtures/xmind-corpus")

    static var files: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".xmind") }.sorted()
    }

    static func corpus(_ name: String) throws -> Data { try Data(contentsOf: folder.appending(path: name)) }

    /// What a file holds, counted straight from its content (not through the importer).
    struct Census: Equatable, CustomStringConvertible {
        var sheets = 0
        var topics = 0
        var markers = 0
        var labels = 0
        var notes = 0
        var links = 0
        var images = 0
        var relationships = 0
        var boundaries = 0
        var summaries = 0
        var callouts = 0
        var floating = 0
        var structures: [String] = []

        var description: String {
            "sheets \(sheets), topics \(topics), markers \(markers), labels \(labels), notes \(notes), links \(links), "
                + "images \(images), relationships \(relationships), boundaries \(boundaries), "
                + "summaries \(summaries), callouts \(callouts), floating \(floating)"
        }
    }

    static func census(_ data: Data) throws -> Census {
        let files = try Zip.read(data)
        var c = Census()
        if let json = files["content.json"] {
            let sheets = try #require(try JSONSerialization.jsonObject(with: json) as? [[String: Any]])
            func walk(_ t: [String: Any]) {
                c.topics += 1
                c.markers += (t["markers"] as? [Any])?.count ?? 0
                c.labels += (t["labels"] as? [Any])?.count ?? 0
                if t["notes"] != nil { c.notes += 1 }
                if t["href"] != nil { c.links += 1 }
                if t["image"] != nil { c.images += 1 }
                if let s = t["structureClass"] as? String { c.structures.append(s) }
                c.boundaries += (t["boundaries"] as? [Any])?.count ?? 0
                c.summaries += (t["summaries"] as? [Any])?.count ?? 0
                let kids = t["children"] as? [String: Any] ?? [:]
                c.callouts += (kids["callout"] as? [Any])?.count ?? 0
                c.floating += (kids["detached"] as? [Any])?.count ?? 0
                for key in ["attached", "detached", "summary", "callout"] {
                    for k in kids[key] as? [[String: Any]] ?? [] { walk(k) }
                }
            }
            for s in sheets {
                c.sheets += 1
                c.relationships += (s["relationships"] as? [Any])?.count ?? 0
                if let root = s["rootTopic"] as? [String: Any] { walk(root) }
            }
        } else if let xml = files["content.xml"] {
            let root = try XML.parse(xml, name: "content.xml")
            for s in root.kids("sheet") {
                c.sheets += 1
                c.relationships += s.kid("relationships")?.kids("relationship").count ?? 0
            }
            for t in root.descendants("topic") {
                c.topics += 1
                c.markers += t.kid("marker-refs")?.kids("marker-ref").count ?? 0
                c.labels += t.kid("labels")?.kids("label").count ?? 0
                if t.kid("notes") != nil { c.notes += 1 }
                if t.attr("xlink:href") != nil { c.links += 1 }
                if t.kid("img") != nil { c.images += 1 }
                if let s = t.attr("structure-class") { c.structures.append(s) }
                c.boundaries += t.kid("boundaries")?.kids("boundary").count ?? 0
                c.summaries += t.kid("summaries")?.kids("summary").count ?? 0
                for ts in t.kid("children")?.kids("topics") ?? [] {
                    if ts.attr("type") == "callout" { c.callouts += ts.kids("topic").count }
                    if ts.attr("type") == "detached" { c.floating += ts.kids("topic").count }
                }
            }
        }
        return c
    }

    /// The same counts from what the import made.
    static func census(_ im: Imported) -> Census {
        var c = Census(sheets: im.report.sheets)
        for canvas in im.canvases {
            c.relationships += canvas.relationships.count
            c.boundaries += canvas.boundaries.count
            c.summaries += canvas.summaries.count
            c.callouts += canvas.callouts.count
            c.floating += canvas.floating.count
            for n in canvas.nodes.values {
                c.topics += 1
                c.markers += n.markers.count
                c.labels += n.labels.count
                if n.note != nil { c.notes += 1 }
                if n.link != nil || !n.attachments.isEmpty { c.links += 1 }
                if n.image != nil { c.images += 1 }
            }
        }
        return c
    }

    /// "Marker “smiley-laugh” (no equivalent)" → "Marker “…” (no equivalent)": one kind of
    /// loss whatever it names.
    static func kind(_ line: String) -> String {
        line.replacing(/“[^”]*”/, with: "“…”")
    }

    @Test func corpusCoversEveryStructure() throws {
        var classes = Set<String>()
        for name in Self.files { classes.formUnion(try Self.census(try Self.corpus(name)).structures) }
        for s in [
            "map.unbalanced", "logic.right", "brace.right", "org-chart.down", "tree.right", "timeline.horizontal",
            "fishbone.leftHeaded", "matrix", "treetable",
        ] {
            #expect(classes.contains("org.xmind.ui.\(s)"), "no corpus file uses \(s)")
        }
        #expect(Self.files.contains { $0.hasPrefix("xmind8-") } && Self.files.contains { $0.hasPrefix("zen-") })
    }

    /// The loss log (OPN-118): read it from the test output (`XMIND-CORPUS` lines).
    @Test func everyFileImportsAndTheLossesAreLogged() throws {
        #expect(Self.files.count >= 15, "the corpus is missing: \(Self.folder.path)")
        var byKind: [String: Set<String>] = [:]
        var log: [String] = []
        for name in Self.files {
            let data = try Self.corpus(name)
            let im = try Interchange.importFile(name: name, data: data, timeZone: TimeZone(identifier: "UTC")!)
            #expect(!im.canvases.isEmpty, "\(name)")
            for c in im.canvases { #expect(c.validate().isEmpty, "\(name): \(c.validate())") }
            #expect(im.report.topics == im.canvases.reduce(0) { $0 + $1.nodes.count }, "\(name)")
            let theirs = try Self.census(data)
            let ours = Self.census(im)
            log.append("XMIND-CORPUS \(name)")
            log.append("XMIND-CORPUS   in:  \(theirs)")
            log.append("XMIND-CORPUS   out: \(ours)")
            log.append(
                "XMIND-CORPUS   structures: "
                    + im.canvases.map { "\($0.title)=\($0.layout.structure.rawValue)" }.joined(separator: ", "))
            for (what, n) in im.report.skipped {
                log.append("XMIND-CORPUS   reported: \(what) ×\(n)")
                byKind[Self.kind(what), default: []].insert(name)
            }
            for (what, n) in im.report.approximated {
                log.append("XMIND-CORPUS   approximated: \(what) ×\(n)")
                byKind["~ " + Self.kind(what), default: []].insert(name)
            }
            // Counted losses the report doesn't name.
            let silent: [(String, Int, Int)] = [
                ("topics", theirs.topics, ours.topics), ("markers", theirs.markers, ours.markers),
                ("labels", theirs.labels, ours.labels), ("notes", theirs.notes, ours.notes),
                ("links and attachments", theirs.links, ours.links), ("images", theirs.images, ours.images),
                ("relationships", theirs.relationships, ours.relationships),
                ("boundaries", theirs.boundaries, ours.boundaries), ("summaries", theirs.summaries, ours.summaries),
                ("callouts", theirs.callouts, ours.callouts), ("floating topics", theirs.floating, ours.floating),
            ]
            for (what, a, b) in silent where b < a {
                log.append("XMIND-CORPUS   fewer \(what): \(a) → \(b)")
                byKind["fewer \(what)", default: []].insert(name)
            }
        }
        log.append("XMIND-CORPUS summary: losses by the number of files they occur in")
        for (k, files) in byKind.sorted(by: { ($0.value.count, $1.key) > ($1.value.count, $0.key) }) {
            log.append("XMIND-CORPUS   \(files.count) × \(k)")
        }
        print(log.joined(separator: "\n"))
    }

    // MARK: The top losses, fixed (OPN-119)

    static func imported(_ name: String) throws -> Imported {
        try Interchange.importFile(name: name, data: try corpus(name), timeZone: TimeZone(identifier: "UTC")!)
    }

    static func node(_ c: Canvas, _ text: String) throws -> Node {
        try #require(c.nodes.values.first { $0.text == text }, "no topic “\(text)”")
    }

    /// A note in rich text only was dropped (silently from XMind 8); its text is kept now.
    @Test func richTextOnlyNotesKeepTheirText() throws {
        for name in ["zen-notes-labels-links.xmind", "xmind8-topic-contents.xmind"] {
            let im = try Self.imported(name)
            let c = try #require(im.canvases.first)
            #expect(try Self.node(c, "Build").note?.text == "Only rich text", "\(name)")
            #expect(try Self.node(c, "Plan").note != nil, "\(name): the plain note is still read")
            #expect(im.report.approximated.map(\.0).contains("Rich-text note kept as plain text"), "\(name)")
            #expect(!im.report.skipped.contains { $0.0.hasPrefix("Rich-text note") }, "\(name)")
        }
        #expect(
            XmindFormat.plainText(html: "<p>One &amp; two</p><p>Three<br/>four</p>") == "One & two\nThree\nfour")
    }

    /// `logic-chart.right` and `.left`, the older spelling, were mind maps.
    @Test func olderLogicChartClassesAreLogicCharts() throws {
        let im = try Self.imported("zen-structure-variants.xmind")
        func structure(_ title: String) -> LayoutStructure? {
            im.canvases.first { $0.title == title }?.layout.structure
        }
        #expect(structure("logic-chart.right") == .logicRight)
        #expect(structure("logic-chart.left") == .logicLeft)
        #expect(im.canvases.allSatisfy { $0.type != .mindmap || $0.title.hasPrefix("map") }, "only maps are mind maps")
    }

    /// Classes OpenNexus draws only nearly were changed without a word; the report says so.
    @Test func nearStructuresAreReported() throws {
        let variants = try Self.imported("zen-structure-variants.xmind").report.approximated.map(\.0)
        for line in [
            "Structure “org-chart.up” drawn downward", "Structure “tree.left” drawn to the right",
            "Structure “timeline.horizontal.up” drawn with branches above and below",
            "Structure “timeline.horizontal.down” drawn with branches above and below",
            "Structure “map.floating” drawn as a mind map",
        ] {
            #expect(variants.contains(line), "\(variants)")
        }
        #expect(!variants.contains { $0.contains("logic") || $0.contains("“map”") || $0.contains("brace") })
        let matrix = try Self.imported("zen-matrix.xmind").report.approximated.map(\.0)
        #expect(
            matrix == [
                "Structure “spreadsheet” drawn as a tree table", "Structure “spreadsheet.column” drawn as a tree table",
            ], "\(matrix)")
        let x8 = try Self.imported("xmind8-structures.xmind").report.approximated.map(\.0)
        #expect(x8.count == 3 && x8.contains("Structure “org-chart.up” drawn downward"), "\(x8)")
        // The nine structures' own classes are exact.
        for name in [
            "zen-mind-map.xmind", "zen-logic-chart.xmind", "zen-brace-map.xmind", "zen-org-chart.xmind",
            "zen-tree-chart.xmind", "zen-timeline.xmind", "zen-fishbone.xmind", "zen-tree-table.xmind",
        ] {
            #expect(try Self.imported(name).report.approximated.isEmpty, "\(name)")
        }
    }

    /// A class with no equivalent was dropped without a word; its topics take their parent's
    /// layout, and the report says so. Fishbone sub-structures are part of the fishbone.
    @Test func unknownStructuresAreReported() throws {
        var z = ZipWriter()
        z.add(
            "content.json",
            """
            [{"id": "s1", "title": "Plan", "rootTopic": {"id": "root", "title": "Plan",
              "structureClass": "org.xmind.ui.radial", "children": {"attached": [
                {"id": "a", "title": "Bone", "structureClass": "org.xmind.ui.fishbone.structure.NE.normal"}]}}}]
            """)
        let im = try XmindFormat.parse(z.finish(), name: "radial.xmind")
        let c = try #require(im.canvases.first)
        #expect(c.layout.structure == DiagramType.mindmap.defaultStructure, "the type's default")
        #expect(try Self.node(c, "Bone").structure == nil)
        #expect(im.report.approximated.map(\.0) == ["Structure “radial” (no equivalent; laid out as its parent)"])
        #expect(im.report.skipped.isEmpty)
    }

    /// Zen's `c_simbol-*` symbols had no match though OpenNexus has them; markers that map
    /// only to the nearest one (a purple flag drawn blue) are reported.
    @Test func markersMapAndNearOnesAreReported() throws {
        let im = try Self.imported("zen-markers.xmind")
        let c = try #require(im.canvases.first)
        for (xmind, ours) in [
            ("c_simbol-right", "symbol-check"), ("c_simbol-wrong", "symbol-cross"),
            ("c_simbol-question", "symbol-question"), ("c_simbol-exclam", "symbol-exclaim"),
            ("flag-dark-green", "flag-green"), ("flag-purple", "flag-blue"), ("priority-9", "priority-9"),
        ] {
            #expect(try Self.node(c, xmind).markers == [ours], "\(xmind)")
        }
        let near = im.report.approximated.map(\.0)
        #expect(near.contains("Marker “flag-purple” shown as “flag-blue”"))
        #expect(near.contains("Marker “star-green” shown as “star-gold”"))
        #expect(!near.contains { $0.contains("“priority-") || $0.contains("“c_simbol-right”") })
        let dropped = im.report.skipped.map(\.0)
        #expect(dropped.contains("Marker “smiley-laugh” (no equivalent)"))
        #expect(!dropped.contains { $0.contains("c_simbol-right") || $0.contains("flag-dark-green") })
    }
}
