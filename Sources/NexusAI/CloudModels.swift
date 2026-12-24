import Foundation
import Synchronization

/// Which models a server on this device runs in the cloud, as the server itself says (OPN-343,
/// D742). A signed-in Ollama server forwards a request for a cloud model to ollama.com: the
/// request goes to `localhost`, and its text leaves the device. Such a model is treated as a
/// cloud provider in every way (`GuardedProvider.locality`).
///
/// Two marks count, for any server on this device's loopback:
/// - the model's name (`isNamed`): Ollama's `:cloud` and `-cloud`;
/// - the server's own listing (`CloudMarks`), which also covers a model copied or made from a
///   cloud model under another name. Ollama's `GET /api/tags` documents `remote_model` and
///   `remote_host` for one; LM Studio's listings document no such field.
///
/// Anything else a server on this device forwards (a proxy, LM Studio's link to another
/// computer) can't be seen from here. Sources: docs/plans/0.6-ai-local-servers.md.
package enum CloudModel {
    /// Whether `model` is a cloud model: by its name, or by the marks `marks` reads. Marks
    /// that are kept but can't be read (nil), or no model to check, count as one: nothing then
    /// says the text stays here.
    package static func isCloud(_ model: String?, marks: () -> CloudMarks?) -> Bool {
        guard let model else { return true }
        if isNamed(model) { return true }
        return marks()?.covers(model) ?? true
    }

    /// Whether `model`'s name says it runs in the cloud: it ends in `:cloud` or `-cloud`, in
    /// any letter case and whatever spaces or invisible characters it holds. Ollama trims the
    /// name and compares in lower case, and takes `-cloud` only in a tag; this takes it anywhere
    /// at the end, so it's never the looser of the two.
    static func isNamed(_ model: String) -> Bool {
        let name = plain(model)
        let undigested = String(name.prefix { $0 != "@" })
        return [name, undigested].contains { n in
            let end = Array(n.utf8.suffix(6))
            return end == Array(":cloud".utf8) || end == Array("-cloud".utf8)
        }
    }

    /// `s` in lower case without spaces, control characters or invisible ones, compared
    /// scalar by scalar so that nothing joined to a letter hides it.
    static func plain(_ s: String) -> String {
        var kept = String.UnicodeScalarView()
        for c in s.unicodeScalars where !c.properties.isWhitespace {
            switch c.properties.generalCategory {
            case .control, .format: continue
            default: kept.append(c)
            }
        }
        return String(kept).lowercased()
    }
}

/// The models a server's own listing marks as running somewhere else, kept per provider in
/// preferences (`ai.cloudModels.<id>`) when Test Connection reads the listing, and read by the
/// guard at each request (`ProviderPolicy.cloudMarks`).
package struct CloudMarks: Codable, Equatable, Sendable {
    /// The names listed for them.
    package var names: Set<String>
    /// Their digests (hex, lower case, no `sha256:`): Ollama takes one, or its first 12
    /// characters or more, in place of a name.
    package var digests: Set<String>

    package init(names: Set<String> = [], digests: Set<String> = []) {
        self.names = names
        self.digests = digests
    }

    /// Nothing marked: a server whose listing hasn't been read, or that marks nothing.
    package static let unmarked = CloudMarks()

    /// The marks in Ollama's `GET /api/tags` answer: each entry with a `remote_model` or a
    /// `remote_host`. Nil when it isn't that answer.
    init?(tags body: Data) {
        guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let models = o["models"] as? [[String: Any]]
        else { return nil }
        self.init()
        for m in models {
            let remote = ["remote_model", "remote_host"].contains { !((m[$0] as? String) ?? "").isEmpty }
            guard remote else { continue }
            for k in ["name", "model"] {
                if let n = m[k] as? String, !n.isEmpty { names.insert(n) }
            }
            if let d = (m["digest"] as? String).map(Self.hex), !d.isEmpty { digests.insert(d) }
        }
    }

    /// Whether `model` is one of these, however it's written: in another letter case, with or
    /// without Ollama's default host, namespace and tag, or by its digest.
    package func covers(_ model: String) -> Bool {
        let m = Self.whole(model)
        if names.contains(where: { Self.whole($0) == m }) { return true }
        let last = CloudModel.plain(model).split(separator: "/").last.map(String.init) ?? ""
        let tag = last.split(separator: ":").last.map(String.init) ?? ""
        return [last, tag, String(last.prefix { $0 != ":" })].map(Self.hex).contains { d in
            d.count >= 12 && d.allSatisfy(\.isHexDigit) && digests.contains { Self.hex($0).hasPrefix(d) }
        }
    }

    static func hex(_ digest: String) -> String {
        let d = CloudModel.plain(digest)
        return d.hasPrefix("sha256:") || d.hasPrefix("sha256-") ? String(d.dropFirst(7)) : d
    }

    /// A model's name in full, as Ollama completes it: `host/namespace/model:tag`.
    static func whole(_ model: String) -> String {
        var s = String(CloudModel.plain(model).prefix { $0 != "@" })
        if let scheme = s.range(of: "://") { s = String(s[scheme.upperBound...]) }
        if s.hasSuffix(":local") { s = String(s.dropLast(6)) }
        var parts = s.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var name = parts.popLast() ?? ""
        var tag = ""
        if let colon = name.lastIndex(of: ":") {
            tag = String(name[name.index(after: colon)...])
            name = String(name[..<colon])
        }
        let space = parts.popLast() ?? ""
        let host = parts.joined(separator: "/")
        return (host.isEmpty ? "registry.ollama.ai" : host) + "/" + (space.isEmpty ? "library" : space) + "/" + name
            + ":" + (tag.isEmpty ? "latest" : tag)
    }

    /// Where preferences keep provider `id`'s marks.
    package static func key(_ id: ProviderID) -> String { "ai.cloudModels.\(id.rawValue)" }

    /// Provider `id`'s marks as kept in `defaults`, read at each call, from any thread: none
    /// when nothing is kept, nil when what's kept can't be read.
    package static func reader(_ id: ProviderID, defaults: UserDefaults) -> @Sendable () -> CloudMarks? {
        nonisolated(unsafe) let d = defaults
        let name = Self.key(id)
        let read = DecodedOnce<CloudMarks?> { try? JSONDecoder().decode(CloudMarks.self, from: $0) }
        return {
            guard d.object(forKey: name) != nil else { return CloudMarks.unmarked }
            return d.data(forKey: name).flatMap { read.value($0) }
        }
    }
}

/// Saved bytes decoded once: the value is kept while the bytes stay the same (OPN-345), so a
/// setting read at every request, or every time the interface asks what AI can do, is
/// decoded only when it changed. The bytes are compared at each read, so nothing has to say
/// that they changed and no old value can be returned for new ones.
package final class DecodedOnce<Value: Sendable>: Sendable {
    private struct Kept: Sendable {
        var data: Data
        var value: Value
    }

    private let kept = Mutex<Kept?>(nil)
    private let decode: @Sendable (Data) -> Value

    package init(_ decode: @escaping @Sendable (Data) -> Value) { self.decode = decode }

    package func value(_ data: Data) -> Value {
        if let k = kept.withLock({ $0 }), k.data == data { return k.value }
        let new = Kept(data: data, value: decode(data))
        kept.withLock { $0 = new }
        return new.value
    }
}
