import Foundation

/// A provider's address, built from its parts (OPN-318). A base address is read once, into
/// a scheme, a host, a port and a path, and a request's address is that base with the
/// adapter's fixed path (and, for a model list, a query) put in their own places: never the
/// two joined as text, where a base like `https://` + `/chat/completions` reads as the host
/// `chat`, `…/v1?x=1` swallows the path into its query, and `…/v1#` into a fragment.
///
/// A base address is refused, rather than repaired, when it holds anything that could send a
/// request somewhere other than the host it shows, or with more than the request needs:
/// - anything but `http` or `https`, or no host;
/// - credentials (`user@`, `user:password@`), a query or a fragment, even an empty one;
/// - a character outside printable ASCII (a space, a control, a host in another script,
///   which is read as one host and sent as its punycode form), or a backslash;
/// - a `%` in the host, which one reader decodes and another doesn't;
/// - a path segment that is `.` or `..`, plain or percent-encoded, or that hides a `/` or `\`
///   (`%2F`, `%5C`), or a control character (`%00`), or a broken escape (`%zz`).
///
/// What it does change: space and line breaks around the address, trailing slashes, and the
/// scheme's and host's letter case. The host an address shows (`ProviderConfig.host`, what a
/// consent covers and the request may reach) is then the host every request goes to.
enum ProviderAddress {
    /// `text` as a base address: scheme and host in lower case, no trailing slash. Nil when
    /// it is refused (above).
    static func base(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Foundation escapes what it can't read (`%zz` becomes `%25zz`), so escapes are
        // checked on the text as typed.
        guard !t.isEmpty, t.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) && $0 != "\\" }),
            Self.decoded(Substring(t)) != nil,
            let c = URLComponents(string: t),
            let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
            c.percentEncodedUser == nil, c.percentEncodedPassword == nil,
            c.percentEncodedQuery == nil, c.percentEncodedFragment == nil,
            let host = c.percentEncodedHost?.lowercased(), Self.isHost(host),
            c.port.map({ (1...65_535).contains($0) }) ?? true
        else { return nil }
        var path = Substring(c.percentEncodedPath)
        while path.hasSuffix("/") { path = path.dropLast() }
        guard path.isEmpty || path.hasPrefix("/"), Self.isSafePath(path) else { return nil }
        var out = URLComponents()
        out.scheme = scheme
        out.percentEncodedHost = host
        out.port = c.port
        out.percentEncodedPath = String(path)
        guard let url = out.url, Self.sameOrigin(url, scheme: scheme, host: host, port: c.port),
            url.user() == nil, url.query() == nil, url.fragment() == nil
        else { return nil }
        return url
    }

    /// `base` (from `base(_:)`) with `path` after its own path, and `query` as its query,
    /// each name and value percent-encoded so that nothing in them (`&`, `=`, `#`, `/`, `+`)
    /// is read as more of the address. Fails unless the result has the base's scheme, host
    /// and port, and no credentials or fragment. `path` is the adapter's own: `/` and
    /// unreserved characters only.
    static func join(_ base: URL, path: String, query: [(String, String)] = []) throws -> URL {
        let invalid = ProviderError.badRequest("the provider’s address isn’t valid")
        guard Self.isFixedPath(path), var c = URLComponents(url: base, resolvingAgainstBaseURL: false),
            let scheme = c.scheme, let host = c.percentEncodedHost
        else { throw invalid }
        c.percentEncodedPath += path
        c.percentEncodedQuery =
            query.isEmpty ? nil : query.map { Self.encoded($0.0) + "=" + Self.encoded($0.1) }.joined(separator: "&")
        c.percentEncodedFragment = nil
        guard let url = c.url, Self.sameOrigin(url, scheme: scheme, host: host, port: c.port), url.user() == nil,
            url.password() == nil, url.fragment() == nil,
            HostAllowList.host(url) == HostAllowList.host(base)
        else { throw invalid }
        return url
    }

    // MARK: Parts

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// A query name or value with everything but unreserved characters escaped.
    static func encoded(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }

    /// A host name of dot-separated labels in letters, digits and hyphens (punycode for other
    /// scripts), or an IPv6 literal in brackets.
    private static func isHost(_ h: String) -> Bool {
        guard !h.isEmpty else { return false }
        if h.hasPrefix("[") {
            return h.hasSuffix("]") && h.count > 2
                && h.dropFirst().dropLast().allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
        }
        // Labels of letters, digits and inner hyphens: no empty label (`a..b`, a trailing
        // dot), none starting or ending with a hyphen.
        return h.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-"
                && label.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
        }
    }

    /// Path characters RFC 3986 allows unescaped (unreserved, sub-delimiters, `:`, `@`, `/`)
    /// and whole `%HH` escapes; no segment that is, or decodes to, `.` or `..`, or that
    /// decodes to a separator or a control character.
    private static func isSafePath(_ path: Substring) -> Bool {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~!$&'()*+,;=:@/%")
        guard path.allSatisfy(allowed.contains) else { return false }
        for segment in path.split(separator: "/", omittingEmptySubsequences: false) {
            guard let decoded = Self.decoded(segment), decoded != ".", decoded != "..",
                !decoded.unicodeScalars.contains(where: {
                    $0 == "/" || $0 == "\\" || $0.value < 0x20 || $0.value == 0x7F
                })
            else { return false }
        }
        return true
    }

    /// `segment` with its `%HH` escapes decoded, or nil when one is broken.
    private static func decoded(_ segment: Substring) -> String? {
        var i = segment.startIndex
        while let p = segment[i...].firstIndex(of: "%") {
            let a = segment.index(after: p)
            guard a < segment.endIndex, segment[a].isHexDigit else { return nil }
            let b = segment.index(after: a)
            guard b < segment.endIndex, segment[b].isHexDigit else { return nil }
            i = segment.index(after: b)
        }
        return String(segment).removingPercentEncoding
    }

    /// An adapter's own path: `/` and unreserved characters, starting with `/`, no dot segment.
    private static func isFixedPath(_ path: String) -> Bool {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), segments.count > 1 else { return false }
        return segments.dropFirst().allSatisfy { s in
            !s.isEmpty && s != "." && s != ".."
                && s.unicodeScalars.allSatisfy { unreserved.contains($0) }
        }
    }

    /// Whether `url`, as the network would read it again from its text, has this scheme,
    /// host and port.
    private static func sameOrigin(_ url: URL, scheme: String, host: String, port: Int?) -> Bool {
        guard let again = URLComponents(string: url.absoluteString) else { return false }
        return again.scheme?.lowercased() == scheme.lowercased()
            && again.percentEncodedHost?.lowercased() == host.lowercased() && again.port == port
            && URL(string: url.absoluteString)?.host() == url.host()
    }
}
