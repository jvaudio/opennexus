import Foundation

/// Keeps API keys and bearer tokens out of every text an AI error carries (review F5). One
/// implementation for every place: each adapter redacts its errors with the key that request
/// sent (`redact`), Test connection does it again (`ProviderCheck`), and the places that
/// show or save an AI error, which don't know the key, take out anything shaped like one
/// (`line(for:)`).
public enum KeyRedaction {
    /// What a key becomes.
    public static let mark = "[key]"

    /// `text` without the key `secret`: every copy of it, in any letter case, and any word
    /// holding its first or last 8 characters, in any case (a provider may echo part of a key
    /// back). Then anything shaped like a key (`scrub`).
    public static func redact(_ text: String, _ secret: String?) -> String {
        var out = text
        let secret = (secret ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !secret.isEmpty {
            out = out.replacingOccurrences(of: secret, with: mark, options: .caseInsensitive)
            if secret.count >= 12 {
                let ends = [String(secret.prefix(8)), String(secret.suffix(8))]
                out = out.split(separator: " ", omittingEmptySubsequences: false)
                    .map { w in ends.contains { w.range(of: $0, options: .caseInsensitive) != nil } ? mark : String(w) }
                    .joined(separator: " ")
            }
        }
        return scrub(out)
    }

    /// `text` without anything shaped like a key, for a place that doesn't know which key
    /// was sent: a bearer token, a word starting `sk-` (every listed provider's keys do), and
    /// a run of 32 or more letters and digits holding both.
    public static func scrub(_ text: String) -> String {
        scrubShapes(text).replacing(#/[A-Za-z0-9]{32,}/#) { m in
            m.output.contains(where: \.isLetter) && m.output.contains(where: \.isNumber) ? mark : String(m.output)
        }
    }

    /// `text` without bearer tokens and `sk-` words: the shapes no model's name has.
    /// `\b` uses simple word boundaries (between a letter, digit or `_` and anything else):
    /// Swift Regex's default, Unicode's, finds none after `:` or `.` between letters, so it
    /// missed `key:sk-…`, `a.sk-…` and `Authorization:Bearer …` (review of PR 35, F1).
    static func scrubShapes(_ text: String) -> String {
        let bearer = (#/\bbearer\s+\S+/#).ignoresCase().wordBoundaryKind(.simple)
        let sk = (#/\bsk-[A-Za-z0-9_-]{8,}/#).ignoresCase().wordBoundaryKind(.simple)
        return text.replacing(bearer) { _ in "Bearer \(mark)" }.replacing(sk) { _ in mark }
    }

    /// Whether a value starts as a key does (`sk-`, `Bearer`) or holds an `sk-` word or a
    /// bearer token: what no provider's model id looks like, so a value is refused for this
    /// even when a provider lists it.
    public static func hasKeyShape(_ value: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return v.hasPrefix("sk-") || v.hasPrefix("bearer") || scrubShapes(v) != v
    }

    /// Whether a value meant as something else (a model's name) is a key, or holds one: the
    /// shapes of `hasKeyShape`, or a run of 32 or more letters and digits holding both.
    public static func looksLikeKey(_ value: String) -> Bool {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return hasKeyShape(v) || scrub(v) != v
    }

    /// An AI error as a line to show or save: its description without anything shaped like
    /// a key. Every place that shows or saves an AI error goes through here.
    public static func line(for error: any Error) -> String { scrub(error.localizedDescription) }
}

extension ProviderError {
    /// The same error with the key taken out of every text it carries.
    func redacting(_ secret: String?) -> ProviderError {
        func r(_ s: String) -> String { KeyRedaction.redact(s, secret) }
        switch self {
        case .usageLimit(let s): return .usageLimit(r(s))
        case .badRequest(let s): return .badRequest(r(s))
        case .malformedStream(let s): return .malformedStream(r(s))
        case .hostNotAllowed(let s): return .hostNotAllowed(r(s))
        case .unsupported(let s): return .unsupported(r(s))
        case .unreachable(let s): return .unreachable(r(s))
        case .plan(let why): return .plan(why.redacting(secret))
        default: return self
        }
    }

    /// `error` as an adapter passes it on: a provider error with the key that request sent
    /// taken out of its text; cancelling as it is; anything else as `.unreachable`, its
    /// description redacted, so nothing an adapter throws can carry the key.
    static func redacted(_ error: any Error, _ secret: String?) -> any Error {
        if let e = error as? ProviderError { return e.redacting(secret) }
        if error is CancellationError { return error }
        return ProviderError.unreachable(KeyRedaction.redact(String(describing: error), secret))
    }
}
