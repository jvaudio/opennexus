import Foundation
import NexusFormat
import Testing

@testable import NexusCore
@testable import NexusInterchange

/// OPN-482: a file nested deep, in every format that nests, on a thread with a 512 KB stack, which is what the
/// iPad's import has. Each depth is imported or refused in words. See `docs/plans/0.6-import-readers.md`.
///
/// As in `DeepImportTests`, a stack that runs out ends the process, so on the Mac each has one of its own.
@Suite struct DeepReaderTests {
    /// The formats, with what in each may nest: topics, and for some what a topic holds.
    static let kinds: [String] = [
        "opml", "freemind", "freemind note", "mindmanager", "mindmanager task", "mindmanager note", "mindnode", "xmind",
        "xmind comments", "xmind kept", "xmind summaries", "xmind 8", "xmind 8 note", "xmind 8 callouts", "word",
        "draw.io", "markdown", "markdown comment", "text", "xmind dependencies", "xmind assignees",
        "xmind comments file",
        "opml comments", "share link", "json", "nexus", "paste",
    ]

    /// What crashed the first of them, what JSON's parser still reads, as deep as a chain may be long, past it, and
    /// the ticket's 5,000.
    static let depths: [Int] = [
        25, 100, 160, 250, 256, LongestChain.limit, LongestChain.limit + 1, LongestChain.limit * 10,
    ]

    /// `open` for each level, `middle`, and `close` as often.
    static func nested(_ n: Int, _ open: (Int) -> String, _ middle: String = "", _ close: String) -> String {
        var text = ""
        for i in 1...n { text += open(i) }
        text += middle
        text += String(repeating: close, count: n)
        return text
    }

    static func zip(_ files: [(String, String)]) -> Data {
        var z = ZipWriter()
        for (name, text) in files { z.add(name, text) }
        return z.finish()
    }

    /// A file of `kind`, `n` levels deep: its name and its bytes.
    static func file(_ kind: String, _ n: Int) -> (name: String, data: Data) {
        func xmind8(_ topic: String) -> Data {
            zip([("content.xml", "<xmap-content><sheet id=\"s\">\(topic)</sheet></xmap-content>")])
        }
        func zen(_ topic: String) -> Data { zip([("content.json", "[{\"id\":\"s\",\"rootTopic\":\(topic)}]")]) }
        func mindManager(_ topic: String) -> Data {
            zip([("Document.xml", "<ap:Map xmlns:ap=\"x\"><ap:OneTopic>\(topic)</ap:OneTopic></ap:Map>")])
        }
        let spans = nested(n, { _ in "<div>" }, "deep", "</div>")
        switch kind {
        case "opml":
            let topics = nested(n, { "<outline text=\"t\($0)\">" }, "", "</outline>")
            return ("f.opml", Data("<opml version=\"2.0\"><head/><body>\(topics)</body></opml>".utf8))
        case "freemind":
            let topics = nested(n, { "<node TEXT=\"t\($0)\">" }, "", "</node>")
            return ("f.mm", Data("<map version=\"1.0.1\">\(topics)</map>".utf8))
        case "freemind note":
            let note = "<richcontent TYPE=\"NOTE\">\(spans)</richcontent>"
            return ("f.mm", Data("<map version=\"1.0.1\"><node TEXT=\"t1\">\(note)</node></map>".utf8))
        case "mindmanager", "mindmanager task":
            let topics = nested(
                n, { "<ap:Topic OId=\"\($0)\"><ap:Text PlainText=\"t\($0)\"/><ap:SubTopics>" }, "",
                "</ap:SubTopics></ap:Topic>")
            // The last topic waits for the first, which is found and changed once all are read.
            let ends: String = "<ap:ObjectReference OIdRef=\"1\"/><ap:ObjectReference OIdRef=\"\(n)\"/>"
            var link = ""
            if kind != "mindmanager" {
                link = "<ap:Relationship DependencyType=\"FS\">\(ends)</ap:Relationship>"
            }
            let map = "<ap:Map xmlns:ap=\"x\"><ap:OneTopic>\(topics)</ap:OneTopic>\(link)</ap:Map>"
            return ("f.mmap", zip([("Document.xml", map)]))
        case "mindmanager note":
            let note = "<ap:NotesGroup><ap:NotesXhtmlData>\(spans)</ap:NotesXhtmlData></ap:NotesGroup>"
            return ("f.mmap", mindManager("<ap:Topic><ap:Text PlainText=\"t1\"/>\(note)</ap:Topic>"))
        case "mindnode":
            let topics = nested(
                n, { "<dict><key>title</key><string>t\($0)</string><key>subnodes</key><array>" }, "", "</array></dict>")
            let plist = "<plist version=\"1.0\"><dict><key>mainNodes</key><array>\(topics)</array></dict></plist>"
            return ("f.mindnode", zip([("contents.xml", plist)]))
        case "xmind":
            let topics = nested(
                n, { "{\"id\":\"\($0)\",\"title\":\"t\($0)\",\"children\":{\"attached\":[" }, "", "]}}")
            return ("f.xmind", zen(topics))
        case "xmind comments":
            let replies = nested(n, { "[{\"content\":\"c\($0)\",\"replies\":" }, "[]", "}]")
            return ("f.xmind", zen("{\"id\":\"1\",\"title\":\"t1\",\"comments\":\(replies)}"))
        case "xmind kept":
            return ("f.xmind", zen("{\"id\":\"1\",\"title\":\"t1\",\"other\":\(nested(n, { _ in "[" }, "1", "]"))}"))
        case "xmind summaries":
            func level(_ i: Int) -> String {
                let next: Int = i + 1
                let ranges: String = "[{\"range\":\"(0,0)\",\"topicId\":\"\(next)\"}]"
                let kid: String = "[{\"id\":\"a\(i)\",\"title\":\"a\"}]"
                let head: String = "{\"id\":\"\(i)\",\"title\":\"t\(i)\",\"summaries\":\(ranges),"
                return "\(head)\"children\":{\"attached\":\(kid),\"summary\":["
            }
            let topics = nested(n, level, "", "]}}")
            return ("f.xmind", zen(topics))
        case "xmind 8":
            let topics = nested(
                n, { "<topic id=\"\($0)\"><title>t\($0)</title><children><topics type=\"attached\">" }, "",
                "</topics></children></topic>")
            return ("f.xmind", xmind8(topics))
        case "xmind 8 note":
            return ("f.xmind", xmind8("<topic id=\"1\"><title>t1</title><notes><html>\(spans)</html></notes></topic>"))
        case "xmind 8 callouts":
            let topics = nested(
                n, { "<topic id=\"\($0)\"><title>t\($0)</title><children><topics type=\"callout\">" }, "",
                "</topics></children></topic>")
            return ("f.xmind", xmind8(topics))
        case "word":
            let text = nested(n, { _ in "<w:ins>" }, "<w:r><w:t>t1</w:t></w:r>", "</w:ins>")
            return (
                "f.docx",
                zip([
                    ("word/document.xml", "<w:document xmlns:w=\"w\"><w:body><w:p>\(text)</w:p></w:body></w:document>")
                ])
            )
        case "draw.io":
            let cells = nested(n, { "<g id=\"\($0)\">" }, "<mxCell id=\"a\" vertex=\"1\" value=\"t1\"/>", "</g>")
            return ("f.drawio", Data("<mxGraphModel>\(cells)</mxGraphModel>".utf8))
        case "xmind dependencies", "xmind assignees":
            let key = kind == "xmind assignees" ? "assignees" : "dependencies"
            let task = "{\"\(key)\":\(nested(n, { _ in "[" }, "\"1\"", "]"))}"
            let own: String = "[{\"provider\":\"org.xmind.ui.task\",\"content\":\(task)}]"
            let second: String = "{\"id\":\"2\",\"title\":\"t2\",\"extensions\":\(own)}"
            return ("f.xmind", zen("{\"id\":\"1\",\"title\":\"t1\",\"children\":{\"attached\":[\(second)]}}"))
        case "xmind comments file":
            let comments = nested(n, { _ in "{\"comments\":" }, "{\"1\":[{\"content\":\"c\"}]}", "}")
            return (
                "f.xmind",
                zip([
                    ("content.json", "[{\"id\":\"s\",\"rootTopic\":{\"id\":\"1\",\"title\":\"t1\"}}]"),
                    ("comments.json", comments),
                ])
            )
        case "opml comments":
            let comments = nested(n, { _ in "[" }, "", "]")
            let topic = "<outline text=\"t1\" nexus:comments=\"\(comments)\"/>"
            let space = "xmlns:nexus=\"https://opennexus.app/ns/opml\""
            return ("f.opml", Data("<opml version=\"2.0\" \(space)><body>\(topic)</body></opml>".utf8))
        case "share link":
            let outline = nested(n, { "{\"id\":\"\($0)\",\"children\":[" }, "", "]}")
            let topics = (1...n).map { "\"\($0)\":{\"text\":\"t\($0)\"}" }.joined(separator: ",")
            let canvas = "{\"id\":\"c\",\"title\":\"\",\"outline\":[\(outline)],\"topics\":{\(topics)}}"
            return ("f", Data("{\"format\":\"opennexus-viewer\",\"canvases\":[\(canvas)]}".utf8))
        case "json", "nexus", "paste":
            // A key this version doesn't know, on a topic, is kept however deep it is.
            var c = Canvas(id: "c1", title: "", rootText: "t1")
            c.nodes[c.root]?.extra["future"] = "here"
            let doc = DocumentModel(canvases: [c])
            let future = nested(n, { _ in "[" }, "1", "]")
            func text(_ d: Data) -> String {
                String(decoding: d, as: UTF8.self).replacingOccurrences(of: "\"here\"", with: future)
            }
            switch kind {
            case "json": return ("f.json", Data(text(Data(DocumentJSON.export(doc).utf8)).utf8))
            case "paste": return ("f", Data(text(CanonicalJSON.data(c.json)).utf8))
            default: return ("f.nexus", zip(NexusPackage.files(for: doc).map { ($0, text($1)) }))
            }
        case "text": return ("f.txt", Data(DeepImportTests.indented(n, "").utf8))
        default:
            var text: String = DeepImportTests.indented(n, "- ")
            if kind != "markdown" { text += "\n## Comments\n\n- **t\(n)** · Ana · 2026-10-20T14:03:00Z: Why?\n" }
            return ("f.md", Data(text.utf8))
        }
    }

    /// What a file `n` levels deep is answered with: how many topics it makes, or why it is refused.
    static func answer(_ kind: String, _ n: Int, bytes: Int = SmallStack.size) throws -> String {
        let (name, data) = file(kind, n)
        let result = SmallStack.run(bytes: bytes) { () -> String in
            do {
                let c =
                    switch kind {
                    case "share link": try ViewerBundleImport.parse(CanonicalJSON.parse(data), name: name).canvases[0]
                    case "paste": try Canvas(json: CanonicalJSON.parse(data), path: "clipboard")
                    default: try Interchange.importFile(name: name, data: data).canvases[0]
                    }
                var (comments, waits) = (0, 0)
                for node in c.nodes.values {
                    comments += node.comments.count
                    waits += node.todo?.after.count ?? 0
                }
                var said = "\(c.nodes.count) topics"
                if comments > 0 { said += ", \(comments) comments" }
                if waits > 0 { said += ", \(waits) waits" }
                return said
            } catch { return "\(error)" }
        }
        return try #require(result, "\(kind), \(n) deep, never ended").get()
    }

    /// Imported, with every topic there is, or refused in one of these ways.
    static func check(_ kind: String) throws {
        let imported: (Int) -> String =
            switch kind {
            case "freemind note", "mindmanager note", "xmind kept", "xmind 8 note", "word", "draw.io", "opml comments",
                "json", "nexus", "paste":
                { _ in "1 topics" }
            // The file beside the topics can be too deep by itself, which the report says.
            case "xmind comments file": { $0 > 505 ? "1 topics" : "1 topics, 1 comments" }
            case "xmind dependencies": { _ in "2 topics, 1 waits" }
            case "xmind assignees": { _ in "2 topics" }
            case "xmind comments": { "1 topics, \($0) comments" }
            // Only a topic in the main tree can have a summary or a callout here, so the first level's is kept.
            case "xmind summaries": { _ in "4 topics" }
            case "xmind 8 callouts": { _ in "2 topics" }
            case "mindmanager task": { "\($0) topics, 1 waits" }
            case "markdown comment": { "\($0) topics, 1 comments" }
            default: { "\($0) topics" }
            }
        for n in depths {
            let made = try answer(kind, n)
            let why: String = made.split(separator: ": ").last.map(String.init) ?? ""
            // JSON's own parser says it in its words, some of which the importers pass on.
            let refusals: [String] = [
                "it is nested too deep to be read", LongestChain.reason, "not an OpenNexus JSON document",
            ]
            let kindsOfJSON: [String] = ["share link", "nexus", "paste"]
            let isJSON: Bool = kindsOfJSON.contains(kind) && made.contains("not valid JSON")
            let whole: String = imported(n)
            let isRefused: Bool = refusals.contains(why)
            #expect(made == whole || isRefused || isJSON, "\(kind), \(n) deep: \(made)")
            // JSON's parser reads 512 levels, and an Xmind topic is three.
            if n <= 160 { #expect(made == whole, "\(kind), \(n) deep: \(made)") }
        }
    }

    @Test(arguments: kinds) func eachDepthIsAnswered(_ kind: String) async throws {
        #if os(macOS) && compiler(>=6.3)
        await #expect(processExitsWith: .success) { [kind] in try DeepReaderTests.check(kind) }
        #else
        try Self.check(kind)
        #endif
    }

    /// A share link's outline, as deep as its parser can have read it: two levels of JSON for each topic. The parser
    /// is `CanonicalJSON`'s, before this.
    static func shareLink() throws {
        let n = 250
        var outline: JSONValue = .object(["id": .string("\(n)"), "children": .array([])])
        for i in (1..<n).reversed() { outline = .object(["id": .string("\(i)"), "children": .array([outline])]) }
        var topics: [String: JSONValue] = [:]
        for i in 1...n {
            let text: JSONValue = .string("t\(i)")
            topics["\(i)"] = .object(["text": text])
        }
        let canvas: JSONValue = .object([
            "id": .string("c"), "title": .string(""), "outline": .array([outline]), "topics": .object(topics),
        ])
        let bundle: JSONValue = .object(["format": .string("opennexus-viewer"), "canvases": .array([canvas])])
        let result = SmallStack.run { try ViewerBundleImport.parse(bundle, name: "f").canvases[0].nodes.count }
        #expect(try #require(result, "never ended").get() == n)
    }

    @Test func aShareLinksOutline() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepReaderTests.shareLink() }
        #else
        try Self.shareLink()
        #endif
    }

    // MARK: JSON that only opens

    /// Files whose JSON is `text` alone, each on its own way in.
    static func files(of text: String) -> [(name: String, data: Data)] {
        let topic = "[{\"id\":\"s\",\"rootTopic\":{\"id\":\"1\",\"title\":\"t1\"}}]"
        let style = "<extension provider=\"\(XmindStyle.provider)\"><content><![CDATA[\(text)]]></content></extension>"
        let styled = "<topic id=\"1\"><title>t1</title><extensions>\(style)</extensions></topic>"
        let sheet = "<sheet id=\"s\">\(styled)<extensions>\(style)</extensions></sheet>"
        let outline: String = "<outline text=\"t1\" nexus:comments=\"\(XML.escape(text))\"/>"
        let space: String = "xmlns:nexus=\"https://opennexus.app/ns/opml\""
        let opml: String = "<opml version=\"2.0\" \(space)><body>\(outline)</body></opml>"
        let files: [(name: String, data: Data)] = [
            ("f.json", Data(text.utf8)), ("f.nexus", zip([("manifest.json", text)])),
            ("f.xmind", zip([("content.json", text)])),
            ("comments.xmind", zip([("content.json", topic), ("comments.json", text)])),
            ("style.xmind", zip([("content.xml", "<xmap-content>\(sheet)</xmap-content>")])),
            ("f.opml", Data(opml.utf8)),
        ]
        return files
    }

    /// Foundation's `JSONDecoder` crashes on a text that ends as its 513th level opens. No way in for a file gets one
    /// there: the file is refused in words, or, where the JSON is only beside the topics, read without it.
    static func openBrackets() throws {
        for open in ["[", "{\"a\":"] {
            for n in [512, 513, 514, 100_000] {
                for (name, data) in files(of: String(repeating: open, count: n)) {
                    let made = SmallStack.run { () -> String in
                        do {
                            let im = try Interchange.importFile(name: name, data: data)
                            return "\(im.canvases[0].nodes.count) topics"
                        } catch let error as ImportError { return error.description }
                    }
                    let answer = try #require(made, "\(name) never ended").get()
                    let why: String = n > 512 ? "it is nested too deep to be read" : "content.json is not valid JSON"
                    let expected: String =
                        switch name {
                        case "f.json": "f.json: not an OpenNexus JSON document"
                        case "f.nexus": "f.nexus: manifest.json is not valid JSON."
                        case "f.xmind": "f.xmind: \(why)"
                        default: "1 topics"
                        }
                    #expect(answer == expected, "\(name), \(n) of \(open)")
                }
            }
        }
    }

    @Test func openBracketsAreRefused() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepReaderTests.openBrackets() }
        #else
        try Self.openBrackets()
        #endif
    }

    // MARK: Xmind's JSON, without Foundation's reader

    /// `content.json` is read with a list of what is open. Its values are what `JSONSerialization` makes of it: numbers
    /// that are whole or not, true and false that a number can stand for, and nothing.
    @Test func xmindsValuesAreFoundations() throws {
        let text = """
            {"a":[1,-2,0.5,1700000000000,1e3,true,false,null,"é\\n\\u00e9","",[],{}],"b":{"c":{"d":[[2.25]]}},"":0}
            """
        let data = Data(text.utf8)
        let made: Any = try XmindFormat.read(data)
        let theirs: Any = try JSONSerialization.jsonObject(with: data)
        let written: Data = try JSONSerialization.data(withJSONObject: made, options: [.sortedKeys])
        let expected: Data = try JSONSerialization.data(withJSONObject: theirs, options: [.sortedKeys])
        #expect(written == expected)
        for any in [made, theirs] {
            let list = try #require((any as? [String: Any])?["a"] as? [Any])
            #expect(list.count == 12)
            let whole: [Int?] = list.prefix(5).map { $0 as? Int }
            let numbers: [Double?] = list.prefix(5).map { $0 as? Double }
            let truths: [Bool?] = list[5...6].map { $0 as? Bool }
            let texts: [String?] = list[8...9].map { $0 as? String }
            let empty = list[10] as? [Any]
            let none = list[11] as? [String: Any]
            #expect(whole == [1, -2, nil, 1_700_000_000_000, 1_000])
            #expect(numbers == [1, -2, 0.5, 1_700_000_000_000, 1_000])
            #expect(truths == [true, false])
            #expect(texts == ["é\né", ""])
            #expect(list[7] is NSNull)
            #expect(empty?.isEmpty == true)
            #expect(none?.isEmpty == true)
        }
        #expect(throws: (any Error).self) { try XmindFormat.read(Data("[1 2]".utf8)) }
    }

    /// What a document keeps for Xmind may nest as deep as a document is read, which Foundation can't be given on a
    /// small stack. Over the 64 levels an import keeps it is left out of the export, and the report says so.
    static func keptDeep() throws {
        for (depth, isWritten) in [(60, true), (500, false)] {
            let result = SmallStack.run { () -> (Bool, Bool) in
                var deep: JSONValue = 1
                for _ in 0..<depth { deep = .array([deep]) }
                var c = Canvas(id: "c1", title: "", rootText: "t1")
                let kept: JSONValue = .object(["keys": .object(["other": deep]), "extensions": .array([deep])])
                c.extra[XmindKept.key] = kept
                c.nodes[c.root]?.extra[XmindKept.key] = kept
                let made = XmindWriter.export(DocumentModel(canvases: [c]))
                let json = try Zip.read(made.data)["content.json"] ?? Data()
                let isIn = String(decoding: json, as: UTF8.self).contains("\"other\"")
                return (isIn, made.report.text.contains("nested more than 64 levels"))
            }
            let (isIn, isSaid) = try #require(result, "\(depth) never ended").get()
            #expect(isIn == isWritten && isSaid != isWritten, "\(depth)")
        }
    }

    @Test func whatIsKeptTooDeepIsLeftOut() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepReaderTests.keptDeep() }
        #else
        try Self.keptDeep()
        #endif
    }

    // MARK: MindNode's property lists

    /// A binary list is known by its header: a `<` early in one, here in a title, doesn't make it XML.
    @Test func aBinaryListWithAnAngleBracket() throws {
        let formats: [(PropertyListSerialization.PropertyListFormat, String)] = [(.binary, "<"), (.xml, "a")]
        for (format, title) in formats {
            let list: [String: [[String: String]]] = ["mainNodes": [["title": title]]]
            let data = try PropertyListSerialization.data(fromPropertyList: list, format: format, options: 0)
            try #require(data.prefix(64).contains(UInt8(ascii: "<")))
            var report = ImportReport(source: "", format: "")
            let ic = try MindNodeFormat.parse(files: ["contents.xml": data], name: "f", report: &report)[0]
            #expect(ic.root.text == title)
        }
    }

    /// A task's state is a number, or true and false; folded either.
    @Test func aTasksStateMayBeTrueOrFalse() throws {
        let states: [String] = [
            "<true/>", "<false/>", "<integer>1</integer>", "<integer>0</integer>", "<integer>2</integer>",
        ]
        var topics = ""
        for state in states {
            let task: String = "<key>task</key><dict><key>state</key>\(state)</dict>"
            topics += "<dict><key>title</key><string>t</string>\(task)<key>folded</key>\(state)</dict>"
        }
        let xml: String = "<plist version=\"1.0\"><dict><key>mainNodes</key><array>\(topics)</array></dict></plist>"
        var report = ImportReport(source: "", format: "")
        let ic = try MindNodeFormat.parse(files: ["contents.xml": Data(xml.utf8)], name: "f", report: &report)[0]
        var read: [ITopic] = ic.floating
        read.insert(ic.root, at: 0)
        let todo: [Bool?] = read.map(\.todo)
        let folded: [Bool] = read.map(\.folded)
        #expect(todo == [true, false, true, false, false])
        #expect(folded == [true, false, true, false, false])
        // What was read before, through Foundation. On Linux its true isn't a 1.
        #if os(macOS)
        let list = try PropertyListSerialization.propertyList(from: Data(xml.utf8), format: nil) as? [String: Any]
        let nodes = try #require(list?["mainNodes"] as? [[String: Any]])
        var wasDone: [Bool] = []
        var wasFolded: [Bool] = []
        for node in nodes {
            let task = node["task"] as? [String: Any]
            let state: Int = task?["state"] as? Int ?? 0
            wasDone.append(state == 1)
            wasFolded.append(node["folded"] as? Bool ?? false)
        }
        let isDone: [Bool] = todo.map { $0 == true }
        #expect(wasDone == isDone)
        #expect(wasFolded == folded)
        #endif
    }

    // MARK: Pasted

    /// A chain that goes on in more trees, pasted under a topic of a map that has a floating one: the connections it
    /// had, one to where it is pasted, and no other (OPN-490).
    @Test func aPastedChainAddsNoConnection() throws {
        let n = 450
        var text = "flowchart TD\n"
        for i in 1..<n { text += "a\(i) --> a\(i + 1)\n" }
        let (ic, _) = try #require(Interchange.parsePasted(text))
        var c = Canvas(id: "c1", title: "", rootText: "Map")
        var undo = UndoStack()
        try c.edit("Paste", undo: &undo) { e in
            e.addFloating(at: CanvasPoint(x: 5, y: 5), text: "Aside")
            let host = try e.addChild(of: e.canvas.root, text: "Host")
            let levels: Int = Canvas.maxDepth - e.canvas.depth(of: host) - 1
            let f = CanvasBuilder.fragment(ic, id: "c1", levels: levels)
            let ids: [NodeID] = try e.paste(f, under: host)
            let texts: [String?] = ids.map { e.canvas.nodes[$0]?.text }
            #expect(texts == ["a1", "a255"])
        }
        var made = DeepImportTests.Made()
        made.read(c)
        var expected: [String] = ["Map Host ", "Host a1 "]
        for i in 1..<n { expected.append("a\(i) a\(i + 1) ") }
        #expect(made.connections.sorted() == expected.sorted())
        let places = Set(c.floating.compactMap { c.nodes[$0]?.position })
        #expect(c.floating.count == 2 && places.count == 2)
        #expect(c.validate().isEmpty && c.repair().isEmpty)
    }

    // MARK: Out and in again

    /// A chain that goes on in a second tree, and a branch of another three deep: out as each kind of text and in
    /// again, three times, it is the same topics and the same connections (OPN-491).
    static func trips() throws {
        let n = 300
        var steps = ""
        for i in 1..<n { steps += "a\(i) -->|to \(i + 1)| a\(i + 1)\n" }
        let ends: String = "a254 --> b1 --> b2 --> b3\na3 -.->|see| a280\n"
        let chain: String = "flowchart TD\na1[\"A & B\"]\n\(steps)\(ends)"
        let outline = indented(n)
        let kinds: [(name: String, text: String, write: @Sendable (Canvas) -> String)] = [
            ("f.mmd", chain, { MermaidFormat.export($0) }), ("f.drawio", chain, { DrawIOFormat.export($0) }),
            ("m.mmd", outline, { MermaidFormat.mindmap($0) }), ("f.puml", outline, { PlantUMLFormat.export($0) }),
            ("f.txt", outline, { IndentedText.export($0) }), ("f.md", outline, { MarkdownFormat.export($0) }),
            ("f.opml", outline, { OPMLFormat.export($0) }),
        ]
        for (name, text, write) in kinds {
            let result = SmallStack.run { () -> [DeepImportTests.Made] in
                let first = text == chain ? "f.mmd" : "f.txt"
                var c = try Interchange.importFile(name: first, data: Data(text.utf8)).canvases[0]
                var out: [DeepImportTests.Made] = []
                for trip in 0...3 {
                    var made = DeepImportTests.Made()
                    made.read(c)
                    made.relationships = c.relationships.count
                    made.repairs = c.validate()
                    out.append(made)
                    if trip < 3 { c = try Interchange.importFile(name: name, data: Data(write(c).utf8)).canvases[0] }
                }
                return out
            }
            let trips = try #require(result, "\(name) never ended").get()
            let first = trips[0]
            let count: Int = text == chain ? n + 3 : n
            #expect(first.topics.count == count && first.relationships > 0 && first.repairs.isEmpty)
            for (i, trip) in trips.enumerated().dropFirst() {
                #expect(trip.topics.count == first.topics.count, "\(name), trip \(i)")
                #expect(trip.connections.sorted() == first.connections.sorted(), "\(name), trip \(i)")
                #expect(trip.relationships == first.relationships && trip.repairs.isEmpty, "\(name), trip \(i)")
            }
        }
    }

    private static func indented(_ n: Int) -> String { DeepImportTests.indented(n, "") }

    @Test func aContinuedBranchGoesOutAndComesBack() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { try DeepReaderTests.trips() }
        #else
        try Self.trips()
        #endif
    }

    // MARK: CodeRabbit's review of pull request 146

    /// `n` lists, one in another.
    private static func lists(_ n: Int) -> String {
        String(repeating: "[", count: n) + String(repeating: "]", count: n)
    }

    private static let tooDeep = "Xmind data nested more than 64 levels deep"

    /// What a sheet or a topic holds that isn't known is kept at 64 levels, and at 65 left out, which the report says.
    @Test func aKeptValueAtTheLimit() throws {
        for (depth, isKept) in [(63, true), (64, true), (65, false)] {
            let other: String = Self.lists(depth)
            let topic: String = "{\"id\":\"t\",\"title\":\"T\",\"other\":\(other)}"
            let sheet: String = "[{\"id\":\"s\",\"other\":\(other),\"rootTopic\":\(topic)}]"
            let made = try XmindFormat.parse(Self.zip([("content.json", sheet)]), name: "f.xmind")
            let c = made.canvases[0]
            let onSheet = c.extra[XmindKept.key]?["keys"]?["other"]
            let onTopic = c.nodes[c.root]?.extra[XmindKept.key]?["keys"]?["other"]
            #expect((onSheet != nil) == isKept && (onTopic != nil) == isKept, "\(depth)")
            let left: Int = made.report.skipped.filter { $0.0 == Self.tooDeep }.reduce(0) { $0 + $1.1 }
            #expect(left == (isKept ? 0 : 2), "\(depth)")
        }
    }

    /// An entry of the layer order that nests too deep keeps its place, and the report says what it lost.
    @Test func aLayerOrderTooDeepIsReported() throws {
        for (depth, isKept) in [(63, true), (64, false)] {
            let entry: String = "{\"id\":\"t\",\"z\":1,\"other\":\(Self.lists(depth))}"
            let sheet: String =
                "[{\"id\":\"s\",\"arrangeableLayerOrder\":[\(entry)],\"rootTopic\":{\"id\":\"t\",\"title\":\"T\"}}]"
            let made = try XmindFormat.parse(Self.zip([("content.json", sheet)]), name: "f.xmind")
            let order = try #require(made.canvases[0].extra[XmindKept.key]?["layerOrder"]?.arrayValue)
            #expect(order.count == 1 && (order[0]["item"]?["z"] != nil) == isKept, "\(depth)")
            #expect(made.report.skipped.contains { $0.0 == Self.tooDeep } != isKept, "\(depth)")
        }
    }

    /// XMind 8 keeps its comments and its styles in files of their own. One that is refused doesn't stop the import,
    /// and the report says what is missing; one that isn't there is no loss.
    @Test func aRefusedPartOfAnXMind8FileIsReported() throws {
        let content: String =
            "<xmap-content><sheet id=\"s\"><topic id=\"t\"><title>T</title></topic></sheet></xmap-content>"
        let entity: String = "<!DOCTYPE a [<!ENTITY e \"x\">]><a>&e;</a>"
        let parts: [(String, String)] = [
            ("comments.xml", "Comments in a file that can’t be read"),
            ("styles.xml", "Styles in a file that can’t be read"),
        ]
        for (name, line) in parts {
            for text in [entity, "<a><b></a>"] {
                let made = try XmindFormat.parse(
                    Self.zip([("content.xml", content), (name, text)]), name: "f.xmind")
                #expect(made.canvases[0].nodes.count == 1)
                #expect(made.report.skipped.map(\.0) == [line], "\(name): \(text)")
            }
        }
        let alone = try XmindFormat.parse(Self.zip([("content.xml", content)]), name: "f.xmind")
        #expect(alone.report.skipped.isEmpty)
    }

    /// The oldest form of a property list, however much space is before it.
    @Test func anOldPropertyListAfterMuchSpace() throws {
        for spaces in [0, 63, 64, 500] {
            let list: String = "{ mainNodes = ({ title = Root; nodeID = a; }); }"
            let text: String = String(repeating: " ", count: spaces) + list
            var report = ImportReport(source: "", format: "")
            let ic = try MindNodeFormat.parse(
                files: ["contents.xml": Data(text.utf8)], name: "f", report: &report)[0]
            #expect(ic.root.text == "Root", "\(spaces)")
        }
    }

    /// Put together again, a branch that went on in a tree of its own is where it was among its siblings, before
    /// those that stayed.
    @Test func aContinuedBranchKeepsItsPlace() throws {
        func leaf(_ t: String) -> ITopic { ITopic(t, ref: t) }
        // `x` and `y` have a summary over what is under them, so at this depth each starts a tree.
        let x = ITopic("x", ref: "x", children: [leaf("x1"), leaf("x2")])
        let y = ITopic("y", ref: "y", children: [leaf("y1")])
        var topic = ITopic("t3", ref: "t3", children: [leaf("a"), x, leaf("b"), y, leaf("c")])
        for i in (1...2).reversed() { topic = ITopic("t\(i)", ref: "t\(i)", children: [topic]) }
        var ic = ICanvas(title: "", root: topic)
        ic.summaries = [
            .init(parent: "x", from: "x1", to: "x2", topic: ITopic("over x")),
            .init(parent: "y", from: "y1", to: "y1", topic: ITopic("over y")),
        ]
        var report = ImportReport(source: "", format: "")
        let c = CanvasBuilder.build(ic, id: "c1", levels: 4, report: &report)
        func under(_ c: Canvas) -> [String] {
            let host = c.nodes.values.first { $0.text == "t3" }
            return (host?.children ?? []).compactMap { c.nodes[$0]?.text }
        }
        #expect(under(c) == ["a", "b", "c"] && c.floating.count == 2)
        #expect(under(c.rejoined) == ["a", "x", "b", "y", "c"])
        // The document it is saved in says where, and siblings that have gone since are no trouble.
        let read = try Canvas(json: try CanonicalJSON.parse(CanonicalJSON.data(c.json)), path: "c")
        #expect(under(read.rejoined) == ["a", "x", "b", "y", "c"])
        let host = try #require(read.nodes.first { $0.value.text == "t3" }?.key)
        let left: [(gone: [String], order: [String])] = [
            (["b"], ["a", "x", "y", "c"]), (["a"], ["x", "b", "y", "c"]), (["c"], ["a", "x", "b", "y"]),
            (["a", "b", "c"], ["x", "y"]),
        ]
        for (gone, order) in left {
            var c = read
            var undo = UndoStack()
            for text in gone {
                let id = try #require(c.nodes.first { $0.value.text == text }?.key)
                try c.edit("Delete", undo: &undo) { _ = try $0.delete([id]) }
            }
            #expect(under(c.rejoined) == order, "\(gone)")
        }
        // One added since stays where it was put, and a copy, whose topics have other ids, has the same order.
        var c2 = read
        var undo = UndoStack()
        try c2.edit("Add", undo: &undo) { _ = try $0.addChild(of: host, text: "new") }
        #expect(under(c2.rejoined) == ["a", "x", "b", "y", "c", "new"])
        var other = Canvas(id: "c9", title: "", rootText: "Map")
        let root = other.root
        let f = read.fragment([read.root] + read.floating)
        try other.edit("Paste", undo: &undo) { _ = try $0.paste(f, under: root) }
        for r in other.relationships.filter(\.isContinuation) {
            let to = try #require(r.to.topic)
            other.nodes[root]?.children.removeAll { $0 == to }
            other.nodes[to]?.kind = .floating
            if !other.floating.contains(to) { other.floating.append(to) }
        }
        #expect(under(other.rejoined) == ["a", "x", "b", "y", "c"])
    }

    /// Several topics pasted under one near the last level are under it, as they were before a paste could go on in
    /// more trees, and not left out without a word.
    @Test func severalTopicsPastedAtTheLastLevel() throws {
        let (ic, _) = try #require(Interchange.parsePasted("A\nB"))
        let whole = CanvasBuilder.fragment(ic, id: "c1", levels: .max)
        #expect(whole.nodes[whole.root]?.children.count == 2)
        for depth in [Canvas.maxDepth - 2, Canvas.maxDepth - 1] {
            var c = Canvas(id: "c1", title: "", rootText: "Map")
            var undo = UndoStack()
            var host = c.root
            for i in 1...depth {
                let id = NodeID("h\(i)")
                c.nodes[id] = Node(text: "h\(i)")
                c.nodes[host]?.children = [id]
                host = id
            }
            #expect(c.depth(of: host) == depth)
            let f = CanvasBuilder.fragment(ic, id: "c1", levels: Canvas.maxDepth - depth - 1)
            try c.edit("Paste", undo: &undo) { _ = try $0.paste(f, under: host) }
            let made: [String] = (c.nodes[host]?.children ?? []).compactMap { c.nodes[$0]?.text }
            #expect(made == ["A", "B"] && c.floating.isEmpty && c.validate().isEmpty, "\(depth)")
            // A paste doesn't refuse a level too many, as adding a topic does; opening the document floats those.
            #expect(c.repair().isEmpty == (depth == Canvas.maxDepth - 2), "\(depth)")
        }
    }

    /// What only floats in a fragment is pasted too.
    @Test func aFragmentThatOnlyFloatsIsPasted() throws {
        var f = Canvas(id: "c2", title: "", rootText: "")
        f.nodes["x"] = Node(text: "X", kind: .floating)
        f.floating = ["x"]
        var c = Canvas(id: "c1", title: "", rootText: "Map")
        var undo = UndoStack()
        let root = c.root
        let host: NodeID = try c.edit("Add", undo: &undo) { e in
            let host = try e.addChild(of: root, text: "Host")
            _ = try e.addChild(of: host, text: "Under")
            e.update(host) { $0.folded = true }
            return host
        }
        let ids: [NodeID] = try c.edit("Paste", undo: &undo) { try $0.paste(f, under: host) }
        #expect(ids.count == 1 && c.floating == ids && c.nodes[ids[0]]?.text == "X")
        #expect(c.nodes[host]?.folded == true, "nothing went under it")
        #expect(c.validate().isEmpty)
    }
}
