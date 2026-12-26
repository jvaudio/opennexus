import AppKit
import Foundation
import NexusFormat
import ObjectiveC
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// The Mac's document as far as Duplicate and Save As go: `NexusDocument` reads and writes like this.
final class CopiedDocument: SavingDocument {
    nonisolated override class var autosavesInPlace: Bool { true }
    /// The id each window had as it opened.
    static var opened: [String?] = []
    /// The password the Keychain knows, if any.
    static var remembered: PackageCrypto.Key?
    static var failing = false
    /// The contents are made, and what's kept is copied; writing them fails.
    static var failingToWrite = false
    static var prefs = Preferences.isolated()
    /// What the person answers when closing loses chats, and how often they were asked.
    static var losesChats = false
    static var asked = 0
    static var chats: URL?
    static var snapshots: URL?

    var id: String? {
        if case .string(let s)? = store.model.manifestExtra["documentID"] { s } else { nil }
    }

    override func makeWindowControllers() { Self.opened.append(id) }

    override var chatPrefs: Preferences { Self.prefs }

    /// AppKit may ask outside the test's task, as for the contents.
    override var losesChatsOnClosing: Bool {
        ChatStore.$testDirectory.withValue(Self.chats) {
            SnapshotStore.$testBase.withValue(Self.snapshots) { super.losesChatsOnClosing }
        }
    }

    override func askToLoseChats(_ answer: @escaping @MainActor (Bool) -> Void) {
        Self.asked += 1
        answer(Self.losesChats)
    }

    /// What `canClose` answers, as a window's close button hears it.
    func mayClose() async -> Bool {
        // System Settings › "Ask to keep changes when closing documents" would have AppKit ask too, and wait
        // for an answer: it's off for this process, whatever the person running the tests has chosen.
        let defaults = UserDefaults.standard
        let before = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(
            before.merging(["NSCloseAlwaysConfirmsChanges": false]) { $1 }, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(before, forName: UserDefaults.argumentDomain) }
        let asker = CloseAsker()
        return await withCheckedContinuation { done in
            asker.answered = { done.resume(returning: $0) }
            canClose(
                withDelegate: asker, shouldClose: #selector(CloseAsker.document(_:shouldClose:contextInfo:)),
                contextInfo: nil)
        }
    }

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        if Self.failing { throw CocoaError(.fileWriteOutOfSpace) }
        if let lockedFiles { return NexusPackage.directoryWrapper(from: lockedFiles) }
        // AppKit may ask outside the test's task, whose folders would be the app's own.
        let doc = ChatStore.$testDirectory.withValue(Self.chats) {
            SnapshotStore.$testBase.withValue(Self.snapshots) {
                SessionFile.modelForSaving(store, documentID: id ?? "", fileURL: fileURL, prefs: Self.prefs)
            }
        }
        if Self.failingToWrite { throw CocoaError(.fileWriteOutOfSpace) }
        let files = NexusPackage.files(for: doc)
        return NexusPackage.directoryWrapper(
            from: try store.fileSeal.key.map { try PackageCrypto.encrypt(files, with: $0) } ?? files)
    }

    nonisolated override func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        let files = NexusPackage.flatten(fileWrapper)
        try MainActor.assumeIsolated {
            guard PackageCrypto.isEncrypted(files) else {
                return SessionFile.read(store, try NexusPackage.read(files: files))
            }
            guard let key = Self.remembered else {
                lockedFiles = files
                return SessionFile.openedLocked(store)
            }
            let doc = try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key))
            SessionFile.read(store, doc, key: key, fileURL: fileURL)
        }
    }

    func unlock(_ key: PackageCrypto.Key) throws {
        let files = try PackageCrypto.decrypt(try #require(lockedFiles), with: key)
        lockedFiles = nil
        SessionFile.unlocked(store, try NexusPackage.read(files: files), key: key, fileURL: fileURL)
    }
}

final class CloseAsker: NSObject {
    var answered: ((Bool) -> Void)?
    @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        answered?(shouldClose)
    }
}

/// OPN-387, D876: where the app knows a document is a copy, it has an id of its own at once, and
/// nothing kept beside the original changes.
@MainActor
@Suite(.serialized) struct NewCopyTests {
    static let type = SavePathTests.type
    let root = FileManager.default.temporaryDirectory.appending(path: "copies-\(UUID().uuidString)")
    let id = "doc-original"

    var chat: AIChat {
        var c = AIChat(id: "kept", title: "Kept on this device")
        c.messages = [AIMessage(role: "user", text: "What about pricing?")]
        return c
    }

    /// Runs with chats and snapshots in the test's folder, and AppKit making `CopiedDocument`s (a
    /// test process has no Info.plist to say so).
    func inFolder(_ body: () async throws -> Void) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        CopiedDocument.prefs = Preferences.isolated()
        CopiedDocument.prefs.set("privacy.keepChats", "mac")
        CopiedDocument.opened = []
        CopiedDocument.remembered = nil
        CopiedDocument.failing = false
        CopiedDocument.failingToWrite = false
        (CopiedDocument.losesChats, CopiedDocument.asked) = (false, 0)
        let classFor: @convention(block) (AnyObject, NSString) -> AnyClass? = { _, _ in CopiedDocument.self }
        let typeOf: @convention(block) (AnyObject, NSURL, UnsafeMutableRawPointer?) -> NSString? = { _, _, _ in
            "com.opennexus.document"
        }
        let undo = [
            try swap(
                #selector(NSDocumentController.documentClass(forType:)), unsafeBitCast(classFor, to: AnyObject.self)),
            try swap(
                #selector(NSDocumentController.typeForContents(of:)), unsafeBitCast(typeOf, to: AnyObject.self)),
        ]
        (CopiedDocument.chats, CopiedDocument.snapshots) = (root.appending(path: "Chats"), root)
        defer {
            undo.forEach { $0() }
            try? FileManager.default.removeItem(at: root)
        }
        try await ChatStore.$testDirectory.withValue(root.appending(path: "Chats")) {
            try await SnapshotStore.$testBase.withValue(root) { try await body() }
        }
    }

    /// Puts `block` in place of one of `NSDocumentController`'s methods; returns what puts it back.
    func swap(_ name: Selector, _ block: AnyObject) throws -> () -> Void {
        let method = try #require(class_getInstanceMethod(NSDocumentController.self, name))
        let old = method_setImplementation(method, imp_implementationWithBlock(block))
        return { method_setImplementation(method, old) }
    }

    /// The original, saved with a chat and a snapshot kept beside it, open from its file.
    func original(_ key: PackageCrypto.Key? = nil) throws -> CopiedDocument {
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(id)
        m.encrypted = key != nil
        ChatStore.save([chat], documentID: id, seal: key.map(FileSeal.key) ?? .plain)
        try SnapshotStore.write(NexusPackage.files(for: m), documentID: id, topics: 1, key: key)
        var files = NexusPackage.files(for: m)
        if let key { files = try PackageCrypto.encrypt(files, with: key) }
        let url = root.appending(path: "Launch plan.nexus")
        try NexusPackage.directoryWrapper(from: files).write(to: url, options: .atomic, originalContentsURL: nil)
        CopiedDocument.remembered = key
        let doc = try CopiedDocument(contentsOf: url, ofType: Self.type)
        #expect(doc.id == id && doc.store.model.chats == [chat])
        return doc
    }

    /// Everything kept for the original.
    func kept() -> [String: Data] {
        var out: [String: Data] = [:]
        let items = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        for case let url as URL in items?.allObjects ?? [] where url.path.contains(id) {
            if let data = try? Data(contentsOf: url) { out[url.path] = data }
        }
        return out
    }

    func save(_ doc: NSDocument, to url: URL, _ operation: NSDocument.SaveOperationType) async -> (any Error)? {
        await withCheckedContinuation { c in
            doc.save(to: url, ofType: Self.type, for: operation) { c.resume(returning: $0) }
        }
    }

    // MARK: Captures that waited (OPN-507)

    /// A map opened with its remembered password is read before AppKit says where it lies: the capture that
    /// waited for it goes in all the same, unasked. A copy of its file, opened the same way, is asked about.
    @Test(arguments: [false, true]) func aCaptureGoesIntoAMapOpenedWithItsRememberedPassword(
        _ copied: Bool
    ) async throws {
        try await inFolder {
            let key = PackageCrypto.derive(password: "Correct horse", info: PackageCrypto.newInfo(hint: nil))
            let first = try original(key)
            let url = try #require(first.fileURL)
            first.close()
            let waiting = WaitingCaptures(folder: root.appending(path: "Waiting"), secrets: MemorySecrets())
            let closed = DocumentStore(unread: .blank())
            let sealed = NexusPackage.flatten(try FileWrapper(url: url, options: .immediate))
            let idea = [CaptureComposer.Item(text: "Call the notary")]
            #expect(waiting.land(idea, in: closed, at: url, locked: sealed) == .waits)
            let place = copied ? root.appending(path: "Launch plan copy.nexus") : url
            if copied { try FileManager.default.copyItem(at: url, to: place) }
            let doc = try WaitingCaptures.$current.withValue(waiting) {
                try CopiedDocument(contentsOf: place, ofType: Self.type)
            }
            let texts = doc.store.model.orderedCanvases[0].nodes.values.map(\.text)
            #expect(texts.contains("Call the notary") == !copied)
            #expect(doc.store.askedCaptures.count == (copied ? 1 : 0) && doc.store.readingFrom == nil)
            doc.close()
        }
    }

    // MARK: Duplicate

    /// File › Duplicate, through AppKit: the window opens with an id of its own and the original's
    /// chats. A password, and no chats, on the duplicate leave what's kept for the original as it is.
    @Test func aDuplicateHasAnIdOfItsOwn() async throws {
        try await inFolder {
            let doc = try original()
            let before = kept()
            #expect(before.count >= 2)
            let copy = try #require(try doc.duplicate() as? CopiedDocument)
            defer { copy.close() }
            #expect(copy.fileURL == nil)
            let own = try #require(copy.id)
            #expect(own != id && doc.id == id)
            #expect(CopiedDocument.opened == [own], "before its window opened")
            #expect(copy.store.model.chats == [chat])
            #expect(SnapshotStore.list(documentID: own).isEmpty, "chats only")
            let key = CollabMac.key()
            SessionFile.passwordChanged(copy.store, to: key, fileURL: nil)
            copy.store.updateDocument { $0.chats = [] }
            let url = root.appending(path: "Launch plan copy.nexus")
            #expect(await save(copy, to: url, .saveAsOperation) == nil)
            #expect(copy.id == own, "a first save isn't Save As")
            #expect(kept() == before)
            let files = NexusPackage.flatten(try FileWrapper(url: url, options: .immediate))
            let read = try NexusPackage.read(files: try PackageCrypto.decrypt(files, with: key))
            #expect(read.manifestExtra["documentID"] == .string(own))
        }
    }

    /// The duplicate of a document whose password isn't remembered opens locked, and has its own id
    /// once it's unlocked.
    @Test func aLockedDuplicateHasAnIdOfItsOwnOnceUnlocked() async throws {
        try await inFolder {
            let key = CollabMac.key()
            let doc = try original(key)
            CopiedDocument.remembered = nil
            let copy = try #require(try doc.duplicate() as? CopiedDocument)
            defer { copy.close() }
            #expect(copy.lockedFiles != nil)
            // Making the duplicate's contents sealed the original's own chats again.
            let before = kept()
            try copy.unlock(key)
            #expect(copy.id != nil && copy.id != id)
            #expect(copy.store.model.chats == [chat])
            #expect(kept() == before)
        }
    }

    // MARK: Save As

    /// Save As, through AppKit: the new file has an id of its own, the one left behind keeps its id
    /// and everything beside it.
    @Test func saveAsGivesTheNewFileAnIdOfItsOwn() async throws {
        try await inFolder {
            let doc = try original()
            defer { doc.close() }
            let (from, before) = (try #require(doc.fileURL), kept())
            let url = root.appending(path: "Other plan.nexus")
            #expect(await save(doc, to: url, .saveAsOperation) == nil)
            #expect(doc.fileURL?.lastPathComponent == "Other plan.nexus")
            let own = try #require(doc.id)
            #expect(own != id)
            #expect(try NexusPackage.read(from: url).manifestExtra["documentID"] == .string(own))
            #expect(try NexusPackage.read(from: from).manifestExtra["documentID"] == .string(id))
            #expect(ChatStore.load(documentID: own, seal: .plain) == [chat])
            #expect(kept() == before)
            // Saving it again is no Save As.
            #expect(await save(doc, to: url, .saveOperation) == nil)
            #expect(doc.id == own)
        }
    }

    /// A Save As that fails leaves the window with its file, and so with its id.
    @Test func aFailedSaveAsKeepsTheId() async throws {
        try await inFolder {
            let doc = try original()
            defer { doc.close() }
            CopiedDocument.failing = true
            #expect(await save(doc, to: root.appending(path: "Other plan.nexus"), .saveAsOperation) != nil)
            #expect(doc.id == id)
        }
    }

    /// A second file's Save As fails once what's kept was copied for the new file. The next save, of the file
    /// it is or as another, still takes the snapshots and chats along (review of #122).
    @Test(arguments: [NSDocument.SaveOperationType.saveOperation, .saveAsOperation])
    func aFailedSaveAsOfASecondFileLeavesNothingBehind(_ next: NSDocument.SaveOperationType) async throws {
        try await inFolder {
            let doc = try original()
            defer { doc.close() }
            CollabCenter.separate(doc.store, from: id)
            let own = try #require(doc.id)
            let before = kept()
            CopiedDocument.failingToWrite = true
            #expect(await save(doc, to: root.appending(path: "Other plan.nexus"), .saveAsOperation) != nil)
            #expect(doc.id == own)
            CopiedDocument.failingToWrite = false
            let url = next == .saveOperation ? try #require(doc.fileURL) : root.appending(path: "Third plan.nexus")
            #expect(await save(doc, to: url, next) == nil)
            let saved = try #require(doc.id)
            #expect(saved != id && (saved == own) == (next == .saveOperation))
            #expect(SnapshotStore.list(documentID: saved).count == 1)
            #expect(ChatStore.load(documentID: saved, seal: .plain) == [chat])
            #expect(kept() == before)
        }
    }

    // MARK: A locked window that reads its file again (D880)

    enum Reverted: CaseIterable { case plain, remembered }

    /// A window locked, then Revert To Saved reads a file that's plain now, or one whose password the
    /// Keychain knows. The window shows it, and what's typed next is what the file holds after a save.
    @Test(arguments: Reverted.allCases) func editsAfterALockedWindowRevertsReachTheFile(_ to: Reverted) async throws {
        try await inFolder {
            let key = CollabMac.key()
            let doc = try original(key)
            defer { doc.close() }
            let url = try #require(doc.fileURL)
            func write(_ model: DocumentModel, _ key: PackageCrypto.Key?) throws {
                var files = NexusPackage.files(for: model)
                if let key { files = try PackageCrypto.encrypt(files, with: key) }
                try FileManager.default.removeItem(at: url)
                try NexusPackage.directoryWrapper(from: files)
                    .write(to: url, options: .atomic, originalContentsURL: nil)
            }
            let saved = doc.store.model
            doc.lockedFiles = try PackageCrypto.encrypt(NexusPackage.files(for: saved), with: key)
            SessionFile.locked(doc.store, placeholder: .blank())
            // A file that can't be read leaves the window locked, with what it holds.
            #expect(throws: (any Error).self) {
                try doc.revert(toContentsOf: root.appending(path: "Missing.nexus"), ofType: Self.type)
            }
            #expect(doc.lockedFiles != nil)
            try write(saved, to == .plain ? nil : key)
            try doc.revert(toContentsOf: url, ofType: Self.type)
            #expect(doc.lockedFiles == nil)
            doc.fileModificationDate =
                try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let pricing = try #require(
                doc.store.model.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
            doc.store.replace(with: editedFile(doc.store.model, pricing, "Pricing (after the revert)"))
            #expect(await save(doc, to: url, .saveOperation) == nil)
            var files = NexusPackage.flatten(try FileWrapper(url: url, options: .immediate))
            #expect(PackageCrypto.isEncrypted(files) == (to == .remembered))
            if to == .remembered { files = try PackageCrypto.decrypt(files, with: key) }
            let read = try NexusPackage.read(files: files)
            #expect(read.canvases["c1"]?.nodes[pricing]?.text == "Pricing (after the revert)")
        }
    }

    // MARK: A snapshot opened as a copy

    @Test func aPlainSnapshotOpenedAsACopyHasAnIdOfItsOwn() async throws {
        try await inFolder {
            let doc = try original()
            defer { doc.close() }
            let before = kept()
            for front in [doc.store, nil] {
                let copy = DocumentStore(model: .blank())
                try SnapshotCopy.fill(copy, from: try #require(SnapshotStore.list(documentID: id).first), open: front)
                guard case .string(let own)? = copy.model.manifestExtra["documentID"] else {
                    Issue.record("no id")
                    return
                }
                #expect(own != id && copy.fileSeal.key == nil)
                #expect(copy.model.canvases == doc.store.model.canvases)
                try SnapshotStore.write(NexusPackage.files(for: copy.model), documentID: own, topics: 1)
                ChatStore.save([], documentID: own, seal: .plain)
            }
            #expect(kept() == before)
        }
    }

    // MARK: Bookmarks (for the place rule, D876)

    /// What the place rule will rest on: a bookmark follows a package renamed or moved while closed,
    /// also after a save has replaced it, if the bookmark was made again then.
    @Test func aBookmarkFollowsARenamedAndMovedPackage() throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let url = root.appending(path: "Plan.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        let mark = try url.bookmarkData()
        func resolved(_ b: Data) throws -> String {
            var stale = false
            return try URL(resolvingBookmarkData: b, bookmarkDataIsStale: &stale).resolvingSymlinksInPath().path
        }
        let renamed = root.appending(path: "Renamed.nexus")
        try fm.moveItem(at: url, to: renamed)
        #expect(try resolved(mark) == renamed.resolvingSymlinksInPath().path)
        let moved = root.appending(path: "Folder").appending(path: "Moved.nexus")
        try fm.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: renamed, to: moved)
        #expect(try resolved(mark) == moved.resolvingSymlinksInPath().path)
        // With another file where the first was, that one is found: the place rule can't go by the
        // bookmark alone.
        try CollabMac.write(launchPlanDocument(), to: url)
        #expect(try resolved(mark) == url.resolvingSymlinksInPath().path)
    }
}
