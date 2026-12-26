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
        var out = ""
        out.reserveCapacity(4096)
        write(value, isPretty: true, into: &out)
        out.append("\n")
        return out
    }

    /// The same form on one line with no spaces: what viewer copies and interactive
    /// exports carry (M43).
    public static func compact(_ value: JSONValue) -> String {
        var out = ""
        out.reserveCapacity(1 << 16)
        write(value, isPretty: false, into: &out)
        return out
    }

    public static func parse(_ data: Data) throws -> JSONValue {
        try JSONValue.parse(data)
    }

    /// A list or an object that is being written: its values, with their keys, and how many are.
    private struct Open {
        var values: [JSONValue]
        var keys: [String]?
        var at = 0
    }

    /// With a list of what is open and not a function that calls itself: a document may keep what it doesn't
    /// know however deep that is (OPN-499).
    private static func write(_ value: JSONValue, isPretty: Bool, into out: inout String) {
        var open: [Open] = []
        /// Writes a value; one that holds others is begun, and given back to be gone on with.
        func begin(_ value: JSONValue) -> Open? {
            switch value {
            case .null: out.append("null")
            case .bool(let b): out.append(b ? "true" : "false")
            case .number(let n): out.append(number(n))
            case .string(let s): writeString(s, into: &out)
            case .array(let a) where a.isEmpty: out.append("[]")
            case .object(let o) where o.isEmpty: out.append("{}")
            case .array(let a):
                out.append(isPretty ? "[\n" : "[")
                return Open(values: a)
            case .object(let o):
                out.append(isPretty ? "{\n" : "{")
                let keys = o.keys.sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
                return Open(values: keys.map { o[$0]! }, keys: keys)
            }
            return nil
        }
        var current = begin(value)
        while var one = current {
            var inner: Open?
            while inner == nil, one.at < one.values.count {
                if one.at > 0 { out.append(isPretty ? ",\n" : ",") }
                if isPretty { pad(open.count + 1, &out) }
                if let key = one.keys?[one.at] {
                    writeString(key, into: &out)
                    out.append(isPretty ? ": " : ":")
                }
                inner = begin(one.values[one.at])
                one.at += 1
            }
            if let inner {
                open.append(one)
                current = inner
                continue
            }
            if isPretty {
                out.append("\n")
                pad(open.count, &out)
            }
            out.append(one.keys == nil ? "]" : "}")
            current = open.popLast()
        }
    }

    private static func pad(_ level: Int, _ out: inout String) {
        out.append(String(repeating: "  ", count: level))
    }

    static func number(_ n: Double) -> String {
        guard n.isFinite else { return "null" }
        if n == n.rounded(), abs(n) < 9_007_199_254_740_992 {
            return String(Int64(n))
        }
        return "\(n)"
    }

    private static func writeString(_ s: String, into out: inout String) {
        out.append("\"")
        // Copy the runs between escapes whole, not scalar by scalar (SVGs run to megabytes).
        let u = s.utf8
        var run = u.startIndex
        var i = run
        while i != u.endIndex {
            let b = u[i]
            guard b < 0x20 || b == 0x22 || b == 0x5C else {
                i = u.index(after: i)
                continue
            }
            out.append(contentsOf: Substring(s.unicodeScalars[run..<i]))
            switch b {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            default: out.append(String(format: "\\u%04x", b))
            }
            i = u.index(after: i)
            run = i
        }
        out.append(contentsOf: Substring(s.unicodeScalars[run..<u.endIndex]))
        out.append("\"")
    }
}
