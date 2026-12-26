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

    static func text(_ s: String) -> Data { Data(s.utf8) }

    static func bytes(_ bytes: [UInt8]) -> Data { Data(bytes) }

    static func joined(_ parts: Data...) -> Data {
        var out = Data()
        for part in parts { out.append(part) }
        return out
    }

    /// A text in UTF-16.
    static func utf16(_ s: String, bigEndian: Bool = false, mark: Bool = true) -> Data {
        var units: [UInt16] = Array(s.utf16)
        if mark { units.insert(0xFEFF, at: 0) }
        var out: [UInt8] = []
        for unit in units {
            let high = UInt8(truncatingIfNeeded: unit >> 8)
            let low = UInt8(truncatingIfNeeded: unit)
            out.append(bigEndian ? high : low)
            out.append(bigEndian ? low : high)
        }
        return Data(out)
    }

    /// A text of ASCII's characters in UTF-32, without a mark.
    static func utf32(_ s: String, bigEndian: Bool) -> Data {
        let zeros: [UInt8] = [0, 0, 0]
        var out: [UInt8] = []
        for byte in s.utf8 {
            if bigEndian { out += zeros }
            out.append(byte)
            if !bigEndian { out += zeros }
        }
        return Data(out)
    }

    /// What the Mac's reader knew that no fixture shows (D920): each is read as Foundation reads it.
    static let cases: [(name: String, data: Data)] = {
        let wide = "<a t=\"é\">日本 é<b>x</b></a>"
        let latin: Data = joined(
            text("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><a t=\""), bytes([0xE9]), text("\">"),
            bytes([0xE9, 0x20, 0xFC]), text("</a>"))
        let declared: String = "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\(wide)"
        let marked: Data = joined(bytes([0xEF, 0xBB, 0xBF]), text(wide))
        let prefixes: String = """
            <p:a xmlns:p="u:p" xmlns="u:d" p:t="1" t="2"><b p:t="3"/><q:c xmlns:q="u:q" q:t="4"/></p:a>
            """
        let all: [(name: String, data: Data)] = [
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
            ("UTF-8 with a mark", marked),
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
            ("prefixes", text(prefixes)),
        ]
        return all
    }()

    @Test(arguments: cases.map(\.name)) func readsAsFoundationDoes(_ name: String) throws {
        let data = try #require(Self.cases.first { $0.name == name }).data
        let f = try? XMLDocument(data: data, options: [.nodePreserveWhitespace]).rootElement()
        let m = MiniXML.parse(data)
        #expect((f == nil) == (m == nil), "\(name): Foundation \(f != nil), MiniXML \(m != nil)")
        if let f, let m { same(f, m, name) }
    }

    /// An instruction's text counts in the text of what it is in, as a comment's does and as it did in the Mac's readers
    /// before this one.
    @Test func anInstructionsTextCounts() throws {
        let root = try #require(MiniXML.parse(Self.text("<?p q?><a>x<?z w v?>y<b><?z  ?></b></a>")))
        #expect(root.stringValue == "xw vy")
        #expect(root.xmlString == "<a>x<?z w v?>y<b><?z?></b></a>")
        #expect(root.kids("b").first?.stringValue == "")
        // A topic's title with one in it.
        let title: String = "<topic id=\"1\"><title>One<?z w?></title></topic>"
        var z = ZipWriter()
        z.add("content.xml", "<xmap-content><sheet id=\"s\">\(title)</sheet></xmap-content>")
        let c = try Interchange.importFile(name: "f.xmind", data: z.finish()).canvases[0]
        #expect(c.nodes[c.root]?.text == "Onew")
    }

    /// A text a file names itself, used in an element's text or an attribute, is refused by its name and never left
    /// out: a parser under this can leave it out of an element's text and say nothing.
    @Test func anEntityOfTheFilesOwnIsRefused() {
        let type = "<!DOCTYPE opml [<!ENTITY co \"Acme &#38; <b>Sons</b>\"><!-- ]> --><!ENTITY q ']>'>]>"
        let bodies: [(String, String)] = [
            ("<outline text=\"&co;\"/>", "co"), ("<outline text=\"a\">x &co; y</outline>", "co"), ("&nbsp;", "nbsp"),
        ]
        for (body, name) in bodies {
            let text: String = "<?xml version=\"1.0\"?>\(type)<opml><body>&amp;&#65;\(body)</body></opml>"
            let files: [Data] = [Self.text(text), Self.utf16(text)]
            let refusal = ImportError.invalid("f", "it uses “&\(name);”, a text of its own, which isn’t read")
            for data in files {
                #expect(MiniXML.parse(data) == nil)
                #expect(throws: refusal) { try XML.parse(data, name: "f") }
            }
        }
        // Each is ten of the one before, and none is written out.
        var bomb = ""
        for i in 1...12 {
            let ten = String(repeating: "&e\(i - 1);", count: 10)
            bomb += "<!ENTITY e\(i) \"\(ten)\">"
        }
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
        let cases: [(String, String, String)] = [
            ("<!-- <!DOCTYPE \" -->", "", "co"), ("<?p <!DOCTYPE \" ?>", "", "co"),
            ("<!--> <!DOCTYPE \" -->", "", "co"),
            ("<?xml version=\"1.0\"?>\n<!--'-->\n", "", "co"), ("", "<!--><![CDATA[-->", "co"), ("", "", long),
        ]
        let shortened: String = String(repeating: "n", count: 40) + "…"
        for (before, inside, name) in cases {
            let text: String = "\(before)\(type)<a>x \(inside)&\(name); y</a>"
            let shown: String = name == long ? shortened : name
            let files: [Data] = [Self.text(text), Self.joined(Self.bytes([0xEF, 0xBB, 0xBF]), Self.text(text))]
            let refusal = ImportError.invalid("f", "it uses “&\(shown);”, a text of its own, which isn’t read")
            let start = String(text.prefix(60))
            for data in files {
                #expect(throws: refusal, "\(start)") { try XML.parse(data, name: "f") }
            }
        }
        // The same without one, read.
        let plain: String = "<!-- <!DOCTYPE \" -->\(type)<a>x <!--><![CDATA[&co;-->y</a>"
        #expect(MiniXML.parse(Self.text(plain)) != nil)
    }

    /// In UTF-7, UTF-32 or EBCDIC an entity can't be seen in the bytes, and its text was left out: such a file is
    /// refused in words.
    @Test func anEncodingThatHidesAnEntityIsRefused() {
        let type = "<!DOCTYPE a [<!ENTITY co \"Acme\">]>"
        let seven = "<?xml version=\"1.0\" encoding=\"utf-7\"?>"
        // `<a>` and so on in EBCDIC, which XML's readers know by its first bytes.
        let ebcdic: Data = Self.bytes([0x4C, 0x6F, 0xA7, 0x94, 0x93, 0x40, 0x6F, 0x6E, 0x4C, 0x81, 0x61, 0x6E])
        let wide: String = "\(type)<a>x &co; y</a>"
        let files: [Data] = [
            Self.text("\(seven)\(type)<a>x +ACY-co; y</a>"),
            Self.text("\(seven)<a>+AOk-</a>"),
            Self.utf32(wide, bigEndian: false),
            Self.utf32(wide, bigEndian: true),
            ebcdic,
        ]
        // Not every system's reader knows every one of these: then it isn't well-formed.
        let refusals: [ImportError] = [
            .invalid("f", "its text is in an encoding that isn’t read"), .invalid("f", "not well-formed XML"),
        ]
        for data in files {
            do {
                let root = try XML.parse(data, name: "f")
                Issue.record("read as \(root.xmlString)")
            } catch {
                #expect(refusals.contains { $0 == error as? ImportError }, "\(error)")
            }
        }
    }

    // MARK: Encodings (D928)

    /// A file that says it is in `encoding`: `<a>`, then these bytes, then `</a>`.
    static func file(_ encoding: String, _ bytes: [UInt8], before: String = "") -> Data {
        let start: String = "<?xml version=\"1.0\" encoding=\"\(encoding)\"?>\(before)<a>"
        return joined(text(start), Data(bytes), text("</a>"))
    }

    /// How a file that uses its own `&co;` is refused.
    static let usesCo = ImportError.invalid("f", "it uses “&co;”, a text of its own, which isn’t read")

    /// Names of encodings that write ASCII's characters as ASCII does, and a text in each.
    static let names: [(name: String, bytes: [UInt8], text: String)] = [
        ("ISO_8859-1", [0xE9], "é"), ("iso8859-1", [0xE9], "é"), ("cp932", [0x93, 0xFA, 0x96, 0x7B], "日本"),
        ("MS932", [0x93, 0xFA, 0x96, 0x7B], "日本"), ("cp949", [0xC7, 0xD1], "한"), ("CP936", [0xD6, 0xD0], "中"),
        ("CP950", [0xA4, 0xA4], "中"), ("EUCJP", [0xC6, 0xFC, 0xCB, 0xDC], "日本"), ("CP437", [0x82], "é"),
        ("CP850", [0x82], "é"), ("CP852", [0x82], "é"), ("CP866", [0x8F], "П"),
    ]

    /// Each is read under the name it is given, and a file in it with an entity of its own is refused still (D923).
    @Test(arguments: names.map(\.name)) func anEncodingIsReadUnderAnyName(_ name: String) throws {
        let (_, bytes, text) = try #require(Self.names.first { $0.name == name })
        let data = Self.file(name, bytes)
        // Which names there are is the system's to say. One it doesn't know isn't refused for its encoding.
        guard XMLParser(data: data).parse() else {
            print("ENCODING NOT KNOWN HERE \(name)")
            #expect(throws: ImportError.invalid("f", "not well-formed XML")) { try XML.parse(data, name: "f") }
            return
        }
        #expect(try XML.parse(data, name: "f").stringValue == text)
        let used: [UInt8] = bytes + [UInt8]("&co;".utf8)
        let own: Data = Self.file(name, used, before: "<!DOCTYPE a [<!ENTITY co \"Acme\">]>")
        #expect(throws: Self.usesCo) { try XML.parse(own, name: "f") }
    }

    /// UCS-2, and what calls itself Unicode, is read as UTF-16, whichever way its bytes go and with or without a mark.
    @Test(arguments: ["UCS-2", "ISO-10646-UCS-2", "UNICODE"]) func ucs2IsReadAsUTF16(_ name: String) throws {
        let start: String = "<?xml version=\"1.0\" encoding=\"\(name)\"?>"
        let plain: String = "\(start)<a t=\"é\">日本</a>"
        let using: String = "\(start)<!DOCTYPE a [<!ENTITY co \"Acme\">]><a>&co;</a>"
        for bigEndian in [false, true] {
            for mark in [false, true] {
                let data: Data = Self.utf16(plain, bigEndian: bigEndian, mark: mark)
                let root = try XML.parse(data, name: "f")
                let attribute: String? = root.attribute(forName: "t")?.stringValue
                #expect(root.stringValue == "日本" && attribute == "é")
                let own: Data = Self.utf16(using, bigEndian: bigEndian, mark: mark)
                #expect(throws: Self.usesCo) { try XML.parse(own, name: "f") }
            }
        }
    }

    /// Some apps end a file with a zero. Nothing hides behind it; a zero anywhere else isn't XML.
    @Test func zerosAtTheEndAreAllowed() throws {
        let files: [Data] = [
            Self.text("<a>é</a>"), Self.text("<a>é</a>\n"), Self.file("ISO-8859-1", [0xE9]), Self.utf16("<a>é</a>"),
        ]
        for data in files {
            for zeros in 1...3 {
                let ended: Data = Self.joined(data, Data(count: zeros))
                let read: String? = try XML.parse(ended, name: "f").stringValue
                #expect(read == "é", "\(zeros)")
            }
        }
        let zero: Data = Self.bytes([0])
        let own: Data = Self.joined(Self.text("<!DOCTYPE a [<!ENTITY co \"Acme\">]><a>&co;</a>"), zero)
        #expect(throws: Self.usesCo) { try XML.parse(own, name: "f") }
        let inside: Data = Self.joined(Self.text("<a>x"), zero, Self.text("</a>"))
        #expect(MiniXML.parse(inside) == nil)
    }

    /// The four in which an entity's bytes needn't be its characters' are refused, under any name, in the words for it.
    @Test func onlyTheFourThatHideAnEntityAreRefused() {
        let japanese: [UInt8] = [0x1B, 0x24, 0x42, 0x24, 0x22, 0x1B, 0x28, 0x42]
        let korean: [UInt8] = [0x1B, 0x24, 0x29, 0x43, 0x0E, 0x30, 0x21, 0x0F]
        // In EBCDIC from its declaration's end on: `<a>x</a>`.
        let ebcdic: Data = Self.bytes([0x4C, 0x81, 0x6E, 0xA7, 0x4C, 0x61, 0x81, 0x6E])
        let x: [UInt8] = [0x78]
        let seven: [UInt8] = [UInt8]("+AOk-".utf8)
        let files: [Data] = [
            Self.file("UTF-7", seven),
            Self.file("utf-7", x),
            Self.file("ISO-2022-JP", japanese),
            Self.file("iso-2022-jp", x),
            Self.file("csISO2022JP", japanese),
            Self.file("ISO-2022-KR", korean),
            Self.joined(Self.text("<?xml version=\"1.0\" encoding=\"IBM037\"?>"), ebcdic),
            Self.utf32("<a>x</a>", bigEndian: true),
            Self.utf32("<a>x</a>", bigEndian: false),
        ]
        for (i, data) in files.enumerated() {
            // Where the system's parser doesn't read it at all, it isn't well-formed.
            let isKnown = XMLParser(data: data).parse()
            let why = isKnown ? "its text is in an encoding that isn’t read" : "not well-formed XML"
            #expect(throws: ImportError.invalid("f", why), "\(i)") { try XML.parse(data, name: "f") }
        }
    }

    /// In Shift JIS and its like a bracket's byte can be the second half of a character (`ゾ` is 83 5D), which isn't
    /// the end of the document type's list, nor of a CDATA section, so it doesn't hide an entity behind it.
    @Test(arguments: ["Shift_JIS", "cp932"]) func halfACharacterDoesntHideAnEntity(_ name: String) throws {
        let zo: Data = Self.bytes([0x83, 0x5D])
        let start: Data = Self.text("<?xml version=\"1.0\" encoding=\"\(name)\"?><!DOCTYPE a [")
        let entity = "<!ENTITY co \"Acme\">]>"
        let hidden: [Data] = [
            Self.joined(
                start, Self.text("<!ATTLIST "), zo, Self.text("><!ENTITY x \"<![CDATA[\">\(entity)<a>A &co; B</a>")),
            Self.joined(start, Self.text("\(entity)<a><![CDATA["), zo, Self.text("]><!--]]>A &co; B</a>")),
        ]
        for data in hidden {
            let isKnown = XMLParser(data: data).parse()
            let why = isKnown ? "it uses “&co;”, a text of its own, which isn’t read" : nil
            do {
                let root = try XML.parse(data, name: "f")
                Issue.record("read as \(root.xmlString)")
            } catch {
                if let why { #expect(error as? ImportError == .invalid("f", why)) }
            }
        }
        // The same characters where nothing is hidden.
        let plain: Data = Self.joined(start, Self.text("\(entity)<a>"), zo, Self.text("<![CDATA[]]>]</a>"))
        if XMLParser(data: plain).parse() { #expect(try XML.parse(plain, name: "f").stringValue == "ゾ]") }
    }

    /// In Johab `<`, `>` and `?` can be the second half of a character too (D9 with 3C, 3E or 3F after it), so what looks
    /// like a comment's start, or an instruction's end, may be neither.
    @Test(arguments: ["JOHAB", "CP1361", "MSCP1361"]) func aMarkCanBeHalfACharacter(_ name: String) throws {
        let half: Data = Self.bytes([0xD9])
        let start: Data = Self.text("<?xml version=\"1.0\" encoding=\"\(name)\"?>")
        let type: Data = Self.text("<!DOCTYPE a [<!ENTITY co \"Acme\">]>")
        let hidden: [Data] = [
            Self.joined(start, type, Self.text("<a>"), half, Self.text("<!-- &co; --></a>")),
            Self.joined(start, type, Self.text("<a>"), half, Self.text("<![CDATA[ &co; ]] ></a>")),
            Self.joined(start, type, Self.text("<a>"), half, Self.text("<?p &co; ?></a>")),
            Self.joined(start, Self.text("<?p "), half, Self.text("?>x ?>"), type, Self.text("<a>&co;</a>")),
            Self.joined(start, Self.text("<?p "), half, Self.text("?><!-- ?>"), type, Self.text("<a>&co;<!-- --></a>")),
        ]
        for (i, data) in hidden.enumerated() {
            // Where the system doesn't know the name, or doesn't have the character, it may only not be well-formed.
            let isKnown: Bool = XMLParser(data: data).parse()
            var refusals: [ImportError] = [Self.usesCo]
            if !isKnown { refusals.append(.invalid("f", "not well-formed XML")) }
            do {
                let root = try XML.parse(data, name: "f")
                Issue.record("\(i) read as \(root.xmlString)")
            } catch {
                #expect(refusals.contains { $0 == error as? ImportError }, "\(i): \(error)")
            }
        }
        // The same characters in a file that has no entity of its own to hide are read.
        let plain: Data = Self.joined(start, type, Self.text("<a>x"), half, Self.text("<y</a>"))
        if XMLParser(data: plain).parse() {
            let read: String? = try XML.parse(plain, name: "f").stringValue
            #expect(read?.hasPrefix("x") == true && read?.hasSuffix("y") == true && read?.count == 3)
        }
    }

    /// Where a name stands for Java's or C's way to write any character, `\u0026` is an `&` that isn't in the bytes: such
    /// a file isn't read. A system that doesn't know the name says it isn't well-formed.
    @Test(arguments: ["JAVA", "C99"]) func anEscapeDoesntHideAnEntity(_ name: String) {
        let type: String = "<!DOCTYPE a [<!ENTITY co \"Acme\">]>"
        let data: Data = Self.file(name, [UInt8]("x \\u0026co; y".utf8), before: type)
        do {
            // Read, the escape is only what it looks like.
            let read: String? = try XML.parse(data, name: "f").stringValue
            #expect(read == "x \\u0026co; y")
        } catch {
            let refusals: [ImportError] = [
                .invalid("f", "its text is in an encoding that isn’t read"), .invalid("f", "not well-formed XML"),
            ]
            #expect(refusals.contains { $0 == error as? ImportError }, "\(error)")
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
