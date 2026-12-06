import Foundation
import NaturalLanguage

/// How one text uses a name that is also a common English word ("Will", "Mark", "Grace"),
/// so such a name is masked only where it is used as one (OPN-316). It fails closed: a copy
/// is the ordinary word, and goes out as written, only on positive evidence that it is:
/// - in lower case, in running prose: a word before it on the same line ("we will ship",
///   "with grace"), not one that introduces a person ("cc", "ask", "to", "thanks"), and after
///   it a word, the end of a sentence or the end of the text, not ":", ";", "(", "@", "/",
///   "." before a letter and the like;
/// - capitalised at the start of a sentence, a line or a list item, and followed by a
///   determiner or a pronoun ("Mark the date", "Will this ship?").
/// Every other copy is a name and is masked: a list item ("- Grace", "Mark (to-do)"), a list
/// after a colon ("Owners: Mark; Grace"), a capital mid-sentence ("Thanks, Grace"), a
/// lower-case copy with no prose around it ("cc grace", "/Users/grace/"), and any copy the
/// tagger reads as a person's name.
struct NameUse {
    let s: String
    let ns: NSString
    /// Person names the tagger finds in the text, joined ("Grace Hopper"). Not its places or
    /// organisations: it calls "Mark" a place in "Mark each title with care".
    private let tagged: [NSRange]

    init(_ s: String) {
        self.s = s
        ns = s as NSString
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = s
        var found: [NSRange] = []
        tagger.enumerateTags(
            in: s.startIndex..<s.endIndex, unit: .word, scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, r in
            if tag == .personalName { found.append(NSRange(r, in: s)) }
            return true
        }
        tagged = found
    }

    /// Words that, just before a lower-case copy, say it's a person: "cc grace", "ask will".
    static let introducers: Set<String> = [
        "cc", "bcc", "ask", "asked", "asks", "tell", "told", "tells", "email", "emailed", "call", "called", "ping",
        "pinged", "message", "messaged", "meet", "met", "dear", "hi", "hey", "hello", "thanks", "thank", "to", "from",
        "by", "owner", "assignee",
    ]

    /// Words that, just after a capitalised copy at the start of a sentence, say it's the
    /// verb: "Mark the date", "Will this ship?", "Will you review it?".
    static let objects: Set<String> = [
        "the", "a", "an", "this", "that", "these", "those", "each", "every", "all", "both", "some", "any", "no",
        "it", "its", "we", "you", "they", "he", "she", "i", "our", "your", "my", "his", "her", "their", "them", "us",
        "me", "him",
    ]

    /// Whether the copy at `r` is used as a name: anything but the ordinary word.
    func isName(_ r: NSRange) -> Bool {
        if tagged.contains(where: { NSIntersectionRange($0, r).length == r.length }) { return true }
        return !isOrdinaryWord(r)
    }

    /// Positive evidence that the copy at `r` is the common word, not the name.
    func isOrdinaryWord(_ r: NSRange) -> Bool {
        guard let first = ns.substring(with: r).unicodeScalars.first else { return false }
        if CharacterSet.lowercaseLetters.contains(first) {
            guard let before = wordBefore(r), !Self.introducers.contains(before.lowercased()) else { return false }
            return endsInProse(r)
        }
        guard startsSentence(r), let after = wordAfter(r) else { return false }
        return Self.objects.contains(after.lowercased())
    }

    /// The word just before `r` on the same line, with one space between: nil when there is
    /// none, or something else is between (punctuation, a line break, a bullet).
    func wordBefore(_ r: NSRange) -> String? {
        var i = r.location
        guard i >= 2, ns.character(at: i - 1) == 0x20, isLetter(at: i - 2) else { return nil }
        i -= 1
        let end = i
        while i > 0, isLetter(at: i - 1) { i -= 1 }
        return ns.substring(with: NSRange(location: i, length: end - i))
    }

    /// The word just after `r`, with one space between: nil when there is none.
    func wordAfter(_ r: NSRange) -> String? {
        let start = r.location + r.length + 1
        guard start < ns.length, ns.character(at: start - 1) == 0x20, isLetter(at: start) else { return nil }
        var i = start
        while i < ns.length, isLetter(at: i) { i += 1 }
        return ns.substring(with: NSRange(location: start, length: i - start))
    }

    /// Whether running prose goes on after `r`: the end of the text; a space and a word; or
    /// ".", ",", "!" or "?" followed by a space, a line break or the end of the text.
    func endsInProse(_ r: NSRange) -> Bool {
        let i = r.location + r.length
        guard i < ns.length else { return true }
        let c = ns.character(at: i)
        if c == 0x20 { return wordAfter(r) != nil }
        guard let scalar = UnicodeScalar(c), ".,!?".unicodeScalars.contains(scalar) else { return false }
        guard i + 1 < ns.length, let next = UnicodeScalar(ns.character(at: i + 1)) else { return true }
        return CharacterSet.whitespacesAndNewlines.contains(next)
    }

    /// Whether `r` starts a sentence, a line or a list item: only spaces, bullets and opening
    /// quotes or brackets between it and the start of the text, a line break, or a full stop,
    /// question or exclamation mark, colon or semicolon.
    func startsSentence(_ r: NSRange) -> Bool {
        var i = r.location
        while i > 0 {
            guard let c = UnicodeScalar(ns.character(at: i - 1)) else { return false }
            if CharacterSet.newlines.contains(c) { return true }
            if c == " " || c == "\t" || "-*•\"“‘'([{>#".unicodeScalars.contains(c) {
                i -= 1
                continue
            }
            return ".!?:;…".unicodeScalars.contains(c)
        }
        return true
    }

    private func isLetter(at i: Int) -> Bool {
        guard let c = UnicodeScalar(ns.character(at: i)) else { return false }
        return CharacterSet.letters.contains(c)
    }

    /// Whether `word`, lower-cased, is a common English word: the system's word list (on the
    /// device; nothing is sent). A single word only. Without the list, no word is common, and
    /// every name is masked in every copy, as before.
    static func isCommonWord(_ word: String) -> Bool {
        guard !word.isEmpty, !word.contains(where: { $0.isWhitespace }) else { return false }
        return Lexicon.shared.contains(word.lowercased())
    }
}

/// English words, from the system's word embedding, loaded once.
private final class Lexicon: @unchecked Sendable {
    static let shared = Lexicon()
    private let lock = NSLock()
    private var loaded = false
    private var embedding: NLEmbedding?

    func contains(_ word: String) -> Bool {
        lock.withLock {
            if !loaded {
                embedding = NLEmbedding.wordEmbedding(for: .english)
                loaded = true
            }
            return embedding?.contains(word) ?? false
        }
    }
}
