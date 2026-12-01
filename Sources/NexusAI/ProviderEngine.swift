import Foundation
import NexusCore

/// The AI features on any provider (OPN-120, OPN-163): ghost ideas, plans of edits and text
/// answers, asked the way `AppleEngine` asks Apple's model. Structured answers come from a
/// forced tool call where the provider has tools (so a generated map is a tool call), and
/// from a JSON reply otherwise. Before anything leaves this Mac, the request is masked with
/// placeholders (`MaskSession`), and every answer is restored before it reaches the map or
/// the screen.
public struct ProviderEngine: AIEngine {
    public var provider: any ModelProvider
    /// Data masking (Settings › Privacy & Data), applied when the provider is off this Mac.
    /// Nil sends the request as it is.
    public var masking: Masker.Options?

    public init(_ provider: any ModelProvider, masking: Masker.Options? = Masker.Options()) {
        self.provider = provider
        self.masking = masking
    }

    public var availability: AIAvailability { provider.availability }
    public var capabilities: AICapabilities { provider.capabilities }
    public func prewarm() {}

    /// What the provider sees: the request, masked with placeholders when it leaves this
    /// Mac, and the session that restores the answer.
    public func prepare(_ r: AIRequest) -> (request: AIRequest, mask: MaskSession) {
        guard provider.locality.leavesDevice, let options = masking else { return (r, .off) }
        var mask = MaskSession(
            options: options,
            texts: [r.prompt, r.outline, r.anchorPath, r.anchorText] + r.existingChildren + r.history.map(\.text))
        var out = r
        out.prompt = mask.mask(r.prompt)
        out.outline = mask.mask(r.outline)
        out.anchorPath = mask.mask(r.anchorPath)
        out.anchorText = mask.mask(r.anchorText)
        out.existingChildren = r.existingChildren.map { mask.mask($0) }
        out.history = r.history.map { msg in
            var copy = msg
            copy.text = mask.mask(msg.text)
            return copy
        }
        return (out, mask)
    }

    // MARK: Ghost ideas

    public func ideas(_ request: AIRequest) -> AsyncThrowingStream<GhostIdea, any Error> {
        let (r, mask) = prepare(request)
        let engine = self
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch r.action {
                    case .breakdown, .sprintPlan:
                        for idea in try await engine.breakdown(r, mask: mask) { continuation.yield(idea) }
                    case .todos:
                        for idea in try await engine.todos(r, mask: mask) { continuation.yield(idea) }
                    default:
                        try await engine.streamIdeas(r, mask: mask) { continuation.yield($0) }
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
    func streamIdeas(_ r: AIRequest, mask: MaskSession, emit: (GhostIdea) -> Void) async throws {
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
            system: AppleEngine.base + mask.instruction, messages: [.user(prompt)], maxTokens: 400)
        var pending = ""
        var count = 0
        for try await e in provider.stream(request) {
            guard case .text(let t) = e else { continue }
            pending += t
            while let nl = pending.firstIndex(of: "\n"), count < 5 {
                let line = String(pending[..<nl])
                pending = String(pending[pending.index(after: nl)...])
                if let title = Self.title(line).flatMap(mask.title) {
                    emit(GhostIdea(text: title))
                    count += 1
                }
            }
        }
        if count < 5, let title = Self.title(pending).flatMap(mask.title) { emit(GhostIdea(text: title)) }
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

    func breakdown(_ r: AIRequest, mask: MaskSession = .off) async throws -> [GhostIdea] {
        let prompt =
            "\(AppleEngine.context(r))\n\nToday is \(TaskDate.today()). Break “\(r.anchorText)” down into phases of "
            + "work\(r.action == .sprintPlan ? " (sprints)" : ""). \(r.prompt)"
        let out = try await structured(prompt, system: AppleEngine.base + mask.instruction, tool: Self.phases)
        let start = TaskDate(((out["start"] as? String) ?? "").trimmingCharacters(in: .whitespaces))
        let phases = (out["phases"] as? [[String: Any]] ?? []).prefix(4)
        return phases.enumerated().compactMap { i, p -> GhostIdea? in
            guard let raw = (p["title"] as? String)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty,
                let title = mask.title(raw)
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

    func todos(_ r: AIRequest, mask: MaskSession = .off) async throws -> [GhostIdea] {
        let prompt = "\(AppleEngine.context(r))\n\nTurn “\(r.anchorText)” into checkable to-do steps. \(r.prompt)"
        let out = try await structured(prompt, system: AppleEngine.base + mask.instruction, tool: Self.steps)
        return (out["steps"] as? [String] ?? []).prefix(7).compactMap { s -> GhostIdea? in
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, let title = mask.title(t) else { return nil }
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
        let (r, mask) = prepare(request)
        let depth = r.depth == .quick ? "Answer briefly." : r.depth == .deep ? "Think it through carefully." : ""
        let system =
            AppleEngine.base
            + (r.discussion
                ? " This is Discussion mode: answer the question and never propose edits (leave adds and renames empty)."
                : " When edits would help, propose them as adds and renames using exact topic titles.")
            + mask.instruction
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
            guard let p = mask.title(parent), let t = mask.title(text) else {
                dropped += 1
                continue
            }
            adds.append(PlanDraft.Add(parent: p, text: t))
        }
        var renames: [PlanDraft.Rename] = []
        for a in out["renames"] as? [[String: Any]] ?? [] {
            guard let from = a["from"] as? String, let to = a["to"] as? String else { continue }
            guard let f = mask.title(from), let t = mask.title(to) else {
                dropped += 1
                continue
            }
            renames.append(PlanDraft.Rename(from: f, to: t))
        }
        var answer = mask.text((out["answer"] as? String) ?? "")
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
        let (r, mask) = prepare(request)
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
            system: AppleEngine.base + mask.instruction,
            messages: [.user("\(AppleEngine.context(r))\n\n\(ask) \(extra)")])
        let events = provider.stream(request)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var whole = ""
                    var restorer = StreamRestorer(mask)
                    for try await e in events {
                        guard case .text(let t) = e else { continue }
                        let ready = restorer.feed(t)
                        guard !ready.isEmpty else { continue }
                        whole += ready
                        continuation.yield(whole)
                    }
                    let rest = restorer.finish()
                    if !rest.isEmpty { continuation.yield(whole + rest) }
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
                toolChoice: .named(tool.name))
        } else {
            request = ModelRequest(
                system: system + " Reply with one JSON object, and nothing else, matching this JSON Schema (under "
                    + "\"s\"): \(schema)", messages: messages)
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

/// Picks the provider behind every AI feature (OPN-120). With no provider chosen, which is
/// how OpenNexus starts, every request goes to Apple's on-device model unchanged. A chosen
/// provider is used through `ProviderEngine`, masked when it leaves this Mac; and `route` is
/// the one place a document that stays on this Mac refuses cloud providers (OPN-126).
public final class AIRouter: AIEngine, @unchecked Sendable {
    public let onDevice: any AIEngine
    private let lock = NSLock()
    private var chosen: (any ModelProvider)?
    private var stayLocal = false
    private var maskOptions = Masker.Options()

    public init(onDevice: any AIEngine = AppleEngine()) {
        self.onDevice = onDevice
    }

    /// The provider Settings › AI turned on (OPN-123); nil for the on-device model.
    public var provider: (any ModelProvider)? {
        get { lock.withLock { chosen } }
        set { lock.withLock { chosen = newValue } }
    }

    /// The document's "local only" lock (OPN-126).
    public var localOnly: Bool {
        get { lock.withLock { stayLocal } }
        set { lock.withLock { stayLocal = newValue } }
    }

    /// Settings › Privacy & Data › Data masking, for providers off this Mac.
    public var masking: Masker.Options {
        get { lock.withLock { maskOptions } }
        set { lock.withLock { maskOptions = newValue } }
    }

    /// The engine for the next request. Throws `ProviderError.localOnly` when the document
    /// stays on this Mac and the provider doesn't.
    public func route() throws -> any AIEngine {
        let (p, local, options) = lock.withLock { (chosen, stayLocal, maskOptions) }
        guard let p, p.id != .apple else { return onDevice }
        if local && p.locality.leavesDevice { throw ProviderError.localOnly }
        return ProviderEngine(p, masking: options)
    }

    /// A refused route still reads as ready, so the request runs and explains the refusal.
    public var availability: AIAvailability { (try? route())?.availability ?? .ready }
    public var capabilities: AICapabilities { (try? route())?.capabilities ?? onDevice.capabilities }

    public func prewarm() { (try? route())?.prewarm() }

    public func ideas(_ request: AIRequest) -> AsyncThrowingStream<GhostIdea, any Error> {
        do { return try route().ideas(request) } catch { return AsyncThrowingStream { $0.finish(throwing: error) } }
    }

    public func draft(_ request: AIRequest) async throws -> PlanDraft {
        try await route().draft(request)
    }

    public func text(_ request: AIRequest) -> AsyncThrowingStream<String, any Error> {
        do { return try route().text(request) } catch { return AsyncThrowingStream { $0.finish(throwing: error) } }
    }
}
