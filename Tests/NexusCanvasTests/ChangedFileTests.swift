import AppKit
import Foundation
import NexusAI
import NexusCore
import NexusFormat
import Testing

@testable import NexusCanvas

/// The Mac's document as far as its file goes: `NexusDocument` reads, writes, locks and unlocks like this.
final class PlanDocument: FileBaseDocument {
    static let type = "com.opennexus.document"
    nonisolated override class var autosavesInPlace: Bool { true }
    let prefs = Preferences.isolated()
    /// Runs once the next save has made its contents, and before they're in the file's place.
    var duringSave: (() throws -> Void)?

    /// How often the file's new password was asked for.
    private(set) var asked = 0
    override func askForFilePassword() -> Bool {
        asked += 1
        return false
    }

    /// AppKit saves by itself, or shows an alert of its own, only when a person is there: a test left with an
    /// edited document would have it wait for a click.
    override func scheduleAutosaving() {}
    override func presentError(_ error: any Error) -> Bool { false }

    /// Runs `body`, which may ask AppKit or the system for the file, on the main thread. If that comes to wait for
    /// itself, no time limit of a test's ends it, and the machine that runs the tests is held: the process ends.
    static func watched<T>(_ body: () throws -> T) rethrows -> T {
        let watch = DispatchWorkItem { fatalError("the main thread waits for the main thread") }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: watch)
        defer { watch.cancel() }
        return try body()
    }

    /// The tests say when the file is looked at again, as `NexusDocument` does in place of AppKit's revert.
    nonisolated override func presentedItemDidChange() {}

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        let files = try lockedFiles ?? packaged()
        let meanwhile = duringSave
        duringSave = nil
        try meanwhile?()
        return NexusPackage.directoryWrapper(from: files)
    }

    /// As AppKit reads it, from its place (`read(from:ofType:)`); without a password.
    nonisolated override func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        let doc = try NexusPackage.read(files: NexusPackage.flatten(fileWrapper))
        MainActor.assumeIsolated {
            SessionFile.read(store, doc)
            fileBase.read(doc)
        }
    }

    func packaged() throws -> [String: Data] {
        prefs.set("privacy.keepChats", "document")
        let files = NexusPackage.files(
            for: SessionFile.modelForSaving(store, documentID: "doc-changed", fileURL: fileURL, prefs: prefs))
        return try store.fileSeal.key.map { try PackageCrypto.encrypt(files, with: $0) } ?? files
    }

    /// The file is read: with `key`, or it's left locked.
    func open(_ url: URL, _ key: PackageCrypto.Key? = nil) throws {
        fileURL = url
        fileType = Self.type
        let files = NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate]))
        guard key != nil || !PackageCrypto.isEncrypted(files) else {
            lockedFiles = files
            held = .asRead
            store.ai.contentSealed()
            return SessionFile.openedLocked(store)
        }
        let doc = try NexusPackage.read(files: try key.map { try PackageCrypto.decrypt(files, with: $0) } ?? files)
        SessionFile.read(store, doc, key: key, fileURL: url)
        fileBase.read(doc)
        noteDate()
    }

    /// AppKit asks before it saves over a file with another date than it knows.
    func noteDate() {
        fileModificationDate = try? fileURL?.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
    }

    /// The idle lock. `held`: whether the save it starts has reached the file.
    func lock(_ held: HeldContent) throws {
        lockedFiles = try packaged()
        self.held = held
        SessionFile.locked(store, placeholder: .blank(), fileURL: fileURL)
    }

    func title(_ title: String) {
        store.commitDocument("Edit", focus: "c1") { $0.canvases["c1"]?.title = title }
        updateChangeCount(.changeDone)
    }

    /// A save as AppKit makes it, once it has ended.
    func saved(_ url: URL? = nil, _ operation: NSDocument.SaveOperationType = .autosaveInPlaceOperation)
        async throws
    {
        let place = try #require(url ?? fileURL)
        let error: (any Error)? = await withCheckedContinuation { done in
            Self.watched { save(to: place, ofType: Self.type, for: operation) { done.resume(returning: $0) } }
        }
        if let error { throw error }
    }
}

/// OPN-514: a document's file changed on another device while the document was locked, or came back with
/// another password. The AI lock in it isn't missed, no request may leave the device before it's known, and no
/// save goes over it.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(10))) struct ChangedFileTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "changed-\(UUID().uuidString)")
    var url: URL { root.appending(path: "Plan.nexus") }

    static func key(_ password: String) -> PackageCrypto.Key {
        PackageCrypto.derive(password: password, info: PackageCrypto.newInfo(hint: nil))
    }

    static func plan() -> DocumentModel {
        var m = DocumentModel(canvases: [Canvas(id: "c1", title: "Plan", rootText: "Plan")])
        m.manifestExtra["documentID"] = .string("doc-changed")
        return m
    }

    /// Runs with what's kept beside documents in the test's folder.
    func inFolder(_ body: () async throws -> Void) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await ChatStore.$testDirectory.withValue(root.appending(path: "Chats")) {
            try await SnapshotStore.$testBase.withValue(root.appending(path: "Snapshots")) { try await body() }
        }
    }

    /// Another device writes the file.
    func write(_ m: DocumentModel, _ key: PackageCrypto.Key?) throws {
        var files = NexusPackage.files(for: m)
        if let key { files = try PackageCrypto.encrypt(files, with: key) }
        try? FileManager.default.removeItem(at: url)
        try NexusPackage.directoryWrapper(from: files).write(to: url, options: .atomic, originalContentsURL: nil)
    }

    /// The same, with the AI lock turned on there, and the canvas called `title`.
    func lockElsewhere(_ title: String = "Plan", with key: PackageCrypto.Key?) throws {
        var m = Self.plan()
        m.aiLocalOnly = true
        m.canvases["c1"]?.title = title
        try write(m, key)
    }

    func files() throws -> [String: Data] {
        NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate]))
    }

    func inFile(_ key: PackageCrypto.Key?) throws -> DocumentModel {
        try NexusPackage.read(files: try key.map { try PackageCrypto.decrypt(files(), with: $0) } ?? files())
    }

    func title(_ m: DocumentModel) -> String? { m.canvases["c1"]?.title }

    /// Every value that the providers could have read of the lock from now on.
    final class Seen { var values: [Bool?] = [] }
    func watch(_ store: DocumentStore) -> Seen {
        let seen = Seen()
        store.ai.onPublish = { seen.values.append($0) }
        return seen
    }

    // MARK: Changed while it was locked

    /// The file gained the lock while the window asked for its password, whether the window had just opened
    /// or had locked by itself, and whether or not the file presenter's word of it came. Unlocked, it holds
    /// what the file holds; at no moment could a request have left the device; and the next save keeps it.
    @Test(arguments: [HeldContent.asRead, .saved, .unsaved], [true, false])
    func aLockGainedWhileLockedIsThereAtTheUnlock(_ held: HeldContent, _ told: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, held == .asRead ? nil : key)
            if held != .asRead { try doc.lock(held) }
            try lockElsewhere("Changed elsewhere", with: key)
            if told { #expect(doc.takeFile(doc.fileOnDisk(), focus: "c1") == nil) }
            let seen = watch(doc.store)
            #expect(try doc.openLocked(password: "Correct horse", focus: "c1") != nil)
            #expect(doc.lockedFiles == nil && !doc.store.isLocked)
            #expect(!seen.values.contains(false), "\(seen.values)")
            #expect(doc.store.model.aiLocalOnly && !doc.store.ai.allowsCloud && doc.store.ai.fileDoubt == nil)
            #expect(title(doc.store.model) == "Changed elsewhere")
            doc.title("Edited here")
            try await doc.saved()
            #expect(try inFile(key).aiLocalOnly && title(inFile(key)) == "Edited here")
        }
    }

    /// The same when the lock is all that the file gained: the map in it is the one the window held.
    @Test(arguments: [HeldContent.asRead, .saved, .unsaved], [true, false])
    func onlyTheLockGainedWhileLockedIsThereAtTheUnlock(_ held: HeldContent, _ told: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, held == .asRead ? nil : key)
            if held != .asRead { try doc.lock(held) }
            try lockElsewhere(with: key)
            if told { _ = doc.takeFile(doc.fileOnDisk(), focus: "c1") }
            let seen = watch(doc.store)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            #expect(!seen.values.contains(false), "\(seen.values)")
            #expect(doc.store.model.aiLocalOnly && !doc.store.ai.allowsCloud && doc.store.ai.fileDoubt == nil)
            doc.title("Edited here")
            try await doc.saved()
            #expect(try inFile(key).aiLocalOnly && title(inFile(key)) == "Edited here")
        }
    }

    /// The lock was in the file, and was turned off here. The idle lock's save put that into the file, though no
    /// word of it came, and another device turned the lock on again: it isn't taken for the one from before.
    @Test func aLockTurnedOnAgainWhileLockedIsThereAtTheUnlock() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try lockElsewhere(with: key)
            let doc = PlanDocument()
            try doc.open(url, key)
            #expect(doc.store.setAILocalOnly(false) && doc.store.ai.allowsCloud)
            try doc.lock(.unsaved)
            try write(Self.plan(), key)
            try lockElsewhere(with: key)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            #expect(doc.store.model.aiLocalOnly && !doc.store.ai.allowsCloud)
        }
    }

    /// The idle lock's save didn't reach the file: what was edited here and what the file gained are both in
    /// the window after the unlock.
    @Test func editsThatWereNotSavedMeetTheChangedFile() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            var m = Self.plan()
            m.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
            m.canvasOrder.append("c2")
            try write(m, key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            try doc.lock(.unsaved)
            m.aiLocalOnly = true
            m.canvases["c2"]?.title = "Risks, changed elsewhere"
            try write(m, key)
            let there = try files()
            // The save that was still to come doesn't go over it.
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            await #expect(throws: (any Error).self) { try await doc.saved() }
            #expect(try files() == there)
            let seen = watch(doc.store)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            #expect(!seen.values.contains(false) && doc.store.model.aiLocalOnly)
            #expect(title(doc.store.model) == "Edited here")
            #expect(doc.store.model.canvases["c2"]?.title == "Risks, changed elsewhere")
            try await doc.saved()
            #expect(try inFile(key).aiLocalOnly && title(inFile(key)) == "Edited here")
        }
    }

    /// What a locked window holds was in its file: a save has nothing to write, and doesn't put the older
    /// file back.
    @Test func aLockedWindowPutsNoOlderFileBack() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url)
            try lockElsewhere(with: key)
            let there = try files()
            try await doc.saved()
            #expect(try files() == there)
        }
    }

    /// Nothing changed: no lock comes from being unlocked, the document may use the cloud as before, and there
    /// was no moment at which it could before the file had been looked at.
    @Test(arguments: [HeldContent.asRead, .saved, .unsaved])
    func anUnchangedFileLocksNothing(_ held: HeldContent) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, held == .asRead ? nil : key)
            if held != .asRead { try doc.lock(held) }
            let opened = try #require(try doc.openLocked(password: "Correct horse", focus: "c1"))
            #expect(opened.1 == nil, "nothing to tell the person")
            #expect(doc.store.ai.allowsCloud && !doc.store.model.aiLocalOnly && doc.store.saveRefusal == nil)
            // No other password is wanted, so none is taken.
            #expect(try doc.openFile(password: "Other", focus: "c1").0 == nil)
            #expect(doc.store.fileSeal.key?.info == key.info)
        }
    }

    /// A file that is gone has no lock to lose; one that is there and can't be read may have one. The person
    /// can turn that off; saved meanwhile, the file has the lock, and the window too.
    @Test(arguments: [true, false]) func aFileThatCantBeReadCountsAsLocked(_ turnedOff: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let gone = PlanDocument()
            try gone.open(url)
            let doc = PlanDocument()
            try doc.open(url)
            try FileManager.default.removeItem(at: url)
            _ = try gone.openLocked(password: "Correct horse", focus: "c1")
            #expect(gone.store.ai.allowsCloud && gone.store.ai.fileDoubt == nil)
            try Data("not a document".utf8).write(to: url)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            #expect(title(doc.store.model) == "Plan" && doc.store.saveRefusal == nil)
            #expect(!doc.store.ai.allowsCloud && doc.store.ai.locksCloud && doc.store.ai.fileDoubt == .unread)
            if turnedOff {
                #expect(doc.store.setAILocalOnly(false) && doc.store.ai.allowsCloud)
                return
            }
            #expect(try PackageCrypto.isEncrypted(doc.packaged()))
            #expect(try NexusPackage.read(files: PackageCrypto.decrypt(doc.packaged(), with: key)).aiLocalOnly)
            // A save that ends before the file was read again.
            let ticket = SessionFile.willSave(doc.store, inPlace: true)
            SessionFile.wrote(doc.store, ok: true, ticket: ticket)
            #expect(doc.store.model.aiLocalOnly && doc.store.ai.fileDoubt == nil && !doc.store.ai.allowsCloud)
        }
    }

    /// A locked window whose file was deleted has nothing in a file: a save says that it wrote nothing. The
    /// password opens what the window held, and a save then writes it.
    @Test(arguments: [HeldContent.asRead, .saved]) func aLockedWindowWhoseFileIsGoneSaysItWasntSaved(
        _ held: HeldContent
    ) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, held == .asRead ? nil : key)
            if held != .asRead { try doc.lock(held) }
            try FileManager.default.removeItem(at: url)
            await #expect(throws: (any Error).self) { try await doc.saved(nil, .saveOperation) }
            #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
            doc.noteDate()
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            doc.title("Edited here")
            try await doc.saved(nil, .saveOperation)
            #expect(try title(inFile(key)) == "Edited here")
        }
    }

    /// The file changed while the window was locked, with the password it has, and was then deleted. It may have
    /// had the lock, which the person can turn off, but no other password is wanted, and it can be saved again.
    @Test func aFileThatChangedAndWentWhileLockedCanBeSavedAgain() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            try doc.lock(.unsaved)
            try lockElsewhere(with: key)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            try FileManager.default.removeItem(at: url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            #expect(!doc.store.ai.allowsCloud && doc.store.ai.fileDoubt == .unread && doc.store.saveRefusal == nil)
            doc.noteDate()
            try await doc.saved()
            #expect(try inFile(key).aiLocalOnly && title(inFile(key)) == "Edited here")
        }
    }

    // MARK: What stays in memory

    static let secret = "The merger"

    /// Everything that the document's store holds, and what it takes its file to hold, whatever it's called.
    func held(_ doc: PlanDocument) -> String {
        var all = ""
        dump(doc.store, to: &all)
        dump(doc.fileBase, to: &all)
        return all
    }

    static func chat(_ id: String) -> AIChat {
        var chat = AIChat(id: id, title: "\(secret), \(id)")
        chat.messages = [.init(role: "user", text: "\(secret), asked in \(id)")]
        return chat
    }

    static func secretPlan() -> DocumentModel {
        var m = plan()
        m.canvases["c1"]?.title = secret
        m.chats = [chat("q1")]
        return m
    }

    enum Lock: CaseIterable { case saved, unsaved, inDoubt, revertedToAnotherPassword }

    /// However the document locks, nothing of its map or its chats stays in memory in the clear: not what its
    /// file held, nor what the last save wrote, nor the chats kept on this device. The password brings back
    /// what a merge needs.
    @Test(arguments: Lock.allCases) func nothingOfTheContentStaysAfterALock(_ lock: Lock) async throws {
        try await inFolder {
            let (key, other) = (Self.key("Correct horse"), Self.key("Battery staple"))
            try write(Self.secretPlan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.store.commitDocument("Edit", focus: "c1") {
                $0.canvases["c2"] = Canvas(id: "c2", title: "Added here", rootText: Self.secret)
                $0.canvasOrder.append("c2")
            }
            try await doc.saved()
            doc.store.updateDocument { $0.chats.append(Self.chat("q2")) }
            doc.store.heldChats = ["q2": HeldChat(inFile: Self.chat("q2"))]
            #expect(held(doc).contains(Self.secret), "the test can see it")
            switch lock {
            case .saved: try doc.lock(.saved)
            case .unsaved: try doc.lock(.unsaved)
            case .inDoubt:
                try lockElsewhere(with: other)
                _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
                try doc.lock(.unsaved)
            case .revertedToAnotherPassword:
                try write(Self.secretPlan(), other)
                doc.lockedFiles = try files()
                doc.held = .asRead
                SessionFile.openedLocked(doc.store, inWindow: .blank())
            }
            #expect(doc.store.isLocked && !held(doc).contains(Self.secret))
            #expect(doc.fileBase.model == nil && doc.store.chatsOnDisk == nil && doc.store.savedChats.isEmpty)
            #expect(doc.store.shownChats == nil && doc.store.heldChats.isEmpty)
            let password = lock == .revertedToAnotherPassword ? "Battery staple" : "Correct horse"
            _ = try doc.openLocked(password: password, focus: "c1")
            #expect(title(doc.store.model) == Self.secret && doc.store.model.chats.contains { $0.id == "q1" })
            #expect(doc.fileBase.model.flatMap(title) == Self.secret)
        }
    }

    /// A save whose contents were made before the lock ends after it, or after the unlock too: nothing of it
    /// stays in the clear while the document is locked, and once it's open, what that save wrote is what the
    /// file is taken to hold.
    @Test(arguments: [true, false]) func aSaveThatEndsLateLeavesNothingInTheClear(_ whileLocked: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.store.updateDocument { $0.chats = [Self.chat("q1")] }
            doc.title(Self.secret)
            let save = doc.fileBase.begin(inPlace: true)
            doc.fileBase.writing(save, store: doc.store)
            let written = try doc.packaged()
            try doc.lock(.unsaved)
            if whileLocked {
                doc.fileBase.finished(save, ok: true, store: doc.store, url: url)
            }
            var late = ""
            dump(save, to: &late)
            #expect(!held(doc).contains(Self.secret) && !late.contains(Self.secret))
            // Its place is empty, so that what's known of the file is what the save said.
            try FileManager.default.removeItem(at: url)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            if !whileLocked {
                #expect(doc.fileBase.model.flatMap(title) == "Plan")
                doc.fileBase.finished(save, ok: true, store: doc.store, url: url)
            }
            #expect(doc.fileBase.model.flatMap(title) == Self.secret)
            try NexusPackage.directoryWrapper(from: written).write(
                to: url, options: .atomic, originalContentsURL: nil)
            #expect(doc.takeFile(doc.fileOnDisk(), focus: "c1") == .nothing)
        }
    }

    // MARK: Another password

    /// The file came with another password while the window was locked. The new one opens it, lock and all.
    @Test(arguments: [HeldContent.asRead, .saved], [true, false])
    func theNewPasswordOpensALockedDocument(_ held: HeldContent, _ told: Bool) async throws {
        try await inFolder {
            let (key, other) = (Self.key("Correct horse"), Self.key("Battery staple"))
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, held == .asRead ? nil : key)
            if held != .asRead { try doc.lock(held) }
            try lockElsewhere("Changed elsewhere", with: other)
            if told { _ = doc.takeFile(doc.fileOnDisk(), focus: "c1") }
            let seen = watch(doc.store)
            _ = try doc.openLocked(password: "Battery staple", focus: "c1")
            #expect(!seen.values.contains(false) && doc.store.model.aiLocalOnly)
            #expect(title(doc.store.model) == "Changed elsewhere" && doc.store.saveRefusal == nil)
            #expect(doc.store.fileSeal.key?.info == other.info)
        }
    }

    /// The earlier password still opens what the window held. It's in doubt until the new one is entered.
    @Test func theEarlierPasswordLeavesTheFileInDoubt() async throws {
        try await inFolder {
            let (key, other) = (Self.key("Correct horse"), Self.key("Battery staple"))
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            try doc.lock(.unsaved)
            try lockElsewhere(with: other)
            // The new one alone would lose the edits: said so, and the window stays locked.
            #expect(throws: SessionFile.EarlierPassword.self) {
                try doc.openLocked(password: "Battery staple", focus: "c1")
            }
            #expect(throws: PackageCrypto.CryptoError.wrongPassword) {
                try doc.openLocked(password: "Neither", focus: "c1")
            }
            #expect(doc.lockedFiles != nil && doc.store.isLocked)
            let seen = watch(doc.store)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            #expect(!seen.values.contains(false) && doc.store.ai.fileDoubt == .sealed)
            #expect(title(doc.store.model) == "Edited here" && doc.store.saveRefusal != nil)
            _ = try doc.openFile(password: "Battery staple", focus: "c1")
            #expect(!seen.values.contains(false) && doc.store.model.aiLocalOnly && doc.store.saveRefusal == nil)
            #expect(title(doc.store.model) == "Edited here")
        }
    }

    /// The file of an open document, with a password or without, is replaced by one with another password and
    /// the lock. It isn't passed over: no request may leave the device, nobody can turn that off or change the
    /// password here, and nothing is saved over the file, until the new password opens it. Then the lock is
    /// the window's, its edits are kept, and the file keeps its new password.
    @Test(arguments: [true, false]) func aLockWithANewPasswordHoldsTheOpenDocument(_ hadOne: Bool) async throws {
        try await inFolder {
            let (key, other) = (hadOne ? Self.key("Correct horse") : nil, Self.key("Battery staple"))
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            #expect(doc.store.ai.allowsCloud)
            doc.title("Edited here")
            try lockElsewhere(with: other)
            let there = try files()
            let seen = watch(doc.store)
            #expect(doc.takeFile(doc.fileOnDisk(), focus: "c1") == nil)
            #expect(!doc.store.ai.allowsCloud && doc.store.ai.locksCloud && !doc.store.ai.canChangeLock)
            #expect(!doc.store.setAILocalOnly(false) && doc.store.ai.locksCloud)
            #expect(doc.store.passwordRefusal != nil && title(doc.store.model) == "Edited here")
            for operation in [NSDocument.SaveOperationType.autosaveInPlaceOperation, .saveOperation, .saveAsOperation] {
                await #expect(throws: (any Error).self) { try await doc.saved(nil, operation) }
            }
            #expect(try files() == there && doc.isDocumentEdited)
            #expect(throws: PackageCrypto.CryptoError.wrongPassword) {
                try doc.openFile(password: "Correct horse", focus: "c1")
            }
            #expect(doc.store.ai.fileDoubt == .sealed && doc.store.fileSeal.key?.info == key?.info)
            _ = try doc.openFile(password: "Battery staple", focus: "c1")
            #expect(!seen.values.contains(false), "\(seen.values)")
            #expect(doc.store.model.aiLocalOnly && doc.store.ai.fileDoubt == nil && doc.store.saveRefusal == nil)
            #expect(title(doc.store.model) == "Edited here")
            try await doc.saved()
            #expect(try inFile(other).aiLocalOnly && title(inFile(other)) == "Edited here")
        }
    }

    /// What goes elsewhere meanwhile has the lock: a copy, and the document that Save As makes of the window,
    /// which has no doubt left. The file stays as it is.
    @Test func whatIsSavedElsewhereInDoubtHasTheLock() async throws {
        try await inFolder {
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            try lockElsewhere(with: Self.key("Battery staple"))
            let there = try files()
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let (copy, another) = (root.appending(path: "Copy.nexus"), root.appending(path: "Another.nexus"))
            try await doc.saved(copy, .saveToOperation)
            #expect(try NexusPackage.read(from: copy).aiLocalOnly && doc.store.ai.fileDoubt == .sealed)
            try await doc.saved(another, .saveAsOperation)
            #expect(try NexusPackage.read(from: another).aiLocalOnly && files() == there)
            #expect(doc.store.model.aiLocalOnly && doc.store.ai.fileDoubt == nil && doc.store.saveRefusal == nil)
        }
    }

    /// The file can be read again, as when the other device takes its password back: the doubt is over, and
    /// what the file says holds.
    @Test(arguments: [true, false]) func aFileThatOpensAgainEndsTheDoubt(_ locked: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            try write(Self.plan(), Self.key("Battery staple"))
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            #expect(!doc.store.ai.allowsCloud)
            if locked { try lockElsewhere(with: key) } else { try write(Self.plan(), key) }
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            #expect(doc.store.ai.fileDoubt == nil && doc.store.ai.allowsCloud == !locked)
            #expect(doc.store.model.aiLocalOnly == locked && doc.store.saveRefusal == nil)
        }
    }

    /// An older version is read into the window (Revert To) while its file has another password: that says nothing
    /// of the file, so the document stays in doubt, and nothing goes over the file.
    @Test func anOlderVersionDoesntEndTheDoubt() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let version = try files()
            let doc = PlanDocument()
            try doc.open(url, key)
            try lockElsewhere(with: Self.key("Battery staple"))
            let there = try files()
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let seen = watch(doc.store)
            let read = try #require(try SessionFile.readWithKeyInMemory(doc.store, version, fileURL: url))
            doc.fileBase.read(read)
            #expect(!seen.values.contains(false) && !doc.store.ai.allowsCloud, "\(seen.values)")
            #expect(doc.store.ai.fileDoubt == .sealed && doc.store.saveRefusal != nil)
            doc.title("Edited here")
            await #expect(throws: (any Error).self) { try await doc.saved() }
            #expect(try files() == there)
        }
    }

    /// The file itself is read, with its new password (Revert To Saved, with the password remembered): the doubt
    /// is over, and its lock is the window's. So is the file's lock when an older version without it is read
    /// once the file opens again.
    @Test(arguments: [true, false]) func readingTheFileEndsTheDoubt(_ isTheFile: Bool) async throws {
        try await inFolder {
            let (key, other) = (Self.key("Correct horse"), Self.key("Battery staple"))
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            try lockElsewhere(with: other)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            if !isTheFile { try lockElsewhere(with: key) }
            let seen = watch(doc.store)
            SessionFile.read(
                doc.store, isTheFile ? try inFile(other) : Self.plan(), key: isTheFile ? other : key, fileURL: url)
            #expect(!seen.values.contains(false), "\(seen.values)")
            #expect(doc.store.ai.fileDoubt == nil && doc.store.saveRefusal == nil && doc.store.model.aiLocalOnly)
        }
    }

    /// The file with another password is away for a moment, as while a sync service puts it back: it isn't
    /// forgotten that it has one, and a save doesn't go over it, before it's back or after.
    @Test func aFileWithAnotherPasswordThatIsAwayStaysInDoubt() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            try lockElsewhere(with: Self.key("Battery staple"))
            let there = try files()
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            try FileManager.default.removeItem(at: url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            #expect(doc.store.ai.fileDoubt == .sealed && !doc.store.setAILocalOnly(false))
            await #expect(throws: (any Error).self) { try await doc.saved() }
            #expect(throws: (any Error).self) { try doc.openFile(password: "Battery staple", focus: "c1") }
            try NexusPackage.directoryWrapper(from: there).write(to: url, options: .atomic, originalContentsURL: nil)
            await #expect(throws: (any Error).self) { try await doc.saved() }
            #expect(try files() == there)
            _ = try doc.openFile(password: "Battery staple", focus: "c1")
            #expect(doc.store.model.aiLocalOnly && title(doc.store.model) == "Edited here")
        }
    }

    /// Lets everything that waits for the main thread have its turn.
    func turn() async {
        for _ in 0..<2 { await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } } }
    }

    /// That file is gone for good. What's here can't go in its place, and is said to need another; saved as another
    /// document it's complete, with the lock, and the window is that one's. A copy of it can be made too. The file
    /// that was gone is another document's, should it come back.
    @Test func whatIsHereCanBeSavedElsewhereOnceTheFileIsGone() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            try lockElsewhere(with: Self.key("Battery staple"))
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            try FileManager.default.removeItem(at: url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            await #expect(throws: (any Error).self) { try await doc.saved(nil, .saveOperation) }
            // The same place, however it's written, and also when it's chosen in Save As.
            for name in ["Plan.nexus", "plan.nexus", "../\(root.lastPathComponent)/Plan.nexus"] {
                await #expect(throws: (any Error).self) {
                    try await doc.saved(root.appending(path: name), .saveAsOperation)
                }
            }
            #expect(doc.store.saveRefusal?.contains("Save As") == true)
            let (copy, another) = (root.appending(path: "Copy.nexus"), root.appending(path: "Another.nexus"))
            func content(_ url: URL) throws -> DocumentModel {
                let files = NexusPackage.flatten(try FileWrapper(url: url, options: [.immediate]))
                return try NexusPackage.read(files: PackageCrypto.decrypt(files, with: key))
            }
            doc.noteDate()
            try await doc.saved(copy, .saveToOperation)
            #expect(try content(copy).aiLocalOnly && title(content(copy)) == "Edited here")
            #expect(doc.store.ai.fileDoubt == .sealed)
            try await doc.saved(another, .saveAsOperation)
            #expect(try content(another).aiLocalOnly && title(content(another)) == "Edited here")
            #expect(doc.store.saveRefusal == nil && doc.store.ai.fileDoubt == nil && doc.store.model.aiLocalOnly)
            #expect(try content(another).manifestExtra["documentID"] != Self.plan().manifestExtra["documentID"])
            #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        }
    }

    /// A password set here isn't in the file yet when the window locks. The new one opens the window, nobody is
    /// told of another device, and what the file gained meanwhile is taken; the next save has the new one. The
    /// one from before opens nothing of the window's, and it's said which is wanted.
    @Test(arguments: [true, false], [true, false]) func aPasswordSetHereOutlivesALock(_ hadOne: Bool, _ told: Bool)
        async throws
    {
        try await inFolder {
            let (old, new) = (hadOne ? Self.key("Correct horse") : nil, Self.key("Battery staple"))
            try write(Self.plan(), old)
            let doc = PlanDocument()
            try doc.open(url, old)
            SessionFile.passwordChanged(doc.store, to: new, fileURL: url)
            doc.title("Edited here")
            try doc.lock(.unsaved)
            try lockElsewhere(with: old)
            if told { _ = doc.takeFile(doc.fileOnDisk(), focus: "c1") }
            if hadOne {
                let error = #expect(throws: (any Error).self) {
                    try doc.openLocked(password: "Correct horse", focus: "c1")
                }
                #expect(error.map { !($0 is SessionFile.EarlierPassword) } == true, "that one asks for the wrong one")
            }
            let seen = watch(doc.store)
            _ = try doc.openLocked(password: "Battery staple", focus: "c1")
            #expect(!seen.values.contains(false) && doc.store.model.aiLocalOnly)
            #expect(doc.store.ai.fileDoubt == nil && doc.store.saveRefusal == nil)
            // Once more, before a save.
            try doc.lock(.unsaved)
            _ = try doc.openLocked(password: "Battery staple", focus: "c1")
            #expect(doc.store.ai.fileDoubt == nil && title(doc.store.model) == "Edited here")
            doc.noteDate()
            try await doc.saved()
            #expect(try inFile(new).aiLocalOnly && title(inFile(new)) == "Edited here")
            // It's in the file: the one before is another device's from here on.
            try lockElsewhere(with: old ?? Self.key("Correct horse"))
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            #expect(doc.store.ai.fileDoubt == .sealed)
        }
    }

    /// The file really was given another password, before the one set here was in it. The document takes the
    /// file's, and the person is told that theirs isn't in use. Also after a lock.
    @Test(arguments: [true, false]) func aPasswordSetHereThatIsDroppedIsSaid(_ locked: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            var said: [String] = []
            doc.store.onNotice = { said.append($0) }
            SessionFile.passwordChanged(doc.store, to: Self.key("Battery staple"), fileURL: url)
            if locked {
                try doc.lock(.unsaved)
                try lockElsewhere(with: Self.key("Theirs"))
                _ = try doc.openLocked(password: "Battery staple", focus: "c1")
            } else {
                try lockElsewhere(with: Self.key("Theirs"))
                _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            }
            await turn()
            #expect(said.isEmpty && doc.store.ai.fileDoubt == .sealed)
            // `lockElsewhere` made a key of its own for that password: the file says how.
            _ = try doc.openFile(password: "Theirs", focus: "c1")
            await turn()
            #expect(said.count == 1 && said.first?.contains("password you set here") == true, "\(said)")
        }
    }

    /// Turned off here, and not saved before the lock: the AI lock is back after the unlock, and that's said once.
    /// One that was turned on elsewhere, or that was here all along, says nothing of it.
    @Test(arguments: [true, false]) func aLockThatComesBackIsSaidOnce(_ turnedOff: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try lockElsewhere(with: key)
            let doc = PlanDocument()
            try doc.open(url, key)
            var said: [String] = []
            doc.store.onNotice = { said.append($0) }
            if turnedOff { #expect(doc.store.setAILocalOnly(false)) }
            try doc.lock(.unsaved)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            await turn()
            #expect(doc.store.model.aiLocalOnly && said.count == (turnedOff ? 1 : 0), "\(said)")
            try doc.lock(.unsaved)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            await turn()
            #expect(said.count == (turnedOff ? 1 : 0), "\(said)")
        }
    }

    /// Another device saves the file, with the password it has or without any, while a save here is under way, its
    /// contents made. They aren't put over it: its lock and its edits are taken in, no request could leave the
    /// device meanwhile, and the next save has both.
    @Test(arguments: [true, false], [NSDocument.SaveOperationType.autosaveInPlaceOperation, .saveOperation])
    func aSaveUnderWayDoesntGoOverAChange(_ hasPassword: Bool, _ operation: NSDocument.SaveOperationType)
        async throws
    {
        try await inFolder {
            let key = hasPassword ? Self.key("Correct horse") : nil
            var m = Self.plan()
            m.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
            m.canvasOrder.append("c2")
            try write(m, key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            m.aiLocalOnly = true
            m.canvases["c2"]?.title = "Risks, changed elsewhere"
            let theirs = m
            doc.duringSave = { try self.write(theirs, key) }
            await #expect(throws: (any Error).self) { try await doc.saved(nil, operation) }
            #expect(!doc.store.ai.allowsCloud)
            #expect(try inFile(key).canvases["c2"]?.title == "Risks, changed elsewhere")
            #expect(try title(inFile(key)) == "Plan")
            await turn()
            #expect(doc.store.model.aiLocalOnly && doc.store.ai.fileDoubt == nil && doc.isDocumentEdited)
            #expect(title(doc.store.model) == "Edited here")
            #expect(doc.store.model.canvases["c2"]?.title == "Risks, changed elsewhere")
            try await doc.saved(nil, operation)
            let saved = try inFile(key)
            #expect(saved.aiLocalOnly && title(saved) == "Edited here")
            #expect(saved.canvases["c2"]?.title == "Risks, changed elsewhere")
        }
    }

    /// Another device changed the file before a save here began, and the system hasn't told of it: the file isn't
    /// the one that was last read, or last saved here. It isn't saved over either.
    @Test(arguments: [true, false], [true, false]) func aChangeNobodyToldOfIsntSavedOver(
        _ hasPassword: Bool, _ savedBefore: Bool
    ) async throws {
        try await inFolder {
            let key = hasPassword ? Self.key("Correct horse") : nil
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            doc.title("Edited here")
            if savedBefore { try await doc.saved() }
            var theirs = Self.plan()
            theirs.canvases["c1"]?.title = savedBefore ? "Edited here" : "Plan"
            theirs.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
            theirs.canvasOrder.append("c2")
            theirs.aiLocalOnly = true
            try write(theirs, key)
            doc.noteDate()
            await #expect(throws: (any Error).self) { try await doc.saved() }
            #expect(try inFile(key).aiLocalOnly && inFile(key).canvases["c2"] != nil)
            #expect(!doc.store.ai.allowsCloud)
            await turn()
            #expect(doc.store.model.aiLocalOnly && doc.store.ai.fileDoubt == nil)
            #expect(doc.store.model.canvases["c2"] != nil)
            try await doc.saved()
            #expect(try inFile(key).aiLocalOnly && title(inFile(key)) == "Edited here")
            #expect(try inFile(key).canvases["c2"] != nil)
        }
    }

    /// The same when the file was read once only, as AppKit opens it. An older version that's read later, from where
    /// the system keeps it, isn't taken for the file.
    @Test(arguments: [true, false]) func theFileIsKnownFromItsOpening(_ readsAVersion: Bool) async throws {
        try await inFolder {
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.read(from: url, ofType: PlanDocument.type)
            (doc.fileURL, doc.fileType) = (url, PlanDocument.type)
            try lockElsewhere(with: nil)
            doc.noteDate()
            if readsAVersion {
                let version = root.appending(path: "Version.nexus")
                try NexusPackage.write(Self.plan(), to: version)
                try doc.read(from: version, ofType: PlanDocument.type)
            }
            doc.title("Edited here")
            await #expect(throws: (any Error).self) { try await doc.saved() }
            await turn()
            #expect(try inFile(nil).aiLocalOnly && doc.store.model.aiLocalOnly)
            try await doc.saved()
            #expect(try inFile(nil).aiLocalOnly && title(inFile(nil)) == "Edited here")
        }
    }

    /// The same through the document's own autosave, as its timer and closing ask for it: the change is taken in
    /// before the save, which then goes through with both.
    @Test(arguments: [true, false]) func anAutosaveTakesTheChangeInFirst(_ hasPassword: Bool) async throws {
        try await inFolder {
            let key = hasPassword ? Self.key("Correct horse") : nil
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            doc.title("Edited here")
            var theirs = Self.plan()
            theirs.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
            theirs.canvasOrder.append("c2")
            theirs.aiLocalOnly = true
            try write(theirs, key)
            let error: (any Error)? = await withCheckedContinuation { done in
                doc.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
            }
            #expect(error == nil && !doc.store.ai.allowsCloud && doc.store.ai.fileDoubt == nil)
            let saved = try inFile(key)
            #expect(saved.aiLocalOnly && title(saved) == "Edited here" && saved.canvases["c2"] != nil)
        }
    }

    /// A save is under way, and has yet to come back to the main thread to write, when the file is looked at there:
    /// a change is reported, or the document is unlocked. Looking doesn't wait for the save, which could never go on.
    @Test(arguments: [true, false]) func lookingAtTheFileDoesntWaitForASave(_ byItself: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            doc.title("Edited here")
            let error: (any Error)? = await withCheckedContinuation { done in
                PlanDocument.watched {
                    if byItself {
                        doc.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
                    } else {
                        doc.save(to: url, ofType: PlanDocument.type, for: .saveOperation) {
                            done.resume(returning: $0)
                        }
                    }
                    _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
                }
            }
            #expect(error == nil && doc.store.ai.fileDoubt == nil)
            #expect(try title(inFile(key)) == "Edited here" && title(doc.store.model) == "Edited here")
        }
    }

    /// The file is written while it's read: what was read has another device's canvas, and not yet its AI lock. It's
    /// not taken as it is. The document counts as locked, and has all of it once the file is whole.
    @Test func aFileThatIsBeingWrittenIsReadOnceItsWhole() async throws {
        try await inFolder {
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let seen = watch(doc.store)
            var theirs = Self.plan()
            theirs.canvases["c1"]?.title = "Changed elsewhere"
            try write(theirs, nil)
            theirs.aiLocalOnly = true
            let whole = NexusPackage.files(for: theirs)
            let manifest = url.appending(path: "manifest.json")
            doc.store.onRead = { [weak doc] in
                doc?.store.onRead = nil
                try? whole["manifest.json"]?.write(to: manifest)
            }
            doc.mergeFromDisk()
            #expect(title(doc.store.model) == "Plan" && !doc.store.ai.allowsCloud)
            let end = ContinuousClock.now + .seconds(30)
            while doc.store.ai.fileDoubt != nil || title(doc.store.model) == "Plan", ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(title(doc.store.model) == "Changed elsewhere" && doc.store.model.aiLocalOnly)
            #expect(!seen.values.contains(false) && doc.store.ai.fileDoubt == nil, "\(seen.values)")
        }
    }

    struct Offline: Error {}

    /// The file was changed elsewhere, is in iCloud only, and can't be downloaded. A save the person asks for isn't
    /// dropped without a word, whichever attempt it is: they're told why, and where what's here can go. AppKit's
    /// own autosave stops quietly. Once the file is here, the change is taken in and saved with.
    @Test(arguments: [true, false]) func aFileThatCantBeDownloadedHoldsTheDocument(_ comesBack: Bool) async throws {
        try await inFolder {
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            doc.title("Edited here")
            var theirs = Self.plan()
            theirs.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
            theirs.canvasOrder.append("c2")
            theirs.aiLocalOnly = true
            try write(theirs, nil)
            let there = try files()
            doc.store.isInCloudOnly = { _ in true }
            doc.store.download = { _ in throw Offline() }
            for n in 1...3 {
                let error: (any Error)? = await withCheckedContinuation { done in
                    PlanDocument.watched {
                        doc.autosave(withImplicitCancellability: false) { done.resume(returning: $0) }
                    }
                }
                #expect(error?.localizedDescription.contains("iCloud") == true && doc.asked == n)
                #expect(try files() == there && doc.isDocumentEdited && !doc.store.ai.allowsCloud)
                // The attempt to download it has failed by now.
                await turn()
            }
            #expect(doc.store.saveRefusal?.contains("Save As") == true && !doc.store.setAILocalOnly(false))
            if comesBack {
                doc.store.isInCloudOnly = { _ in false }
                PlanDocument.watched { doc.takeUnreported() }
                #expect(doc.store.ai.fileDoubt == nil && doc.store.model.aiLocalOnly)
                try await doc.saved()
                let saved = try inFile(nil)
                #expect(saved.aiLocalOnly && title(saved) == "Edited here" && saved.canvases["c2"] != nil)
            } else {
                let another = root.appending(path: "Another.nexus")
                try await doc.saved(another, .saveAsOperation)
                let saved = try NexusPackage.read(from: another)
                #expect(saved.aiLocalOnly && title(saved) == "Edited here")
                #expect(try files() == there && doc.store.saveRefusal == nil && doc.store.model.aiLocalOnly)
            }
        }
    }

    /// OPN-548: another device turned on the lock and changed a canvas in one save, and its files come one by one, the
    /// manifest last, with a pause before it. The canvas says that the document is locked, so it's never here without
    /// that, and the rest changes nothing about it.
    @Test func aPausedWritersCanvasBringsItsLock() async throws {
        try await inFolder {
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let seen = watch(doc.store)
            doc.title("Edited here")
            var theirs = Self.plan()
            theirs.canvases["c1"]?.nodes["n1"]?.text = "Changed elsewhere"
            theirs.aiLocalOnly = true
            let files = NexusPackage.files(for: theirs)
            for name in ["canvases/c1.json", "manifest.json"] {
                try #require(files[name]).write(to: url.appending(path: name))
                doc.mergeFromDisk()
                #expect(doc.store.model.canvases["c1"]?.nodes["n1"]?.text == "Changed elsewhere")
                #expect(doc.store.model.aiLocalOnly && !doc.store.ai.allowsCloud && doc.store.ai.fileDoubt == nil)
            }
            #expect(!seen.values.contains(false), "\(seen.values)")
            try await doc.saved()
            let saved = try inFile(nil)
            #expect(saved.aiLocalOnly && title(saved) == "Edited here")
        }
    }

    @MainActor final class Said { var lines: [String] = [] }

    /// The file has the lock, and so has the window that opens it. `body` gets what's said to the person, too.
    func withLockedPlan(_ body: (PlanDocument, Said) async throws -> Void) async throws {
        try await inFolder {
            var plan = Self.plan()
            plan.aiLocalOnly = true
            try write(plan, nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let said = Said()
            doc.store.onNotice = { said.lines.append($0) }
            try #require(doc.store.model.aiLocalOnly)
            try await body(doc, said)
        }
    }

    enum Part: CaseIterable { case map, chats }

    /// D938: the lock was turned off here, and the file, which still has it, was changed elsewhere. The change comes with
    /// its lock: the window is locked again, and says why. What was typed here stays, and it can be turned off again.
    @Test(arguments: Part.allCases) func aChangeFromALockedCopyLocksTheWindowAgain(_ part: Part) async throws {
        try await withLockedPlan { doc, said in
            #expect(doc.store.setAILocalOnly(false) && doc.store.ai.allowsCloud)
            doc.title("Edited here")
            var theirs = try inFile(nil)
            switch part {
            case .map:
                theirs.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
                theirs.canvasOrder.append("c2")
            case .chats: theirs.chats = [Self.chat("Asked elsewhere")]
            }
            try write(theirs, nil)
            doc.mergeFromDisk()
            await turn()
            #expect(doc.store.model.aiLocalOnly && !doc.store.ai.allowsCloud)
            #expect(
                said.lines.count == 1 && said.lines.first?.contains("changed somewhere else") == true, "\(said.lines)")
            try await doc.saved()
            let saved = try inFile(nil)
            #expect(saved.aiLocalOnly && title(saved) == "Edited here")
            #expect(saved.canvases["c2"] != nil || !saved.chats.isEmpty)
            #expect(doc.store.setAILocalOnly(false))
            try await doc.saved()
            #expect(try !inFile(nil).aiLocalOnly)
        }
    }

    /// The same once the file was saved without the lock, and got it back with a change: that's said too. A window in
    /// which it was never turned off takes one without these words. Each time it's said once.
    @Test(arguments: [true, false]) func aLockIsSaidToBeBackWhereItWasTurnedOff(_ wasTurnedOff: Bool) async throws {
        try await inFolder {
            var plan = Self.plan()
            plan.aiLocalOnly = wasTurnedOff
            try write(plan, nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let said = Said()
            doc.store.onNotice = { said.lines.append($0) }
            if wasTurnedOff {
                #expect(doc.store.setAILocalOnly(false))
                try await doc.saved()
            }
            try #require(try !inFile(nil).aiLocalOnly && doc.store.ai.allowsCloud)
            for n in 1...2 {
                var theirs = try inFile(nil)
                theirs.aiLocalOnly = true
                theirs.canvases["c1"]?.nodes["n1"]?.text = "Changed elsewhere \(n)"
                try write(theirs, nil)
                doc.mergeFromDisk()
                await turn()
                #expect(doc.store.model.aiLocalOnly && !doc.store.ai.allowsCloud)
                #expect(said.lines.count == (wasTurnedOff ? 1 : 0), "\(said.lines)")
            }
        }
    }

    /// The window's own save, which had the lock, is seen again after it was turned off here: with the date it had, or
    /// another. Nobody changed anything, so it stays off, and is saved so.
    @Test(arguments: [true, false]) func itsOwnLockedSaveLocksNothingAgain(_ hasAnotherDate: Bool) async throws {
        try await withLockedPlan { doc, said in
            doc.title("Edited here")
            try await doc.saved()
            #expect(doc.store.setAILocalOnly(false))
            if hasAnotherDate {
                for name in try files().keys where !name.hasPrefix(".") {
                    try FileManager.default.setAttributes(
                        [.modificationDate: Date(timeIntervalSinceNow: 7)],
                        ofItemAtPath: url.appending(path: name).path(percentEncoded: false))
                }
            }
            doc.mergeFromDisk()
            doc.title("Edited again")
            doc.mergeFromDisk()
            await turn()
            #expect(!doc.store.model.aiLocalOnly && doc.store.ai.allowsCloud && said.lines.isEmpty, "\(said.lines)")
            try await doc.saved()
            let saved = try inFile(nil)
            #expect(!saved.aiLocalOnly && title(saved) == "Edited again")
        }
    }

    /// Turned off elsewhere, it stays on in a window that has it (D684).
    @Test func aLockTurnedOffElsewhereStaysOnHere() async throws {
        try await withLockedPlan { doc, said in
            var theirs = try inFile(nil)
            theirs.aiLocalOnly = false
            theirs.canvases["c1"]?.title = "Changed elsewhere"
            try write(theirs, nil)
            doc.mergeFromDisk()
            await turn()
            #expect(doc.store.model.aiLocalOnly && title(doc.store.model) == "Changed elsewhere" && said.lines.isEmpty)
        }
    }

    enum Unrest: CaseIterable {
        /// It's written to whenever it's looked at.
        case always
        /// It's changed again during each save, and can be read in between.
        case atEachSave
    }

    /// Something keeps changing the file, so no save gets through. For a while that's nothing to say; after ten seconds
    /// a save the person asks for, and closing, say why, and where what's here can go. AppKit's own autosave stops
    /// quietly. Once the file is left alone, the change is taken in and saved with.
    @Test(arguments: Unrest.allCases, [true, false])
    func aFileThatKeepsChangingHoldsTheDocument(_ unrest: Unrest, _ stops: Bool) async throws {
        try await inFolder {
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let start = ContinuousClock.now
            var seconds = 0
            doc.store.clock = { start + .seconds(seconds) }
            var n = 0
            let change = {
                n += 1
                var theirs = Self.plan()
                theirs.canvases["c2"] = Canvas(id: "c2", title: "Risks \(n)", rootText: "Risks")
                theirs.canvasOrder.append("c2")
                try self.write(theirs, nil)
            }
            let asksToSave = { (isImplicit: Bool) async -> (any Error)? in
                if unrest == .atEachSave { doc.duringSave = change }
                let error: (any Error)? = await withCheckedContinuation { done in
                    PlanDocument.watched {
                        doc.autosave(withImplicitCancellability: isImplicit) { done.resume(returning: $0) }
                    }
                }
                await self.turn()
                return error
            }
            doc.title("Edited here")
            if unrest == .always {
                doc.store.onRead = { try? change() }
                doc.mergeFromDisk()
            }
            for _ in 1...3 {
                #expect(await asksToSave(false) != nil && doc.asked == 0 && !doc.store.isHeld)
                seconds += 4
                if unrest == .always { doc.mergeFromDisk() }
            }
            #expect(await asksToSave(true) != nil && doc.asked == 0)
            let error = await asksToSave(false)
            #expect(error?.localizedDescription.contains("Save As") == true && doc.asked == 1)
            #expect(try title(inFile(nil)) == "Plan" && doc.isDocumentEdited)
            #expect(title(doc.store.model) == "Edited here")
            doc.duringSave = nil
            guard stops else {
                let another = root.appending(path: "Another.nexus")
                try await doc.saved(another, .saveAsOperation)
                #expect(try title(NexusPackage.read(from: another)) == "Edited here")
                #expect(try title(inFile(nil)) == "Plan" && !doc.store.isHeld)
                return
            }
            doc.store.onRead = nil
            doc.mergeFromDisk()
            #expect(!doc.store.isHeld && doc.store.saveRefusal == nil)
            try await doc.saved()
            let saved = try inFile(nil)
            #expect(title(saved) == "Edited here" && saved.canvases["c2"]?.title == "Risks \(n)")
            // The next change is one like any other again.
            doc.title("Edited once more")
            if unrest == .atEachSave { #expect(await asksToSave(false) != nil && doc.asked == 1) }
        }
    }

    /// Changes that are far apart, each caught while it's written, don't add up to a file that keeps changing.
    @Test func changesFarApartHoldNothing() async throws {
        try await inFolder {
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let start = ContinuousClock.now
            var seconds = 0
            doc.store.clock = { start + .seconds(seconds) }
            for i in 1...4 {
                doc.store.onRead = {
                    var theirs = Self.plan()
                    theirs.canvases["c1"]?.title = "Changed \(i)"
                    try? self.write(theirs, nil)
                }
                doc.mergeFromDisk()
                #expect(!doc.store.isHeld)
                doc.store.onRead = nil
                doc.mergeFromDisk()
                #expect(title(doc.store.model) == "Changed \(i)" && doc.store.saveRefusal == nil)
                seconds += 6
            }
        }
    }

    /// The document was renamed or moved, and the file changed at its new place, with no word of it: that's still
    /// told from the file that was known. Not so when nothing changed, or when it's not certain which file it is,
    /// and then the file is read.
    @Test(arguments: [true, false], [true, false]) func aMovedFileIsStillKnown(_ changes: Bool, _ copied: Bool)
        async throws
    {
        try await inFolder {
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            doc.title("Edited here")
            let place = root.appending(path: "Renamed.nexus")
            var theirs = Self.plan()
            theirs.aiLocalOnly = changes
            if changes || copied {
                try NexusPackage.write(theirs, to: place)
                if !copied { try FileManager.default.removeItem(at: url) }
            } else {
                try FileManager.default.moveItem(at: url, to: place)
            }
            doc.fileURL = place
            // As File › Save does, before AppKit asks whether to save anyway.
            PlanDocument.watched { doc.takeUnreported() }
            #expect(doc.store.model.aiLocalOnly == changes && doc.store.ai.allowsCloud == !changes)
            let error: (any Error)? = await withCheckedContinuation { done in
                PlanDocument.watched {
                    doc.save(to: place, ofType: PlanDocument.type, for: .saveOperation) { done.resume(returning: $0) }
                }
            }
            let saved = try NexusPackage.read(from: place)
            #expect(error == nil && saved.aiLocalOnly == changes && title(saved) == "Edited here")
        }
    }

    /// A volume that numbers its files anew, with nothing else changed, stops no save.
    @Test func anotherNumberAloneIsntAChange() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            doc.duringSave = {
                for name in ["manifest.json", PackageCrypto.payload] {
                    let (file, copy) = (self.url.appending(path: name), self.root.appending(path: "copy"))
                    let path = file.path(percentEncoded: false)
                    let date = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate]
                    try Data(contentsOf: file).write(to: copy)
                    try FileManager.default.setAttributes(
                        [.modificationDate: try #require(date)], ofItemAtPath: copy.path(percentEncoded: false))
                    try FileManager.default.removeItem(at: file)
                    try FileManager.default.moveItem(at: copy, to: file)
                }
            }
            try await doc.saved()
            #expect(try title(inFile(key)) == "Edited here" && doc.store.ai.allowsCloud)
        }
    }

    /// A second save, asked for before the change that stopped the first is taken in, asks for no password: the
    /// file has the one that's known.
    @Test func aSaveBeforeTheChangeIsInAsksForNoPassword() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            doc.duringSave = { try self.lockElsewhere(with: key) }
            var ended: [(any Error)?] = []
            for _ in 0..<2 {
                doc.save(to: url, ofType: PlanDocument.type, for: .saveOperation) { ended.append($0) }
            }
            while ended.count < 2 { await turn() }
            #expect(ended.allSatisfy { $0 != nil } && doc.asked == 0)
            await turn()
            #expect(doc.store.ai.fileDoubt == nil && doc.store.model.aiLocalOnly)
        }
    }

    /// With the held window's file gone, Save As may take the place of another file, as the person chose. One with
    /// a password nobody here knows may be the document's own, which was moved: that's said, and it stays.
    @Test(arguments: [true, false]) func saveAsMayReplaceAnotherFile(_ mayBeItsOwn: Bool) async throws {
        try await inFolder {
            let (key, theirs) = (Self.key("Correct horse"), Self.key("Battery staple"))
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            try lockElsewhere(with: theirs)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            let other = root.appending(path: "Other.nexus")
            if mayBeItsOwn {
                try FileManager.default.moveItem(at: url, to: other)
            } else {
                try FileManager.default.removeItem(at: url)
                try NexusPackage.write(Self.plan(), to: other)
            }
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            doc.noteDate()
            let there = NexusPackage.flatten(try FileWrapper(url: other, options: [.immediate]))
            var said: String?
            do { try await doc.saved(other, .saveAsOperation) } catch { said = error.localizedDescription }
            let now = NexusPackage.flatten(try FileWrapper(url: other, options: [.immediate]))
            if mayBeItsOwn {
                #expect(now == there && doc.store.ai.fileDoubt == .sealed && doc.asked == 0)
                #expect(said?.contains("another name") == true)
            } else {
                let saved = try NexusPackage.read(files: PackageCrypto.decrypt(now, with: key))
                #expect(title(saved) == "Edited here" && saved.aiLocalOnly && said == nil)
                #expect(doc.store.ai.fileDoubt == nil)
            }
        }
    }

    /// A version with a password of its own was read into the window, which locked for it. The file is the one that
    /// was last read: the unlock has the version, as the person chose, and not the file's content over it. If the
    /// file changed while the window was locked, that is merged.
    @Test(arguments: [true, false]) func whatWasReadStaysWhenTheFileDidntChange(_ changes: Bool) async throws {
        try await inFolder {
            let key = Self.key("Battery staple")
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            var version = Self.plan()
            version.canvases["c2"] = Canvas(id: "c2", title: "In the version", rootText: "In the version")
            version.canvasOrder.append("c2")
            doc.lockedFiles = try PackageCrypto.encrypt(NexusPackage.files(for: version), with: key)
            doc.held = .asRead
            SessionFile.openedLocked(doc.store, inWindow: .blank())
            if changes {
                version.canvases["c1"]?.title = "Changed elsewhere"
                version.aiLocalOnly = true
                try write(version, nil)
            }
            let seen = watch(doc.store)
            let change = try #require(try doc.openLocked(password: "Battery staple", focus: "c1")).1
            #expect(doc.store.model.canvases["c2"] != nil && doc.store.ai.fileDoubt == nil)
            #expect(title(doc.store.model) == (changes ? "Changed elsewhere" : "Plan"))
            #expect(doc.store.model.aiLocalOnly == changes && seen.values.contains(false) == !changes)
            if !changes { #expect(change == nil && doc.isDocumentEdited) }
        }
    }

    /// The same for the save of a window that has locked.
    @Test func aLockedWindowsSaveDoesntGoOverAChange() async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            try doc.lock(.unsaved)
            doc.duringSave = { try self.lockElsewhere(with: key) }
            await #expect(throws: (any Error).self) { try await doc.saved() }
            await turn()
            #expect(try inFile(key).aiLocalOnly && doc.store.isLocked)
            _ = try doc.openLocked(password: "Correct horse", focus: "c1")
            #expect(doc.store.model.aiLocalOnly && title(doc.store.model) == "Edited here")
        }
    }

    /// Saves one after another, each over what the last one wrote, stop at nothing, and touch no doubt.
    @Test(arguments: [true, false]) func itsOwnSavesArentAChange(_ hasPassword: Bool) async throws {
        try await inFolder {
            let key = hasPassword ? Self.key("Correct horse") : nil
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            for i in 1...3 {
                doc.title("Edit \(i)")
                try await doc.saved(nil, i == 2 ? .saveOperation : .autosaveInPlaceOperation)
                #expect(try title(inFile(key)) == "Edit \(i)" && doc.store.ai.allowsCloud)
            }
        }
    }

    /// Another program put an earlier version of the file back, with its date, such as one that was saved here: it's
    /// a change like any other, once the saves are over.
    @Test(arguments: [true, false]) func anEarlierSaveThatIsPutBackIsAChange(_ hasPassword: Bool) async throws {
        try await inFolder {
            let key = hasPassword ? Self.key("Correct horse") : nil
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.store.commitDocument("Edit", focus: "c1") {
                $0.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
                $0.canvasOrder.append("c2")
            }
            try await doc.saved()
            let earlier = root.appending(path: "Earlier.nexus")
            try FileManager.default.copyItem(at: url, to: earlier)
            doc.store.commitDocument("Edit", focus: "c1") { $0.canvases["c2"]?.title = "Risks, later" }
            try await doc.saved()
            try FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: earlier, to: url)
            doc.noteDate()
            doc.title("Edited here")
            await #expect(throws: (any Error).self) { try await doc.saved() }
            #expect(try title(inFile(key)) == "Plan" && inFile(key).canvases["c2"]?.title == "Risks")
            await turn()
            #expect(doc.store.model.canvases["c2"]?.title == "Risks" && title(doc.store.model) == "Edited here")
            try await doc.saved()
            #expect(try title(inFile(key)) == "Edited here" && inFile(key).canvases["c2"]?.title == "Risks")
        }
    }

    /// Two saves overlap: the first is in the file, the second fails. The document then takes in another version of
    /// its file, and the first save's is put back, with its dates, while the next save is under way: it's a change
    /// like any other, and isn't saved over.
    @Test(arguments: [true, false]) func anEarlierSaveIsntKnownOnceALaterOneFailed(_ hasPassword: Bool) async throws {
        struct Failed: Error {}
        try await inFolder {
            let key = hasPassword ? Self.key("Correct horse") : nil
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.store.commitDocument("Edit", focus: "c1") {
                $0.canvases["c2"] = Canvas(id: "c2", title: "Risks", rootText: "Risks")
                $0.canvasOrder.append("c2")
            }
            // The first save's contents are made, then the second's, which can't be.
            doc.duringSave = { doc.duringSave = { throw Failed() } }
            var errors: [(any Error)?] = []
            await withCheckedContinuation { done in
                for _ in 1...2 {
                    PlanDocument.watched {
                        doc.save(to: url, ofType: PlanDocument.type, for: .autosaveInPlaceOperation) {
                            errors.append($0)
                            if errors.count == 2 { done.resume() }
                        }
                    }
                }
            }
            try #require(errors.count == 2 && errors[0] == nil && errors[1] != nil)

            var theirs = try inFile(key)
            theirs.canvases["c2"]?.title = "Risks, changed elsewhere"
            let earlier = root.appending(path: "Earlier.nexus")
            try FileManager.default.moveItem(at: url, to: earlier)
            try write(theirs, key)
            doc.noteDate()
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            try #require(doc.store.model.canvases["c2"]?.title == "Risks, changed elsewhere")

            doc.title("Edited here")
            doc.duringSave = {
                try FileManager.default.removeItem(at: self.url)
                try FileManager.default.moveItem(at: earlier, to: self.url)
            }
            await #expect(throws: (any Error).self) { try await doc.saved() }
            #expect(try title(inFile(key)) == "Plan" && inFile(key).canvases["c2"]?.title == "Risks")
            await turn()
            #expect(doc.store.model.canvases["c2"]?.title == "Risks" && title(doc.store.model) == "Edited here")
            try await doc.saved()
            #expect(try title(inFile(key)) == "Edited here" && inFile(key).canvases["c2"]?.title == "Risks")
        }
    }

    /// Between a save's putting the file in place and the word of its end, the file got another date: the system's
    /// doing, if it holds what was written. With anything else in it, as long as before or not, it was changed.
    @Test(arguments: [true, false]) func onlyWhatWasWrittenIsKnownAfterASave(_ isChanged: Bool) async throws {
        try await inFolder {
            let store = DocumentStore(model: Self.plan())
            let check = SaveCheck()
            let beside = root.appending(path: "Beside.nexus")
            let inside = url.appending(path: "canvases/c1.json")
            try FileManager.default.createDirectory(
                at: beside.appending(path: "canvases"), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: beside.appending(path: "manifest.json"))
            try Data("mine".utf8).write(to: beside.appending(path: "canvases/c1.json"))
            check.wrote(at: beside)
            try FileManager.default.moveItem(at: beside, to: url)
            if isChanged { try Data("hers".utf8).write(to: inside) }
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: inside.path(percentEncoded: false))
            SessionFile.landed(store, at: url, check)
            #expect(SessionFile.isChanged(store, at: url, check) == isChanged)
        }
    }

    enum Media: CaseIterable { case same, another, whatItsNameSays, unknown }

    /// An image or a recording got another date, or is another one as long, between a save's putting the file in place
    /// and the word of its end. It's told by what the save wrote, not by its name: that may be of what it was before
    /// another program changed it, and that is a change when it's put back. Where what was written isn't known it
    /// counts as changed, which stops one save at most.
    @Test(arguments: [true, false], Media.allCases) func mediaIsKnownByWhatWasWritten(_ isNamed: Bool, _ now: Media)
        async throws
    {
        try await inFolder {
            let store = DocumentStore(model: Self.plan())
            let check = SaveCheck()
            let image = Data("mine".utf8)
            let named = CanvasController.storeAsset(Data("hers".utf8), ext: "png", in: store)
            let name = isNamed ? named : "photo.png"
            store.updateDocument { $0.assets = [name: image] }
            if now != .unknown { store.fileBase.read(store.model) }
            let beside = root.appending(path: "Beside.nexus")
            try FileManager.default.createDirectory(
                at: beside.appending(path: "assets"), withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: beside.appending(path: "manifest.json"))
            try image.write(to: beside.appending(path: "assets/\(name)"))
            check.wrote(at: beside)
            try FileManager.default.moveItem(at: beside, to: url)
            let inside = url.appending(path: "assets/\(name)")
            if now == .another { try Data("ours".utf8).write(to: inside) }
            if now == .whatItsNameSays { try Data("hers".utf8).write(to: inside) }
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: inside.path(percentEncoded: false))
            SessionFile.landed(store, at: url, check)
            #expect(SessionFile.isChanged(store, at: url, check) == (now != .same))
        }
    }

    /// The same for a file with a password: another save of the same length has another beginning and end.
    @Test(arguments: [true, false]) func aSealedFileIsKnownByItsEnds(_ isChanged: Bool) async throws {
        try await inFolder {
            let store = DocumentStore(model: Self.plan())
            let check = SaveCheck()
            let key = Self.key("Correct horse")
            let beside = root.appending(path: "Beside.nexus")
            try NexusPackage.directoryWrapper(
                from: PackageCrypto.encrypt(NexusPackage.files(for: Self.plan()), with: key)
            )
            .write(to: beside, options: [], originalContentsURL: nil)
            check.wrote(at: beside)
            try FileManager.default.moveItem(at: beside, to: url)
            let inside = url.appending(path: PackageCrypto.payload)
            if isChanged {
                let other = try PackageCrypto.encrypt(NexusPackage.files(for: Self.plan()), with: key)
                try #require(other[PackageCrypto.payload]).write(to: inside)
            }
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: inside.path(percentEncoded: false))
            SessionFile.landed(store, at: url, check)
            #expect(SessionFile.isChanged(store, at: url, check) == isChanged)
        }
    }

    /// A file that's only partly here, as while it's being synced, stops a save, and nothing is lost once it's
    /// whole: with its header missing, or with only a part of what's sealed.
    @Test(arguments: ["manifest.json", PackageCrypto.payload]) func aPartialFileRecovers(_ missing: String)
        async throws
    {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            doc.duringSave = {
                try self.lockElsewhere(with: key)
                let part = self.url.appending(path: missing)
                if missing == PackageCrypto.payload {
                    try Data(contentsOf: part).prefix(20).write(to: part)
                } else {
                    try FileManager.default.removeItem(at: part)
                }
            }
            await #expect(throws: (any Error).self) { try await doc.saved() }
            await turn()
            #expect(!doc.store.ai.allowsCloud)
            try lockElsewhere(with: key)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            #expect(doc.store.ai.fileDoubt == nil && doc.store.model.aiLocalOnly)
            try await doc.saved()
            #expect(try inFile(key).aiLocalOnly && title(inFile(key)) == "Edited here")
        }
    }

    /// The file is given another password while a save is under way, its contents made: the save stops short of
    /// the file, and says so. The document is in doubt from then on. Also when the window locked meanwhile.
    @Test(arguments: [NSDocument.SaveOperationType.autosaveInPlaceOperation, .saveOperation], [true, false])
    func aSaveUnderWayDoesntGoOverAnotherPassword(_ operation: NSDocument.SaveOperationType, _ locked: Bool)
        async throws
    {
        try await inFolder {
            let (key, other) = (Self.key("Correct horse"), Self.key("Battery staple"))
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            doc.title("Edited here")
            if locked { try doc.lock(.unsaved) }
            doc.duringSave = { try self.lockElsewhere("Changed elsewhere", with: other) }
            await #expect(throws: (any Error).self) { try await doc.saved(nil, operation) }
            #expect(try inFile(other).aiLocalOnly && title(inFile(other)) == "Changed elsewhere")
            #expect(!doc.store.ai.allowsCloud && doc.store.ai.fileDoubt == .sealed && doc.isDocumentEdited)
            if locked { _ = try doc.openLocked(password: "Correct horse", focus: "c1") }
            #expect(title(doc.store.model) == "Edited here" && doc.store.saveRefusal != nil)
            _ = try doc.openFile(password: "Battery staple", focus: "c1")
            try await doc.saved(nil, operation)
            #expect(try inFile(other).aiLocalOnly && title(inFile(other)) == "Edited here")
        }
    }

    /// The passwords the person gives the document here are known, also one that an earlier save, still under
    /// way, puts into the file, and the one the file has when the window locks before the new one is in it.
    @Test func aPasswordGivenHereIsntRefused() async throws {
        try await inFolder {
            let (first, second, third) = (Self.key("One"), Self.key("Two"), Self.key("Three"))
            try write(Self.plan(), nil)
            let doc = PlanDocument()
            try doc.open(url)
            SessionFile.passwordChanged(doc.store, to: first, fileURL: url)
            try await doc.saved()
            #expect(try title(inFile(first)) == "Plan")
            SessionFile.passwordChanged(doc.store, to: second, fileURL: url)
            let earlier = doc.fileBase.begin(inPlace: true)
            doc.fileBase.writing(earlier, store: doc.store)
            SessionFile.passwordChanged(doc.store, to: third, fileURL: url)
            // The earlier one lands, and no word of its end came yet.
            try write(Self.plan(), second)
            doc.saveCheck.wrote(at: url)
            doc.noteDate()
            try await doc.saved()
            #expect(try title(inFile(third)) == "Plan" && doc.store.saveRefusal == nil)
            SessionFile.passwordChanged(doc.store, to: first, fileURL: url)
            doc.title("Edited here")
            try doc.lock(.unsaved)
            try await doc.saved()
            #expect(try title(inFile(first)) == "Edited here")
            _ = try doc.openLocked(password: "One", focus: "c1")
            SessionFile.passwordChanged(doc.store, to: nil, fileURL: url)
            try await doc.saved()
            #expect(try title(inFile(nil)) == "Edited here" && doc.store.saveRefusal == nil)
        }
    }

    /// A password that was set or removed here, and that no save has written yet, isn't another device's: the
    /// file still has the one before, which is known.
    @Test(arguments: [true, false]) func aPasswordChangedHereIsntAnothers(_ removed: Bool) async throws {
        try await inFolder {
            let key = Self.key("Correct horse")
            try write(Self.plan(), key)
            let doc = PlanDocument()
            try doc.open(url, key)
            SessionFile.passwordChanged(doc.store, to: removed ? nil : Self.key("Battery staple"), fileURL: url)
            try lockElsewhere("Changed elsewhere", with: key)
            _ = doc.takeFile(doc.fileOnDisk(), focus: "c1")
            #expect(doc.store.saveRefusal == nil && doc.store.model.aiLocalOnly)
            #expect(title(doc.store.model) == "Changed elsewhere")
        }
    }
}
