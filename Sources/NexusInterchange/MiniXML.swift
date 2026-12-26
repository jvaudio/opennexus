import Foundation

/// The part of Foundation's XML tree (`XMLDocument`, `XMLElement`) the importers use,
/// built with `XMLParser`. iOS has no such tree, and on the Mac letting go of one calls itself
/// for each level, which crashed a deep file (OPN-482), so both use this one. `MiniXMLTests`
/// checks it reads every fixture the way Foundation's does.
///
/// Nothing here calls itself for each level of a file.
///
/// Like Foundation's, it hides text that is only whitespace from `children` and
/// `stringValue` (but writes it in `xmlString`), and counts comments in `stringValue`.
/// Unlike it, attributes come in name order (the parser reports them unordered) and
/// processing instructions are dropped.
public class MiniXMLNode {
    /// The qualified name (`prefix:local`); nil for text.
    public var name: String?
    public var localName: String?
    /// For attributes: the namespace their prefix maps to.
    var uri: String?
    var text: String
    /// Text from a CDATA section or a comment isn't joined to the text beside it; text
    /// that is only whitespace is `blank`.
    var kind: Kind = .text

    enum Kind { case text, cdata, comment, blank }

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
        if let name = ownEntity(data) { throw Refusal(why: "it uses “&\(name);”, a text of its own, which isn’t read") }
        let parser = XMLParser(data: data)
        let builder = Builder()
        parser.delegate = builder
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        if parser.parse(), let root = builder.root { return root }
        // libxml2 stops at a depth of its own, as an internal error or as a limit reached.
        let code = (parser.parserError as NSError?)?.code
        let isTooDeep = builder.stack.count >= 200 && (code == 1 || code == 118)
        throw Refusal(why: isTooDeep ? "it is nested too deep to be read" : "not well-formed XML")
    }

    /// The first entity a file uses that isn't one of XML's five or a character's number, in a file with a document
    /// type, which is where one could be given a text. `XMLParser` may put the text in an attribute and leave it out
    /// of an element without a word, as it does on Linux, so such a file is refused (D923). None of the apps whose files
    /// are read here is known to write one; and one can stand for another ten times over, and so on, for more text than
    /// there is room for.
    private static func ownEntity(_ data: Data) -> String? {
        var data = data
        let head = [UInt8](data.prefix(2))
        // UTF-16 by its mark or by its first `<`. In any other encoding what is looked for here is ASCII.
        if head == [0xFF, 0xFE] || head == [0x3C, 0] {
            data = Data((String(data: data, encoding: head[0] == 0xFF ? .utf16 : .utf16LittleEndian) ?? "").utf8)
        } else if head == [0xFE, 0xFF] || head == [0, 0x3C] {
            data = Data((String(data: data, encoding: head[0] == 0xFE ? .utf16 : .utf16BigEndian) ?? "").utf8)
        }
        guard let type = data.range(of: Data("<!DOCTYPE".utf8)) else { return nil }
        return data.withUnsafeBytes { bytes -> String? in
            var at = 0
            func begins(_ text: StaticString) -> Bool {
                guard at + text.utf8CodeUnitCount <= bytes.count else { return false }
                for i in 0..<text.utf8CodeUnitCount where bytes[at + i] != text.utf8Start[i] { return false }
                return true
            }
            /// Goes past the next `end`, or to the end of the file.
            func pass(_ end: StaticString) {
                while at < bytes.count, !begins(end) { at += 1 }
                at += end.utf8CodeUnitCount
            }
            // The type itself: to its `>`, but for one in quotes, in a comment or between its brackets.
            at = type.upperBound - data.startIndex
            var isInside = false
            while at < bytes.count {
                if begins("<!--") { pass("-->"); continue }
                if begins("<?") { pass("?>"); continue }
                let byte = bytes[at]
                at += 1
                if byte == UInt8(ascii: "\"") { pass("\"") }
                if byte == UInt8(ascii: "'") { pass("'") }
                if byte == UInt8(ascii: "[") { isInside = true }
                if byte == UInt8(ascii: "]") { isInside = false }
                if byte == UInt8(ascii: ">"), !isInside { break }
            }
            while at < bytes.count {
                if begins("<!--") { pass("-->"); continue }
                if begins("<![CDATA[") { pass("]]>"); continue }
                if begins("<?") { pass("?>"); continue }
                at += 1
                guard bytes[at - 1] == UInt8(ascii: "&") else { continue }
                let rest = bytes[at...].prefix(100)
                guard let end = rest.firstIndex(of: UInt8(ascii: ";")) else { continue }
                let name = String(decoding: rest[..<end], as: UTF8.self)
                if !name.hasPrefix("#"), !["lt", "gt", "amp", "quot", "apos"].contains(name) { return name }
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
            for n in stack.popLast()?.kids ?? [] where !(n is MiniXMLElement) && n.kind != .comment {
                if n.text.allSatisfy({ " \t\n\r".contains($0) }) { n.kind = .blank }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { append(string, .text) }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            append(String(decoding: CDATABlock, as: UTF8.self), .cdata)
        }

        func parser(_ parser: XMLParser, foundComment comment: String) { append(comment, .comment) }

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
