#if os(iOS)
import NexusCanvas
import NexusCore
import NexusFormat
import NexusInterchange
import NexusScene
import UIKit
import UniformTypeIdentifiers

/// A `.nexus` package (or `.nexusjson` file) on the iPad (M47b, D393): what `NexusDocument`
/// is on the Mac. Autosaves through `UIDocument`, writes the Quick Look preview and the
/// viewer copy, and merges a change made elsewhere (another device through iCloud Drive or
/// a synced folder, an agent) with unsaved edits as one undo step instead of reverting.
@MainActor
public final class TouchDocument: UIDocument {
    /// Made on first use, on the main actor (`UIDocument`'s initialiser isn't isolated).
    public private(set) lazy var store: DocumentStore = {
        // Unread until the file is read or the document is made: its AI lock reads as locked.
        let s = DocumentStore(unread: .blank())
        s.undoRegistrar = undoBridge
        // The AI lock is outside undo (OPN-126): changing it marks the document edited.
        s.onEditedOutsideUndo = { [weak self] in
            Task { @MainActor in
                self?.updateChangeCount(.done)
                self?.onMarkedEdited?()
            }
        }
        // A live session that's over has the document saved before its own files go (D878).
        s.onSaveNow = { [weak self] done in
            guard let self else { return done(false) }
            updateChangeCount(.done)
            autosave { ok in Task { @MainActor in done(ok) } }
        }
        return s
    }()
    private lazy var undoBridge = UndoManagerRegistrar { [weak self] in self?.undoManager }
    /// What's on disk as far as this document knows: the base for merging (M9). Nil while it's locked.
    public private(set) var diskBase: DocumentModel? {
        get { store.fileBase.model }
        set {
            guard let newValue else { return }
            store.fileBase.read(newValue)
            wasOpen = true
        }
    }
    /// Its content has been here: read again and found locked, it locks in its window.
    private var wasOpen = false
    /// Looks at the file once more just before a save is put in its place (OPN-527).
    nonisolated let saveCheck = SaveCheck()
    /// Each save and the ticket of the contents it made (round 3 of the review of #37, i1).
    let saves = DocumentSaves()
    /// An encrypted package waiting for its password.
    public private(set) var lockedFiles: [String: Data]?
    /// The key while the document is password-protected and unlocked (memory only, kept by the
    /// store, as on the Mac: D730).
    var cryptoKey: PackageCrypto.Key? { store.fileSeal.key }
    /// The document was just made (it opens with the central topic in Edit mode).
    public var isFresh = false
    /// Changes made elsewhere that were merged ("Updated from iCloud · ⌘Z undoes").
    public var onMerged: ((_ conflicts: [String]) -> Void)?
    /// Told, on the main actor, once a change outside undo (the AI lock's,
    /// `onEditedOutsideUndo`) has marked the document edited: the signal a test waits on.
    var onMarkedEdited: (@MainActor () -> Void)?
    var prefs: Preferences { .shared }

    public static let packageType = UTType(exportedAs: "com.opennexus.document", conformingTo: .package)
    public static let jsonType = UTType(exportedAs: "com.opennexus.json-document", conformingTo: .json)

    /// What tells this document from others if its file is renamed while it's open (D784).
    var marks: Set<String> {
        SessionFile.marks(store, encryption: cryptoKey?.info ?? lockedFiles.flatMap { PackageCrypto.info($0) })
    }

    var isJSON: Bool { fileURL.pathExtension.lowercased() == "nexusjson" }

    /// Writes a new document at `url` (a starter's model, or the Settings default).
    public static func create(at url: URL, model: DocumentModel) async throws -> TouchDocument {
        let doc = TouchDocument(fileURL: url)
        doc.store.replace(with: model)
        doc.wasOpen = true
        doc.isFresh = true
        let saved = await withCheckedContinuation { c in
            doc.save(to: url, for: .forCreating) { c.resume(returning: $0) }
        }
        guard saved else { throw CocoaError(.fileWriteUnknown) }
        return doc
    }

    /// Closes a document that no window shows, and returns once it has. (`close()`'s own async
    /// form would send the document off the main actor.)
    func closed() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            close { _ in c.resume() }
        }
    }

    // MARK: Reading and writing

    /// `UIDocument` asks for contents on the main queue (it writes them in the background).
    public nonisolated override func contents(forType typeName: String) throws -> Any {
        nonisolated(unsafe) let me = self
        return try onMain {
            do {
                return try me.contentsOnMain()
            } catch {
                me.contentsFailed = true
                throw error
            }
        }
    }
    /// The contents of the save that's starting couldn't be made.
    private var contentsFailed = false

    func contentsOnMain() throws -> Any {
        if let lockedFiles { return NexusPackage.directoryWrapper(from: lockedFiles) }
        if isJSON { try SessionFile.checkSingleFile(store) }
        // UIDocument writes only the document's own file (OPN-63). Its ticket goes to the
        // save's end (`save(to:for:)`); a save that made no contents (locked) has none.
        // Before the contents, as on the Mac: the chats in them are this save's (OPN-410).
        let save = store.fileBase.begin(inPlace: true)
        store.fileBase.writing(save, store: store)
        saves.made(save)
        let doc = modelForSaving()
        if isJSON {
            return Data(ViewerCopy.json(doc, pretty: prefs.string("files.jsonLayout") != "compact", prefs: prefs).utf8)
        }
        var files = NexusPackage.files(for: doc)
        if let key = cryptoKey {
            return NexusPackage.directoryWrapper(from: try PackageCrypto.encrypt(files, with: key))
        }
        if let png = HeadlessExport.previewPNG(store.model) { files[NexusPackage.previewName] = png }
        ViewerCopy.add(to: &files, doc, prefs: prefs)
        return NexusPackage.directoryWrapper(from: files)
    }

    /// A save has ended, written or failed: what its contents held counts as on disk only
    /// when it was written (a merged conflict copy is remembered then; review of #37).
    /// `UIDocument`'s autosave comes through here too.
    /// `UIDocument` calls this on the main thread, as the app does: it makes the contents before it returns, on
    /// the calling thread, and those are the main actor's. So what's read of the document here assumes that.
    public nonisolated override func save(
        to url: URL, for saveOperation: UIDocument.SaveOperation, completionHandler: ((Bool) -> Void)? = nil
    ) {
        save(to: url, for: saveOperation, again: 2, Done(call: completionHandler))
    }

    /// Who asked for a save, told of its end where `UIDocument` tells it: on the main thread, and once.
    private final class Done: @unchecked Sendable {
        private var completion: ((Bool) -> Void)?
        init(call completion: ((Bool) -> Void)?) { self.completion = completion }

        func call(_ ok: Bool) {
            let completion = completion
            self.completion = nil
            completion?(ok)
        }
    }

    /// What a save that's about to start may do.
    private enum Start: Sendable {
        case refused, unchanged
        /// Once a change to the file is taken in, which waits for the save before this one.
        case waits
        case goes(DocumentSaves.Save, check: Int?)
    }

    private func start(_ url: URL, _ saveOperation: UIDocument.SaveOperation) -> Start {
        // A document of a type that didn't load writes nothing (OPN-297); it is never marked
        // edited either (`updateChangeCount`), so only a save asked for in code gets here.
        if store.readOnlyMessage != nil { return .refused }
        let isOwn = SessionFile.isOwnFile(fileURL, url)
        // It may be here by now, or can be had now.
        if isOwn, store.waitsForDownload { mergeFromDisk() }
        if isOwn, mergeWaits { return .waits }
        // The file was given another password elsewhere: nothing goes over it until that opens it (OPN-514).
        if isOwn, store.saveRefusal != nil { return .refused }
        // What a locked document holds was read from the file: there's nothing to write, and it may be older.
        if isOwn, lockedFiles != nil {
            guard SessionFile.isGone(url) else { return .unchanged }
            // With its file gone, it's nowhere else: nobody is told that it was saved.
            onError?(SessionFile.NothingSaved().localizedDescription)
            return .refused
        }
        // A new document has no file that anyone could have changed.
        let isNew = saveOperation == .forCreating
        let check = isOwn && !isNew ? SessionFile.fileCheck(store, at: fileURL, sealed: lockedFiles) : nil
        return .goes(saves.begin(), check: check.map(saveCheck.begin))
    }

    /// `again`: how often it's tried once more when the file was changed meanwhile. Whoever asked for the save
    /// hears of the last one, so a document that closes has the change and its own edits in its file.
    private nonisolated func save(
        to url: URL, for saveOperation: UIDocument.SaveOperation, again: Int, _ done: Done
    ) {
        nonisolated(unsafe) let me = self
        let (save, check): (DocumentSaves.Save, Int?)
        switch MainActor.assumeIsolated({ me.start(url, saveOperation) }) {
        case .refused:
            done.call(false)
            return
        case .unchanged:
            updateChangeCount(.cleared)
            done.call(true)
            return
        case .waits:
            MainActor.assumeIsolated {
                me.afterMerge.append { me.save(to: url, for: saveOperation, again: again, done) }
            }
            return
        case .goes(let begun, let number): (save, check) = (begun, number)
        }
        MainActor.assumeIsolated { me.contentsFailed = false }
        // UIDocument makes this save's contents during `super.save`, on this queue (the main one).
        super.save(to: url, for: saveOperation) { ok in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let check { me.saveCheck.ended(check) }
                    me.ended(save, ok: ok)
                    guard !ok else { return }
                    // The file has another password now: the document is in doubt, and asks for it. Or it was
                    // only changed: that's taken in, and the save tried again.
                    let refusal = me.saveCheck.takeRefusal()
                    if refusal == .changed { me.store.fileIsRestless(stoppedSave: true) }
                    if refusal != nil { me.mergeFromDisk() }
                    if refusal == .changed, again > 0, me.lockedFiles == nil, me.store.ai.fileDoubt == nil {
                        return me.save(to: url, for: saveOperation, again: again - 1, done)
                    }
                    done.call(false)
                }
            }
            if ok { done.call(true) }
        }
        MainActor.assumeIsolated {
            me.saves.called(save)
            // `UIDocument` says nothing more of a save without contents: it ends here.
            guard me.contentsFailed else { return }
            if let check { me.saveCheck.ended(check) }
            me.ended(save, ok: false)
            done.call(false)
        }
    }

    /// Word of a save's end.
    func ended(_ save: DocumentSaves.Save, ok: Bool) {
        saves.ended(save, ok: ok, store: store, fileURL: fileURL, saveCheck)
        guard mergeWaits else { return }
        mergeFromDisk()
        guard !mergeWaits else { return }
        let next = afterMerge
        afterMerge = []
        for save in next { save() }
    }

    /// `UIDocument` has the contents written beside the file, away from the main thread, and then puts them in
    /// its place. A file that was given another password meanwhile stays. The contents are written as `UIDocument`
    /// does it, whose own method isn't to be called from here.
    public nonisolated override func writeContents(
        _ contents: Any, to url: URL, for saveOperation: UIDocument.SaveOperation, originalContentsURL: URL?
    ) throws {
        try saveCheck.run(original: originalContentsURL)
        switch contents {
        case let data as Data: try data.write(to: url)
        case let wrapper as FileWrapper:
            try wrapper.write(to: url, options: [], originalContentsURL: originalContentsURL)
        default: throw CocoaError(.fileWriteUnknown)
        }
        saveCheck.wrote(at: url)
        try saveCheck.run(original: originalContentsURL)
    }

    /// A read-only document (OPN-297) is never marked edited, so autosave and closing write
    /// nothing. Clearing the mark goes through. The app and UIKit mark it on the main thread; a
    /// call from elsewhere passes.
    public nonisolated override func updateChangeCount(_ change: UIDocument.ChangeKind) {
        nonisolated(unsafe) let me = self
        if change != .cleared, Thread.isMainThread, MainActor.assumeIsolated({ me.store.readOnlyMessage != nil }) {
            return
        }
        super.updateChangeCount(change)
    }

    /// A stable id for this document's per-device chats (kept in the manifest).
    var documentID: String {
        if case .string(let s)? = store.model.manifestExtra["documentID"] { return s }
        let id = UUID().uuidString
        store.updateDocument { $0.manifestExtra["documentID"] = .string(id) }
        return id
    }

    /// The model as written: AI chats go in the file, on this device, or nowhere
    /// (Settings › Privacy & Data › Keep AI chats), as on the Mac.
    func modelForSaving() -> DocumentModel {
        SessionFile.modelForSaving(store, documentID: documentID, fileURL: fileURL, prefs: prefs)
    }

    /// What's read is known by how the file was before that.
    public nonisolated override func read(from url: URL) throws {
        saveCheck.willRead(url)
        try super.read(from: url)
    }

    /// Called on the main queue after a background read.
    public nonisolated override func load(fromContents contents: Any, ofType typeName: String?) throws {
        nonisolated(unsafe) let (me, contents) = (self, contents)
        try onMain { try me.loadOnMain(contents) }
    }

    func loadOnMain(_ contents: Any) throws {
        let look = saveCheck.didRead()
        let doc = try Self.read(contents, name: fileURL.lastPathComponent, key: cryptoKey)
        if let look { SessionFile.knows(store, look) }
        switch doc {
        case .locked(let files):
            // What was edited here and not saved goes with the window's content: a recovery snapshot has it.
            if wasOpen, hasUnsavedChanges { writeSnapshot() }
            lockedFiles = files
            // On screen already (read again): it locks, and the password is asked for. As it
            // opens, the document's model asks. Its AI lock is sealed too: it counts as locked
            // until the password opens it.
            guard wasOpen else {
                store.ai.contentSealed()
                return SessionFile.openedLocked(store)
            }
            SessionFile.openedLocked(
                store, inWindow: DocumentModel(canvases: [Canvas(id: "c1", title: "Locked", rootText: "Locked")]))
            onLocked?()
        case .open(let model):
            lockedFiles = nil
            // A revert in a live session goes to the others (OPN-63). Chats kept on this device
            // come back with it.
            SessionFile.read(store, model, key: cryptoKey, fileURL: fileURL)
            diskBase = model
        }
    }

    enum Read {
        case open(DocumentModel)
        case locked([String: Data])
    }

    static func read(_ contents: Any, name: String, key: PackageCrypto.Key?) throws -> Read {
        if let data = contents as? Data { return .open(try DocumentJSON.parse(data, name: name)) }
        guard let wrapper = contents as? FileWrapper else { throw CocoaError(.fileReadCorruptFile) }
        if wrapper.isRegularFile, let data = wrapper.regularFileContents {
            return .open(try DocumentJSON.parse(data, name: name))
        }
        var files = NexusPackage.flatten(wrapper)
        if PackageCrypto.isEncrypted(files) {
            guard let key, let opened = try? PackageCrypto.decrypt(files, with: key) else { return .locked(files) }
            files = opened
        }
        return .open(try NexusPackage.read(files: files))
    }

    /// Opens a locked document with its password (remembered in the Keychain when asked
    /// and Settings › Security allows).
    /// It then holds what the file holds now, not what it did when it was read, before any request can be
    /// sent or any save written (OPN-514).
    public func unlock(password: String, remember: Bool = false) throws {
        guard let sealed = lockedFiles else { return }
        let file = fileOnDisk()
        let opened = try SessionFile.unseal(sealed, .asRead, file, password: password)
        lockedFiles = nil
        wasOpen = true
        if SessionFile.unlock(store, opened, file, look, fileURL: fileURL, take: { take(file) }) {
            updateChangeCount(.done)
        }
        self.remember(password, opened.key.info, if: remember)
    }

    /// Opens the file, which was given another password while the document was open, with that password: it's
    /// the document's from here on, and the file's content is merged with what's here.
    public func unlockFile(password: String, remember: Bool = false) throws {
        let file = fileOnDisk()
        guard let opened = try SessionFile.takePassword(store, password, of: file, fileURL: fileURL) else {
            return take(file)
        }
        take(.document(opened.doc))
        self.remember(password, opened.key.info, if: remember)
    }

    private func remember(_ password: String, _ info: PackageCrypto.Info, if wanted: Bool) {
        guard wanted, prefs.bool("files.keychain") else { return }
        Self.passwords.setSecret(Data(password.utf8), info.keychainAccount)
    }

    /// The hint of the password the file has now, as it was found.
    public private(set) var filePasswordHint: String?

    /// Opens a locked document with the password the Keychain kept for it, if any.
    public func unlockFromKeychain() -> Bool {
        guard prefs.bool("files.keychain"), let files = lockedFiles, let info = PackageCrypto.info(files),
            let data = Self.passwords.secret(info.keychainAccount)
        else { return false }
        return (try? unlock(password: String(decoding: data, as: UTF8.self))) != nil
    }

    /// The password's hint, while the document is locked.
    public var passwordHint: String? { lockedFiles.flatMap { PackageCrypto.info($0)?.hint } }

    public var isEncrypted: Bool { cryptoKey != nil }

    /// Document passwords in the Keychain (this app only), as on the Mac.
    static let passwords = KeychainSecrets(service: "org.opennexus.document-password")

    /// Refused, with nothing changed, while the document is read-only (`passwordRefusal`), and
    /// for a single file, which can't have one (D787): returns whether it applied.
    @discardableResult
    public func setPassword(_ password: String, hint: String?, remember: Bool) -> Bool {
        guard !isJSON,
            let key = DocumentPassword.set(
                password, hint: hint, remember: remember, key: cryptoKey, store: store, keychain: Self.passwords,
                prefs: prefs)
        else { return false }
        SessionFile.passwordChanged(store, to: key, fileURL: fileURL)
        updateChangeCount(.done)
        autosave { _ in }
        return true
    }

    /// Refused like `setPassword`; returns whether it applied.
    @discardableResult
    public func removePassword() -> Bool {
        guard DocumentPassword.remove(key: cryptoKey, store: store, keychain: Self.passwords) else { return false }
        SessionFile.passwordChanged(store, to: nil, fileURL: fileURL)
        updateChangeCount(.done)
        return true
    }

    // MARK: Recovery snapshots

    private var lastSnapshotRevision = -1

    /// Settings › Files › Snapshot every N seconds of editing (the screen's timer calls this).
    public func writeSnapshot() {
        guard prefs.bool("files.snapshots"), lockedFiles == nil, SessionFile.maySnapshot(store),
            store.revision != lastSnapshotRevision
        else { return }
        lastSnapshotRevision = store.revision
        _ = try? SnapshotStore.write(
            NexusPackage.files(for: modelForSaving()), documentID: documentID, topics: store.model.topicCount,
            key: store.fileSeal.sealingKey)
    }

    public var snapshots: [RecoverySnapshot] {
        SessionFile.snapshots(store, documentID: documentID)
    }

    /// Restore is one undo step.
    public func restore(_ s: RecoverySnapshot, controller: CanvasController) {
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

    // MARK: Changes made elsewhere

    /// The file changed on disk. `UIDocument` would revert, losing undo and unsaved edits;
    /// instead the change is merged in as one undo step (D114).
    public nonisolated override func presentedItemDidChange() {
        nonisolated(unsafe) let me = self
        DispatchQueue.main.async { MainActor.assumeIsolated { me.mergeFromDisk() } }
    }

    /// `UIDocument` reverts to the file when another writer replaces it (a synced folder's
    /// copy), which would drop undo and the edits not yet saved; an open document merges the
    /// change instead, as `presentedItemDidChange` does (D114, D409). `mergeFromDisk` reads
    /// the file itself.
    public nonisolated override func revert(toContentsOf url: URL, completionHandler: ((Bool) -> Void)? = nil) {
        nonisolated(unsafe) let (me, done) = (self, completionHandler)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard url == me.fileURL, me.diskBase != nil, me.lockedFiles == nil else {
                    return me.revertReplacing(url) { done?($0) }
                }
                me.mergeFromDisk()
                // What a revert records, so the file doesn't read as changed again.
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                me.fileModificationDate = values?.contentModificationDate
                done?(true)
            }
        }
    }

    private func revertReplacing(_ url: URL, _ done: @escaping @Sendable (Bool) -> Void) {
        super.revert(toContentsOf: url, completionHandler: done)
    }

    /// While it's locked nothing is merged, but what the unlock and the next save do follows from it
    /// (OPN-514).
    /// While a save is under way it isn't known yet which contents the change was made to, and what was deleted
    /// here since could come back: the merge waits for the save's end, and nothing is sent off this device.
    public func mergeFromDisk() {
        mergeWaits = lockedFiles == nil && store.fileBase.isSaving
        guard !mergeWaits else { return SessionFile.willRead(store) }
        take(fileOnDisk())
    }
    private var mergeWaits = false
    /// The saves that were asked for meanwhile.
    private var afterMerge: [@MainActor () -> Void] = []

    /// What the document's own file holds now. Never waits for a save (`SessionFile.look`).
    private func fileOnDisk() -> SessionFile.OnDisk {
        let found = SessionFile.look(store, at: fileURL) { [weak self] in self?.mergeFromDisk() }
        look = found.look
        return found.file
    }

    /// The file as it was just before it was last looked into.
    private var look: SessionFile.KnownFile?

    private func take(_ file: SessionFile.OnDisk) {
        if let sealed = lockedFiles {
            if let files = SessionFile.changedWhileLocked(store, file, held: .asRead, sealed: sealed) {
                lockedFiles = files
                SessionFile.knows(store, look)
            }
            return
        }
        guard let base = diskBase else { return }
        let before = store.ai.fileDoubt
        if let disk = SessionFile.changed(store, file) {
            SessionFile.knows(store, look)
            return merge(disk, base: base)
        }
        filePasswordHint = SessionFile.passwordHint(file)
        // As it is, it can't be read: that's all there is to know of it.
        if store.ai.fileDoubt == .unread { SessionFile.knows(store, look) }
        guard store.isHeld else { return }
        // What's here can't be saved meanwhile.
        writeSnapshot()
        // A file that's still to be downloaded, or written, may be here in a moment: that's said when the map is
        // closed.
        if store.wantsFilePassword, before != store.ai.fileDoubt { onHeld?() }
    }

    /// The canvas the window shows (its model sets it): a change made elsewhere leaves the person
    /// there (D882).
    var canvasInView: () -> CanvasID? = { nil }
    private var focus: CanvasID { canvasInView() ?? store.model.canvasOrder.first ?? "c1" }

    func merge(_ disk: DocumentModel, base: DocumentModel) {
        let wasClean = !hasUnsavedChanges
        let change = SessionFile.diskChanged(store, disk, base: base, focus: focus)
        guard change != .nothing else { return }
        diskBase = disk
        // Chats alone are in the panel, and there's nothing to undo (OPN-410). A view-only session copy
        // can't take the change to the map: the session kept it and said so.
        guard case .merged(let conflicts) = change else { return }
        if wasClean && conflicts.isEmpty { updateChangeCount(.done) }
        onMerged?(conflicts)
    }

    /// iCloud kept other devices' versions of this document: each is merged in, then the
    /// conflict is resolved (M45's three-way merge, against what was last read here).
    public func resolveConflicts() {
        // Nor while nothing can be saved: they'd be gone before what they hold was in the file (OPN-514).
        guard lockedFiles == nil, store.saveRefusal == nil else { return }
        guard !(NSFileVersion.unresolvedConflictVersionsOfItem(at: fileURL) ?? []).isEmpty else { return }
        // A view-only session copy can't take them (D377): they stay iCloud's (OPN-63).
        if let s = store.collab as? CollabSession, !s.canEdit {
            onNotice?(Loc.t("This session is view only: the conflicting versions stay as they are"))
            return
        }
        // Nor can a read-only document (OPN-297): it's never saved.
        if store.readOnlyMessage != nil {
            onNotice?(Loc.t("This document is read only: the conflicting versions stay as they are"))
            return
        }
        // Shared with the tests: only versions read and merged are resolved, and they're
        // removed only when a fresh list has nothing else (OPN-302).
        var unloaded = false
        let conflicts = ConflictCopies.mergeVersions(
            of: fileURL, into: store, base: diskBase ?? store.model, focus: focus,
            read: { u in
                let contents: Any? = isJSON ? try? Data(contentsOf: u) : try? FileWrapper(url: u, options: [.immediate])
                guard let contents,
                    case .open(let m)? = try? Self.read(contents, name: fileURL.lastPathComponent, key: cryptoKey)
                else { return nil }
                return m
            }, unloaded: { _ in unloaded = true })
        updateChangeCount(.done)
        onMerged?(conflicts)
        // One that would make the document read-only stays iCloud's (OPN-297).
        if unloaded {
            onNotice?(Loc.t("An iCloud version has a diagram type that didn’t load · it stays as it is"))
        }
    }

    /// Saving or reading failed (the screen shows it).
    public var onError: ((String) -> Void)?
    /// The open document's file was given another password elsewhere, and that is needed.
    public var onHeld: (() -> Void)?
    /// The open document locked, and its password is needed.
    public var onLocked: (() -> Void)?
    /// Something to tell the person that isn't an error (a toast).
    public var onNotice: ((String) -> Void)?

    public nonisolated override func handleError(_ error: any Error, userInteractionPermitted: Bool) {
        super.handleError(error, userInteractionPermitted: userInteractionPermitted)
        // The password is asked for instead, or the save is tried again (`save`).
        if error is SessionFile.AnotherPassword || error is SessionFile.ChangedMeanwhile { return }
        let text = error.localizedDescription
        nonisolated(unsafe) let me = self
        DispatchQueue.main.async { MainActor.assumeIsolated { me.onError?(text) } }
    }
}

/// `UIDocument` calls its subclass on the main thread without saying so to Swift; this
/// asserts it and carries the (non-Sendable) result out, as the Mac's `onMain` does.
nonisolated func onMain<T>(_ body: @MainActor () throws -> T) throws -> T {
    nonisolated(unsafe) var result: Result<T, any Error>?
    MainActor.assumeIsolated {
        do { result = .success(try body()) } catch { result = .failure(error) }
    }
    switch result! {
    case .success(let v): return v
    case .failure(let e): throw e
    }
}
#endif
