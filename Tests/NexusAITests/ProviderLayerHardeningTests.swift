import Foundation
import Testing

@testable import NexusAI
@testable import NexusCore

// OPN-318, the items PR 35 left open (docs/plans/0.6-provider-hardening.md): the Anthropic
// model list reads every page; a provider's address is built structurally, and a base
// address that would change host or scheme when joined is refused; an allowance doesn't
// outlive its provider; only `PlatformNetwork` makes a `ProviderNetwork`. Recorded responses
// only; nothing here touches the network.

private let hello = ModelRequest(system: "Be brief.", messages: [.user("Hi")])

private func run(_ p: any ModelProvider) async -> ProviderError? {
    do {
        for try await _ in p.stream(hello) {}
        return nil
    } catch {
        return error as? ProviderError
    }
}

private func page(_ ids: [String], more: Bool, last: String?? = nil) -> RecordedTransport.Response {
    var o: [String: Any] = ["data": ids.map { ["id": $0, "type": "model"] }, "has_more": more]
    let l: String? = last ?? ids.last
    o["last_id"] = l.map { $0 as Any } ?? NSNull()
    o["first_id"] = ids.first.map { $0 as Any } ?? NSNull()
    let data = try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
    return .init(text: String(decoding: data, as: UTF8.self))
}

private func anthropic(_ responses: [RecordedTransport.Response]) -> (AnthropicProvider, RecordedTransport) {
    let t = RecordedTransport(responses)
    let config = ProviderConfig(id: "anthropic", preset: .anthropic, model: "claude-test")
    return (AnthropicProvider(config, allowList: HostAllowList(), transport: t, key: { "sk-test" }), t)
}

private func query(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

// MARK: 1. The Anthropic model list reads every page

@Suite struct AnthropicModelPagesTests {
    /// `GET /v1/models` answers 20 models a page unless asked for more (up to 1,000), with
    /// `has_more` and `last_id`; the next page is `after_id=<last_id>`. Checked Dec 5, 2026:
    /// https://platform.claude.com/docs/en/api/models/list
    @Test func theModelListReadsEveryPage() async throws {
        let (p, t) = anthropic([
            page(["claude-a", "claude-b"], more: true),
            page(["claude-c", "claude-d"], more: true),
            page(["claude-e"], more: false),
        ])
        #expect(try await p.listModels() == ["claude-a", "claude-b", "claude-c", "claude-d", "claude-e"])
        let urls = t.requests.map(\.url)
        try #require(urls.count == 3)
        #expect(urls.allSatisfy { $0.host() == "api.anthropic.com" && $0.path() == "/v1/models" })
        #expect(query(urls[0]) == ["limit": "1000"])
        #expect(query(urls[1]) == ["limit": "1000", "after_id": "claude-b"])
        #expect(query(urls[2]) == ["limit": "1000", "after_id": "claude-d"])
        #expect(t.requests.allSatisfy { $0.allowedHosts == ["api.anthropic.com"] && $0.method == "GET" })
    }

    /// A cursor the server sends is a value in the query, never more of the address: it can't
    /// add a parameter, a fragment or a path, or change the host.
    @Test func aCursorIsOnlyAQueryValue() async throws {
        let cursor = "x&limit=1#frag/../../v1/messages?y=1 +z"
        let (p, t) = anthropic([page(["claude-a"], more: true, last: cursor), page(["claude-b"], more: false)])
        #expect(try await p.listModels() == ["claude-a", "claude-b"])
        let next = try #require(t.requests.last?.url)
        #expect(next.host() == "api.anthropic.com" && next.path() == "/v1/models" && next.fragment() == nil)
        #expect(query(next) == ["limit": "1000", "after_id": cursor])
        #expect(!next.absoluteString.contains("+"), "a + would read as a space")
    }

    /// A list that never ends fails instead of looping: `has_more` with no `last_id`, a
    /// cursor that repeats, or more pages than any real list has.
    @Test func aListThatNeverEndsFails() async {
        let (noCursor, t1) = anthropic([page(["claude-a"], more: true, last: .some(nil)), page([], more: false)])
        await #expect(throws: ProviderError.self) { try await noCursor.listModels() }
        #expect(t1.requests.count == 1)

        let (repeating, t2) = anthropic(Array(repeating: page(["claude-a"], more: true), count: 5))
        await #expect(throws: ProviderError.self) { try await repeating.listModels() }
        #expect(t2.requests.count == 2)

        let endless = (0..<(AnthropicProvider.maxModelPages + 5)).map { page(["claude-\($0)"], more: true) }
        let (long, t3) = anthropic(endless)
        await #expect(throws: ProviderError.self) { try await long.listModels() }
        #expect(t3.requests.count == AnthropicProvider.maxModelPages)
    }

    /// A cursor longer than any model id isn't sent back; an id listed twice is kept once.
    @Test func cursorsAreShortAndIdsListedOnce() async throws {
        let long = String(repeating: "x", count: AnthropicProvider.maxCursorBytes + 1)
        let (p, t) = anthropic([page(["claude-a"], more: true, last: long), page([], more: false)])
        await #expect(throws: ProviderError.self) { try await p.listModels() }
        #expect(t.requests.count == 1)
        let (q, _) = anthropic([
            page(["claude-a", "claude-b"], more: true), page(["claude-b", "claude-c"], more: false),
        ])
        #expect(try await q.listModels() == ["claude-a", "claude-b", "claude-c"])
    }

    /// A page that answers 200 but can't be read fails the whole list, rather than the pages
    /// before it being reported as all the models there are; so does an unreadable first page.
    @Test func anUnreadablePageFailsTheList() async {
        for junk in ["not json", "[1, 2]", "", #"{"data": "#] {
            let (p, t) = anthropic([page(["claude-a"], more: true), .init(text: junk)])
            await #expect(throws: ProviderError.self, "page 2: \(junk)") { try await p.listModels() }
            #expect(t.requests.count == 2)
            let (first, _) = anthropic([.init(text: junk)])
            await #expect(throws: ProviderError.self, "page 1: \(junk)") { try await first.listModels() }
        }
        let (empty, _) = anthropic([page([], more: false)])
        await #expect(throws: Never.self) { _ = try await empty.listModels() }
    }

    /// An error on a later page is the provider's error, as on the first.
    @Test func aLaterPagesErrorIsPassedOn() async {
        let denied = RecordedTransport.Response(
            status: 401, text: #"{"type":"error","error":{"type":"authentication_error","message":"bad"}}"#)
        let (p, _) = anthropic([page(["claude-a"], more: true), denied])
        await #expect(throws: ProviderError.badKey) { try await p.listModels() }
    }
}

// MARK: 2. Addresses are built, not joined as text

@Suite struct ProviderAddressTests {
    /// Hosts allowed for the custom provider, so a refusal below is the address's, not the
    /// allow-list's: including `chat`, which `https://` + `/chat/completions` reads as.
    static func allowList(_ config: ProviderConfig) -> HostAllowList {
        var allow = HostAllowList()
        for h in [
            "llm.example.com", "chat", "evil.example", "llm.example.com.evil.example", "llm.xn--xample-2of.com",
        ] {
            allow.allow(URL(string: "https://\(h)")!, for: config)
        }
        return allow
    }

    static func custom(_ base: String) -> (OpenAICompatibleProvider, RecordedTransport, ProviderConfig) {
        let config = ProviderConfig(id: "custom", preset: .openAICompatible, baseURL: base, model: "m")
        let t = RecordedTransport([.init(text: Fixtures.openAIText)])
        return (OpenAICompatibleProvider(config, allowList: allowList(config), transport: t, key: { nil }), t, config)
    }

    /// Accepted base addresses, and where a request goes: one path, trailing slashes and
    /// surrounding space dropped, scheme and host in lower case, the port kept. The host the
    /// request may reach is the configuration's host (what a consent is for).
    @Test func baseAddressesAreNormalised() async throws {
        let cases: [(String, String)] = [
            ("https://llm.example.com/v1", "https://llm.example.com/v1/chat/completions"),
            ("https://llm.example.com/v1/", "https://llm.example.com/v1/chat/completions"),
            ("https://llm.example.com/v1///", "https://llm.example.com/v1/chat/completions"),
            (" \thttps://LLM.Example.com/v1 \n", "https://llm.example.com/v1/chat/completions"),
            ("HTTPS://llm.example.com/v1", "https://llm.example.com/v1/chat/completions"),
            ("https://llm.example.com:8443/v1", "https://llm.example.com:8443/v1/chat/completions"),
            ("https://llm.example.com", "https://llm.example.com/chat/completions"),
            ("https://llm.example.com/", "https://llm.example.com/chat/completions"),
            ("https://llm.example.com/a%20b/v1", "https://llm.example.com/a%20b/v1/chat/completions"),
            ("http://localhost:11434/v1", "http://localhost:11434/v1/chat/completions"),
            ("http://127.0.0.1:1234/v1/", "http://127.0.0.1:1234/v1/chat/completions"),
            ("http://[::1]:11434/v1", "http://[::1]:11434/v1/chat/completions"),
        ]
        for (base, expected) in cases {
            let (p, t, config) = Self.custom(base)
            #expect(await run(p) == nil, "\(base.debugDescription)")
            let sent = try #require(t.requests.first, "\(base.debugDescription) sent nothing")
            #expect(sent.url.absoluteString == expected, "\(base.debugDescription)")
            #expect(sent.allowedHosts == [config.host].compactMap { $0 }, "\(base.debugDescription)")
            #expect(HostAllowList.host(sent.url) == config.host, "\(base.debugDescription)")
        }
    }

    /// Refused base addresses: nothing is sent, and the configuration has no address (so no
    /// host to consent to, and it counts as off this Mac). Each would otherwise send to
    /// another host, carry credentials, or put the path somewhere else in the address.
    @Test func trickyBaseAddressesAreRefused() async {
        let refused = [
            "", "   ", "llm.example.com/v1", "//llm.example.com/v1", "ftp://llm.example.com/v1", "file:///etc",
            // No host until the path is joined on: `https://` + `/chat/completions` is host `chat`.
            "https://", "https:/", "https:", "https:///v1",
            // Credentials, before or around the host.
            "https://evil.example@llm.example.com/v1", "https://user:pw@llm.example.com/v1",
            "https://llm.example.com\\@evil.example/v1", "https://llm.example.com%40evil.example/v1",
            // A query or fragment would swallow the path joined after it.
            "https://llm.example.com/v1?x=1", "https://llm.example.com/v1?", "https://llm.example.com/v1#x",
            "https://llm.example.com#@evil.example",
            // Dot segments, plain or encoded, and encoded separators.
            "https://llm.example.com/v1/../admin", "https://llm.example.com/v1/./x", "https://llm.example.com/..",
            "https://llm.example.com/v1/%2e%2E/admin", "https://llm.example.com/v1/%2E/x",
            "https://llm.example.com/v1%2F..%2Fadmin", "https://llm.example.com/v1%5C..%5Cadmin",
            "https://llm.example.com/v1\\..\\admin",
            // A host read one way here and another way on the wire.
            "https://llm.example.com%2Eevil.example/v1", "https://llm.\u{0435}xample.com/v1",
            // Spaces, controls and broken escapes inside.
            "https://llm.example.com/v 1", "https://llm.example.com/v1\u{0}x", "https://llm.example.com/v1\nx",
            "https://llm.example.com/v%zz", "https://llm.example.com/v%2",
            // Host names that aren't: empty labels, a trailing dot, hyphens at a label's ends.
            "https://..", "https://-", "https://a..b/v1", "https://api.openai.com./v1", "https://-a.example/v1",
            "https://a-.example/v1", "https://[]/v1",
        ]
        for base in refused {
            let (p, t, config) = Self.custom(base)
            #expect(config.url == nil, "\(base.debugDescription) was accepted as \(config.url?.absoluteString ?? "")")
            #expect(config.host == nil, "\(base.debugDescription)")
            #expect(config.locality == .remote, "\(base.debugDescription)")
            let error = await run(p)
            #expect(error != nil, "\(base.debugDescription) went through")
            #expect(t.requests.isEmpty, "\(base.debugDescription) sent \(t.requests.map(\.url.absoluteString))")
        }
    }

    /// The presets' own addresses, and Anthropic's paths, still come out as before.
    @Test func presetAddressesAreUnchanged() async throws {
        let expected: [ProviderPreset: String] = [
            .openAI: "https://api.openai.com/v1/chat/completions",
            .deepSeek: "https://api.deepseek.com/chat/completions",
            .kimi: "https://api.moonshot.ai/v1/chat/completions",
            .openRouter: "https://openrouter.ai/api/v1/chat/completions",
            .ollama: "http://localhost:11434/v1/chat/completions",
            .lmStudio: "http://localhost:1234/v1/chat/completions",
        ]
        for (preset, url) in expected {
            let config = ProviderConfig(id: ProviderID(rawValue: preset.rawValue), preset: preset, model: "m")
            let t = RecordedTransport([.init(text: Fixtures.openAIText)])
            let p = OpenAICompatibleProvider(config, allowList: HostAllowList(), transport: t, key: { "sk-test" })
            #expect(await run(p) == nil, "\(preset)")
            #expect(t.requests.first?.url.absoluteString == url, "\(preset)")
        }
        for base in ["https://api.anthropic.com", "https://api.anthropic.com/", "https://API.anthropic.com//"] {
            let config = ProviderConfig(id: "anthropic", preset: .anthropic, baseURL: base, model: "claude-test")
            let t = RecordedTransport([.init(text: Fixtures.anthropicToolUse)])
            let p = AnthropicProvider(config, allowList: HostAllowList(), transport: t, key: { "sk-test" })
            #expect(await run(p) == nil, "\(base)")
            #expect(t.requests.first?.url.absoluteString == "https://api.anthropic.com/v1/messages", "\(base)")
        }
    }
}

// MARK: 3. An allowance doesn't outlive its provider

@Suite struct ProviderAllowanceTests {
    static let base = "https://llm.example.com/v1"
    static let models = URL(string: "https://llm.example.com/v1/models")!

    /// A provider of another kind made under the same id inherits nothing: the allowance was
    /// given to a custom server, not to whatever has that id next.
    @Test func anotherKindOfProviderUnderTheSameIdInheritsNothing() {
        var allow = HostAllowList()
        let work = ProviderConfig(id: "work", preset: .openAICompatible, baseURL: Self.base)
        let given = allow.allow(URL(string: Self.base)!, for: work)
        #expect(given)
        #expect(allow.permits(Self.models, for: work))
        for preset in [ProviderPreset.ollama, .lmStudio] {
            let other = ProviderConfig(id: "work", preset: preset, baseURL: Self.base)
            #expect(!allow.permits(Self.models, for: other), "\(preset)")
        }
    }

    /// A provider removed takes its allowances with it: one made later under the same id,
    /// same kind and same address, has to be allowed again.
    @Test func aRemovedProvidersAllowancesGoWithIt() {
        var allow = HostAllowList()
        let work = ProviderConfig(id: "work", preset: .openAICompatible, baseURL: Self.base)
        let other = ProviderConfig(id: "other", preset: .openAICompatible, baseURL: Self.base)
        allow.allow(URL(string: Self.base)!, for: work)
        allow.allow(URL(string: Self.base)!, for: other)
        allow.forget("work")
        #expect(!allow.permits(Self.models, for: work))
        #expect(allow.permits(Self.models, for: other))
        #expect(allow.hosts(for: "work").isEmpty)
    }

    /// The list as loaded keeps only the allowances of providers that still exist, as the
    /// kind they were given to: a removal that skipped `forget` leaves nothing behind.
    @Test func loadingKeepsOnlyLiveProvidersAllowances() throws {
        var allow = HostAllowList()
        let work = ProviderConfig(id: "work", preset: .openAICompatible, baseURL: Self.base)
        let other = ProviderConfig(id: "other", preset: .openAICompatible, baseURL: Self.base)
        let gone = ProviderConfig(id: "gone", preset: .openAICompatible, baseURL: Self.base)
        for c in [work, other, gone] { allow.allow(URL(string: Self.base)!, for: c) }
        let stored = try JSONEncoder().encode(allow)
        let reborn = ProviderConfig(id: "other", preset: .ollama, baseURL: Self.base)
        let loaded = try JSONDecoder().decode(HostAllowList.self, from: stored).keeping(only: [work, reborn])
        #expect(loaded.permits(Self.models, for: work))
        #expect(!loaded.permits(Self.models, for: reborn))
        #expect(!loaded.permits(Self.models, for: gone))
        #expect(loaded.hosts(for: "other").isEmpty && loaded.hosts(for: "gone").isEmpty)
    }

    /// A saved entry this version can't read is left out, the others kept; a list saved in
    /// the old shape (`[id: [host]]`) reads as empty.
    @Test func savedAllowancesAreReadOneByOne() throws {
        let saved =
            #"{"grants":{"work":{"preset":"openAICompatible","hosts":["llm.example.com"]},"#
            + #""later":{"preset":"someFutureKind","hosts":["x.example"]}}}"#
        let list = try JSONDecoder().decode(HostAllowList.self, from: Data(saved.utf8))
        #expect(list.hosts(for: "work") == ["llm.example.com"] && list.hosts(for: "later").isEmpty)
        let old = try JSONDecoder().decode(
            HostAllowList.self, from: Data(#"{"allowed":{"work":["llm.example.com"]}}"#.utf8))
        #expect(old.allowed.isEmpty)
    }

    /// An allowance is for an address the user typed for that provider: https off this Mac.
    @Test func onlyAnHTTPSAddressOffThisMacIsAnAllowance() {
        var allow = HostAllowList()
        let work = ProviderConfig(id: "work", preset: .openAICompatible, baseURL: Self.base)
        let plain = allow.allow(URL(string: "http://llm.example.com/v1")!, for: work)
        let loopback = allow.allow(URL(string: "https://localhost/v1")!, for: work)
        let hostless = allow.allow(URL(string: "https:///v1")!, for: work)
        #expect(!plain && !loopback && !hostless)
        #expect(allow.allowed.isEmpty)
    }
}

// MARK: 4. Only PlatformNetwork makes a ProviderNetwork

@Suite struct ProviderNetworkMakerTests {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    static func swiftFiles(under dir: String) -> [URL] {
        let e = FileManager.default.enumerator(at: repo.appending(path: dir), includingPropertiesForKeys: nil)
        return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }

    /// Code with its comments taken out, read as Swift reads it: `//` to the end of the line
    /// and `/* … */` (nested) are comments only outside a string literal, so a `//` or `/*`
    /// in `"…"`, `"""…"""` or a raw `#"…"#` hides nothing; a string's own text is kept, and
    /// so is the code in its interpolations (`\(…)`, `\#(…)`), where strings and comments
    /// are read again. A comment leaves its line breaks, so line numbers stay right. Not read
    /// as such: regex literals (`/…/`, `#/…/#`), which no source here uses near this type.
    static func code(_ text: String) -> String {
        enum Frame {
            case string(hashes: Int, multiline: Bool)
            case interpolation(depth: Int)
        }
        let s = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var stack: [Frame] = []
        var i = 0
        func at(_ k: Int, _ literal: String) -> Bool {
            var j = k
            for c in literal.unicodeScalars {
                guard j < s.count, s[j] == c else { return false }
                j += 1
            }
            return true
        }
        func take(_ n: Int) {
            out.append(contentsOf: s[i..<min(i + n, s.count)])
            i += n
        }
        while i < s.count {
            if case .string(let hashes, let multiline)? = stack.last {
                let close = (multiline ? "\"\"\"" : "\"") + String(repeating: "#", count: hashes)
                let escape = "\\" + String(repeating: "#", count: hashes)
                if at(i, close) {
                    take(close.unicodeScalars.count)
                    stack.removeLast()
                } else if at(i, escape) {
                    let n = escape.unicodeScalars.count
                    let opens = i + n < s.count && s[i + n] == "("
                    take(n + 1)
                    if opens { stack.append(.interpolation(depth: 0)) }
                } else {
                    take(1)
                }
                continue
            }
            if at(i, "//") {
                while i < s.count, s[i] != "\n" { i += 1 }
                continue
            }
            if at(i, "/*") {
                var depth = 0
                repeat {
                    if at(i, "/*") {
                        depth += 1
                        i += 2
                    } else if at(i, "*/") {
                        depth -= 1
                        i += 2
                    } else {
                        if s[i] == "\n" { out.append("\n") }
                        i += 1
                    }
                } while depth > 0 && i < s.count
                out.append(" ")
                continue
            }
            var hashes = 0
            while i + hashes < s.count, s[i + hashes] == "#" { hashes += 1 }
            if i + hashes < s.count, s[i + hashes] == "\"" {
                let multiline = at(i + hashes, "\"\"\"")
                take(hashes + (multiline ? 3 : 1))
                stack.append(.string(hashes: hashes, multiline: multiline))
                continue
            }
            if hashes > 0 {
                take(hashes)
                continue
            }
            if case .interpolation(let depth)? = stack.last {
                if s[i] == "(" {
                    stack[stack.count - 1] = .interpolation(depth: depth + 1)
                } else if s[i] == ")" {
                    if depth == 0 {
                        stack.removeLast()
                    } else {
                        stack[stack.count - 1] = .interpolation(depth: depth - 1)
                    }
                }
            }
            take(1)
        }
        return String(out)
    }

    /// Every way to reach `ProviderNetwork`'s initialiser in source text: the type followed
    /// by `(` or `.init` (a call, or the initialiser taken as a value), or its `gating:`
    /// label, plain or in backticks (`.init(gating:`, `Self(gating:`, `type(of:).init(…`).
    static let makers = [#"\bProviderNetwork\s*(\(|\.\s*init\b)"#, #"`?\bgating`?\s*:"#]

    /// Where each pattern matches in `text`, as offsets.
    static func hits(_ text: String) -> [Int] {
        makers.flatMap { p in
            let re = try! NSRegularExpression(pattern: p)
            return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range.location)
        }
    }

    /// Outside tests, `ProviderNetwork`'s initialiser is reached only inside
    /// `PlatformNetwork.providerNetwork(log:prefs:)`; nothing extends the type, and it has one
    /// initialiser, whose `gating:` label every call has to spell.
    @Test func onlyPlatformNetworkMakesAProviderNetwork() throws {
        var outside: [String] = []
        var inside = 0
        for dir in ["Sources", "App"] {
            for f in Self.swiftFiles(under: dir) {
                let text = Self.code(try String(contentsOf: f, encoding: .utf8))
                let name = f.lastPathComponent
                #expect(
                    text.range(of: #"extension\s+(NexusAI\.)?ProviderNetwork\b"#, options: .regularExpression) == nil,
                    "\(name) extends ProviderNetwork")
                // The body of `providerNetwork(log:prefs:)` in PlatformNetwork's file, if here.
                var allowed: Range<Int>?
                if text.contains("enum PlatformNetwork"),
                    let fn = text.range(
                        of: #"func providerNetwork\(log: NetworkLog, prefs: Preferences\)"#,
                        options: .regularExpression),
                    let end = text.range(of: "\n    }\n", range: fn.upperBound..<text.endIndex)
                {
                    allowed =
                        text.distance(
                            from: text.startIndex, to: fn.upperBound)..<text.distance(
                            from: text.startIndex, to: end.lowerBound)
                }
                for at in Self.hits(text) {
                    if let allowed, allowed.contains(at) {
                        inside += 1
                        continue
                    }
                    let line = text.prefix(at).filter { $0 == "\n" }.count + 1
                    outside.append("\(name):\(line)")
                }
            }
        }
        #expect(outside.isEmpty, "ProviderNetwork's initialiser reached outside PlatformNetwork: \(outside)")
        #expect(inside == 2, "PlatformNetwork.providerNetwork makes it once, by its label")

        let transport = try String(
            contentsOf: Self.repo.appending(path: "Sources/NexusAI/ProviderTransport.swift"), encoding: .utf8)
        let start = try #require(transport.range(of: "public struct ProviderNetwork: Sendable {"))
        let end = try #require(transport.range(of: "\n}\n", range: start.upperBound..<transport.endIndex))
        let body = Self.code(String(transport[start.upperBound..<end.lowerBound]))
        #expect(body.components(separatedBy: "init(").count - 1 == 1, "ProviderNetwork has one initialiser")
        #expect(body.contains("package init(gating base:"), "its one initialiser is labelled gating:")
    }

    /// The patterns find the ways round a plain search that the review of this change
    /// compiled, and not the type used as a type.
    @Test func theSearchFindsEveryWayToMakeOne() {
        let ways = [
            "let n = ProviderNetwork(gating: t) { true }",
            "let n: ProviderNetwork = .init(gating: t) { true }",
            "let make: (any ProviderTransport, @escaping @Sendable () -> Bool) -> ProviderNetwork = ProviderNetwork.init",
            "let n = ProviderNetwork(`gating`: t) { true }",
            "let u = \"https://x\"; let n = ProviderNetwork (gating: t) { true }",
            "let note = \" // \"; let n = ProviderNetwork(gating: t) { true }",
            "let note = \" /* \"; let n = ProviderNetwork(gating: t) { true } // \" */ \"",
            "let q = \"\\\" // \"; let n = ProviderNetwork(gating: t) { true }",
            "let r = #\" \" // \"#; let n = ProviderNetwork(gating: t) { true }",
            "let m = \"\"\"\n // \"\n \"\"\"; let n = ProviderNetwork(gating: t) { true }",
            "let i = \"\\(\" // \")\"; let n = ProviderNetwork(gating: t) { true }",
            "let i = \"\\(f(\")\")) // \"; let n = ProviderNetwork(gating: t) { true }",
            "let n = NexusAI.ProviderNetwork . init(gating: t, remoteAllowed: { true })",
            "/* x */ let n: ProviderNetwork = .init(gating: t) { true }",
        ]
        for w in ways { #expect(!Self.hits(Self.code(w)).isEmpty, "\(w)") }
        let fine = [
            "func f(_ n: ProviderNetwork) -> ProviderNetwork? { n }", "let ns: [ProviderNetwork] = []",
            "// ProviderNetwork(gating: t)", "/// `ProviderNetwork(gating:`",
            "let u = \"https://x\" // ProviderNetwork(gating: t)", "/* a /* nested */ ProviderNetwork(gating: t) */",
            "/* \" */ let s = 1 // ProviderNetwork(gating: t)",
        ]
        for f in fine { #expect(Self.hits(Self.code(f)).isEmpty, "\(f)") }
    }
}
