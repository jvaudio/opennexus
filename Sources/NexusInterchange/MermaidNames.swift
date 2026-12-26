import Foundation
import NexusCore

/// One rule for every Mermaid flavour that has names (OPN-351): which words its text may use as
/// a name, how any other text a person types is written, and how it reads back. The exporters and
/// importers of every kind but sequences go through it. Where the grammars differ each flavour
/// says how, beside its own code. See `docs/plans/0.6-mermaid-names.md`.
///
/// Each list and each coded character was found by running texts through the parsers of Mermaid
/// 11.17.2 and 13.0.0.
struct MermaidNames: Sendable {
    // MARK: What a flavour says of itself, beside its exporter (`MermaidER.rule`)

    /// Words the flavour's lexer takes as its own where a name goes: as they are when
    /// `caseSensitive`, else in lower case and matching in any case.
    var reserved: Set<String>
    var caseSensitive = false
    /// Whether a name may have a hyphen in it.
    var hyphens = false
    /// What goes between a name and the number that makes it unique.
    var separator = "_"
    /// Characters coded wherever they are.
    var alwaysCoded: Set<Unicode.Scalar> = []
    /// Whether `\n` in a text reads as a line break.
    var readsLineBreaks = false
    /// Whether `::` needs a code. A C4 diagram has no use for it.
    var codesColonPairs = true
    /// Which characters need a code, for a flavour whose lexer has rules of its own; nil for the
    /// class and ER diagrams' (`needsCode`).
    var codes: (@Sendable (_ text: [Unicode.Scalar], _ i: Int) -> Bool)?
    /// Whether a word that is otherwise a name is one, from it as written, as matched and
    /// `reserved`.
    var allows: @Sendable (_ name: String, _ word: String, _ reserved: Set<String>) -> Bool = { _, _, _ in true }

    // MARK: Names

    /// What every JavaScript object already has. Mermaid 11 keeps names in plain objects, so it
    /// parses a flowchart, class or state diagram with one of these and draws nothing (OPN-397).
    private static let objectNames: Set<String> = [
        "__defineGetter__", "__defineSetter__", "__lookupGetter__", "__lookupSetter__", "__proto__", "constructor",
        "hasOwnProperty", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "toString", "valueOf",
    ]

    /// Whether `s` can be a name as it is.
    func isName(_ s: String) -> Bool {
        let u = Array(s.unicodeScalars)
        guard let first = u.first, first == "_" || Self.isLetter(first) else { return false }
        guard u.allSatisfy({ Self.isWord($0) || (hyphens && $0 == "-") }) else { return false }
        guard !Self.objectNames.contains(s) else { return false }
        let word = caseSensitive ? s : s.lowercased()
        // `direction` with `LR` on the next line is a statement, wherever it is in its line.
        guard !reserved.contains(word), !word.hasSuffix("direction") else { return false }
        return allows(s, word, reserved)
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
                name = item.base + separator + "\(n)"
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
            } else if let codes {
                coded[i] = codes(u, i)
            } else {
                coded[i] = needsCode(u, i, place, afterCode: i > 0 && (coded[i - 1] || u[i - 1] == "\n"))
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
    private func needsCode(_ u: [Unicode.Scalar], _ i: Int, _ place: Place, afterCode: Bool) -> Bool {
        let c = u[i]
        let before = i > 0 ? u[i - 1] : nil
        let after = i + 1 < u.count ? u[i + 1] : nil
        let edge = i == 0 || i == u.count - 1
        if c.properties.generalCategory == .control { return true }
        guard c.isASCII else {
            return c.properties.isWhitespace || ((edge || afterCode) && Self.joins(c))
        }
        if alwaysCoded.contains(c) { return true }
        switch c {
        case "\"": return place != .member || i == 0
        case "#": return Self.isReference(u, from: i + 1)
        case "&": return Self.isReference(u, from: after == "#" ? i + 2 : i + 1) || Self.isOldEntity(u, from: i + 1)
        // Markup, and a member that would read as an annotation (`<<interface>>`).
        case "<":
            if place == .member { return i == 0 && after == "<" }
            return after.map { Self.isLetter($0) || $0 == "/" || $0 == "!" || $0 == "?" } ?? false
        // `%%` is a comment and `\n` a line break.
        case "%": return i == 0 || before == "%" || after == "%"
        case "\\": return after == "n"
        // Generics.
        case "~": return place == .member && i > 0
        // Markdown and formulas.
        case "`": return place == .word || i == 0
        case "$": return before == "$"
        case "{", "}": return place == .member || place == .word
        case "[": return place == .member && i == 0
        case ";": return place == .line
        case ":": return place == .line || (codesColonPairs && before == ":")
        case " ": return edge && (place == .line || place == .member)
        default: return false
        }
    }

    /// Whether a state diagram needs `u[i]` as a code. Its lexer reads much of what follows a
    /// colon as its own, so only letters, digits and harmless punctuation stay.
    static func codesInState(_ u: [Unicode.Scalar], _ i: Int) -> Bool {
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

    /// Whether what follows an `&` is a character to a browser without a `;` after it, as Mermaid draws
    /// it: `&#60`, `&lt`, `&copy` and the rest of HTML's oldest names, whatever comes next
    /// (OPN-404). `R&D` and `&hellip` aren't.
    private static func isOldEntity(_ u: [Unicode.Scalar], from start: Int) -> Bool {
        let rest = u[start...]
        if rest.first == "#" {
            let digits = rest.dropFirst()
            let isHex = digits.first == "x" || digits.first == "X"
            guard let digit = isHex ? digits.dropFirst().first : digits.first else { return false }
            return digit.isASCII && (isHex ? digit.properties.isASCIIHexDigit : ("0"..."9").contains(digit))
        }
        return oldEntities.contains { rest.starts(with: $0.unicodeScalars) }
    }

    /// The entities HTML reads without a `;`.
    private static let oldEntities = """
        AElig AMP Aacute Acirc Agrave Aring Atilde Auml COPY Ccedil ETH Eacute Ecirc Egrave Euml GT Iacute Icirc \
        Igrave Iuml LT Ntilde Oacute Ocirc Ograve Oslash Otilde Ouml QUOT REG THORN Uacute Ucirc Ugrave Uuml Yacute \
        aacute acirc acute aelig agrave amp aring atilde auml brvbar ccedil cedil cent copy curren deg divide eacute \
        ecirc egrave eth euml frac12 frac14 frac34 gt iacute icirc iexcl igrave iquest iuml laquo lt macr micro middot \
        nbsp not ntilde oacute ocirc ograve ordf ordm oslash otilde ouml para plusmn pound quot raquo reg sect shy sup1 \
        sup2 sup3 szlig thorn times uacute ucirc ugrave uml uuml yacute yen yuml
        """.split(separator: " ")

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
        if readsLineBreaks { text = text.replacingOccurrences(of: "\\n", with: "\n") }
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
