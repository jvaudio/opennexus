import Foundation
import Testing

@testable import NexusCore

/// SplitMix64: seeded, so every failure reproduces.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Random strings of the pieces given, up to `length` pieces each.
private func corpus(_ pieces: [String], count: Int, length: Int = 10, seed: UInt64) -> [String] {
    var rng = Seeded(seed)
    return (0..<count).map { _ in
        (0..<Int.random(in: 0...length, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
    }
}

/// Text that trips string APIs: CRLF, combining marks, flags, skin tones, ZWJ sequences,
/// Hangul jamo, astral letters, and every kind of space.
private let tricky = [
    "a", "B", "e", "é", "e\u{301}", "\u{301}", "\u{20DD}", "\r", "\n", "\r\n", "\t", " ", "\u{A0}", "\u{2003}",
    "\u{3000}", "\u{85}", "\u{2028}", "\u{200B}", "\u{FEFF}", "🇫", "🇷", "👍", "🏽", "\u{200D}", "👩‍💻", "ᄀ", "ᅡ", "한",
    "𝒜", "1", "٣", "\"", ";", "|", "\\", ":", "=", "!", "≠", ",", "#", "·", "&", "-", "_", "@", "$",
]

@Suite struct PortableTests {
    // MARK: Whitespace

    /// Every Unicode scalar is in or out of the two sets exactly as Foundation has it.
    @Test func whitespaceSetsAreFoundations() {
        var differ: [UInt32] = []
        for v in UInt32(0)...0x10FFFF {
            guard let c = Unicode.Scalar(v) else { continue }
            if CharacterSet.whitespaces.contains(c) != Portable.isWhitespace(c)
                || CharacterSet.whitespacesAndNewlines.contains(c)
                    != (Portable.isWhitespace(c) || Portable.isNewline(c))
            {
                differ.append(v)
            }
        }
        #expect(differ.isEmpty, "differ at \(differ.prefix(20).map { String($0, radix: 16) })")
    }

    @Test func trimmingIsFoundations() {
        for s in corpus(tricky, count: 4000, seed: 1) {
            #expect(
                Portable.trimming(s, newlines: false) == s.trimmingCharacters(in: .whitespaces), "\(s.debugDescription)"
            )
            #expect(
                Portable.trimming(s, newlines: true) == s.trimmingCharacters(in: .whitespacesAndNewlines),
                "\(s.debugDescription)")
            let sub = s.dropFirst()
            #expect(Portable.trimming(sub, newlines: true) == sub.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    // MARK: Plain search

    /// Every target and replacement NexusCore passes to `replacingOccurrences(of:with:)`.
    static let replacements = [
        (" : ", ": "), ("\"", "#quot;"), ("\n", "<br/>"), ("\n", " "), (";", "#59;"), ("|", "#124;"),
        ("\"", "\"\""), ("\\", "\\\\"), ("|", "\\|"),
    ]

    @Test func replacingIsFoundations() {
        let texts = corpus(tricky + [" : ", "#quot;"], count: 3000, seed: 2)
        for (target, with) in Self.replacements {
            for s in texts {
                #expect(
                    Portable.replacing(target, with: with, in: s) == s.replacingOccurrences(of: target, with: with),
                    "\(target.debugDescription) in \(s.debugDescription)")
            }
        }
    }

    /// `NodeFilter.parse`'s tokens, found where Foundation finds them.
    @Test func rangeOfIsFoundations() {
        for s in corpus(tricky + ["!=", "≠"], count: 3000, seed: 3) {
            for token in ["≠", "!=", ":", "="] {
                let ours = Portable.ranges(of: token, in: s).first
                let theirs = s.range(of: token)
                #expect(
                    ours.map { Portable.utf16Offset($0.lowerBound, in: s) }
                        == theirs.map { s.utf16.distance(from: s.startIndex, to: $0.lowerBound) },
                    "\(token) in \(s.debugDescription)")
                #expect(
                    ours.map { Portable.utf16Offset($0.upperBound, in: s) }
                        == theirs.map { s.utf16.distance(from: s.startIndex, to: $0.upperBound) })
            }
        }
    }

    /// Known difference: Foundation matches canonically equivalent text, the stand-in only
    /// the same scalars. A `≠` typed as `=` and a combining long solidus is the one case
    /// NexusCore's targets could meet; nobody types that.
    @Test func decomposedNotEqualIsAKnownDifference() {
        let s = "status =\u{338} Open"
        #expect(s.range(of: "≠") != nil)
        #expect(Portable.ranges(of: "≠", in: s).isEmpty)
        #expect(Portable.ranges(of: "=", in: s).isEmpty, "nor does it split the = from its mark")
    }

    // MARK: Numbers

    @Test func numericCompareIsFoundations() {
        let ids =
            corpus(
                ["n", "c", "t", "0", "1", "2", "9", "00", "10", "a", "B", "_", "-", ".", " ", "é", "Z"], count: 600,
                length: 8, seed: 4)
            + ["n99999999999999999999", "n100000000000000000000", "n01", "n1", "n001", "", "n", "n1a"]
        for a in ids {
            for b in ids.prefix(120) {
                #expect(Portable.numericCompare(a, b) == a.compare(b, options: .numeric), "\(a) vs \(b)")
            }
        }
    }

    @Test func zeroPaddingIsFoundations() {
        for n in Array(-1100...1100) + [99_999, 123_456, -123_456, Int(Int32.max), Int(Int32.min) + 1] {
            for width in [2, 4] {
                #expect(Portable.zeroPadded(n, width: width) == String(format: "%0\(width)d", n), "\(n) at \(width)")
            }
        }
    }

    /// Every message format NexusCore writes, and the specifiers around them.
    @Test func formatIsFoundations() {
        let one: [(String, [any CVarArg & CustomStringConvertible])] = [
            ("“%@”", ["Pay"]),
            ("%@ goes from %@ straight to %@. %@", ["Flow", "Customer", "Orders", "Add a process."]),
            ("The flow from %@ to %@ has no label.", ["A", "B"]),
            ("%@ has no incoming flow, so nothing ever writes to it.", ["Store"]),
            ("missing %@", ["a, b"]), ("%@’s next level has %@.", ["P", "extra x"]),
            ("%lld branch", [1]), ("%lld branches", [12]), ("Topics can nest %lld levels deep", [Canvas.maxDepth]),
            ("summary %@ reuses a topic", ["s1"]), ("%2$@ before %1$@", ["one", "two"]), ("%d%% done", [50]),
            ("%ld and %i and %u", [1, -2, 3]), ("%@ é 👍 %lld", ["x", -7]), ("%1$@ %1$@", ["twice"]),
        ]
        for (f, args) in one {
            #expect(Portable.format(f, args) == String(format: f, arguments: args), "\(f)")
        }
    }

    // MARK: UTF-16 ranges

    @Test func utf16EditsAreNSStrings() {
        var rng = Seeded(5)
        for s in corpus(tricky, count: 2000, seed: 6) {
            let ns = s as NSString
            // Ranges on character boundaries, as regex matches and formulas give them.
            var bounds = [0]
            var i = s.startIndex
            while i < s.endIndex {
                i = s.index(after: i)
                bounds.append(s.utf16.distance(from: s.startIndex, to: i))
            }
            let a = bounds.randomElement(using: &rng)!
            let b = bounds.filter { $0 >= a }.randomElement(using: &rng)!
            let r = NSRange(location: a, length: b - a)
            #expect(Portable.substring(s, location: a, length: b - a) == ns.substring(with: r))
            #expect(
                Portable.replacing(s, [(a, b - a, "«x»")]) == ns.replacingCharacters(in: r, with: "«x»"),
                "\(s.debugDescription) at \(r)")
        }
    }

    // MARK: Regular expressions

    /// Patterns without `\\w` or `\\b`: NexusCore's own (the mention pattern, the type
    /// package checks) and the shapes people search with.
    static let patterns =
        [
            "a", "a+", "a*", "(a)(b)?", "\\d{2,}", "colou?r", "^T", "x$", ".", "\\s+", "(?:ab)+", "[^a-z ]", "é",
            "\\p{L}+", "a|b", "\\.", "@([\\p{L}\\p{N}][\\p{L}\\p{N} _·&-]*)", "^[a-z][A-Za-z0-9]*$",
            "^[0-9]+\\.[0-9]+\\.[0-9]+$", "^#[0-9A-Fa-f]{6}$", "^[A-Za-z]+\\.[A-Za-z]+$", "[A-Z][a-z]+",
        ] + anchorPatterns

    /// Line anchors, in and out of multiline mode, scoped, quoted, in classes and comments.
    static let anchorPatterns = [
        "$", "^", "^$", "x$", "\\r$", "\\r?$", "[\\s\\S]$", ".$", "\\n^", "(?m)$", "(?m)^", "(?m)^$", "(?m)^x$",
        "(?m)\\r$", "(?m)[\\s\\S]$", "(?m)^.", "(?m)\\n^", "(?m:x$)|y$", "(?m)(?-m:x$)", "(?m)(?:x$)", "(x(?m))$",
        "(?m)(a|x)$", "(?im)^X$", "[$^]", "\\$", "\\Q$\\E", "(?#$)x$", "(?x) x $ # cost $5\n", "(?m)(?x) ^ x # ^\n $",
    ]

    /// Patterns with `\\w` or `\\b`, held to ICU on Latin text (`latin`).
    static let wordPatterns = ["\\bwor", "wor\\b", "[A-Z]\\w+", "(\\w+)@(\\w+)", "\\b(?:a\\.b)\\b", "\\W+", "\\B"]

    /// Letters (accented ones precomposed), underscores, punctuation and spaces. No digits:
    /// see `wordClassesAreAKnownDifference`.
    static let latin = corpus(
        ["wor", "word", "café", "Été", "x_y", "T", "a", "b", " ", ".", ",", "'", "-", "@", "!", "\n"],
        count: 300, seed: 9)

    static let subjects =
        [
            "Hello World", "Café au lait", "naïve résumé", "ID n12 and n2", "a\r\nb", "🇫🇷 flag 👍🏽 ok",
            "ÉCOLE école", "x\n", "Tx", "ab abab ba", "ask @Churn risks and @Q3 plan·b", "dfd", "flowChart2",
            "1.2.3", "1.2.3\n", "#A0b1C2", "mind.map", "word world sword", "x@y and me@here", "", "aaa",
        ] + corpus(tricky + ["wor", "ab", "T", "x", "@", "12"], count: 150, seed: 7) + lines

    /// Text of every line break ICU knows, alone and in pairs, for the anchors.
    static let lines =
        ["\n", "\r\n", "x\r\n", "x\r", "\r\r\n", "x\u{0B}", "x\u{0C}y\u{0C}"]
        + corpus(
            ["x", "y", "a", "\r", "\n", "\r\n", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}", "$"], count: 150,
            seed: 11)

    private static func ranges(_ m: NSTextCheckingResult) -> [Int] {
        (0..<m.numberOfRanges).flatMap { [m.range(at: $0).location, m.range(at: $0).length] }
    }

    @Test(arguments: [false, true]) func regexMatchesAreICUs(caseInsensitive: Bool) throws {
        try Self.compare(Self.patterns, on: Self.subjects, caseInsensitive: caseInsensitive)
    }

    @Test(arguments: [false, true]) func wordClassesAreICUsOnLatinText(caseInsensitive: Bool) throws {
        try Self.compare(Self.wordPatterns, on: Self.latin, caseInsensitive: caseInsensitive)
    }

    /// Known differences, on a FoundationEssentials build only: Swift's `\\w` leaves out
    /// combining marks, joiners and digits other than 0 to 9, which ICU's includes, and its
    /// simple word boundary takes every digit for a non-word character, so it falls between
    /// a digit and a letter and not between a space and a digit. Swift's regexes have no
    /// lookbehind to rebuild ICU's boundary from. So `\\w` searches differ beside those
    /// characters, and whole-word searches beside digits (a whole-word "12" isn't found in
    /// "a 12 b"). Pinned here so a Swift change shows.
    @Test func wordClassesAreAKnownDifference() throws {
        for (p, s) in [
            ("\\w+", "e\u{301}x"), ("\\w+", "a\u{200D}b"), ("\\w+", "a٣b"), ("\\bwor", "1wor"), ("\\b12\\b", "a 12 b"),
        ] {
            let icu = try NSRegularExpression(pattern: p).matches(
                in: s, range: NSRange(location: 0, length: s.utf16.count))
            let ours = try Portable.Pattern(p).matches(in: s)
            #expect(icu.map(Self.ranges) != ours.map { $0.flatMap { [$0.location, $0.length] } }, "/\(p)/ on \(s)")
        }
    }

    /// The cases the anchors' rewrite was fixed for, by name: `$` isn't between the CR and LF
    /// of a pair, so `\\r$` finds nothing in "x\\r\\n" and replacing it changes nothing;
    /// multiline `$` and `^` work at every line, in a scope or not; and a final VT or FF
    /// is a line break.
    @Test func anchorsAreICUs() throws {
        for (p, s, expected) in [
            ("\\r$", "x\r\n", [[Int]]()), ("\\r?$", "x\r\n", [[1, 0], [3, 0]]), ("(?m)^x$", "x\ny", [[0, 1]]),
            ("(?m:x$)", "x\ny", [[0, 1]]), ("(?m)(?-m:x$)", "x\ny", []), ("(?m)\\r$", "x\r\ny", []),
            ("(?m)^", "a\r\nb\n", [[0, 0], [3, 0]]), ("$", "x\u{0C}", [[1, 0], [2, 0]]),
        ] {
            let icu = try NSRegularExpression(pattern: p)
                .matches(in: s, range: NSRange(location: 0, length: s.utf16.count)).map(Self.ranges)
            let ours = try Portable.Pattern(p).matches(in: s).map { $0.flatMap { [$0.location, $0.length] } }
            #expect(icu == expected, "ICU: /\(p)/ on \(s.debugDescription)")
            #expect(ours == expected, "/\(p)/ on \(s.debugDescription)")
        }
        #expect(try Portable.Pattern("\\r$").replacingMatches(in: "x\r\n", template: "") == "x\r\n")
    }

    private static func compare(_ patterns: [String], on subjects: [String], caseInsensitive: Bool) throws {
        for p in patterns {
            let icu = try NSRegularExpression(pattern: p, options: caseInsensitive ? [.caseInsensitive] : [])
            let ours = try Portable.Pattern(p, caseInsensitive: caseInsensitive)
            for s in subjects {
                let theirs = icu.matches(in: s, range: NSRange(location: 0, length: s.utf16.count)).map(Self.ranges)
                let mine = ours.matches(in: s).map { $0.flatMap { [$0.location, $0.length] } }
                #expect(mine == theirs, "/\(p)/ on \(s.debugDescription)")
            }
        }
    }

    static let templates = [
        "[$1]", "[$]", "[$x]", "[$9]", "[$12]", "[$1$2]", "[\\$1]", "[\\\\]", "[\\n]", "[${n}]", "[x\\]", "$0$0", "$01",
        "-",
    ]

    @Test func templatesAreICUs() throws {
        for p in ["(a)(b)?", "a*", "(\\w+)@(\\w+)", "(?:ab)+", "(c)(o)(l)(o)(u)(r)(s)(x)?(y)?(z)?(q)?(w)?"] {
            let icu = try NSRegularExpression(pattern: p)
            let ours = try Portable.Pattern(p)
            for s in Self.subjects.prefix(40) + ["colours", "baac"] {
                for t in Self.templates + ["$10", "$11", "$12x", "$13", "$99", "$123", "$100", "$012"] {
                    #expect(
                        ours.replacingMatches(in: s, template: t)
                            == icu.stringByReplacingMatches(
                                in: s, range: NSRange(location: 0, length: s.utf16.count), withTemplate: t),
                        "/\(p)/ \(t.debugDescription) on \(s.debugDescription)")
                }
            }
        }
    }

    /// Find's literal queries, escaped and wrapped in word boundaries as `TextSearch` does.
    @Test func literalSearchIsICUs() throws {
        var ascii = ""
        for v in 32..<127 { ascii.unicodeScalars.append(Unicode.Scalar(UInt8(v))) }
        #expect(Portable.escapedPattern(ascii + "\t\n·é") == NSRegularExpression.escapedPattern(for: ascii + "\t\n·é"))
        let queries = [
            "a.b", "(x)", "$5", "C++", "a|b", "[1]", "?", "^", "wor", "é", "e\u{301}", "\\d", "{2}", "/", "x y",
        ]
        let texts =
            ["a.b axb", "(x) x", "costs $5.", "C++ and C", "a|b ab", "[1] 1", "why?", "^up", "word wor sword"]
            + ["café", "cafe\u{301}", "\\d 1", "{2}", "a/b", "x y xy"]
        for q in queries {
            for whole in [false, true] {
                for ci in [false, true] {
                    var p = Portable.escapedPattern(q)
                    if whole { p = "\\b(?:\(p))\\b" }
                    let icu = try NSRegularExpression(pattern: p, options: ci ? [.caseInsensitive] : [])
                    let ours = try Portable.Pattern(p, caseInsensitive: ci)
                    for s in texts {
                        let theirs = icu.matches(in: s, range: NSRange(location: 0, length: s.utf16.count))
                            .map(Self.ranges)
                        let mine = ours.matches(in: s).map { $0.flatMap { [$0.location, $0.length] } }
                        #expect(mine == theirs, "\(q) whole \(whole) ci \(ci) in \(s.debugDescription)")
                    }
                }
            }
        }
    }

    // MARK: Dates

    @Test func iso8601IsFoundations() {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        plain.timeZone = TimeZone(identifier: "UTC")
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var rng = Seeded(8)
        for _ in 0..<2000 {
            let d = Date(timeIntervalSince1970: Double(Int.random(in: -2_000_000_000...4_000_000_000, using: &rng)))
            #expect(Portable.iso8601(d) == plain.string(from: d))
        }
        let strings = [
            "2026-10-20T14:03:00Z", "2026-10-20T14:03:00+02:00", "2026-10-20T14:03:00-0530", "2026-10-20T14:03:00z",
            "2026-10-20 14:03:00Z", "2026-10-20T14:03Z", "2026-10-20", "2026-10-20T14:03:00.5Z",
            "2026-10-20T14:03:00.123456Z", "2026-10-20T14:03:00,5Z", "2026-13-20T14:03:00Z", "2026-02-30T14:03:00Z",
            "2026-10-20T24:00:00Z", "2026-10-20T14:03:60Z", "20261020T140300Z", "", "yesterday", "2026-10-20T14:03:00",
            " 2026-10-20T14:03:00Z", "2026-10-20T14:03:00Z ", "1969-12-31T23:59:59Z", "1582-10-15T00:00:00Z",
            "2026-10-20T14:03:00+14:00", "2026-10-20T14:03:00.Z", "2026-10-20t14:03:00Z", "2026-10-20T14:03:00+02",
            "+2026-10-20T14:03:00Z", "2026-10-20T14:03:00.1234567891Z", "2026-10-20T14:03:00.999Z",
            "2026-10-20T14:03:00.9999Z", "2026-00-10T14:03:00Z", "2026-10-00T14:03:00Z", "2026-10-20T14:60:00Z",
            "2026-10-20T14:03:00+23:59", "2026-10-20T14:03:00-00:00", "2024-02-29T00:00:00Z", "2025-02-29T00:00:00Z",
            "1600-03-01T00:00:00Z", "2000-02-29T23:59:59.001-12:00",
        ]
        for s in strings {
            #expect(Portable.iso8601(s) == plain.date(from: s), "\(s.debugDescription)")
            #expect(
                Portable.iso8601(s, fractions: true) == fractional.date(from: s), "\(s.debugDescription) with fractions"
            )
        }
    }

    /// Known differences: `ISO8601DateFormatter` reads more than internet date times, and
    /// reads some of it strangely (`+24:00` as two hours). The stand-in reads none of it.
    @Test func looseDatesAreAKnownDifference() {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        for s in [
            "26-10-20T14:03:00Z", "12026-10-20T14:03:00Z", "2026-1-20T14:03:00Z", "2026-10-20T4:03:00Z",
            "2026-10-20T14:03:00+2:00", "2026-10-20T14:03:00+24:00", "2026-10-20T14:03:00GMT",
            "2026-10-20T14:03:00+02:00:00", "２０２６-10-20T14:03:00Z",
        ] {
            #expect(plain.date(from: s) != nil, "\(s)")
            #expect(Portable.iso8601(s) == nil, "\(s)")
        }
        // Before the Gregorian calendar, the formatter counts Julian days.
        let year1 = "0001-01-01T00:00:00Z"
        #expect(plain.date(from: year1)!.timeIntervalSince(Portable.iso8601(year1)!) == -2 * 86_400)
    }

    // MARK: Files

    /// A package-like tree with hidden files, a hidden folder, nested folders and links in
    /// and out: the path walk sees what the URL enumerator sees (sizes of regular files
    /// only, since `readFiles` reads nothing else).
    @Test func filesAreTheEnumerators() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("portable-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let pkg = root.appendingPathComponent("pkg")
        let outside = root.appendingPathComponent("outside")
        for d in ["pkg/sub/deeper", "pkg/.hidden", "pkg/b", "outside/inner", "pkg/.git/objects"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        for (f, size) in [
            ("pkg/type.json", 10), ("pkg/sub/a.json", 300), ("pkg/sub/deeper/c.svg", 0), ("pkg/.DS_Store", 6),
            ("pkg/.hidden/x.json", 4), ("pkg/.git/objects/obj", 9), ("outside/secret.txt", 5),
            ("outside/inner/z.json", 2),
        ] {
            try Data(repeating: 65, count: size).write(to: root.appendingPathComponent(f))
        }
        try fm.createSymbolicLink(
            at: pkg.appendingPathComponent("link.json"), withDestinationURL: pkg.appendingPathComponent("type.json"))
        try fm.createSymbolicLink(
            at: pkg.appendingPathComponent("out.txt"), withDestinationURL: outside.appendingPathComponent("secret.txt"))
        try fm.createSymbolicLink(at: pkg.appendingPathComponent("outdir"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("pkglink"), withDestinationURL: pkg)

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        func theirs(_ folder: URL) -> Set<String> {
            let e = fm.enumerator(at: folder, includingPropertiesForKeys: keys)!
            return Set(
                e.compactMap { $0 as? URL }.map { url in
                    let v = try? url.resourceValues(forKeys: Set(keys))
                    // A size matters only for a regular file: nothing else is read.
                    let size = v?.isRegularFile == true ? v?.fileSize ?? 0 : 0
                    return
                        "\(url.lastPathComponent) \(v?.isRegularFile == true) \(size) \(url.resolvingSymlinksInPath().path)"
                })
        }
        func ours(_ folder: URL) -> Set<String> {
            Set(
                Portable.items(under: folder).map {
                    "\($0.url.lastPathComponent) \($0.isRegularFile) \($0.size) \($0.url.resolvingSymlinksInPath().path)"
                })
        }
        #expect(ours(pkg) == theirs(pkg))
        #expect(ours(root) == theirs(root))

        let dirs = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        #expect(Set(Portable.subfolders(of: root).map(\.lastPathComponent)) == Set(dirs.map(\.lastPathComponent)))
        #expect(
            Set(Portable.subfolders(of: pkg).map(\.lastPathComponent))
                == Set(
                    ((try? fm.contentsOfDirectory(at: pkg, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                        .map(\.lastPathComponent)))
    }

    /// The walk reads a folder only when it gets there, as the enumerator does, so
    /// `readFiles` stops at a limit without walking the rest: a folder removed after the
    /// first item is given is never read.
    @Test func theWalkReadsAsItGoes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("portable-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("z"), withIntermediateDirectories: true)
        for f in ["a.json", "z/1.json", "z/2.json"] { try Data("{}".utf8).write(to: root.appendingPathComponent(f)) }

        var walk = Portable.items(under: root)
        #expect(walk.next()?.url.lastPathComponent == "a.json")
        try fm.removeItem(at: root.appendingPathComponent("z"))
        let rest = Array(IteratorSequence(walk)).map(\.url.lastPathComponent)
        #expect(rest == ["z"])
        #expect(Array(Portable.items(under: root)).map(\.url.lastPathComponent) == ["a.json"])
    }

    /// A file's size reads the same whether it comes as Foundation's `NSNumber` or as the
    /// `UInt` FoundationEssentials alone gives, which the Mac's walk never sees. A size that
    /// can't be read or doesn't fit is too big for any limit, not empty.
    @Test func fileSizesAreConverted() throws {
        #expect(Portable.fileSize(NSNumber(value: 2_000_000)) == 2_000_000)
        #expect(Portable.fileSize(UInt(2_000_000)) == 2_000_000)
        #expect(Portable.fileSize(2_000_000) == 2_000_000)
        #expect(Portable.fileSize(Int64(2_000_000)) == 2_000_000)
        #expect(Portable.fileSize(UInt64(2_000_000)) == 2_000_000)
        #expect(Portable.fileSize(UInt.max) == Int.max)
        #expect(Portable.fileSize(nil) == Int.max)
        #expect(Portable.fileSize("2000000") == Int.max)

        let fm = FileManager.default
        let file = fm.temporaryDirectory.appendingPathComponent("portable-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: file) }
        try Data(count: 1234).write(to: file)
        #expect(Portable.fileSize(try fm.attributesOfItem(atPath: file.path)[.size]) == 1234)
    }

    /// The built-in types read the same through the path walk as through the bundle's
    /// enumerator.
    @Test func builtInTypesReadTheSame() throws {
        let folder = try #require(DiagramKit.builtInFolder)
        let viaFoundation = Set(
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]))
                ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .map(\.lastPathComponent))
        #expect(Set(Portable.subfolders(of: folder).map(\.lastPathComponent)) == viaFoundation)
        #expect(!viaFoundation.isEmpty)
    }
}
