import AppKit
import LocalAuthentication
import NexusCanvas
import NexusCore
import NexusFormat
import NexusInterchange
import NexusReplica
import NexusScene
import NexusSync

/// A `.nexus` package document. Autosaves in place and keeps versions (File › Revert To),
/// writes recovery snapshots, and encrypts when a password is set (M7).
/// Its store, and the merge base its saves move, are `FileBaseDocument`'s (OPN-300).
final class NexusDocument: FileBaseDocument {
    private lazy var undoBridge = UndoManagerRegistrar { [weak self] in self?.undoManager }
    /// True for a brand-new untitled document, so the window opens with the root in Edit mode.
    private(set) var isFreshBlank = true
    /// The derived key while the document is password-protected and unlocked (kept in memory
    /// only, by the store, so its live session's files are sealed with it too: D730). It changes
    /// through `SessionFile`: read, unlocked, locked, passwordChanged.
    var cryptoKey: PackageCrypto.Key? { store.fileSeal.key }
    private var snapshotTimer: Timer?
    private var lastSnapshotRevision = -1
    /// What's on disk as far as this document knows (last read or written): the base for
    /// merging changes made elsewhere (M9).
    private(set) var diskBase: DocumentModel? {
        get { fileBase.model }
        set { if let newValue { fileBase.read(newValue) } }
    }

    override init() {
        super.init()
        store.undoRegistrar = undoBridge
        // The AI lock is outside undo (OPN-126): changing it marks the document edited.
        // Later, not now: a revert that kept the lock is followed by NSDocument clearing the
        // change count, and the lock must reach the next save.
        store.onEditedOutsideUndo = { [weak self] in
            Task { @MainActor in self?.updateChangeCount(.changeDone) }
        }
        // A live session that's over has the document saved before its own files go (D878).
        store.onSaveNow = { [weak self] done in
            guard let self, fileURL != nil else { return done(false) }
            updateChangeCount(.changeDone)
            autosave(withImplicitCancellability: false) { error in done(error == nil) }
        }
        // A new document takes Settings › Editing › New documents and Appearance › Default look.
        // NSDocument makes every document this way, opened ones too: until a file is read
        // (`read(from:)`) or the window opens on a new document, its AI lock reads as locked.
        store.seal(showing: CanvasController.newDocumentModel(prefs: .shared))
        isFreshBlank = Preferences.shared.bool("editing.startInEdit")
        if Preferences.shared.string("files.saveAs") == "json" { fileType = Self.jsonType }
    }

    static let packageType = "com.opennexus.document"
    static let jsonType = singleFileType
    var prefs: Preferences { .shared }

    nonisolated override class var autosavesInPlace: Bool { true }
    nonisolated override class var preservesVersions: Bool { true }

    override func makeWindowControllers() {
        // A document no file was read into is new: its own content is read now (AI lock).
        if lockedFiles == nil { store.contentIsNew() }
        let wc = DocumentWindowController(document: self)
        addWindowController(wc)
        startSnapshots()
        // A damaged file was repaired while reading (M10): say so; saving keeps the fix.
        let repairs = store.model.repairs
        if !repairs.isEmpty {
            store.say(
                Loc.f(
                    "Repaired this file: %@ · saving keeps the fix",
                    repairs.count == 1 ? repairs[0] : Loc.n("%lld problem", "%lld problems", repairs.count))
            )
            store.updateDocument { $0.repairs = [] }
        }
        store.onNotice = { [weak wc] in wc?.controller.showToast($0) }
        store.onNeedsSave = { [weak self] in self?.updateChangeCount(.changeDone) }
        store.onSealChange = { [weak self] in
            if let self { Integrations.shared.passwordChanged(self) }
        }
        // Copies other apps' sync left beside it (M45).
        wc.findConflictCopies(offer: true)
        // A document in a live session reconnects (M46).
        resumeSession()
        // Now that it's known which document it is: a copy isn't indexed in its original's place (D876).
        if fileURL != nil { Integrations.shared.documentOpened(self) }
    }

    /// A stable id for this document's recovery snapshots (kept in the manifest).
    var documentID: String {
        if case .string(let s)? = store.model.manifestExtra["documentID"] { return s }
        let id = UUID().uuidString
        store.updateDocument { $0.manifestExtra["documentID"] = .string(id) }
        return id
    }

    /// The model as written: AI chats go in the file, on this Mac, or nowhere
    /// (Settings › Privacy & Data › Keep AI chats).
    func modelForSaving() -> DocumentModel {
        SessionFile.modelForSaving(store, documentID: documentID, fileURL: fileURL, prefs: prefs)
    }

    func packageFiles() -> [String: Data] { NexusPackage.files(for: modelForSaving()) }

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        // A document that was never unlocked is written back exactly as it was read.
        if let lockedFiles { return NexusPackage.directoryWrapper(from: lockedFiles) }
        if typeName == Self.jsonType {
            let json = ViewerCopy.json(
                modelForSaving(), pretty: prefs.string("files.jsonLayout") != "compact", prefs: prefs)
            return FileWrapper(regularFileWithContents: Data(json.utf8))
        }
        var files = packageFiles()
        if let key = cryptoKey {
            return NexusPackage.directoryWrapper(from: try PackageCrypto.encrypt(files, with: key))
        }
        // Quick Look's thumbnail and preview, and the viewer copy (never for encrypted documents).
        if let png = HeadlessExport.previewPNG(store.model) { files[NexusPackage.previewName] = png }
        ViewerCopy.add(to: &files, modelForSaving(), prefs: prefs)
        return NexusPackage.directoryWrapper(from: files)
    }

    override func save(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        // The merge base is `FileBaseDocument`'s to move (OPN-63).
        super.save(to: url, ofType: typeName, for: saveOperation) { [weak self] error in
            guard let self else { return completionHandler(error) }
            if error == nil {
                Integrations.shared.documentSaved(self)
                SyncCenter.shared.documentSaved(url)
                (self.windowControllers.first as? DocumentWindowController)?.documentSaved(to: url, saveOperation)
            }
            completionHandler(error)
        }
    }

    // MARK: Handoff

    /// iCloud Drive documents continue on another Mac at the same canvas and topic
    /// (NSDocument publishes the activity; Info.plist names its type).
    override func updateUserActivityState(_ activity: NSUserActivity) {
        super.updateUserActivityState(activity)
        guard let c = (windowControllers.first as? DocumentWindowController)?.controller else { return }
        activity.addUserInfoEntries(from: ["canvas": c.canvasID.rawValue, "node": c.selection.primary.rawValue])
    }

    override func restoreUserActivityState(_ activity: NSUserActivity) {
        super.restoreUserActivityState(activity)
        guard let c = (windowControllers.first as? DocumentWindowController)?.controller else { return }
        if let canvas = (activity.userInfo?["canvas"] as? String).map(CanvasID.init(rawValue:)),
            c.store.model.canvases[canvas] != nil, canvas != c.canvasID
        {
            c.switchCanvas(to: canvas)
        }
        if let node = (activity.userInfo?["node"] as? String).map(NodeID.init(rawValue:)), c.canvas.nodes[node] != nil {
            c.select(node)
            c.onReveal?(node)
        }
    }

    // MARK: Changes made elsewhere

    /// The file changed on disk: an agent (`nexus mcp`), the CLI, Git or another Mac.
    /// NSDocument would silently revert, losing undo; instead the change is merged with
    /// any unsaved edits and arrives as one undo step (D114).
    nonisolated override func presentedItemDidChange() {
        nonisolated(unsafe) let me = self
        DispatchQueue.main.async { MainActor.assumeIsolated { me.mergeFromDisk() } }
    }

    /// iCloud kept a conflicting version of this document (M45): offer to merge it in.
    nonisolated override func presentedItemDidGain(_ version: NSFileVersion) {
        nonisolated(unsafe) let me = self
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                (me.windowControllers.first as? DocumentWindowController)?.findConflictCopies(offer: true)
            }
        }
    }

    /// While it's locked nothing is merged, but what the unlock and the next save do follows from it
    /// (OPN-514).
    override func mergeFromDisk() {
        guard fileURL != nil else { return }
        let before = store.ai.fileDoubt
        let change = takeFile(fileOnDisk(), focus: focus)
        if lockedFiles == nil, before != .sealed { heldBack() }
        say(change)
    }

    private var focus: CanvasID { controllers.first?.canvasID ?? "c1" }

    /// The file was given another password elsewhere, so nothing is saved until the person enters it: what's
    /// in the window is kept in a recovery snapshot meanwhile.
    private func heldBack() {
        guard store.isHeld else { return }
        writeSnapshot()
        // A file that's still to be downloaded, or written, may be here in a moment: that's said when a save is
        // asked for.
        guard store.wantsFilePassword else { return }
        _ = askForFilePassword()
    }

    /// Asks for the password the file has now, unless it's being asked for.
    override func askForFilePassword() -> Bool {
        guard lockedFiles == nil, let wc = windowControllers.first as? DocumentWindowController else { return false }
        // What's in the window can't be saved meanwhile.
        writeSnapshot()
        return wc.promptFilePassword()
    }

    /// What a change to the file did in the window.
    private func say(_ change: SessionFile.DiskChange?) {
        // Chats alone are in the panel, and there's nothing for ⌘Z to undo (OPN-410). A view-only session
        // copy can't take the change to the map: the session kept it and said so.
        guard let url = fileURL, case .merged(let conflicts)? = change else { return }
        let controller = controllers.first
        // The topics whose unsaved edits here clashed with the file, and kept.
        let kept = conflicts.prefix(3).joined(separator: ", ") + (conflicts.count > 3 ? "…" : "")
        // Sync's merges (M45) say so, and point at the clashes they kept this Mac's side of.
        // One toast replaces another, so the later one names this Mac's clashes too.
        if SyncCenter.shared.fromSync(url) {
            controller?.showContentToast(
                conflicts.isEmpty
                    ? Loc.t("Updated from sync · ⌘Z undoes")
                    : Loc.f("Updated from sync · kept your version of %@", kept))
            Task {
                guard let p = await SyncCenter.shared.pendingConflict(for: url), !p.clashes.isEmpty else { return }
                let count = Loc.n("%lld conflict", "%lld conflicts", p.clashes.count)
                controller?.showContentToast(
                    conflicts.isEmpty
                        ? Loc.f("Updated from sync · %@ kept your version: File › Resolve Conflicts…", count)
                        : Loc.f(
                            "Updated from sync · kept your version of %@ · %@ to resolve: File › Resolve Conflicts…",
                            kept, count))
            }
            return
        }
        controller?.showContentToast(
            conflicts.isEmpty
                ? Loc.t("Updated from disk · ⌘Z undoes") : Loc.f("Updated from disk · kept your version of %@", kept))
    }

    /// Chats kept on this Mac come back in `SessionFile.read`, on every way through here.
    nonisolated override func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        if fileWrapper.isRegularFile, let data = fileWrapper.regularFileContents {
            let doc = try DocumentJSON.parse(data, name: fileWrapper.filename ?? "document")
            MainActor.assumeIsolated {
                isFreshBlank = false
                // Revert To Saved or a version restored in a live session goes to the others.
                SessionFile.read(store, doc)
                diskBase = doc
            }
            return
        }
        let files = NexusPackage.flatten(fileWrapper)
        if PackageCrypto.isEncrypted(files), let info = PackageCrypto.info(files) {
            // Reverting an unlocked document whose password is the same: the key in memory opens
            // it, whatever Touch ID and the Keychain say.
            let reread = try MainActor.assumeIsolated {
                guard let doc = try SessionFile.readWithKeyInMemory(store, files, fileURL: fileURL) else {
                    return false
                }
                diskBase = doc
                return true
            }
            if reread { return }
            // The Keychain may already know the password (Touch ID first, if required).
            let touchRequired = UserDefaults.standard.bool(forKey: "files.touchID")
            if !touchRequired, UserDefaults.standard.object(forKey: "files.keychain") as? Bool ?? true,
                let pw = Keychain.password(account: info.keychainAccount),
                let opened = try? PackageCrypto.decrypt(files, with: PackageCrypto.derive(password: pw, info: info))
            {
                let doc = try NexusPackage.read(files: opened)
                MainActor.assumeIsolated {
                    isFreshBlank = false
                    SessionFile.read(
                        store, doc, key: PackageCrypto.derive(password: pw, info: info), fileURL: fileURL)
                    diskBase = doc
                }
                return
            }
            MainActor.assumeIsolated {
                lockedFiles = files
                held = .asRead
                isFreshBlank = false
                // In an open window it locks as `lockNow` does, and the password is asked for;
                // otherwise the window asks as it opens. Its AI lock is sealed too: it counts as
                // locked until the password opens it.
                guard !windowControllers.isEmpty else {
                    store.ai.contentSealed()
                    return SessionFile.openedLocked(store)
                }
                SessionFile.openedLocked(store, inWindow: Self.lockedPlaceholder)
                Task { @MainActor [weak self] in self?.askForPassword() }
            }
            return
        }
        let doc = try NexusPackage.read(files: files)
        // AppKit reads on the main thread unless concurrent reading is enabled (it is not).
        MainActor.assumeIsolated {
            isFreshBlank = false
            SessionFile.read(store, doc)
            diskBase = doc
            // Read again in its window; when it opens, the window does this.
            if !windowControllers.isEmpty { Integrations.shared.documentOpened(self) }
        }
    }

    // MARK: Closing and saving

    /// The canvases this document's windows show.
    var controllers: [CanvasController] {
        windowControllers.compactMap { ($0 as? DocumentWindowController)?.controller }
    }

    /// What's typed and not yet in the document goes in (D882). True when that was an edit.
    @discardableResult
    func keepTypedText() -> Bool {
        let before = store.revision
        for c in controllers {
            TypedText.keep(c, undoManager: undoManager) { updateChangeCount(.changeDone) }
        }
        return store.revision != before
    }

    /// Settings › Files › Ask before closing unsaved new documents (off: they close quietly).
    override func canClose(
        withDelegate delegate: Any, shouldClose shouldCloseSelector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        keepTypedText()
        if fileURL == nil, !prefs.bool("files.askBeforeClosing"), let sel = shouldCloseSelector {
            let obj = delegate as AnyObject
            typealias Callback =
                @convention(c) (AnyObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
            let imp = obj.method(for: sel)
            unsafeBitCast(imp, to: Callback.self)(obj, sel, self, true, contextInfo)
            return
        }
        super.canClose(withDelegate: delegate, shouldClose: shouldCloseSelector, contextInfo: contextInfo)
    }

    /// Settings › Files › Default location for new documents.
    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        let fm = FileManager.default
        switch prefs.string("files.location") {
        case "documents": savePanel.directoryURL = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        case "icloud":
            savePanel.directoryURL =
                fm.url(forUbiquityContainerIdentifier: nil)?.appending(path: "Documents")
                ?? fm.urls(for: .documentDirectory, in: .userDomainMask).first
        default: break
        }
        return super.prepareSavePanel(savePanel)
    }

    /// An imported document opens on its content, not in Edit mode.
    func markImported() {
        isFreshBlank = false
        updateChangeCount(.changeDone)
    }

    // MARK: Password

    /// Unlocks a document opened without a stored password.
    /// Settings › Security › Require Touch ID: the stored password is used only after Touch ID
    /// (or the login password) succeeds.
    func unlockWithTouchID(_ done: @escaping @MainActor (Bool) -> Void) {
        guard let files = lockedFiles, let info = PackageCrypto.info(files), prefs.bool("files.keychain"),
            let pw = Keychain.password(account: info.keychainAccount)
        else { return done(false) }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return done(false) }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: Loc.t("open an encrypted document")) { ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard ok, (try? self.unlock(password: pw, remember: false)) != nil else { return done(false) }
                    done(true)
                }
            }
        }
    }

    /// The window then has what the file holds now, not what it held when it locked (OPN-514).
    func unlock(password: String, remember: Bool) throws {
        guard let (info, change) = try openLocked(password: password, rejoin: controllers.first, focus: focus) else {
            return
        }
        if remember && prefs.bool("files.keychain") { Keychain.setPassword(password, account: info.keychainAccount) }
        use.used()
        // Once the password's own sheet has gone.
        DispatchQueue.main.async { [weak self] in self?.heldBack() }
        say(change)
    }

    /// The person entered the password that the file was given elsewhere.
    func unlockFile(password: String, remember: Bool) throws {
        let (info, change) = try openFile(password: password, focus: focus)
        if let info, remember, prefs.bool("files.keychain") {
            Keychain.setPassword(password, account: info.keychainAccount)
        }
        use.used()
        say(change)
    }

    /// It has a password, locked or not, or its file still has one.
    var isSealed: Bool { lockedFiles != nil || SessionFile.isSealed(store) }

    /// Whether it's a single file, or a new document that will be saved as one: no password (D787).
    var isSingleFile: Bool { SessionFile.isSingleFile(fileURL) || fileType == Self.jsonType }

    /// Refused, with nothing changed (the Keychain, the key), while the document is read-only
    /// (OPN-297): no save would write the file with the new password. So is a single file's
    /// (D787). Returns whether it applied.
    @discardableResult
    func setPassword(_ password: String, hint: String?, remember: Bool) -> Bool {
        guard !isSingleFile,
            let key = DocumentPassword.set(
                password, hint: hint, remember: remember, key: cryptoKey, store: store, keychain: Keychain.secrets,
                prefs: prefs)
        else { return false }
        SessionFile.passwordChanged(store, to: key, fileURL: fileURL)
        updateChangeCount(.changeDone)
        autosave(withImplicitCancellability: false) { _ in }
        return true
    }

    /// Refused like `setPassword`; returns whether it applied.
    @discardableResult
    func removePassword() -> Bool {
        guard DocumentPassword.remove(key: cryptoKey, store: store, keychain: Keychain.secrets) else { return false }
        SessionFile.passwordChanged(store, to: nil, fileURL: fileURL)
        updateChangeCount(.changeDone)
        return true
    }

    // MARK: Recovery snapshots

    /// Settings › Files › Snapshot every N seconds of editing, and on close. The same timer
    /// locks an encrypted document after the idle time in Settings › Security.
    func startSnapshots() {
        snapshotTimer?.invalidate()
        lastSnapshotRevision = store.revision
        let every = max(10, Double(prefs.string("files.snapshotEvery")) ?? 30)
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: min(every, 60), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(every: every) }
        }
        if prefsObserver == nil {
            prefsObserver = NotificationCenter.default.addObserver(
                forName: Preferences.didChange, object: Preferences.shared, queue: .main
            ) { [weak self] n in
                let key = n.userInfo?["key"] as? String
                MainActor.assumeIsolated {
                    if key?.hasPrefix("files.snapshot") == true { self?.startSnapshots() }
                }
            }
        }
    }

    private var use = IdleClock()
    /// How often it was locked: a save that was started for an earlier time says nothing of this one.
    private var locks = 0
    private var lastSnapshotAt = Date()
    private var prefsObserver: (any NSObjectProtocol)?

    func tick(every: Double) {
        let edited = use.look(
            revision: store.revision, typed: controllers.reduce(0) { $0 + $1.typedCount },
            recording: controllers.contains { $0.isRecording })
        if edited {
            userActivity?.needsSave = true
        }
        if Date().timeIntervalSince(lastSnapshotAt) >= every - 1 {
            lastSnapshotAt = Date()
            writeSnapshot()
        }
        let idle = Double(prefs.string("files.lockAfter")) ?? 0
        if idle > 0, cryptoKey != nil, lockedFiles == nil, use.isIdle(minutes: idle) {
            lockNow()
        }
    }

    /// Locks an encrypted document: its content leaves memory until the password (or
    /// Touch ID) unlocks it again.
    /// What's being typed, or shown in a card, goes into the document first (D882).
    func lockNow() {
        if cryptoKey != nil, lockedFiles == nil {
            keepTypedText()
            // Before what's here is sealed, so that it's in that too.
            takeUnreported()
        }
        guard let key = cryptoKey, let sealed = try? PackageCrypto.encrypt(packageFiles(), with: key) else { return }
        held = .unsaved
        locks += 1
        if store.saveRefusal == nil {
            let lock = locks
            takesUnreported = false
            defer { takesUnreported = true }
            autosave(withImplicitCancellability: false) { [weak self] error in
                // The file has it, or had it already. Not if the document was unlocked, and locked again, since.
                if let self, error == nil, lock == locks { held = .saved }
            }
        } else {
            // It can't go into the file, and what a locked window holds goes when it closes.
            writeSnapshot()
        }
        lockedFiles = sealed
        // Through the session's file code, so a live session leaves the window alone (OPN-286);
        // it seals the store, so the AI lock reads as locked before the placeholder is in (bot
        // finding 4771936543). The key goes with the content (D730).
        SessionFile.locked(store, placeholder: Self.lockedPlaceholder, fileURL: fileURL)
        askForPassword()
    }

    /// What a locked document's window shows.
    static var lockedPlaceholder: DocumentModel {
        DocumentModel(canvases: [Canvas(id: "c1", title: "Locked", rootText: "Locked")])
    }

    func askForPassword() {
        for wc in windowControllers { (wc as? DocumentWindowController)?.promptUnlock() }
    }

    func writeSnapshot() {
        guard prefs.bool("files.snapshots"), lockedFiles == nil, SessionFile.maySnapshot(store),
            store.revision != lastSnapshotRevision
        else { return }
        lastSnapshotRevision = store.revision
        try? SnapshotStore.write(
            packageFiles(), documentID: documentID, topics: store.model.topicCount,
            key: store.fileSeal.sealingKey)
    }

    var snapshots: [RecoverySnapshot] {
        SessionFile.snapshots(store, documentID: documentID)
    }

    /// Restore is one undo step.
    func restore(_ s: RecoverySnapshot, controller: CanvasController) {
        do {
            let restored = try NexusPackage.read(files: try SnapshotStore.read(s, key: store.fileSeal.sealingKey))
            let focus = restored.canvasOrder.first ?? controller.canvasID
            store.commitDocument(Loc.t("Restore Snapshot"), focus: focus) { d in
                d.canvases = restored.canvases
                d.canvasOrder = restored.canvasOrder
                d.theme = restored.theme
                for (k, v) in restored.assets where d.assets[k] == nil { d.assets[k] = v }
            }
            controller.showToast(
                Loc.f(
                    "Restored the snapshot from %@ · ⌘Z undoes", s.date.formatted(date: .abbreviated, time: .shortened))
            )
        } catch {
            controller.showToast(Loc.f("Couldn’t restore: %@", "\(error)"))
        }
    }

    override func close() {
        // A closed document's AI lock reads as locked from now on (OPN-315), before its session goes,
        // so a lock that isn't known never reads as the file's flag (D878).
        store.ai.close()
        suspendSession()
        writeSnapshot()
        snapshotTimer?.invalidate()
        snapshotTimer = nil
        super.close()
    }
}

/// Document passwords in the login Keychain (generic passwords, this app only).
enum Keychain {
    nonisolated static let service = "org.opennexus.document-password"
    /// The same items, as `DocumentPassword` sets and deletes them.
    nonisolated static let secrets = KeychainSecrets(service: service, label: "OpenNexus document password")

    nonisolated static func setPassword(_ password: String, account: String) {
        delete(account: account)
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecValueData as String: Data(password.utf8),
            kSecAttrLabel as String: "OpenNexus document password",
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
        ]
        SecItemAdd(q as CFDictionary, nil)
    }

    nonisolated static func password(account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account, kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    nonisolated static func delete(account: String) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(q as CFDictionary)
    }
}
