import AppKit
import CoreSpotlight
import CryptoKit
import NexusAI
import NexusCanvas
import NexusCore
import NexusFormat
import NexusInterchange
import NexusScene
import UniformTypeIdentifiers
import WidgetKit

/// macOS integration (M9): Spotlight, widgets, Services, Share and Safari captures,
/// `opennexus://` links, Handoff, and the agent settings `nexus mcp` reads. Quick Capture
/// lives in QuickCapture.swift; App Intents in Intents.swift.
@MainActor
final class Integrations: NSObject {
    static let shared = Integrations()
    let prefs = Preferences.shared
    private var observer: (any NSObjectProtocol)?
    private var widgetRefresh: DispatchWorkItem?

    func start() {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURL(_:reply:)), forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
        observer = NotificationCenter.default.addObserver(forName: Preferences.didChange, object: prefs, queue: .main) {
            n in
            let key = n.userInfo?["key"] as? String ?? ""
            MainActor.assumeIsolated { Integrations.shared.settingChanged(key) }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { Integrations.shared.drainCaptures() } }
        writeAgentPolicy()
        QuickCapture.shared.start()
        drainCaptures()
        removeSealedItems()
        scheduleWidgetRefresh()
    }

    func settingChanged(_ key: String) {
        if key.hasPrefix("integrations.mcp") || key == AgentFolders.key || key == "integrations.share"
            || key == "integrations.clipper"
        {
            writeAgentPolicy()
        }
        if key == "integrations.spotlight" {
            if prefs.bool("integrations.spotlight") {
                for d in NSDocumentController.shared.documents { if let nx = d as? NexusDocument { index(nx) } }
            } else {
                CSSearchableIndex.default().deleteAllSearchableItems()
            }
        }
        if key.hasPrefix("integrations.capture") { QuickCapture.shared.start() }
    }

    // MARK: Documents

    func documentOpened(_ doc: NexusDocument) {
        index(doc)
        scheduleWidgetRefresh()
    }

    func documentSaved(_ doc: NexusDocument) {
        index(doc)
        scheduleWidgetRefresh()
    }

    /// It was given a password, or rid of one, and again once its file says so: what Spotlight and the
    /// widgets have of it goes, or comes back (OPN-380).
    func passwordChanged(_ doc: NexusDocument) {
        index(doc)
        if doc.isSealed, let url = doc.fileURL {
            if let group = AppGroup.container, WidgetSnapshot.removeThumbnail(token: Self.token(url), in: group) {
                WidgetCenter.shared.reloadAllTimelines()
            }
            removeSealedItems()
            // Now, not in a moment: a picture under a name it had before goes with this.
            refreshWidgets()
        }
        scheduleWidgetRefresh()
    }

    // MARK: Agent settings (`nexus mcp`)

    /// Written to the App Group, where the embedded `nexus` (signed by the same team)
    /// reads it, and to the app container for unsigned builds (D116).
    func writeAgentPolicy() {
        let policy = AgentFolders.policy(prefs)
        var targets: [URL] = []
        if let group = AppGroup.container { targets.append(group.appending(path: AgentPolicy.fileName)) }
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            targets.append(support.appending(path: "OpenNexus/\(AgentPolicy.fileName)"))
        }
        for t in targets { try? policy.write(to: t) }
        if let group = AppGroup.container {
            try? ExtensionSettings(share: prefs.bool("integrations.share"), clipper: prefs.bool("integrations.clipper"))
                .write(to: group)
        }
    }

    // MARK: Spotlight

    private let search = SearchItems { keys, done in
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: keys) { @Sendable _ in
            Task { @MainActor in done() }
        }
    }

    /// One item per topic; choosing one opens the map at that topic. Encrypted documents
    /// are never indexed, and lose the items they had (D117, OPN-380).
    func index(_ doc: NexusDocument) {
        guard let url = doc.fileURL else { return }
        SessionFile.index(
            doc.store, at: url, isOn: prefs.bool("integrations.spotlight"), locked: doc.lockedFiles != nil,
            in: search
        ) { domain, old in
            rememberBookmark(url, for: domain, insteadOf: old)
            let items = Self.searchableItems(doc.store.model, url: url, domain: domain)
            return { CSSearchableIndex.default().indexSearchableItems(items) { @Sendable _ in } }
        }
    }

    /// Items left by documents that have a password now, open or not: `rememberBookmark` noted the file of
    /// every one that was ever indexed.
    func removeSealedItems() {
        let known = UserDefaults.standard.dictionary(forKey: "integrations.bookmarks") as? [String: Data] ?? [:]
        guard !known.isEmpty else { return }
        Task { await search.removeSealed(among: known) }
    }

    /// A map's Spotlight items, at most 5,000: one per topic.
    static func searchableItems(_ model: DocumentModel, url: URL, domain: String) -> [CSSearchableItem] {
        let text = SpotlightText(model, fileName: url.lastPathComponent)
        return text.topics.prefix(5_000).map { t -> CSSearchableItem in
            let a = CSSearchableItemAttributeSet(contentType: UTType.text)
            a.title = t.text
            a.displayName = t.text
            a.contentDescription = "\(url.lastPathComponent) › \(t.breadcrumb)"
            a.textContent = [t.note, t.labels.joined(separator: " ")].compactMap { $0 }.joined(separator: "\n")
            a.keywords = t.labels
            a.containerTitle = text.title
            a.containerIdentifier = domain
            return CSSearchableItem(
                uniqueIdentifier: "\(domain)|\(t.canvas.rawValue)|\(t.node.rawValue)", domainIdentifier: domain,
                attributeSet: a)
        }
    }

    func rememberBookmark(_ url: URL, for domain: String, insteadOf old: String?) {
        guard
            let data = try? url.bookmarkData(
                options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        else { return }
        var all = UserDefaults.standard.dictionary(forKey: "integrations.bookmarks") as? [String: Data] ?? [:]
        if let old { all[old] = nil }
        all[domain] = data
        UserDefaults.standard.set(all, forKey: "integrations.bookmarks")
    }

    func url(forBookmark key: String) -> URL? {
        guard let data = (UserDefaults.standard.dictionary(forKey: "integrations.bookmarks") as? [String: Data])?[key]
        else { return nil }
        var stale = false
        let url = try? URL(
            resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        _ = url?.startAccessingSecurityScopedResource()
        return url
    }

    /// Opens a map and selects a topic (Spotlight results, Handoff, widget links).
    func open(_ url: URL, canvas: CanvasID?, node: NodeID?) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { doc, _, _ in
            MainActor.assumeIsolated {
                guard let wc = (doc as? NexusDocument)?.windowControllers.first as? DocumentWindowController else {
                    return
                }
                let c = wc.controller
                if let canvas, c.store.model.canvases[canvas] != nil, canvas != c.canvasID {
                    c.switchCanvas(to: canvas)
                }
                if let node, c.canvas.nodes[node] != nil {
                    c.select(node)
                    c.onReveal?(node)
                }
            }
        }
    }

    /// Spotlight's "open this result", and an invite's universal link (`…/join/#…`, M46).
    func continueActivity(_ activity: NSUserActivity) -> Bool {
        if activity.activityType == NSUserActivityTypeBrowsingWeb, let url = activity.webpageURL,
            url.path.hasSuffix("/join/") || url.path.hasSuffix("/join")
        {
            CollabJoin.join(url.absoluteString)
            return true
        }
        guard activity.activityType == CSSearchableItemActionType,
            let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
        else { return false }
        let parts = id.split(separator: "|").map(String.init)
        guard parts.count == 3, let url = url(forBookmark: parts[0]) else { return false }
        open(url, canvas: CanvasID(parts[1]), node: NodeID(parts[2]))
        return true
    }

    // MARK: Widgets

    func scheduleWidgetRefresh() {
        widgetRefresh?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { Integrations.shared.refreshWidgets() } }
        widgetRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// The inbox's newest items and the recent maps with their Quick Look previews.
    func refreshWidgets() {
        guard let group = AppGroup.container else { return }
        let openInbox = NSDocumentController.shared.document(for: Inbox.url) as? NexusDocument
        let inbox = WidgetSnapshot.inbox(
            of: try? NexusPackage.read(from: Inbox.url), sealed: openInbox?.isSealed == true)
        var tokens = UserDefaults.standard.dictionary(forKey: "widgets.tokens") as? [String: String] ?? [:]
        let dir = WidgetSnapshot.directory(in: group)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var recents: [WidgetSnapshot.Map] = []
        for url in NSDocumentController.shared.recentDocumentURLs.prefix(4) {
            let token = Self.token(url)
            tokens[token] = url.path
            let open = NSDocumentController.shared.document(for: url) as? NexusDocument
            let thumb = WidgetSnapshot.thumbnail(of: url, token: token, sealed: open?.isSealed == true, in: group)
            let doc = try? NexusPackage.read(from: url)
            let detail =
                doc.map {
                    "\($0.orderedCanvases.first.map { HomeView.typeName($0.type) } ?? "Map") · \(Loc.n("%lld topic", "%lld topics", $0.topicCount))"
                }
                ?? Loc.t("Locked")
            recents.append(
                .init(
                    token: token, title: url.deletingPathExtension().lastPathComponent, detail: detail, thumbnail: thumb
                ))
        }
        UserDefaults.standard.set(tokens, forKey: "widgets.tokens")
        let snap = WidgetSnapshot(inbox: Array(inbox.prefix(6)), inboxCount: inbox.count, recents: recents)
        if snap.publish(to: group) { WidgetCenter.shared.reloadAllTimelines() }
    }

    /// An opaque, stable token for a map (links carry this, never a path).
    static func token(_ url: URL) -> String {
        SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: opennexus:// links

    /// `opennexus://capture` (the Share extension queued something), `quick-capture`,
    /// `inbox`, `open/<token>` (widgets), `new`, `join#<invite>` (M46), `view#<link>` (the
    /// viewer site's Open in OpenNexus, M47d).
    @objc func handleURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let url = URL(string: s) else {
            return
        }
        handle(url)
    }

    func handle(_ url: URL) {
        guard url.scheme == "opennexus" else { return }
        switch url.host() {
        case "capture": drainCaptures()
        case "quick-capture": QuickCapture.shared.show()
        case "inbox": openInbox()
        case "open":
            let token = url.lastPathComponent
            if let path = (UserDefaults.standard.dictionary(forKey: "widgets.tokens") as? [String: String])?[token] {
                open(URL(fileURLWithPath: path), canvas: nil, node: nil)
            }
        case "new": NewDocument.make()
        // An invite to a live session (M46), from the join page while universal links wait.
        case "join": CollabJoin.join(url.absoluteString)
        // A share link, as a new untitled document with its import report (D441).
        case "view": openShareLink(url.absoluteString)
        default: break
        }
    }

    func openShareLink(_ link: String) {
        let center = ShareCenter.shared
        guard center.networkOn else {
            let a = NSAlert()
            a.messageText = Loc.t("Opening a share link uses the network")
            a.informativeText = Loc.t(
                "OpenNexus doesn’t use the network unless you turn it on. Turn on “Use the network” and “Share links” in Settings › Privacy & Data, then open the link again."
            )
            a.addButton(withTitle: Loc.t("Open Settings…"))
            a.addButton(withTitle: Loc.t("Cancel"))
            if a.runModal() == .alertFirstButtonReturn { AppPreferences.shared.showSettings(pane: "privacy") }
            return
        }
        Task {
            do {
                let imported = try await center.importLink(link)
                (NSApp.delegate as? AppDelegate)?.openImported(imported)
            } catch {
                CollabJoin.alert(Loc.t("Couldn’t open the share link"), String(describing: error))
            }
        }
    }

    func openInbox() {
        Inbox.ensure()
        NSDocumentController.shared.openDocument(withContentsOf: Inbox.url, display: true) { _, _, _ in }
    }

    // MARK: Captures (Share, Safari, Services, Quick Capture, intents)

    /// Captures the Share extension and Safari clipper queued in the App Group (or, in an
    /// unsigned build, on the private pasteboard).
    func drainCaptures() {
        var captures: [Capture] = []
        if let group = AppGroup.container { captures += CaptureQueue.drain(in: group) }
        let pb = NSPasteboard(name: .init("com.opennexus.capture"))
        if let data = pb.data(forType: .init("com.opennexus.capture")) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            if let c = try? dec.decode([Capture].self, from: JSONValue.checked(data)) { captures += c }
            pb.clearContents()
        }
        for c in captures { Task { await receive(c) } }
    }

    func receive(_ c: Capture) async {
        let target = c.target.flatMap { t in
            (UserDefaults.standard.dictionary(forKey: "widgets.tokens") as? [String: String])?[t]
        }.map { URL(fileURLWithPath: $0) }
        switch c.kind {
        case .page where prefs.bool("integrations.clipper"):
            let points = await PageSummary.keyPoints(title: c.title ?? "", text: c.pageText ?? "", selection: c.text)
            add(.items([CaptureComposer.clip(title: c.title ?? c.text, points: points, url: c.url)]), to: target)
        case .link, .page:
            add(.items([.init(text: c.title ?? c.text, note: c.title == nil ? nil : c.text, link: c.url)]), to: target)
        case .image:
            add(.items([.init(text: c.text.isEmpty ? "Image" : c.text)]), to: target, image: c.image)
        case .text:
            guard let r = CaptureComposer.compose(c.text, multiline: prefs.string("integrations.captureMultiline"))
            else {
                return
            }
            add(r, to: target)
        }
    }

    /// Adds captured topics to a map (nil: Settings › Send captures to) as one undo step,
    /// or opens a new map. A map that wasn't open is saved and closed again. A locked one takes nothing:
    /// the capture is kept until its password opens it (OPN-507). `landed` is told, once, what became of
    /// it and the map's name; without it the person is, unless it's in the map.
    func add(
        _ result: CaptureComposer.Result, to target: URL?, image: Data? = nil, title: String = Loc.t("Capture"),
        landed: (@MainActor (CaptureLanding, String) -> Void)? = nil
    ) {
        if case .map(let doc) = result {
            NewDocument.make(model: doc)
            landed?(.added, title)
            return
        }
        // A text with a chain too long to draw goes to the Inbox, wherever captures are sent (D914).
        let url = result.destination(target ?? defaultCaptureTarget(), inbox: Inbox.url)
        let name = url.deletingPathExtension().lastPathComponent
        let items = result.items
        guard !items.isEmpty else {
            landed?(.refused, name)
            return
        }
        let done = landed ?? { landing, name in Self.tell(landing, name, items, image) }
        if url == Inbox.url { Inbox.ensure() }
        let wasOpen = NSDocumentController.shared.document(for: url)
        NSDocumentController.shared.openDocument(withContentsOf: url, display: false) { doc, _, _ in
            MainActor.assumeIsolated {
                guard let nx = doc as? NexusDocument else { return done(.refused, name) }
                let landing = WaitingCaptures.current.land(
                    items, image: image, in: nx.store, at: url, locked: nx.lockedFiles)
                if landing == .added {
                    nx.updateChangeCount(.changeDone)
                    Integrations.shared.scheduleWidgetRefresh()
                }
                if wasOpen == nil {
                    if landing == .added {
                        nx.autosave(withImplicitCancellability: false) { _ in MainActor.assumeIsolated { nx.close() } }
                    } else {
                        nx.close()
                    }
                }
                done(landing, name)
            }
        }
    }

    /// A capture that isn't in its map, from somewhere that can't say so itself (Share, Services, a panel
    /// closed meanwhile). One that isn't kept either goes back to the person in Quick Capture, or, with a
    /// picture, into a map of its own, which is said to have no password.
    static func tell(
        _ landing: CaptureLanding, _ name: String, _ items: [CaptureComposer.Item], _ image: Data?
    ) {
        guard let line = landing.line(name) else { return }
        guard landing == .refused else {
            return CollabJoin.alert(Loc.t("Capture"), line)
        }
        switch WaitingCaptures.home(of: items, image: image, for: name) {
        case .field(let text): QuickCapture.shared.giveBack(text, for: name)
        case .map(let map, let line):
            NewDocument.make(model: map)
            CollabJoin.alert(Loc.t("Capture"), line)
        }
    }

    /// Why nothing from outside goes into the map at `url` now: a window on it shows the consent sheet.
    func consentRefusal(for url: URL) -> String? {
        let open = NSDocumentController.shared.document(for: url) as? NexusDocument
        return open?.controllers.lazy.compactMap(\.consentRefusal).first
    }

    func defaultCaptureTarget() -> URL {
        if prefs.string("integrations.captureTarget") == "last",
            let u = NSDocumentController.shared.recentDocumentURLs.first
        {
            return u
        }
        return Inbox.url
    }
}

// MARK: Services (Settings › Services menu: New Map from Selection)

extension Integrations {
    /// "New OpenNexus Map from Selection": the selected text becomes a map (outline text
    /// keeps its hierarchy).
    @objc func newMapFromSelection(
        _ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard prefs.bool("integrations.services") else {
            error.pointee = Loc.t("Services are turned off in OpenNexus › Settings › Integrations.") as NSString
            return
        }
        guard let text = pb.string(forType: .string), !text.isEmpty else { return }
        if let (ic, _) = Interchange.parsePasted(text, title: "Selection") {
            var report = ImportReport(source: "Selection", format: "Text")
            let canvas = CanvasBuilder.build(ic, id: "c1", report: &report)
            do {
                try LongestChain.check(canvas, rootIsStep: !ic.synthesizedRoot, name: "Selection")
            } catch let failure {
                error.pointee = "\(failure)" as NSString
                return
            }
            NewDocument.make(model: DocumentModel(canvases: [canvas]))
        } else {
            var c = Canvas(id: "c1", title: "", rootText: text.trimmingCharacters(in: .whitespacesAndNewlines))
            CanvasController.applyDefaults(&c, prefs: prefs)
            NewDocument.make(model: DocumentModel(canvases: [c]))
        }
        NSApp.activate()
    }

    /// "Add to OpenNexus Inbox": the selection becomes inbox topics.
    @objc func addSelectionToInbox(
        _ pb: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard prefs.bool("integrations.services") else {
            error.pointee = Loc.t("Services are turned off in OpenNexus › Settings › Integrations.") as NSString
            return
        }
        guard let text = pb.string(forType: .string), let r = CaptureComposer.compose(text) else { return }
        add(r, to: Inbox.url)
    }
}
