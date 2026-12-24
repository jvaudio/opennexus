import Foundation
import NexusCore

/// The AI features on any provider (OPN-120, OPN-163): ghost ideas, plans of edits and text
/// answers, asked the way `AppleEngine` asks Apple's model. Structured answers come from a
/// forced tool call where the provider has tools (so a generated map is a tool call), and
/// from a JSON reply otherwise. Masking and the document's lock are the provider's
/// (`GuardedProvider`); here, a title that names a placeholder the request didn't make
/// (`MaskSession.unresolved`) never reaches the map.
///
/// Made only inside the package (review of PR 41, F4): the app reaches one through its
/// document's `AIRouter`, around a provider behind that document's lock, never around a
/// provider of its own.
public struct ProviderEngine: AIEngine {
    public package(set) var provider: any ModelProvider

    package init(_ provider: any ModelProvider) {
        self.provider = provider
    }

    public var availability: AIAvailability { provider.availability }
    public var capabilities: AICapabilities { provider.capabilities }
    public func prewarm() {}

    /// Text for the map: nil when it names hidden text the model didn't have.
    static func mapText(_ s: String) -> String? { s.contains(MaskSession.unresolved) ? nil : s }

    /// Text for the screen: hidden text the model didn't have shows as "[hidden]".
    static func display(_ s: String) -> String { s.replacingOccurrences(of: MaskSession.unresolved, with: "[hidden]") }

    // MARK: Ghost ideas

    public func ideas(_ request: AIRequest) -> AsyncThrowingStream<GhostIdea, any Error> {
        let r = request
        let engine = self
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch r.action {
                    case .breakdown, .sprintPlan:
                        for idea in try await engine.breakdown(r) { continuation.yield(idea) }
                    case .todos:
                        for idea in try await engine.todos(r) { continuation.yield(idea) }
                    default:
                        try await engine.streamIdeas(r) { continuation.yield($0) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One idea per line, each passed on as soon as the next line starts. A line that names
    /// a placeholder this request didn't make is dropped.
    func streamIdeas(_ r: AIRequest, emit: (GhostIdea) -> Void) async throws {
        let anchor = r.anchorText
        let ask: String =
            switch r.action {
            case .findGaps: "What is missing under “\(anchor)”? Suggest the gaps as new child topics."
            case .threats: "Suggest security threats to “\(anchor)” as short child topics."
            default: "Suggest new child topics for “\(anchor)”."
            }
        let prompt =
            "\(AppleEngine.context(r))\n\n\(ask) \(r.prompt)\n\nReply with three to five topic titles of one to five "
            + "words, one per line, and nothing else."
        let request = ModelRequest(
            system: AppleEngine.base, messages: [.user(prompt)], maxTokens: 400)
        var pending = ""
        var count = 0
        for try await e in provider.stream(request) {
            guard case .text(let t) = e else { continue }
            pending += t
            while let nl = pending.firstIndex(of: "\n"), count < 5 {
                let line = String(pending[..<nl])
                pending = String(pending[pending.index(after: nl)...])
                if let title = Self.title(line).flatMap(Self.mapText) {
                    emit(GhostIdea(text: title))
                    count += 1
                }
            }
        }
        if count < 5, let title = Self.title(pending).flatMap(Self.mapText) { emit(GhostIdea(text: title)) }
    }

    /// A line as a topic title: no bullet, number or trailing punctuation.
    static func title(_ line: String) -> String? {
        var s = line.trimmingCharacters(in: .whitespaces)
        s = s.replacing(#/^(?:[-*•]+|\d+[.)])\s*/#, with: "")
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " .;:*\"“”"))
        return s.isEmpty || s.count > 80 ? nil : s
    }

    static let phases = ToolSpec(
        name: "plan_phases", description: "Record a work breakdown: phases with priority and duration.",
        parameters: .schema([
            "start": .text(
                "The first phase's start date as yyyy-MM-dd when the request or the map names one; "
                    + "otherwise an empty string"),
            "phases": .list(
                of: .schema([
                    "title": .text("Short phase title, such as 'Content' or 'QA & launch'"),
                    "priority": .integer(description: "Priority from 1 (highest) to 3", in: 1...3),
                    "weeks": .integer(description: "Duration in weeks", in: 1...12),
                ]), description: "Two to four phases in order", count: 2...4),
        ]))

    func breakdown(_ r: AIRequest) async throws -> [GhostIdea] {
        let prompt =
            "\(AppleEngine.context(r))\n\nToday is \(TaskDate.today()). Break “\(r.anchorText)” down into phases of "
            + "work\(r.action == .sprintPlan ? " (sprints)" : ""). \(r.prompt)"
        let out = try await structured(prompt, system: AppleEngine.base, tool: Self.phases)
        let start = TaskDate(((out["start"] as? String) ?? "").trimmingCharacters(in: .whitespaces))
        let phases = (out["phases"] as? [[String: Any]] ?? []).prefix(4)
        return phases.enumerated().compactMap { i, p -> GhostIdea? in
            guard let raw = (p["title"] as? String)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty,
                let title = Self.mapText(raw)
            else { return nil }
            let priority = min(max(Self.int(p["priority"]) ?? 2, 1), 3)
            let weeks = min(max(Self.int(p["weeks"]) ?? 1, 1), 12)
            return GhostIdea(
                text: title, markers: ["priority-\(priority)"], labels: ["\(weeks) wk"], start: i == 0 ? start : nil,
                workingDays: weeks * 5)
        }
    }

    static let steps = ToolSpec(
        name: "list_steps", description: "Record checkable to-do steps.",
        parameters: .schema([
            "steps": .list(
                of: .text("A short imperative step, such as 'Write role brief'"),
                description: "Three to seven short imperative steps", count: 3...7)
        ]))

    func todos(_ r: AIRequest) async throws -> [GhostIdea] {
        let prompt = "\(AppleEngine.context(r))\n\nTurn “\(r.anchorText)” into checkable to-do steps. \(r.prompt)"
        let out = try await structured(prompt, system: AppleEngine.base, tool: Self.steps)
        return (out["steps"] as? [String] ?? []).prefix(7).compactMap { s -> GhostIdea? in
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, let title = Self.mapText(t) else { return nil }
            return GhostIdea(text: title, todo: true)
        }
    }

    // MARK: Plans of edits

    static let edits = ToolSpec(
        name: "propose_edits", description: "Answer about the map and, unless discussing, propose edits to it.",
        parameters: .schema([
            "answer": .text("A short, direct answer in one to three sentences, naming topics in the map"),
            "adds": .list(
                of: .schema([
                    "parent": .text("The exact title of an existing topic, or of another topic being added"),
                    "text": .text("The new topic's title, one to six words"),
                ]), description: "New topics to add. Use an empty list when no edits are needed.", count: 0...24),
            "renames": .list(
                of: .schema([
                    "from": .text("The exact current title"),
                    "to": .text("The new title"),
                ]), description: "Topics to rename. Use an empty list when nothing should be renamed.", count: 0...8),
        ]))

    public func draft(_ request: AIRequest) async throws -> PlanDraft {
        let r = request
        let depth = r.depth == .quick ? "Answer briefly." : r.depth == .deep ? "Think it through carefully." : ""
        let system =
            AppleEngine.base
            + (r.discussion
                ? " This is Discussion mode: answer the question and never propose edits (leave adds and renames empty)."
                : " When edits would help, propose them as adds and renames using exact topic titles.")
        let task: String =
            switch r.action {
            case .rewrite: "Rewrite the topic titles under “\(r.anchorText)” to be shorter and clearer, as renames."
            case .reorganize: "Reorganize “\(r.anchorText)” so related topics group together; propose adds and renames."
            case .generateMap: "Generate a map about: \(r.prompt). Add topics under “\(r.anchorText)”."
            case .importToMap: "Turn this text into topics under “\(r.anchorText)”:\n\(r.prompt)"
            case .describeToDiagram: "Describe this as a diagram under “\(r.anchorText)”: \(r.prompt)"
            default: r.prompt
            }
        var messages: [ModelMessage] = r.history.suffix(6).map { m -> ModelMessage in
            m.role == "user" ? ModelMessage.user(m.text) : ModelMessage.assistant(m.text)
        }
        messages.append(.user("\(AppleEngine.context(r))\n\n\(task)\n\(depth)"))
        let out = try await structured(messages, system: system, tool: Self.edits)
        // Names come back restored; an edit naming a placeholder this request didn't make is
        // dropped and counted, never written into the map.
        var dropped = 0
        var adds: [PlanDraft.Add] = []
        for a in out["adds"] as? [[String: Any]] ?? [] {
            guard let parent = a["parent"] as? String, let text = a["text"] as? String else { continue }
            guard let p = Self.mapText(parent), let t = Self.mapText(text) else {
                dropped += 1
                continue
            }
            adds.append(PlanDraft.Add(parent: p, text: t))
        }
        var renames: [PlanDraft.Rename] = []
        for a in out["renames"] as? [[String: Any]] ?? [] {
            guard let from = a["from"] as? String, let to = a["to"] as? String else { continue }
            guard let f = Self.mapText(from), let t = Self.mapText(to) else {
                dropped += 1
                continue
            }
            renames.append(PlanDraft.Rename(from: f, to: t))
        }
        var answer = Self.display((out["answer"] as? String) ?? "")
        if dropped > 0, !r.discussion { answer += " " + Self.droppedNote(dropped) }
        return PlanDraft(answer: answer, adds: r.discussion ? [] : adds, renames: r.discussion ? [] : renames)
    }

    static func droppedNote(_ n: Int) -> String {
        n == 1
            ? "One suggested edit was left out: it named hidden text the model didn’t have."
            : "\(n) suggested edits were left out: they named hidden text the model didn’t have."
    }

    // MARK: Text answers

    /// Streamed as the whole answer so far, as `AIEngine.text` promises.
    public func text(_ request: AIRequest) -> AsyncThrowingStream<String, any Error> {
        let r = request
        let ask: String =
            switch r.action {
            case .summarize: "Summarize “\(r.anchorText)” in two or three sentences."
            case .explain: "Explain “\(r.anchorText)” to someone new to it, in a short paragraph."
            case .writeUp: "Write the map up as a short document with headings, in Markdown."
            case .diagramAsCode: "Write this map as a Mermaid mindmap diagram. Reply with the code only."
            default: r.prompt
            }
        let extra = r.action == .summarize || r.action == .explain ? r.prompt : ""
        let request = ModelRequest(
            system: AppleEngine.base,
            messages: [.user("\(AppleEngine.context(r))\n\n\(ask) \(extra)")])
        let events = provider.stream(request)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var whole = ""
                    for try await e in events {
                        guard case .text(let t) = e else { continue }
                        whole += t
                        continuation.yield(Self.display(whole))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Structured answers

    func structured(_ prompt: String, system: String, tool: ToolSpec) async throws -> [String: Any] {
        try await structured([.user(prompt)], system: system, tool: tool)
    }

    /// The tool's arguments, from a forced call where the provider has tools, or from a JSON
    /// object in the reply (a model that ignored the tool, or has none).
    func structured(_ messages: [ModelMessage], system: String, tool: ToolSpec) async throws -> [String: Any] {
        let schema = String(decoding: ProviderHTTP.json(["s": tool.parameters.foundation]), as: UTF8.self)
        let request: ModelRequest
        if provider.capabilities.tools {
            request = ModelRequest(
                system: system + " Answer by calling \(tool.name).", messages: messages, tools: [tool],
                toolChoice: .named(tool.name), expectsJSON: true)
        } else {
            request = ModelRequest(
                system: system + " Reply with one JSON object, and nothing else, matching this JSON Schema (under "
                    + "\"s\"): \(schema)", messages: messages, expectsJSON: true)
        }
        let (text, calls) = try await provider.collect(request)
        if let call = calls.first(where: { $0.name == tool.name }), let o = call.object { return o }
        if let o = Self.jsonObject(in: text) { return o }
        throw ProviderError.unusableAnswer
    }

    /// The first JSON object in `text`, which may be wrapped in prose or a code fence.
    static func jsonObject(in text: String) -> [String: Any]? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else {
            return nil
        }
        return ProviderHTTP.object(String(text[open...close]))
    }

    static func int(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }
}

/// Where a request goes, as the router decides it before anything is sent (OPN-125, routing
/// R3; design §2 (e)): what R4's badge shows before sending and saves with each answer.
/// Codable, so an answer can keep it; nothing saves one yet.
public struct AIDestination: Codable, Equatable, Sendable {
    /// The provider's name, as people see it ("Apple on-device", "DeepSeek").
    public var name: String
    /// The model runs on this device: in this process, or a server on its loopback.
    public var onDevice: Bool
    /// The request is masked before it leaves (Settings › Privacy & Data › Data masking): it
    /// goes off the device, and the masking options, as read when it was routed, could mask
    /// something. With every kind off and no pattern, nothing is masked and this is false.
    public var masked: Bool
    /// The document was locked (or its lock couldn't be read) when the request was routed,
    /// so it stays on the device.
    public var locked: Bool

    public init(name: String, onDevice: Bool, masked: Bool, locked: Bool) {
        self.name = name
        self.onDevice = onDevice
        self.masked = masked
        self.locked = locked
    }
}

/// Picks the provider behind every AI feature (OPN-120), for one document (OPN-315). With no
/// provider chosen, which is how OpenNexus starts, every request goes to Apple's on-device
/// model unchanged. A chosen provider is always a `GuardedProvider` made for this document,
/// behind its lock (`lock`), the settings its policy reads and masking, and is used through
/// `ProviderEngine`:
/// - `choose(_:allowList:network:key:policy:)` makes it here, with this router's lock;
/// - `choose(external:network:policy:)` puts a provider the factory didn't make behind the
///   same lock, bound to that network and to the host it states, and refuses a guarded
///   provider made for another document (`ProviderError.wrongDocument`).
/// Nothing else can set it. Each request is routed once (`routed()`), reading the lock and
/// the provider's on-off setting then: while the document is locked (or its lock can't be
/// read) a provider off this device is passed over for the on-device model, and so is a
/// provider turned off since it was chosen; the provider's own guard refuses both too, if
/// it's ever called directly. Every other refusal (the switches, consent) is the guard's,
/// before anything is sent: never a silent move to another provider.
///
/// Each open document has one router (`DocumentAI`), shared by all its controllers. Nothing
/// in the app chooses a provider yet (routing slice R4).
public final class AIRouter: AIEngine, @unchecked Sendable {
    public let onDevice: any AIEngine
    /// The lock of the document this router serves: every provider it makes or adopts reads it.
    public let lock: DocumentLock
    private let chosenLock = NSLock()
    private var chosen: GuardedProvider?

    package init(lock: DocumentLock, onDevice: any AIEngine = AppleEngine()) {
        self.lock = lock
        self.onDevice = onDevice
    }

    /// The provider chosen for this document (made by `choose`); nil for the on-device model.
    public var provider: GuardedProvider? { chosenLock.withLock { chosen } }

    /// Chooses the provider `config` describes, made here for this document: behind this
    /// router's lock, on the switches' `network`, with `key` read at each request and
    /// `policy` (on or off, consent, masking) read at each request. Nil, or a configuration
    /// that's off, chooses the on-device model. Returns the provider chosen.
    @discardableResult
    public func choose(
        _ config: ProviderConfig?, allowList: HostAllowList, network: ProviderNetwork,
        key: @escaping @Sendable () -> String?, policy: ProviderPolicy
    ) -> GuardedProvider? {
        let made = config.flatMap {
            ProviderFactory.make($0, allowList: allowList, network: network, key: key, lock: lock, policy: policy)
        }
        chosenLock.withLock { chosen = made }
        // A server that marks its cloud models is asked now, so the first request, and what the
        // interface says of it, needn't wait (D753). Every request makes sure again.
        if let made, made.needsListing { Task { await made.readListing() } }
        return made
    }

    /// Chooses a provider the factory doesn't make (a sign-in provider), behind this document's
    /// lock, the switches of `network` and `policy`. The host its consent must name is the one
    /// the provider itself states, and it sends only through `network`, only to that host
    /// (`AdoptableProvider`, D743); one that states none has every request refused. It is
    /// always off the device, unless it is Apple's model. A provider that is already guarded is
    /// taken as it is, never wrapped twice, and only if it was made for this document: one made
    /// for another document throws `ProviderError.wrongDocument`, and the choice stays as it was.
    @discardableResult
    public func choose(
        external provider: any ModelProvider, network: ProviderNetwork, policy: ProviderPolicy
    ) throws -> GuardedProvider {
        let guarded = try adopt(provider, network: network, policy: policy)
        chosenLock.withLock { chosen = guarded }
        return guarded
    }

    /// `provider` behind this document's lock: the one check that a guarded provider serves
    /// only the document it was made for. An `AdoptableProvider` is taken with its own host and
    /// `network`, pinned to that host, in place of its transport. Any other provider has no
    /// host, so no consent covers it and its `stream` is never called.
    func adopt(
        _ provider: any ModelProvider, network: ProviderNetwork, policy: ProviderPolicy
    ) throws -> GuardedProvider {
        if let g = provider as? GuardedProvider {
            guard g.lock === lock else { throw ProviderError.wrongDocument }
            return g
        }
        let adoptable = provider as? any AdoptableProvider
        let host = adoptable?.destinationHost.lowercased()
        var bound = provider
        if let adoptable, let host {
            bound = adoptable.sending(through: PinnedTransport(base: network.transport, host: host))
        }
        return GuardedProvider(
            bound, host: host, fromPreset: false, lock: lock, remoteAllowed: network.remoteAllowed, policy: policy)
    }

    /// One request's route: the engine that answers it and where it goes, decided together.
    public struct Routed {
        public var engine: any AIEngine
        public var destination: AIDestination
    }

    /// The engine for the next request and its destination, from one reading of the lock and
    /// of the provider's on-off setting, on the task starting the request. Locked or
    /// unreadable, a provider off this device isn't used; nor is a provider turned off since
    /// it was chosen: the request goes to the on-device model (a server on this device still
    /// answers while the document is locked). Keep `destination` with the answer.
    public func routed() -> Routed {
        let (chosen, locked) = pick()
        if let (p, leaves) = chosen {
            let masked = leaves && p.policy.masking().masksAnything
            return Routed(
                engine: ProviderEngine(p),
                destination: AIDestination(name: p.name, onDevice: !leaves, masked: masked, locked: locked))
        }
        let name = (onDevice as? any ModelProvider)?.name ?? AppleEngine.displayName
        return Routed(
            engine: onDevice, destination: AIDestination(name: name, onDevice: true, masked: false, locked: locked))
    }

    /// The provider the next request goes to and whether that is off this device, nil for the
    /// on-device model; and whether the document counts as locked. One reading of each.
    private func pick() -> (chosen: (provider: GuardedProvider, leaves: Bool)?, locked: Bool) {
        let locked = lock.read() != false
        guard let p = provider, p.id != .apple, p.isOn else { return (nil, locked) }
        let leaves = p.locality.leavesDevice
        if leaves && locked { return (nil, locked) }
        return ((provider: p, leaves: leaves), locked)
    }

    /// The engine for the next request, chosen as `routed()` chooses it, without reading what
    /// only its destination needs: the interface asks this whenever it reads `availability`.
    public func route() -> any AIEngine {
        if let (p, _) = pick().chosen { return ProviderEngine(p) }
        return onDevice
    }

    /// Where the next request would go, before it's sent (`routed()`).
    public var destination: AIDestination { routed().destination }

    public var availability: AIAvailability { route().availability }
    public var capabilities: AICapabilities { route().capabilities }
    public func prewarm() { route().prewarm() }
    public func ideas(_ request: AIRequest) -> AsyncThrowingStream<GhostIdea, any Error> {
        onceListed { $0.ideas(request) }
    }
    public func draft(_ request: AIRequest) async throws -> PlanDraft {
        await readListing()
        return try await route().draft(request)
    }
    public func text(_ request: AIRequest) -> AsyncThrowingStream<String, any Error> {
        onceListed { $0.text(request) }
    }

    /// Reads the chosen provider's listing of its cloud models if it hasn't been read (D753).
    /// Await it before `routed()`: until the listing is read, a locked document's request is
    /// routed to the on-device model, and an unlocked one's is said to leave the device.
    package func readListing() async { await provider?.readListing() }

    /// `start` with the engine for the next request, chosen once the listing it depends on has
    /// been read: at once when it already has.
    private func onceListed<T: Sendable>(
        _ start: @escaping @Sendable (any AIEngine) -> AsyncThrowingStream<T, any Error>
    ) -> AsyncThrowingStream<T, any Error> {
        guard provider?.needsListing == true else { return start(route()) }
        return AsyncThrowingStream { c in
            let task = Task {
                await self.readListing()
                do {
                    try Task.checkCancellation()
                    for try await v in start(self.route()) { c.yield(v) }
                    c.finish()
                } catch {
                    c.finish(throwing: error)
                }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}
