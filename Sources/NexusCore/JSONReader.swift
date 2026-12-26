#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

extension JSONValue {
    /// Reads a JSON text: exactly what `JSONDecoder` makes of it as a `JSONValue`, and refused with exactly its error,
    /// but for one nested deeper than the decoder reads, which is refused before it gets there (`checked`).
    ///
    /// Decoding calls itself several times for each level, and a document 256 levels deep ran out of a 512 KB
    /// stack (OPN-499). So the decoder only looks the text over, which finds nearly every mistake and stops
    /// at the 512 levels it reads, and the values are made here with a list of what is open. What this
    /// doesn't make as it is written (a number too large, half of a character, a key twice) the decoder still decides.
    public static func parse(_ data: Data) throws -> JSONValue {
        let text = try checked(data)
        // As it came: whether an encoding is read is the decoder's to say.
        _ = try JSONDecoder().decode(Looked.self, from: data)
        let value = text.withUnsafeBytes { bytes in
            var reader = JSONReader(bytes: bytes)
            return reader.read()
        }
        if let value { return value }
        if nesting(text) <= decodable { return try JSONDecoder().decode(JSONValue.self, from: data) }
        throw refusal("The given data was not valid JSON.")
    }

    /// A stranger's JSON text as `JSONDecoder` may be given it: in UTF-8, and nested no deeper than the 512 levels it
    /// reads. Any other is refused here. `JSONSerialization` isn't safe with it on a small stack: on the Mac 505 levels
    /// were more than 512 KB holds.
    ///
    /// The decoder refuses a deeper one itself, but it crashes where the text ends as its 513th level opens,
    /// looking for the place to tell of. Whatever a file, a link or the clipboard brings goes through this, or
    /// through `parse`, first.
    public static func checked(_ data: Data) throws -> Data {
        // What starts with a mark or a zero, or has one next, once it is in UTF-8 isn't JSON, and could be taken for
        // another encoding, in which it nests otherwise than was counted.
        guard let text = utf8(data), !text.starts(with: [0xEF, 0xBB, 0xBF]), !text.prefix(2).contains(0) else {
            throw refusal("The given data was not valid JSON.")
        }
        guard nesting(text) <= readable else {
            throw refusal("The given data was not valid JSON: it is nested too deep to be read.")
        }
        return text
    }

    private static func refusal(_ why: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: why))
    }

    /// Levels Foundation's readers go through.
    private static let readable = 512

    /// Levels the decoder can go through on a small stack.
    private static let decodable = 64

    /// Any text, once it has been looked over.
    private struct Looked: Decodable {
        init(from decoder: any Decoder) {}
    }

    /// The text in UTF-8 without a mark: as it is, or from UTF-16 or UTF-32, known as the decoder knows them, by
    /// a mark or by where the zeros are.
    private static func utf8(_ data: Data) -> Data? {
        let head = [UInt8](data.prefix(4))
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { return data.dropFirst(3) }
        let isZero = head.map { $0 == 0 }
        let encoding: String.Encoding
        var mark = 0
        if head.starts(with: [0, 0, 0xFE, 0xFF]) {
            (encoding, mark) = (.utf32BigEndian, 4)
        } else if head.starts(with: [0xFF, 0xFE, 0, 0]) {
            (encoding, mark) = (.utf32LittleEndian, 4)
        } else if head.starts(with: [0xFE, 0xFF]) {
            (encoding, mark) = (.utf16BigEndian, 2)
        } else if head.starts(with: [0xFF, 0xFE]) {
            (encoding, mark) = (.utf16LittleEndian, 2)
        } else if isZero == [true, true, true, false] {
            encoding = .utf32BigEndian
        } else if isZero == [false, true, true, true] {
            encoding = .utf32LittleEndian
        } else if isZero.count >= 2, isZero[0], !isZero[1] {
            encoding = .utf16BigEndian
        } else if isZero.count >= 2, !isZero[0], isZero[1] {
            encoding = .utf16LittleEndian
        } else {
            return data
        }
        return String(data: Data(data.dropFirst(mark)), encoding: encoding).map { Data($0.utf8) }
    }

    /// How deep the lists and objects of a text in UTF-8 go, up to its first mistake at least. Brackets in a string
    /// are none.
    private static func nesting(_ text: Data) -> Int {
        text.withUnsafeBytes { bytes in
            var depth = 0
            var deepest = 0
            var at = 0
            while at < bytes.count {
                switch bytes[at] {
                case UInt8(ascii: "\""):
                    at += 1
                    while at < bytes.count, bytes[at] != UInt8(ascii: "\"") {
                        at += bytes[at] == UInt8(ascii: "\\") ? 2 : 1
                    }
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    depth += 1
                    deepest = max(deepest, depth)
                case UInt8(ascii: "]"), UInt8(ascii: "}"): depth = max(0, depth - 1)
                default: break
                }
                at += 1
            }
            return deepest
        }
    }
}

/// Makes a JSON text's value, a list or object at a time, or nothing where the text isn't plainly good.
struct JSONReader {
    let bytes: UnsafeRawBufferPointer
    var at = 0

    /// A list or an object that isn't closed yet.
    private struct Open {
        var list: [JSONValue] = []
        var object: [String: JSONValue]?
        var key = ""
    }

    init(bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    mutating func read() -> JSONValue? {
        var open: [Open] = []
        var value: JSONValue?
        repeat {
            // A value, or the start of one.
            skip()
            guard at < bytes.count else { return nil }
            switch bytes[at] {
            case UInt8(ascii: "["):
                at += 1
                skip()
                if take(UInt8(ascii: "]")) {
                    value = .array([])
                } else {
                    open.append(Open())
                    continue
                }
            case UInt8(ascii: "{"):
                at += 1
                skip()
                if take(UInt8(ascii: "}")) {
                    value = .object([:])
                } else {
                    guard let k = key() else { return nil }
                    open.append(Open(object: [:], key: k))
                    continue
                }
            case UInt8(ascii: "\""): value = string().map(JSONValue.string)
            case UInt8(ascii: "t"): value = word("true") ? .bool(true) : nil
            case UInt8(ascii: "f"): value = word("false") ? .bool(false) : nil
            case UInt8(ascii: "n"): value = word("null") ? .null : nil
            default: value = number().map(JSONValue.number)
            }
            guard value != nil else { return nil }
            // Where it goes, and every list and object that ends with it.
            while let done = value, let i = open.indices.last {
                value = nil
                skip()
                if open[i].object != nil {
                    let name = open[i].key
                    guard open[i].object?.updateValue(done, forKey: name) == nil else { return nil }
                    if take(UInt8(ascii: ",")) {
                        guard let k = key() else { return nil }
                        open[i].key = k
                    } else {
                        guard take(UInt8(ascii: "}")) else { return nil }
                        value = open.removeLast().object.map(JSONValue.object)
                    }
                } else {
                    open[i].list.append(done)
                    if !take(UInt8(ascii: ",")) {
                        guard take(UInt8(ascii: "]")) else { return nil }
                        value = .array(open.removeLast().list)
                    }
                }
            }
        } while value == nil
        skip()
        return at == bytes.count ? value : nil
    }

    private mutating func skip() {
        while at < bytes.count {
            let byte = bytes[at]
            guard byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 else { return }
            at += 1
        }
    }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard at < bytes.count, bytes[at] == byte else { return false }
        at += 1
        return true
    }

    private mutating func word(_ word: StaticString) -> Bool {
        for i in 0..<word.utf8CodeUnitCount where !take(word.utf8Start[i]) { return false }
        return true
    }

    /// A key and its colon.
    private mutating func key() -> String? {
        skip()
        guard at < bytes.count, bytes[at] == UInt8(ascii: "\""), let key = string() else { return nil }
        skip()
        return take(UInt8(ascii: ":")) ? key : nil
    }

    private mutating func string() -> String? {
        at += 1
        let start = at
        var hasEscapes = false
        while at < bytes.count {
            let byte = bytes[at]
            if byte == 0x22 { break }
            guard byte >= 0x20 else { return nil }
            if byte == 0x5C {
                hasEscapes = true
                at += 1
            }
            at += 1
        }
        guard at < bytes.count else { return nil }
        let text = bytes[start..<at]
        at += 1
        return hasEscapes ? Self.unescaped(text) : String(validating: text, as: UTF8.self)
    }

    private static func unescaped(_ text: Slice<UnsafeRawBufferPointer>) -> String? {
        var out: [UInt8] = []
        out.reserveCapacity(text.count)
        var i = text.startIndex
        /// The four digits after `\u`.
        func unit() -> UInt16? {
            guard i + 4 <= text.endIndex else { return nil }
            let (zero, small, large) = (UInt8(ascii: "0"), UInt8(ascii: "a") - 10, UInt8(ascii: "A") - 10)
            var n: UInt16 = 0
            for byte in text[i..<(i + 4)] {
                let digit: UInt8
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - zero
                case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - small
                case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - large
                default: return nil
                }
                n = (n << 4) | UInt16(digit)
            }
            i += 4
            return n
        }
        while i < text.endIndex {
            let byte = text[i]
            i += 1
            guard byte == UInt8(ascii: "\\") else {
                out.append(byte)
                continue
            }
            guard i < text.endIndex else { return nil }
            let escape = text[i]
            i += 1
            switch escape {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
            case UInt8(ascii: "b"): out.append(0x08)
            case UInt8(ascii: "f"): out.append(0x0C)
            case UInt8(ascii: "n"): out.append(0x0A)
            case UInt8(ascii: "r"): out.append(0x0D)
            case UInt8(ascii: "t"): out.append(0x09)
            case UInt8(ascii: "u"):
                guard let first = unit() else { return nil }
                var scalar = Unicode.Scalar(first)
                if UTF16.isLeadSurrogate(first) {
                    guard i + 1 < text.endIndex, text[i] == UInt8(ascii: "\\"), text[i + 1] == UInt8(ascii: "u") else {
                        return nil
                    }
                    i += 2
                    guard let second = unit(), UTF16.isTrailSurrogate(second) else { return nil }
                    let high: UInt32 = (UInt32(first) & 0x3FF) << 10
                    let low: UInt32 = UInt32(second) & 0x3FF
                    let value: UInt32 = 0x10000 + high + low
                    scalar = Unicode.Scalar(value)
                }
                guard let scalar else { return nil }
                out.append(contentsOf: String(Character(scalar)).utf8)
            default: return nil
            }
        }
        return String(validating: out, as: UTF8.self)
    }

    /// A number as JSON writes one, where it is neither too large nor too near nothing for a `Double`.
    private mutating func number() -> Double? {
        let start = at
        func digits() -> Int {
            let from = at
            while at < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[at]) { at += 1 }
            return at - from
        }
        let isNegative = take(UInt8(ascii: "-"))
        let first = at
        let whole = digits()
        guard whole > 0, whole == 1 || bytes[first] != UInt8(ascii: "0") else { return nil }
        let isFraction = take(UInt8(ascii: "."))
        if isFraction, digits() == 0 { return nil }
        let isPower = take(UInt8(ascii: "e")) || take(UInt8(ascii: "E"))
        // `0e1`, which the decoder doesn't read.
        if isPower, !isFraction, whole == 1, bytes[first] == UInt8(ascii: "0") { return nil }
        if isPower {
            if !take(UInt8(ascii: "+")) { _ = take(UInt8(ascii: "-")) }
            if digits() == 0 { return nil }
        }
        if !isFraction, !isPower, !isNegative, whole <= 15 {
            // Fifteen digits don't fit in an `Int` of 32 bits, which WebAssembly's is.
            var n: Int64 = 0
            for byte in bytes[first..<at] {
                let digit = Int64(byte - UInt8(ascii: "0"))
                n = n * 10 + digit
            }
            return Double(n)
        }
        guard let n = Double(String(decoding: bytes[start..<at], as: UTF8.self)), n.isFinite else { return nil }
        if n == 0 {
            // Nothing but zeros before the power, or too small.
            for byte in bytes[start..<at] {
                if byte == UInt8(ascii: "e") || byte == UInt8(ascii: "E") { break }
                if (UInt8(ascii: "1")...UInt8(ascii: "9")).contains(byte) { return nil }
            }
        }
        return n
    }
}
