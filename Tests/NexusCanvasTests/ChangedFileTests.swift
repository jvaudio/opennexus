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

    /// The tests say when the file is looked at again, as `NexusDocument` does in place of AppKit's revert.
    nonisolated override func presentedItemDidChange() {}

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        if let lockedFiles { return NexusPackage.directoryWrapper(from: lockedFiles) }
        return NexusPackage.directoryWrapper(from: try packaged())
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
            save(to: place, ofType: Self.type, for: operation) { done.resume(returning: $0) }
        }
        if let error { throw error }
    }
}

/// OPN-514: a document's file changed on another device while the document was locked, or came back with
/// another password. The AI lock in it isn't missed, no request may leave the device before it's known, and no
/// save goes over it.
@MainActor
@Suite(.serialized) struct ChangedFileTests {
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
    @Test(arguments: [HeldContent.asRead, .saved], [true, false])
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
