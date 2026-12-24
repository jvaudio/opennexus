#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

// Entity-relationship diagrams (OPN-139): a column's text and a relationship's cardinality,
// as Mermaid `erDiagram` writes them. The canvas reads them where a label or a row is typed,
// the interchange where Mermaid text is read and written. See `docs/plans/0.6-er-diagram.md`.

/// How many of an entity one end of a relationship stands for: a relationship's end cap
/// (`Relationship.ends`) draws it in crow's-foot notation.
public enum ERCardinality: String, CaseIterable, Sendable {
    case exactlyOne, zeroOrOne, oneOrMore, zeroOrMore

    /// The end cap that draws it.
    public var cap: String {
        switch self {
        case .exactlyOne: "exactly-one"
        case .zeroOrOne: "zero-or-one"
        case .oneOrMore: "one-or-more"
        case .zeroOrMore: "zero-or-more"
        }
    }

    /// The cardinality an end cap draws; nil for a cap that isn't one.
    public init?(cap: String) {
        guard let c = Self.allCases.first(where: { $0.cap == cap }) else { return nil }
        self = c
    }

    /// Mermaid's marker for it on the left of the line, at the relationship's first entity.
    public var leftMarker: String {
        switch self {
        case .exactlyOne: "||"
        case .zeroOrOne: "|o"
        case .oneOrMore: "}|"
        case .zeroOrMore: "}o"
        }
    }

    /// Mermaid's marker for it on the right of the line, at the relationship's second entity.
    public var rightMarker: String {
        switch self {
        case .exactlyOne: "||"
        case .zeroOrOne: "o|"
        case .oneOrMore: "|{"
        case .zeroOrMore: "o{"
        }
    }

    /// Every marker Mermaid reads, on either side of the line.
    static let markers: [String: ERCardinality] = [
        "||": .exactlyOne, "|o": .zeroOrOne, "o|": .zeroOrOne, "}|": .oneOrMore, "|{": .oneOrMore,
        "}o": .zeroOrMore, "o{": .zeroOrMore,
    ]

    /// Mermaid's words for each (`CAR 1 to zero or more DRIVER`), longest first, so `1+`
    /// isn't read as `1`.
    static let words: [(String, ERCardinality)] = [
        ("only one", .exactlyOne), ("zero or one", .zeroOrOne), ("one or zero", .zeroOrOne),
        ("one or more", .oneOrMore), ("one or many", .oneOrMore), ("zero or more", .zeroOrMore),
        ("zero or many", .zeroOrMore), ("many(1)", .oneOrMore), ("many(0)", .zeroOrMore), ("1+", .oneOrMore),
        ("0+", .zeroOrMore), ("1", .exactlyOne),
    ]
}

/// A relationship's cardinality at both ends and whether it is identifying (Mermaid's `--`,
/// a solid line) or not (`..`, dashed).
public struct ERRelationshipNotation: Equatable, Sendable {
    public var from: ERCardinality
    public var to: ERCardinality
    public var identifying: Bool

    public init(from: ERCardinality, to: ERCardinality, identifying: Bool = true) {
        self.from = from
        self.to = to
        self.identifying = identifying
    }

    /// The relationship's end caps, from its first entity to its second.
    public var ends: [String] { [from.cap, to.cap] }
    /// The relationship's line: solid when identifying.
    public var dash: String { identifying ? "solid" : "dashed" }
    /// As Mermaid writes it: `||--o{`.
    public var mermaid: String { from.leftMarker + (identifying ? "--" : "..") + to.rightMarker }

    /// The notation a relationship's look reads as: its caps where they are cardinalities
    /// (exactly one to zero or more where they aren't), identifying unless its line is
    /// dashed or dotted.
    public init(_ r: Relationship) {
        from = r.ends.first.flatMap(ERCardinality.init(cap:)) ?? .exactlyOne
        to = r.ends.last.flatMap(ERCardinality.init(cap:)) ?? .zeroOrMore
        identifying = r.dash == "solid"
    }

    /// The notation at the start of `text` and what follows it: Mermaid's markers (`||--o{`,
    /// `}|..|{`) or its words (`1 to zero or more`, `only one optionally to 0+`). The markers
    /// need nothing after them; the words need a space or the end. Nil when `text` doesn't
    /// start with one.
    public static func prefix(of text: Substring) -> (notation: ERRelationshipNotation, rest: Substring)? {
        let t = text.drop { $0 == " " || $0 == "\t" }
        // Markers: two characters, a line of two, two characters.
        let chars = Array(t.prefix(6))
        if chars.count == 6, let a = ERCardinality.markers[String(chars[0..<2])],
            let b = ERCardinality.markers[String(chars[4..<6])]
        {
            let line = String(chars[2..<4])
            let identifying: Bool? = line == "--" ? true : ["..", ".-", "-."].contains(line) ? false : nil
            if let identifying {
                return (ERRelationshipNotation(from: a, to: b, identifying: identifying), t.dropFirst(6))
            }
        }
        // Words: a cardinality, `to` or `optionally to`, a cardinality.
        func word(_ s: Substring) -> (ERCardinality, Substring)? {
            for (w, c) in ERCardinality.words {
                guard s.lowercased().hasPrefix(w) else { continue }
                let rest = s.dropFirst(w.count)
                if rest.isEmpty || rest.first == " " || rest.first == "\t" { return (c, rest) }
            }
            return nil
        }
        guard let (a, r1) = word(t) else { return nil }
        let middle = r1.drop { $0 == " " || $0 == "\t" }
        var identifying = true
        var afterTo: Substring
        if middle.lowercased().hasPrefix("optionally to ") {
            identifying = false
            afterTo = middle.dropFirst("optionally to ".count)
        } else if middle.lowercased().hasPrefix("to ") {
            afterTo = middle.dropFirst(3)
        } else {
            return nil
        }
        afterTo = afterTo.drop { $0 == " " || $0 == "\t" }
        guard let (b, rest) = word(afterTo) else { return nil }
        return (ERRelationshipNotation(from: a, to: b, identifying: identifying), rest)
    }
}

/// A column as Mermaid writes an entity's attribute: its type, its name, its keys (`PK`,
/// `FK`, `UK`) and a quoted comment, as in `int customer_id FK "who placed it"`.
public struct ERColumn: Equatable, Sendable {
    public var type: String
    public var name: String
    public var keys: [String]
    public var comment: String?

    public init(type: String, name: String, keys: [String] = [], comment: String? = nil) {
        self.type = type
        self.name = name
        self.keys = keys
        self.comment = comment
    }

    /// The keys a column can have.
    public static let keyWords: Set<String> = ["PK", "FK", "UK"]

    /// Reads a column typed as Mermaid writes one; nil when `text` isn't a type, a name, keys
    /// and a comment. Keys may be any case and separated by commas or spaces.
    public init?(_ text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var comment: String?
        // The comment runs from the first quote to the last, so it may hold quotes itself.
        if s.count >= 2, s.last == "\"", let open = s.firstIndex(of: "\""), open < s.index(before: s.endIndex) {
            comment = String(s[s.index(after: open)..<s.index(before: s.endIndex)])
            s = s[..<open]
        }
        let words = Self.words(s)
        guard words.count >= 2, !words[0].contains("\""), !words[1].contains("\"") else { return nil }
        let keys = words.dropFirst(2).map { $0.uppercased() }
        guard keys.allSatisfy(Self.keyWords.contains) else { return nil }
        // A comma belongs between keys, not in the type or name, but in a type's parentheses.
        guard
            s.split(whereSeparator: { $0 == " " || $0 == "\t" }).prefix(2)
                .allSatisfy({ Self.wordEnd($0) == $0.endIndex })
        else { return nil }
        self.init(type: words[0], name: words[1], keys: keys, comment: comment)
    }

    /// Where the word at the start of `s` ends: at a blank, or at a comma that isn't in
    /// parentheses, so `decimal(10,2)` is one word.
    public static func wordEnd(_ s: Substring) -> Substring.Index {
        var open = 0
        for i in s.indices {
            switch s[i] {
            case " ", "\t": return i
            case "(": open += 1
            case ")": open = max(0, open - 1)
            case ",":
                let rest = s[i...].prefix { $0 != " " && $0 != "\t" }
                if open == 0 || !rest.contains(")") { return i }
            default: break
            }
        }
        return s.endIndex
    }

    /// The words of `s`, between blanks and commas.
    private static func words(_ s: Substring) -> [String] {
        var out: [String] = []
        var rest = s
        while true {
            rest = rest.drop { $0 == " " || $0 == "\t" || $0 == "," }
            guard !rest.isEmpty else { return out }
            let end = wordEnd(rest)
            out.append(String(rest[..<end]))
            rest = rest[end...]
        }
    }

    /// A primary key column.
    public var isPrimaryKey: Bool { keys.contains("PK") }

    /// As Mermaid writes it: `int id PK, FK "comment"`.
    public var text: String {
        var out = "\(type) \(name)"
        if !keys.isEmpty { out += " " + keys.joined(separator: ", ") }
        if let comment { out += " \"\(comment)\"" }
        return out
    }
}
