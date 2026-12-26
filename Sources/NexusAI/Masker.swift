import Foundation
import NaturalLanguage
import NexusCore

/// Data masking (artboard 52): finds emails, keys, names and phone numbers in topics and
/// notes. You review each hit; the masked copy is a new canvas (the original stays).
public enum Masker {
    public enum Kind: String, Sendable, CaseIterable {
        case emails, keys, names, phones, custom
        public var title: String {
            switch self {
            case .emails: "Emails"
            case .keys: "Keys"
            case .names: "Names"
            case .phones: "Phones"
            case .custom: "Custom"
            }
        }
    }

    /// Settings › Privacy & Data › Data masking.
    public struct Options: Sendable, Equatable {
        public var kinds: Set<Kind> = [.emails, .keys, .names, .phones, .custom]
        /// Extra regular expressions (ticket or account ids).
        public var custom: [String] = []
        /// "••••", "████" or "[redacted]".
        public var glyph = "█"
        public init() {}

        /// Whether these options could mask anything: a built-in kind is on, or there is a
        /// custom pattern that works. Settings keeps `.custom` on with no patterns, which masks
        /// nothing.
        public var masksAnything: Bool {
            if !kinds.subtracting([.custom]).isEmpty { return true }
            return kinds.contains(.custom)
                && custom.contains { !$0.isEmpty && (try? NSRegularExpression(pattern: $0)) != nil }
        }

        /// The masked form of a hit: a key keeps its type prefix ("sk_live_", "AKIA", "ghp_"),
        /// which says what it is and isn't secret, and loses the rest (artboard 41), unless a
        /// custom pattern covers the prefix (`Hit.prefixMasked`): what the user asked to hide
        /// stays hidden.
        public func mask(_ hit: Hit) -> String {
            let keep = hit.kind == .keys && !hit.prefixMasked ? Masker.keyPrefix(hit.text) : ""
            let rest = (hit.text as NSString).length - (keep as NSString).length
            return keep + mask(rest)
        }

        public func mask(_ length: Int) -> String {
            switch glyph {
            case "[redacted]": "[redacted]"
            case "••••": String(repeating: "•", count: min(max(length, 4), 12))
            default: String(repeating: "█", count: min(max(length, 4), 12))
            }
        }
    }

    public struct Hit: Hashable, Sendable, Identifiable {
        public var kind: Kind
        public var node: NodeID
        /// text, note, comment.N or author.N
        public var field: String
        public var range: NSRange
        public var text: String
        /// A key whose type prefix a custom pattern also matches, in the field as written:
        /// the prefix is masked with the rest.
        public var prefixMasked = false
        public var id: String { "\(node.rawValue)/\(field)/\(range.location)" }
    }

    static let patterns: [(Kind, String)] = [
        (.emails, #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#),
        (
            .keys,
            #"\b(?:sk|pk|rk)_(?:live|test)_[A-Za-z0-9]{8,}\b|\bAKIA[0-9A-Z]{16}\b|\bgh[pousr]_[A-Za-z0-9]{20,}\b|\bxox[abpr]-[A-Za-z0-9-]{10,}\b|\b[A-Za-z0-9_\-]{32,}\b"#
        ),
        (.phones, #"(?<![\w@])\+?\d[\d ().-]{7,}\d(?!\w)"#),
    ]

    /// A key's well-known type prefix, if it has one.
    static func keyPrefix(_ key: String) -> String {
        let re = #/^(?:(?:sk|pk|rk)_(?:live|test)_|AKIA|gh[pousr]_|xox[abpr]-)/#
        return key.firstMatch(of: re).map { String($0.output) } ?? ""
    }

    public static func scan(_ c: Canvas, options: Options = Options()) -> [Hit] {
        var out: [Hit] = []
        for id in c.tops.flatMap({ c.subtree($0) }) {
            guard let n = c.nodes[id] else { continue }
            out += scan(n.text, node: id, field: "text", options: options)
            if let note = n.note?.text { out += scan(note, node: id, field: "note", options: options) }
            // Comments (M14): the text, and the author as a name when names are masked.
            for (i, cm) in n.comments.enumerated() {
                out += scan(cm.text, node: id, field: "comment.\(i)", options: options)
                if options.kinds.contains(.names), !cm.author.isEmpty {
                    let r = NSRange(location: 0, length: (cm.author as NSString).length)
                    out.append(Hit(kind: .names, node: id, field: "author.\(i)", range: r, text: cm.author))
                }
            }
        }
        return out
    }

    /// The text with every hit masked (the Settings preview, quick masking).
    public static func mask(_ s: String, options: Options = Options()) -> String {
        var ns = s as NSString
        for h in scan(s, node: "n", field: "text", options: options).sorted(by: {
            $0.range.location > $1.range.location
        }) {
            ns = ns.replacingCharacters(in: h.range, with: options.mask(h)) as NSString
        }
        return ns as String
    }

    /// The start of `s`, at most `count` characters, for a text shortened before it is masked:
    /// it ends before anything in `s` that masking would find and the shorter text would hold
    /// only part of, or no longer be recognised in. Built-in patterns count whatever the
    /// options say, so that turning one on before the request is masked changes nothing.
    public static func cut(_ s: String, to count: Int, options: Options) -> String {
        guard let end = s.index(s.startIndex, offsetBy: count, limitedBy: s.endIndex), end < s.endIndex else {
            return s
        }
        var o = options
        o.kinds.formUnion([.emails, .keys, .phones])
        let found = ranges(s, o).sorted { $0.range.location < $1.range.location }
        let whole = s as NSString
        var at = NSRange(s.startIndex..<end, in: s).length
        while at > 0 {
            if let over = found.first(where: { $0.range.location < at && NSMaxRange($0.range) > at }) {
                at = over.range.location
                continue
            }
            let kept = ranges(whole.substring(to: at), o)
            guard
                let lost = found.first(where: { f in
                    NSMaxRange(f.range) <= at
                        && !kept.contains {
                            $0.by == f.by && NSIntersectionRange($0.range, f.range).length == f.range.length
                        }
                })
            else { break }
            at = lost.range.location
        }
        return whole.substring(to: at)
    }

    /// Everything `options` finds in `s`, also what another kind took first (`scan`), and what
    /// found it: a pattern's place in the list, or nil for `scan`. A key's match over a match of
    /// the person's own pattern isn't as good, as a key keeps its type prefix unless theirs hides it.
    private static func ranges(_ s: String, _ options: Options) -> [(by: Int?, range: NSRange)] {
        let all =
            patterns.filter { options.kinds.contains($0.0) }.map(\.1)
            + (options.kinds.contains(.custom) ? options.custom.filter { !$0.isEmpty } : [])
        let whole = NSRange(location: 0, length: (s as NSString).length)
        var out: [(by: Int?, range: NSRange)] = []
        for (i, pattern) in all.enumerated() {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            out += re.matches(in: s, range: whole).filter { $0.range.length > 0 }.map { (i, $0.range) }
        }
        return out + scan(s, node: "n", field: "text", options: options).map { (nil, $0.range) }
    }

    static func scan(_ s: String, node: NodeID, field: String, options: Options = Options()) -> [Hit] {
        var hits: [Hit] = []
        let ns = s as NSString
        // What the hits so far cover: asked of every match, so it isn't compared with each of them.
        var taken = IndexSet()
        let all =
            patterns.filter { options.kinds.contains($0.0) }
            + (options.kinds.contains(.custom) ? options.custom.filter { !$0.isEmpty }.map { (Kind.custom, $0) } : [])
        var customRanges: [NSRange] = []
        for (kind, p) in all {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            // A pattern that can match nothing (`x*`) mustn't put hits between characters.
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) where m.range.length > 0 {
                if kind == .custom { customRanges.append(m.range) }
                let covered = m.range.lowerBound..<m.range.upperBound
                guard !taken.intersects(integersIn: covered) else { continue }
                taken.insert(integersIn: covered)
                hits.append(
                    Hit(kind: kind, node: node, field: field, range: m.range, text: ns.substring(with: m.range)))
            }
        }
        // A custom match the key took over still masks the key's prefix. Matched against the
        // whole field, so a pattern that needs context around the key ("token=…") counts.
        for i in hits.indices where hits[i].kind == .keys {
            let prefix = NSRange(location: hits[i].range.location, length: (keyPrefix(hits[i].text) as NSString).length)
            hits[i].prefixMasked =
                prefix.length > 0 && customRanges.contains { NSIntersectionRange($0, prefix).length > 0 }
        }
        // Person names from NaturalLanguage's named-entity tagger.
        guard options.kinds.contains(.names) else { return hits }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = s
        tagger.enumerateTags(
            in: s.startIndex..<s.endIndex, unit: .word, scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, r in
            if tag == .personalName {
                let range = NSRange(r, in: s)
                if !taken.intersects(integersIn: range.lowerBound..<range.upperBound) {
                    hits.append(Hit(kind: .names, node: node, field: field, range: range, text: String(s[r])))
                }
            }
            return true
        }
        return hits
    }

    /// The text a hit's field names on a topic.
    public static func text(of field: String, in n: Node) -> String {
        let parts = field.split(separator: ".")
        let i = parts.count == 2 ? Int(parts[1]).flatMap { n.comments.indices.contains($0) ? $0 : nil } : nil
        switch (parts.first, i) {
        case ("comment"?, let i?): return n.comments[i].text
        case ("author"?, let i?): return n.comments[i].author
        case ("note"?, _): return n.note?.text ?? ""
        default: return n.text
        }
    }

    public static func counts(_ hits: [Hit]) -> [(Kind, Int)] {
        Kind.allCases.map { k in (k, hits.filter { $0.kind == k }.count) }
    }

    /// A masked copy: each accepted hit becomes a bar of █ the same length (at most 12).
    public static func maskedCopy(_ c: Canvas, hits: [Hit], id: CanvasID, options: Options = Options()) -> Canvas {
        var copy = c
        copy.id = id
        copy.title = (c.title.isEmpty ? (c.nodes[c.root]?.text ?? "Map") : c.title) + " (masked)"
        let byField = Dictionary(grouping: hits) { "\($0.node.rawValue)/\($0.field)" }
        for (_, hs) in byField {
            guard let h0 = hs.first, var n = copy.nodes[h0.node] else { continue }
            let parts = h0.field.split(separator: ".")
            let index = parts.count == 2 ? Int(parts[1]).flatMap { n.comments.indices.contains($0) ? $0 : nil } : nil
            var s: NSString
            switch (parts.first, index) {
            case ("comment"?, let i?): s = n.comments[i].text as NSString
            case ("author"?, let i?): s = n.comments[i].author as NSString
            case ("note"?, _): s = (n.note?.text ?? "") as NSString
            default: s = n.text as NSString
            }
            for h in hs.sorted(by: { $0.range.location > $1.range.location })
            where h.range.location + h.range.length <= s.length {
                s = s.replacingCharacters(in: h.range, with: options.mask(h)) as NSString
            }
            switch (parts.first, index) {
            case ("comment"?, let i?): n.comments[i].text = s as String
            case ("author"?, let i?): n.comments[i].author = s as String
            case ("note"?, _): n.note?.text = s as String
            default: n.text = s as String
            }
            n.marks = []
            copy.nodes[h0.node] = n
        }
        return copy
    }
}
