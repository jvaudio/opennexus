import Foundation
import NexusCore

/// Reversible masking for one request to a provider off this Mac. Every text the request
/// carries is scanned first, giving one set of hits for the whole request; then every copy
/// of each hit's text, in every field, becomes the same placeholder (`[EMAIL_1]`,
/// `[NAME_2]`), including copies the scanner missed (a name it found in a sentence but not in
/// a short title, or in lower case). The map from placeholders to originals lives only in
/// this value, for this request: never on disk, in a log or in an error. Answers are
/// restored before they reach the document or the screen; a placeholder this request didn't
/// make comes back as `MaskSession.unresolved`, so a map edit naming it can be dropped.
/// (Settings' preview and masked copies keep `Masker`'s glyphs.) Name detection is best
/// effort: a name the tagger finds nowhere in the request isn't masked.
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
    private var counts: [String: Int] = [:]
    /// Every hit's text, longest first, as one pattern (names whole words, any case).
    private var matcher = ""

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
        matcher = found.sorted { $0.text.count > $1.text.count }.map { f -> String in
            let literal = NSRegularExpression.escapedPattern(for: f.text)
            return f.kind == .names ? #"(?<![\p{L}\p{N}])(?i:"# + literal + #")(?![\p{L}\p{N}])"# : literal
        }.joined(separator: "|")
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
        if exact[text] != nil || (kind == .names && names[text.lowercased()] != nil) { return false }
        let word = Self.words[kind] ?? "PRIVATE"
        let n = (counts[word] ?? 0) + 1
        counts[word] = n
        let key = "\(word)_\(tag)\(n)"
        originals[key] = text
        exact[text] = "[\(key)]"
        if kind == .names { names[text.lowercased()] = "[\(key)]" }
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

    /// `s` with every copy of every hit replaced by its placeholder.
    public func mask(_ s: String) -> String {
        guard !matcher.isEmpty, !s.isEmpty, let re = try? NSRegularExpression(pattern: matcher) else { return s }
        let ns = s as NSString
        var out = ns
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() where m.range.length > 0 {
            let hit = ns.substring(with: m.range)
            guard let mark = exact[hit] ?? names[hit.lowercased()] else { continue }
            out = out.replacingCharacters(in: m.range, with: mark) as NSString
        }
        return out as String
    }

    /// A request as it may leave this Mac: every text masked, the strings inside tool-call
    /// arguments too, and the placeholder instruction added to the system prompt.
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

    /// Text for the screen: restored; an unknown placeholder stays as the model wrote it.
    public func text(_ s: String) -> String { restore(s).text }

    /// Text for the map: restored, or nil when it names a placeholder this request didn't make.
    public func title(_ s: String) -> String? {
        let r = restore(s)
        return r.unresolved ? nil : r.text
    }

    // MARK: JSON strings

    static func strings(_ json: String) -> [String]? {
        guard let v = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed]) else {
            return nil
        }
        var out: [String] = []
        func walk(_ v: Any) {
            if let s = v as? String {
                out.append(s)
            } else if let a = v as? [Any] {
                for x in a { walk(x) }
            } else if let o = v as? [String: Any] {
                for x in o.values { walk(x) }
            }
        }
        walk(v)
        return out
    }

    /// `json` with `f` applied to every string value; nil when it isn't JSON.
    static func mapJSON(_ json: String, _ f: (String) -> String) -> String? {
        guard let v = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed]) else {
            return nil
        }
        func convert(_ v: Any) -> Any {
            if let s = v as? String { return f(s) }
            if let a = v as? [Any] { return a.map { convert($0) } }
            if let o = v as? [String: Any] { return o.mapValues { convert($0) } }
            return v
        }
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: convert(v), options: [.fragmentsAllowed, .withoutEscapingSlashes, .sortedKeys])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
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
