import AppKit
import NexusCanvas
import NexusCore
import NexusFormat
import NexusInterchange
import NexusKeys
import NexusScene
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Files, import and export in the document window (M7): save and open panels, printing,
/// the Map Shot folder, passwords, recovery snapshots and the canvas tab menu.
extension DocumentWindowController {
    /// Commands the window (not the canvas) runs.
    static let windowCommands: Set<CommandID> = [
        .newCanvas, .inspector, .importFile, .setPassword, .recoverySnapshots, .renameCanvas, .moveCanvasToWindow,
        .duplicateCanvas, .deleteCanvas, .copyCanvas, .pasteCanvas, .saveCanvasAsDocument, .mergeDocuments,
        .printDocument, .export, .exportHTML, .shareLink, .manageShareLinks, .mapShot, .splitByBranch, .nextPanel,
        .previousPanel, .syncHistory, .resolveConflicts, .mergeConflictCopies, .collaborate, .joinSession,
        .saveCanvasAsStarter, .installStarter, .openXmind,
    ]

    func runWindowCommand(_ id: CommandID) {
        switch id {
        case .newCanvas: addCanvas()
        case .inspector: toggleFormatPanel()
        case .importFile: (NSApp.delegate as? AppDelegate)?.importDocument(nil)
        case .openXmind: (NSApp.delegate as? AppDelegate)?.openXmindFile(nil)
        case .setPassword:
            guard !document_.isSingleFile else { return refusePassword() }
            // A read-only document's password can't change (OPN-297): said before the sheet.
            if let why = document_.store.passwordRefusal { return controller.showToast(why) }
            controller.documentEncrypted = document_.cryptoKey != nil
            controller.passwordSheet = true
        case .recoverySnapshots: controller.snapshots = document_.snapshots
        case .renameCanvas: renameCanvas()
        case .moveCanvasToWindow: openCanvasInNewWindow()
        case .duplicateCanvas: controller.duplicateCanvas()
        case .deleteCanvas: confirmDeleteCanvas()
        case .copyCanvas: controller.copyCanvas()
        case .pasteCanvas: controller.pasteCanvas()
        case .saveCanvasAsDocument: controller.saveCanvasAsDocument()
        case .saveCanvasAsStarter: saveCanvasAsStarter()
        case .installStarter: StarterInstaller.choose()
        case .mergeDocuments: controller.openMerge()
        case .printDocument: controller.openPrint()
        case .export: controller.openExport()
        case .exportHTML: controller.openExport(.html)
        case .shareLink: controller.openShareLink()
        case .manageShareLinks: controller.manageLinks = true
        case .syncHistory: controller.openSyncHistory()
        case .resolveConflicts: controller.openResolveConflicts()
        case .mergeConflictCopies: findConflictCopies(offer: false)
        case .collaborate: controller.openCollaborate()
        case .joinSession: controller.openJoinSession()
        case .mapShot: controller.openMapShot()
        case .splitByBranch: controller.splitByBranch()
        case .nextPanel: moveFocus(forward: true)
        case .previousPanel: moveFocus(forward: false)
        default: break
        }
        if let w = window, w.firstResponder !== host.canvasView, controller.passwordSheet == false,
            controller.exportState == nil, controller.shareState == nil, controller.shareNotice == nil,
            !controller.manageLinks, controller.resolveState == nil, controller.syncHistory == nil,
            controller.conflictCopies.isEmpty, controller.collabSheet == nil, controller.joinSheet == nil,
            controller.collabNotice == nil, controller.store.passwordGone == nil, controller.keptTexts.isEmpty,
            !controller.asksAboutCapture
        {
            w.makeFirstResponder(host.canvasView)
        }
    }

    /// Settings that shape the window (General › Open documents in, Appearance › Toolbar
    /// and Liquid Glass, AI › status chip). Called at open and whenever they change.
    func applyWindowPreferences() {
        let prefs = Preferences.shared
        window?.toolbar?.displayMode = prefs.string("appearance.toolbar") == "iconsText" ? .iconAndLabel : .iconOnly
        window?.tabbingMode = prefs.string("general.openIn") == "windows" ? .disallowed : .preferred
        let glass = ChromeSurface.glass(
            prefs, systemReduces: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        window?.titlebarAppearsTransparent = !glass ? false : window?.titlebarAppearsTransparent ?? false
        tabsView?.layer?.backgroundColor = glass ? nil : NSColor.windowBackgroundColor.cgColor
        tabsView?.wantsLayer = true
    }

    /// A window's typed text is its own: another window may keep the document open (D882).
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        document_.keepTypedText()
        return true
    }

    /// "Use last skeleton, node style and colour theme" remembers the look of the
    /// document you close.
    func windowWillClose(_ notification: Notification) {
        controller.rememberLook()
    }

    /// A window coming forward looks for changes from other Macs (M45).
    func windowDidBecomeKey(_ notification: Notification) {
        SyncCenter.shared.windowBecameKey(document_.fileURL)
    }

    /// Copies other apps' sync left beside this document (M45). At open they're offered;
    /// File › Merge Conflicting Copies… merges them at once.
    func findConflictCopies(offer: Bool) {
        let copies = document_.fileURL.map { ConflictCopies.find(for: $0) } ?? []
        guard !copies.isEmpty else {
            if !offer { controller.showToast(Loc.t("No conflicting copies of this document")) }
            return
        }
        // Remembered copies are read and hashed off the main actor first (OPN-338).
        Task { [controller] in
            await controller.offerConflictCopies(copies)
            if !offer { controller.mergeConflictCopies() }
        }
    }

    func wireFileHooks() {
        // Set Node Type… (M41) opens the Format panel; it never closes it.
        controller.onShowFormatPanel = { [weak self] in
            if self?.panel.isHidden == true { self?.toggleFormatPanel() }
        }
        controller.onSaveFile = { [weak self] data, name in self?.save(data, suggested: name) }
        controller.onSaveFolder = { [weak self] files in self?.saveFolder(files) }
        controller.onSaveMapShot = { [weak self] data, name in self?.saveMapShot(data, name: name) }
        controller.onPrintPDF = { [weak self] data, name in self?.printPDF(data, name: name) }
        controller.onSaveDocument = { [weak self] doc, name in self?.saveDocument(doc, name: name) }
        controller.onChooseMergeFiles = { [weak self] in self?.chooseMergeFiles() }
        controller.onSetPassword = { [weak self] pw, hint, remember in
            guard let self else { return }
            // First, so a line about snapshots that couldn't follow takes its place, or the refusal.
            self.controller.showToast(Loc.t("Encrypted · recovery snapshots use the same key"))
            guard self.document_.setPassword(pw, hint: hint, remember: remember) else {
                return self.controller.showToast(
                    self.document_.store.passwordRefusal ?? SessionFile.noPasswordForSingleFile)
            }
        }
        controller.onRemovePassword = { [weak self] in
            guard let self else { return }
            guard self.document_.removePassword() else {
                return self.controller.showToast(self.document_.store.passwordRefusal ?? "")
            }
            self.controller.showToast(Loc.t("Password removed"))
        }
        controller.onConflictCopiesMerged = { [weak self] copies in
            guard let self, let url = self.document_.fileURL else { return }
            self.controller.finishConflictCopies(copies, of: url)
        }
        controller.onRestoreSnapshot = { [weak self] s in
            guard let self else { return }
            self.document_.restore(s, controller: self.controller)
        }
        if document_.lockedFiles != nil {
            DispatchQueue.main.async { [weak self] in self?.promptUnlock() }
        }
    }

    // MARK: Panels

    func save(_ data: Data, suggested name: String) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let t = UTType(filenameExtension: (name as NSString).pathExtension) { panel.allowedContentTypes = [t] }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                do {
                    try data.write(to: url, options: .atomic)
                    self?.controller.showToast(Loc.f("Exported %@", url.lastPathComponent))
                } catch {
                    self?.controller.showToast(
                        Loc.f("Couldn’t write %@: %@", url.lastPathComponent, error.localizedDescription))
                }
            }
        }
    }

    func saveFolder(_ files: [(String, Data)]) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = Loc.n("Export %lld File", "Export %lld Files", files.count)
        panel.message = Loc.t("One PNG per main branch, named after it.")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let dir = panel.url else { return }
            MainActor.assumeIsolated {
                for (name, data) in files { try? data.write(to: dir.appending(path: name), options: .atomic) }
                self?.controller.showToast(
                    Loc.n("Exported %lld branch image", "Exported %lld branch images", files.count))
            }
        }
    }

    func saveDocument(_ doc: DocumentModel, name: String) {
        guard let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name + ".nexus"
        panel.allowedContentTypes = [UTType(exportedAs: "com.opennexus.document")]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                do {
                    try NexusPackage.write(doc, to: url)
                    self?.controller.showToast(Loc.f("Saved %@", url.lastPathComponent))
                } catch {
                    self?.controller.showToast(Loc.f("Couldn’t save: %@", error.localizedDescription))
                }
            }
        }
    }

    func chooseMergeFiles() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowedContentTypes = Self.importTypes
        panel.message = Loc.t("Choose .nexus, .xmind, OPML, Markdown or other maps to merge.")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK else { return }
            MainActor.assumeIsolated {
                for url in panel.urls { self?.controller.addMergeSource(url) }
            }
        }
    }

    static var importTypes: [UTType] {
        InterchangeFormat.importable.flatMap(\.extensions).compactMap { UTType(filenameExtension: $0) }
            + [UTType(exportedAs: "com.opennexus.document"), .folder]
    }

    // MARK: Print (⌘P)

    func printPDF(_ data: Data, name: String) {
        guard let window, let pdf = PDFDocument(data: data) else { return }
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.jobDisposition = .spool
        guard let op = pdf.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return }
        op.jobTitle = name
        op.showsPrintPanel = true
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    // MARK: Map Shot folder (Settings › Export, default Desktop)

    static let mapShotFolderKey = "export.mapShotFolder"

    func saveMapShot(_ data: Data, name: String) {
        if let folder = Self.mapShotFolder() {
            let ok = folder.startAccessingSecurityScopedResource()
            defer { if ok { folder.stopAccessingSecurityScopedResource() } }
            do {
                try data.write(to: folder.appending(path: name), options: .atomic)
                controller.showToast(Loc.f("Map Shot copied and saved to %@", folder.lastPathComponent))
                return
            } catch {}
        }
        // First shot (or the folder moved): ask once, remember with a bookmark.
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.prompt = Loc.t("Save Map Shots Here")
        panel.message = Loc.t(
            "Map Shots are copied to the clipboard and saved in this folder. Change it in Settings › Export.")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else {
                MainActor.assumeIsolated { self?.controller.showToast(Loc.t("Map Shot copied")) }
                return
            }
            MainActor.assumeIsolated {
                if let b = try? url.bookmarkData(
                    options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
                {
                    UserDefaults.standard.set(b, forKey: Self.mapShotFolderKey)
                }
                try? data.write(to: url.appending(path: name), options: .atomic)
                self?.controller.showToast(Loc.f("Map Shot copied and saved to %@", url.lastPathComponent))
            }
        }
    }

    static func mapShotFolder() -> URL? {
        guard let b = UserDefaults.standard.data(forKey: mapShotFolderKey) else { return nil }
        var stale = false
        return try? URL(
            resolvingBookmarkData: b, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    // MARK: Canvas tab menu (artboard 50)

    func renameCanvas() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = Loc.t("Rename Canvas")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = controller.canvas.title
        alert.accessoryView = field
        alert.addButton(withTitle: Loc.t("Rename"))
        alert.addButton(withTitle: Loc.t("Cancel"))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                let t = field.stringValue.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty { self?.controller.renameCanvas(t) }
            }
        }
    }

    func confirmDeleteCanvas() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = Loc.f(
            "Delete “%@”?", controller.canvas.title.isEmpty ? Loc.t("this canvas") : controller.canvas.title)
        alert.informativeText = Loc.t("You can undo this.")
        alert.addButton(withTitle: Loc.t("Delete"))
        alert.addButton(withTitle: Loc.t("Cancel"))
        alert.buttons[0].hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { self?.controller.deleteCanvas() }
        }
    }

    /// Move to new window: a second window on the same document, showing this canvas.
    func openCanvasInNewWindow() {
        let id = controller.canvasID
        let wc = DocumentWindowController(document: document_)
        document_.addWindowController(wc)
        wc.controller.switchCanvas(to: id)
        wc.showWindow(nil)
        if let others = document_.store.model.canvasOrder.first(where: { $0 != id }) {
            controller.switchCanvas(to: others)
        }
    }

    // MARK: Unlock

    func promptUnlock() {
        guard window != nil, document_.lockedFiles != nil else { return }
        guard endSheets() else { return }
        if document_.prefs.bool("files.touchID") {
            document_.unlockWithTouchID { [weak self] ok in
                guard let self else { return }
                if ok {
                    self.controller.switchCanvas(to: self.document_.store.model.canvasOrder.first!)
                } else {
                    self.promptPassword()
                }
            }
            return
        }
        promptPassword()
    }

    /// Set Password… on a single-file document (D787).
    func refusePassword() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = Loc.t("This document can’t have a password")
        alert.informativeText = SessionFile.noPasswordForSingleFile
        alert.beginSheetModal(for: window)
    }

    /// The document locked: a sheet of its window (saving a starter, an export, a question) can show its
    /// content, and would keep the password's from coming up. False if the password is asked for already.
    private func endSheets() -> Bool {
        guard let window else { return false }
        if let asking = unlockSheet, window.sheets.contains(asking) { return false }
        for sheet in window.sheets {
            if let panel = sheet as? NSSavePanel {
                panel.cancel(nil)
            } else {
                window.endSheet(sheet, returnCode: .cancel)
            }
        }
        return true
    }

    func promptPassword() {
        guard let window, let files = document_.lockedFiles else { return }
        let hint = PackageCrypto.info(files)?.hint
        let alert = NSAlert()
        alert.messageText = Loc.f("“%@” is password-protected", document_.displayName ?? Loc.t("This document"))
        alert.informativeText = hint.map { Loc.f("Hint: %@", $0) } ?? Loc.t("Enter its password to open it.")
        let (field, remember) = Self.addPasswordField(to: alert)
        alert.addButton(withTitle: Loc.t("Open"))
        alert.addButton(withTitle: Loc.t("Close Document"))
        alert.window.initialFirstResponder = field
        unlockSheet = alert.window
        alert.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.unlockSheet = nil
                guard r == .alertFirstButtonReturn else {
                    self.document_.close()
                    return
                }
                do {
                    try self.document_.unlock(password: field.stringValue, remember: remember.state == .on)
                    self.controller.switchCanvas(to: self.document_.store.model.canvasOrder.first!)
                } catch {
                    self.controller.showToast(String(describing: error))
                    DispatchQueue.main.async { self.promptUnlock() }
                }
            }
        }
    }

    private static func addPasswordField(to alert: NSAlert) -> (NSSecureTextField, NSButton) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let remember = NSButton(checkboxWithTitle: Loc.t("Remember in Keychain"), target: nil, action: nil)
        remember.state = .on
        stack.addArrangedSubview(field)
        stack.addArrangedSubview(remember)
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 56)
        alert.accessoryView = stack
        return (field, remember)
    }

    /// The file was changed elsewhere and can't be downloaded, or keeps changing: as with another password, but
    /// there's nothing to enter.
    private func sayNotSaved(_ window: NSWindow) -> Bool {
        let alert = NSAlert()
        alert.messageText = FilePassword.title(document_.displayName ?? Loc.t("This document"), document_.store)
        alert.informativeText = FilePassword.message(hint: nil, document_.store)
        alert.addButton(withTitle: FilePassword.saveAs)
        alert.addButton(withTitle: Loc.t("Later")).keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: FilePassword.closeAnyway).hasDestructiveAction = true
        filePasswordSheet = alert.window
        alert.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.filePasswordSheet = nil
                if r == .alertThirdButtonReturn { return self.document_.close() }
                guard r == .alertFirstButtonReturn else { return }
                // Once this sheet has gone.
                DispatchQueue.main.async { self.document_.saveAs(nil) }
            }
        }
        return true
    }

    /// The document's file was given another password elsewhere while it's open here (OPN-514). Later leaves
    /// the window as it is, and nothing is saved; saving or closing asks again. False without a window.
    func promptFilePassword() -> Bool {
        guard let window else { return false }
        if let asking = filePasswordSheet, window.sheets.contains(asking) { return true }
        if document_.store.waitsForFile { return sayNotSaved(window) }
        let alert = NSAlert()
        alert.messageText = FilePassword.title(document_.displayName ?? Loc.t("This document"))
        alert.informativeText = FilePassword.message(hint: document_.filePasswordHint, document_.store)
        let (field, remember) = Self.addPasswordField(to: alert)
        alert.addButton(withTitle: Loc.t("Open"))
        alert.addButton(withTitle: Loc.t("Later")).keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: FilePassword.closeAnyway).hasDestructiveAction = true
        // The File menu has none, and with the file gone nothing else keeps the whole document.
        if document_.store.isFileAway { alert.addButton(withTitle: FilePassword.saveAs) }
        alert.window.initialFirstResponder = field
        filePasswordSheet = alert.window
        alert.beginSheetModal(for: window) { [weak self] r in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.filePasswordSheet = nil
                if r == .alertThirdButtonReturn { return self.document_.close() }
                if r.rawValue == NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1 {
                    // Once this sheet has gone.
                    return DispatchQueue.main.async { self.document_.saveAs(nil) }
                }
                // Also when a lock took the sheet down.
                guard r == .alertFirstButtonReturn else { return }
                do {
                    try self.document_.unlockFile(password: field.stringValue, remember: remember.state == .on)
                } catch {
                    self.controller.showToast(String(describing: error))
                    DispatchQueue.main.async { _ = self.document_.askForFilePassword() }
                }
            }
        }
        return true
    }
}

/// The canvas tab menu (artboard 50): right-click a tab, or the ▾ on the active one.
struct CanvasTabMenu: View {
    var controller: CanvasController
    var target: CanvasID

    var body: some View {
        Button("New Canvas") { send(.newCanvas) }.keyboardShortcut("t", modifiers: .command)
        Button("New Canvas from Selected Topic") { on { controller.newCanvasFromTopic() } }
            .keyboardShortcut("n", modifiers: [.option, .command])
        Button("Duplicate Canvas") { on { controller.duplicateCanvas() } }
        Button("Rename…") { on { send(.renameCanvas) } }
        Divider()
        Button("Copy Canvas") { on { controller.copyCanvas() } }
        Button("Paste Canvas") { on { controller.pasteCanvas() } }.disabled(!controller.canPasteCanvas)
        Divider()
        Button("Save Canvas as Document…") { on { controller.saveCanvasAsDocument() } }
        Button("Save Canvas as Starter…") { on { send(.saveCanvasAsStarter) } }
        Button("Move to New Window") { on { send(.moveCanvasToWindow) } }
        Divider()
        Button("Delete Canvas…", role: .destructive) { on { send(.deleteCanvas) } }
    }

    /// Acts on the tab that was clicked.
    func on(_ body: () -> Void) {
        controller.switchCanvas(to: target)
        body()
    }

    func send(_ id: CommandID) {
        let item = NSMenuItem()
        item.representedObject = id.rawValue
        NSApp.sendAction(#selector(DocumentWindowController.performRegistryCommand(_:)), to: nil, from: item)
    }
}

// MARK: Keyboard focus regions (M10)

extension DocumentWindowController {
    /// The window's regions in F6 order: canvas tabs, the canvas or outline, the AI panel,
    /// the Format panel. Hidden ones are skipped.
    var focusRegions: [(name: String, view: NSView)] {
        var out: [(String, NSView)] = []
        if let t = tabsView, !t.isHiddenOrHasHiddenAncestor { out.append((Loc.t("Canvas tabs"), t)) }
        out.append(
            outline.isHiddenOrHasHiddenAncestor ? (Loc.t("Canvas"), host.canvasView) : (Loc.t("Outline"), outline))
        if let ai = host.aiPanelView, !ai.isHiddenOrHasHiddenAncestor, ai.frame.width > 0 {
            out.append((Loc.t("AI panel"), ai))
        }
        if !panel.isHiddenOrHasHiddenAncestor { out.append((Loc.t("Format panel"), panel)) }
        return out
    }

    /// F6 / ⇧F6: the next region gets keyboard focus (its first control), and VoiceOver
    /// says where focus went.
    func moveFocus(forward: Bool) {
        guard let w = window else { return }
        let regions = focusRegions
        guard !regions.isEmpty else { return }
        let responder = w.firstResponder as? NSView
        let current = regions.firstIndex { r in responder.map { $0 === r.view || $0.isDescendant(of: r.view) } ?? false
        }
        let i = current.map { (forward ? $0 + 1 : $0 - 1 + regions.count) % regions.count } ?? 0
        let target = regions[i]
        if !(target.view.acceptsFirstResponder && w.makeFirstResponder(target.view)) {
            // A container: focus its first control.
            var v = target.view.nextValidKeyView
            while let k = v, k !== target.view, !k.isDescendant(of: target.view) { v = k.nextValidKeyView }
            if let k = v, k !== target.view { w.makeFirstResponder(k) } else { w.makeFirstResponder(target.view) }
        }
        NSAccessibility.post(
            element: w, notification: .announcementRequested,
            userInfo: [.announcement: target.name, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
