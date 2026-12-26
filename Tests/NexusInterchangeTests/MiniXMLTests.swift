import Foundation
import Testing

@testable import NexusFormat
@testable import NexusInterchange

/// The importers read XML with `MiniXML`; these check it reads every
/// XML the importers see exactly as Foundation's tree does (M47a).
@Suite struct MiniXMLTests {
    /// Every XML document among the fixtures, loose or inside a package, the Xmind corpus's
    /// included (`xmind-corpus/…`).
    static func documents() throws -> [(String, Data)] {
        var out: [(String, Data)] = []
        let folder = testDir.appending(path: "Fixtures")
        for name in try FileManager.default.subpathsOfDirectory(atPath: folder.path()).sorted() {
            var isFolder: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: folder.appending(path: name).path(), isDirectory: &isFolder)
            if isFolder.boolValue { continue }
            let data = try Data(contentsOf: folder.appending(path: name))
            if let files = try? Zip.read(data) {
                for (path, d) in files.sorted(by: { $0.key < $1.key }) where path.hasSuffix(".xml") {
                    out.append(("\(name)/\(path)", d))
                }
            } else if data.prefix(64).contains(UInt8(ascii: "<")),
                name.hasSuffix(".opml") || name.hasSuffix(".mm")
                    || name.hasSuffix(".drawio")
            {
                out.append((name, data))
            }
        }
        // A drawio page compressed inside the file, and namespaced OPML extensions.
        out.append(
            (
                "namespaces",
                Data(
                    """
                    <opml version="2.0" xmlns:nexus="https://opennexus.app/ns/opml"><body>\
                    <outline text="A &amp; B" nexus:id="n1" nexus:note="x &lt; y"><outline text="C"/></outline>\
                    </body></opml>
                    """.utf8)
            ))
        out.append(("cdata", Data("<a>one <b>two</b><![CDATA[ <three> ]]> four<br/>five</a>".utf8)))
        return out
    }

    func same(_ f: XMLElement, _ m: MiniXMLElement, _ path: String) {
        #expect(f.name == m.name, "\(path) name")
        #expect(f.localName == m.localName, "\(path) localName")
        #expect(
            f.stringValue == m.stringValue,
            "\(path) stringValue \(String(reflecting: f.stringValue?.prefix(60))) vs \(String(reflecting: m.stringValue?.prefix(60)))"
        )
        #expect(DrawIOFormat.plain(f.xmlString) == DrawIOFormat.plain(m.xmlString), "\(path) plain text")
        let fa = (f.attributes ?? []).map { "\($0.name ?? "")=\($0.stringValue ?? "")" }.sorted()
        let ma = (m.attributes ?? []).map { "\($0.name ?? "")=\($0.stringValue ?? "")" }.sorted()
        #expect(fa == ma, "\(path) attributes")
        for a in f.attributes ?? [] {
            let local = a.localName ?? ""
            #expect(m.attribute(forName: a.name ?? "")?.stringValue == a.stringValue, "\(path) @\(a.name ?? "")")
            #expect(
                m.attribute(forLocalName: local, uri: a.uri)?.stringValue
                    == f.attribute(forLocalName: local, uri: a.uri)?.stringValue,
                "\(path) @{\(a.uri ?? "")}\(local)")
        }
        let fk = (f.children ?? []).compactMap { $0 as? XMLElement }
        let mk = (m.children ?? []).compactMap { $0 as? MiniXMLElement }
        #expect(fk.count == mk.count, "\(path) children")
        for (i, (a, b)) in zip(fk, mk).enumerated() { same(a, b, "\(path)/\(i):\(a.name ?? "")") }
    }

    @Test func readsEveryFixtureAsFoundationDoes() throws {
        let docs = try Self.documents()
        #expect(docs.count >= 8)
        for (name, data) in docs {
            let f = try? XMLDocument(data: data, options: [.nodePreserveWhitespace]).rootElement()
            let m = MiniXML.parse(data)
            if f == nil, m == nil { continue }
            guard let f, let m else {
                Issue.record("\(name): Foundation \(f != nil), MiniXML \(m != nil)")
                continue
            }
            same(f, m, name)
        }
    }

    /// What the Mac's reader knew that no fixture shows (D920): each is read as Foundation reads it.
    static let cases: [(name: String, data: Data)] = {
        func text(_ s: String) -> Data { Data(s.utf8) }
        func utf16(_ s: String, bigEndian: Bool, mark: Bool) -> Data {
            let units = (mark ? [0xFEFF] : []) + Array(s.utf16)
            return Data(
                units.flatMap { u in
                    let (high, low) = (UInt8(u >> 8), UInt8(u & 255))
                    return bigEndian ? [high, low] : [low, high]
                })
        }
        let wide = "<a t=\"é\">日本 é<b>x</b></a>"
        let latin =
            text("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><a t=\"") + Data([0xE9]) + text("\">")
            + Data([0xE9, 0x20, 0xFC]) + text("</a>")
        let declared = "<?xml version=\"1.0\" encoding=\"UTF-16\"?>" + wide
        return [
            (
                "predefined entities",
                text("<a t=\"&lt;&gt;&amp;&quot;&apos;\">&lt;b&gt; &amp;&quot;&apos;<c>&amp;amp;</c></a>")
            ),
            ("numeric entities", text("<a t=\"&#65;&#x1F600;&#10;x\">&#65;&#x42;&#x1F600; &#60;b&#62;</a>")),
            ("a type without entities", text("<!DOCTYPE a [<!ELEMENT a ANY>]><a>x &amp; y</a>")),
            (
                "an entity never used",
                text("<!DOCTYPE a [<!ENTITY e \"x\">]><a>y<!-- &e; --><![CDATA[&e;]]></a>")
            ),
            ("UTF-8 with a mark", Data([0xEF, 0xBB, 0xBF]) + text(wide)),
            ("UTF-16 LE with a mark", utf16(wide, bigEndian: false, mark: true)),
            ("UTF-16 BE with a mark", utf16(declared, bigEndian: true, mark: true)),
            ("UTF-16 LE without", utf16(declared, bigEndian: false, mark: false)),
            ("UTF-16 BE without", utf16(declared, bigEndian: true, mark: false)),
            ("Latin-1", latin),
            ("CDATA", text("<a>x<![CDATA[<b>&amp;]]>y<b><![CDATA[z]]></b></a>")),
            ("blank CDATA", text("<a>x<![CDATA[]]><b><![CDATA[ ]]></b></a>")),
            (
                "comments",
                text("<!--c--><a>x<!--y-->x<b><!--only--></b></a><!--d-->")
            ),
            (
                "instructions",
                text("<?p q?><a>x<?z w?>x<b><?z?></b></a><?d?>")
            ),
            (
                "prefixes",
                text(
                    "<p:a xmlns:p=\"u:p\" xmlns=\"u:d\" p:t=\"1\" t=\"2\"><b p:t=\"3\"/>"
                        + "<q:c xmlns:q=\"u:q\" q:t=\"4\"/></p:a>")
            ),
        ]
    }()

    @Test(arguments: cases.map(\.name)) func readsAsFoundationDoes(_ name: String) throws {
        let data = try #require(Self.cases.first { $0.name == name }).data
        let f = try? XMLDocument(data: data, options: [.nodePreserveWhitespace]).rootElement()
        let m = MiniXML.parse(data)
        #expect((f == nil) == (m == nil), "\(name): Foundation \(f != nil), MiniXML \(m != nil)")
        if let f, let m { same(f, m, name) }
    }

    /// A text a file names itself, used in an element's text or an attribute, is refused by its name and never left
    /// out: a parser under this can leave it out of an element's text and say nothing.
    @Test func anEntityOfTheFilesOwnIsRefused() {
        let type = "<!DOCTYPE opml [<!ENTITY co \"Acme &#38; <b>Sons</b>\"><!-- ]> --><!ENTITY q ']>'>]>"
        for (body, name) in [
            ("<outline text=\"&co;\"/>", "co"), ("<outline text=\"a\">x &co; y</outline>", "co"), ("&nbsp;", "nbsp"),
        ] {
            let text = "<?xml version=\"1.0\"?>\(type)<opml><body>&amp;&#65;\(body)</body></opml>"
            let wide = Data([0xFF, 0xFE] + text.utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] })
            for data in [Data(text.utf8), wide] {
                #expect(MiniXML.parse(data) == nil)
                #expect(throws: ImportError.invalid("f", "it uses “&\(name);”, a text of its own, which isn’t read")) {
                    try XML.parse(data, name: "f")
                }
            }
        }
        // Each is ten of the one before, and none is written out.
        let bomb = (1...12).map {
            "<!ENTITY e\($0) \"" + String(repeating: "&e\($0 - 1);", count: 10) + "\">"
        }.joined()
        let text = "<!DOCTYPE a [<!ENTITY e0 \"ha\">\(bomb)]><a>&e12;</a>"
        #expect(throws: ImportError.invalid("f", "it uses “&e12;”, a text of its own, which isn’t read")) {
            try XML.parse(Data(text.utf8), name: "f")
        }
    }

    // MARK: Where the document type is looked for

    /// Files that hold a web page's text, document type and all, in a note.
    static func withAPage(_ type: String = "", in kind: String) -> (name: String, data: Data) {
        let page = "<![CDATA[<!DOCTYPE html><p>Bread&nbsp;and &copy; butter</p>]]>"
        switch kind {
        case "opml":
            let topic = "<outline text=\"t1\">\(page)</outline>"
            return ("f.opml", Data("\(type)<opml version=\"2.0\"><body>\(topic)</body></opml>".utf8))
        case "freemind":
            let note = "<richcontent TYPE=\"NOTE\">\(page)</richcontent>"
            return ("f.mm", Data("\(type)<map version=\"1.0.1\"><node TEXT=\"t1\">\(note)</node></map>".utf8))
        case "xmind 8":
            let topic = "<topic id=\"1\"><title>t1</title><notes><plain>\(page)</plain></notes></topic>"
            var z = ZipWriter()
            z.add("content.xml", "\(type)<xmap-content><sheet id=\"s\">\(topic)</sheet></xmap-content>")
            return ("f.xmind", z.finish())
        default:
            let cell = "<mxCell id=\"a\" vertex=\"1\" value=\"t1\">\(page)</mxCell>"
            return ("f.drawio", Data("\(type)<mxGraphModel><root>\(cell)</root></mxGraphModel>".utf8))
        }
    }

    /// Only what comes before the root element can be the file's document type. One in a note is text, and the file is
    /// read; with a type of its own and an entity of that, it is refused as before (D923).
    @Test(arguments: ["opml", "freemind", "xmind 8", "draw.io"]) func aPageInANoteIsText(_ kind: String) throws {
        for type in ["", "<!-- <!DOCTYPE a> -->", "<!DOCTYPE a [<!ENTITY e \"x\">]>"] {
            let (name, data) = Self.withAPage(type, in: kind)
            let c = try Interchange.importFile(name: name, data: data).canvases[0]
            #expect(c.nodes.values.contains { $0.text == "t1" }, "\(kind)")
            if kind == "freemind" || kind == "xmind 8" {
                let note = c.nodes.values.compactMap(\.note?.text).joined()
                #expect(note.contains("Bread") && note.contains("butter"), "\(kind): \(note)")
            }
        }
        let own = "<!DOCTYPE a [<!ENTITY nbsp \"x\">]>"
        let (name, data) = Self.withAPage(own, in: kind)
        let swap = { (d: Data) in
            Data(String(decoding: d, as: UTF8.self).replacingOccurrences(of: "<![CDATA[", with: "&nbsp;<![CDATA[").utf8)
        }
        var used = data
        if kind == "xmind 8" {
            var z = ZipWriter()
            z.add("content.xml", String(decoding: swap(try #require(try Zip.read(data)["content.xml"])), as: UTF8.self))
            used = z.finish()
        } else {
            used = swap(data)
        }
        let why = "it uses “&nbsp;”, a text of its own, which isn’t read"
        #expect(throws: ImportError.invalid(name, why)) { try Interchange.importFile(name: name, data: used) }
    }

    /// What stands before the document type, or in a comment, doesn't hide an entity of the file's own, however long
    /// its name is.
    @Test func nothingHidesAnEntityOfTheFilesOwn() {
        let long = String(repeating: "n", count: 200)
        let type = "<!DOCTYPE a [<!ENTITY co \"Acme\"><!ENTITY \(long) \"Acme\">]>"
        for (before, inside, name) in [
            ("<!-- <!DOCTYPE \" -->", "", "co"), ("<?p <!DOCTYPE \" ?>", "", "co"),
            ("<!--> <!DOCTYPE \" -->", "", "co"),
            ("<?xml version=\"1.0\"?>\n<!--'-->\n", "", "co"), ("", "<!--><![CDATA[-->", "co"), ("", "", long),
        ] {
            let text = "\(before)\(type)<a>x \(inside)&\(name); y</a>"
            let shown = name == long ? String(repeating: "n", count: 40) + "…" : name
            for data in [Data(text.utf8), Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8)] {
                #expect(
                    throws: ImportError.invalid("f", "it uses “&\(shown);”, a text of its own, which isn’t read"),
                    "\(text.prefix(60))"
                ) { try XML.parse(data, name: "f") }
            }
        }
        // The same without one, read.
        #expect(MiniXML.parse(Data("<!-- <!DOCTYPE \" -->\(type)<a>x <!--><![CDATA[&co;-->y</a>".utf8)) != nil)
    }

    /// In UTF-7, UTF-32 or EBCDIC an entity can't be seen in the bytes, and its text was left out: such a file is
    /// refused in words.
    @Test func anEncodingThatHidesAnEntityIsRefused() {
        let type = "<!DOCTYPE a [<!ENTITY co \"Acme\">]>"
        let seven = "<?xml version=\"1.0\" encoding=\"utf-7\"?>"
        func wide(_ s: String, bigEndian: Bool) -> Data {
            Data(s.utf8.flatMap { bigEndian ? [0, 0, 0, $0] : [$0, 0, 0, 0] })
        }
        // `<a>` and so on in EBCDIC, which XML's readers know by its first bytes.
        let ebcdic = Data([0x4C, 0x6F, 0xA7, 0x94, 0x93, 0x40]) + Data([0x6F, 0x6E, 0x4C, 0x81, 0x61, 0x6E])
        for data in [
            Data("\(seven)\(type)<a>x +ACY-co; y</a>".utf8), Data("\(seven)<a>+AOk-</a>".utf8),
            wide("\(type)<a>x &co; y</a>", bigEndian: false), wide("\(type)<a>x &co; y</a>", bigEndian: true), ebcdic,
        ] {
            // Not every system's reader knows every one of these: then it isn't well-formed.
            let refusals = ["its text is in an encoding that isn’t read", "not well-formed XML"].map {
                ImportError.invalid("f", $0)
            }
            do {
                let root = try XML.parse(data, name: "f")
                Issue.record("read as \(root.xmlString)")
            } catch {
                #expect(refusals.contains { $0 == error as? ImportError }, "\(error)")
            }
        }
    }

    @Test func rejectsWhatFoundationRejects() {
        for bad in ["<a><b></a>", "", "not xml", "<a x=\"1\" x=\"2\"/>"] {
            let data = Data(bad.utf8)
            #expect((try? XMLDocument(data: data, options: [])) == nil, "\(bad)")
            #expect(MiniXML.parse(data) == nil, "\(bad)")
        }
    }
}
