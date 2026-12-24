import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica
@testable import NexusScene

/// A session's document on disk, as the apps keep it (OPN-63): every opening, attach, save
/// and close goes through `SessionFile`, the calls NexusDocument and TouchDocumentModel make,
/// and every test ends by reading the file itself.
extension CollabMac {
    enum Platform { case mac, iPad }

    static func write(_ model: DocumentModel, to url: URL) throws {
        var m = model
        m.idSuffix = ""
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path(percentEncoded: false)) { try fm.removeItem(at: url) }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try NexusPackage.write(m, to: url)
    }

    func readFile() throws -> DocumentModel { try NexusPackage.read(from: try #require(fileURL)) }

    /// Opens the document from its file in a window: back into its session, if it's in one.
    @discardableResult
    func openFile() throws -> CollabSession? {
        let m = try readFile()
        open(m)
        fileBase.read(m)
        var id: String?
        if case .string(let s)? = m.manifestExtra["documentID"] { id = s }
        return SessionFile.opened(controller, documentID: id, fileURL: fileURL, center: center)
    }

    /// A save. `inPlace` false: an autosave kept elsewhere while changes wait to be kept or
    /// discarded. `confirm` false: the save isn't heard of as done (a crash, or the iPad,
    /// which hears only when it closes).
    func saveToDisk(inPlace: Bool = true, confirm: Bool = true) throws {
        let url = try #require(fileURL)
        // As NexusDocument.save(to:) and fileWrapper do.
        let save = fileBase.begin(inPlace: inPlace)
        fileBase.writing(save, store: store)
        try Self.write(
            store.model, to: inPlace ? url : url.deletingLastPathComponent().appending(path: "Autosaved.nexus"))
        if confirm { fileBase.finished(save, ok: true, store: store, url: url) }
    }

    /// The file changed on disk while open, as NexusDocument.mergeFromDisk takes it: merged
    /// against what the window knows the file held, which then becomes the file's version.
    func diskChanged() throws -> [String]? {
        let disk = try readFile()
        let base = try #require(fileBase.model)
        let merged = SessionFile.changedOnDisk(store, disk, base: base, focus: "c1")
        fileBase.read(disk)
        return merged
    }

    /// The Mac autosaves, then closes; the iPad's close saves, then says it went through.
    func closeFile(save: Bool = true, platform: Platform = .mac) throws {
        let id = currentID
        if save { try saveToDisk(confirm: platform == .mac) }
        SessionFile.closed(documentID: id, confirmedWrite: platform == .iPad && save, center: center)
    }

    /// The app quits without closing: nothing more reaches the disk.
    func crash() {
        if let id = currentID, let s = center.sessions[id] { center.detach(s) }
    }

    var currentID: String? {
        if case .string(let s)? = store.model.manifestExtra["documentID"] { return s }
        return nil
    }

    func fileText(_ id: NodeID) throws -> String? { try readFile().canvases["c1"]?.nodes[id]?.text }

    /// The copies of the file's edits kept in `folder`.
    func copies(in folder: URL? = nil) -> [String] {
        let f = folder ?? fileURL?.deletingLastPathComponent()
        let names = f.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path(percentEncoded: false)) }
        return (names ?? []).filter { $0.contains("edited while closed") }.sorted()
    }

    /// The session's files in the container, to show they didn't change.
    func kept() -> [Data?] {
        guard let id = currentID else { return [] }
        return ["base", "base-next", "replica"].map { try? Data(contentsOf: center.file(id, $0)) }
    }
}

/// No iCloud versions (only files beside the document).
final class RecordingVersions: ConflictVersions {
    var copies: [ConflictCopy] = []
    var resolved: [URL] = []
    init(_ copies: [ConflictCopy]) { self.copies = copies }
    func unresolved(_ url: URL) -> [ConflictCopy] { copies }
    func resolve(_ url: URL, versions: [URL]) { resolved += versions }
}

struct NoVersions: ConflictVersions {
    func unresolved(_ url: URL) -> [ConflictCopy] { [] }
    func resolve(_ url: URL, versions: [URL]) {}
}

@MainActor
@Suite(.serialized) struct CollabFileTests {
    let relay = MemoryRelay()
    let root = FileManager.default.temporaryDirectory.appending(path: "collab-files-\(UUID().uuidString)")

    func folder(_ name: String) -> URL { root.appending(path: name) }

    func topic(_ m: CollabMac, _ text: String) throws -> NodeID {
        try #require(m.store.model.canvases["c1"]?.nodes.first { $0.value.text == text }?.key)
    }

    func setWritable(_ url: URL, _ on: Bool) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: on ? 0o755 : 0o555], ofItemAtPath: url.path(percentEncoded: false))
    }

    /// Ana hosts the launch plan from her file; Ben (editing, or view only) joins and his copy
    /// is written to his own folder and opened from there, as the apps do.
    func session(canEdit: Bool = true) async throws -> (CollabMac, CollabMac) {
        let a = CollabMac("Ana", relay: relay)
        a.fileURL = folder("Ana").appending(path: "Launch plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        try CollabMac.write(m, to: try #require(a.fileURL))
        #expect(try a.openFile() == nil)
        let s = try await a.start()
        try a.saveToDisk()
        let b = CollabMac(canEdit ? "Ben" : "Vic", relay: relay)
        b.fileURL = folder(b.name).appending(path: "Launch plan.nexus")
        try await b.join(try #require(a.controller.inviteLink(canEdit: canEdit)))
        try await waitUntil("they see each other") { b.session?.people.count == 1 && s.people.count == 1 }
        #expect(b.session?.canEdit == canEdit)
        return (a, b)
    }

    func agentEdits(_ m: CollabMac, _ id: NodeID, _ text: String) throws {
        try CollabMac.write(editedFile(try m.readFile(), id, text), to: try #require(m.fileURL))
    }

    // MARK: Defects 1 and 5: a view-only copy

    /// Defect 1. Vic's copy is view only and nowhere can take a copy of the agent's edit:
    /// his window keeps the file's version and leaves, with nothing in the container
    /// changed, so the next opening, with somewhere to write, keeps the copy then. Opening a
    /// third time adds nothing.
    @Test func aViewOnlyWindowThatLeftOffersTheEditsAgainNextTime() async throws {
        let (a, v) = try await session(canEdit: false)
        let pricing = try topic(v, "Pricing")
        try v.closeFile()
        try agentEdits(v, pricing, "Pricing (agent)")
        let kept = v.kept()
        let mine = folder("Vic")
        v.center.copiesFolder = URL(fileURLWithPath: "/dev/null/kept")
        try setWritable(mine, false)
        let first = try #require(try v.openFile())
        try setWritable(mine, true)
        #expect(first.reopened?.leftSession == true)
        #expect(v.text(pricing) == "Pricing (agent)" && v.store.collab == nil)
        let left = "this window left the session to keep them"
        #expect(v.controller.toast?.text == "Edits made to the file couldn’t be copied · \(left)")
        #expect(v.kept() == kept, "the base and the replica on disk are as they were")
        // The window, on its own now, autosaves and closes: the file keeps the edit.
        try v.closeFile()
        #expect(try v.fileText(pricing) == "Pricing (agent)")
        #expect(v.kept() == kept)
        // Next time there's room for the copy.
        let second = try #require(try v.openFile())
        #expect(second.reopened?.keptAt?.lastPathComponent == "Launch plan (edited while closed).nexus")
        #expect(v.text(pricing) == "Pricing")
        let copy = try NexusPackage.read(from: mine.appending(path: "Launch plan (edited while closed).nexus"))
        #expect(copy.canvases["c1"]?.nodes[pricing]?.text == "Pricing (agent)")
        #expect(copy.manifestExtra["documentID"] == nil)
        #expect(
            v.controller.toast?.text
                == "This session is view only: edits made to the file are in “Launch plan (edited while closed)”")
        try v.closeFile()
        #expect(try v.fileText(pricing) == "Pricing")
        // Opening again with nothing new: no second copy, nothing said.
        let third = try #require(try v.openFile())
        #expect(third.reopened == nil && v.copies() == ["Launch plan (edited while closed).nexus"])
        try v.closeFile()
        #expect(try v.fileText(pricing) == "Pricing")
        #expect(a.text(pricing) == "Pricing")
    }

    /// Defect 5. On the iPad the folder beside the file usually can't be written: the copy
    /// goes to the app's own folder in Files, and the toast says where.
    @Test func aCopyThatCantGoBesideTheFileSaysWhereItWent() async throws {
        let (_, v) = try await session(canEdit: false)
        let pricing = try topic(v, "Pricing")
        try v.closeFile(platform: .iPad)
        try agentEdits(v, pricing, "Pricing (agent)")
        let files = folder("Files")
        v.center.copiesFolder = files
        v.center.copiesFolderName = "On My iPad › OpenNexus"
        try setWritable(folder("Vic"), false)
        let s = try #require(try v.openFile())
        try setWritable(folder("Vic"), true)
        #expect(s.reopened?.keptAt?.deletingLastPathComponent().lastPathComponent == "Files")
        let place = "“Launch plan (edited while closed)” in On My iPad › OpenNexus"
        #expect(v.controller.toast?.text == "This session is view only: edits made to the file are in \(place)")
        #expect(v.copies(in: files) == ["Launch plan (edited while closed).nexus"])
        try v.closeFile(platform: .iPad)
        #expect(try v.fileText(pricing) == "Pricing")
        let again = try #require(try v.openFile())
        #expect(again.reopened == nil && v.copies(in: files).count == 1)
    }

    // MARK: Defect 2: a lost replica

    /// Defect 2, and quitting before the session is live with a lost replica. Ana's replica
    /// is gone and the relay can't be reached: the window keeps the file's version, and
    /// closing keeps nothing new in the container. Once the relay is back the agent's edit
    /// is merged and reaches Ben; the file keeps it.
    @Test func aLostReplicaKeepsNothingUntilItsMergedOnceLive() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let id = try #require(a.currentID)
        try a.closeFile()
        try agentEdits(a, pricing, "Pricing (agent)")
        try FileManager.default.removeItem(at: a.center.file(id, "replica"))
        let kept = a.kept()
        relay.offline = true
        let first = try #require(try a.openFile())
        #expect(first.reopened == nil && a.text(pricing) == "Pricing (agent)")
        try a.closeFile()
        #expect(a.kept() == kept, "nothing kept for the lost replica before it's live")
        #expect(try a.fileText(pricing) == "Pricing (agent)")
        relay.offline = false
        let second = try #require(try a.openFile())
        try await waitUntil("merged once live") { second.reopened?.kind == .merged }
        try await waitUntil("Ben has it") { b.text(pricing) == "Pricing (agent)" }
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (agent)")
        let third = try #require(try a.openFile())
        try await waitUntil("live") { third.status == .live }
        #expect(third.reopened == nil && a.text(pricing) == "Pricing (agent)")
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (agent)")
    }

    // MARK: Defect 3: the file changes while open

    /// Defect 3. Vic's view-only window is open when an agent edits the file: the change
    /// can't join the session, so it's kept as a copy and said so (not "Updated from disk"),
    /// and closing then writes the session's state over the file, the copy kept.
    @Test func aFileChangedUnderAViewOnlyWindowIsKept() async throws {
        let (_, v) = try await session(canEdit: false)
        let pricing = try topic(v, "Pricing")
        let base = try v.readFile()
        try agentEdits(v, pricing, "Pricing (agent)")
        #expect(SessionFile.changedOnDisk(v.store, try v.readFile(), base: base, focus: "c1") == nil)
        #expect(v.text(pricing) == "Pricing")
        #expect(
            v.controller.toast?.text
                == "This session is view only: edits made to the file are in “Launch plan (edited while closed)”")
        let copy = try NexusPackage.read(from: folder("Vic").appending(path: "Launch plan (edited while closed).nexus"))
        #expect(copy.canvases["c1"]?.nodes[pricing]?.text == "Pricing (agent)")
        try v.closeFile()
        #expect(try v.fileText(pricing) == "Pricing")
        let again = try #require(try v.openFile())
        #expect(again.reopened == nil && v.copies().count == 1)
    }

    /// An editor's window merges the change, sends it, and keeps it in the file.
    @Test func aFileChangedUnderAnEditorsWindowJoinsTheSession() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let base = try a.readFile()
        try agentEdits(a, pricing, "Pricing (agent)")
        #expect(SessionFile.changedOnDisk(a.store, try a.readFile(), base: base, focus: "c1") == [])
        try await waitUntil("Ben has it") { b.text(pricing) == "Pricing (agent)" }
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (agent)")
        let again = try #require(try a.openFile())
        #expect(again.reopened == nil && a.text(pricing) == "Pricing (agent)")
    }

    /// A view-only window reverting to a file with edits the session doesn't have.
    @Test func aViewOnlyRevertKeepsTheFilesVersion() async throws {
        let (_, v) = try await session(canEdit: false)
        let pricing = try topic(v, "Pricing")
        try agentEdits(v, pricing, "Pricing (agent)")
        SessionFile.read(v.store, try v.readFile())  // NexusDocument.read(from:) on Revert To Saved
        #expect(v.text(pricing) == "Pricing" && v.copies().count == 1)
        try v.closeFile()
        #expect(try v.fileText(pricing) == "Pricing")
    }

    // MARK: Defect 4: the theme

    /// Defect 4. Ana changed the theme in the session and quit before the file was written;
    /// meanwhile the file's theme was changed too. The session keeps its theme, and the
    /// file's version, theme and all, is kept as a copy beside it.
    @Test func aThemeChangedOnBothSidesKeepsTheFilesVersionInACopy() async throws {
        let (a, b) = try await session()
        let ours: JSONValue = .object(["name": .string("Session")])
        let mine: JSONValue = .object(["name": .string("File")])
        a.store.commitDocument("Theme", focus: "c1") { $0.theme = ours }
        try await waitUntil("Ben has the theme") { b.store.model.theme == ours }
        try await waitUntil("saved") { a.center.record(a.documentID)?.saved.outbox.isEmpty == true }
        try a.closeFile(save: false)
        var f = try a.readFile()
        f.theme = mine
        try CollabMac.write(f, to: try #require(a.fileURL))
        let s = try #require(try a.openFile())
        #expect(s.reopened?.themeClash == true && a.store.model.theme == ours)
        let place = "“Launch plan (edited while closed)”"
        let said = "The theme changed here and in the session · the file’s version is in \(place)"
        #expect(a.controller.toast?.text == said)
        let copy = try NexusPackage.read(from: folder("Ana").appending(path: "Launch plan (edited while closed).nexus"))
        #expect(copy.theme == mine)
        try a.closeFile()
        #expect(try a.readFile().theme == ours)
        let again = try #require(try a.openFile())
        #expect(again.reopened == nil && a.copies().count == 1)
    }

    // MARK: Defect 6: saves that don't write the file

    /// Defect 6. An autosave kept elsewhere (changes waiting to be kept or discarded) isn't
    /// the file: closing without keeping it leaves the file older, and reopening doesn't
    /// take its older values for edits, so Ben's change stays.
    @Test func anAutosaveElsewhereDoesntCountAsTheFile() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        b.rename(pricing, "Pricing (Ben)")
        try await waitUntil("Ana has it") { a.text(pricing) == "Pricing (Ben)" }
        try a.saveToDisk(inPlace: false)
        try await waitUntil("saved") { a.center.record(a.documentID)?.saved.lastSeq ?? 0 >= 2 }
        try a.closeFile(save: false)
        #expect(try a.fileText(pricing) == "Pricing")
        let s = try #require(try a.openFile())
        #expect(s.reopened == nil && a.text(pricing) == "Pricing (Ben)")
        try await Task.sleep(for: .milliseconds(100), clock: .suspending)
        #expect(b.text(pricing) == "Pricing (Ben)")
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (Ben)")
    }

    // MARK: Defect 7: a save that wasn't confirmed

    /// Defect 7. The file was written with "A" and a topic "Extra", and the app crashed
    /// before hearing the save was done; then the session put "Pricing" back and deleted
    /// "Extra". Reopening knows the file holds its own last save (not edits made elsewhere),
    /// so the session's later changes stand.
    @Test func aSaveNotConfirmedBeforeACrashIsntTakenForEdits() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        a.rename(pricing, "A")
        a.controller.select(pricing)
        a.controller.addChild()
        a.controller.editorTextDidChange("Extra")
        a.controller.commitEdit()
        let extra = try topic(a, "Extra")
        try a.saveToDisk(confirm: false)
        a.rename(pricing, "Pricing")
        a.controller.select(extra)
        a.controller.deleteSelection(keepChildren: false)
        try await waitUntil("sent and saved") { a.center.record(a.documentID)?.saved.outbox.isEmpty == true }
        try await Task.sleep(for: .milliseconds(50), clock: .suspending)
        a.crash()
        #expect(try a.fileText(pricing) == "A")
        let s = try #require(try a.openFile())
        #expect(s.reopened == nil)
        #expect(a.text(pricing) == "Pricing" && a.store.model.canvases["c1"]?.nodes[extra] == nil)
        try await waitUntil("Ben agrees") { b.text(pricing) == "Pricing" }
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing")
        #expect(try a.readFile().canvases["c1"]?.nodes[extra] == nil)
    }

    /// The iPad hears of its saves only when it closes: those saves still count, and an
    /// edit made to the file afterwards is merged on its own.
    @Test func theIPadsSavesCountOnceItCloses() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let channels = try topic(a, "Channels")
        a.rename(channels, "Channels (Ana)")
        try a.saveToDisk(confirm: false)
        try await waitUntil("saved") { a.center.record(a.documentID)?.saved.outbox.isEmpty == true }
        try a.closeFile(platform: .iPad)
        try agentEdits(a, pricing, "Pricing (agent)")
        let s = try #require(try a.openFile())
        #expect(s.reopened?.kind == .merged && s.reopened?.clashes == [])
        #expect(a.text(channels) == "Channels (Ana)")
        try await waitUntil("Ben has it") { b.text(pricing) == "Pricing (agent)" }
        try a.closeFile(platform: .iPad)
        #expect(try a.fileText(pricing) == "Pricing (agent)" && a.copies().isEmpty)
    }

    // MARK: Defect 8: copies of the file

    /// Defect 8. A Duplicate (same document id, while the session's window is open) and a
    /// copy of the file elsewhere aren't the session's: they get ids of their own and their
    /// edits stay theirs. The file moved is still the session's.
    @Test func copiesOfTheFileArentTheSessionsButTheFileMovedIs() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let id = try #require(a.currentID)
        // Duplicate: a second window with the same model, no file yet.
        let dup = CanvasHarness(model: a.store.model)
        #expect(SessionFile.opened(dup.controller, documentID: id, fileURL: nil, center: a.center) == nil)
        #expect(dup.store.collab == nil && dup.store.model.manifestExtra["documentID"] != .string(id))
        // A copy of the file in Finder, opened while the original is there.
        try a.closeFile()
        let original = try #require(a.fileURL)
        let copy = original.deletingLastPathComponent().appending(path: "Launch plan copy.nexus")
        try FileManager.default.copyItem(at: original, to: copy)
        a.fileURL = copy
        #expect(try a.openFile() == nil)
        a.rename(pricing, "Pricing (copy)")
        try a.closeFile()
        #expect(try a.readFile().manifestExtra["documentID"] != .string(id))
        try await Task.sleep(for: .milliseconds(100), clock: .suspending)
        #expect(b.text(pricing) == "Pricing")
        // The file itself, moved: still the session's.
        let moved = original.deletingLastPathComponent().appending(path: "Moved.nexus")
        try FileManager.default.moveItem(at: original, to: moved)
        a.fileURL = moved
        let s = try #require(try a.openFile())
        #expect(s.reopened == nil && a.store.collab === s)
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing")
    }

    // MARK: Second review (N1 to N5)

    /// N1. A view-only window offered a Dropbox-style conflicting copy: nothing can be merged
    /// here, so nothing is resolved or moved to the Trash, and the toast says so.
    @Test func aViewOnlyWindowLeavesConflictingCopiesAlone() async throws {
        let (_, v) = try await session(canEdit: false)
        let pricing = try topic(v, "Pricing")
        let url = try #require(v.fileURL)
        let copyURL = url.deletingLastPathComponent().appending(
            path: "Launch plan (Jerry's conflicted copy 2026-12-01).nexus")
        try CollabMac.write(editedFile(try v.readFile(), pricing, "Pricing (Dropbox)"), to: copyURL)
        let found = ConflictCopies.find(for: url, versions: NoVersions())
        #expect(found.map(\.url.lastPathComponent) == [copyURL.lastPathComponent])
        var trashed: [URL] = []
        v.controller.onConflictCopiesMerged = { copies in
            ConflictCopies.finish(copies, of: url, versions: NoVersions(), trash: { trashed.append($0) })
        }
        await v.controller.offerConflictCopies(found)
        v.controller.mergeConflictCopies()
        #expect(trashed.isEmpty && v.controller.conflictCopies == found)
        #expect(v.controller.toast?.text == "This session is view only: the conflicting copies stay as they are")
        try v.closeFile()
        #expect(try NexusPackage.read(from: copyURL).canvases["c1"]?.nodes[pricing]?.text == "Pricing (Dropbox)")
        #expect(try v.fileText(pricing) == "Pricing")
    }

    /// N2. An editor's open window and the file both changed the same topic: both are kept
    /// (the window's in place, the file's as a copy canvas everyone gets), and it's said.
    @Test func aClashWithTheFileWhileOpenKeepsBoth() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let base = try a.readFile()
        a.rename(pricing, "Pricing (Ana)")
        try agentEdits(a, pricing, "Pricing (agent)")
        #expect(SessionFile.changedOnDisk(a.store, try a.readFile(), base: base, focus: "c1") == nil)
        #expect(a.text(pricing) == "Pricing (Ana)")
        let copy = try #require(a.store.model.canvases.values.first { $0.title == "Launch plan (changed on disk)" })
        #expect(copy.nodes.values.contains { $0.text == "Pricing (agent)" })
        let what = "“Pricing (Ana)”"
        #expect(
            a.controller.toast?.text
                == "The file changed on disk and clashed with this copy · kept both versions of \(what)")
        try await waitUntil("Ben has the copy") { b.store.model.canvasOrder.count == 2 }
        try a.closeFile()
        let file = try a.readFile()
        #expect(file.canvasOrder.count == 2 && file.canvases["c1"]?.nodes[pricing]?.text == "Pricing (Ana)")
        let again = try #require(try a.openFile())
        #expect(again.reopened == nil && a.store.model.canvasOrder.count == 2)
    }

    /// N3. The session's file reached by another spelling (`/private/var` for `/var`, a
    /// symlinked folder, other letter case) is still its file: same id, same session, and an
    /// edit made there reaches the others.
    @Test func theSessionsFileSpelledAnotherWayIsStillItsFile() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let id = try #require(a.currentID)
        let original = try #require(a.fileURL)
        try a.closeFile()
        let path = original.path(percentEncoded: false)
        let link = root.appending(path: "Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder("Ana"))
        var spellings = [
            link.appending(path: "Launch plan.nexus"),
            original.deletingLastPathComponent().appending(path: "LAUNCH PLAN.nexus"),
        ]
        if path.hasPrefix("/var/") { spellings.insert(URL(fileURLWithPath: "/private" + path), at: 0) }
        for (i, spelling) in spellings.enumerated() {
            a.fileURL = spelling
            let s = try #require(try a.openFile(), "\(spelling.path(percentEncoded: false))")
            #expect(a.currentID == id && a.store.collab === s)
            a.rename(pricing, "Pricing \(i)")
            try await waitUntil("Ben has it") { b.text(pricing) == "Pricing \(i)" }
            try a.closeFile()
            #expect(a.center.record(id) != nil && a.kept()[2] != nil)
        }
        a.fileURL = original
        let s = try #require(try a.openFile())
        #expect(a.currentID == id && s.reopened == nil && a.text(pricing) == "Pricing \(spellings.count - 1)")
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing \(spellings.count - 1)")
    }

    /// N4a. The same file in a second window (the iPad's scenes) while the session's is open:
    /// not separated, not in the session, and said so.
    @Test func theSameFileInASecondWindowIsntSeparated() async throws {
        let (a, _) = try await session()
        let id = try #require(a.currentID)
        let second = CanvasHarness(model: try a.readFile())
        #expect(SessionFile.opened(second.controller, documentID: id, fileURL: a.fileURL, center: a.center) == nil)
        #expect(second.store.model.manifestExtra["documentID"] == .string(id) && second.store.collab == nil)
        let said = "This document is open in another window, which is in the live session"
        #expect(second.controller.toast?.text == said)
        #expect(a.center.sessions[id]?.store === a.store)
        try a.closeFile()
        #expect(try a.readFile().manifestExtra["documentID"] == .string(id))
        let s = try #require(try a.openFile())
        #expect(a.store.collab === s)
    }

    /// N4b. The iPad reopens the document before its close has finished: the reopened window
    /// takes the session (not separated), and the close finishing later leaves it alone.
    @Test func reopeningWhileTheIPadIsStillClosingTakesTheSession() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let id = try #require(a.currentID)
        let closing = SessionFile.closing(documentID: id, center: a.center)
        try a.saveToDisk(confirm: false)  // the close's last save
        let s = try #require(try a.openFile())
        #expect(s !== closing && a.currentID == id && a.store.collab === s)
        SessionFile.closed(documentID: id, confirmedWrite: true, session: closing, center: a.center)
        #expect(a.center.sessions[id] === s)
        b.rename(pricing, "Pricing (Ben)")
        try await waitUntil("Ana has it") { a.text(pricing) == "Pricing (Ben)" }
        try a.closeFile(platform: .iPad)
        #expect(try a.fileText(pricing) == "Pricing (Ben)")
        #expect(try a.readFile().manifestExtra["documentID"] == .string(id))
    }

    /// N5. A session recorded by 0.4 has no file path: the first file to open with its id is
    /// taken as its file, and from then on a copy elsewhere isn't.
    @Test func aRecordFrom04TakesTheFirstFileToOpen() async throws {
        let (a, _) = try await session()
        let id = try #require(a.currentID)
        let original = try #require(a.fileURL)
        try a.closeFile()
        var r = try #require(a.center.record(id))
        r.file = nil
        try ShareStore.encoder.encode(r).write(to: a.center.file(id, "json"))
        #expect(a.center.record(id)?.file == nil)
        let s = try #require(try a.openFile())
        #expect(a.store.collab === s && a.center.record(id)?.file == original.path(percentEncoded: false))
        try a.closeFile()
        let copy = original.deletingLastPathComponent().appending(path: "Launch plan copy.nexus")
        try FileManager.default.copyItem(at: original, to: copy)
        a.fileURL = copy
        #expect(try a.openFile() == nil)
        #expect(a.currentID != id)
        #expect(
            a.controller.toast?.text
                == "Another file holds this document’s live session, so this one is a document of its own now")
        a.fileURL = original
        #expect(try a.openFile() != nil && a.currentID == id)
        try a.closeFile()
    }

    // MARK: Follow-ups (F1 to F3)

    /// F1. Autosaves that don't write the file (kept elsewhere while changes wait) don't move
    /// what the window knows the file holds; so when an agent edits the file, Ana's and Ben's
    /// edits since aren't taken for things the file "changed" back, and all three survive.
    @Test func autosavesElsewhereDontMoveTheMergeBase() async throws {
        let (a, b) = try await session()
        let pricing = try topic(a, "Pricing")
        let channels = try topic(a, "Channels")
        let timeline = try topic(a, "Timeline")
        a.rename(channels, "Channels (Ana)")
        try a.saveToDisk(inPlace: false)
        b.rename(timeline, "Timeline (Ben)")
        try await waitUntil("Ana has Ben's") { a.text(timeline) == "Timeline (Ben)" }
        try a.saveToDisk(inPlace: false)
        try agentEdits(a, pricing, "Pricing (agent)")
        #expect(try a.diskChanged() == [])
        #expect(a.text(pricing) == "Pricing (agent)" && a.text(channels) == "Channels (Ana)")
        #expect(a.text(timeline) == "Timeline (Ben)")
        try await waitUntil("Ben has the agent's") { b.text(pricing) == "Pricing (agent)" }
        #expect(b.text(channels) == "Channels (Ana)" && b.text(timeline) == "Timeline (Ben)")
        try a.closeFile()
        let file = try a.readFile().canvases["c1"]
        #expect(file?.nodes[pricing]?.text == "Pricing (agent)" && file?.nodes[channels]?.text == "Channels (Ana)")
        #expect(file?.nodes[timeline]?.text == "Timeline (Ben)")
    }

    /// F2. Only copies read and merged are resolved or moved to the Trash: an unreadable copy
    /// from another sync app and an unreadable iCloud version stay, still offered, and it's said.
    @Test func onlyCopiesReadAndMergedAreResolvedOrTrashed() async throws {
        let (a, b) = try await session()
        let url = try #require(a.fileURL)
        let dir = url.deletingLastPathComponent()
        func with(_ id: CanvasID, _ title: String) throws -> DocumentModel {
            var d = try a.readFile()
            let c = Canvas(id: id, title: title, rootText: title)
            d.canvases[id] = c
            d.canvasOrder.append(id)
            return d
        }
        let readable = dir.appending(path: "Launch plan (Jerry's conflicted copy 2026-12-01).nexus")
        try CollabMac.write(try with("c8", "From Dropbox"), to: readable)
        let unreadable = dir.appending(path: "Launch plan.sync-conflict-20261201-101112-ABCDEFG.nexus")
        try Data("not a map".utf8).write(to: unreadable)
        let goodVersion = folder("Versions").appending(path: "v1.nexus")
        try CollabMac.write(try with("c9", "From iCloud"), to: goodVersion)
        let badVersion = folder("Versions").appending(path: "v2.nexus")
        try Data("still downloading".utf8).write(to: badVersion)
        let versions = RecordingVersions([
            ConflictCopy(url: goodVersion, source: "iCloud Drive", isVersion: true),
            ConflictCopy(url: badVersion, source: "iCloud Drive", isVersion: true),
        ])
        let found = ConflictCopies.find(for: url, versions: versions)
        #expect(found.count == 4)
        var trashed: [URL] = []
        a.controller.onConflictCopiesMerged = { copies in
            ConflictCopies.finish(copies, of: url, versions: versions, trash: { trashed.append($0) })
        }
        await a.controller.offerConflictCopies(found)
        a.controller.mergeConflictCopies()
        // (`find` marks copies as directories, so names are compared, not URLs.)
        #expect(trashed.map(\.lastPathComponent) == [readable.lastPathComponent])
        #expect(versions.resolved.map(\.lastPathComponent) == ["v1.nexus"])
        #expect(
            Set(a.controller.conflictCopies.map(\.url.lastPathComponent))
                == [unreadable.lastPathComponent, badVersion.lastPathComponent])
        #expect(a.controller.toast?.text.hasPrefix("Couldn’t read the ") == true)
        #expect(FileManager.default.fileExists(atPath: unreadable.path(percentEncoded: false)))
        try await waitUntil("Ben has both") { b.store.model.canvasOrder.count == 3 }
        try a.closeFile()
        #expect(Set(try a.readFile().canvases.values.map(\.title)).isSuperset(of: ["From Dropbox", "From iCloud"]))
    }

    /// F3. Two saves under way at once: each moves the base to what it wrote, and the later
    /// one's pending version stays pending until it's done.
    @Test func twoSavesAtOnceEachRecordWhatTheyWrote() async throws {
        let (a, _) = try await session()
        let pricing = try topic(a, "Pricing")
        let live = try #require(a.session)
        let first = a.fileBase.begin(inPlace: true)
        a.fileBase.writing(first, store: a.store)
        a.rename(pricing, "Pricing (later)")
        let second = a.fileBase.begin(inPlace: true)
        a.fileBase.writing(second, store: a.store)
        a.fileBase.finished(first, ok: true, store: a.store, url: a.fileURL)
        #expect(a.fileBase.model?.canvases["c1"]?.nodes[pricing]?.text == "Pricing")
        #expect(live.fileBase?.canvases["c1"]?.nodes[pricing]?.text == "Pricing")
        #expect(live.nextBase?.canvases["c1"]?.nodes[pricing]?.text == "Pricing (later)")
        a.fileBase.finished(second, ok: true, store: a.store, url: a.fileURL)
        #expect(live.fileBase?.canvases["c1"]?.nodes[pricing]?.text == "Pricing (later)")
        #expect(live.nextBase == nil)
        try a.closeFile()
        #expect(try a.fileText(pricing) == "Pricing (later)")
    }

    // MARK: Nothing new

    /// Opening and closing twice with nothing changed anywhere: no copies, nothing said,
    /// the document the same size, the file the same.
    @Test func reopeningWithNoEditsChangesNothing() async throws {
        let (a, _) = try await session()
        try a.closeFile()
        let before = try a.readFile()
        for _ in 0..<2 {
            let s = try #require(try a.openFile())
            #expect(s.reopened == nil && a.controller.toast == nil)
            try a.closeFile()
        }
        let after = try a.readFile()
        #expect(sharedCanonical(after) == sharedCanonical(before))
        #expect(after.canvasOrder.count == 1 && a.copies().isEmpty)
    }
}
