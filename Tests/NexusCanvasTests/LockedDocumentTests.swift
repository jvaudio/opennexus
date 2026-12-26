import Foundation
import NexusInterchange
import NexusKeys
import SwiftUI
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusSync

// Lock follow-ups R7: what is left of a document once its password has sealed it. No file of an audio note
// (OPN-505), no sheet with its content and nothing that writes into the placeholder, no command from
// outside while the consent sheet asks (OPN-506), and no capture that is dropped without a word (OPN-507).

/// A recorder that writes its file at once, as the system's does.
@MainActor
final class StandInNoteRecorder: NoteRecorder {
    static let sound = Data("sound".utf8)
    let url: URL
    private(set) var records = false
    var currentTime: TimeInterval { 3 }

    init(_ url: URL) { self.url = url }

    func record() -> Bool {
        records = (try? Self.sound.write(to: url)) != nil
        return records
    }
    func stop() { records = false }
}

@MainActor
@Suite(.serialized) struct LockedDocumentTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "locked-\(UUID().uuidString)")

    /// Every file under `root` but the locks of `PrivateFiles`, which are empty.
    func files() -> [URL] {
        let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        return (all?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                && $0.lastPathComponent != PrivateFiles.lockName
        }
    }

    func clean() { try? FileManager.default.removeItem(at: root) }

    // MARK: Audio notes (OPN-505)

    enum End: CaseIterable {
        case locked, closed, saved
    }

    /// What the document's window made to record with.
    final class Made {
        var recorder: StandInNoteRecorder?
    }

    /// However an audio note ends, its file, which isn't encrypted, is gone. Locked, nothing of it is in
    /// the document, and it's said that it was stopped.
    @Test(arguments: End.allCases) func noFileOfAnAudioNoteIsLeft(_ end: End) throws {
        defer { clean() }
        let h = CanvasHarness(model: launchPlanDocument())
        let c = h.controller
        let made = Made()
        c.privateFiles = PrivateFiles(root: root)
        c.noteRecorder = {
            made.recorder = StandInNoteRecorder($0)
            return made.recorder
        }
        c.startAudioNote()
        #expect(made.recorder?.records == true && c.audioNote != nil && files().count == 1)
        let locked = AILockTests.placeholder(h.canvas.root)
        switch end {
        case .locked: h.store.seal(showing: locked)
        case .closed: c.cancelAudioNote()
        case .saved: c.finishAudioNote(on: h.canvas.root)
        }
        #expect(made.recorder?.records == false && c.audioNote == nil && files().isEmpty)
        #expect(c.recordingStopped == (end == .locked))
        if end == .locked { #expect(h.store.model == locked) }
        let audio = h.canvas.nodes[h.canvas.root]?.audio
        #expect((audio != nil) == (end == .saved))
        if let audio { #expect(h.store.model.assets[audio.asset] == StandInNoteRecorder.sound && audio.duration == 3) }
    }

    /// Killed while it recorded: the next launch removes the file, an older version's too, and nothing else.
    @Test func whatAKillLeftGoesAtTheNextLaunch() throws {
        defer { clean() }
        // Its lock goes with it, as the system lets go of a killed app's.
        try leave()
        let old = root.appending(path: "opennexus-note-\(UUID().uuidString).m4a")
        let other = root.appending(path: "Another app's.m4a")
        for url in [old, other] { try StandInNoteRecorder.sound.write(to: url) }
        try touch(old, minutesAgo: 11)
        let next = PrivateFiles(root: root)
        let now = try next.url(named: "Note.m4a")
        try StandInNoteRecorder.sound.write(to: now)
        next.removeLeftovers()
        #expect(Set(files().map(\.lastPathComponent)) == ["Note.m4a", "Another app's.m4a"])
        #expect(FileManager.default.fileExists(atPath: now.path(percentEncoded: false)))
        next.removeAll()
        #expect(files().map(\.lastPathComponent) == ["Another app's.m4a"])
    }

    /// A launch that recorded a note and ended without cleaning up.
    func leave() throws {
        let killed = PrivateFiles(root: root)
        try StandInNoteRecorder.sound.write(to: try killed.url(named: "Note.m4a"))
        withExtendedLifetime(killed) {}
    }

    func touch(_ url: URL, minutesAgo: Double) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-minutesAgo * 60)],
            ofItemAtPath: url.path(percentEncoded: false))
    }

    /// Another copy of the app that runs keeps what it has, however old, when this one is launched; once it
    /// has ended without cleaning up, that goes.
    @Test func anotherRunningCopyKeepsItsFiles() throws {
        defer { clean() }
        var other: PrivateFiles? = PrivateFiles(root: root)
        let note = try #require(try other?.url(named: "Note.m4a"))
        try StandInNoteRecorder.sound.write(to: note)
        let launch = note.deletingLastPathComponent().deletingLastPathComponent()
        try touch(launch, minutesAgo: 60)
        PrivateFiles(root: root).removeLeftovers()
        #expect(FileManager.default.fileExists(atPath: note.path(percentEncoded: false)))
        #expect(other != nil)
        other = nil
        PrivateFiles(root: root).removeLeftovers()
        #expect(files().isEmpty)
    }

    /// Where nothing says whether it's in use, only what lay untouched for ten minutes is taken for left: a
    /// folder with no lock yet, and an older version's note.
    @Test func whatHasNoLockIsLeftAloneForAWhile() throws {
        defer { clean() }
        let manager = FileManager.default
        let folder = root.appending(path: "\(PrivateFiles.name)/\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = root.appending(path: "opennexus-note-\(UUID().uuidString).m4a")
        try StandInNoteRecorder.sound.write(to: note)
        func there(_ url: URL) -> Bool { manager.fileExists(atPath: url.path(percentEncoded: false)) }
        for url in [folder, note] { try touch(url, minutesAgo: 9) }
        PrivateFiles(root: root).removeLeftovers()
        #expect(there(folder) && there(note))
        for url in [folder, note] { try touch(url, minutesAgo: 11) }
        PrivateFiles(root: root).removeLeftovers()
        #expect(!there(folder) && !there(note))
    }

    /// The folder has the app's name, as others can use the same temporary folder.
    @Test func thePrivateFolderIsNamedForTheApp() throws {
        defer { clean() }
        _ = try PrivateFiles(root: root).url(named: "Note.m4a")
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))
        #expect(names == ["com.opennexus.OpenNexus.private"])
    }

    /// Only this account can open the folder, and a name from a document can't lead out of it.
    @Test func aPrivateFileStaysInItsFolder() throws {
        defer { clean() }
        let p = PrivateFiles(root: root)
        for name in ["../../Out.pdf", "/etc/Out.pdf", "..", ""] {
            let url = try p.url(named: name)
            #expect(url.standardizedFileURL.path().hasPrefix(root.standardizedFileURL.path()), "\(name)")
            let folder = url.deletingLastPathComponent().path(percentEncoded: false)
            let mode = try FileManager.default.attributesOfItem(atPath: folder)[.posixPermissions] as? Int
            #expect(mode == 0o700)
        }
    }

    // MARK: Sheets

    static let revision = HeadRecord(
        revision: "r1", parents: [], device: "Mac", date: Date(timeIntervalSince1970: 1_800_000_000),
        path: "Plan.nexus",
        files: [:])

    /// Nothing goes into the placeholder, by whichever way, and the person is told why. Unlocked, edits work.
    @Test func thePlaceholderTakesNoEdit() {
        let h = CanvasHarness(model: launchPlanDocument())
        let c = h.controller
        let document = h.store.model
        let locked = AILockTests.placeholder(h.canvas.root)
        h.store.seal(showing: locked)
        #expect(h.store.isLocked)
        AILockTests.rename(c, "Typed")
        #expect(c.toast?.text == "Enter the document’s password to change this")
        c.addCanvas(NexusCore.Canvas(id: "c9", title: "New", rootText: "New"))
        c.applyRevision(document, from: Self.revision)
        _ = h.store.commitDocument("Merge", focus: "c1") { d in d.assets["a.png"] = Data("content".utf8) }
        #expect(h.store.model == locked && !h.undo.stack.canUndo)
        h.store.replace(with: document)
        #expect(!h.store.isLocked)
        AILockTests.rename(c, "Typed")
        #expect(h.text(h.canvas.root) == "Typed")
    }

    /// A new document's own first content isn't a locked one's.
    @Test func aNewDocumentIsntLocked() {
        let store = DocumentStore(unread: .blank())
        store.seal(showing: .blank())
        #expect(!store.isLocked)
        store.contentIsNew()
        #expect(!store.isLocked && store.commitDocument("Edit", focus: "c1") { $0.canvases["c1"]?.title = "A" } != nil)
        SessionFile.openedLocked(store)
        #expect(store.isLocked)
    }

    /// Every sheet, panel and bar that holds the document's content, or could write, goes at a lock.
    @Test func theSheetsGoAtALock() async {
        let h = CanvasHarness(model: launchPlanDocument())
        let c = h.controller
        c.openMerge()
        c.openTaskEditor(h.canvas.root)
        c.openConvert()
        c.openExport()
        c.openPrint()
        c.openMapShot()
        c.openPalette()
        c.jump = JumpState()
        c.snapshots = []
        c.syncHistory = SyncHistoryState()
        c.promptBar = PromptBarState(anchor: h.canvas.root, text: "The merger")
        c.importReport = ImportReport(source: "The merger", format: "Text")
        c.passwordSheet = true
        c.updateSearch(query: "Pricing", replacement: "The merger")
        c.filterClauses = [.init(field: "label", op: .equals, value: "merger")]
        c.tagHighlight = ["label:merger"]
        let gate = Gate()
        let restoring = Task { await gate.pass() }
        c.restoring = restoring
        #expect(c.mergeState != nil && c.taskEditor != nil && c.convert != nil && c.exportState != nil)
        #expect(c.printState != nil && c.mapShot != nil && !c.search.matches.isEmpty)
        h.store.seal(showing: AILockTests.placeholder(h.canvas.root))
        #expect(c.mergeState == nil && c.taskEditor == nil && c.convert == nil && c.exportState == nil)
        #expect(c.printState == nil && c.mapShot == nil && c.palette == nil && c.jump == nil)
        #expect(c.snapshots == nil && c.syncHistory == nil && c.promptBar == nil && c.importReport == nil)
        #expect(!c.passwordSheet && c.search == SearchState() && c.filterClauses.isEmpty && c.tagHighlight.isEmpty)
        #expect(restoring.isCancelled && c.restoring == nil)
        gate.open()
        await restoring.value
    }

    /// The sizes measured for the document's texts are kept by those texts, and go at a lock.
    @Test func theTextsThatWereMeasuredGoAtALock() {
        let h = CanvasHarness(model: launchPlanDocument())
        func measured() -> String {
            var all = ""
            dump(h.controller.builder.measurer, to: &all)
            return all
        }
        #expect(measured().contains("Pricing"), "the test can see them")
        h.store.seal(showing: AILockTests.placeholder(h.canvas.root))
        #expect(!measured().contains("Pricing"))
    }

    /// What was still to be said of a merge names topics: a lock in between, and it isn't said.
    @Test func whatNamesTopicsIsntSaidOverALock() {
        let h = CanvasHarness(model: launchPlanDocument())
        h.controller.showContentToast("Kept your version of Pricing")
        #expect(h.controller.toast?.text == "Kept your version of Pricing")
        h.store.seal(showing: AILockTests.placeholder(h.canvas.root))
        #expect(h.controller.toast == nil)
        h.controller.showContentToast("Kept your version of Pricing")
        #expect(h.controller.toast == nil)
    }

    // MARK: Commands from outside (OPN-506)

    /// While the consent sheet asks, or the document is locked, Run Command does nothing and says why; it
    /// neither agrees nor declines.
    @Test func aCommandFromOutsideWaitsForTheSheet() async {
        let r = RoutedCanvas()
        var window: [CommandID] = []
        let before = r.h.canvas
        await r.ask()
        #expect(r.c.aiConsent != nil)
        for id in [CommandID.addChild, "window.unknown"] {
            let why = r.c.runFromOutside(id) { window.append($0) }
            #expect(why == "OpenNexus is asking whether to send an AI request. Answer that first.")
        }
        #expect(r.h.canvas == before && window.isEmpty && r.c.aiConsent != nil)
        #expect(r.settings.consent(for: "openai") == nil && r.transport.requests.isEmpty)
        r.c.declineToSend()
        #expect(r.c.runFromOutside(.addChild) { window.append($0) } == nil && r.h.canvas != before)
        #expect(r.c.runFromOutside("window.unknown") { window.append($0) } == nil && window == ["window.unknown"])
        let locked = AILockTests.placeholder(r.h.canvas.root)
        r.h.store.seal(showing: locked)
        #expect(r.c.runFromOutside(.addChild) { window.append($0) } != nil && r.h.store.model == locked)
    }

    // MARK: Captures (OPN-507)

    static let ideas = [
        CaptureComposer.Item(
            text: "Call the notary", note: "Before May", link: "https://example.com", children: ["Fee"])
    ]

    func topics(_ store: DocumentStore) -> [String] {
        let c = store.model.orderedCanvases[0]
        return c.nodes[c.root]?.children.compactMap { c.nodes[$0]?.text } ?? []
    }

    static let plan = URL(fileURLWithPath: "/Maps/Plan.nexus")

    static func key(_ password: String = "Correct horse") -> PackageCrypto.Key {
        PackageCrypto.derive(password: password, info: PackageCrypto.newInfo(hint: nil))
    }

    /// The captures for the plan, encrypted with `key`, sent while it's closed.
    func capture(_ waiting: WaitingCaptures, for document: DocumentModel, _ key: PackageCrypto.Key) throws {
        let closed = DocumentStore(unread: .blank())
        SessionFile.openedLocked(closed)
        let blank = closed.model
        let sealed = try PackageCrypto.encrypt(NexusPackage.files(for: document), with: key)
        let landing = waiting.land(
            Self.ideas, image: Data("no picture".utf8), in: closed, at: Self.plan, locked: sealed)
        #expect(landing == .waits && closed.model == blank && files().count == 1)
    }

    /// `document` read from its file with `key`, by a later launch, and what waits for it looked for: by the
    /// read, as in the app. It would look among the app's own otherwise, and forget the ids of these.
    func opened(
        _ document: DocumentModel, _ key: PackageCrypto.Key?, at url: URL, _ waiting: WaitingCaptures
    ) -> DocumentStore {
        let store = DocumentStore(unread: .blank())
        store.savedAt = url
        WaitingCaptures.$current.withValue(waiting) { SessionFile.read(store, document, key: key) }
        return store
    }

    /// A save of the document's own file, that ends well or not.
    func save(_ store: DocumentStore, ok: Bool) {
        let ticket = SessionFile.willSave(store, inPlace: true)
        SessionFile.wrote(store, ok: ok, ticket: ticket)
    }

    func count(_ store: DocumentStore) -> Int { topics(store).filter { $0 == "Call the notary" }.count }

    /// A map that is open and locked takes no capture: it's kept, sealed, and added when the password opens
    /// the map. It's kept on until a save that holds it is written, and is added once, whatever comes between.
    @Test func aCaptureForAnOpenLockedMapWaits() throws {
        defer { clean() }
        let waiting = WaitingCaptures(folder: root, secrets: MemorySecrets())
        let store = DocumentStore(model: launchPlanDocument())
        let (document, key) = (store.model, Self.key())
        store.savedAt = Self.plan
        SessionFile.locked(store, placeholder: CollabFileTests.lockedPlaceholder)
        let locked = store.model
        let sealed = try PackageCrypto.encrypt(NexusPackage.files(for: document), with: key)
        #expect(waiting.land(Self.ideas, in: store, at: Self.plan, locked: sealed) == .waits)
        #expect(store.model == locked && files().count == 1)
        for file in files() {
            let data = try Data(contentsOf: file)
            #expect(data.range(of: Data("notary".utf8)) == nil && data.range(of: Data("Plan".utf8)) == nil)
        }
        var saves = 0
        store.onNeedsSave = { saves += 1 }
        WaitingCaptures.$current.withValue(waiting) { _ = SessionFile.unlocked(store, document, key: key) }
        #expect(count(store) == 1 && saves == 1 && store.askedCaptures.isEmpty)
        let c = store.model.orderedCanvases[0]
        let node = c.nodes.values.first { $0.text == "Call the notary" }
        #expect(node?.note?.text == "Before May" && node?.link == "https://example.com" && node?.children.count == 1)
        #expect(store.notices.contains("Added 1 capture that waited"))
        #expect(files().count == 1, "not saved yet")
        save(store, ok: false)
        #expect(files().count == 1, "the save failed")
        // Locked and unlocked again before it's saved: what it held is in memory.
        let held = store.model
        SessionFile.locked(store, placeholder: CollabFileTests.lockedPlaceholder)
        WaitingCaptures.$current.withValue(waiting) { _ = SessionFile.unlocked(store, held, key: key) }
        #expect(count(store) == 1 && files().count == 1)
        save(store, ok: true)
        #expect(files().isEmpty && count(store) == 1)
    }

    /// A save that was under way when the capture went in doesn't hold it.
    @Test func anEarlierSaveDoesntCount() throws {
        defer { clean() }
        let waiting = WaitingCaptures(folder: root, secrets: MemorySecrets())
        let (document, key) = (launchPlanDocument(), Self.key())
        try capture(waiting, for: document, key)
        let store = DocumentStore(unread: .blank())
        SessionFile.read(store, document, key: key)
        let ticket = SessionFile.willSave(store, inPlace: true)
        waiting.landWaiting(in: store, at: Self.plan)
        SessionFile.wrote(store, ok: true, ticket: ticket)
        #expect(count(store) == 1 && files().count == 1)
    }

    /// A closed encrypted map without its password at hand: kept, for a later launch too. The app dies before
    /// the save: it's added again next time. It dies after the save, before the kept one was removed: it's
    /// only removed. A map with neither the place nor the encryption, or without a password, doesn't get it.
    @Test func aCaptureForAClosedEncryptedMapWaits() throws {
        defer { clean() }
        let secrets = MemorySecrets()
        let (document, key) = (launchPlanDocument(), Self.key())
        try capture(WaitingCaptures(folder: root, secrets: secrets), for: document, key)
        let later = WaitingCaptures(folder: root, secrets: secrets)
        let other = opened(document, Self.key("Other"), at: URL(fileURLWithPath: "/Maps/Other.nexus"), later)
        #expect(count(other) == 0 && other.askedCaptures.isEmpty)
        let plain = opened(document, nil, at: Self.plan, later)
        #expect(count(plain) == 0 && plain.askedCaptures.isEmpty, "a plain file in its place")
        let died = opened(document, key, at: Self.plan, later)
        #expect(count(died) == 1 && died.model.assets.values.contains(Data("no picture".utf8)))
        #expect(files().count == 1)
        let again = opened(document, key, at: Self.plan, later)
        #expect(count(again) == 1 && files().count == 1)
        let saved = try NexusPackage.read(files: NexusPackage.files(for: again.model))
        let once = opened(saved, key, at: Self.plan, later)
        #expect(count(once) == 1 && files().isEmpty)
    }

    /// Two running copies of the app that keep their first capture at once: both find no key, and one makes it
    /// first. The other takes that one, so both captures can be opened later.
    @Test func twoAppsKeepWithOneKey() throws {
        defer { clean() }
        let shared = MemorySecrets()
        let other = WaitingCaptures(folder: root, secrets: shared)
        let late = LateSecrets(shared)
        let marks: Set<String> = ["plan"]
        func waiting(_ text: String) -> WaitingCaptures.Waiting {
            .init(path: "/Maps/Plan.nexus", marks: marks, topics: [.init(text: text, children: [])])
        }
        late.meanwhile = { #expect(other.keep(waiting("First"))) }
        #expect(WaitingCaptures(folder: root, secrets: late).keep(waiting("Second")))
        let found = other.find(path: "/Maps/Plan.nexus", marks: marks)
        #expect(!found.unreadable && Set(found.sure.map(\.text)) == ["First", "Second"])
    }

    enum Doubt: CaseIterable {
        /// A copy made in Finder: the same encryption in another place.
        case copy
        /// Another encrypted map put in its place.
        case another
    }

    /// With only the place or only the encryption the same, nothing is added by itself: the person is asked,
    /// with their own text, and it goes in, waits on, or is taken back.
    @Test(arguments: Doubt.allCases, [AskedCapture.Answer.add, .keepWaiting, .takeBack])
    func aDoubtfulMapIsAskedAbout(_ doubt: Doubt, _ answer: AskedCapture.Answer) throws {
        defer { clean() }
        let waiting = WaitingCaptures(folder: root, secrets: MemorySecrets())
        let (document, key) = (launchPlanDocument(), Self.key())
        try capture(waiting, for: document, key)
        let copy = URL(fileURLWithPath: "/Maps/Plan copy.nexus")
        let store =
            doubt == .copy
            ? opened(document, key, at: copy, waiting) : opened(document, Self.key("Other"), at: Self.plan, waiting)
        let c = CanvasController(store: store)
        c.host = MemoryCanvasHost()
        c.pasteboard = MemoryPasteboard()
        let before = store.model
        #expect(count(store) == 0 && store.askedCaptures.count == 1 && c.asksAboutCapture)
        #expect(store.askedCaptures.first?.waiting.text == "Call the notary\n- Fee\nBefore May\nhttps://example.com")
        c.answerCapture(answer)
        #expect(!c.asksAboutCapture && count(store) == (answer == .add ? 1 : 0))
        #expect(files().count == (answer == .takeBack ? 0 : 1))
        let taken = c.pasteboard.string(forType: .string)?.contains("Call the notary") == true
        #expect(taken == (answer == .takeBack))
        if answer != .add { #expect(store.model == before) }
        save(store, ok: true)
        #expect(files().isEmpty == (answer != .keepWaiting))
    }

    /// The question doesn't show over Present: it waits for the end.
    @Test func theQuestionWaitsForPresentToEnd() throws {
        defer { clean() }
        let waiting = WaitingCaptures(folder: root, secrets: MemorySecrets())
        let (document, key) = (launchPlanDocument(), Self.key())
        try capture(waiting, for: document, key)
        let store = opened(document, key, at: URL(fileURLWithPath: "/Maps/Copy.nexus"), waiting)
        let c = CanvasController(store: store)
        c.host = MemoryCanvasHost()
        func height(_ c: CanvasController) -> CGFloat {
            NSHostingView(rootView: AskedCaptureView(controller: c)).fittingSize.height
        }
        let none = height(CanvasController(store: DocumentStore(model: .blank())))
        #expect(c.asksAboutCapture && height(c) > none)
        c.startPresent()
        #expect(!c.asksAboutCapture && height(c) == none && store.askedCaptures.count == 1)
        c.endPresent()
        #expect(c.asksAboutCapture && height(c) > none)
    }

    /// Refused text goes back to the person, for Quick Capture's field, and into no file. A picture has none
    /// to go back to: it opens as a map of its own, which is said to have no password.
    @Test func aRefusedCaptureGoesBackToThePerson() {
        let field = WaitingCaptures.home(of: Self.ideas, image: nil, for: "Plan")
        #expect(field == .field("Call the notary\n- Fee\nBefore May\nhttps://example.com"))
        guard case .map(let map, let line) = WaitingCaptures.home(of: Self.ideas, image: Data("p".utf8), for: "Plan")
        else {
            Issue.record("a picture has no field")
            return
        }
        #expect(map.assets.values.contains(Data("p".utf8)))
        #expect(line == "This couldn’t be added to “Plan”. It’s in a new map of its own, which has no password.")
    }

    /// A change made before the document has a window is saved once it has one.
    @Test func aChangeBeforeTheWindowIsSavedLater() {
        let store = DocumentStore(model: .blank())
        store.needsSave()
        var saves = 0
        store.onNeedsSave = { saves += 1 }
        #expect(saves == 1)
        store.onNeedsSave = { saves += 1 }
        #expect(saves == 1)
        store.needsSave()
        #expect(saves == 2)
    }

    /// Locked again under the question: it goes, and is asked again after the next unlock.
    @Test func theQuestionGoesAtALock() throws {
        defer { clean() }
        let waiting = WaitingCaptures(folder: root, secrets: MemorySecrets())
        let (document, key) = (launchPlanDocument(), Self.key())
        try capture(waiting, for: document, key)
        let store = opened(document, key, at: URL(fileURLWithPath: "/Maps/Copy.nexus"), waiting)
        #expect(store.askedCaptures.count == 1)
        SessionFile.locked(store, placeholder: CollabFileTests.lockedPlaceholder)
        #expect(store.askedCaptures.isEmpty && files().count == 1)
        WaitingCaptures.$current.withValue(waiting) { _ = SessionFile.unlocked(store, document, key: key) }
        #expect(store.askedCaptures.count == 1)
    }

    /// The Keychain can't be read, or has lost the key, at the unlock: nothing is added or removed, and it's
    /// said that captures wait. With none waiting nothing is said.
    @Test(arguments: [false, true]) func anUnreadableKeychainIsSaid(_ lost: Bool) throws {
        defer { clean() }
        let secrets = FailingSecrets()
        let waiting = WaitingCaptures(folder: root, secrets: secrets)
        let (document, key) = (launchPlanDocument(), Self.key())
        let line = "Captures are waiting for a locked map and can’t be opened right now. They’re kept."
        secrets.failing = true
        #expect(!opened(document, key, at: Self.plan, waiting).notices.contains(line), "none waits")
        secrets.failing = false
        try capture(waiting, for: document, key)
        let kept = try #require(secrets.secret("key"))
        if lost { secrets.deleteSecret("key") } else { secrets.failing = true }
        let store = opened(document, key, at: Self.plan, waiting)
        #expect(store.notices.contains(line) && count(store) == 0 && files().count == 1)
        secrets.failing = false
        #expect(lost == (secrets.secret("key") == nil), "no new key is made")
        secrets.setSecret(kept, "key")
        #expect(count(opened(document, key, at: Self.plan, waiting)) == 1)
    }

    // MARK: Files outside the document

    /// An attachment opened from a window that has closed since: a lock of its document closes it and its
    /// file goes; another document's lock doesn't touch it.
    @Test func aLockClosesTheQuickLookOfAClosedWindow() throws {
        defer { clean() }
        let made = PrivateFiles(root: root)
        let preview = AttachmentPreview()
        var hidden = 0
        preview.hidePanel = { hidden += 1 }
        let (store, other) = (DocumentStore(model: launchPlanDocument()), DocumentStore(model: .blank()))
        let url = try made.url(named: "Contract.pdf")
        try StandInNoteRecorder.sound.write(to: url)
        // The window that opened it isn't in this at all: only its document is.
        preview.take(url, of: store, in: made)
        preview.close(for: other)
        #expect(hidden == 0 && files().count == 1)
        preview.close(for: store)
        #expect(hidden == 1 && files().isEmpty)
        preview.close(for: store)
        #expect(hidden == 1)
    }

    /// Only a file made here in this launch counts as the app's own, however another path is written. This
    /// asks the check alone, which removes nothing: no path outside is ever handed to `remove` in a test.
    @Test func onlyThisLaunchsFilesAreItsOwn() throws {
        defer { clean() }
        let p = PrivateFiles(root: root)
        let own = try p.url(named: "Note.m4a")
        let place = own.deletingLastPathComponent()
        let launch = place.deletingLastPathComponent()
        let elsewhere = root.appending(path: "Home/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let link = launch.appending(path: UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let another = try PrivateFiles(root: root).url(named: "Note.m4a")
        let up = "../../../Home/\(elsewhere.lastPathComponent)/Thesis.txt"
        let others = [
            elsewhere.appending(path: "Thesis.txt"), elsewhere, root, launch, place, another,
            launch.appending(path: "Note.m4a"), link.appending(path: "Thesis.txt"), place.appending(path: up),
            place.appending(path: "Deeper/Note.m4a"), try #require(URL(string: "https://example.com/a/b")),
        ]
        #expect(p.owns(own))
        for url in others { #expect(!p.owns(url), "\(url)") }
    }

    /// Where it can't be sealed it isn't kept in the clear: it's refused, and Quick Capture says so and has
    /// the text back.
    @Test func aCaptureThatCantBeSealedIsRefusedAloud() {
        defer { clean() }
        let secrets = MemorySecrets()
        secrets.failWrites = true
        let store = DocumentStore(model: launchPlanDocument())
        SessionFile.locked(store, placeholder: CollabFileTests.lockedPlaceholder)
        let landing = WaitingCaptures(folder: root, secrets: secrets)
            .land(Self.ideas, in: store, at: URL(fileURLWithPath: "/Maps/Plan.nexus"))
        #expect(landing == .refused && files().isEmpty)
        let model = QuickCaptureModel(targets: CaptureTargets(recents: []))
        model.onSave = { text, target in model.landed(landing, text, in: target.title) }
        model.text = "Call the notary"
        model.save()
        #expect(model.text == "Call the notary" && model.saved == nil)
        #expect(model.problem == "This couldn’t be added to “Inbox map”.")
        // The next idea is being typed when the word of the last one comes: neither is lost.
        model.text = "Buy stamps"
        model.landed(landing, "Call the notary", in: "Inbox map")
        #expect(model.text == "Call the notary\nBuy stamps")
        model.onSave = { text, target in model.landed(.waits, text, in: target.title) }
        model.save()
        #expect(model.text.isEmpty && model.saved == nil && model.problem?.contains("is locked") == true)
        let map = WaitingCaptures.newMap(Self.ideas)
        #expect(map.canvases["c1"]?.nodes.values.contains { $0.text == "Call the notary" } == true)
    }

    /// An open map that isn't locked gets it at once, as before.
    @Test func aCaptureForAnOpenMapLands() {
        defer { clean() }
        let store = DocumentStore(model: launchPlanDocument())
        let landing = WaitingCaptures(folder: root, secrets: MemorySecrets())
            .land(Self.ideas, in: store, at: URL(fileURLWithPath: "/Maps/Plan.nexus"))
        #expect(landing == .added && landing.line("Plan") == nil && topics(store).last == "Call the notary")
        #expect(files().isEmpty)
    }

    // MARK: What waited for Present

    /// Each result lands on the canvas it was asked for on, whichever is shown by then: a translation and a
    /// picture switch canvas, and what comes after them stays with its own. Topics of two canvases can have
    /// the same id.
    @Test func whatWaitedLandsOnItsOwnCanvas() async {
        let r = RoutedCanvas()
        let c = r.c
        let root = r.h.canvas.root
        AILockTests.answer(c)
        let picture = c.storeAsset(Data("picture".utf8), ext: "png")
        c.perform("Picture") { e in e.update(root) { $0.image = AssetRef(asset: picture) } }
        let microphone = StandInRecorder()
        c.mediaAI.recorder = { microphone }
        c.openAISheet(.record)
        await c.startRecording()?.value
        c.startPresent()
        await c.translateMap(to: Locale.Language(identifier: "es"), options: .init())
        await c.importImage(Data(), name: "Plan.png").value
        await c.removeBackground(root, replace: false)
        await c.applySticker(Data("sticker".utf8), to: root)
        microphone.breakOff()
        await c.recordingEnding?.value
        c.endPresent()
        #expect(c.canvasID != "c1" && r.h.store.model.canvasOrder.count == 3)
        for (id, canvas) in r.h.store.model.canvases {
            let n = canvas.nodes[canvas.root]
            #expect((n?.attachments.count == 1) == (id == "c1"), "\(id)")
            #expect((n?.sticker != nil) == (id == "c1"), "\(id)")
            #expect((n?.note?.text.contains(StandInRecorder.words) == true) == (id == "c1"), "\(id)")
        }
    }

    /// The same without Present, for a canvas left while the work went on.
    @Test func aCutOutStaysWithTheCanvasItWasAskedOn() async {
        let r = RoutedCanvas()
        let c = r.c
        let root = r.h.canvas.root
        let gate = Gate()
        c.mediaAI.cutOut = { _ in
            await gate.pass()
            return Data("cut".utf8)
        }
        c.addCanvas(NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two"))
        c.switchCanvas(to: "c1")
        let work = Task { await c.applySticker(Data("sticker".utf8), to: root) }
        await gate.reached()
        c.switchCanvas(to: "c2")
        gate.open()
        await work.value
        #expect(c.canvasID == "c2" && c.canvas.nodes.values.allSatisfy { $0.sticker == nil })
        #expect(r.h.store.model.canvases["c1"]?.nodes[root]?.sticker != nil)
    }

    /// Its canvas is gone by then: it's dropped, and that is said.
    @Test func whatWaitedForACanvasThatIsGoneIsDropped() async {
        let r = RoutedCanvas()
        let c = r.c
        AILockTests.answer(c)
        c.addCanvas(NexusCore.Canvas(id: "c2", title: "Two", rootText: "Two"))
        c.startPresent()
        await c.applySticker(Data("sticker".utf8), to: c.canvas.root)
        _ = r.h.store.commitDocument("Delete Canvas", focus: "c1") { d in
            d.canvases["c2"] = nil
            d.canvasOrder.removeAll { $0 == "c2" }
        }
        let before = r.h.store.model
        c.endPresent()
        #expect(r.h.store.model == before)
        #expect(c.toast?.text == "The canvas is gone, so what was made for it wasn’t added.")
    }

    /// A transcript that waited for Present, and a lock: it's dropped, and after the unlock that is said,
    /// without a word of it, until OK.
    @Test func aDroppedTranscriptIsSaidAfterTheUnlock() async {
        let r = RoutedCanvas()
        let none = AILockTests.height(r.c)
        let document = r.h.store.model
        let microphone = StandInRecorder()
        r.c.mediaAI.recorder = { microphone }
        r.c.openAISheet(.record)
        await r.c.startRecording()?.value
        r.c.startPresent()
        microphone.breakOff()
        await r.c.recordingEnding?.value
        r.h.store.seal(showing: AILockTests.placeholder(r.h.canvas.root))
        r.c.endPresent()
        #expect(r.c.recordingDropped && AILockTests.height(r.c) == none, "not over the locked document")
        r.h.store.replace(with: document)
        #expect(r.h.store.model == document && AILockTests.height(r.c) > none)
        r.c.recordingDropped = false
        #expect(AILockTests.height(r.c) == none)
    }
}

/// Resolve Conflicts through a lock: the sheet shows both sides, and Apply and Close write.
extension SavePathTests {
    @Test func aLockPutsOffTheConflicts() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "Locked sheet.nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        try clashingCopy(of: url, day: "2026-12-01", text: "Pricing (first)", canvas: "c8")
        try clashingCopy(of: url, day: "2026-12-02", text: "Pricing (second)", canvas: "c9")
        let c = CanvasController(store: DocumentStore(model: try NexusPackage.read(from: url)))
        c.prefs = .isolated()
        var finished: [[ConflictCopy]] = []
        c.onConflictCopiesMerged = { finished.append($0) }
        await c.offerConflictCopies(ConflictCopies.find(for: url, versions: NoVersions()))
        c.mergeConflictCopies()
        #expect(c.resolveState != nil && c.resolveQueue.count == 1)
        let document = c.store.model
        let locked = AILockTests.placeholder(c.canvas.root)
        c.store.seal(showing: locked)
        #expect(c.resolveState == nil && c.resolveQueue.isEmpty)
        c.applyResolution()
        c.closeResolve()
        c.mergeConflictCopies()
        #expect(c.store.model == locked && finished.isEmpty && c.resolveState == nil)
        #expect(c.conflictCopies.count == 2, "offered again")
        c.store.replace(with: document)
        c.mergeConflictCopies()
        #expect(c.resolveState != nil && c.store.model.canvasOrder == document.canvasOrder, "nothing twice")
        c.closeResolve()
        #expect(finished.map(\.count) == [2] && says(c, "Pricing (first)") && says(c, "Pricing (second)"))
    }

    /// Clashes from sync: the sheet goes, and one that was still being looked up doesn't open.
    @Test func aSyncConflictDoesntOpenOverALockedDocument() throws {
        let mine = launchPlanDocument()
        var theirs = mine
        let pricing = try #require(mine.canvases["c1"]?.nodes.first { $0.value.text == "Pricing" }?.key)
        theirs.canvases["c1"]?.nodes[pricing]?.text = "Pricing (theirs)"
        let c = CanvasController(store: DocumentStore(model: mine))
        let merge = DocumentMerge(base: nil, current: mine, disk: theirs)
        c.resolveState = ResolveState(
            title: "Sync", base: nil, mine: mine, theirs: theirs, merged: mine, clashes: merge.clashes,
            copySuffix: "theirs", origin: .sync(URL(fileURLWithPath: "/Maps/Plan.nexus")))
        let locked = AILockTests.placeholder(c.canvas.root)
        c.store.seal(showing: locked)
        #expect(c.resolveState == nil && c.conflictCopies.isEmpty && c.store.model == locked)
        let pending = PendingConflict(
            id: "d", path: "Plan.nexus", base: nil, mine: mine, theirs: theirs, merged: mine, theirsDevice: "iPad",
            date: Date(timeIntervalSince1970: 1_800_000_000))
        let file = URL(fileURLWithPath: "/Maps/Plan.nexus")
        c.showResolve(for: pending, url: file)
        #expect(c.resolveState == nil)
        c.store.replace(with: mine)
        c.showResolve(for: pending, url: file)
        #expect(c.resolveState?.clashes.isEmpty == false, "still there to resolve")
    }
}

/// A Keychain in which another app stores something right after this one found nothing there.
private final class LateSecrets: SecretStore, @unchecked Sendable {
    let shared: MemorySecrets
    /// Runs once.
    var meanwhile: (() -> Void)?
    init(_ shared: MemorySecrets) { self.shared = shared }

    func secret(_ account: String) -> Data? { shared.secret(account) }
    func setSecret(_ data: Data, _ account: String) { shared.setSecret(data, account) }
    func deleteSecret(_ account: String) { shared.deleteSecret(account) }
    func addSecret(_ data: Data, _ account: String) -> Bool { shared.addSecret(data, account) }
    func lookUp(_ account: String) -> SecretLookup {
        let found = shared.lookUp(account)
        let other = meanwhile
        meanwhile = nil
        other?()
        return found
    }
}
