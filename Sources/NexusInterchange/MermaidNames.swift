import Foundation
import NexusCore

/// One rule for every Mermaid flavour that has names (OPN-351): which words its text may use as
/// a name, how any other text a person types is written, and how it reads back. The class, ER
/// and state exporters and importers all go through it. Where the grammars differ the rule asks
/// the flavour. See `docs/plans/0.6-mermaid-names.md`.
///
/// Each list and each coded character was found by running texts through the parsers of Mermaid
/// 11.17.2 and 13.0.0.
enum MermaidNames: Sendable {
    case `class`, er, state

    // MARK: Names

    /// Words the flavour's lexer takes as its own where a name goes. A class diagram's are
    /// case-sensitive; the others' are in lower case and match in any case.
    private var reserved: Set<String> {
        switch self {
        case .class:
            [
                "_blank", "_parent", "_self", "_top", "accDescr", "accTitle", "call", "callback", "class", "classDef",
                "classDiagram", "click", "cssClass", "href", "link", "namespace", "note", "o", "style",
            ]
        case .er:
            [
                "accdescr", "acctitle", "class", "classdef", "end", "erdiagram", "many", "one", "style", "subgraph",
                "to",
            ]
        // `root` is the name Mermaid's renderer gives the whole diagram.
        case .state:
            [
                "accdescr", "acctitle", "as", "class", "classdef", "click", "default", "href", "note", "root", "scale",
                "state", "statediagram", "style",
            ]
        }
    }

    /// Whether `s` can be a name as it is.
    func isName(_ s: String) -> Bool {
        let u = Array(s.unicodeScalars)
        guard let first = u.first, first == "_" || Self.isLetter(first) else { return false }
        guard u.allSatisfy({ Self.isWord($0) || (self == .er && $0 == "-") }) else { return false }
        let word = self == .class ? s : s.lowercased()
        // `direction` with `LR` on the next line is a statement, wherever it is in its line.
        guard !reserved.contains(word), !word.hasSuffix("direction") else { return false }
        switch self {
        case .class:
            return true
        case .er:
            // A keyword ends at a hyphen, so `to-do` is `to` and then `-do`; `u-` is a cardinality.
            // The accessibility keywords need a colon or a brace: `accTitle-log` is a name.
            guard let hyphen = word.firstIndex(of: "-") else { return true }
            let start = String(word[..<hyphen])
            return start != "u" && (!reserved.contains(start) || start.hasPrefix("acc"))
        case .state:
            return !s.hasSuffix("_start") && !s.hasSuffix("_end") && !s.hasPrefix("__")
        }
    }

    /// A name for each item, no two the same: its `name` where it is one Mermaid reads and no
    /// item before it has it, else its `base`, with a number when that is taken or isn't one.
    /// An item's own name is never taken by another's base.
    func names<Key: Hashable>(_ items: [(key: Key, name: String?, base: String)]) -> [Key: String] {
        var out: [Key: String] = [:]
        var used = Set<String>()
        for item in items {
            if let name = item.name, isName(name), used.insert(name).inserted { out[item.key] = name }
        }
        for item in items where out[item.key] == nil {
            var name = item.base
            var n = 2
            while used.contains(name) || !isName(name) {
                name = item.base + (self == .state ? "" : "_") + "\(n)"
                n += 1
            }
            out[item.key] = name
            used.insert(name)
        }
        return out
    }

    /// A name's base made from a topic's id, its characters that aren't a name's as `_`: a
    /// co-editing replica's `n12-k3x9qa` is `n12_k3x9qa`.
    static func base(_ prefix: String, _ id: NodeID) -> String {
        prefix + String(id.rawValue.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
    }

    /// A name's base made from `s`: its ASCII words run together, each capitalised (`Order
    /// placed` is `OrderPlaced`), or `fallback` when it has none.
    static func base(from s: String, fallback: String) -> String {
        let words = s.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let joined = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        guard let first = joined.first else { return fallback }
        return first.isNumber ? fallback + joined : joined
    }

    // MARK: Text

    /// Where a text is written, which decides what Mermaid would read as its own.
    enum Place {
        /// In double quotes.
        case quoted
        /// After a colon, to the end of the line.
        case line
        /// A line of a class's body. `<`, `>` and a leading `~` stay, for generics and visibility.
        case member
        /// In backticks: a column's type or name.
        case word
        /// The quoted text of a state diagram's own note.
        case note
    }

    /// `s` as Mermaid text: what Mermaid would misread is a character code (`#58;` is a colon),
    /// which it draws as the character, and a line break is `<br/>`. An empty text is a coded
    /// space, since Mermaid refuses `""` as a name.
    func escaped(_ s: String, _ place: Place = .quoted) -> String {
        guard !s.isEmpty else { return "#32;" }
        let u = Array(s.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars)
        var coded = [Bool](repeating: false, count: u.count)
        for i in u.indices {
            let edge = i == 0 || i == u.count - 1
            if u[i] == "\n" {
                coded[i] = place == .member
            } else if u[i] == " ", Self.followsDirection(u, i) {
                coded[i] = true
            } else if edge, u[i].properties.generalCategory == .format {
                coded[i] = true
            } else if self == .state {
                coded[i] = Self.codesInState(u, i)
            } else {
                coded[i] = codes(u, i, place, afterCode: i > 0 && (coded[i - 1] || u[i - 1] == "\n"))
            }
        }
        // `direction` at the end of a line, and `LR` on the next, are a statement.
        if place == .line, Self.followsDirection(u, u.count) { coded[u.count - 1] = true }
        // A state diagram's note may not begin with the `as` that follows its text.
        if place == .note, u.count > 1, "aA".unicodeScalars.contains(u[0]), "sS".unicodeScalars.contains(u[1]) {
            coded[0] = true
        }
        if place == .member, !Self.isMethodNamed(u) {
            for i in u.indices where u[i] == ")" { coded[i] = true }
        }
        // `style a:#fff;`: Mermaid drops the `;` of a style, and with it the last code's.
        var run = false
        for i in u.indices.reversed() {
            if u[i] == ":", run { coded[i] = true }
            if u[i] == " ", !coded[i] { run = false } else if coded[i] || u[i] == "#" { run = true }
        }
        var out = String.UnicodeScalarView()
        for (i, scalar) in u.enumerated() {
            if coded[i] {
                out.append(contentsOf: (scalar == "\"" ? "#quot;" : "#\(scalar.value);").unicodeScalars)
            } else if scalar == "\n" {
                out.append(contentsOf: "<br/>".unicodeScalars)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Whether a class or ER diagram needs `u[i]` as a code: only where Mermaid, or the reader
    /// here, would take it for something else.
    private func codes(_ u: [Unicode.Scalar], _ i: Int, _ place: Place, afterCode: Bool) -> Bool {
        let c = u[i]
        let before = i > 0 ? u[i - 1] : nil
        let after = i + 1 < u.count ? u[i + 1] : nil
        let edge = i == 0 || i == u.count - 1
        if c.properties.generalCategory == .control { return true }
        guard c.isASCII else {
            return c.properties.isWhitespace || ((edge || afterCode) && Self.joins(c))
        }
        switch c {
        case "\"": return place != .member || i == 0
        case "#": return Self.isReference(u, from: i + 1)
        case "&": return Self.isReference(u, from: after == "#" ? i + 2 : i + 1)
        // Markup, and a member that would read as an annotation (`<<interface>>`).
        case "<":
            if place == .member { return i == 0 && after == "<" }
            return after.map { Self.isLetter($0) || $0 == "/" || $0 == "!" || $0 == "?" } ?? false
        // An ER name's quotes may hold neither; elsewhere `%%` is a comment and `\n` a line break.
        case "%": return self == .er || i == 0 || before == "%" || after == "%"
        case "\\": return self == .er || after == "n"
        // Generics: an ER row's lexer reads from one `~` to the last, in a comment too.
        case "~": return self == .er || (place == .member && i > 0)
        // Markdown and formulas.
        case "`": return place == .word || i == 0
        case "$": return before == "$"
        case "{", "}": return place == .member || place == .word
        case "[": return place == .member && i == 0
        case ";": return place == .line
        case ":": return place == .line || before == ":"
        case " ": return edge && (place == .line || place == .member)
        default: return false
        }
    }

    /// Whether a state diagram needs `u[i]` as a code. Its lexer reads much of what follows a
    /// colon as its own, so only letters, digits and harmless punctuation stay.
    private static func codesInState(_ u: [Unicode.Scalar], _ i: Int) -> Bool {
        let c = u[i]
        guard c.isASCII else {
            return c.properties.isWhitespace || c.properties.generalCategory == .control || joins(c)
        }
        if c == " " { return i == 0 || i == u.count - 1 }
        if c == "[" { return i > 0 && u[i - 1] == "[" }
        return !plain.contains(c)
    }

    private static let plain = Set(
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _.,()[]/!?'+-=@".unicodeScalars)

    /// Whether `u` makes one character with a letter beside it, as a combining mark does: next
    /// to a quote or a colon it would hide it from a reader that goes by characters.
    private static func joins(_ u: Unicode.Scalar) -> Bool {
        var after = String.UnicodeScalarView("a".unicodeScalars)
        after.append(u)
        var before = String.UnicodeScalarView([u])
        before.append("a")
        return String(after).count == 1 || String(before).count == 1
    }

    /// Mermaid reads `direction LR` as a statement wherever it is in a line.
    private static func followsDirection(_ u: [Unicode.Scalar], _ i: Int) -> Bool {
        i >= 9 && String(String.UnicodeScalarView(u[(i - 9)..<i])).lowercased() == "direction"
    }

    /// Whether a name and a `;` are at `start`, as after the `#` of a code or the `&` of an entity.
    private static func isReference(_ u: [Unicode.Scalar], from start: Int) -> Bool {
        var i = start
        while i < u.count, isWord(u[i]) { i += 1 }
        return i > start && i < u.count && u[i] == ";"
    }

    /// Whether a class's member with a `)` is a method to Mermaid, which wants a name before its
    /// `(`: `+area()` is one, `(none)` and `a)` aren't.
    private static func isMethodNamed(_ u: [Unicode.Scalar]) -> Bool {
        let name = u.first.map { "+-#~".unicodeScalars.contains($0) ? 1 : 0 } ?? 0
        guard let open = u.indices.first(where: { $0 > name && u[$0] == "(" }) else { return false }
        return u[open...].contains(")")
    }

    static func isLetter(_ u: Unicode.Scalar) -> Bool { ("a"..."z").contains(u) || ("A"..."Z").contains(u) }

    /// A letter, a digit or `_`, in ASCII.
    static func isWord(_ u: Unicode.Scalar) -> Bool { isLetter(u) || ("0"..."9").contains(u) || u == "_" }

    /// The text Mermaid draws for `s`: character codes and the entities `quot`, `lt`, `gt` and
    /// `amp` decoded, `<br/>` as a line break, and in a state diagram `\n` too. Any other code
    /// stays as written.
    func decoded(_ s: String) -> String {
        if s == "#32;" { return "" }
        let entities: [String: Unicode.Scalar] = ["quot": "\"", "lt": "<", "gt": ">", "amp": "&"]
        var text = s.replacing(/(?i)<br\s*\/?>/) { _ in "\n" }
        if self == .state { text = text.replacingOccurrences(of: "\\n", with: "\n") }
        var rest = Array(text.unicodeScalars)[...]
        var out = String.UnicodeScalarView()
        while let u = rest.popFirst() {
            if u == "#", let end = rest.prefix(12).firstIndex(of: ";") {
                let name = String(String.UnicodeScalarView(rest[rest.startIndex..<end]))
                if let known = entities[name] ?? UInt32(name).flatMap(Unicode.Scalar.init) {
                    out.append(known)
                    rest = rest[(end + 1)...]
                    continue
                }
            }
            out.append(u)
        }
        return String(out)
    }
}
