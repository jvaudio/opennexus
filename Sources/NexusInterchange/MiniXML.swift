import Foundation

/// The part of Foundation's XML tree (`XMLDocument`, `XMLElement`) the importers use,
/// built with `XMLParser`. iOS has no such tree, and on the Mac letting go of one calls itself
/// for each level, which crashed a deep file (OPN-482), so both use this one. `MiniXMLTests`
/// checks it reads every fixture the way Foundation's does.
///
/// Nothing here calls itself for each level of a file.
///
/// Like Foundation's, it hides text that is only whitespace from `children` and
/// `stringValue` (but writes it in `xmlString`), and counts comments and instructions in
/// `stringValue`: what the Mac's importers were given before they read with this. Unlike
/// it, attributes come in name order (the parser reports them unordered) and what stands
/// outside the root element is dropped.
public class MiniXMLNode {
    /// The qualified name (`prefix:local`); nil for text.
    public var name: String?
    public var localName: String?
    /// For attributes: the namespace their prefix maps to.
    var uri: String?
    var text: String
    /// Text from a CDATA section, a comment or an instruction isn't joined to the text beside it; text
    /// that is only whitespace is `blank`.
    var kind: Kind = .text

    enum Kind { case text, cdata, comment, instruction, blank }

    init(name: String?, localName: String?, uri: String? = nil, text: String = "", kind: Kind = .text) {
        self.name = name
        self.localName = localName
        self.uri = uri
        self.text = text
        self.kind = kind
    }

    /// Text, an attribute's value, or an element's text and its descendants'.
    public var stringValue: String? { text }

    /// The node as XML.
    public var xmlString: String {
        switch kind {
        case .text, .cdata, .blank: MiniXML.escape(text, attribute: false)
        case .comment: "<!--\(text)-->"
        case .instruction: text.isEmpty ? "<?\(name ?? "")?>" : "<?\(name ?? "") \(text)?>"
        }
    }
}

public final class MiniXMLElement: MiniXMLNode {
    var kids: [MiniXMLNode] = []
    var attrs: [MiniXMLNode] = []

    public init(name: String) {
        super.init(name: name, localName: name.split(separator: ":").last.map(String.init) ?? name)
    }

    /// Lets go of what is inside one element at a time: the compiler's own way calls itself once a level, and
    /// a deep file ran out of a 512 KB stack (OPN-459).
    deinit {
        var left = kids
        kids = []
        while var node = left.popLast() {
            guard isKnownUniquelyReferenced(&node), let e = node as? MiniXMLElement else { continue }
            left += e.kids
            e.kids = []
        }
    }

    public var children: [MiniXMLNode]? {
        let shown = kids.filter { $0.kind != .blank }
        return shown.isEmpty ? nil : shown
    }
    public var attributes: [MiniXMLNode]? { attrs.isEmpty ? nil : attrs }

    public func attribute(forName name: String) -> MiniXMLNode? { attrs.first { $0.name == name } }

    public func attribute(forLocalName localName: String, uri: String?) -> MiniXMLNode? {
        attrs.first { $0.localName == localName && $0.uri == uri }
    }

    public override var stringValue: String? {
        var out = ""
        var left = Array(kids.reversed())
        while let node = left.popLast() {
            if let e = node as? MiniXMLElement {
                left += e.kids.reversed()
            } else if node.kind != .blank {
                out += node.text
            }
        }
        return out
    }

    public override var xmlString: String {
        // What is left to write: a node, or an element's end.
        enum Part {
            case node(MiniXMLNode)
            case end(String)
        }
        var out = ""
        var left = [Part.node(self)]
        while let part = left.popLast() {
            switch part {
            case .end(let name): out += "</\(name)>"
            case .node(let node):
                guard let e = node as? MiniXMLElement else {
                    out += node.xmlString
                    continue
                }
                let name = e.name ?? ""
                out += "<" + name
                for a in e.attrs { out += " \(a.name ?? "")=\"\(MiniXML.escape(a.text, attribute: true))\"" }
                out += ">"
                left.append(.end(name))
                left += e.kids.reversed().map(Part.node)
            }
        }
        return out
    }
}

public enum MiniXML {
    /// The root element, or nil if the data isn't well-formed XML. External entities are
    /// never fetched.
    public static func parse(_ data: Data) -> MiniXMLElement? { try? read(data) }

    /// Why a file isn't read.
    struct Refusal: Error {
        var why: String
    }

    /// The root element.
    static func read(_ data: Data) throws -> MiniXMLElement {
        let looked = Looked(data)
        if let looked, let name = ownEntity(looked.text, isSure: looked.isSure) {
            throw Refusal(why: "it uses “&\(name);”, a text of its own, which isn’t read")
        }
        let (root, builder, error) = parsed(looked?.file ?? data)
        if let root {
            // An entity of the file's own couldn't be looked for, and what it stands for may be left out.
            guard looked != nil else { throw Refusal(why: "its text is in an encoding that isn’t read") }
            return root
        }
        // libxml2 stops at a depth of its own, as an internal error or as a limit reached.
        let code = (error as NSError?)?.code
        let isTooDeep = builder.stack.count >= 200 && (code == 1 || code == 118)
        throw Refusal(why: isTooDeep ? "it is nested too deep to be read" : "not well-formed XML")
    }

    /// What `XMLParser` makes of a file.
    private static func parsed(_ data: Data) -> (root: MiniXMLElement?, builder: Builder, error: (any Error)?) {
        let parser = XMLParser(data: data)
        let builder = Builder()
        parser.delegate = builder
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        return (parser.parse() ? builder.root : nil, builder, parser.parserError)
    }

    /// A file in an encoding in which every `<` and `&` it has is that byte, and no other byte is like an `&`, so that
    /// `ownEntity` can look through it. There is none for the others (UTF-7, UTF-32, ISO-2022, EBCDIC): D928.
    private struct Looked {
        /// What to look through: the file's bytes, or in UTF-8 what was in UTF-16.
        var text: Data
        /// What the parser is given.
        var file: Data
        /// Whether the brackets, `<`, `>` and `?` are always those too.
        var isSure = true

        init?(_ data: Data) {
            let head = [UInt8](data.prefix(2))
            // UTF-16 by its mark or by its first `<`.
            let wide: String.Encoding? =
                switch head {
                case [0xFF, 0xFE], [0xFE, 0xFF]: .utf16
                case [0x3C, 0]: .utf16LittleEndian
                case [0, 0x3C]: .utf16BigEndian
                default: nil
                }
            // Zeros at the end, which some apps leave, are no part of it. (The last `>` in UTF-16 may have one.)
            var end = data.endIndex
            while end > data.startIndex, data[end - 1] == 0 { end -= 1 }
            if wide != nil, (end - data.startIndex) % 2 == 1, end < data.endIndex { end += 1 }
            file = data[..<end]
            text = file
            if let wide {
                guard let s = String(data: file, encoding: wide) else { return nil }
                text = Data(s.utf8)
            }
            if text.starts(with: [0xEF, 0xBB, 0xBF]) { text = Data(text.dropFirst(3)) }
            // One of XML's control characters would be the start of something else in ISO-2022.
            guard !text.contains(where: { $0 < 0x20 && !isSpace($0) }),
                text.first(where: { !isSpace($0) }) == UInt8(ascii: "<")
            else { return nil }
            guard text.starts(with: Data("<?xml".utf8)) else { return }
            let declaration = text.prefix { $0 != UInt8(ascii: ">") }
            let encodings = String(decoding: declaration, as: UTF8.self).matches(of: /encoding\s*=\s*["']([^"']*)/)
                .map { String($0.1) }
            for encoding in encodings {
                let name = encoding.uppercased()
                if ["UTF-8", "UTF8"].contains(name) || name.hasPrefix("UTF-16") { continue }
                let isUnicode: Bool = name.contains("UNICODE") && !name.contains("UTF")
                if isUnicode || name.contains("UCS-2") || name.contains("UCS2") {
                    // UTF-16 by another name, but which way its bytes go the parser may take otherwise. So it gets
                    // the text, which no longer is in what it says. (No file in bytes can be in it: it has no zeros.)
                    if wide != nil { file = Data(text.dropFirst(declaration.count + 1)) }
                    continue
                }
                guard writesASCII(encoding) else { return nil }
                if wide == nil, text.range(of: Data("<!DOCTYPE".utf8)) != nil, takesMarks(encoding, in: text) {
                    isSure = false
                }
            }
        }
    }

    /// Whether the parser takes the bytes of ASCII's characters for those characters in an encoding, under the name a
    /// file gives it. It is asked, with a file that has them: a list of names is never whole, and it is the parser
    /// that must see an entity where `ownEntity` does. So UTF-7 and HZ show themselves by what they start with a `+`
    /// or a `~`, and EBCDIC by everything.
    private static func writesASCII(_ encoding: String) -> Bool {
        // ISO-2022 does until an escape, which only its own files have.
        guard !encoding.contains("2022") else { return false }
        let shown: String = "ABCXYZabcxyz0189!\"'-./:;=?"
        // The last is Java's and C's way to write an `&`.
        let sample: String = "\(shown)&lt;&amp;+ACY-~{VP~}\\u0026"
        guard let text = read([UInt8](sample.utf8), in: encoding) else { return false }
        // Shift JIS may have other characters for the `~` and the `\`.
        return text.hasPrefix("\(shown)<&+ACY-") && text.contains("VP") && text.hasSuffix("u0026")
    }

    /// Whether the byte of a bracket, `<`, `>` or `?` in the text may be the second half of a character (a bracket's in
    /// Shift JIS, GBK and Big5, any of them in Johab), or a bracket's is another character, as in the seven-bit sets
    /// of some countries.
    private static func takesMarks(_ encoding: String, in text: Data) -> Bool {
        guard read([UInt8]("[]".utf8), in: encoding) == "[]" else { return true }
        let marks: [UInt8] = [UInt8]("[]<>?".utf8)
        // Those that stand after what could be a first half.
        var found = Set<UInt8>()
        var last: UInt8 = 0
        for byte in text {
            if last > 0x80, marks.contains(byte) { found.insert(byte) }
            last = byte
        }
        for mark in found {
            let shown = Character(Unicode.Scalar(mark))
            for first in UInt8(0x81)...0xFE {
                if let pair = read([first, mark], in: encoding), !pair.contains(shown) { return true }
            }
        }
        return false
    }

    /// The text the parser reads from bytes in an encoding, or nil if it doesn't.
    private static func read(_ bytes: [UInt8], in encoding: String) -> String? {
        var file = Data("<?xml version=\"1.0\" encoding=\"\(encoding)\"?><a>".utf8)
        file.append(contentsOf: bytes)
        file.append(contentsOf: "</a>".utf8)
        return parsed(file).root?.stringValue
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 }

    /// The first entity a file uses that isn't one of XML's five or a character's number, in a file with a document
    /// type, which is where one could be given a text. `XMLParser` may put the text in an attribute and leave it out
    /// of an element without a word, as it does on Linux, so such a file is refused (D923). None of the apps whose files
    /// are read here is known to write one; and one can stand for another ten times over, and so on, for more text than
    /// there is room for.
    ///
    /// The type comes before the root element, or it isn't one: a note may hold a web page's.
    ///
    /// Where a mark may be half of a character (`isSure` is false), the end of the type and of a CDATA section can't be
    /// told, nor the start of a comment, so after the type's start an entity counts wherever it stands.
    private static func ownEntity(_ data: Data, isSure: Bool) -> String? {
        data.withUnsafeBytes { bytes -> String? in
            var at = 0
            func begins(_ text: StaticString) -> Bool {
                guard at + text.utf8CodeUnitCount <= bytes.count else { return false }
                for i in 0..<text.utf8CodeUnitCount where bytes[at + i] != text.utf8Start[i] { return false }
                return true
            }
            /// Goes past `start`, if it is next, and then past the first `end` after it, or to the end of the file.
            func pass(_ start: StaticString, to end: StaticString) -> Bool {
                guard begins(start) else { return false }
                at += start.utf8CodeUnitCount
                while at < bytes.count, !begins(end) { at += 1 }
                at = min(at + end.utf8CodeUnitCount, bytes.count)
                return true
            }
            while !begins("<!DOCTYPE") {
                if pass("<!--", to: "-->") { continue }
                if pass("<?", to: "?>") {
                    // The end of an instruction may be none too: then the first thing like a type is taken for it.
                    if !isSure, at > 2, bytes[at - 3] > 0x80 {
                        while at < bytes.count, !begins("<!DOCTYPE") { at += 1 }
                        guard at < bytes.count else { return nil }
                    }
                    continue
                }
                guard at < bytes.count, isSpace(bytes[at]) else { return nil }
                at += 1
            }
            // The type itself: to its `>`, but for one in quotes, in a comment or between its brackets.
            var isInside = false
            while isSure, at < bytes.count {
                if pass("<!--", to: "-->") || pass("<?", to: "?>") { continue }
                if pass("\"", to: "\"") || pass("'", to: "'") { continue }
                let byte = bytes[at]
                at += 1
                if byte == UInt8(ascii: "[") { isInside = true }
                if byte == UInt8(ascii: "]") { isInside = false }
                if byte == UInt8(ascii: ">"), !isInside { break }
            }
            while at < bytes.count {
                if isSure, pass("<!--", to: "-->") || pass("<![CDATA[", to: "]]>") || pass("<?", to: "?>") { continue }
                at += 1
                guard bytes[at - 1] == UInt8(ascii: "&") else { continue }
                // To the `;`. An `&` before another, before a `<` or a space isn't well-formed, which the parser says.
                let start = at
                while at < bytes.count, !isSpace(bytes[at]), !";&<".utf8.contains(bytes[at]) { at += 1 }
                guard at < bytes.count, bytes[at] == UInt8(ascii: ";") else { continue }
                let name = String(decoding: bytes[start..<at], as: UTF8.self)
                if name.hasPrefix("#") || ["lt", "gt", "amp", "quot", "apos"].contains(name) { continue }
                return name.count > 40 ? name.prefix(40) + "…" : name
            }
            return nil
        }
    }

    static func escape(_ s: String, attribute: Bool) -> String {
        var out = ""
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"" where attribute: out += "&quot;"
            default: out.append(c)
            }
        }
        return out
    }

    final class Builder: NSObject, XMLParserDelegate {
        var root: MiniXMLElement?
        var stack: [MiniXMLElement] = []
        /// Prefix → namespace URI, innermost mapping last.
        var prefixes: [String: [String]] = [:]

        func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI uri: String) {
            prefixes[prefix, default: []].append(uri)
        }

        func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
            _ = prefixes[prefix]?.popLast()
        }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            let e = MiniXMLElement(name: qualifiedName ?? elementName)
            e.localName = elementName
            for (k, v) in attributes.sorted(by: { $0.key < $1.key }) {
                let parts = k.split(separator: ":", maxSplits: 1).map(String.init)
                let local = parts.count == 2 ? parts[1] : k
                let uri = parts.count == 2 ? prefixes[parts[0]]?.last : nil
                e.attrs.append(MiniXMLNode(name: k, localName: local, uri: uri, text: v))
            }
            if let parent = stack.last { parent.kids.append(e) } else { root = e }
            stack.append(e)
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?
        ) {
            // Whitespace-only text is hidden, as in Foundation's tree.
            for n in stack.popLast()?.kids ?? [] where !(n is MiniXMLElement) {
                if n.kind == .comment || n.kind == .instruction { continue }
                if n.text.allSatisfy({ " \t\n\r".contains($0) }) { n.kind = .blank }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { append(string, .text) }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            append(String(decoding: CDATABlock, as: UTF8.self), .cdata)
        }

        func parser(_ parser: XMLParser, foundComment comment: String) { append(comment, .comment) }

        func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
            let node = MiniXMLNode(name: target, localName: nil, text: data ?? "", kind: .instruction)
            stack.last?.kids.append(node)
        }

        /// Text reported in pieces (around entities) joins one node.
        func append(_ s: String, _ kind: MiniXMLNode.Kind) {
            guard let e = stack.last else { return }
            if kind == .text, let last = e.kids.last, !(last is MiniXMLElement), last.kind == .text {
                last.text += s
            } else {
                e.kids.append(MiniXMLNode(name: nil, localName: nil, text: s, kind: kind))
            }
        }
    }
}
