#if os(iOS)
import NexusCanvas
import NexusCore
import NexusFormat
import NexusInterchange
import NexusScene
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// One iPad window (M47b): Home, or the document it opened. Home is the launch screen
/// (D388): recents, New from a type or a starter, Open… through the document picker,
/// Import…, the Inbox; `opennexus://` links and files opened from other apps land here.
@MainActor
@Observable
public final class TouchScene: FileWindow {
    public let library: TouchLibrary
    public let home = HomeModel()
    public private(set) var document: TouchDocumentModel?
    /// The document pickers and Settings, shown by the window.
    public var opening = false
    public var importing = false
    /// Open Xmind File…'s picker, which shows only .xmind files (OPN-292).
    public var openingXmind = false
    public var settings = false
    /// Image to map's progress while it runs.
    public var importProgress: ImageImportProgress?
    /// Quick Capture, while its sheet shows (M47c).
    public var capture: QuickCaptureModel?
    public var error: String?
    /// Opening a document (iCloud may download it first), or reading a file to import.
    public var busy: Bool { jobs > 0 || !imports.isEmpty }
    private var jobs = 0
    /// Files being read to import. The window can be used meanwhile, and each can be cancelled.
    public private(set) var imports: [RunningImport] = []
    /// What the window shows, for an import that ends after that has changed (D784).
    @ObservationIgnored private var shown = ShownDocument()
    /// A new or imported document being made and shown, or kept for later (tests wait for it).
    @ObservationIgnored private(set) var landing: Task<Void, Never>?
    /// Home's toast.
    public private(set) var notice: Notice?

    public struct Notice: Equatable, Sendable {
        let id = UUID()
        public var text: String
    }

    /// The system's scene this window is in, once it's on screen.
    @ObservationIgnored weak var windowScene: UIWindowScene? {
        didSet { if let windowScene, windowScene !== oldValue { entered(windowScene) } }
    }
    @ObservationIgnored private var placed = false
    /// The system closed the window, or reclaimed it: nothing opens in it any more.
    @ObservationIgnored private var gone = false
    @ObservationIgnored private var sceneObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var openings: [Opening] = []

    public var heldFiles: [URL] { (document.map { [$0.document.fileURL] } ?? []) + openings.map(\.file) }

    /// A closed window can't be brought forward. One not on screen yet is on its way there.
    public var isConnected: Bool {
        guard placed else { return true }
        guard let windowScene else { return false }
        return UIApplication.shared.connectedScenes.contains(windowScene)
    }

    public func marks(of held: URL) -> Set<String> {
        if let document, document.document.fileURL == held { return document.document.marks }
        return openings.first { $0.file == held }?.marks ?? []
    }

    /// On screen, in one of the system's scenes. The observer keeps this window until that scene
    /// disconnects, so its document is closed and saved then even if SwiftUI has let go of it.
    private func entered(_ s: UIWindowScene) {
        placed = true
        gone = false
        Self.windows.add(self)
        stopObserving()
        sceneObservers = [
            NotificationCenter.default.addObserver(
                forName: UIScene.didDisconnectNotification, object: s, queue: .main
            ) { _ in MainActor.assumeIsolated { self.left() } },
            NotificationCenter.default.addObserver(
                forName: UIScene.didEnterBackgroundNotification, object: s, queue: .main
            ) { _ in MainActor.assumeIsolated { self.enteredBackground() } },
        ]
    }

    private func stopObserving() {
        for o in sceneObservers { NotificationCenter.default.removeObserver(o) }
        sceneObservers = []
    }

    private func left() {
        stopObserving()
        Self.windows.windowGone(self)
    }

    /// The system may discard the app from here without another word, so the document is saved
    /// now, with the text still being typed.
    func enteredBackground(saved: @escaping @MainActor () -> Void = {}) {
        guard let document else { return saved() }
        let time = BackgroundTime()
        document.saveInBackground {
            time.end()
            saved()
        }
    }

    /// The window has gone (D784): its document is saved and closed, with time to finish if the
    /// app is about to be suspended, and what was still on its way is dropped.
    public func letGo() {
        gone = true
        for i in imports { i.cancel() }
        importProgress?.cancel()
        guard let document else { return }
        let time = BackgroundTime()
        document.close { time.end() }
    }

    /// Captures and Spotlight (the app's integrations) hear about documents here.
    @ObservationIgnored public var onDocumentOpened: (TouchDocumentModel) -> Void = { _ in }
    /// Files a Quick Capture idea in its map (the app's integrations, as Share captures).
    @ObservationIgnored public var onCapture: (String, CaptureTargets.Target) -> Void = { _, _ in }

    public init(library: TouchLibrary = .shared) {
        self.library = library
        Self.windows.add(self)
        wireHome()
        reloadHome()
    }

    public func reloadHome() { library.reload(home) }

    private func wireHome() {
        home.onNew = { [weak self] type in
            self?.newDocument(CanvasController.newDocumentModel(prefs: .shared, type: type))
        }
        home.onOpen = { [weak self] url in self?.open(url) }
        home.onImport = { [weak self] in self?.importing = true }
        home.onOpenXmind = { [weak self] in self?.openingXmind = true }
        home.onDropFiles = { [weak self] urls in
            for url in urls {
                if ["nexus", "nexusjson"].contains(url.pathExtension.lowercased()) {
                    self?.open(url)
                } else {
                    self?.importFile(url)
                }
            }
        }
        // A starter from the shelf or the picker; a Blank one starts in Edit mode.
        home.onTemplate = { [weak self] t in
            self?.newDocument(
                t.document(prefs: .shared), named: t.title,
                fresh: t.isBlank && Preferences.shared.bool("editing.startInEdit"),
                guide: StarterGallery.startsWithGuide(t, prefs: .shared))
        }
        home.onInbox = { [weak self] in self?.openInbox() }
        home.onFilter = { [weak self] url, name in
            self?.open(url) { model in
                if let f = model.controller.canvas.filters.first(where: { $0.name == name }) {
                    model.controller.applySavedFilter(f)
                }
            }
        }
    }

    // MARK: Documents

    /// Makes a document in the library's folder and opens it. It may hold what the person sent here (a capture,
    /// shared text, the clipboard), so it's made before anything is asked, and stays in Home if the
    /// document that's here does.
    public func newDocument(
        _ model: DocumentModel, named name: String? = nil, fresh: Bool? = nil, guide: Bool = false,
        then: ((TouchDocumentModel) -> Void)? = nil
    ) {
        shown.changed()
        let root = model.orderedCanvases.first.flatMap { $0.nodes[$0.root]?.text }
        let startInEdit = fresh ?? Preferences.shared.bool("editing.startInEdit")
        landing = run {
            let doc = try await self.library.create(model, named: name ?? root ?? Loc.t("Untitled"), fresh: startInEdit)
            let opening = Opening(doc, asked: self.shown.now, then: then.map { [$0] } ?? [])
            guard await self.givesWay(to: opening, doc) else { return }
            let m = self.show(doc)
            if guide { m.controller.guideVisible = true }
            for then in opening.then { then(m) }
        }
    }

    /// Opens a document in place, or brings forward the window that already has it (D731): every
    /// way a file reaches a window comes through here. `then` runs on the document wherever it's
    /// open. The returned task ends once a document opened here is on screen, or couldn't be.
    @discardableResult
    public func open(_ url: URL, then: ((TouchDocumentModel) -> Void)? = nil) -> Task<Void, Never>? {
        switch Self.windows.ask(url, from: self) {
        case .here(sure: false):
            say(Loc.f("“%@” looks like the file already open here, so it wasn’t opened again", Self.name(url)))
            return nil
        case .here:
            // One that only has its name is another file.
            if let i = openings.firstIndex(where: { FileIdentity.compare($0.file, url, marks: $0.marks) == .same }) {
                // Asked for again: it's what the person wants here now, whatever came between.
                let o = openings.remove(at: i)
                shown.changed()
                o.asked = shown.now
                openings.append(o)
                if let then { o.then.append(then) }
            } else if let document {
                then?(document)
            }
            return nil
        case .elsewhere(let other):
            // Even with nothing to do there: if it only waits to be shown, it's what the person wants now.
            other.open(url, then: then)
            bringForward(other, showing: url)
            return nil
        case .open: break
        }
        shown.changed()
        let opening = Opening(url: url, asked: shown.now, then: then.map { [$0] } ?? [])
        openings.append(opening)
        home.downloading.insert(url)
        return run {
            defer {
                self.home.downloading.remove(url)
                self.openings.removeAll { $0 === opening }
            }
            let doc = try await self.library.open(url)
            if self.gone {
                await doc.closed()
                return
            }
            // Renamed while another window had it, and only now read (it was in iCloud): its own
            // id says so (D784).
            if let other = Self.windows.holder(of: url, marks: doc.marks, except: self) {
                await doc.closed()
                // Gone on from here meanwhile, it's no longer what the person wants there either (D784).
                if self.movedOn(since: opening) { return self.sayElsewhere(url) }
                // As that window knows it by now: it may only wait to be shown there, and another be on screen.
                let held = Self.windows.file(url, marks: doc.marks, heldBy: other) ?? url
                other.open(held)
                for then in opening.then { other.open(held, then: then) }
                self.bringForward(other, showing: url)
                return
            }
            if self.movedOn(since: opening) {
                await doc.closed()
                self.reloadHome()
                self.say(Loc.f("“%@” is ready · open it from Home", Self.name(url)))
                return
            }
            guard await self.givesWay(to: opening, doc) else { return }
            let m = self.show(doc)
            m.resumeSession()
            m.findConflictCopies(offer: true)
            for then in opening.then { then(m) }
        }
    }

    // MARK: One window per file (OPN-305, D731)

    /// Every window's files, so a file open in one isn't opened in another.
    public static let windows = OpenFiles<TouchScene>()

    /// A file on its way to this window's screen, and what to do once it's there.
    private final class Opening {
        private let url: URL
        /// Its document, once it has been read and only waits to be shown.
        var doc: TouchDocument?
        /// When it was last asked for.
        var asked: ShownDocument.Moment
        var then: [(TouchDocumentModel) -> Void]
        init(url: URL, asked: ShownDocument.Moment, then: [(TouchDocumentModel) -> Void]) {
            self.url = url
            self.asked = asked
            self.then = then
        }
        /// A document that has just been made, or joined.
        @MainActor
        convenience init(_ doc: TouchDocument, asked: ShownDocument.Moment, then: [(TouchDocumentModel) -> Void] = []) {
            self.init(url: doc.fileURL, asked: asked, then: then)
        }
        /// The file, wherever it is by now, and what tells its document from others.
        @MainActor var file: URL { doc?.fileURL ?? url }
        @MainActor var marks: Set<String> { doc?.marks ?? [] }
    }

    /// Whether the person has gone on to another map while this file was on its way, from iCloud
    /// perhaps: it doesn't replace that one, as an import doesn't (D784, OPN-373). Having only
    /// closed the map that was here isn't going on to another.
    private func movedOn(since o: Opening) -> Bool {
        !shown.isStill(o.asked) && (document != nil || openings.last !== o)
    }

    /// Activates the window that has the file; this one stays as it is and says why.
    private func bringForward(_ other: TouchScene, showing url: URL) {
        let name = Self.name(url)
        sayElsewhere(url)
        if let session = other.windowScene?.session {
            let options = UIScene.ActivationRequestOptions()
            options.requestingScene = windowScene
            UIApplication.shared.activateSceneSession(
                for: UISceneSessionActivationRequest(session: session, userActivity: nil, options: options),
                errorHandler: { @Sendable [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.say(Loc.f("“%@” is open in another window that couldn’t be brought forward", name))
                    }
                })
        }
    }

    private func sayElsewhere(_ url: URL) {
        say(Loc.f("“%@” is already open in another window", Self.name(url)))
    }

    private static func name(_ url: URL) -> String { url.deletingPathExtension().lastPathComponent }

    /// Says something the app has to tell the person, in this window.
    public func tell(_ text: String) { say(text) }

    /// A toast: the document's when one is open, Home's otherwise.
    private func say(_ text: String) {
        if let document { return document.controller.showToast(text) }
        let shown = Notice(text: text)
        notice = shown
        UIAccessibility.post(notification: .announcement, argument: text)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            if self?.notice == shown { self?.notice = nil }
        }
    }

    /// Opens a map and selects a topic (Spotlight results, widget links).
    public func open(_ url: URL, canvas: CanvasID?, node: NodeID?) {
        open(url) { m in
            let c = m.controller
            if let canvas, c.store.model.canvases[canvas] != nil, canvas != c.canvasID { c.switchCanvas(to: canvas) }
            if let node, c.canvas.nodes[node] != nil {
                c.select(node)
                c.onReveal?(node)
            }
        }
    }

    public func openInbox() {
        TouchLibrary.ensureInbox()
        open(TouchLibrary.inboxURL)
    }

    /// Quick Capture: the Inbox, then the recent maps, as targets.
    public func startCapture() {
        let inbox = TouchLibrary.inboxURL.standardizedFileURL
        let m = QuickCaptureModel(
            targets: CaptureTargets(recents: library.recents.filter { $0.standardizedFileURL != inbox }))
        m.onSave = { [weak self] text, target in self?.onCapture(text, target) }
        m.onClose = { [weak self] in self?.capture = nil }
        capture = m
    }

    /// File › Import… and files from other apps: a new document from what they read as, on its
    /// first canvas with its import report. The file is read off the main actor (OPN-350), and
    /// the window shows it, with Cancel. The person may open something else meanwhile: then the
    /// import doesn't replace that, but is saved as a map of its own, and a line says so (D784).
    @discardableResult
    public func importFile(_ url: URL) -> Task<Void, Never> { importFile(url, onlyXmind: false) }

    /// Open Xmind File…, from Home or a document (OPN-292): the picked .xmind file opens as a
    /// new document on its first canvas with its import report, as the Mac's does (OPN-56).
    @discardableResult
    public func openXmind(_ url: URL) -> Task<Void, Never> { importFile(url, onlyXmind: true) }

    private func importFile(_ url: URL, onlyXmind: Bool) -> Task<Void, Never> {
        let running = RunningImport(name: url.lastPathComponent)
        let started = shown.now
        imports.append(running)
        let task = library.importFile(
            url, onlyXmind: onlyXmind, read: { self.imports.removeAll { $0 === running } },
            progress: { [weak self] p in self?.importProgress = p }
        ) { [weak self] result in
            guard let self else { return }
            self.importProgress = nil
            switch result {
            case .success(let imported): self.landing = self.land(imported, since: started)
            case .failure(is CancellationError): break
            case .failure(let error):
                self.error = Loc.f("Couldn’t import “%@”", url.lastPathComponent) + "\n" + String(describing: error)
            }
        }
        running.task = task
        return task
    }

    /// An import's document, on screen if the window still shows what it did when the import
    /// began, looked at once the document is written. Otherwise it's only saved.
    private func land(_ imported: Imported, since started: ShownDocument.Moment) -> Task<Void, Never> {
        run {
            let doc = try await self.library.create(imported.document, named: imported.report.source, fresh: false)
            let opening = Opening(doc, asked: started)
            if !self.gone, self.shown.isStill(started), await self.mayShow(opening, doc) {
                let m = self.show(doc)
                m.controller.presentImport(imported)
                for then in opening.then { then(m) }
                return
            }
            let name = Self.name(doc.fileURL)
            await doc.closed()
            self.reloadHome()
            self.say(Loc.f("“%@” was imported and saved · open it from Home", name))
        }
    }

    /// Joins a live session from its invite (M46).
    public func join(_ link: String) {
        library.join(link) { [weak self] doc in
            guard let self else { return }
            self.run {
                let opening = Opening(doc, asked: self.shown.now)
                guard await self.givesWay(to: opening, doc) else { return }
                let m = self.show(doc)
                m.resumeSession()
                for then in opening.then { then(m) }
            }
        } failed: { [weak self] why in
            self?.error = Loc.t("Couldn’t join the live session") + "\n" + why
        }
    }

    /// Whether the document that's here may give way to another. When chats that couldn't be kept on this device
    /// would be lost with it, the person is asked first, as when they close it (D906).
    private func documentMayGo() async -> Bool {
        while let current = document {
            guard await current.mayGo() else { return false }
            // Another request, answered with this one, may have shown its document meanwhile.
            if document == nil || document === current { return true }
        }
        return true
    }

    /// Whether `o`'s document, `doc`, is to be shown now, in place of the one that's here. While the person is
    /// asked about that one, its file is this window's, also if it's renamed: another window would save it
    /// too. And they may go on to something else meanwhile, which it doesn't replace.
    private func mayShow(_ o: Opening, _ doc: TouchDocument) async -> Bool {
        o.doc = doc
        if !openings.contains(where: { $0 === o }) { openings.append(o) }
        let goes = await documentMayGo()
        // `show` ends it.
        if goes, !gone, !movedOn(since: o) { return true }
        openings.removeAll { $0 === o }
        return false
    }

    /// The same. If it isn't, it's closed, and in Home, and the window says so.
    private func givesWay(to o: Opening, _ doc: TouchDocument) async -> Bool {
        if await mayShow(o, doc) { return true }
        await doc.closed()
        reloadHome()
        if !gone { say(Loc.f("“%@” is ready · open it from Home", Self.name(doc.fileURL))) }
        return false
    }

    @discardableResult
    func show(_ doc: TouchDocument) -> TouchDocumentModel {
        shown.changed()
        document?.close()
        let m = TouchDocumentModel(document: doc)
        m.onClose = { [weak self, weak m] in
            guard let self, self.document === m else { return }
            self.document = nil
            self.shown.changed()
            self.reloadHome()
        }
        m.onImport = { [weak self] in self?.importing = true }
        m.onOpenXmind = { [weak self] in self?.openingXmind = true }
        m.onJoin = { [weak self] link in self?.join(link) }
        document = m
        openings.removeAll { $0.doc === doc }
        onDocumentOpened(m)
        return m
    }

    @discardableResult
    private func run(_ body: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        jobs += 1
        return Task { @MainActor in
            defer { jobs -= 1 }
            do {
                try await body()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: Links

    /// `opennexus://inbox`, `inbox/add` (Quick Capture), `new`, `open/<token>` (widgets),
    /// `join#<invite>` (M46), `view#<link>` (Open in OpenNexus, M47d); file URLs of
    /// documents (open in place) and of other formats (import).
    public func handle(_ url: URL, token: (String) -> URL? = { _ in nil }) {
        if url.isFileURL {
            if ["nexus", "nexusjson"].contains(url.pathExtension.lowercased()) { open(url) } else { importFile(url) }
            return
        }
        guard url.scheme == "opennexus" else {
            if url.path.hasSuffix("/join/") || url.path.hasSuffix("/join") { join(url.absoluteString) }
            return
        }
        switch url.host() {
        case "inbox": if url.path == "/add" { startCapture() } else { openInbox() }
        case "new": home.onNew(.mindmap)
        case "open": if let u = token(url.lastPathComponent) { open(u) }
        case "join": join(url.absoluteString)
        case "view": openShareLink(url.absoluteString)
        default: break
        }
    }

    /// A share link from the viewer site's Open in OpenNexus (D441): a new document from the
    /// map it carries, with its import report.
    public func openShareLink(_ link: String) {
        let center = ShareCenter.shared
        guard center.networkOn else {
            error =
                Loc.t("Opening a share link uses the network")
                + "\n"
                + Loc.t(
                    "Turn on “Use the network” and “Share links” in Settings › Privacy & Data, then open the link again."
                )
            return
        }
        openSharedMap { try await center.importLink(link) }
    }

    /// The map a link carries, once `read` has it: on screen as an import's is, or only saved if
    /// the person has opened something else meanwhile (OPN-373).
    @discardableResult
    func openSharedMap(_ read: @escaping @MainActor () async throws -> Imported) -> Task<Void, Never> {
        let started = shown.now
        return Task { @MainActor in
            do {
                let landing = self.land(try await read(), since: started)
                self.landing = landing
                await landing.value
            } catch {
                self.error = Loc.t("Couldn’t open the share link") + "\n" + String(describing: error)
            }
        }
    }
}

/// An iPad window's root: Home with Open…, Open Xmind File…, Import… and Settings, or the
/// open document.
public struct TouchSceneView: View {
    @Bindable var scene: TouchScene
    @Environment(\.horizontalSizeClass) private var sizeClass

    public init(scene: TouchScene) { self.scene = scene }

    public var body: some View {
        Group {
            if let doc = scene.document {
                TouchDocumentScreen(model: doc, library: scene.library)
                    .id(ObjectIdentifier(doc))
            } else {
                NavigationStack {
                    HomeView(model: scene.home)
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarTrailing) {
                                Button {
                                    scene.opening = true
                                } label: {
                                    Label(Loc.t("Open…"), systemImage: "folder")
                                }
                                .accessibilityIdentifier("open-document")
                                Button {
                                    scene.settings = true
                                } label: {
                                    Label(Loc.t("Settings"), systemImage: "gearshape")
                                }
                                .accessibilityIdentifier("settings")
                            }
                        }
                        .navigationTitle(Loc.t("Home"))
                        .navigationBarTitleDisplayMode(.inline)
                        // On the iPhone, under the title rather than iOS's field floating at the
                        // foot, which covers Home's last row and the shelf, and a prompt short
                        // enough for the largest text (D418).
                        .searchable(
                            text: Binding(get: { scene.home.query }, set: { scene.home.query = $0 }),
                            placement: sizeClass == .compact
                                ? .navigationBarDrawer(displayMode: .always) : .automatic,
                            prompt: sizeClass == .compact ? Loc.t("Search") : Loc.t("Search maps and nodes"))
                }
                .onAppear { scene.reloadHome() }
            }
        }
        .overlay {
            if !scene.imports.isEmpty {
                ImportsCard(scene: scene)
            } else if scene.busy {
                ProgressView().controlSize(.large)
            }
        }
        .overlay(alignment: .top) {
            VStack {
                if let n = scene.notice { ToastCard(text: n.text).id(n.id).padding(.top, 20) }
            }
            .animation(UIMotion.animation(.snappy(duration: 0.25)), value: scene.notice)
            .allowsHitTesting(false)
        }
        .background { WindowSceneReader(scene: scene).accessibilityHidden(true) }
        .focusedSceneValue(\.touchScene, scene)
        .fileImporter(
            isPresented: $scene.opening, allowedContentTypes: [TouchDocument.packageType, TouchDocument.jsonType]
        ) { result in
            if case .success(let url) = result { scene.open(url) }
        }
        .fileImporter(isPresented: $scene.importing, allowedContentTypes: TouchLibrary.importTypes) { result in
            if case .success(let url) = result { scene.importFile(url) }
        }
        .fileImporter(
            isPresented: $scene.openingXmind, allowedContentTypes: XmindSwitch.contentTypes
        ) { result in
            if case .success(let url) = result { scene.openXmind(url) }
        }
        .fullScreenCover(isPresented: $scene.settings) {
            SettingsSheet(request: .init(pane: "general"), library: scene.library) { scene.settings = false }
        }
        .sheet(isPresented: Binding(get: { scene.capture != nil }, set: { if !$0 { scene.capture = nil } })) {
            if let m = scene.capture { TouchQuickCaptureView(model: m) }
        }
        .sheet(item: $scene.importProgress) { p in
            ImageImportView(progress: p).padding(24).presentationDetents([.height(180)])
        }
        .alert(
            Loc.t("Something went wrong"),
            isPresented: Binding(get: { scene.error != nil }, set: { if !$0 { scene.error = nil } })
        ) {
            Button(Loc.t("OK"), role: .cancel) { scene.error = nil }
        } message: {
            Text(verbatim: scene.error ?? "")
        }
    }
}

/// A file being read to import, which can take as long as its Files provider does.
@MainActor
public final class RunningImport: Identifiable {
    public let name: String
    fileprivate var task: Task<Void, Never>?

    fileprivate init(name: String) { self.name = name }

    public func cancel() { task?.cancel() }
}

/// The files being read to import, each with its Cancel. The rest of the window stays in use.
private struct ImportsCard: View {
    let scene: TouchScene

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(scene.imports) { i in
                HStack(spacing: 12) {
                    ProgressView()
                    Text(verbatim: Loc.f("Importing “%@”", i.name)).lineLimit(1).truncationMode(.middle)
                    Button(Loc.t("Cancel")) { i.cancel() }
                        .buttonStyle(.bordered)
                        // In a document, Esc is the canvas's.
                        .keyboardShortcut(scene.document == nil ? KeyboardShortcut.cancelAction : nil)
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("imports")
    }
}

/// Time from the system to finish a save when the app is about to be suspended.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "close-document") { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Tells the window which of the system's scenes it's in, so another can bring it forward.
private struct WindowSceneReader: UIViewRepresentable {
    let scene: TouchScene

    func makeUIView(context: Context) -> Reader {
        let v = Reader()
        v.scene = scene
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ v: Reader, context: Context) {}

    final class Reader: UIView {
        weak var scene: TouchScene?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let s = window?.windowScene { scene?.windowScene = s }
        }
    }
}

extension FocusedValues {
    /// The window the menu bar's commands act on.
    @Entry public var touchScene: TouchScene?
}

/// The menu bar's window command (A7): Open… (⌘O). ⌘, is iPadOS's own: it opens the app's
/// page in the Settings app (D405). The canvas's commands are its `keyCommands` (D390).
public struct TouchSceneCommands: Commands {
    @FocusedValue(\.touchScene) var scene

    public init() {}

    public var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(Loc.t("Open…")) { scene?.opening = true }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(scene == nil)
        }
    }
}
#endif
