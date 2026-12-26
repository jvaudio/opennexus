import Foundation
import NexusCore

/// Writes JSON in the one canonical form OpenNexus uses on disk, so the same model
/// always produces the same bytes and files diff cleanly in Git:
///
/// - object keys sorted by Unicode code point
/// - two-space indent, `"key": value`, one value per line
/// - empty containers as `{}` and `[]`
/// - integers without a decimal point; other numbers in shortest round-trip form
/// - only `"`, `\` and control characters escaped (UTF-8 kept as is)
/// - LF line endings and a trailing newline
public enum CanonicalJSON {
    public static func data(_ value: JSONValue) -> Data {
        Data(string(value).utf8)
    }

    public static func string(_ value: JSONValue) -> String {
        value.text(isPretty: true) + "\n"
    }

    /// The same form on one line with no spaces: what viewer copies and interactive
    /// exports carry (M43).
    public static func compact(_ value: JSONValue) -> String {
        value.text(isPretty: false)
    }

    public static func parse(_ data: Data) throws -> JSONValue {
        try JSONValue.parse(data)
    }

    static func number(_ n: Double) -> String { JSONValue.numberText(n) }
}
