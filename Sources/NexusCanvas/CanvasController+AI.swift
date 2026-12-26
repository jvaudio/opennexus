import CoreGraphics
import Foundation
import NexusAI
import NexusCore
import NexusKeys
import NexusScene

public struct GhostState: Equatable, Sendable {
    public var anchor: NodeID
    public var ideas: [GhostIdea] = []
    public var highlighted = 0
    public var loading = true
    public var action: AIAction
    /// "Breaking down…" while the work breakdown runs.
    public var label: String?
    /// Where the request went, until something answered it.
    var going: AIDestination?
    /// What answered, as its guard reported it.
    public var via: AIVia?
}

public struct PromptBarState: Equatable, Sendable {
    public var anchor: NodeID
    public var text = ""
}

extension CanvasController {
    /// Ghost ids in the scene: `ghost:<index>`.
    public static func ghostID(_ i: Int) -> NodeID { Ghost.id(i) }
    public static func ghostIndex(_ id: NodeID) -> Int? { Ghost.index(id) }

    /// Checks the model before every entry point; when it can't run, the reason shows in
    /// place (artboard 29) and nothing else happens. `onDevice`: only Apple's own will do.
    @discardableResult
    func aiCanRun(onDevice: Bool = false) -> Bool {
        store.ai.updateChoice()
        aiAvailability = ai.availability
        let now = onDevice ? aiRouter?.onDevice.availability ?? aiAvailability : aiAvailability
        guard now.canRun else {
            // NexusCore writes "This Mac can’t run…": the iPad and the iPhone name themselves (OPN-54).
            var why = HostDevice.current.says(now.explanation)
            // The chosen provider would have answered, but for this.
            if !onDevice, let route = aiRoute, let passed = route.passedOver {
                why += " " + AIRoute.refused(passed, route.chosen)
            }
            aiNotice = why
            onSceneChange?(true)
            return false
        }
        aiNotice = nil
        return true
    }

    // MARK: Where requests go (OPN-125)

    /// The document's router, when it's what answers here; nil for a stand-in (tests, the tour).
    var aiRouter: AIRouter? { ai as? AIRouter }

    /// Where the next request someone asks for goes; nil for a stand-in.
    var aiRoute: AIRoute? { aiRouter === store.ai.router ? store.ai.route : nil }

    /// The toolbar chip's text: the model that answers, and whether it's ready.
    public var aiChip: String {
        guard let route = aiRoute, route.place != .device else { return aiAvailability.chip }
        let name = route.name(on: .current)
        return aiAvailability == .working ? Loc.f("%@ · working", name) : Loc.f("%@ · ready", name)
    }

    /// Whether anything leaves the device with the next request, in a few words.
    public var aiLeaves: String {
        aiRoute?.leaves(on: .current) ?? HostDevice.current.says(Loc.t("Nothing leaves this Mac"))
    }

    /// Whether the next request is answered by Apple's model.
    public var aiIsOnDevice: Bool { aiRoute.map { $0.place == .device } ?? true }

    /// Holds a request back until it can be routed, and says whether it did:
    /// - a local server that marks its cloud models is asked for its listing first, so that the
    ///   route is decided on what it says (D753);
    /// - a request that would be refused only for want of consent waits for the consent sheet
    ///   (OPN-171), with nothing sent, kept or added to the chat meanwhile.
    /// `again` then makes it from the start, so what it holds, where it goes and every check are
    /// as they are at that moment. It's given the attempt it makes, whose `listed` is the provider
    /// just asked for its listing: that one isn't asked twice for a request, even if it didn't
    /// answer, but another one chosen meanwhile is. `refused` runs if the person doesn't agree.
    private func holdsAI(
        _ attempt: AIAttempt, refused: @escaping @MainActor (CanvasController) -> Void,
        again: @escaping @MainActor (CanvasController, AIAttempt) -> Void
    ) -> Bool {
        guard let router = aiRouter else { return false }
        let canvas = canvasID
        let asked = router.provider
        let choice = AIAttempt.Choice(provider: asked?.id, config: store.ai.chosenConfig)
        if router.needsListing, attempt.listed != choice {
            aiTask?.cancel()
            aiAvailability = .working
            let sealed = store.ai.sealed
            let settings = store.ai.settings
            aiTask = Task { @MainActor [weak self] in
                let read = await router.readListing(of: asked)
                guard let self else { return }
                self.store.ai.listingWasRead(read, in: settings)
                guard !Task.isCancelled else { return }
                self.aiAvailability = self.ai.availability
                // Not for a document sealed meanwhile: what was asked was about what it held.
                if self.canvasID == canvas, !self.store.ai.sealed || sealed {
                    again(self, AIAttempt(retried: true, listed: choice))
                }
            }
            return true
        }
        guard router.needsConsent, let provider = router.provider, let host = store.ai.chosenConfig?.host,
            store.ai.chosenConfig?.id == provider.id
        else { return false }
        // One waits at a time: a question asked while the sheet is up takes the first one's place.
        refuseHeld(aiHeld)
        let ask = AIConsentAsk(provider: provider.id, name: provider.name, host: host)
        let next = AIAttempt(retried: true, listed: attempt.listed)
        let held = AIHeldRequest(canvas: canvas, again: { again($0, next) }, refused: refused)
        // Where the sheet can't be seen nothing is asked, recorded or sent, and that's said.
        if !raiseConsent(ask, for: held) { refused(self) }
        return true
    }

    /// The consent sheet's Send button or its ⌘↩, and the only place a consent is recorded: for
    /// the provider and the host the sheet named, under the text it showed, and only while that
    /// sheet is on the screen (`AIConsentHost.isShowing`); otherwise nothing happens. The request
    /// waiting then starts again from the beginning; if another provider was chosen meanwhile,
    /// that one is asked about in turn.
    func agreeToSend() {
        guard let ask = aiConsent, consentShowing != nil else { return }
        let held = aiHeld
        endConsent()
        if let settings = store.ai.settings, settings.config(ask.provider)?.host == ask.host {
            settings.recordConsent(for: ask.provider)
        }
        onSceneChange?(true)
        if let held, held.canvas == canvasID { held.again(self) }
    }

    /// The consent sheet's Cancel button (Esc): nothing is recorded or sent.
    func declineToSend() {
        guard aiConsent != nil else { return }
        let held = aiHeld
        endConsent()
        onSceneChange?(true)
        if !refuseHeld(held) { showToast(ProviderError.noConsent.errorDescription ?? "") }
    }

    /// Runs what a waiting request does when it isn't agreed to, unless its canvas isn't the one
    /// shown any more (someone removed it): its question was about that canvas, and isn't put in
    /// another one's chat. False then, and nothing is done.
    @discardableResult
    private func refuseHeld(_ held: AIHeldRequest?) -> Bool {
        guard let held else { return true }
        guard held.canvas == canvasID else { return false }
        held.refused(self)
        return true
    }

    /// The document was sealed by its password: a request waiting for the sheet goes, and the
    /// question in it, so neither button can put it in what's shown now (D730).
    func dropHeldAI() {
        guard aiConsent != nil || aiHeld != nil else { return }
        endConsent()
    }

    /// Says, once each time the chosen provider is found turned off, that Apple's model answers
    /// instead (OPN-345, item 2). The panel says so for as long as it's true.
    private func tellPassedOver() {
        guard let route = aiRoute, route.passedOver == .providerOff, let off = store.ai.chosenConfig?.id else {
            store.ai.toldOff = nil
            return
        }
        guard store.ai.toldOff != off else { return }
        store.ai.toldOff = off
        showToast(AIRoute.passedOver(.providerOff, route.chosen))
    }

    public func dismissAINotice() { aiNotice = nil }

    func request(_ action: AIAction, anchor: NodeID, prompt: String = "", depth: MapContext.Depth = .balanced)
        -> AIRequest
    {
        let c = canvas
        let n = c.nodes[anchor]
        let masking = maskOptions
        return AIRequest(
            action: action, prompt: prompt,
            outline: MapContext.outline(
                c, depth: depth, notes: prefs.bool("privacy.aiReadNotes"),
                cut: { Masker.cut($0, to: $1, options: masking) }),
            anchorPath: MapContext.path(c, to: anchor), anchorText: n?.text ?? "",
            existingChildren: (n?.children ?? []).compactMap { c.nodes[$0]?.text }, depth: depth)
    }

    // MARK: Ghosts (⌥Space)

    /// Streams ideas under the selection; each arrives as a ghost (250 ms in).
    public func requestGhosts(_ action: AIAction = .ideas, prompt: String = "", label: String? = nil) {
        if mode == .edit { commitEdit() }
        beginGhosts(action, prompt: prompt, label: label, anchor: selection.primary)
    }

    /// Ghosts under `anchor`, asked for by the person or, `.byItself`, by nobody: those never
    /// leave the device, and when the on-device model can't run they stay silent (D737).
    func beginGhosts(
        _ action: AIAction, prompt: String = "", label: String? = nil, anchor: NodeID, origin: AIOrigin = .asked,
        attempt: AIAttempt = AIAttempt()
    ) {
        if origin == .asked {
            guard aiCanRun(), !attempt.retried || canvas.nodes[anchor] != nil else { return }
            let held = holdsAI(attempt) {
                $0.showToast(ProviderError.noConsent.errorDescription ?? "")
            } again: {
                $0.beginGhosts(action, prompt: prompt, label: label, anchor: anchor, attempt: $1)
            }
            guard !held else { return }
            tellPassedOver()
        } else {
            guard ownAIAvailability.canRun else { return }
        }
        let req = request(action, anchor: anchor, prompt: prompt)
        aiTask?.cancel()
        let receipt = AIReceipt()
        let routed = aiRouter?.routed(origin, receipt: receipt)
        ghosts = GhostState(anchor: anchor, action: action, label: label, going: routed?.destination)
        aiAvailability = .working
        let start = Date()
        lastGhostLatency = nil
        refreshView()
        let engine = routed?.engine ?? ai
        aiTask = Task { @MainActor [weak self] in
            do {
                for try await idea in engine.ideas(req) {
                    guard let self, self.ghosts?.anchor == anchor else { return }
                    self.ghosts?.via = receipt.via
                    if self.lastGhostLatency == nil { self.lastGhostLatency = Date().timeIntervalSince(start) }
                    // No duplicates of existing children or earlier ghosts.
                    let existing = Set(
                        (self.canvas.nodes[anchor]?.children ?? []).compactMap {
                            self.canvas.nodes[$0]?.text.lowercased()
                        })
                    let lower = idea.text.lowercased()
                    guard !existing.contains(lower),
                        !(self.ghosts?.ideas.contains { $0.text.lowercased() == lower } ?? false)
                    else { continue }
                    self.ghosts?.ideas.append(idea)
                    self.refreshView()
                }
                self?.ghosts?.loading = false
                if self?.ghosts?.ideas.isEmpty == true {
                    self?.ghosts = nil
                    self?.showToast(Loc.t("No new ideas for this topic"))
                }
            } catch {
                self?.ghosts = nil
                // The guard's refusal of ideas nobody asked for is what D737 wants, not news.
                let silent = origin == .byItself && (error as? ProviderError)?.staysOnDevice == true
                if !(error is CancellationError), !silent {
                    // Never a key, even one a provider echoed (review F5).
                    self?.showToast(HostDevice.current.says(KeyRedaction.line(for: error)))
                }
            }
            self?.requestEnded()
            self?.refreshView()
        }
    }

    /// A request ended: the chip says what the next one finds, which isn't the engine that
    /// answered if another provider was chosen meanwhile.
    private func requestEnded() { aiAvailability = ai.availability }

    /// What the model can do for a request nobody asked for.
    var ownAIAvailability: AIAvailability {
        store.ai.updateChoice()
        return aiRouter?.availability(for: .byItself) ?? ai.availability
    }

    /// Settings › AI › “Suggest ideas after a pause when creating nodes” (off by default):
    /// 1.5 s after a new topic is named, with nothing else changed, ghosts appear under it.
    /// When the model can't run this stays silent; the explicit entry points explain why. They
    /// never leave the device, whatever provider is chosen (D737).
    func scheduleIdleSuggestion(for id: NodeID, after delay: Duration = .milliseconds(1500)) {
        idleSuggestion?.cancel()
        guard prefs.bool(AISettingsKeys.suggestAfterPause), ownAIAvailability.canRun else {
            return
        }
        let before = canvas
        idleSuggestion = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.mode == .select, self.edit == nil, self.ghosts == nil,
                self.selection.primary == id, self.canvas == before
            else { return }
            self.beginGhosts(.ideas, anchor: id, origin: .byItself)
        }
    }

    /// Stop (the "Breaking down… Stop" chip).
    public func stopAI() {
        aiTask?.cancel()
        aiTask = nil
        ghosts?.loading = false
        aiBusy = nil
        aiStreaming = nil
        aiGoing = nil
        aiAvailability = ai.availability
        if ghosts?.ideas.isEmpty == true { ghosts = nil }
        refreshView()
    }

    public func dismissGhosts() {
        aiTask?.cancel()
        ghosts = nil
        previewPlan = nil
        aiAvailability = ai.availability
        refreshView()
    }

    /// ⌃↩: accept the highlighted ghost (one undo).
    public func acceptGhost(_ index: Int? = nil) {
        guard let g = ghosts else { return }
        let i = index ?? g.highlighted
        guard i < g.ideas.count else { return }
        // A phase brings its sub-steps along.
        let take = [i] + g.ideas.indices.filter { g.ideas[$0].parentGhost == i }
        accept(take, from: g)
    }

    /// ⌃⇧↩: accept every ghost (one undo).
    public func acceptAllGhosts() {
        guard let g = ghosts else { return }
        accept(Array(g.ideas.indices), from: g)
    }

    /// Settings › AI › “Mark AI-created nodes with ✦ until edited” (on unless turned off).
    var markAI: Bool { prefs.bool(AISettingsKeys.markAI) }

    func accept(_ indices: [Int], from g: GhostState) {
        let markAI = markAI
        // A plan's dates are worked out on this canvas's calendar (D209).
        let ideas = GhostIdea.scheduled(g.ideas, calendar: canvas.workCalendar)
        var created: [Int: NodeID] = [:]
        let made = perform(ideas.count == indices.count ? Loc.t("Accept Suggestions") : Loc.t("Accept Suggestion")) {
            e -> [NodeID] in
            var out: [NodeID] = []
            for i in indices.sorted() {
                let idea = ideas[i]
                let parent = idea.parentGhost.flatMap { created[$0] } ?? g.anchor
                let n = try e.addChild(of: parent, text: idea.text)
                e.update(n) {
                    $0.ai = markAI
                    $0.markers = idea.markers
                    $0.labels = idea.labels
                    if idea.isTask {
                        var t = Todo(done: false)
                        t.start = idea.start
                        t.due = idea.due
                        $0.todo = t
                    }
                }
                created[i] = n
                out.append(n)
            }
            return out
        }
        // Remaining ghosts re-index after the accepted ones leave, keeping the dates
        // worked out above.
        var rest = ghosts?.ideas.count == ideas.count ? ideas : ghosts?.ideas ?? []
        for i in indices.sorted(by: >) where i < rest.count { rest.remove(at: i) }
        if rest.isEmpty || indices.count == ideas.count {
            ghosts = nil
        } else {
            ghosts?.ideas = rest.map {
                var x = $0; x.parentGhost = nil; return x
            }
            ghosts?.highlighted = min(g.highlighted, rest.count - 1)
        }
        if let first = made?.first, ghosts == nil { select(first) }
        refreshView()
    }

    /// ↑↓ browse, ⌃↩ accept, ⌃⇧↩ accept all, Esc dismiss. Other keys pass through
    /// (typing ignores ghosts).
    func handleGhostKey(_ chord: KeyChord) -> Bool {
        guard var g = ghosts, mode == .select else { return false }
        switch (chord.key, chord.modifiers) {
        case (.up, []):
            g.highlighted = max(0, g.highlighted - 1)
        case (.down, []):
            g.highlighted = min(max(g.ideas.count - 1, 0), g.highlighted + 1)
        case (.escape, []):
            dismissGhosts()
            return true
        default:
            return false
        }
        ghosts = g
        refreshView()
        return true
    }

    // MARK: Prompt bar (⇧⌘Space)

    public func openPromptBar() {
        if mode == .edit { commitEdit() }
        guard aiCanRun() else { return }
        promptBar = PromptBarState(anchor: selection.primary)
        ai.prewarm()
        onSceneChange?(true)
    }

    public func closePromptBar() {
        promptBar = nil
        onRestoreFocus?()
        onSceneChange?(true)
    }

    public static let promptChips: [(String, AIAction)] = [
        (Loc.t("Expand into a sprint plan"), .sprintPlan), (Loc.t("Find gaps"), .findGaps),
        (Loc.t("Rewrite shorter"), .rewrite),
        (Loc.t("Summarize"), .summarize),
    ]

    /// Runs the prompt bar's text (or a chip). Results arrive as ghosts or a plan in the
    /// panel; nothing is applied silently.
    public func submitPrompt(_ text: String, action: AIAction? = nil) {
        guard let bar = promptBar else { return }
        promptBar = nil
        onRestoreFocus?()
        select(bar.anchor)
        let t = text.trimmingCharacters(in: .whitespaces)
        // "Turn this branch into a DFD" opens Convert on the chosen type.
        if action == nil, let type = Self.conversionTarget(t) {
            openConvert()
            chooseConvertType(type)
            return
        }
        let a = action ?? .ideas
        switch a.output {
        case .ghosts:
            requestGhosts(a, prompt: t, label: a == .breakdown || a == .sprintPlan ? Loc.t("Breaking down…") : nil)
        case .plan, .text:
            aiPanelVisible = true
            ask(t.isEmpty ? a.title : t, action: a)
        }
    }

    static func conversionTarget(
        _ t: String, among types: [DiagramDescriptor] = DiagramDescriptor.all
    ) -> DiagramType? {
        let l = t.lowercased()
        guard l.contains("into a") || l.contains("into an") || l.hasPrefix("convert") else { return nil }
        // Each type's words (`convert.words`), the types tried in their `convert.wordOrder`.
        let named = types.filter { !$0.convert.words.isEmpty }
            .sorted { ($0.convert.wordOrder ?? 0, $0.order) < ($1.convert.wordOrder ?? 0, $1.order) }
        return named.first { d in d.convert.words.contains { l.contains($0) } }?.type
    }

    // MARK: AI panel (⇧⌘J)

    public var chats: [AIChat] { store.model.chats.filter { $0.canvas == nil || $0.canvas == canvasID } }

    public var currentChat: AIChat? {
        chats.first { $0.id == activeChat } ?? chats.last
    }

    public func toggleAIPanel() {
        aiPanelVisible.toggle()
        if aiPanelVisible {
            aiAvailability = ai.availability
            ai.prewarm()
        }
    }

    /// The chats kept on this device go into the document, with its next save (D896).
    public func addKeptChatsToDocument() { SessionFile.addKeptChats(store) }

    /// Whether some of the chats shown stay on this device while the rest go into the document (D896).
    var keepsChatsApart: Bool {
        !store.heldChats.isEmpty && prefs.string("privacy.keepChats") == "document"
    }

    @discardableResult
    public func newChat(title: String = "New chat") -> String {
        let id = store.model.makeChatID()
        var chat = AIChat(id: id, title: title)
        chat.canvas = canvasID
        chat.discussion = prefs.bool(AISettingsKeys.discussionDefault)
        chat.depth =
            MapContext.Depth(rawValue: prefs.string(AISettingsKeys.depth)) ?? .balanced
        store.updateDocument { $0.chats.append(chat) }
        activeChat = id
        return id
    }

    func updateChat(_ id: String, _ body: (inout AIChat) -> Void) {
        store.updateDocument { d in
            if let i = d.chats.firstIndex(where: { $0.id == id }) { body(&d.chats[i]) }
        }
    }

    public func selectChat(_ id: String) { activeChat = id }

    // MARK: The document's AI lock (OPN-126)

    /// Whether AI requests for this document use only on-device models, for any reason: its
    /// flag, a live session, content sealed by a password. What the AI panel's switch and
    /// File › Use Only On-Device AI for This Document show.
    public var aiLocalOnly: Bool { store.ai.locksCloud }

    /// Whether the control can change the lock now: not while the content is sealed or once
    /// closed. In a live session someone who may edit can turn it on, and nobody off (D741).
    public var aiLocalOnlyCanChange: Bool { store.ai.canChangeLock }

    /// What the lock control says under its title, true in each state.
    public var aiLocalOnlyNote: String {
        if store.ai.sealed { return Loc.t("Enter the document’s password to change this") }
        if let doubt = store.ai.doubtNote { return doubt }
        switch store.ai.sessionLock {
        case .unknown:
            return Loc.t(
                "Until this copy has caught up with the live session, AI requests for this document use only on-device models"
            )
        case .locked(sent: false):
            return Loc.t(
                "AI requests for this document use only on-device models. The others in the live session get this once this copy is connected."
            )
        case .locked:
            return Loc.t(
                "AI requests for this document use only on-device models, for everyone in the live session. This can’t be turned off during the session."
            )
        case .unlocked(let canLock) where !store.ai.localOnly:
            return canLock
                ? Loc.t(
                    "Turning this on turns it on for everyone in the live session. It can’t be turned off during the session."
                ) : Loc.t("This session is view only: only someone who can edit can turn this on")
        case nil, .unlocked: break
        }
        // Not anyone's choice on this copy: it says why (D878).
        if store.model.aiLocalOnly, !store.ai.inSession {
            switch store.model.aiLockReason.flatMap(AILockReason.init(rawValue:)) {
            case .session?: return Loc.t("Someone in a live session turned this on. You can turn it off for this copy.")
            case .sessionUnknown?:
                return Loc.t(
                    "This copy couldn’t tell whether someone in its live session had turned this on, so it’s on. You can turn it off."
                )
            case nil: break
            }
        }
        return Loc.t("AI requests for this document use only on-device models")
    }

    /// Use Only On-Device AI for This Document (`CommandID.aiLocalOnly`): locks the document
    /// to on-device models, or unlocks it, where it can be changed (`aiLocalOnlyCanChange`);
    /// otherwise nothing. Outside undo; marks the document edited.
    @discardableResult
    public func toggleAILocalOnly() -> Bool {
        guard aiLocalOnlyCanChange else { return false }
        store.setAILocalOnly(!store.ai.locksCloud)
        return true
    }

    /// Stands a script in for the model on this controller (tests, and the tour when Apple
    /// Intelligence is off): it answers from tables and sends nothing anywhere.
    public func useScriptedAI(_ engine: ScriptedEngine) { ai = engine }

    public func setChatDepth(_ d: MapContext.Depth) {
        guard let c = currentChat else { return }
        updateChat(c.id) { $0.depth = d }
    }

    public func setDiscussion(_ on: Bool) {
        let id = currentChat?.id ?? newChat()
        updateChat(id) { $0.discussion = on }
    }

    /// Ask in the panel. `@Topic` references anchor the question; plans come back as a
    /// proposed change card (never applied without Apply).
    public func ask(_ question: String, action: AIAction? = nil) {
        beginAsk(question, action: action, selected: selection.primary)
    }

    /// The chat a question goes in, with the question added.
    private func addQuestion(_ q: String) -> AIChat? {
        let chatID = currentChat?.id ?? newChat(title: String(q.prefix(32)))
        guard let chat = chats.first(where: { $0.id == chatID }) else { return nil }
        if chat.messages.isEmpty, chat.title == "New chat" { updateChat(chatID) { $0.title = String(q.prefix(32)) } }
        updateChat(chatID) { $0.messages.append(AIMessage(role: "user", text: q)) }
        return chat
    }

    private func beginAsk(_ question: String, action: AIAction?, selected: NodeID, attempt: AIAttempt = AIAttempt()) {
        guard aiCanRun(), !attempt.retried || canvas.nodes[selected] != nil else { return }
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty || action != nil else { return }
        let held = holdsAI(attempt) {
            // The question isn't lost, and the chat says why it has no answer.
            guard let chat = $0.addQuestion(q) else { return }
            let why = Loc.f("Couldn’t answer: %@", ProviderError.noConsent.errorDescription ?? "")
            $0.updateChat(chat.id) { $0.messages.append(AIMessage(role: "assistant", text: why)) }
        } again: {
            $0.beginAsk(question, action: action, selected: selected, attempt: $1)
        }
        guard !held else { return }
        tellPassedOver()
        guard let chat = addQuestion(q) else { return }
        let chatID = chat.id
        let refs = MapContext.references(in: q, canvas: canvas)
        let anchor = refs.first ?? selected
        // A free question gets an answer and, outside Discussion, a proposed change.
        let textOnly = action?.output == .text
        var req = request(action ?? .explain, anchor: anchor, prompt: q, depth: chat.depth)
        req.discussion = chat.discussion
        req.history = chat.messages
        let receipt = AIReceipt()
        let routed = aiRouter?.routed(receipt: receipt)
        let engine = routed?.engine ?? ai
        aiGoing = routed?.destination
        aiBusy = action?.title ?? Loc.t("Thinking")
        aiAvailability = .working
        aiTask?.cancel()
        aiTask = Task { @MainActor [weak self] in
            defer {
                self?.aiBusy = nil
                self?.aiGoing = nil
                self?.aiStreaming = nil
                self?.requestEnded()
            }
            do {
                if textOnly {
                    var answer = ""
                    for try await part in engine.text(req) {
                        answer = part
                        self?.aiStreaming = answer
                    }
                    self?.updateChat(chatID) {
                        $0.messages.append(AIMessage(role: "assistant", text: answer, via: receipt.via))
                    }
                } else {
                    let d = try await engine.draft(req)
                    guard let self else { return }
                    let plan = d.plan(in: self.canvas, anchor: anchor)
                    self.updateChat(chatID) {
                        $0.messages.append(
                            AIMessage(
                                role: "assistant", text: d.answer, plan: plan.isEmpty || req.discussion ? nil : plan,
                                via: receipt.via))
                    }
                }
            } catch {
                if !(error is CancellationError) {
                    // Saved in the document (`ai/chats.json`): never a key (review F5).
                    let why = HostDevice.current.says(KeyRedaction.line(for: error))
                    self?.updateChat(chatID) {
                        // With a badge only if the guard let the request through before it failed.
                        $0.messages.append(
                            AIMessage(role: "assistant", text: Loc.f("Couldn’t answer: %@", why), via: receipt.via))
                    }
                }
            }
        }
    }

    /// The panel's question in `ask` form for a non-chat action chip.
    public func runAction(_ a: AIAction) {
        switch a.output {
        case .ghosts: requestGhosts(a, label: a == .breakdown ? Loc.t("Breaking down…") : nil)
        default:
            aiPanelVisible = true
            ask(a.title, action: a)
        }
    }

    /// Preview on canvas: the plan's new topics appear as ghosts in place.
    public func previewPlan(_ plan: ChangePlan?) {
        previewPlan = previewPlan == plan ? nil : plan
        refreshView()
    }

    /// Apply · one undo.
    public func applyPlan(_ plan: ChangePlan, chat: String? = nil, message: Int? = nil) {
        let markAI = markAI
        let added = perform(Loc.t("Apply AI Changes")) { e in try plan.apply(in: &e, markAI: markAI) }
        previewPlan = nil
        if let chat, let message {
            updateChat(chat) { c in if message < c.messages.count { c.messages[message].applied = true } }
        }
        if let first = added?.first { select(first) }
        refreshView()
    }
}

/// What the consent sheet asks about: the provider a request waits for, and the host it would be
/// sent to.
public struct AIConsentAsk: Equatable, Sendable {
    public var provider: ProviderID
    public var name: String
    public var host: String

    /// The sheet's line with the host, beside the text whose version consent names
    /// (`AIConsentText`): the host is kept in the consent itself, and another one asks again.
    var destination: String { Loc.f("Requests go to %@.", host) }
}

/// Which try at a request this is: it's made again from the start after a listing was read or the
/// consent sheet was agreed to.
struct AIAttempt {
    /// A provider as it was chosen. Another model, or another address, is another choice.
    struct Choice: Equatable {
        var provider: ProviderID?
        var config: ProviderConfig?
    }

    /// It waited, so what it's about may be gone.
    var retried = false
    /// The choice whose listing was last asked for on its behalf.
    var listed: Choice?
}

/// A request waiting for the consent sheet.
struct AIHeldRequest {
    var canvas: CanvasID
    /// Makes the request again from the start.
    var again: @MainActor (CanvasController) -> Void
    /// The person didn't agree.
    var refused: @MainActor (CanvasController) -> Void
}

/// Settings › AI keys (artboard 29).
public enum AISettingsKeys {
    public static let suggestAfterPause = "ai.suggestAfterPause"
    public static let depth = "ai.depth"
    public static let discussionDefault = "ai.discussionDefault"
    public static let markAI = "ai.markAI"
    public static let statusChip = "ai.statusChip"
}
