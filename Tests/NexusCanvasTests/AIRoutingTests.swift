import AppKit
import NexusAI
import NexusKeys
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat

// Routing R4 (OPN-125, OPN-170 to OPN-172, OPN-345): the AI features go to the provider chosen
// in Settings › AI, through the document's own router and guard. Every request here is made
// the way the interface makes it (⌥Space, the panel's question) on a real canvas, with the
// providers' settings in preferences and recorded answers; every key is fake. Each test waits
// for the request's own task, never on the clock.

/// A document's window as the app builds it (the canvas, the Outline, and the consent sheet's
/// host over both), whose AI follows Settings › AI, with the providers' requests recorded and a
/// stand-in for Apple's model.
@MainActor
final class RoutedCanvas {
    static let email = "dana.ruiz@example.com"
    static let key = "sk-proj-TEST0123456789abcdefKEY"

    let h: CanvasHarness
    let prefs = Preferences.isolated()
    let settings: ProviderSettings
    let transport: RecordedTransport
    let outline: OutlineView
    /// Where the window shows the consent sheet.
    let sheet: AIConsentHost
    /// Where it shows what AI says when the canvas isn't there to.
    let messages: AIMessagesHost
    var c: CanvasController { h.controller }

    /// The network and its AI switch on, and `chosen`, if any, set up, on and chosen: no consent.
    init(
        _ chosen: ProviderID? = "openai", model: String = "gpt-a", apple: AIAvailability = .ready,
        locked: Bool = false, responses: [RecordedTransport.Response]? = nil
    ) {
        var document = launchPlanDocument()
        document.aiLocalOnly = locked
        let pro = document.canvases["c1"]!.nodes.first { $0.value.text == "Pro" }!.key
        document.canvases["c1"]!.nodes[pro]!.text = "Owner \(Self.email)"
        h = CanvasHarness(
            model: document,
            onDevice: ScriptedEngine(availability: apple, defaultIdeas: [GhostIdea(text: "On device")]))
        let content = NSView(frame: h.host.frame)
        h.window.contentView = content
        h.host.frame = content.bounds
        content.addSubview(h.host)
        outline = OutlineView(controller: h.controller)
        outline.frame = content.bounds
        outline.isHidden = true
        content.addSubview(outline)
        messages = AIMessagesHost.install(for: h.controller, over: content)
        sheet = AIConsentHost.install(for: h.controller, over: content)
        h.window.makeFirstResponder(h.host.canvasView)
        let t = RecordedTransport(responses ?? Array(repeating: .init(text: DocumentAITests.reply), count: 8))
        transport = t
        prefs.set("appearance.followSystem", false)
        prefs.set("network.enabled", true)
        prefs.set("network.ai", true)
        let on = PlatformNetwork.aiNetworkOn(prefs.defaults)
        settings = ProviderSettings(
            prefs: prefs, keys: ProviderKeys(store: MemorySecrets()), device: .mac,
            network: { ProviderNetwork(gating: t, remoteAllowed: on) })
        h.controller.prefs = prefs
        if let chosen {
            setUp(chosen, model: model)
            settings.choose(chosen)
        }
        let s = settings
        h.store.ai.follow(prefs) { s }
        // As `DocumentWindowController.applyViewMode` does.
        h.controller.onViewMode = { [host = h.host, outline] mode in
            outline.isHidden = mode == .canvas || mode == .gantt
            host.isHidden = mode == .outline
            host.showGantt(mode == .gantt)
            switch mode {
            case .canvas: host.window?.makeFirstResponder(host.canvasView)
            case .gantt: host.ganttView.focus()
            default: outline.focus()
            }
        }
        h.controller.select(h.canvas.nodes.first { $0.value.text == "Risks" }!.key)
    }

    func setUp(_ id: ProviderID, model: String = "gpt-a") {
        settings.setEnabled(true, for: id)
        settings.saveKey(Self.key, for: id)
        settings.setModel(model, for: id)
    }

    /// Waits for the request, and for one it starts in its turn (after a listing).
    func finish() async {
        var last: Task<Void, Never>?
        while let t = c.aiTask, t != last {
            last = t
            await t.value
        }
    }

    /// Asks for a summary in the panel, agreeing if the sheet asks.
    func ask(agree: Bool = false) async {
        c.ask("Summarize", action: .summarize)
        await finish()
        if agree, c.aiConsent != nil {
            send()
            await finish()
        }
    }

    /// The sheet's ⌘↩, pressed once the sheet has had the focus for long enough.
    func send() {
        guard let e = h.event("cmd+return", after: 1, isRepeat: false) else { return }
        sheet.keyDown(with: e)
    }

    var answers: [AIMessage] { c.chats.flatMap(\.messages).filter { $0.role == "assistant" } }
    var hosts: [String] { transport.requests.map { $0.url.host() ?? "" } }
    func body(_ i: Int) -> String { String(decoding: transport.requests[i].body, as: UTF8.self) }
}

@MainActor
@Suite(.serialized) struct AIRoutingTests {
    static let apple = AIVia(name: "Apple on-device", place: .device)
    static let unsent = ["Summarize", "Couldn’t answer: The canvas changed, so nothing was sent."]
    static let refusal = "Couldn’t answer: You haven’t agreed to send AI requests to this provider yet."

    // MARK: Who answers (D736)

    /// Turned on, with its key and a model, a provider isn't used until it's chosen; chosen, it
    /// answers, at its own host only; Apple's model chosen again, nothing more is sent.
    @Test func onlyTheChosenProviderIsAsked() async {
        let r = RoutedCanvas(nil)
        r.setUp("openai")
        r.setUp("anthropic")
        #expect(r.settings.chosen == .apple)
        await r.ask(agree: true)
        #expect(r.transport.requests.isEmpty && r.c.aiConsent == nil)
        #expect(r.answers.last?.via == Self.apple)
        #expect(r.settings.choose("openai"))
        await r.ask(agree: true)
        #expect(r.hosts == ["api.openai.com"] && r.answers.last?.text == "Hello")
        #expect(r.settings.choose(.apple))
        await r.ask(agree: true)
        #expect(r.transport.requests.count == 1 && r.answers.last?.via == Self.apple)
    }

    /// Each cloud provider's requests reach its own documented host and no other (D743).
    @Test(arguments: ["openai", "anthropic", "deepseek", "kimi", "openrouter"])
    func aRequestReachesOnlyItsProvidersHost(_ name: String) async throws {
        let id = ProviderID(rawValue: name)
        let r = RoutedCanvas(id)
        let host = try #require(r.settings.config(id)?.preset.builtInHosts.first)
        await r.ask(agree: true)
        r.c.requestGhosts()
        await r.finish()
        #expect(r.hosts == [host, host])
        #expect(r.settings.consent(for: id)?.host == host)
    }

    /// What a provider needs before it can be chosen; a provider this device doesn't list, or a
    /// name nobody knows, leaves Apple's model answering.
    @Test func aProviderIsChosenOnlyOnceItsSetUp() {
        let r = RoutedCanvas(nil)
        let s = r.settings
        #expect(!s.choose("openai") && s.choiceGap("openai") == .off)
        s.setEnabled(true, for: "openai")
        #expect(!s.choose("openai") && s.choiceGap("openai") == .noKey)
        s.saveKey(RoutedCanvas.key, for: "openai")
        #expect(!s.choose("openai") && s.choiceGap("openai") == .noModel)
        #expect(s.choices.map(\.id) == ["openai"] && s.chosen == .apple)
        s.setModel("gpt-a", for: "openai")
        #expect(s.choose("openai") && s.chosen == "openai")
        #expect(!s.choose("nobody") && s.chosen == "openai")
        r.prefs.set(ProviderSettings.choiceKey, "nobody")
        #expect(s.chosen == .apple && r.c.aiIsOnDevice)
        // Agreeing is the sheet's, not the chooser's.
        #expect(s.consent(for: "openai") == nil)
    }

    /// Both windows' documents are given the choice: without this line a document's AI stays on
    /// Apple's model whatever Settings says.
    @Test func theAppsDocumentsFollowTheChoice() throws {
        for path in ["App/OpenNexus/DocumentWindowController.swift", "Sources/NexusTouch/TouchDocumentModel.swift"] {
            let text = try String(contentsOf: NetworkPrivacyTests.repo.appending(path: path), encoding: .utf8)
            #expect(text.contains("store.ai.follow(.shared) { .shared }"), "\(path)")
        }
    }

    // MARK: Consent, once per provider (OPN-171)

    /// The first request waits for the sheet, with nothing sent and nothing in the chat; Send
    /// records the consent and makes the request; the next one isn't asked about.
    @Test func theFirstRequestWaitsForConsent() async {
        let r = RoutedCanvas()
        await r.ask()
        #expect(r.c.aiConsent == AIConsentAsk(provider: "openai", name: "OpenAI", host: "api.openai.com"))
        #expect(r.transport.requests.isEmpty && r.c.chats.isEmpty)
        #expect(r.settings.consent(for: "openai") == nil)
        r.send()
        await r.finish()
        let given = ProviderConsent(version: ProviderConsent.textVersion, host: "api.openai.com")
        #expect(r.settings.consent(for: "openai") == given && r.c.aiConsent == nil)
        #expect(r.transport.requests.count == 1 && r.answers.map(\.text) == ["Hello"])
        r.c.requestGhosts()
        #expect(r.c.aiConsent == nil)
        await r.finish()
        #expect(r.transport.requests.count == 2)
    }

    /// Cancel sends and records nothing, keeps the question, says why there's no answer, and the
    /// next request asks again; ghosts say it in a toast.
    @Test func cancellingTheSheetSendsNothing() async {
        let r = RoutedCanvas()
        await r.ask()
        #expect(r.c.aiConsent != nil)
        r.c.declineToSend()
        await r.finish()
        #expect(r.c.aiConsent == nil && r.settings.consent(for: "openai") == nil)
        #expect(r.c.chats.flatMap(\.messages).map(\.text) == ["Summarize", Self.refusal])
        #expect(r.answers.last?.via == nil, "nothing answered")
        r.c.requestGhosts()
        #expect(r.c.aiConsent != nil && r.c.ghosts == nil)
        r.c.declineToSend()
        #expect(r.c.toast?.text == "You haven’t agreed to send AI requests to this provider yet.")
        #expect(r.transport.requests.isEmpty)
    }

    /// Agreeing to one provider isn't agreeing to another, nor to a later text.
    @Test func consentIsAskedPerProviderAndPerText() async throws {
        let r = RoutedCanvas()
        await r.ask(agree: true)
        #expect(r.transport.requests.count == 1)
        r.setUp("deepseek")
        #expect(r.settings.choose("deepseek"))
        await r.ask()
        #expect(r.c.aiConsent?.name == "DeepSeek" && r.transport.requests.count == 1)
        r.c.declineToSend()
        #expect(r.settings.choose("openai"))
        // Version 1 named less than a request carries, so agreeing to it isn't enough (D887).
        let older = ProviderConsent(version: 1, host: "api.openai.com")
        r.prefs.setData(ProviderConsent.key("openai"), try JSONEncoder().encode(older))
        await r.ask()
        #expect(r.c.aiConsent?.name == "OpenAI" && r.transport.requests.count == 1)
    }

    /// Another provider chosen while the sheet is up: Send agrees to the one the sheet named, and
    /// the request, routed again, asks about the new one. Neither gets it unasked.
    @Test func aProviderChosenUnderTheSheetIsAskedAboutInTurn() async {
        let r = RoutedCanvas()
        r.setUp("deepseek")
        await r.ask()
        #expect(r.settings.choose("deepseek"))
        r.send()
        await r.finish()
        // Nothing goes to OpenAI, so nothing is agreed to for it either.
        #expect(r.settings.consent(for: "openai") == nil && r.settings.consent(for: "deepseek") == nil)
        #expect(r.c.aiConsent?.name == "DeepSeek" && r.transport.requests.isEmpty)
    }

    /// The provider chosen under the sheet is a server whose listing hasn't been read: it is read
    /// before the request is routed, as for a first request (D753), so an ordinary local model
    /// isn't asked about as a cloud model. Ideas and questions alike. (Choosing it asks for its
    /// listing too: here that answer is forgotten, as if it hadn't come by the time of Send.)
    @Test(arguments: [true, false]) func aServerChosenUnderTheSheetIsListedFirst(_ ghosts: Bool) async {
        let r = RoutedCanvas(responses: [Self.tags, Self.tags, .init(text: DocumentAITests.reply)])
        r.setUp("ollama", model: "plain:latest")
        if ghosts { r.c.requestGhosts() } else { await r.ask() }
        #expect(r.c.aiConsent?.name == "OpenAI")
        #expect(r.settings.choose("ollama"))
        r.h.store.ai.updateChoice()
        await r.h.store.ai.router.readListing()
        r.prefs.cloudListings["ollama"].forget()
        r.send()
        await r.finish()
        #expect(r.c.aiConsent == nil)
        #expect(r.transport.requests.map { $0.url.path() } == ["/api/tags", "/api/tags", "/v1/chat/completions"])
        if !ghosts { #expect(r.answers.last?.via == AIVia(name: "Ollama", place: .server)) }
    }

    /// The same with a listing that can't be read: the model counts as a cloud model and is asked
    /// about, once; the request doesn't go round asking for the listing.
    @Test func aServerThatCantBeListedUnderTheSheetIsAskedAbout() async {
        let bad = Array(repeating: RecordedTransport.Response(status: 500, text: ""), count: 8)
        let r = RoutedCanvas(responses: bad)
        r.setUp("ollama", model: "plain:latest")
        await r.ask()
        #expect(r.settings.choose("ollama"))
        r.send()
        await r.finish()
        #expect(r.c.aiConsent?.name == "Ollama" && r.c.chats.isEmpty)
        #expect(r.transport.requests.count <= 4 && r.transport.requests.allSatisfy { $0.url.path() == "/api/tags" })
        r.send()
        await r.finish()
        #expect(r.c.aiConsent == nil && r.hosts.last == "localhost")
        #expect(r.transport.requests.last?.url.path() == "/v1/chat/completions")
    }

    /// A question asked on another canvas takes the place of one the sheet still asks about: the first
    /// one stays in the chat of the canvas it was asked on, unanswered.
    @Test func aQuestionStaysOffAnotherCanvas() async {
        let r = RoutedCanvas()
        r.c.addCanvas(Canvas(id: "c2", title: "Two", rootText: "Two"))
        r.c.switchCanvas(to: "c1")
        await r.ask()
        #expect(r.c.aiConsent != nil)
        r.c.switchCanvas(to: "c2")
        r.c.ask("Another", action: .summarize)
        await r.finish()
        #expect(r.c.aiConsent != nil && r.c.chats.isEmpty && r.transport.requests.isEmpty)
        r.c.declineToSend()
        #expect(r.c.chats.flatMap(\.messages).map(\.text) == ["Another", Self.refusal])
        r.c.switchCanvas(to: "c1")
        #expect(r.c.chats.flatMap(\.messages).map(\.text) == ["Summarize", Self.refusal])
    }

    /// The sheet shows the host the consent is recorded for, which a base URL of the person's own
    /// changes and the provider's name doesn't.
    @Test func theSheetShowsTheHost() throws {
        let r = RoutedCanvas()
        func picture(_ host: String) throws -> Data {
            let ask = AIConsentAsk(provider: "openai", name: "OpenAI", host: host)
            let view = NSHostingView(rootView: AIConsentView(controller: r.c, ask: ask, prefs: r.prefs, send: {}))
            view.frame = NSRect(x: 0, y: 0, width: 460, height: 420)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            return try #require(rep.representation(using: .png, properties: [:]))
        }
        let own = AIConsentAsk(provider: "openai", name: "OpenAI", host: "ai.example.com")
        #expect(own.destination == "Requests go to ai.example.com.")
        #expect(try picture("api.openai.com") == picture("api.openai.com"))
        #expect(try picture("api.openai.com") != picture("ai.example.com"))
    }

    /// Locked while the sheet is up: Send doesn't send it.
    @Test func aDocumentLockedUnderTheSheetIsntSent() async {
        let r = RoutedCanvas()
        await r.ask()
        #expect(r.c.aiConsent != nil)
        r.h.store.setAILocalOnly(true)
        r.send()
        await r.finish()
        #expect(r.transport.requests.isEmpty && r.answers.last?.via == Self.apple)
        #expect(r.settings.consent(for: "openai") == nil, "nor agreed to")
    }

    /// The Send button's action, called as soon as the sheet is there: it agrees at once, with no wait.
    @Test func theButtonAgreesAtOnce() async throws {
        let r = RoutedCanvas()
        await r.ask()
        let card = try #require(r.sheet.subviews.compactMap { $0 as? NSHostingView<AIConsentCard> }.first)
        card.rootView.send()
        #expect(r.settings.consent(for: "openai") != nil && r.c.aiConsent == nil)
        await r.finish()
        #expect(r.transport.requests.count == 1)
    }

    /// No ⌘-chord that edits the map gets past the sheet to the menu bar or the canvas; the app's and
    /// the window's own do.
    @Test func noChordReachesTheMapUnderTheSheet() async {
        let r = RoutedCanvas()
        await r.ask()
        for chord in ["cmd+z", "shift+cmd+z", "cmd+d", "cmd+v", "cmd+x"] {
            #expect(r.h.pressEquivalent(chord), "\(chord)")
        }
        #expect(r.c.handleKey(KeyChord([.command], .character("z")), characters: "z") == .handled)
        for chord in ["cmd+q", "cmd+w", "cmd+h", "cmd+m"] { #expect(!r.h.pressEquivalent(chord), "\(chord)") }
        let before = r.h.canvas
        // The whole chord counts, and it's the same with the focus outside the sheet.
        for outside in [false, true] {
            if outside { r.h.window.makeFirstResponder(r.h.host.canvasView) }
            #expect(r.sheet.holdsFocus == !outside)
            for chord in ["shift+cmd+m", "ctrl+cmd+m", "shift+cmd+h", "opt+cmd+w", "ctrl+1", "ctrl+opt+1"] {
                #expect(r.h.pressEquivalent(chord), "\(chord), outside: \(outside)")
            }
            for chord in ["cmd+q", "cmd+w", "cmd+h", "cmd+m"] {
                #expect(!r.h.pressEquivalent(chord), "\(chord), outside: \(outside)")
            }
        }
        for chord in ["opt+space", "tab", "delete"] { #expect(r.h.pressEquivalent(chord), "\(chord), outside") }
        for key in "qwhm,`" {
            #expect(r.c.handleKey(KeyChord([.command], .character(key)), characters: nil) == .ignored, "\(key)")
            for more: Modifiers in [.shift, .control, .option] {
                let chord = KeyChord([.command, more], .character(key))
                #expect(r.c.handleKey(chord, characters: nil) == .handled, "\(chord)")
            }
        }
        // The Find panel's Replace and Replace All too (`noPanelShortcutActsUnderTheSheet`).
        r.c.navTab = 1
        r.c.updateSearch(query: "Pricing", replacement: "Price")
        r.h.window.layoutIfNeeded()
        r.h.host.layoutSubtreeIfNeeded()
        for chord in ["opt+return", "opt+cmd+return"] { #expect(r.h.pressEquivalent(chord), "\(chord)") }
        #expect(r.h.canvas == before)
        #expect(r.c.aiConsent != nil && r.settings.consent(for: "openai") == nil)
    }

    /// A panel under the sheet, asked for each chord as SwiftUI's are for their buttons' shortcuts.
    final class AskedPanel: NSView {
        var asked: [String] = []
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            asked.append(KeyChord(event: event).map { "\($0)" } ?? "?")
            return true
        }
    }

    /// No panel's shortcut acts under the sheet, whatever has the focus: Replace and Replace All of the
    /// Find panel, which work without it, nor the ↩ and Esc of the sheets that lie in the window (Export,
    /// Merge, Task…).
    @Test(arguments: [false, true]) func noPanelShortcutActsUnderTheSheet(_ outside: Bool) async {
        let r = RoutedCanvas()
        let find = {
            r.c.navTab = 1
            r.c.updateSearch(query: "Pricing", replacement: "Price")
            r.h.window.layoutIfNeeded()
            r.h.host.layoutSubtreeIfNeeded()
        }
        let before = r.h.canvas
        for chord in ["opt+return", "opt+cmd+return"] {
            find()
            #expect(!r.c.search.matches.isEmpty)
            #expect(r.h.pressEquivalent(chord) && r.h.canvas != before, "\(chord) works without the sheet")
            #expect(r.h.undo.undo(r.h.store) && r.h.canvas.nodes == before.nodes)
        }
        find()
        await r.ask()
        let panel = AskedPanel(frame: .zero)
        r.h.host.addSubview(panel, positioned: .below, relativeTo: nil)
        if outside { r.h.window.makeFirstResponder(r.h.host.canvasView) } else { r.sheet.takeFocus() }
        #expect(r.c.aiConsent != nil && r.sheet.holdsFocus == !outside && !r.c.search.matches.isEmpty)
        let map = r.h.canvas
        for chord in ["opt+return", "opt+cmd+return", "return", "shift+return", "cmd+d", "ctrl+1"] {
            #expect(r.h.pressEquivalent(chord), "\(chord)")
        }
        #expect(panel.asked.isEmpty && r.h.canvas == map && r.c.aiConsent != nil)
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
        // Esc is the sheet's: it cancels what it asked, not the panel.
        #expect(r.h.pressEquivalent("escape"))
        #expect(r.c.aiConsent == nil && panel.asked.isEmpty && r.transport.requests.isEmpty)
        // With the sheet gone a panel has its shortcuts again.
        r.c.navTab = nil
        r.h.window.layoutIfNeeded()
        #expect(r.h.pressEquivalent("opt+return") && panel.asked.count == 1)
    }

    /// The topic is deleted under the sheet (a menu's Undo, someone in a live session): the request
    /// can't be made, so nothing is agreed to, and that's said.
    @Test(arguments: [false, true]) func aTopicDeletedUnderTheSheetSendsNothing(_ ideas: Bool) async throws {
        let r = RoutedCanvas()
        let topic = r.c.selection.primary
        if ideas { r.c.requestGhosts() } else { await r.ask() }
        #expect(r.c.aiConsent != nil)
        var e = CanvasEditor(r.h.canvas)
        try e.delete([topic])
        r.h.store.applyRemote(e.patch(actionName: ""))
        #expect(r.h.canvas.nodes[topic] == nil && r.c.aiConsent != nil)
        r.send()
        await r.finish()
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty && r.c.aiConsent == nil)
        #expect(r.c.toast?.text == "The topic is gone, so nothing was sent." && r.c.ghosts == nil)
        let kept = ideas ? [] : ["Summarize", "Couldn’t answer: The topic is gone, so nothing was sent."]
        #expect(r.c.chats.flatMap(\.messages).map(\.text) == kept)
    }

    /// With the sheet up: ↩ (which may be the one that asked) and typing do nothing, to the map
    /// either; Esc cancels; ⌘↩ sends.
    @Test func theSheetsKeys() async {
        let r = RoutedCanvas()
        let before = r.h.canvas
        r.h.press("opt+space")
        #expect(r.c.aiConsent != nil)
        r.h.press("return")
        r.h.press("tab")
        r.h.type("x")
        #expect(r.c.aiConsent != nil && r.h.canvas == before && r.c.edit == nil)
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
        r.h.press("esc")
        #expect(r.c.aiConsent == nil && r.settings.consent(for: "openai") == nil)
        r.h.press("opt+space")
        r.h.press("cmd+return", after: 1)
        await r.finish()
        #expect(r.settings.consent(for: "openai") != nil && r.transport.requests.count == 1)
    }

    struct Place: Sendable, CustomTestStringConvertible {
        var mode: CanvasViewMode
        var panel: Bool
        var testDescription: String { "\(mode.rawValue), panel \(panel ? "open" : "closed")" }
    }
    nonisolated static let places = [CanvasViewMode.canvas, .outline, .split, .gantt].flatMap { m in
        [Place(mode: m, panel: false), Place(mode: m, panel: true)]
    }

    /// In every view, with the AI panel open and closed, the sheet is on the screen and has the
    /// focus before anything can agree to it. ⌘↩ sent to the view under it agrees to nothing.
    @Test(arguments: places) func theSheetIsSeenInEveryView(_ place: Place) async {
        let r = RoutedCanvas()
        r.c.viewMode = place.mode
        r.c.aiPanelVisible = place.panel
        r.h.window.layoutIfNeeded()
        r.c.requestGhosts()
        #expect(r.c.aiConsent != nil && r.sheet.isShowing(r.c.aiConsent) && r.sheet.holdsFocus)
        #expect(!r.sheet.isHiddenOrHasHiddenAncestor)
        // Something else takes the focus: the first ⌘↩ only brings it back.
        r.h.window.makeFirstResponder(place.mode == .outline ? r.outline.document : r.h.host.canvasView)
        #expect(r.c.handleKey(KeyChord([.command], .return), characters: "\r") == .handled)
        #expect(r.settings.consent(for: "openai") == nil && r.c.aiConsent != nil && r.sheet.holdsFocus)
        r.h.press("cmd+return", after: 1)
        await r.finish()
        #expect(r.settings.consent(for: "openai") != nil && r.transport.requests.count == 1)
        #expect(!r.sheet.holdsFocus && r.sheet.shown == nil)
    }

    /// The two ways a key reaches the sheet: the window offers a ⌘-chord to its views first
    /// (`performKeyEquivalent`), and the view with the focus gets `keyDown`.
    enum Route: CaseIterable, Sendable {
        case equivalent, keyDown

        @MainActor func press(_ h: CanvasHarness, after: TimeInterval, isRepeat: Bool = false) {
            switch self {
            case .equivalent: #expect(h.pressEquivalent("cmd+return", after: after, isRepeat: isRepeat))
            case .keyDown: h.press("cmd+return", after: after, isRepeat: isRepeat)
            }
        }
    }

    /// A ⌘↩ pressed before the sheet had the focus, or as it got it, was meant for the map (Add Parent
    /// Topic): it agrees to nothing, however late it's handled, and doesn't reach the map either. One
    /// pressed once the sheet has had the focus for a while agrees.
    @Test(arguments: Route.allCases) func aKeystrokeFromBeforeTheSheetDoesntAgree(_ route: Route) async throws {
        let r = RoutedCanvas()
        await r.ask()
        let map = r.h.canvas
        let since = try #require(r.sheet.focusedAt)
        func press(at time: TimeInterval) { route.press(r.h, after: time - ProcessInfo.processInfo.systemUptime) }
        for time in [since - 1, since, since + AIConsentHost.settle - 0.1] {
            press(at: time)
            #expect(r.settings.consent(for: "openai") == nil && r.c.aiConsent != nil, "\(time - since)")
        }
        #expect(r.transport.requests.isEmpty && r.h.canvas == map && r.sheet.holdsFocus)
        press(at: since + AIConsentHost.settle + 0.1)
        await r.finish()
        #expect(r.settings.consent(for: "openai") != nil && r.transport.requests.count == 1)
    }

    /// A held ⌘↩ never agrees, however long the sheet has been there, and never takes the focus to
    /// it from what's under it. A press of its own takes the focus, and counts from then.
    @Test(arguments: Route.allCases) func aHeldKeyNeverAgrees(_ route: Route) async throws {
        let r = RoutedCanvas()
        await r.ask()
        for i in 1...5 { route.press(r.h, after: Double(i), isRepeat: true) }
        #expect(r.settings.consent(for: "openai") == nil && r.c.aiConsent != nil)
        r.h.window.makeFirstResponder(r.h.host.canvasView)
        #expect(r.sheet.focusedAt == nil)
        let map = r.h.canvas
        for i in 1...5 { route.press(r.h, after: Double(i), isRepeat: true) }
        #expect(!r.sheet.holdsFocus && r.c.aiConsent != nil && r.h.canvas == map)
        route.press(r.h, after: 0)
        #expect(r.sheet.holdsFocus && r.sheet.focusedAt != nil && r.c.aiConsent != nil)
        route.press(r.h, after: 0)
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
        route.press(r.h, after: 1)
        await r.finish()
        #expect(r.settings.consent(for: "openai") != nil && r.transport.requests.count == 1)
    }

    /// Another view chosen under the sheet takes the focus; the sheet takes it back, and counts from
    /// then.
    @Test func theSheetKeepsTheFocusWhenTheViewChanges() async {
        let r = RoutedCanvas()
        await r.ask()
        for mode in [CanvasViewMode.outline, .gantt, .split, .canvas] {
            r.c.viewMode = mode
            #expect(r.sheet.holdsFocus && r.sheet.focusedAt != nil && r.c.aiConsent != nil, "\(mode)")
        }
        r.h.press("cmd+return")
        #expect(r.settings.consent(for: "openai") == nil && r.c.aiConsent != nil)
    }

    /// Another canvas shown under the sheet: the request was for the one before, so the sheet goes, and
    /// that is said. Nothing is recorded or sent, also when Send comes before the sheet is gone.
    @Test(arguments: [false, true]) func aCanvasChangedUnderTheSheetSendsNothing(_ sendsAtOnce: Bool) async {
        let r = RoutedCanvas()
        r.c.addCanvas(NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two"))
        r.c.switchCanvas(to: "c1")
        await r.ask()
        #expect(r.c.aiConsent != nil)
        r.c.switchCanvas(to: "c2")
        if sendsAtOnce { r.send() } else { r.c.dropStaleConsent() }
        await r.finish()
        #expect(r.c.aiConsent == nil && r.sheet.shown == nil && r.c.canvasID == "c2")
        #expect(r.c.toast?.text == "The canvas changed, so nothing was sent.")
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
        #expect(r.c.chats.isEmpty, "not with the canvas shown now")
        r.c.switchCanvas(to: "c1")
        #expect(r.c.chats.map(\.canvas) == ["c1"] && r.c.chats.flatMap(\.messages).map(\.text) == Self.unsent)
        r.send()
        #expect(r.settings.consent(for: "openai") == nil)
    }

    /// The same while a local server's listing is being read, before there's a sheet.
    @Test func aCanvasChangedDuringTheListingSendsNothing() async {
        let r = RoutedCanvas("ollama", model: "plain:latest", responses: Array(repeating: Self.tags, count: 4))
        r.c.addCanvas(NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two"))
        r.c.switchCanvas(to: "c1")
        r.prefs.cloudListings["ollama"].forget()
        r.c.ask("Summarize", action: .summarize)
        r.c.switchCanvas(to: "c2")
        await r.finish()
        #expect(r.c.toast?.text == "The canvas changed, so nothing was sent." && r.c.aiConsent == nil)
        #expect(r.transport.requests.allSatisfy { $0.url.path() == "/api/tags" })
        #expect(r.c.chats.isEmpty, "not with the canvas shown now")
        r.c.switchCanvas(to: "c1")
        #expect(r.c.chats.map(\.canvas) == ["c1"] && r.c.chats.flatMap(\.messages).map(\.text) == Self.unsent)
    }

    /// Ideas belong to a topic of one canvas, and every canvas has a topic with the first id: another
    /// canvas shown, they and a request for more are gone, so none can land there.
    @Test(arguments: [false, true]) func ideasDontFollowToAnotherCanvas(_ loading: Bool) async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.c.addCanvas(NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two"))
        r.c.switchCanvas(to: "c1")
        r.c.select(r.h.canvas.root)
        r.c.viewMode = .outline
        r.c.requestGhosts()
        if !loading { await r.finish() }
        #expect(r.c.ghosts != nil)
        r.c.switchCanvas(to: "c2")
        #expect(r.c.ghosts == nil && r.c.previewPlan == nil && r.c.promptBar == nil)
        await r.finish()
        r.c.acceptGhost(0)
        r.c.acceptAllGhosts()
        #expect(r.c.ghosts == nil && r.c.canvas.nodes.count == 1, "nothing came late, or landed")
    }

    /// The document is sealed by its password: nothing AI made from it, or said, stays on the screen,
    /// in any view, and nothing still comes.
    @Test(arguments: [CanvasViewMode.canvas, .outline, .split, .gantt])
    func nothingAISaidStaysOnceSealed(_ mode: CanvasViewMode) async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.c.viewMode = mode
        func height() -> CGFloat { NSHostingView(rootView: AIMessagesView(controller: r.c)).fittingSize.height }
        let empty = height()
        r.c.requestGhosts()
        await r.finish()
        r.c.showToast("Couldn’t answer: Plan")
        r.c.aiNotice = "A notice"
        r.c.aiAnswerWaits = AIAnswerWaiting(canvas: "c1", chat: "chat1")
        #expect(r.c.ghosts?.ideas.isEmpty == false && height() > empty)
        r.h.store.seal(showing: .blank())
        #expect(r.c.ghosts == nil && r.c.toast == nil && r.c.aiNotice == nil && r.c.aiAnswerWaits == nil)
        #expect(height() == empty)
    }

    /// The same for what is still being asked: neither ideas nor an answer nor an error comes after.
    @Test(arguments: [false, true], [false, true]) func nothingComesOnceSealed(_ ideas: Bool, _ fails: Bool) async {
        let r = RoutedCanvas(responses: fails ? [.init(chunks: [], failure: .unreachable("Plan"))] : nil)
        r.settings.recordConsent(for: "openai")
        if ideas { r.c.requestGhosts() } else { r.c.ask("Summarize", action: .summarize) }
        let task = r.c.aiTask
        #expect(task != nil)
        r.h.store.seal(showing: .blank())
        await task?.value
        #expect(r.c.ghosts == nil && r.c.toast == nil && r.c.aiStreaming == nil && r.c.aiBusy == nil)
        #expect(r.c.chats.isEmpty && r.c.aiAnswerWaits == nil)
    }

    /// An answer that came while its chat was out of sight is said to have come, and leads there; one
    /// in sight isn't announced. The words say nothing of what it is.
    @Test(arguments: places) func anAnswerOutOfSightIsAnnounced(_ place: Place) async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.c.viewMode = place.mode
        r.c.aiPanelVisible = place.panel
        await r.ask()
        #expect(r.answers.map(\.text) == ["Hello"])
        let seen = place.panel && place.mode != .outline
        #expect((r.c.aiAnswerWaits == nil) == seen)
        func height() -> CGFloat { NSHostingView(rootView: AIMessagesView(controller: r.c)).fittingSize.height }
        let said = height()
        r.c.showAIAnswer()
        #expect(r.c.aiAnswerWaits == nil && (seen || (r.c.seesAIPanel && height() < said)))
    }

    /// An answer to a question asked on one canvas while another is shown by then.
    @Test func anAnswerForAnotherCanvasLeadsBackToIt() async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.c.addCanvas(NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two"))
        r.c.switchCanvas(to: "c1")
        r.c.aiPanelVisible = true
        r.c.ask("Summarize", action: .summarize)
        r.c.switchCanvas(to: "c2")
        await r.finish()
        #expect(r.c.aiAnswerWaits?.canvas == "c1" && r.c.chats.isEmpty)
        r.c.showAIAnswer()
        #expect(r.c.canvasID == "c1" && r.answers.map(\.text) == ["Hello"] && r.c.aiAnswerWaits == nil)
    }

    /// The guide takes the panel's place, so an answer that comes then isn't seen.
    @Test func theGuideHidesThePanel() {
        let r = RoutedCanvas()
        r.c.aiPanelVisible = true
        #expect(r.c.seesAIPanel)
        r.c.guideVisible = true
        #expect(!r.c.seesAIPanel)
    }

    // MARK: What AI says is seen in every view (R5)

    /// What the Mac's canvas can't show in a view is shown over it, and nothing twice: the toast is
    /// the canvas view's, there while that is, and the notice and the ideas are the canvas's.
    @Test(arguments: [CanvasViewMode.canvas, .outline, .split, .gantt])
    func whatAISaysIsSeenInEveryView(_ mode: CanvasViewMode) async {
        let r = RoutedCanvas(apple: .off)
        r.c.viewMode = mode
        var missing: Set<AIMessagesView.Part> = []
        if r.h.host.isHiddenOrHasHiddenAncestor { missing.insert(.toast) }
        if r.h.host.canvasView.isHiddenOrHasHiddenAncestor { missing.formUnion([.notice, .ideas]) }
        #expect(AIMessagesView.missing(in: mode, on: .mac) == missing)
        #expect(!r.messages.isHiddenOrHasHiddenAncestor)

        func height() -> CGFloat { NSHostingView(rootView: AIMessagesView(controller: r.c)).fittingSize.height }
        let empty = height()
        r.c.ghosts = GhostState(anchor: r.c.selection.primary, ideas: [GhostIdea(text: "An idea")], action: .ideas)
        #expect((height() > empty) == missing.contains(.ideas), "ideas")
        r.c.ghosts = nil
        r.settings.choose(.apple)
        r.c.requestGhosts()
        #expect(r.c.aiNotice != nil && (height() > empty) == missing.contains(.notice), "the notice")
        r.c.dismissAINotice()
        r.settings.choose("openai")
        r.c.requestGhosts()
        r.c.declineToSend()
        #expect(r.c.toast != nil && (height() > empty) == missing.contains(.toast), "a refusal")
    }

    /// A question that got no answer says so in its chat; with the panel out of sight, as it always is
    /// in the Mac's Outline, a toast says it too.
    @Test(arguments: places) func anUnansweredQuestionIsSaidWhereItIsSeen(_ place: Place) async {
        let r = RoutedCanvas(responses: [.init(chunks: [], failure: .unreachable("offline"))])
        r.settings.recordConsent(for: "openai")
        r.c.viewMode = place.mode
        r.c.aiPanelVisible = place.panel
        await r.ask()
        let line = "Couldn’t answer: Couldn’t reach the provider: offline"
        #expect(r.answers.last?.text == line)
        let seen = place.panel && place.mode != .outline
        #expect(r.c.seesAIPanel == seen && r.c.toast?.text == (seen ? nil : line))
    }

    /// The iPad's and the iPhone's canvas has nowhere for the notice, and no other view has any of it.
    @Test func theTouchViewsShowWhatTheirCanvasDoesnt() throws {
        for device in [HostDevice.iPad, .iPhone] {
            for mode in [CanvasViewMode.canvas, .split] {
                #expect(AIMessagesView.missing(in: mode, on: device) == [.notice])
            }
            for mode in [CanvasViewMode.outline, .gantt] {
                #expect(AIMessagesView.missing(in: mode, on: device) == [.toast, .notice, .ideas])
            }
        }
        func text(_ path: String) throws -> String {
            try String(contentsOf: NetworkPrivacyTests.repo.appending(path: path), encoding: .utf8)
        }
        let touch = try text("Sources/NexusTouch/TouchDocumentScreen.swift")
        #expect(touch.contains("AIMessagesView(controller: controller)"))
        #expect(touch.contains("AIMessagesView(controller: controller, place: .panelSheet)"))
        #expect(
            try text("App/OpenNexus/DocumentWindowController.swift")
                .contains("AIMessagesHost.install(for: controller, over: content)"))
    }

    /// A local server's error that repeats the prompt is kept in the chat, which a cloud provider may
    /// be sent later: it isn't cut through an address, of which a piece wouldn't be masked.
    @Test func anEchoedPromptIsntKeptWithHalfAnAddress() async {
        let echo = String(repeating: "no ", count: 50) + "lena.ortiz@example.com is not a model"
        let r = RoutedCanvas(
            "ollama", model: "plain:latest",
            responses: [Self.tags, .init(status: 400, text: "{\"error\":{\"message\":\"\(echo)\"}}")])
        await r.ask()
        let kept = r.answers.last?.text ?? ""
        #expect(kept.contains("no no") && kept.hasSuffix("…") && !kept.contains("lena"), "\(kept)")
    }

    /// Where the sheet can't be seen, nothing is asked, recorded or sent, and the person is told:
    /// ideas in a toast, a question in its chat.
    @Test func withoutASheetNothingIsAskedOrSent() async {
        let r = RoutedCanvas()
        r.sheet.isHidden = true
        r.c.requestGhosts()
        #expect(r.c.aiConsent == nil && r.c.aiHeld == nil && r.c.ghosts == nil)
        #expect(r.c.toast?.text == "You haven’t agreed to send AI requests to this provider yet.")
        await r.ask()
        #expect(r.c.aiConsent == nil && r.answers.map(\.text) == [Self.refusal])
        r.send()
        _ = r.c.handleKey(KeyChord([.command], .return), characters: "\r")
        await r.finish()
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
    }

    /// The sheet goes out of sight while it waits: neither the button's action nor ⌘↩ agrees, and
    /// the request counts as cancelled.
    @Test func aSheetOutOfSightAgreesToNothing() async {
        let r = RoutedCanvas()
        await r.ask()
        #expect(r.c.aiConsent != nil)
        r.sheet.superview?.isHidden = true
        r.send()
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
        _ = r.c.handleKey(KeyChord([.command], .return), characters: "\r")
        await r.finish()
        #expect(r.c.aiConsent == nil && r.answers.map(\.text) == [Self.refusal])
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
    }

    /// The app's windows show the sheet over all their content, last, and nothing else shows it:
    /// in the canvas's own overlays it isn't seen in the Outline.
    @Test func everyWindowHasAPlaceForTheSheet() throws {
        func text(_ path: String) throws -> String {
            try String(contentsOf: NetworkPrivacyTests.repo.appending(path: path), encoding: .utf8)
        }
        let mac = try text("App/OpenNexus/DocumentWindowController.swift")
        let install = try #require(mac.range(of: "AIConsentHost.install(for: controller, over: content)"))
        #expect(!mac[install.upperBound...].contains("content.addSubview("), "it's on top")
        let touch = try text("Sources/NexusTouch/TouchDocumentScreen.swift")
        #expect(touch.components(separatedBy: ".overlay { AIConsentLayer(controller: controller) }").count == 3)
        let views = try text("Sources/NexusCanvas/AIViews.swift")
        #expect(!views.contains("AIConsentView(controller:"))
    }

    /// The sheet's words are version 2 (D739, D887, D905). If this fails because the text changed, raise
    /// `ProviderConsent.textVersion`, which asks everyone again, and pin the new text here.
    @Test func theConsentTextAndItsVersionGoTogether() {
        #expect(ProviderConsent.textVersion == 2)
        var o = Masker.Options()
        o.kinds = [.emails, .custom]
        #expect(AIConsentText.title("OpenAI") == "Send AI requests to OpenAI?")
        #expect(
            AIConsentText.body("OpenAI", masking: o, on: .mac)
                == "For documents not locked to this Mac, OpenNexus sends OpenAI the map’s titles, labels, to-do states, notes (if Let AI read notes is on), your question and any text you paste with it, and the chat’s earlier messages. OpenNexus masks what it finds of these first: email addresses. OpenAI’s terms apply."
        )
        #expect(AIConsentText.body("Kimi", masking: o, on: .iPad).hasPrefix("For documents not locked to this iPad,"))
        #expect(AIConsentText.send("OpenAI") == "Send to OpenAI")
    }

    /// What the sheet names is what a question carries, the chat's earlier messages and to-do
    /// states too (D887), and nothing else a topic holds; notes only while Let AI read notes is on.
    @Test func aRequestCarriesWhatTheSheetNames() async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.h.store.updateDocument { d in
            let id = d.canvases["c1"]!.nodes.first { $0.value.text == "Risks" }!.key
            d.canvases["c1"]!.nodes[id]!.labels = ["LabelMarker"]
            d.canvases["c1"]!.nodes[id]!.todo = Todo(done: true)
            d.canvases["c1"]!.nodes[id]!.todo?.owner = "OwnerMarker"
            d.canvases["c1"]!.nodes[id]!.note = Note(text: "NoteMarker")
            d.canvases["c1"]!.nodes[id]!.link = "https://link-marker.example"
        }
        r.c.ask("FirstQuestion")
        await r.finish()
        r.c.ask("SecondQuestion")
        await r.finish()
        #expect(r.transport.requests.count == 2)
        guard r.transport.requests.count == 2 else { return }
        for named in ["Risks", "LabelMarker", "(done)", "NoteMarker", "FirstQuestion", "SecondQuestion"] {
            #expect(r.body(1).contains(named), "\(named)")
        }
        #expect(!r.body(1).contains("OwnerMarker") && !r.body(1).contains("link-marker"))
        r.prefs.set("privacy.aiReadNotes", false)
        r.c.ask("ThirdQuestion")
        await r.finish()
        #expect(r.transport.requests.count == 3)
        guard r.transport.requests.count == 3 else { return }
        #expect(r.body(2).contains("ThirdQuestion") && !r.body(2).contains("NoteMarker"))
        // Text pasted for Import to map is sent too, and named (D905).
        r.c.ask("PastedMarker", action: .importToMap)
        await r.finish()
        #expect(r.transport.requests.count == 4)
        guard r.transport.requests.count == 4 else { return }
        #expect(r.body(3).contains("PastedMarker"))
    }

    // MARK: Masking (OPN-172)

    /// The sheet says what's masked as Settings has it, its switches are Settings' own, and what
    /// is sent is masked as they are at that moment, not as they were when the sheet opened.
    @Test func maskingIsOfferedAndFollowsSettings() async {
        let r = RoutedCanvas()
        func line() -> String {
            AIConsentText.maskingLine(
                MaskingSettings.options(bool: { r.prefs.bool($0) }, string: { r.prefs.string($0) }))
        }
        await r.ask()
        #expect(line().contains("email addresses, phone numbers"), "\(line())")
        r.prefs.set("privacy.maskEmails", false)
        #expect(!line().contains("email addresses"))
        r.prefs.set("privacy.maskEmails", true)
        r.send()
        await r.finish()
        #expect(r.transport.requests.count == 1)
        guard r.transport.requests.count == 1 else { return }
        #expect(!r.body(0).contains(RoutedCanvas.email) && r.body(0).contains("[EMAIL_1]"))
        #expect(r.answers.last?.via == AIVia(name: "OpenAI", place: .cloud, masked: 1))
        for k in ["Emails", "Phones", "Keys", "Names"] { r.prefs.set("privacy.mask\(k)", false) }
        #expect(line() == "Nothing is masked first: Data masking is off in Privacy & Data.")
        await r.ask()
        #expect(r.transport.requests.count == 2)
        guard r.transport.requests.count == 2 else { return }
        #expect(r.body(1).contains(RoutedCanvas.email))
        #expect(r.answers.last?.via == AIVia(name: "OpenAI", place: .cloud, masked: 0))
    }

    /// A chat kept on this device, not in the document (D896), is the chat's earlier messages like any
    /// other: sent after the consent that names them, and masked. The answer stays here with it.
    @Test func aChatKeptOnThisDeviceIsMaskedToo() async {
        let r = RoutedCanvas()
        var kept = AIChat(id: "chat1", title: "Kept")
        kept.messages = [AIMessage(role: "user", text: "KeptMarker, ask lena.ortiz@example.com")]
        r.h.store.updateDocument { $0.chats = [kept] }
        r.h.store.heldChats = ["chat1": HeldChat(inFile: nil)]
        r.c.ask("And now?")
        await r.finish()
        #expect(r.c.aiConsent != nil && r.transport.requests.isEmpty)
        r.send()
        await r.finish()
        #expect(r.transport.requests.count == 1)
        guard r.transport.requests.count == 1 else { return }
        #expect(r.body(0).contains("KeptMarker") && !r.body(0).contains("lena.ortiz"))
        #expect(r.c.chats.count == 1 && r.answers.last?.via?.place == .cloud)
        #expect(r.h.store.chatsForFile.isEmpty, "nothing of it goes into the file")
    }

    /// A note is cut short for the request: an address across the cut goes whole, not as a piece
    /// no pattern recognises.
    @Test func anAddressAcrossANotesCutIsntSent() async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.h.store.updateDocument { d in
            let id = d.canvases["c1"]!.nodes.first { $0.value.text == "Risks" }!.key
            let filler = String(repeating: "word ", count: 45)
            d.canvases["c1"]!.nodes[id]!.note = Note(text: filler + "maria.lopez@acme.example knows")
        }
        await r.ask()
        #expect(r.transport.requests.count == 1)
        guard r.transport.requests.count == 1 else { return }
        #expect(r.body(0).contains("note: word word") && !r.body(0).contains("maria"))
    }

    // MARK: The lock

    /// Every way a document counts as locked: its own flag, content that can't be read, a live
    /// session that's locked or whose lock isn't known, and a session this copy isn't in now
    /// whose lock isn't known (D878, D884, D888).
    enum Locked: CaseIterable, Sendable {
        case flag, sealed, session, sessionUnknown, unresumed, otherWindow

        @MainActor func lock(_ store: DocumentStore) {
            switch self {
            case .flag: store.setAILocalOnly(true)
            case .sealed: store.ai.contentSealed()
            case .session: store.ai.session(.locked(sent: true))
            case .sessionUnknown: store.ai.session(.unknown)
            case .unresumed: store.ai.setDoubt(.unresumed)
            case .otherWindow: store.ai.setDoubt(.otherWindow)
            }
        }
    }

    /// A document in a live session known not to be locked goes to the chosen provider.
    @Test func anUnlockedSessionsDocumentIsSent() async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.h.store.ai.session(.unlocked(canLock: true))
        await r.ask()
        #expect(r.transport.requests.count == 1 && r.answers.last?.via?.place == .cloud)
    }

    /// A document that counts as locked, for whatever reason, goes to Apple's model, unasked and
    /// unsent, and the panel gives the lock's own line.
    @Test(arguments: Locked.allCases) func aLockedDocumentStaysOnDevice(_ why: Locked) async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        why.lock(r.h.store)
        #expect(r.c.aiRoute?.note == ProviderError.localOnly.errorDescription)
        #expect(r.c.aiRoute?.place == .device && r.c.aiLeaves == "Nothing leaves this Mac")
        await r.ask()
        r.c.requestGhosts()
        await r.finish()
        #expect(r.transport.requests.isEmpty && r.c.aiConsent == nil)
        #expect(r.answers.last?.via == Self.apple && r.c.ghosts?.via == Self.apple)
    }

    /// The same where Apple's model can't run: refused, with the lock's own line.
    @Test(arguments: Locked.allCases) func aLockedDocumentIsRefusedWithoutAppleIntelligence(_ why: Locked) async {
        let r = RoutedCanvas(apple: .off)
        r.settings.recordConsent(for: "openai")
        why.lock(r.h.store)
        r.c.requestGhosts()
        await r.finish()
        let line =
            "Apple Intelligence is off, so ghost ideas can’t run. "
            + "AI for this document uses only on-device models, so cloud providers are off for it."
        #expect(r.c.aiNotice == line && r.c.ghosts == nil)
        #expect(r.transport.requests.isEmpty)
    }

    /// Sealed by its password while the sheet is up: the sheet goes and the question with it, so
    /// neither button can put it in what's shown, or keep it outside the sealed file (D730).
    @Test func aDocumentSealedUnderTheSheetDropsTheQuestion() async {
        let r = RoutedCanvas()
        await r.ask()
        #expect(r.c.aiConsent != nil)
        r.h.store.seal(showing: .blank())
        #expect(r.c.aiConsent == nil && r.c.aiHeld == nil)
        r.c.declineToSend()
        r.send()
        await r.finish()
        #expect(r.c.chats.isEmpty && r.transport.requests.isEmpty)
        #expect(r.settings.consent(for: "openai") == nil)
    }

    /// The same while a local server's listing is being read: the question isn't asked again.
    @Test func aDocumentSealedDuringTheListingDropsTheQuestion() async {
        let r = RoutedCanvas(
            "ollama", model: "plain:latest", responses: Array(repeating: Self.tags, count: 4))
        // Choosing the provider asked for its listing too, which may have been read by now.
        r.prefs.cloudListings["ollama"].forget()
        // The root: every canvas has a topic with its id, the placeholder too.
        r.c.select(r.h.canvas.root)
        r.c.ask("Summarize", action: .summarize)
        #expect(r.c.aiTask != nil && r.c.chats.isEmpty, "waiting for the listing")
        r.h.store.seal(showing: .blank())
        await r.finish()
        #expect(r.c.chats.isEmpty && r.c.aiConsent == nil)
        #expect(r.transport.requests.allSatisfy { $0.url.path() == "/api/tags" })
    }

    /// Locked while a local server's listing is being read, one that marks the model as a cloud
    /// model or can't be read: the request goes to Apple's model, though consent was given.
    @Test(arguments: [true, false]) func aDocumentLockedDuringTheListingIsntSent(_ readable: Bool) async {
        let r = RoutedCanvas(
            "ollama", model: "far:latest",
            responses: Array(repeating: readable ? Self.tags : .init(status: 500, text: ""), count: 8))
        #expect(r.settings.recordConsent(for: "ollama"))
        r.prefs.cloudListings["ollama"].forget()
        r.c.ask("Summarize", action: .summarize)
        #expect(r.c.chats.isEmpty, "waiting for the listing")
        r.h.store.setAILocalOnly(true)
        await r.finish()
        #expect(r.answers.last?.via == Self.apple && r.c.aiConsent == nil)
        #expect(r.transport.requests.allSatisfy { $0.url.path() == "/api/tags" })
    }

    // MARK: Turned off after it was chosen (OPN-345, item 2)

    /// Apple's model answers and the person is told: a toast once, the panel's line for as long
    /// as it's so, and the badge on the answer.
    @Test func aProviderTurnedOffIsNotPassedOverSilently() async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        await r.ask()
        #expect(r.transport.requests.count == 1 && r.c.aiRoute?.note == nil)
        r.settings.setEnabled(false, for: "openai")
        let line = "OpenAI is turned off in Settings › AI, so requests go to Apple’s on-device model."
        #expect(r.c.aiRoute?.note == line && r.settings.chosen == "openai")
        await r.ask()
        #expect(r.c.toast?.text == line && r.answers.last?.via == Self.apple)
        r.c.showToast("Something else")
        await r.ask()
        #expect(r.c.toast?.text == "Something else", "said once")
        #expect(r.transport.requests.count == 1)
        r.settings.setEnabled(true, for: "openai")
        await r.ask()
        #expect(r.transport.requests.count == 2 && r.c.aiRoute?.note == nil)
        r.settings.setEnabled(false, for: "openai")
        await r.ask()
        #expect(r.c.toast?.text == line, "and again when it's turned off again")
    }

    /// Where Apple's model can't run, the notice says that nothing was sent.
    @Test func aProviderTurnedOffIsRefusedWithoutAppleIntelligence() async {
        let r = RoutedCanvas(apple: .off)
        #expect(r.c.aiCanRun() && r.c.aiAvailability == .ready)
        r.settings.setEnabled(false, for: "openai")
        #expect(r.c.aiAvailability == .off, "the toolbar's chip follows")
        r.c.requestGhosts()
        await r.finish()
        #expect(r.c.aiNotice?.hasSuffix("OpenAI is turned off in Settings › AI, so nothing was sent.") == true)
        #expect(r.transport.requests.isEmpty)
    }

    /// A switch turned off, or a key removed, refuses with its line: no other provider answers
    /// in its place, Apple's either (D700, D736).
    @Test func aSwitchOffOrNoKeyIsRefusedNotMoved() async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.prefs.set("network.ai", false)
        await r.ask()
        #expect(
            r.answers.last?.text
                == "Couldn’t answer: Couldn’t reach the provider: the network is off in Settings › Privacy & Data")
        #expect(r.answers.last?.via == nil && r.c.aiConsent == nil)
        r.prefs.set("network.ai", true)
        r.settings.removeKey(for: "openai")
        await r.ask()
        #expect(r.answers.last?.text == "Couldn’t answer: Add an API key for this provider in Settings › AI.")
        #expect(r.transport.requests.isEmpty)
    }

    enum Failure: CaseIterable, Sendable {
        case wrongKey, network
        var response: RecordedTransport.Response {
            switch self {
            case .wrongKey: .init(status: 401, text: #"{"error":{"message":"Incorrect API key provided"}}"#)
            case .network: .init(chunks: [], failure: .unreachable("offline"))
            }
        }
        var line: String {
            switch self {
            case .wrongKey: "The provider didn’t accept the API key. Check it in Settings › AI."
            case .network: "Couldn’t reach the provider: offline"
            }
        }
    }

    /// A key the provider doesn't take, or a network that fails, is said, under the name of the
    /// provider that was asked: neither Apple's model nor another provider that is on and agreed
    /// to answers in its place (D736, D739).
    @Test(arguments: Failure.allCases) func aFailedRequestIsSaidNotMoved(_ failure: Failure) async {
        let r = RoutedCanvas(responses: Array(repeating: failure.response, count: 4))
        r.setUp("deepseek")
        for id in ["openai", "deepseek"] as [ProviderID] { r.settings.recordConsent(for: id) }
        await r.ask()
        #expect(r.hosts == ["api.openai.com"])
        #expect(r.answers.map(\.text) == ["Couldn’t answer: " + failure.line])
        #expect(r.answers.last?.via?.name == "OpenAI")
        r.c.requestGhosts()
        await r.finish()
        #expect(r.hosts == ["api.openai.com", "api.openai.com"])
        #expect(r.c.ghosts == nil && r.c.toast?.text == failure.line)
    }

    // MARK: The badge (OPN-170)

    /// The badge is what answered: it stays on the answer when another provider is chosen, is
    /// kept in the document, and names the provider before the question is asked too.
    @Test func theBadgeIsWhatAnsweredNotTheSetting() async throws {
        let r = RoutedCanvas()
        #expect(r.c.aiRoute?.name(on: .mac) == "OpenAI" && r.c.aiLeaves == "Leaves this Mac, masked first")
        #expect(r.c.aiChip == "OpenAI · ready" && !r.c.aiIsOnDevice)
        await r.ask(agree: true)
        r.settings.choose(.apple)
        #expect(r.c.aiIsOnDevice)
        let via = try #require(r.answers.last?.via)
        #expect(via.badge(on: .mac) == "OpenAI · 1 item masked")
        let files = NexusPackage.files(for: r.h.store.model)
        #expect(SchemaValidator.bundled.validate(package: files).isEmpty)
        let back = try NexusPackage.read(files: files)
        #expect(back.chats.flatMap(\.messages).last?.via == via)
    }

    /// Ghost ideas asked for show it too.
    @Test func askedGhostsShowTheBadge() async {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.c.requestGhosts()
        #expect(r.c.ghosts?.going?.name == "OpenAI" && r.c.ghosts?.via == nil)
        await r.finish()
        #expect(r.c.ghosts?.via == AIVia(name: "OpenAI", place: .cloud, masked: 1))
    }

    // MARK: Requests nobody asked for (D737)

    /// Ideas after a pause, and a recording's key points, go to Apple's model with a cloud
    /// provider chosen and agreed to; asked for, the same ideas go to the provider.
    @Test func ideasByThemselvesNeverLeaveTheDevice() async throws {
        let r = RoutedCanvas()
        r.settings.recordConsent(for: "openai")
        r.prefs.set(AISettingsKeys.suggestAfterPause, true)
        r.c.scheduleIdleSuggestion(for: r.c.selection.primary, after: .zero)
        await r.c.idleSuggestion?.value
        await r.finish()
        #expect(r.c.ghosts?.ideas.map(\.text) == ["On device"] && r.c.ghosts?.via == Self.apple)
        r.c.dismissGhosts()
        r.c.finishRecording("Ship the beta in November")
        await r.finish()
        #expect(r.c.ghosts?.via == Self.apple && r.transport.requests.isEmpty)
        r.c.dismissGhosts()
        r.c.requestGhosts()
        await r.finish()
        #expect(r.transport.requests.count == 1)
    }

    /// Without Apple's model they stay silent: no ideas, notice, sheet or request.
    @Test func ideasByThemselvesAreSilentWithoutAppleIntelligence() async {
        let r = RoutedCanvas(apple: .off)
        r.prefs.set(AISettingsKeys.suggestAfterPause, true)
        r.c.scheduleIdleSuggestion(for: r.c.selection.primary, after: .zero)
        await r.c.idleSuggestion?.value
        r.c.beginGhosts(.ideas, anchor: r.c.selection.primary, origin: .byItself)
        await r.finish()
        #expect(r.c.ghosts == nil && r.c.aiNotice == nil && r.c.aiConsent == nil && r.c.toast == nil)
        #expect(r.transport.requests.isEmpty)
    }

    /// Recording uses Apple's speech recognition, not its model: the sheet opens without Apple
    /// Intelligence, and the transcript goes in the root's note, with no key points and nothing sent.
    @Test(arguments: [true, false]) func recordingNeedsNoModel(_ cloud: Bool) async {
        let r = RoutedCanvas(cloud ? "openai" : nil, apple: .off)
        r.c.openAISheet(.record)
        #expect(r.c.aiSheet == .record && r.c.aiNotice == nil && !r.c.keyPointsCanRun)
        r.c.closeAISheet()
        r.c.finishRecording("Ship the beta in November")
        await r.finish()
        #expect(r.h.canvas.nodes[r.h.canvas.root]?.note?.text.hasSuffix("Ship the beta in November") == true)
        #expect(r.c.ghosts == nil && r.c.aiNotice == nil && r.transport.requests.isEmpty)
        #expect(RoutedCanvas().c.keyPointsCanRun)
    }

    /// The model turns out to run in the cloud after the request was routed: the guard refuses
    /// it, and nothing is said, as nobody asked and the document isn't locked.
    @Test func ideasByThemselvesAreRefusedSilently() async {
        let r = RoutedCanvas("ollama", model: "plain:latest", responses: [])
        r.prefs.cloudListings["ollama"].record(.unmarked)
        r.c.beginGhosts(.ideas, anchor: r.c.selection.primary, origin: .byItself)
        #expect(r.c.ghosts?.going?.name == "Ollama")
        r.prefs.cloudListings["ollama"].record(CloudMarks(names: ["plain:latest"]))
        await r.finish()
        #expect(r.c.ghosts == nil && r.c.toast == nil && r.c.aiNotice == nil && r.c.aiConsent == nil)
        #expect(r.transport.requests.allSatisfy { $0.url.path() == "/api/tags" })
    }

    // MARK: A server on this Mac (D742, D753)

    static let tags = RecordedTransport.Response(
        text: #"{"models":[{"name":"plain:latest"},{"name":"far:latest","remote_model":"gpt-oss:120b"}]}"#)

    /// A locked document with an ordinary local model: the listing is read before the request is
    /// routed, so the chosen server answers, not Apple's model, with no sheet.
    @Test func theListingIsReadBeforeTheRequestIsRouted() async {
        let r = RoutedCanvas(
            "ollama", model: "plain:latest", locked: true, responses: [Self.tags, .init(text: DocumentAITests.reply)])
        await r.ask()
        #expect(r.transport.requests.map { $0.url.path() } == ["/api/tags", "/v1/chat/completions"])
        #expect(r.answers.last?.via == AIVia(name: "Ollama", place: .server) && r.c.aiConsent == nil)
        #expect(r.c.aiRoute?.name(on: .mac) == "Ollama · a server on this Mac")
        #expect(r.c.aiRoute?.note == "OpenNexus can’t see whether it forwards requests.")
        #expect(r.c.aiLeaves == "Not masked")
    }

    /// A model the listing marks is a cloud model: asked about, masked, and named as one.
    @Test func aLocalServersCloudModelIsACloudProvider() async {
        let r = RoutedCanvas(
            "ollama", model: "far:latest", responses: [Self.tags, .init(text: DocumentAITests.reply)])
        await r.ask()
        #expect(r.c.aiConsent?.host == "localhost" && r.transport.requests.count == 1)
        #expect(r.c.aiRoute?.name(on: .mac) == "Ollama · runs in the cloud")
        r.send()
        await r.finish()
        #expect(r.transport.requests.count == 2)
        #expect(r.answers.last?.via == AIVia(name: "Ollama", place: .cloud, masked: 1))
    }

    /// A listing that can't be read: the model counts as a cloud model, so consent is asked for
    /// and a locked document stays with Apple's model.
    @Test func aListingThatCantBeReadCountsAsCloud() async {
        let bad = Array(repeating: RecordedTransport.Response(status: 500, text: ""), count: 8)
        let r = RoutedCanvas("ollama", model: "plain:latest", responses: bad)
        await r.ask()
        #expect(r.c.aiConsent?.name == "Ollama")
        r.c.declineToSend()
        r.h.store.setAILocalOnly(true)
        await r.ask()
        #expect(r.answers.last?.via == Self.apple)
        #expect(r.transport.requests.allSatisfy { $0.url.path() == "/api/tags" })
    }

    /// The chooser shows such a server as a cloud provider, and says why (D887); its row under
    /// Providers says so too. Once the listing has been read, it's a server on this Mac.
    @Test func theChooserSaysWhenAListingCantBeRead() async throws {
        let bad = Array(repeating: RecordedTransport.Response(status: 500, text: ""), count: 8)
        let r = RoutedCanvas("ollama", model: "plain:latest", responses: bad)
        await r.ask()
        let line =
            "OpenNexus couldn’t check which Ollama models run in the cloud, so it treats them all as cloud models."
        let config = try #require(r.settings.config("ollama"))
        #expect(
            r.settings.choiceDetail(config)
                == "Requests go to Ollama, masked as set in Privacy & Data. OpenNexus asks you before the first one. "
                + line)
        #expect(r.settings.modelMessage("ollama") == line && r.c.aiRoute?.note == line)
        r.prefs.cloudListings["ollama"].record(.unmarked)
        #expect(r.settings.choiceDetail(config).hasPrefix("A server on this Mac."))
        r.setUp("openai")
        let cloud = try #require(r.settings.config("openai"))
        #expect(!r.settings.choiceDetail(cloud).contains("couldn’t check"))
    }

    /// Another provider chosen while a server's listing is being read: the failure is the server's,
    /// and its row says so; the new provider's says nothing.
    @Test func aListingIsRecordedForTheProviderItWasReadFrom() async {
        let bad = Array(repeating: RecordedTransport.Response(status: 500, text: ""), count: 8)
        let r = RoutedCanvas("ollama", model: "plain:latest", responses: bad)
        r.setUp("openai")
        r.c.ask("Summarize", action: .summarize)
        #expect(r.c.chats.isEmpty, "waiting for the listing")
        #expect(r.settings.choose("openai"))
        r.h.store.ai.updateChoice()
        await r.finish()
        #expect(r.settings.listingFailed == ["ollama"])
    }

    /// A listing that failed is recorded after a test in Settings has read it: its row keeps what the
    /// test found. And the other way round, one forgotten since is said to be unread.
    @Test func aLateListingDoesntHideANewerOne() async throws {
        let bad = Array(repeating: RecordedTransport.Response(status: 500, text: ""), count: 8)
        let r = RoutedCanvas("ollama", model: "plain:latest", responses: bad)
        let asked = try #require(r.h.store.ai.router.provider)
        await asked.readListing()
        #expect(asked.needsListing)
        r.prefs.cloudListings["ollama"].record(.unmarked)
        r.settings.listingWasRead("ollama", failed: false)
        r.h.store.ai.listingWasRead(asked, in: r.settings)
        #expect(r.settings.listingFailed.isEmpty)
        r.prefs.cloudListings["ollama"].forget()
        r.h.store.ai.listingWasRead(asked, in: r.settings)
        #expect(r.settings.listingFailed == ["ollama"])
    }

    /// The provider is changed to Apple's model, which is off, while one that's ready answers: once
    /// it has, the toolbar's chip says what the next request finds, not what the last one did.
    @Test(arguments: [true, false]) func theChipFollowsAChoiceMadeDuringARequest(_ ghosts: Bool) async {
        let r = RoutedCanvas(apple: .off)
        #expect(r.settings.recordConsent(for: "openai"))
        if ghosts { r.c.requestGhosts() } else { r.c.ask("Summarize", action: .summarize) }
        #expect(r.c.aiAvailability == .working)
        #expect(r.settings.choose(.apple))
        r.c.applyPreferences()
        await r.finish()
        #expect(r.transport.requests.count == 1 && r.c.aiAvailability == .off)
    }

    // MARK: The privacy summary (D739)

    /// The first sentence follows who answers, on each device: a cloud provider chosen and on is
    /// named; turned off, or Apple's model or an ordinary local one chosen, nothing leaves.
    @Test func theSummaryNamesTheChosenProvider() {
        let mac =
            "Documents never leave this Mac unsealed. AI prompts go to OpenAI only because you chose it in "
            + "Settings › AI, masked as set in Privacy & Data, and never for documents locked to this Mac. "
            + "OpenNexus itself has no network permission, so macOS blocks any connection it might try. "
        let pad =
            "Documents never leave this iPad unsealed. AI prompts go to OpenAI only because you chose it in "
            + "Settings › AI, masked as set in Privacy & Data, and never for documents locked to this iPad. "
            + "OpenNexus connects only for what you turn on under Network, and logs every request it makes. "
        let before = "Documents, AI prompts and AI results never leave this "
        let r = RoutedCanvas()
        func summary(_ d: HostDevice) -> String { NetworkActivity.summary(r.prefs, log: [], on: d) }
        #expect(summary(.mac).hasPrefix(mac), "\(summary(.mac))")
        #expect(summary(.iPad).hasPrefix(pad), "\(summary(.iPad))")
        r.settings.setEnabled(false, for: "openai")
        #expect(summary(.mac).hasPrefix(before) && summary(.iPad).hasPrefix(before))
        r.settings.setEnabled(true, for: "openai")
        r.settings.choose(.apple)
        #expect(summary(.mac).hasPrefix(before) && summary(.iPad).hasPrefix(before))
        r.setUp("ollama", model: "plain:latest")
        r.settings.choose("ollama")
        #expect(summary(.mac).contains("AI prompts go to Ollama"), "its listing hasn't been read")
        r.prefs.cloudListings["ollama"].record(.unmarked)
        #expect(summary(.mac).hasPrefix(before))
    }

    /// The command palette calls the AI commands on-device only while Apple's model answers.
    @Test func thePaletteSaysOnDeviceOnlyWhenItIs() {
        let r = RoutedCanvas()
        r.c.openPalette()
        r.c.palette?.query = "Suggest Ideas"
        func sections() -> Set<String> { Set(r.c.paletteRows.map(\.section)) }
        #expect(sections().contains("AI") && !sections().contains("AI · ON-DEVICE"))
        r.settings.choose(.apple)
        #expect(sections().contains("AI · ON-DEVICE") && !sections().contains("AI"))
    }

    /// No text in the app says that nothing leaves the device whatever is chosen.
    @Test func noTextSaysNothingLeavesWhateverIsChosen() throws {
        for path in ["App/OpenNexus/AppPreferences.swift", "App/OpenNexus/DocumentWindowController.swift"] {
            let text = try String(contentsOf: NetworkPrivacyTests.repo.appending(path: path), encoding: .utf8)
            #expect(!text.contains("Nothing leaves this Mac"), "\(path)")
        }
    }
}
