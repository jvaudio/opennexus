import AppKit
import NexusCanvas
import NexusCore
import NexusKeys
import NexusScene
import NexusTheme
import Quartz
import SwiftUI
import UniformTypeIdentifiers

/// The document window (P0 / S3): unified toolbar, canvas tabs, and the canvas.
final class DocumentWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, RegistryCommandTarget,
    NSMenuItemValidation
{
    let document_: NexusDocument
    let controller: CanvasController
    let host: CanvasHostView

    let panel: NSHostingView<FormatPanel>
    private var panelDivider: NSView?
    private var canvasConstraints: (alone: NSLayoutConstraint, withPanel: NSLayoutConstraint)?
    /// Outline (⌘2) and Split (⌘3), M5.
    let outline: OutlineView
    private var modeConstraints: [CanvasViewMode: [NSLayoutConstraint]] = [:]
    var tabsView: NSView?
    private var tabsHeight: NSLayoutConstraint?
    private var presenterWindow: NSWindow?
    /// The question for the document's password, while it's up.
    weak var unlockSheet: NSWindow?
    /// The question for the password that its file was given elsewhere, while the document is open.
    weak var filePasswordSheet: NSWindow?
    private var chromeBeforeImmersion: (panel: Bool, fullScreen: Bool, mode: CanvasViewMode)?

    init(document: NexusDocument) {
        document_ = document
        controller = CanvasController(store: document.store)
        host = CanvasHostView(controller: controller)
        panel = NSHostingView(rootView: FormatPanel(controller: controller))
        panel.setAccessibilityLabel(Loc.t("Format panel"))
        outline = OutlineView(controller: controller)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .unifiedTitleAndToolbar],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 720, height: 480)
        window.toolbarStyle = .unified
        window.tabbingMode = Preferences.shared.string("general.openIn") == "windows" ? .disallowed : .preferred
        window.setFrameAutosaveName("OpenNexusDocument")
        super.init(window: window)
        window.delegate = self
        wireDiagramHooks()

        let tabs = NSHostingView(rootView: CanvasTabsView(store: document.store, controller: controller))
        tabs.setAccessibilityLabel(Loc.t("Canvas tabs"))
        tabs.translatesAutoresizingMaskIntoConstraints = false
        host.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(tabs)
        content.addSubview(host)
        outline.translatesAutoresizingMaskIntoConstraints = false
        outline.isHidden = true
        content.addSubview(outline)
        tabsView = tabs
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.isHidden = !UserDefaults.standard.bool(forKey: "formatPanelVisible")
        content.addSubview(panel)
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(divider)
        panelDivider = divider
        divider.isHidden = panel.isHidden
        let canvasTrailing = host.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        let canvasToPanel = host.trailingAnchor.constraint(equalTo: divider.leadingAnchor)
        canvasConstraints = (canvasTrailing, canvasToPanel)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            host.topAnchor.constraint(equalTo: tabs.bottomAnchor),
            host.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            outline.topAnchor.constraint(equalTo: tabs.bottomAnchor),
            outline.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            outline.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.topAnchor.constraint(equalTo: tabs.bottomAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.trailingAnchor.constraint(equalTo: panel.leadingAnchor),
            panel.topAnchor.constraint(equalTo: tabs.bottomAnchor),
            panel.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            panel.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            panel.widthAnchor.constraint(equalToConstant: 330),
        ])
        (panel.isHidden ? canvasTrailing : canvasToPanel).isActive = true
        let th = tabs.heightAnchor.constraint(equalToConstant: 34)
        th.isActive = true
        tabsHeight = th
        modeConstraints = [
            .canvas: [
                host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                outline.widthAnchor.constraint(equalToConstant: 0),
            ],
            .outline: [
                host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                outline.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            ],
            .split: [
                outline.widthAnchor.constraint(equalTo: content.widthAnchor, multiplier: 0.39),
                host.leadingAnchor.constraint(equalTo: outline.trailingAnchor, constant: 1),
            ],
        ]
        NSLayoutConstraint.activate(modeConstraints[.canvas]!)
        window.contentView = content
        // What AI says while the Outline or the Gantt is there instead of the canvas.
        AIMessagesHost.install(for: controller, over: content)
        // Over the canvas, the Outline and the panel alike, so it's seen in every view (OPN-171).
        AIConsentHost.install(for: controller, over: content)

        let toolbar = NSToolbar(identifier: "DocumentToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.viewSwitcher]
        window.toolbar = toolbar

        document.store.addObserver(self) { [weak self] _ in self?.updateSubtitle() }
        updateSubtitle()
        applyWindowPreferences()
        // Settings › Editing › Default zoom.
        if let z = controller.defaultZoom, document.isFreshBlank || document.fileURL == nil {
            DispatchQueue.main.async { [weak self] in self?.host.canvasView.setZoom(z) }
        }
        window.center()
        window.makeFirstResponder(host.canvasView)

        if document.isFreshBlank {
            DispatchQueue.main.async { [controller] in
                controller.beginEditing(replacingWith: "")
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        displayName.hasSuffix(".nexus") ? displayName : displayName + ".nexus"
    }

    /// Where the file is and whether it's saved, as artboard 17's "iCloud Drive · edited";
    /// a new document that has never been saved counts its topics instead.
    func updateSubtitle(edited: Bool? = nil) {
        guard let url = document_.fileURL else {
            window?.subtitle = Loc.n("%lld topic", "%lld topics", controller.canvas.nodes.count)
            return
        }
        let folder = HomeView.prettyPath(url.deletingLastPathComponent())
        let where_ = folder.hasSuffix(" › ") ? String(folder.dropLast(3)) : folder
        window?.subtitle =
            (edited ?? document_.isDocumentEdited) ? Loc.f("%@ · edited", where_) : Loc.f("%@ · saved", where_)
    }

    override func setDocumentEdited(_ dirtyFlag: Bool) {
        super.setDocumentEdited(dirtyFlag)
        updateSubtitle(edited: dirtyFlag)
    }

    // MARK: Commands handled at window level

    /// Canvas ⌘1, Outline ⌘2, Split ⌘3, Gantt ⌘4: selection is shared, so the views stay linked.
    func applyViewMode(_ mode: CanvasViewMode) {
        for (_, cs) in modeConstraints { NSLayoutConstraint.deactivate(cs) }
        NSLayoutConstraint.activate(modeConstraints[mode == .gantt ? .canvas : mode] ?? [])
        outline.isHidden = mode == .canvas || mode == .gantt
        host.isHidden = mode == .outline
        host.showGantt(mode == .gantt)
        window?.subtitle =
            mode == .split
            ? Loc.t("Split view")
            : mode == .outline ? Loc.t("Outline") : mode == .gantt ? Loc.t("Gantt") : window?.subtitle ?? ""
        if mode == .canvas { updateSubtitle() }
        (window?.toolbar?.items.first { $0.itemIdentifier == .viewSwitcher } as? NSToolbarItemGroup)?.selectedIndex =
            Self.viewModes.firstIndex(of: mode) ?? 0
        window?.layoutIfNeeded()
        switch mode {
        case .canvas: window?.makeFirstResponder(host.canvasView)
        case .gantt: host.ganttView.focus()
        default: outline.focus()
        }
    }

    static let viewModes: [CanvasViewMode] = [.canvas, .outline, .split, .gantt]

    @objc func switchViewMode(_ sender: NSToolbarItemGroup) {
        controller.viewMode = Self.viewModes[max(0, min(Self.viewModes.count - 1, sender.selectedIndex))]
    }

    /// ZEN and Present hide every toolbar and panel (and go full screen).
    func setImmersive(_ on: Bool) {
        guard let window else { return }
        if on {
            if chromeBeforeImmersion == nil {
                chromeBeforeImmersion = (!panel.isHidden, window.styleMask.contains(.fullScreen), controller.viewMode)
            }
            if !panel.isHidden { toggleFormatPanel() }
            if controller.viewMode != .canvas { controller.viewMode = .canvas }
            window.toolbar?.isVisible = false
            tabsHeight?.constant = 0
            tabsView?.isHidden = true
            if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        } else if let before = chromeBeforeImmersion {
            chromeBeforeImmersion = nil
            window.toolbar?.isVisible = true
            tabsHeight?.constant = 34
            tabsView?.isHidden = false
            if before.panel && panel.isHidden { toggleFormatPanel() }
            if !before.fullScreen && window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            controller.viewMode = before.mode
        }
        window.makeFirstResponder(host.canvasView)
    }

    /// Presenter view: on a second display when there is one.
    func showPresenter(_ on: Bool, force: Bool = false) {
        if !on {
            presenterWindow?.orderOut(nil)
            presenterWindow = nil
            return
        }
        guard presenterWindow == nil, force || NSScreen.screens.count > 1,
            let other = NSScreen.screens.first(where: { $0 != window?.screen }) ?? NSScreen.main
        else { return }
        let w = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 520), styleMask: [.titled, .resizable],
            backing: .buffered, defer: false)
        w.title = Loc.t("Presenter View")
        w.contentView = NSHostingView(rootView: PresenterView(controller: controller))
        w.setFrameOrigin(CGPoint(x: other.visibleFrame.midX - 360, y: other.visibleFrame.midY - 260))
        w.level = force ? .floating : .normal
        w.orderFront(nil)
        presenterWindow = w
        // On its own display it fills the screen (M42); asked for on one display, it floats.
        if other != window?.screen, NSScreen.screens.count > 1 {
            w.collectionBehavior.insert(.fullScreenPrimary)
            w.setFrame(other.frame, display: true)
            w.toggleFullScreen(nil)
        }
    }

    /// Export: PDF · PowerPoint · Keynote · Video (artboard 32).
    func exportSlides(_ format: String) {
        guard let window else { return }
        let panel = NSSavePanel()
        let base = controller.canvas.title.isEmpty ? Loc.t("Slides") : controller.canvas.title
        switch format {
        case "PDF":
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "\(base).pdf"
        case "Video":
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = "\(base).mp4"
        default:
            panel.allowedContentTypes = [UTType(filenameExtension: "pptx") ?? .data]
            panel.nameFieldStringValue = "\(base).pptx"
        }
        let model = document_.store.model
        let canvasID = controller.canvasID
        let titles = controller.slides.filter { !$0.skipped }.map(\.title)
        let notes = controller.slides.filter { !$0.skipped }.map(\.note)
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                let images = SlideExporter.renderSlides(model, canvas: canvasID)
                switch format {
                case "PDF": try? SlideExporter.pdf(images).write(to: url, options: .atomic)
                case "Video":
                    Task { @MainActor in
                        do {
                            try await SlideExporter.video(images, to: url)
                            self?.controller.showToast(Loc.t("Video exported"))
                        } catch {
                            self?.controller.showToast(Loc.f("Video export failed: %@", error.localizedDescription))
                        }
                    }
                    return
                default: try? SlideExporter.pptx(images, titles: titles, notes: notes).write(to: url, options: .atomic)
                }
                self?.controller.showToast(Loc.n("Exported %lld slide", "Exported %lld slides", images.count))
            }
        }
    }

    /// DFD drill-down inserts its level canvas undoably; CSV exports go through a save panel.
    private func wireDiagramHooks() {
        controller.onViewMode = { [weak self] m in self?.applyViewMode(m) }
        controller.onOpenAISettings = { AppPreferences.shared.showSettings(pane: "ai") }
        // AI requests go where Settings › AI says (D736).
        document_.store.ai.follow(.shared) { .shared }
        controller.onRebind = { AppPreferences.shared.showSettings(pane: "shortcuts", record: $0) }
        controller.onOpenSettings = { AppPreferences.shared.showSettings(pane: $0) }
        controller.documentPath = document_.fileURL?.path
        // Live co-editing (M46).
        controller.documentIDProvider = { [weak self] in self?.document_.documentID ?? UUID().uuidString }
        controller.onJoinSession = { CollabJoin.join($0) }
        controller.onCollabAttached = { [weak self] s in self?.document_.attachSession(s) }
        controller.onCollabEnded = { [weak self] in self?.document_.undoManager?.removeAllActions() }
        controller.externalCommands.insert(.inspector)
        controller.onZen = { [weak self] on in self?.setImmersive(on) }
        host.onPresentChange = { [weak self] on in
            self?.setImmersive(on)
            self?.showPresenter(on)
        }
        controller.onExportSlides = { [weak self] f in self?.exportSlides(f) }
        controller.onTogglePresenter = { [weak self] in
            guard let self else { return }
            self.showPresenter(self.presenterWindow == nil, force: true)
        }
        controller.externalCommands = Self.windowCommands
        controller.onExternalCommand = { [weak self] id in self?.runWindowCommand(id) }
        wireFileHooks()
        controller.onSaveText = { [weak self] name, text in
            guard let window = self?.window else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            panel.allowedContentTypes = [.commaSeparatedText]
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url else { return }
                try? text.data(using: .utf8)?.write(to: url, options: .atomic)
            }
        }
    }

    @objc func performRegistryCommand(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String else { return }
        let id = CommandID(rawValue: raw)
        // The document's AI lock, from the menu bar while focus is outside the canvas (the AI
        // panel's text field): the document's, whatever has focus.
        if id == .aiLocalOnly {
            _ = controller.perform(id)
            return
        }
        runWindowCommand(id)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(performRegistryCommand(_:)), let raw = item.representedObject as? String {
            let id = CommandID(rawValue: raw)
            if id == .aiLocalOnly {
                item.state = controller.aiLocalOnly ? .on : .off
                return controller.canPerform(id)
            }
            if id == .inspector {
                item.state = panel.isHidden ? .off : .on
                // ⌘I is Italic while editing text; the menu item steps aside.
                return controller.mode != .edit
            }
            if id == .pasteCanvas { return controller.canPasteCanvas }
            if id == .setPassword {
                item.title = document_.cryptoKey == nil ? Loc.t("Set Password…") : Loc.t("Change Password…")
                // A read-only document's password can't change (OPN-297).
                if document_.store.passwordRefusal != nil { return false }
            }
            return Self.windowCommands.contains(id)
        }
        return true
    }

    /// ⌘I: the Format panel slides in on the right only when asked (calm chrome).
    /// Closes the open navigation tab, or reopens the last one (`lastNavTab`).
    @objc func toggleNavigation() {
        _ = controller.perform(.navigationTab(controller.navTab ?? controller.lastNavTab))
    }

    // The window controls the Quick Look panel for attachments, whichever view has focus.
    // AppKit calls these on the main thread; the overridden declarations are nonisolated.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { AttachmentPreview.shared.hasItem }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { AttachmentPreview.shared.begin(panel) }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { AttachmentPreview.shared.end(panel) }
    }

    @objc func toggleFormatPanel() {
        let show = panel.isHidden
        panel.isHidden = !show
        panelDivider?.isHidden = !show
        canvasConstraints?.alone.isActive = !show
        canvasConstraints?.withPanel.isActive = show
        UserDefaults.standard.set(show, forKey: "formatPanelVisible")
        window?.makeFirstResponder(host.canvasView)
    }

    /// ⌘T, the tab bar's + and New Canvas (M40): the starter picker, unless Settings ›
    /// Editing turns it off or ⌥ is held, which use the starter picked last.
    func addCanvas() {
        if NSEvent.modifierFlags.contains(.option) || !Preferences.shared.bool("editing.starterPicker") {
            controller.addCanvas(from: StarterLibrary.lastUsed(prefs: .shared))
            return
        }
        guard let window, window.attachedSheet == nil else { return }
        let gallery = StarterGallery(purpose: .canvas)
        gallery.readURL = ShareCenter.shared.networkOn ? { try await ShareCenter.shared.readStarter($0) } : nil
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: StarterGalleryView(model: gallery)))
        sheet.title = Loc.t("New Canvas")
        gallery.onCancel = { [weak window, weak sheet] in
            if let sheet { window?.endSheet(sheet) }
        }
        gallery.onChoose = { [weak self, weak window, weak sheet] starter in
            if let sheet { window?.endSheet(sheet) }
            self?.controller.addCanvas(from: starter)
            if StarterGallery.startsWithGuide(starter, prefs: .shared) { self?.controller.guideVisible = true }
            if let v = self?.host.canvasView { window?.makeFirstResponder(v) }
        }
        window.beginSheet(sheet)
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .navigator, .flexibleSpace, .viewSwitcher, .flexibleSpace, .collab, .diagramType, .theme, .aiStatus, .share,
            .inspector,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch id {
        case .viewSwitcher:
            let group = NSToolbarItemGroup(
                itemIdentifier: id, titles: [Loc.t("Canvas"), Loc.t("Outline"), Loc.t("Split"), Loc.t("Gantt")],
                selectionMode: .selectOne,
                labels: [Loc.t("Canvas"), Loc.t("Outline"), Loc.t("Split"), Loc.t("Gantt")], target: nil, action: nil)
            group.selectedIndex = 0
            group.target = self
            group.action = #selector(switchViewMode(_:))
            return group
        case .diagramType:
            return hosted(id, label: Loc.t("Diagram type"), DiagramTypeButton(controller: controller))
        case .theme:
            return hosted(id, label: Loc.t("Theme"), ThemeButton(controller: controller))
        case .aiStatus:
            return hosted(id, label: "AI", AIStatusChip(controller: controller))
        case .collab:
            return hosted(id, label: Loc.t("Live session"), CollabToolbarView(controller: controller))
        case .inspector:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = Loc.t("Format")
            item.toolTip = Loc.t("Format panel (⌘I)")
            item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: Loc.t("Format panel"))
            item.target = self
            item.action = #selector(toggleFormatPanel)
            return item
        case .navigator:
            // The leading sidebar button of artboard 17: the navigation panel (search,
            // outline, notes, tags, to-dos), opened on the tab used last.
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = Loc.t("Navigation")
            item.toolTip = Loc.t("Navigation panel (⌃⌘1–5)")
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: Loc.t("Navigation panel"))
            item.target = self
            item.action = #selector(toggleNavigation)
            return item
        case .share:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            item.label = Loc.t("Share")
            item.delegate = self
            return item
        default:
            return nil
        }
    }

    private func hosted(_ id: NSToolbarItem.Identifier, label: String, _ view: some View) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.view = NSHostingView(rootView: view)
        return item
    }
}

extension NSToolbarItem.Identifier {
    static let viewSwitcher = Self("viewSwitcher")
    static let diagramType = Self("diagramType")
    static let theme = Self("theme")
    static let collab = Self("collab")
    static let aiStatus = Self("aiStatus")
    static let share = Self("share")
    static let inspector = Self("inspector")
    static let navigator = Self("navigator")
}

// MARK: Toolbar content

/// "Mind Map ⌥⌘T". M1 switches between the hierarchical structures; M4 adds the
/// converter with live previews.
struct DiagramTypeButton: View {
    var controller: CanvasController

    var body: some View {
        Button {
            controller.openConvert()
        } label: {
            HStack(spacing: 8) {
                Text(Loc.t(controller.canvas.type.displayName))
                // A keycap, as on artboard 17.
                Text("⌥⌘T").font(.chrome(11, design: .monospaced)).foregroundStyle(.secondary)
                    .padding(.horizontal, 5).frame(height: 18)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
            }
        }
        .fixedSize()
        .help("Convert diagram type (⌥⌘T)")
    }
}

struct ThemeButton: View {
    var controller: CanvasController

    var body: some View {
        Menu(controller.theme.name) {
            ForEach(Theme.builtIn) { t in
                Button(t.name) { controller.setTheme(t.id) }
            }
            let custom = controller.library.themes
            if !custom.isEmpty {
                Divider()
                ForEach(custom) { t in Button(t.name) { controller.setTheme(t.id) } }
            }
        }
        .fixedSize()
    }
}

/// "Apple on-device · ready": which model answers AI requests, in Aurora while it's Apple's own.
struct AIStatusChip: View {
    var controller: CanvasController
    /// Aurora ink, light and dark designed together.
    static let ink = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.56, green: 0.91, blue: 0.88, alpha: 1)
            : NSColor(srgbRed: 0.04, green: 0.43, blue: 0.42, alpha: 1)
    }

    var body: some View {
        let a = controller.aiAvailability
        let own = controller.aiIsOnDevice
        Button {
            if a.canRun { controller.toggleAIPanel() } else { controller.requestGhosts() }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(!a.canRun ? Color.secondary : own ? Tokens.Signal.auroraLight.swiftUIColor : .orange)
                    .frame(width: 7, height: 7)
                Text(controller.aiChip)
                    .foregroundStyle(!a.canRun ? Color.secondary : own ? Color(nsColor: Self.ink) : .primary)
            }
        }
        .buttonStyle(.plain)
        .opacity(Preferences.shared.bool(AISettingsKeys.statusChip) ? 1 : 0)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background((own ? Tokens.Signal.auroraLight.swiftUIColor : .orange).opacity(0.1), in: Capsule())
        .accessibilityLabel(Loc.f("AI: %@. %@.", controller.aiChip, controller.aiLeaves))
    }
}

extension RGBA {
    var swiftUIColor: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
}

/// Canvases as tabs along the top (Xmind sheets).
struct CanvasTabsView: View {
    var store: DocumentStore
    var controller: CanvasController

    var body: some View {
        let _ = store.revision
        HStack(spacing: 4) {
            ForEach(store.model.orderedCanvases, id: \.id) { c in
                let on = c.id == controller.canvasID
                Button {
                    controller.switchCanvas(to: c.id)
                } label: {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(color(for: c.type)).frame(width: 9, height: 9)
                        Text(c.title.isEmpty ? (c.nodes[c.root]?.text ?? Loc.t("Untitled")) : c.title)
                            .font(.chrome(13, weight: on ? .semibold : .regular))
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(on ? AnyShapeStyle(.background) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .contextMenu { CanvasTabMenu(controller: controller, target: c.id) }
                .overlay(alignment: .trailing) {
                    if on {
                        Menu {
                            CanvasTabMenu(controller: controller, target: c.id)
                        } label: {
                            Image(systemName: "chevron.down").font(.chrome(9, weight: .semibold))
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .offset(x: 14)
                        .accessibilityLabel("Canvas menu")
                    }
                }
                .padding(.trailing, on ? 14 : 0)
            }
            Button {
                NSApp.sendAction(
                    #selector(DocumentWindowController.performRegistryCommand(_:)), to: nil,
                    from: Self.newCanvasItem)
            } label: {
                Image(systemName: "plus").frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .help("New Canvas (⌘T) · ⌥-click repeats the last starter")
            .accessibilityLabel("New Canvas")
            Spacer()
        }
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity)
        .background(.bar)
    }

    static let newCanvasItem: NSMenuItem = {
        let item = NSMenuItem()
        item.representedObject = CommandID.newCanvas.rawValue
        return item
    }()

    /// The tab's square: the type's colour, as on Home (D287).
    func color(for type: DiagramType) -> Color { RGBA(hex: DiagramDescriptor[type].tint).swiftUIColor }
}

// MARK: Share (the toolbar button)

/// The document file, plus Share Link… (M44) for a link anyone can open in a browser.
extension DocumentWindowController: NSSharingServicePickerToolbarItemDelegate {
    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        document_.fileURL.map { [$0] } ?? [document_.displayName as Any]
    }

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker, sharingServicesForItems items: [Any],
        proposedSharingServices proposedServices: [NSSharingService]
    ) -> [NSSharingService] {
        let link = NSSharingService(
            title: Loc.t("Share Link…"),
            image: NSImage(systemSymbolName: "link", accessibilityDescription: nil) ?? NSImage(),
            alternateImage: nil
        ) { [weak self] in
            MainActor.assumeIsolated { self?.controller.openShareLink() }
        }
        let collab = NSSharingService(
            title: Loc.t("Collaborate…"),
            image: NSImage(systemSymbolName: "person.2", accessibilityDescription: nil) ?? NSImage(),
            alternateImage: nil
        ) { [weak self] in
            MainActor.assumeIsolated { self?.controller.openCollaborate() }
        }
        return [link, collab] + proposedServices
    }

    /// After a save: the file's path for this document's links, and "Update when I save"
    /// (at once for ⌘S, 30 seconds after the last autosave).
    func documentSaved(to url: URL, _ op: NSDocument.SaveOperationType) {
        guard op == .saveOperation || op == .saveAsOperation || op == .autosaveInPlaceOperation else { return }
        controller.documentPath = url.path
        controller.republishShareLinks(after: op == .autosaveInPlaceOperation ? .seconds(30) : .zero)
    }
}
