// Stand-ins, under Foundation's own names, for the parts of Foundation NexusCore uses that
// FoundationEssentials leaves out (OPN-151), so a FoundationEssentials build (the web's
// WebAssembly core) compiles the same call sites as the Mac and the iPad. Only that build
// compiles this file; each stand-in is a thin cover over `Portable`, whose tests hold it to
// the real thing on the Mac. They do only what NexusCore asks of them.
#if canImport(FoundationEssentials)
import FoundationEssentials

// MARK: Strings

/// Foundation's `NSRange`: a span of UTF-16 units.
public struct NSRange: Hashable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

/// The two character sets NexusCore trims.
struct CharacterSet: Sendable {
    let newlines: Bool
    static let whitespaces = CharacterSet(newlines: false)
    static let whitespacesAndNewlines = CharacterSet(newlines: true)
}

extension StringProtocol {
    func trimmingCharacters(in set: CharacterSet) -> String { Portable.trimming(self, newlines: set.newlines) }

    func replacingOccurrences(of target: some StringProtocol, with replacement: some StringProtocol) -> String {
        Portable.replacing(target, with: replacement, in: self)
    }

    func range(of target: some StringProtocol) -> Range<String.Index>? { Portable.ranges(of: target, in: self).first }

    /// With `.regularExpression`, the only option NexusCore passes.
    func range(of pattern: String, options: String.CompareOptions) -> Range<String.Index>? {
        precondition(options == .regularExpression, "only .regularExpression is supported")
        let s = String(self)
        guard let m = (try? Portable.Pattern(pattern))?.matches(in: s).first?.first else { return nil }
        let a = utf16.index(utf16.startIndex, offsetBy: m.location)
        return a..<utf16.index(a, offsetBy: m.length)
    }

    /// With `.numeric`, the only option NexusCore passes.
    func compare(_ other: some StringProtocol, options: String.CompareOptions) -> ComparisonResult {
        precondition(options == .numeric, "only .numeric is supported")
        return Portable.numericCompare(self, other)
    }
}

// MARK: Regular expressions

/// Foundation's `NSRegularExpression`, on Swift's own regexes (`Portable.Pattern`).
public final class NSRegularExpression {
    public struct Options: OptionSet, Sendable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }
        public static let caseInsensitive = Options(rawValue: 1 << 0)
    }

    let pattern: Portable.Pattern

    public init(pattern: String, options: Options = []) throws {
        self.pattern = try Portable.Pattern(pattern, caseInsensitive: options.contains(.caseInsensitive))
    }

    public static func escapedPattern(for string: String) -> String { Portable.escapedPattern(string) }

    /// Over the whole string, as NexusCore always asks.
    public func matches(in string: String, range: NSRange) -> [NSTextCheckingResult] {
        precondition(range == NSRange(location: 0, length: string.utf16.count), "only the whole string")
        return pattern.matches(in: string).map {
            NSTextCheckingResult(ranges: $0.map { NSRange(location: $0.location, length: $0.length) })
        }
    }

    /// Over the whole string, as NexusCore always asks.
    public func stringByReplacingMatches(in string: String, range: NSRange, withTemplate template: String) -> String {
        precondition(range == NSRange(location: 0, length: string.utf16.count), "only the whole string")
        return pattern.replacingMatches(in: string, template: template)
    }
}

/// A match of an `NSRegularExpression`: its range, then each group's.
public struct NSTextCheckingResult {
    let ranges: [NSRange]
    public var range: NSRange { ranges[0] }
    public var numberOfRanges: Int { ranges.count }
    public func range(at index: Int) -> NSRange { ranges[index] }
}

// MARK: Dates

/// Foundation's `ISO8601DateFormatter`, on `Date.ISO8601FormatStyle`, for internet date
/// times with or without fractional seconds.
final class ISO8601DateFormatter {
    struct Options: OptionSet, Sendable {
        let rawValue: UInt
        static let withInternetDateTime = Options(rawValue: 1 << 0)
        static let withFractionalSeconds = Options(rawValue: 1 << 1)
    }

    var formatOptions: Options = [.withInternetDateTime]
    var timeZone: TimeZone? = .gmt

    func string(from date: Date) -> String {
        Portable.iso8601(date, fractions: formatOptions.contains(.withFractionalSeconds), zone: timeZone ?? .gmt)
    }

    func date(from string: String) -> Date? {
        Portable.iso8601(string, fractions: formatOptions.contains(.withFractionalSeconds))
    }
}

// MARK: Bundles and logs

/// No resource bundles without Foundation: lookups find nothing, so text stays the English
/// key (as in the CLI and the tests) and the built-in types have no folder until the web
/// host gives them one.
final class Bundle: Sendable {
    static let main = Bundle()
    static let module = Bundle()

    func localizedString(forKey key: String, value: String?, table: String?) -> String {
        if let value, !value.isEmpty { return value }
        return key
    }

    func url(forResource name: String?, withExtension ext: String?) -> URL? { nil }
}

/// `os.Logger`'s calls NexusCore makes, written to standard output.
struct Logger: Sendable {
    let category: String

    init(subsystem: String, category: String) { self.category = category }

    func error(_ message: LogMessage) { print("[\(category)] error: \(message.text)") }
}

struct LogMessage: ExpressibleByStringInterpolation {
    struct Interpolation: StringInterpolationProtocol {
        var text = ""
        init(literalCapacity: Int, interpolationCount: Int) {}
        mutating func appendLiteral(_ literal: String) { text += literal }
        mutating func appendInterpolation(_ value: some CustomStringConvertible, privacy: LogPrivacy = .private) {
            text += value.description
        }
    }

    let text: String
    init(stringLiteral value: String) { text = value }
    init(stringInterpolation: Interpolation) { text = stringInterpolation.text }
}

struct LogPrivacy: Sendable {
    static let `public` = LogPrivacy()
    static let `private` = LogPrivacy()
}

// MARK: Errors

extension Error {
    var localizedDescription: String { String(describing: self) }
}
#endif
