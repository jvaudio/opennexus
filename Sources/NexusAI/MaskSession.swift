import Foundation
import NexusCore

/// Reversible masking for one request to a provider off this Mac. Every text the request
/// carries is scanned first, giving one set of hits for the whole request; then every copy
/// of each hit's text, in every field, becomes the same placeholder (`[EMAIL_1]`,
/// `[NAME_2]`), including copies the scanner missed (a name it found in a sentence but not in
/// a short title, or in lower case). In tool-call arguments that means every JSON string,
/// object keys included, and every number, as written (OPN-317). The one exception is a
/// one-word name that is also a common English word ("Will", "Mark", "Grace"): it is masked
/// only where a text uses it as a name, and goes out as written where it's the ordinary word
/// ("we will ship", "with grace") (OPN-316, `NameUse`). The map from placeholders to
/// originals lives only in this value, for this request: never on disk, in a log or in an
/// error. Answers are restored before they reach the document or the screen; a placeholder
/// this request didn't make comes back as `MaskSession.unresolved`, so a map edit naming it
/// can be dropped. (Settings' preview and masked copies keep `Masker`'s glyphs.) Name
/// detection is best effort: a name the tagger finds nowhere in the request isn't masked.
///
/// The system prompt is masked like every other text. Today it is only ever the app's own
/// wording, but `ModelRequest` is public and a later caller (the 0.8 agent) may put document
/// text in it; with common words masked only where they are names, masking our own wording
/// changes nothing in it.
public struct MaskSession: Sendable {
    /// Masking off: text goes out and comes back as it is (on-device and loopback providers).
    public static let off = MaskSession()

    /// What an unknown placeholder becomes in an answer.
    public static let unresolved = "\u{FFFD}"

    let options: Masker.Options?
    /// Letters between the kind and the number, chosen so no placeholder can match text
    /// already in the request.
    let tag: String
    private var originals: [String: String] = [:]  // "EMAIL_1" → original
    private var exact: [String: String] = [:]  // original → "[EMAIL_1]"
    private var names: [String: String] = [:]  // lower-cased name → "[NAME_1]"
    /// One-word names that are also common words, lower-cased: masked only where a text uses
    /// them as a name (OPN-316).
    private var words: Set<String> = []
    /// Lower-cased texts another kind also hit: never added to `words`, whatever is scanned later.
    private var neverJudged: Set<String> = []
    private var counts: [String: Int] = [:]
    /// Every hit's text but `words`, longest first, as one pattern (names whole words, any case).
    private var matcher = ""
    /// `words` as one pattern: whole words, any case, each copy then judged by `NameUse`.
    private var wordMatcher = ""

    private init() {
        options = nil
        tag = ""
    }

    /// A session for a request made of `texts`: all of them are scanned now.
    public init(options: Masker.Options, texts: [String]) {
        self.options = options
        var tag = ""
        while texts.contains(where: { Self.holds(tag, $0) }) { tag += "Z" }
        self.tag = tag
        var found: [(text: String, kind: Masker.Kind)] = []
        for t in texts where !t.isEmpty {
            let hits = Masker.scan(t, node: "n", field: "text", options: options)
            for h in hits.sorted(by: { $0.range.location < $1.range.location }) where h.range.length > 0 {
                if assign(h.text, kind: h.kind) { found.append((h.text, h.kind)) }
            }
        }
        let words = words
        matcher = found.filter { !($0.kind == .names && words.contains($0.text.lowercased())) }
            .sorted { $0.text.count > $1.text.count }.map { f -> String in
                f.kind == .names ? Self.wholeWord(f.text) : NSRegularExpression.escapedPattern(for: f.text)
            }.joined(separator: "|")
        wordMatcher = words.sorted { $0.count > $1.count }.map(Self.wholeWord).joined(separator: "|")
    }

    /// Whether `inner` lies inside `outer` and is shorter.
    static func surrounds(_ outer: NSRange, _ inner: NSRange) -> Bool {
        inner.length < outer.length && NSIntersectionRange(outer, inner).length == inner.length
    }

    /// `text` as a whole word, in any case.
    static func wholeWord(_ text: String) -> String {
        #"(?<![\p{L}\p{N}])(?i:"# + NSRegularExpression.escapedPattern(for: text) + #")(?![\p{L}\p{N}])"#
    }

    static let words: [Masker.Kind: String] = [
        .emails: "EMAIL", .keys: "KEY", .names: "NAME", .phones: "PHONE", .custom: "PRIVATE",
    ]

    /// Placeholders as written, and as a model might mangle them: any case, a space or a
    /// hyphen for the underscore, spaces inside the brackets.
    static func pattern(_ tag: String) -> NSRegularExpression {
        try! NSRegularExpression(
            pattern: #"\[\s*(EMAIL|KEY|NAME|PHONE|PRIVATE)[\s_-]*"# + tag + #"(\d+)\s*\]"#, options: [.caseInsensitive])
    }

    static func holds(_ tag: String, _ s: String) -> Bool {
        pattern(tag).firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// Gives a hit's text its placeholder; false when it already has one.
    private mutating func assign(_ text: String, kind: Masker.Kind) -> Bool {
        // Text another kind also hits (a custom pattern) is masked in every copy, never judged
        // by use, whichever came first.
        if kind != .names {
            neverJudged.insert(text.lowercased())
            words.remove(text.lowercased())
        }
        if exact[text] != nil || (kind == .names && names[text.lowercased()] != nil) { return false }
        let word = Self.words[kind] ?? "PRIVATE"
        let n = (counts[word] ?? 0) + 1
        counts[word] = n
        let key = "\(word)_\(tag)\(n)"
        originals[key] = text
        exact[text] = "[\(key)]"
        if kind == .names {
            names[text.lowercased()] = "[\(key)]"
            if !neverJudged.contains(text.lowercased()), NameUse.isCommonWord(text) {
                words.insert(text.lowercased())
            }
        }
        return true
    }

    /// Whether anything was masked.
    public var isActive: Bool { !originals.isEmpty }

    /// How many items were masked: one per placeholder, however often its text occurs. A
    /// count only, which says nothing of the text (`ModelEvent.masked`).
    public var count: Int { originals.count }

    /// A line for the system prompt when placeholders went out.
    public var instruction: String {
        isActive
            ? " Bracketed placeholders such as [\(originals.keys.sorted().first ?? "EMAIL_1")] stand for hidden "
                + "details: copy them exactly when you refer to them, and never make up new ones."
            : ""
    }

    /// `s` with every copy of every hit replaced by its placeholder; a name that is also a
    /// common word, only where `s` uses it as a name.
    public func mask(_ s: String) -> String {
        guard !s.isEmpty, !(matcher.isEmpty && wordMatcher.isEmpty) else { return s }
        let ns = s as NSString
        let all = NSRange(location: 0, length: ns.length)
        var edits: [(range: NSRange, mark: String)] = []
        if !matcher.isEmpty, let re = try? NSRegularExpression(pattern: matcher) {
            for m in re.matches(in: s, range: all) where m.range.length > 0 {
                let hit = ns.substring(with: m.range)
                if let mark = exact[hit] ?? names[hit.lowercased()] { edits.append((m.range, mark)) }
            }
        }
        if !wordMatcher.isEmpty, let re = try? NSRegularExpression(pattern: wordMatcher) {
            // A copy an edit already covers, or crosses, keeps that edit. A copy with a shorter
            // hit inside it ("ace" in "Grace") is masked whole, in place of that hit, even where
            // it reads as the ordinary word: otherwise the rest of the name ("Gr") would go out.
            let copies = re.matches(in: s, range: all).map(\.range).filter { r in
                r.length > 0
                    && !edits.contains { NSIntersectionRange($0.range, r).length > 0 && !Self.surrounds(r, $0.range) }
            }
            if !copies.isEmpty {
                let use = NameUse(s)
                for r in copies {
                    let inside = edits.contains { Self.surrounds(r, $0.range) }
                    guard inside || use.isName(r), let mark = names[ns.substring(with: r).lowercased()] else {
                        continue
                    }
                    edits.removeAll { Self.surrounds(r, $0.range) }
                    edits.append((r, mark))
                }
            }
        }
        var out = ns
        for e in edits.sorted(by: { $0.range.location > $1.range.location }) {
            out = out.replacingCharacters(in: e.range, with: e.mark) as NSString
        }
        return out as String
    }

    /// A request as it may leave this Mac: every text masked, the strings (keys too) and
    /// numbers inside tool-call arguments too, and the placeholder instruction added to the
    /// system prompt.
    public func mask(_ r: ModelRequest) -> ModelRequest {
        var out = r
        out.system = mask(r.system) + instruction
        out.messages = r.messages.map { m in
            var c = m
            c.text = mask(m.text)
            c.toolCalls = m.toolCalls.map { call in
                var t = call
                t.arguments = Self.mapJSON(call.arguments) { mask($0) } ?? mask(call.arguments)
                return t
            }
            return c
        }
        return out
    }

    /// Every text a request carries, for the session's scan.
    public static func texts(_ r: ModelRequest) -> [String] {
        var out = [r.system]
        for m in r.messages {
            out.append(m.text)
            for c in m.toolCalls { out += strings(c.arguments) ?? [c.arguments] }
        }
        return out
    }

    /// `s` with the placeholders restored, and whether it held one this request didn't make.
    public func restore(_ s: String) -> (text: String, unresolved: Bool) {
        let r = restore(s, unknown: nil)
        return (r.0, r.1)
    }

    private func restore(_ s: String, unknown: String?) -> (String, Bool) {
        guard options != nil, s.contains("[") else { return (s, false) }
        let re = Self.pattern(tag)
        let ns = s as NSString
        var out = ns
        var unresolved = false
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let word = ns.substring(with: m.range(at: 1)).uppercased()
            let n = ns.substring(with: m.range(at: 2))
            if let original = originals["\(word)_\(tag)\(Int(n).map(String.init) ?? n)"] {
                out = out.replacingCharacters(in: m.range, with: original) as NSString
            } else {
                unresolved = true
                if let unknown { out = out.replacingCharacters(in: m.range, with: unknown) as NSString }
            }
        }
        return (out as String, unresolved)
    }

    /// An answer's text restored, an unknown placeholder marked `unresolved`.
    public func restored(_ s: String) -> String { restore(s, unknown: Self.unresolved).0 }

    /// Tool-call arguments restored string by string, so an original with quotes in it
    /// keeps the JSON valid.
    public func restoredArguments(_ json: String) -> String {
        Self.mapJSON(json) { restored($0) } ?? restored(json)
    }

    /// A reply asked for as one JSON object (`ModelRequest.expectsJSON`, a model without
    /// tools): restored string by string inside the object, so an original with a quote or a
    /// backslash keeps it valid (OPN-317); the text around the object, and a reply with no
    /// object in it, restored as text.
    public func restoredReply(_ s: String) -> String {
        guard let open = s.firstIndex(of: "{"), let close = s.lastIndex(of: "}"), open < close,
            let object = Self.mapJSON(String(s[open...close]), { restored($0) })
        else { return restored(s) }
        return restored(String(s[..<open])) + object + restored(String(s[s.index(after: close)...]))
    }

    /// Text for the screen: restored; an unknown placeholder stays as the model wrote it.
    public func text(_ s: String) -> String { restore(s).text }

    /// Text for the map: restored, or nil when it names a placeholder this request didn't make.
    public func title(_ s: String) -> String? {
        let r = restore(s)
        return r.unresolved ? nil : r.text
    }

    // MARK: JSON strings

    /// Every string in `json`, object keys included, and every number's literal as written,
    /// in order: the texts a request's tool-call arguments carry. Nil when it isn't JSON.
    static func strings(_ json: String) -> [String]? {
        var out: [String] = []
        let seen = mapJSON(json) { s in
            out.append(s)
            return s
        }
        return seen == nil ? nil : out
    }

    /// `json` with `f` applied to every string, object keys included, and to every number's
    /// literal; a number `f` changes becomes a string ("[PHONE_1]"). Everything else is kept
    /// as written: order, spacing and the other numbers' digits. Nil when it isn't JSON.
    static func mapJSON(_ json: String, _ f: (String) -> String) -> String? {
        let bytes = Array(json.utf8)
        guard (try? JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed])) != nil else {
            return nil
        }
        let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\")
        let digits = Set("0123456789+-.eE".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == quote {
                // A string: to the next quote not escaped. (No byte of a multi-byte UTF-8
                // character is a quote or a backslash.)
                var j = i + 1
                while j < bytes.count, bytes[j] != quote { j += bytes[j] == backslash ? 2 : 1 }
                guard j < bytes.count,
                    let s =
                        (try? JSONSerialization.jsonObject(
                            with: Data(bytes[i...j]), options: [.fragmentsAllowed])) as? String
                else { return nil }
                let mapped = f(s)
                if mapped == s {
                    out += bytes[i...j]
                } else {
                    guard let encoded = encode(mapped) else { return nil }
                    out += encoded
                }
                i = j + 1
            } else if b == UInt8(ascii: "-") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(b) {
                var j = i
                while j < bytes.count, digits.contains(bytes[j]) { j += 1 }
                let literal = String(decoding: bytes[i..<j], as: UTF8.self)
                let mapped = f(literal)
                if mapped == literal {
                    out += bytes[i..<j]
                } else {
                    guard let encoded = encode(mapped) else { return nil }
                    out += encoded
                }
                i = j
            } else {
                out.append(b)
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// `s` as a JSON string literal.
    static func encode(_ s: String) -> [UInt8]? {
        (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes]))
            .map(Array.init)
    }
}

/// Restores a streamed answer piece by piece. A tail that could be the start of a
/// placeholder split across pieces is held back until the next piece, or the end.
public struct StreamRestorer: Sendable {
    let session: MaskSession
    private var pending = ""

    public init(_ session: MaskSession) { self.session = session }

    /// The restored text these pieces complete.
    public mutating func feed(_ piece: String) -> String {
        pending += piece
        guard session.options != nil else {
            defer { pending = "" }
            return pending
        }
        if let open = pending.lastIndex(of: "["), !pending[open...].contains("]"),
            pending.distance(from: open, to: pending.endIndex) <= 40
        {
            let ready = String(pending[..<open])
            pending = String(pending[open...])
            return session.restored(ready)
        }
        defer { pending = "" }
        return session.restored(pending)
    }

    /// What's left at the end of the stream.
    public mutating func finish() -> String {
        defer { pending = "" }
        return session.restored(pending)
    }
}
