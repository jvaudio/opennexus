import Foundation

/// Finds the `case`s of `switch`es in Swift source that name one of a set of words (D776):
/// `.flowchart`, `DiagramType.flowchart` or `"flowchart"` in a case's pattern. Names in a case's
/// body, in a `where` clause, in an enum's own cases and in an `if case` aren't a switch's.
/// Enough of Swift's syntax for this repository's sources, read as bytes for speed.
enum SwitchScan {
    struct Hit: Hashable {
        /// What the switch switches on, as written, without its spaces.
        var subject: String
        var name: String
    }

    private enum Kind { case word, quotedWord, string, mark }

    private struct Token {
        var kind: Kind
        var text: String

        func isMark(_ s: String) -> Bool { kind == .mark && text == s }
    }

    static func hits(in code: String, naming names: Set<String>) -> [Hit] {
        let t = tokens(code)
        var out: [Hit] = []
        // Each open brace: the subject of the switch it opens, or nil for any other.
        var open: [String?] = []
        var i = 0
        func after(_ s: String) -> Bool { i > 0 && t[i - 1].isMark(s) }
        func afterWord(_ s: Set<String>) -> Bool { i > 0 && t[i - 1].kind == .word && s.contains(t[i - 1].text) }
        /// Moves to the first `end` outside brackets, calling `each` on the way.
        func scan(to end: String, _ each: (Token) -> Bool) {
            var depth = 0
            while i < t.count {
                if t[i].isMark("(") || t[i].isMark("[") { depth += 1 }
                if t[i].isMark(")") || t[i].isMark("]") { depth -= 1 }
                if depth == 0, t[i].isMark(end) { return }
                if !each(t[i]) { return }
                i += 1
            }
        }
        while i < t.count {
            let token = t[i]
            if token.kind == .word, token.text == "switch", !after(".") {
                i += 1
                var subject = ""
                scan(to: "{") {
                    subject += $0.kind == .string ? "\"\($0.text)\"" : $0.text
                    return true
                }
                open.append(subject)
            } else if token.isMark("{") {
                open.append(nil)
            } else if token.isMark("}") {
                _ = open.popLast()
            } else if token.kind == .word, token.text == "case", let subject = open.last ?? nil,
                !after(","), !afterWord(["if", "guard", "while", "for"])
            {
                i += 1
                scan(to: ":") {
                    if $0.kind == .word, $0.text == "where" { return false }
                    let named = $0.kind == .string || ($0.kind != .mark && after("."))
                    if named, names.contains($0.text) { out.append(Hit(subject: subject, name: $0.text)) }
                    return true
                }
                continue
            }
            i += 1
        }
        return out
    }

    private static func tokens(_ code: String) -> [Token] {
        let b = Array(code.utf8)
        var out: [Token] = []
        var i = 0
        func at(_ s: StaticString, _ k: Int) -> Bool {
            guard k + s.utf8CodeUnitCount <= b.count else { return false }
            for n in 0..<s.utf8CodeUnitCount where b[k + n] != s.utf8Start[n] { return false }
            return true
        }
        func text(_ r: Range<Int>) -> String { String(decoding: b[r], as: UTF8.self) }
        func isWord(_ c: UInt8) -> Bool {
            c == 0x5F || c == 0x60 || (0x30...0x39).contains(c) || (0x41...0x5A).contains(c)
                || (0x61...0x7A).contains(c) || c >= 0x80
        }
        /// A regex literal can only start where a value can, so `a / b` isn't one.
        func valueStarts() -> Bool {
            guard let last = out.last else { return true }
            return last.kind == .mark ? "(,=:{[".contains(last.text) : last.kind == .word && last.text == "return"
        }
        while i < b.count {
            let c = b[i]
            if c == 0x20 || (0x09...0x0D).contains(c) {
                i += 1
            } else if at("//", i) {
                while i < b.count, b[i] != 0x0A { i += 1 }
            } else if at("/*", i) {
                i += 2
                while i < b.count, !at("*/", i) { i += 1 }
                i += 2
            } else if c == 0x22 || at("#\"", i) {
                // `"…"`, `"""…"""` and `#"…"#`, with any interpolation inside.
                let raw = c != 0x22
                let long = at("\"\"\"", raw ? i + 1 : i)
                let start = i + (raw ? 1 : 0) + (long ? 3 : 1)
                func closes(_ k: Int) -> Bool {
                    long ? at("\"\"\"", k) && (!raw || at("#", k + 3)) : at("\"", k) && (!raw || at("#", k + 1))
                }
                var k = start
                var depth = 0
                var end: Int?
                while k < b.count {
                    if depth == 0, closes(k) {
                        end = k
                        break
                    }
                    if !raw, b[k] == 0x5C {
                        if at("(", k + 1) { depth += 1 }
                        k += 2
                        continue
                    }
                    if depth > 0, b[k] == 0x28 { depth += 1 }
                    if depth > 0, b[k] == 0x29 { depth -= 1 }
                    if !long, b[k] == 0x0A { break }
                    k += 1
                }
                if let end {
                    out.append(Token(kind: .string, text: text(start..<end)))
                    i = end + (long ? 3 : 1) + (raw ? 1 : 0)
                } else {
                    i += 1
                }
            } else if c == 0x2F, i + 1 < b.count, !" =\n)".utf8.contains(b[i + 1]), valueStarts() {
                // `/…/`, on one line.
                var k = i + 1
                while k < b.count, b[k] != 0x2F, b[k] != 0x0A { k += b[k] == 0x5C ? 2 : 1 }
                out.append(Token(kind: .mark, text: "/"))
                i = k < b.count && b[k] == 0x2F ? k + 1 : i + 1
            } else if isWord(c) {
                let start = i
                while i < b.count, isWord(b[i]) { i += 1 }
                let quoted = c == 0x60
                out.append(
                    Token(kind: quoted ? .quotedWord : .word, text: quoted ? text(start + 1..<i - 1) : text(start..<i)))
            } else {
                out.append(Token(kind: .mark, text: text(i..<i + 1)))
                i += 1
            }
        }
        return out
    }
}
