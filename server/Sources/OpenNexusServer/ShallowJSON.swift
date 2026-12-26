import Foundation

/// Every JSON text the relay reads, from the network or from storage, comes through here: one
/// nested deeper than `maxDepth` is refused before Foundation's reader sees it.
enum ShallowJSON {
    /// The most levels of arrays and objects a text may have. What the relay reads is one flat
    /// object: a client's frames, the request for a room, and the records it keeps (`room.json`,
    /// a share's `.json`). The rest is room for fields a later app may add, which it reads past.
    static let maxDepth = 8

    struct Refused: Error {}

    static func decode<T: Decodable>(_ type: T.Type, from data: Data, with decoder: JSONDecoder = JSONDecoder()) throws
        -> T
    {
        guard isShallow(data) else { throw Refused() }
        return try decoder.decode(type, from: data)
    }

    static func object(_ data: Data) throws -> Any {
        guard isShallow(data) else { throw Refused() }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// One pass over the bytes that counts open brackets outside strings. It doesn't check that
    /// the text is JSON; the reader does. A zero byte is refused: UTF-8 JSON has none, and
    /// UTF-16 or UTF-32, which Foundation would also read, can't be scanned a byte at a time.
    static func isShallow(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var depth = 0
            var inString = false
            var escaped = false
            for b in bytes {
                if b == 0 { return false }
                if inString {
                    if escaped {
                        escaped = false
                    } else if b == UInt8(ascii: "\\") {
                        escaped = true
                    } else if b == UInt8(ascii: "\"") {
                        inString = false
                    }
                    continue
                }
                switch b {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    depth += 1
                    if depth > maxDepth { return false }
                case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
                default: break
                }
            }
            return true
        }
    }
}
