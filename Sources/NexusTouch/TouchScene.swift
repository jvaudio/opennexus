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
    public var busy: Bool { jobs > 0 }
    private var jobs = 0
    /// Home's toast.
    public private(set) var notice: Notice?

    public struct Notice: Equatable, Sendable {
        let id = UUID()
        public var text: String
    }

    /// The system's scene this window is in, once it's on screen.
    @ObservationIgnored weak var windowScene: UIWindowScene? { didSet { if windowScene != nil { placed = true } } }
    @ObservationIgnored private var placed = false
    @ObservationIgnored private var openings: [Opening] = []

    public var heldFiles: [URL] { (document.map { [$0.document.fileURL] } ?? []) + openings.map(\.url) }

    /// A closed window can't be brought forward. One not on screen yet is on its way there.
    public var isConnected: Bool {
        guard placed else { return true }
        guard let windowScene else { return false }
        return UIApplication.shared.connectedScenes.contains(windowScene)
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

    /// Makes a document in the library's folder and opens it.
    public func newDocument(
        _ model: DocumentModel, named name: String? = nil, fresh: Bool? = nil, guide: Bool = false,
        then: ((TouchDocumentModel) -> Void)? = nil
    ) {
        let root = model.orderedCanvases.first.flatMap { $0.nodes[$0.root]?.text }
        let startInEdit = fresh ?? Preferences.shared.bool("editing.startInEdit")
        run {
            let doc = try await self.library.create(model, named: name ?? root ?? Loc.t("Untitled"), fresh: startInEdit)
            let m = self.show(doc)
            if guide { m.controller.guideVisible = true }
            then?(m)
        }
    }

    /// Opens a document in place, or brings forward the window that already has it (D731): every
    /// way a file reaches a window comes through here. `then` runs on the document wherever it's
    /// open. The returned task ends once a document opened here is on screen, or couldn't be.
    @discardableResult
    public func open(_ url: URL, then: ((TouchDocumentModel) -> Void)? = nil) -> Task<Void, Never>? {
        switch Self.windows.ask(url, from: self) {
        case .here:
            if let document, FileIdentity.isSame(document.document.fileURL, url) {
                then?(document)
            } else if let then, let o = openings.first(where: { FileIdentity.isSame($0.url, url) }) {
                o.then.append(then)
            }
            return nil
        case .elsewhere(let other):
            if let then { other.open(url, then: then) }
            bringForward(other, showing: url)
            return nil
        case .open: break
        }
        let opening = Opening(url: url, then: then.map { [$0] } ?? [])
        openings.append(opening)
        home.downloading.insert(url)
        return run {
            defer {
                self.home.downloading.remove(url)
                self.openings.removeAll { $0 === opening }
            }
            let doc = try await self.library.open(url)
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
        let url: URL
        var then: [(TouchDocumentModel) -> Void]
        init(url: URL, then: [(TouchDocumentModel) -> Void]) {
            self.url = url
            self.then = then
        }
    }

    /// Activates the window that has the file; this one stays as it is and says why.
    private func bringForward(_ other: TouchScene, showing url: URL) {
        if let session = other.windowScene?.session {
            let options = UIScene.ActivationRequestOptions()
            options.requestingScene = windowScene
            UIApplication.shared.activateSceneSession(
                for: UISceneSessionActivationRequest(session: session, userActivity: nil, options: options),
                errorHandler: nil)
        }
        say(Loc.f("“%@” is already open in another window", url.deletingPathExtension().lastPathComponent))
    }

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
    /// first canvas with its import report. The window shows it's busy while the file is read,
    /// which happens off the main actor (OPN-350).
    @discardableResult
    public func importFile(_ url: URL) -> Task<Void, Never> { importFile(url, onlyXmind: false) }

    /// Open Xmind File…, from Home or a document (OPN-292): the picked .xmind file opens as a
    /// new document on its first canvas with its import report, as the Mac's does (OPN-56).
    @discardableResult
    public func openXmind(_ url: URL) -> Task<Void, Never> { importFile(url, onlyXmind: true) }

    private func importFile(_ url: URL, onlyXmind: Bool) -> Task<Void, Never> {
        jobs += 1
        return library.importFile(
            url, onlyXmind: onlyXmind, read: { self.jobs -= 1 },
            progress: { [weak self] p in self?.importProgress = p }
        ) { [weak self] result in
            guard let self else { return }
            self.importProgress = nil
            switch result {
            case .success(let imported):
                self.newDocument(imported.document, named: imported.report.source, fresh: false) { m in
                    m.controller.presentImport(imported)
                }
            case .failure(let error):
                self.error = Loc.f("Couldn’t import “%@”", url.lastPathComponent) + "\n" + String(describing: error)
            }
        }
    }

    /// Joins a live session from its invite (M46).
    public func join(_ link: String) {
        library.join(link) { [weak self] doc in
            guard let self else { return }
            self.show(doc).resumeSession()
        } failed: { [weak self] why in
            self?.error = Loc.t("Couldn’t join the live session") + "\n" + why
        }
    }

    @discardableResult
    func show(_ doc: TouchDocument) -> TouchDocumentModel {
        document?.close()
        let m = TouchDocumentModel(document: doc)
        m.onClose = { [weak self, weak m] in
            guard let self, self.document === m else { return }
            self.document = nil
            self.reloadHome()
        }
        m.onImport = { [weak self] in self?.importing = true }
        m.onOpenXmind = { [weak self] in self?.openingXmind = true }
        m.onJoin = { [weak self] link in self?.join(link) }
        document = m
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
        Task { @MainActor in
            do {
                let imported = try await center.importLink(link)
                self.newDocument(imported.document, named: imported.report.source, fresh: false) { m in
                    if let first = imported.document.canvasOrder.first { m.controller.switchCanvas(to: first) }
                    m.controller.showImportReport(imported.report)
                }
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
            if scene.busy { ProgressView().controlSize(.large) }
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
