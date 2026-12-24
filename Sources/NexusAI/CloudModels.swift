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
/// A server that can mark its models (Ollama) has to have been asked, in this launch, before
/// one of them counts as running here: until its listing is read, or while it can't be, every
/// model counts as a cloud model (D753).
///
/// Anything else a server on this device forwards (a proxy, LM Studio's link to another
/// computer) can't be seen from here. Sources: docs/plans/0.6-ai-local-servers.md.
package enum CloudModel {
    /// What is known of where a model on a server on this device runs.
    package enum Mark: Equatable, Sendable {
        /// The server can say, and hasn't been asked in this launch or couldn't be: treated as
        /// a cloud model.
        case unknown
        /// Nothing marks it: it counts as running on this device.
        case unmarked
        /// Its name, or the server's listing, says it runs in the cloud.
        case marked
    }

    /// What is known of `model` on a server of the kind `preset`, whose listing is `listing`.
    /// No model, or no kind, to go by is unknown.
    package static func mark(_ model: String?, on preset: ProviderPreset?, listing: CloudListing) -> Mark {
        guard let model, let preset else { return .unknown }
        if isNamed(model) { return .marked }
        guard preset.marksCloudModels else { return .unmarked }
        guard let marks = listing.marks else { return .unknown }
        return marks.covers(model) ? .marked : .unmarked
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

/// The models a server's own listing marks as running somewhere else.
package struct CloudMarks: Equatable, Sendable {
    /// The names listed for them.
    package var names: Set<String>
    /// Their digests (hex, lower case, no `sha256:`): Ollama takes one, or its first 12
    /// characters or more, in place of a name.
    package var digests: Set<String>

    package init(names: Set<String> = [], digests: Set<String> = []) {
        self.names = names
        self.digests = digests
    }

    /// A listing that was read and marks nothing. One that wasn't read is `CloudListing.marks`
    /// being nil, never this.
    package static let unmarked = CloudMarks()

    /// The marks in Ollama's `GET /api/tags` answer: each entry with a `remote_model` or a
    /// `remote_host` that holds anything, whatever its type (D753). Nil when it isn't that
    /// answer, or marks an entry without saying which model it is.
    init?(tags body: Data) {
        guard let o = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            let models = o["models"] as? [[String: Any]]
        else { return nil }
        self.init()
        for m in models {
            guard Self.holds(m["remote_model"]) || Self.holds(m["remote_host"]) else { continue }
            var named = false
            for k in ["name", "model"] {
                if let n = m[k] as? String, !n.isEmpty {
                    names.insert(n)
                    named = true
                }
            }
            if let d = (m["digest"] as? String).map(Self.hex), !d.isEmpty {
                digests.insert(d)
                named = true
            }
            guard named else { return nil }
        }
    }

    /// Whether a mark's value says anything: not missing, null, or an empty text, list or object.
    private static func holds(_ value: Any?) -> Bool {
        switch value {
        case nil, is NSNull: false
        case let s as String: !s.isEmpty
        case let a as [Any]: !a.isEmpty
        case let o as [String: Any]: !o.isEmpty
        default: true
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

}

/// One provider's listing of its cloud models, as read in this launch (D753): not read yet,
/// or the marks it held. Never saved, so each launch asks again. Shared by Settings › AI, which
/// forgets it when the provider or its model changes, and by every guarded provider made for
/// that provider, which reads it before the first request that needs it.
package final class CloudListing: Sendable {
    private struct State: Sendable {
        var marks: CloudMarks?
        var reading: Task<CloudMarks?, Never>?
    }

    private let state: Mutex<State>

    /// A listing not read yet, or one already read.
    package init(_ marks: CloudMarks? = nil) { state = Mutex(State(marks: marks)) }

    /// The marks, or nil while the listing hasn't been read.
    package var marks: CloudMarks? { state.withLock { $0.marks } }

    /// The listing was read (`marks`), or couldn't be (nil): then nothing is known again.
    package func record(_ marks: CloudMarks?) { state.withLock { $0 = State(marks: marks) } }

    /// Nothing is known any more, whatever a read still running finds.
    package func forget() { record(nil) }

    /// Reads the listing with `read` unless it has been read; callers at the same time share
    /// one read. A read that fails (nil) leaves it not read, so the next caller tries again.
    func read(_ read: @escaping @Sendable () async -> CloudMarks?) async {
        let running: Task<CloudMarks?, Never>? = state.withLock { s in
            if s.marks != nil { return nil }
            if let r = s.reading { return r }
            let new = Task { await read() }
            s.reading = new
            return new
        }
        guard let running else { return }
        let found = await running.value
        state.withLock { s in
            if s.reading == running { s = State(marks: found) }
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
