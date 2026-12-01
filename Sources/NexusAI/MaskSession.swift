import Foundation
import NexusCore

/// Reversible masking for one request to a provider off this Mac. Each distinct email, key,
/// name, phone number or custom match becomes a placeholder a model copies back intact
/// (`[EMAIL_1]`, `[NAME_2]`); the same text gets the same placeholder everywhere in the
/// request. The map from placeholders to originals lives only in this value, for this
/// request: never on disk, in a log or in an error. Everything that comes back is restored
/// before it reaches the document or the screen; a map edit that names a placeholder this
/// request didn't make is dropped, never written. (Settings' preview and masked copies keep
/// `Masker`'s glyphs.)
public struct MaskSession: Sendable {
    /// Masking off: text goes out and comes back as it is (on-device and loopback providers).
    public static let off = MaskSession()

    let options: Masker.Options?
    /// Letters between the kind and the number, chosen so no placeholder can match text
    /// already in the request.
    let tag: String
    private var originals: [String: String] = [:]  // "EMAIL_1" → original
    private var placeholders: [String: String] = [:]  // original → "[EMAIL_1]"
    private var counts: [String: Int] = [:]

    private init() {
        options = nil
        tag = ""
    }

    /// A session for a request made of `texts`.
    public init(options: Masker.Options, texts: [String]) {
        self.options = options
        var tag = ""
        while texts.contains(where: { Self.holds(tag, $0) }) { tag += "Z" }
        self.tag = tag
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

    /// Whether anything was masked.
    public var isActive: Bool { !originals.isEmpty }

    /// A line for the system prompt when placeholders went out.
    public var instruction: String {
        isActive
            ? " Bracketed placeholders such as [\(originals.keys.sorted().first ?? "EMAIL_1")] stand for hidden "
                + "details: copy them exactly when you refer to them, and never make up new ones."
            : ""
    }

    /// `s` with every hit replaced by its placeholder.
    public mutating func mask(_ s: String) -> String {
        guard let options, !s.isEmpty else { return s }
        let hits = Masker.scan(s, node: "n", field: "text", options: options).sorted {
            $0.range.location < $1.range.location
        }
        guard !hits.isEmpty else { return s }
        // Numbered in reading order, replaced from the end so ranges stay valid.
        let marks = hits.map { (range: $0.range, mark: placeholder(for: $0.text, kind: $0.kind)) }
        var out = s as NSString
        for m in marks.reversed() { out = out.replacingCharacters(in: m.range, with: m.mark) as NSString }
        return out as String
    }

    private mutating func placeholder(for text: String, kind: Masker.Kind) -> String {
        if let p = placeholders[text] { return p }
        let word = Self.words[kind] ?? "PRIVATE"
        let n = (counts[word] ?? 0) + 1
        counts[word] = n
        let key = "\(word)_\(tag)\(n)"
        originals[key] = text
        placeholders[text] = "[\(key)]"
        return "[\(key)]"
    }

    /// `s` with the placeholders restored, and whether it held one this request didn't make.
    public func restore(_ s: String) -> (text: String, unresolved: Bool) {
        guard options != nil, s.contains("[") else { return (s, false) }
        let re = Self.pattern(tag)
        var out = s as NSString
        var unresolved = false
        for m in re.matches(in: s, range: NSRange(location: 0, length: out.length)).reversed() {
            let word = (s as NSString).substring(with: m.range(at: 1)).uppercased()
            let n = (s as NSString).substring(with: m.range(at: 2))
            if let original = originals["\(word)_\(tag)\(Int(n).map(String.init) ?? n)"] {
                out = out.replacingCharacters(in: m.range, with: original) as NSString
            } else {
                unresolved = true
            }
        }
        return (out as String, unresolved)
    }

    /// Text for the screen (answers, summaries): restored; a placeholder it can't restore
    /// stays as the model wrote it.
    public func text(_ s: String) -> String { restore(s).text }

    /// Text for the map (a topic title, a parent's or a rename's name): restored, or nil when
    /// it names a placeholder this request didn't make, so the edit is dropped.
    public func title(_ s: String) -> String? {
        let r = restore(s)
        return r.unresolved ? nil : r.text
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
            return session.text(ready)
        }
        defer { pending = "" }
        return session.text(pending)
    }

    /// What's left at the end of the stream.
    public mutating func finish() -> String {
        defer { pending = "" }
        return session.text(pending)
    }
}
