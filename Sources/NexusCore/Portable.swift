#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// Plain-Swift versions of the Foundation calls NexusCore makes that FoundationEssentials
/// leaves out (OPN-151). Apple builds keep calling Foundation; a FoundationEssentials build
/// (the web's WebAssembly core) reaches these through the stand-ins in
/// `FoundationShims.swift`, under Foundation's own names, so the call sites read the same.
/// Everything here compiles on every platform, so the Mac's tests hold each one to the
/// Foundation call it stands in for (`PortableTests`).
enum Portable {
    // MARK: Whitespace

    /// `CharacterSet.whitespaces`: Unicode's space separators (Zs), tab, and the zero-width
    /// space, which Unicode no longer counts as a space but Foundation still does.
    static func isWhitespace(_ c: Unicode.Scalar) -> Bool {
        c == "\t" || c == "\u{200B}" || c.properties.generalCategory == .spaceSeparator
    }

    /// `CharacterSet.newlines`: U+000A to U+000D, U+0085, U+2028 and U+2029.
    static func isNewline(_ c: Unicode.Scalar) -> Bool {
        (0x0A...0x0D).contains(c.value) || c.value == 0x85 || c.value == 0x2028 || c.value == 0x2029
    }

    /// `trimmingCharacters(in: .whitespaces)`, or `.whitespacesAndNewlines` with `newlines`.
    /// By Unicode scalar, as NSString trims: a combining mark after a trimmed space stays.
    static func trimming(_ s: some StringProtocol, newlines: Bool) -> String {
        let text = String(s)
        let scalars = text.unicodeScalars
        func drop(_ c: Unicode.Scalar) -> Bool { isWhitespace(c) || (newlines && isNewline(c)) }
        guard let first = scalars.firstIndex(where: { !drop($0) }), let last = scalars.lastIndex(where: { !drop($0) })
        else { return "" }
        return String(scalars[first...last])
    }

    // MARK: Plain search

    /// Whether a scalar belongs to the character before it, so NSString won't end a match
    /// before it: combining marks, variation selectors, skin tones. NSString does end one
    /// inside CRLF and between flags' halves, which are characters to Swift but not to it.
    static func extendsPrevious(_ c: Unicode.Scalar) -> Bool {
        c.properties.isGraphemeExtend || c.properties.generalCategory == .spacingMark
            || c.properties.isEmojiModifier
    }

    /// Whether NSString refuses a match ending in `last` because `next` follows. Its two
    /// searches differ: `range(of:)` also refuses before a zero-width joiner, but never
    /// after a control character such as a line break; `replacingOccurrences` refuses
    /// before a mark even after a control character, and not before a joiner.
    static func refuses(_ next: Unicode.Scalar, after last: Unicode.Scalar, replacing: Bool) -> Bool {
        if replacing { return extendsPrevious(next) }
        if last.properties.generalCategory == .control { return false }
        return extendsPrevious(next) || next == "\u{200D}"
    }

    /// Where `target` occurs in `s`, left to right without overlaps, as NSString's default
    /// search finds the targets NexusCore looks for: scalar by scalar, never splitting a
    /// letter from its marks. `replacing` picks `replacingOccurrences`'s rule over
    /// `range(of:)`'s (`refuses`).
    static func ranges(of target: some StringProtocol, in s: some StringProtocol, replacing: Bool = false)
        -> [Range<String.Index>]
    {
        let needle = Array(target.unicodeScalars)
        guard !needle.isEmpty else { return [] }
        let scalars = s.unicodeScalars
        var out: [Range<String.Index>] = []
        var i = scalars.startIndex
        while i < scalars.endIndex {
            var j = i
            var k = 0
            while k < needle.count, j < scalars.endIndex, scalars[j] == needle[k] {
                j = scalars.index(after: j)
                k += 1
            }
            if k == needle.count,
                j == scalars.endIndex || !refuses(scalars[j], after: needle[k - 1], replacing: replacing)
            {
                out.append(i..<j)
                i = j
            } else {
                i = scalars.index(after: i)
            }
        }
        return out
    }

    /// `replacingOccurrences(of:with:)` with no options.
    static func replacing(
        _ target: some StringProtocol, with replacement: some StringProtocol, in s: some StringProtocol
    )
        -> String
    {
        let found = ranges(of: target, in: s, replacing: true)
        guard !found.isEmpty else { return String(s) }
        var out = ""
        var at = s.startIndex
        for r in found {
            out.append(contentsOf: s[at..<r.lowerBound])
            out.append(contentsOf: replacement)
            at = r.upperBound
        }
        out.append(contentsOf: s[at...])
        return out
    }

    // MARK: Numbers

    /// `compare(_:options: .numeric)`: runs of ASCII digits compare by value, leading zeros
    /// aside; everything else by UTF-16 unit.
    static func numericCompare(_ a: some StringProtocol, _ b: some StringProtocol) -> ComparisonResult {
        let x = Array(a.utf16)
        let y = Array(b.utf16)
        func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }
        func run(_ u: [UInt16], from i: Int) -> (start: Int, end: Int) {
            var end = i
            while end < u.count, isDigit(u[end]) { end += 1 }
            var start = i
            while start < end - 1, u[start] == 48 { start += 1 }
            return (start, end)
        }
        var i = 0
        var j = 0
        while i < x.count, j < y.count {
            if isDigit(x[i]), isDigit(y[j]) {
                let p = run(x, from: i)
                let q = run(y, from: j)
                let m = p.end - p.start
                let n = q.end - q.start
                if m != n { return m < n ? .orderedAscending : .orderedDescending }
                for (d, e) in zip(x[p.start..<p.end], y[q.start..<q.end]) where d != e {
                    return d < e ? .orderedAscending : .orderedDescending
                }
                i = p.end
                j = q.end
            } else if x[i] != y[j] {
                return x[i] < y[j] ? .orderedAscending : .orderedDescending
            } else {
                i += 1
                j += 1
            }
        }
        if i < x.count { return .orderedDescending }
        if j < y.count { return .orderedAscending }
        return .orderedSame
    }

    /// `String(format: "%0<width>d", n)`: the sign, then the digits padded with zeros so
    /// the whole is at least `width` long.
    static func zeroPadded(_ n: Int, width: Int) -> String {
        let digits = String(n.magnitude)
        let sign = n < 0 ? "-" : ""
        return sign + String(repeating: "0", count: max(0, width - sign.count - digits.count)) + digits
    }

    /// `String(format:)` for the specifiers NexusCore's messages use: `%@`, `%d`, `%i`, `%u`
    /// and `%s` with or without `l`, `ll`, `q` or `z`, positions (`%2$@`) and `%%`. Each
    /// argument is written as its description; anything else is kept as written.
    static func format(_ format: String, _ args: [any CustomStringConvertible]) -> String {
        let s = Array(format.unicodeScalars)
        var out = String.UnicodeScalarView()
        var next = 0
        var i = 0
        func isDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 48 && c.value <= 57 }
        while i < s.count {
            guard s[i] == "%", i + 1 < s.count else {
                out.append(s[i])
                i += 1
                continue
            }
            if s[i + 1] == "%" {
                out.append("%")
                i += 2
                continue
            }
            var j = i + 1
            var position: Int?
            var k = j
            while k < s.count, isDigit(s[k]) { k += 1 }
            if k > j, k < s.count, s[k] == "$" {
                position = Int(String(String.UnicodeScalarView(s[j..<k])))
                j = k + 1
            }
            while j < s.count, "lqz".unicodeScalars.contains(s[j]) { j += 1 }
            guard j < s.count, "@diusD".unicodeScalars.contains(s[j]) else {
                out.append(s[i])
                i += 1
                continue
            }
            let index = position.map { $0 - 1 } ?? next
            if position == nil { next += 1 }
            if index >= 0, index < args.count { out.append(contentsOf: args[index].description.unicodeScalars) }
            i = j + 1
        }
        return String(out)
    }

    // MARK: UTF-16 ranges

    /// Foundation's `NSNotFound`.
    static let notFound = Int.max

    /// `NSString.substring(with:)`.
    static func substring(_ s: String, location: Int, length: Int) -> String {
        let u = s.utf16
        let a = u.index(u.startIndex, offsetBy: location)
        let b = u.index(a, offsetBy: length)
        return String(u[a..<b]) ?? String(decoding: Array(u[a..<b]), as: UTF16.self)
    }

    /// `NSString.replacingCharacters(in:with:)` for several ranges at once, which mustn't
    /// overlap.
    static func replacing(_ s: String, _ edits: [(location: Int, length: Int, with: String)]) -> String {
        var u = Array(s.utf16)
        for e in edits.sorted(by: { $0.location > $1.location }) {
            u.replaceSubrange(e.location..<(e.location + e.length), with: e.with.utf16)
        }
        return String(decoding: u, as: UTF16.self)
    }

    static func utf16Offset(_ i: String.Index, in s: String) -> Int { s.utf16.distance(from: s.startIndex, to: i) }

    // MARK: Regular expressions

    /// `NSRegularExpression` on Swift's own regexes: matched scalar by scalar, with simple
    /// word boundaries and ICU's line anchors (`icuAnchors`). Known differences
    /// are in `PortableTests.wordClassesAreAKnownDifference`.
    struct Pattern {
        let regex: Regex<AnyRegexOutput>

        init(_ pattern: String, caseInsensitive: Bool = false) throws {
            var r = try Regex(icuAnchors(pattern)).matchingSemantics(.unicodeScalar).wordBoundaryKind(.simple)
            if caseInsensitive { r = r.ignoresCase() }
            regex = r
        }

        /// Each match, as UTF-16 ranges: the whole match, then each group, with a location
        /// of `notFound` for a group that took no part. Empty matches included.
        func matches(in s: String) -> [[(location: Int, length: Int)]] {
            s.matches(of: regex).map { m in
                (0..<m.output.count).map { g in
                    guard let r = m.output[g].range else { return (notFound, 0) }
                    let a = utf16Offset(r.lowerBound, in: s)
                    return (a, utf16Offset(r.upperBound, in: s) - a)
                }
            }
        }

        /// `stringByReplacingMatches(in:range:withTemplate:)` over the whole string.
        func replacingMatches(in s: String, template: String) -> String {
            let found = matches(in: s)
            guard !found.isEmpty else { return s }
            return Portable.replacing(
                s,
                found.map { m in
                    (m[0].location, m[0].length, Portable.expand(template, groups: m, in: s))
                })
        }
    }

    /// ICU's line anchors, which Swift's don't match: a line ends before CR LF, CR, LF, VT,
    /// FF, NEL, LS or PS, and never between the CR and LF of a pair. ICU's `$` also matches
    /// before such a break that ends the text; in multiline mode (`(?m)`) `$` matches before
    /// any, and `^` after any but one that ends the text. Each anchor outside a character
    /// class, a `\\Q…\\E` quote or a comment becomes a group that says so: `\\y`, a grapheme
    /// boundary, is how a position between CR and LF is refused without lookbehind, which
    /// Swift's regexes don't have. Multiline mode is followed through `(?m)`, `(?-m)` and
    /// `(?m:…)` to the end of the group it's set in, and free spacing (`(?x)`) likewise, for
    /// its `#` comments.
    static func icuAnchors(_ pattern: String) -> String {
        let breaks = "[\\n\\x0B\\f\\r\\u{85}\\u{2028}\\u{2029}]"
        let dollar = "(?:\\y(?=(?:\\r\\n|\(breaks))?\\z))"
        let lineDollar = "(?:\\y(?=\(breaks)|\\z))"
        let lineCaret = "(?:\\A|\\y^(?!\\z))"

        let p = Array(pattern.unicodeScalars)
        var out = String.UnicodeScalarView()
        // Multiline and free spacing, for each group open at this point, innermost last.
        var modes: [(multiline: Bool, spaced: Bool)] = [(false, false)]
        var i = 0
        var classDepth = 0
        var quoted = false

        /// The flags of `(?flags)` or `(?flags:` at `i` (which is at the `(`): the modes they
        /// make, whether they open a group, and where they end. Nil for any other group.
        func flags(at i: Int) -> (modes: (multiline: Bool, spaced: Bool), opens: Bool, end: Int)? {
            guard i + 2 < p.count, p[i + 1] == "?" else { return nil }
            var m = modes[modes.count - 1]
            var on = true
            var j = i + 2
            while j < p.count {
                switch p[j] {
                case "-": on = false
                case "m": m.multiline = on
                case "x": m.spaced = on
                case ")": return (m, false, j)
                case ":": return (m, true, j)
                default:
                    guard p[j].properties.isAlphabetic, p[j].isASCII else { return nil }
                }
                j += 1
            }
            return nil
        }

        while i < p.count {
            let c = p[i]
            let mode = modes[modes.count - 1]
            if quoted {
                if c == "\\", i + 1 < p.count, p[i + 1] == "E" { quoted = false }
            } else if c == "\\", i + 1 < p.count {
                if p[i + 1] == "Q" { quoted = true }
                out.append(c)
                out.append(p[i + 1])
                i += 2
                continue
            } else if c == "[" {
                classDepth += 1
            } else if c == "]", classDepth > 0 {
                classDepth -= 1
            } else if classDepth > 0 {
                // Inside a class, everything else is a member.
            } else if c == "#", mode.spaced {
                // A comment, to the end of the line.
                while i < p.count, p[i] != "\n" {
                    out.append(p[i])
                    i += 1
                }
                continue
            } else if c == "(", i + 2 < p.count, p[i + 1] == "?", p[i + 2] == "#" {
                // A comment, to the next `)`.
                while i < p.count, p[i] != ")" {
                    out.append(p[i])
                    i += 1
                }
            } else if c == "(" {
                if let f = flags(at: i) {
                    if f.opens { modes.append(f.modes) } else { modes[modes.count - 1] = f.modes }
                    out.append(contentsOf: p[i...f.end])
                    i = f.end + 1
                    continue
                }
                modes.append(mode)
            } else if c == ")" {
                if modes.count > 1 { modes.removeLast() }
            } else if c == "$" {
                out.append(contentsOf: (mode.multiline ? lineDollar : dollar).unicodeScalars)
                i += 1
                continue
            } else if c == "^", mode.multiline {
                out.append(contentsOf: lineCaret.unicodeScalars)
                i += 1
                continue
            }
            if i < p.count { out.append(p[i]) }
            i += 1
        }
        return String(out)
    }

    /// An `NSRegularExpression` template filled in: `$n` is group n, read as up to as many
    /// digits as the group count has (`$12` is group 1 then a 2 when there are fewer than
    /// ten groups) and empty when there's no such group; `\` takes the next character as it
    /// is, and any other `$` is itself.
    static func expand(_ template: String, groups: [(location: Int, length: Int)], in s: String) -> String {
        let t = Array(template.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        func digit(_ c: Unicode.Scalar) -> Int? { c.value >= 48 && c.value <= 57 ? Int(c.value - 48) : nil }
        while i < t.count {
            let c = t[i]
            if c == "\\" {
                if i + 1 < t.count { out.append(t[i + 1]) }
                i += 2
            } else if c == "$", i + 1 < t.count, var n = digit(t[i + 1]) {
                i += 2
                var digits = 1
                while digits < String(max(1, groups.count - 1)).count, i < t.count, let d = digit(t[i]) {
                    n = n * 10 + d
                    digits += 1
                    i += 1
                }
                if n < groups.count, groups[n].location != notFound {
                    out.append(
                        contentsOf: substring(s, location: groups[n].location, length: groups[n].length).unicodeScalars)
                }
            } else {
                out.append(c)
                i += 1
            }
        }
        return String(out)
    }

    /// `NSRegularExpression.escapedPattern(for:)`: a backslash before each of
    /// `$()*+./?[\^{|}` (not `]`).
    static func escapedPattern(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            if "$()*+./?[\\^{|}".unicodeScalars.contains(c) { out.append("\\") }
            out.append(c)
        }
        return String(out)
    }

    // MARK: Dates

    /// `ISO8601DateFormatter` with `.withInternetDateTime`, and `.withFractionalSeconds`
    /// when `fractions` is on, in `zone`.
    static func iso8601(_ d: Date, fractions: Bool = false, zone: TimeZone = .gmt) -> String {
        Date.ISO8601FormatStyle(includingFractionalSeconds: fractions, timeZone: zone).format(d)
    }

    /// The date an `ISO8601DateFormatter` with those options reads from an internet date
    /// time (`2026-10-20T14:03:00Z`, `…+02:00`, `…-0530`, `…+02`), or nil. Fractional seconds
    /// must be there with `fractions` and mustn't be without; they count to the millisecond,
    /// as the formatter counts them. Like it, a day past the month's end or hour 24 rolls
    /// over, and spaces around the text are ignored. Unlike it, nothing looser is read:
    /// not two- or five-digit years, one-digit fields, other digits than 0 to 9, or zone
    /// names; and days before the Gregorian calendar began (October 1582) are counted in it,
    /// not in the Julian calendar (`PortableTests.looseDatesAreAKnownDifference`).
    static func iso8601(_ text: String, fractions: Bool = false) -> Date? {
        var s = Substring(text)
        while s.first == " " { s.removeFirst() }
        while s.last == " " { s.removeLast() }
        let u = Array(s.utf8)
        var i = 0
        func number(_ width: Int) -> Int? {
            guard i + width <= u.count else { return nil }
            var n = 0
            for c in u[i..<(i + width)] {
                guard c >= 48, c <= 57 else { return nil }
                n = n * 10 + Int(c - 48)
            }
            i += width
            return n
        }
        func take(_ c: UInt8) -> Bool {
            guard i < u.count, u[i] == c else { return false }
            i += 1
            return true
        }
        guard let year = number(4), take(45), let month = number(2), take(45), let day = number(2), take(84),
            let hour = number(2), take(58), let minute = number(2), take(58), let second = number(2),
            (1...12).contains(month), (1...31).contains(day), (0...24).contains(hour), (0...59).contains(minute),
            (0...59).contains(second)
        else { return nil }
        var millis = 0
        if fractions {
            guard take(46) else { return nil }
            var digits = 0
            while i < u.count, u[i] >= 48, u[i] <= 57 {
                if digits < 3 { millis = millis * 10 + Int(u[i] - 48) }
                digits += 1
                i += 1
            }
            guard digits > 0 else { return nil }
            while digits < 3 {
                millis *= 10
                digits += 1
            }
        }
        var offset = 0
        if take(90) || take(122) {
            offset = 0
        } else if i < u.count, u[i] == 43 || u[i] == 45 {
            let sign = u[i] == 45 ? -1 : 1
            i += 1
            guard let h = number(2), h <= 23 else { return nil }
            var m = 0
            if i < u.count {
                _ = take(58)
                guard let mm = number(2), mm <= 59 else { return nil }
                m = mm
            }
            offset = sign * (h * 3600 + m * 60)
        } else {
            return nil
        }
        guard i == u.count else { return nil }
        // Days from 1970-01-01 to the civil date (Howard Hinnant's algorithm), so a day past
        // the month's end rolls into the next month.
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
        let seconds = days * 86_400 + hour * 3600 + minute * 60 + second - offset
        return Date(timeIntervalSince1970: Double(seconds) + Double(millis) / 1000)
    }

    // MARK: Files

    /// What a directory enumerator meets under `folder`, depth first in name order: each
    /// item, whether it's a regular file and, for one, its size. Symbolic links are listed,
    /// not followed. Lazy, as the enumerator is: a folder is read only when the walk gets to
    /// it, so a caller that stops early (`readFiles` at a limit) reads no further.
    static func items(under folder: URL) -> Walk { Walk(folder) }

    struct Walk: Sequence, IteratorProtocol {
        typealias Element = (url: URL, isRegularFile: Bool, size: Int)

        /// The folders being walked, outermost first: each with its names, in order, and how
        /// many of them have been given.
        private var stack: [(folder: URL, names: [String], next: Int)] = []

        init(_ folder: URL) { enter(folder) }

        private mutating func enter(_ folder: URL) {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            stack.append((folder, names.sorted(), 0))
        }

        mutating func next() -> Element? {
            while let top = stack.last {
                guard top.next < top.names.count else {
                    stack.removeLast()
                    continue
                }
                stack[stack.count - 1].next += 1
                let url = top.folder.appendingPathComponent(top.names[top.next])
                let attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
                let type = attributes[.type] as? FileAttributeType
                let isFile = type == .typeRegular
                if type == .typeDirectory { enter(url) }
                return (url, isFile, isFile ? Portable.fileSize(attributes[.size]) : 0)
            }
            return nil
        }
    }

    /// A regular file's `.size` attribute as an `Int`. Full Foundation gives an `NSNumber`;
    /// FoundationEssentials alone gives the `UInt` it names, which `as? Int` doesn't take.
    /// A size that can't be read, or doesn't fit in an `Int`, is `Int.max`, so a limit
    /// refuses the file rather than taking it for empty.
    static func fileSize(_ value: Any?) -> Int {
        switch value {
        case let n as Int: n
        case let n as UInt: Int(exactly: n) ?? .max
        case let n as Int64: Int(exactly: n) ?? .max
        case let n as UInt64: Int(exactly: n) ?? .max
        default: .max
        }
    }

    /// The folders directly in `folder`. A symbolic link to a folder isn't one, as a URL's
    /// `isDirectory` has it.
    static func subfolders(of folder: URL) -> [URL] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.map { folder.appendingPathComponent($0) }.filter {
            (try? fm.attributesOfItem(atPath: $0.path)[.type] as? FileAttributeType) == .typeDirectory
        }
    }
}
