import AppKit
import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusReplica

/// OPN-378, D877: someone who can write to the disk, and has neither the password nor the Keychain,
/// puts a plain package with the same id in a closed encrypted document's place. The document is in
/// a live session, whose content mustn't reach the disk in the clear for it.
extension CollabFileTests {
    /// What the session folder and the Keychain hold for a document.
    struct Kept: Equatable {
        var files: [String: Data]
        var versions: Data?
        var secret: Data?
    }

    func keptOf(_ m: CollabMac, _ id: String) throws -> Kept {
        Kept(
            files: filesUnder(try #require(m.center.directory)),
            versions: m.share.secrets.secret(CollabCenter.versionsAccount(id)),
            secret: m.share.secrets.secret(CollabCenter.account(id)))
    }

    /// Every file that holds the secret in the clear, also deflated inside a package or a zip.
    func plainCopies(_ m: CollabMac) throws -> [String] {
        let secret = Data(Self.secretText.utf8)
        let all = filesUnder(try #require(m.center.directory)).merging(filesUnder(root)) { a, _ in a }
        return all.filter { _, data in
            let inside = (try? Zip.read(data)).map { Array($0.values) } ?? []
            return ([data] + inside).contains { $0.range(of: secret) != nil }
        }.keys.sorted()
    }

    /// Ana's encrypted document in its session, closed; a save was under way, so every kind of
    /// session file is there.
    func closedSealedSession() async throws -> (a: CollabMac, b: CollabMac, key: PackageCrypto.Key, id: String) {
        let (a, b, key, _) = try await sealedSession()
        let s = try #require(a.session)
        await whenSaved(s) { $0.outbox.isEmpty }
        SessionFile.willSave(a.store, inPlace: true)
        SessionFile.closed(documentID: a.documentID, center: a.center)
        for ext in CollabCenter.contentFiles {
            let url = a.center.place(a.documentID, ext, sealed: true)
            #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)), "\(ext)")
        }
        return (a, b, key, a.documentID)
    }

    /// The attacker's document: plain, with the id the session files' names give away.
    func plant(_ m: CollabMac, _ id: String) throws {
        var planted = launchPlanDocument()
        planted.manifestExtra["documentID"] = .string(id)
        try m.write(planted, key: nil)
    }

    @Test(arguments: [CollabMac.Platform.mac, .iPad])
    func aPlainFileInTheEncryptedOnesPlaceIsntPutInItsSession(_ platform: CollabMac.Platform) async throws {
        let (a, b, _, id) = try await closedSealedSession()
        await whenPresence(try #require(b.session)) { b.session?.people.isEmpty == true }
        let before = try keptOf(a, id)
        try plant(a, id)
        for relaunched in [false, true] {
            if relaunched { a.relaunch() }
            #expect(try a.openFile() == nil)
            let asked = try #require(a.store.passwordGone)
            #expect(asked == PasswordGone(documentID: id, fileURL: a.fileURL, unsent: false))
            #expect(a.center.sessions.isEmpty && a.store.collab == nil)
            #expect(try keptOf(a, id) == before)
            // Unanswered, the document can be edited, saved and closed.
            a.rename(try topic(a, "Risks"), "Risks (typed)")
            try a.closeFile(platform: platform)
            #expect(try a.fileText(try topic(a, "Risks (typed)")) == "Risks (typed)")
            #expect(try keptOf(a, id) == before)
            #expect(a.center.versions(id)?.isBound("replica") == true)
            try plant(a, id)
        }
        #expect(b.session?.people.isEmpty == true, "nothing connected")
        #expect(try plainCopies(a).isEmpty)
    }

    /// Decide Later: nothing changed, and it's asked again.
    @Test func decidingLaterAsksAgainAtTheNextOpening() async throws {
        let (a, _, key, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        let original = try a.read(key: key)
        try plant(a, id)
        for _ in 0..<2 {
            #expect(try a.openFile() == nil)
            #expect(a.store.passwordGone != nil)
            #expect(SessionFile.answer(.later, a.controller) == nil)
            #expect(a.store.passwordGone == nil && a.store.collab == nil)
            #expect(a.currentID == id)
            try a.closeFile()
            #expect(try keptOf(a, id) == before)
        }
        // The real file, put back, is in its session as if nothing had happened.
        try a.write(original, key: key)
        let s = try #require(try a.open(key: key))
        #expect(s.pending == nil && a.store.passwordGone == nil)
        #expect(try plainCopies(a).isEmpty)
    }

    /// Make It a Separate Document: an id of its own, in the file too, and the session waits for the
    /// real file.
    @Test func aSeparateDocumentLeavesTheSessionToTheRealFile() async throws {
        let (a, _, key, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        let original = try a.read(key: key)
        try plant(a, id)
        #expect(try a.openFile() == nil)
        var toSave = 0
        a.store.onNeedsSave = { toSave += 1 }
        #expect(SessionFile.answer(.separate, a.controller) == nil)
        #expect(toSave == 1 && a.store.passwordGone == nil)
        let own = try #require(a.currentID)
        #expect(own != id)
        try a.closeFile()
        #expect(try a.readFile().manifestExtra["documentID"] == .string(own))
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone == nil, "it isn't the session's any more")
        try a.closeFile()
        #expect(try keptOf(a, id) == before)
        try a.write(original, key: key)
        let s = try #require(try a.open(key: key))
        #expect(s.pending == nil)
        #expect(try plainCopies(a).isEmpty)
    }

    /// Rejoin Without a Password: the session's files are plain from now on, those that were sealed
    /// stay sealed on disk, and it isn't asked again. Plain files planted where sealed ones belong
    /// aren't used.
    @Test func rejoiningWithoutThePasswordIsRecorded() async throws {
        let (a, b, _, id) = try await closedSealedSession()
        let sealed = try keptOf(a, id).files.filter { $0.key.hasSuffix("-sealed") }
        #expect(sealed.count == 3)
        try plant(a, id)
        let fake = Data("{\"planted\":true}".utf8)
        try fake.write(to: a.center.file(id, "replica"))
        #expect(try a.openFile() == nil)
        let s = try #require(SessionFile.answer(.rejoin, a.controller))
        #expect(a.store.passwordGone == nil && a.store.collab === s)
        #expect(s.pending != nil, "nothing on this disk is believed: it waits for the session's state")
        await whenReplica(s) { s.status == .live && s.pending == nil }
        await whenPresence(s) { s.people.count == 1 }
        #expect(b.text(try topic(b, Self.secretText)) == Self.secretText)
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.saveToDisk()
        for ext in ["json"] + CollabCenter.contentFiles {
            #expect(a.center.versions(id)?.isBound(ext) == false, "\(ext)")
        }
        #expect(setAside(a, id, "replica") == fake)
        try a.closeFile()
        #expect(try keptOf(a, id).files.filter { $0.key.hasSuffix("-sealed") } == sealed)
        a.relaunch()
        let again = try #require(try a.openFile())
        #expect(a.store.passwordGone == nil && again.pending == nil)
    }

    /// The question says so when edits were never sent.
    @Test func theQuestionSaysThatEditsWereNeverSent() async throws {
        let (a, _, _, _) = try await sealedSession()
        let id = a.documentID
        let s = try #require(a.session)
        await whenSaved(s) { $0.outbox.isEmpty }
        relay.offline = true
        relay.drop(s.client.member)
        await whenReplica(s) { s.status == .reconnecting }
        a.rename(try topic(a, "Risks"), "Risks (offline)")
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        try plant(a, id)
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone?.unsent == true)
    }

    /// The person removed the password in the app, in the session: nothing to ask.
    @Test(arguments: [CollabMac.Platform.mac, .iPad])
    func aPasswordRemovedInItsSessionIsntAskedAbout(_ platform: CollabMac.Platform) async throws {
        let (a, _, _, _) = try await sealedSession()
        let id = a.documentID
        await whenSaved(try #require(a.session)) { $0.outbox.isEmpty }
        // A save before it, whose end wasn't heard of.
        SessionFile.willSave(a.store, inPlace: true)
        SessionFile.passwordChanged(a.store, to: nil, fileURL: a.fileURL)
        try a.save()
        for ext in ["json"] + CollabCenter.contentFiles {
            #expect(a.center.versions(id)?.isBound(ext) == false, "\(ext)")
        }
        try a.closeFile(platform: platform)
        a.relaunch()
        let again = try #require(try a.openFile())
        #expect(a.store.passwordGone == nil && again.pending == nil)
    }

    /// The same with live sessions off, so the document isn't in its session.
    @Test func aPasswordRemovedOutsideItsSessionIsntAskedAbout() async throws {
        let (a, _, key, id) = try await closedSealedSession()
        a.prefs.set("network.collab", false)
        #expect(try a.open(key: key) == nil)
        SessionFile.passwordChanged(a.store, to: nil, fileURL: a.fileURL)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: nil)
        #expect(a.center.versions(id)?.isBound("replica") == true, "not before the save has landed")
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
        for ext in ["json"] + CollabCenter.contentFiles {
            #expect(a.center.versions(id)?.isBound(ext) == false, "\(ext)")
        }
        a.prefs.set("network.collab", true)
        a.relaunch()
        let s = try #require(try a.openFile())
        #expect(a.store.passwordGone == nil)
        await whenReplica(s) { s.status == .live && s.pending == nil }
    }

    enum Original: CaseIterable { case renamed, gone }

    /// Removing a copy's password says nothing about the original's session. The original renamed while
    /// closed is found, so the copy is a document of its own (D876); with the original gone, the copy may
    /// be it, and it's still asked about.
    @Test(arguments: Original.allCases)
    func removingACopysPasswordDoesntAnswerForTheOriginal(_ original: Original) async throws {
        let (a, _, key, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        let doc = try a.read(key: key)
        let url = try #require(a.fileURL)
        switch original {
        case .renamed:
            try FileManager.default.moveItem(at: url, to: folder("Ana").appending(path: "Renamed.nexus"))
        case .gone: try FileManager.default.removeItem(at: url)
        }
        a.fileURL = folder("Copy").appending(path: "Secret plan.nexus")
        try a.write(doc, key: key)
        a.prefs.set("network.collab", false)
        #expect(try a.open(key: key) == nil)
        SessionFile.passwordChanged(a.store, to: nil, fileURL: a.fileURL)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: nil)
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
        a.prefs.set("network.collab", true)
        #expect(try a.openFile() == nil)
        #expect((a.store.passwordGone != nil) == (original == .gone))
        #expect((a.currentID == id) == (original == .gone))
        #expect(try keptOf(a, id) == before)
    }

    /// No session record, or another Mac, which has none of it: nothing to rejoin, nothing to ask.
    @Test func withoutARecordNothingIsRejoined() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        try plant(a, id)
        try FileManager.default.removeItem(at: a.center.file(id, "json"))
        let before = try keptOf(a, id)
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone == nil && a.store.collab == nil)
        try a.closeFile()
        #expect(try keptOf(a, id) == before)

        let other = CollabMac("Ana's new Mac", relay: relay)
        other.fileURL = a.fileURL
        try plant(other, id)
        #expect(try other.openFile() == nil)
        #expect(other.store.passwordGone == nil && other.store.collab == nil)
        #expect(filesUnder(try #require(other.center.directory)).isEmpty)
    }

    /// The Keychain can't say whether there was a password, so a plain document stays out of its
    /// session too, and the window says so.
    @Test func aPlainDocumentStaysOutWhileTheKeychainCantBeRead() async throws {
        let secrets = FailingSecrets()
        let a = CollabMac("Ana", relay: relay, secrets: secrets)
        a.fileURL = folder("Ana").appending(path: "Launch plan.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string(a.documentID)
        try CollabMac.write(m, to: try #require(a.fileURL))
        #expect(try a.openFile() == nil)
        let s = try await a.start()
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.closeFile()
        let before = try keptOf(a, a.documentID)
        secrets.failing = true
        a.relaunch()
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone == nil)
        #expect(
            a.controller.toast?.text
                == "The Keychain can’t be read, so this document isn’t in its live session. Open it again to rejoin.")
        try a.closeFile()
        #expect(try keptOf(a, a.documentID) == before)
        secrets.failing = false
        #expect(try a.openFile() != nil)
    }

    /// The window is locked, in its session, when the plain file is read (the iPad reads a file that
    /// was replaced again).
    @Test func aPlainFileReadIntoALockedWindowLeavesTheSession() async throws {
        let (a, b, _, _) = try await sealedSession()
        let id = a.documentID
        let s = try #require(a.session)
        await whenSaved(s) { $0.outbox.isEmpty }
        _ = try a.lock()
        let before = try keptOf(a, id)
        try plant(a, id)
        let planted = try a.readFile()
        SessionFile.read(a.store, planted, fileURL: a.fileURL)
        #expect(a.store.collab == nil && a.center.sessions[id] == nil)
        #expect(a.store.passwordGone?.documentID == id)
        #expect(a.store.model.canvases == planted.canvases)
        try a.closeFile()
        #expect(try keptOf(a, id) == before)
        #expect(try plainCopies(a).isEmpty)
        #expect(b.store.model.canvases["c1"]?.nodes.values.contains { $0.text == Self.secretText } == true)
    }

    /// Collaborate… asks as well: starting another session would take the place of the sealed one.
    @Test func collaborateAsksBeforeStartingAnotherSession() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        try plant(a, id)
        #expect(try a.openFile() == nil)
        a.controller.documentPath = a.fileURL?.path(percentEncoded: false)
        SessionFile.answer(.later, a.controller)
        a.controller.openCollaborate()
        #expect(a.controller.collabSheet == nil && a.store.passwordGone != nil)
        #expect(try keptOf(a, id) == before)
    }

    /// The same when the session's record was deleted, but its sealed files are there: a new session
    /// would clear their versions. There's nothing to rejoin with, so that isn't offered (D880).
    @Test func collaborateAsksWithoutTheRecordToo() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        try plant(a, id)
        try FileManager.default.removeItem(at: a.center.file(id, "json"))
        let before = try keptOf(a, id)
        #expect(try a.openFile() == nil)
        a.controller.documentPath = a.fileURL?.path(percentEncoded: false)
        a.controller.openCollaborate()
        #expect(a.controller.collabSheet == nil)
        #expect(try #require(a.store.passwordGone).canRejoin == false)
        #expect(SessionFile.answer(.rejoin, a.controller) == nil)
        #expect(try keptOf(a, id) == before)
        a.controller.openCollaborate()
        SessionFile.answer(.separate, a.controller)
        a.documentID = try #require(a.currentID)
        a.controller.openCollaborate()
        #expect(a.controller.collabSheet != nil && a.store.passwordGone == nil, "a document of its own can start one")
        #expect(try keptOf(a, id) == before)
    }

    /// A password set on the plain file before the question is answered isn't an answer (D880): the
    /// session's files stay as they are, and the next opening asks before anything rejoins, as often
    /// as it's put off or the password changes.
    @Test func aPasswordSetMeanwhileDoesntAnswer() async throws {
        let (a, b, original, id) = try await closedSealedSession()
        await whenPresence(try #require(b.session)) { b.session?.people.isEmpty == true }
        let real = try a.read(key: original)
        let before = try keptOf(a, id)
        try plant(a, id)
        #expect(try a.openFile() == nil)
        for password in ["Battery staple", "Another one"] {
            let key = CollabMac.key(password)
            SessionFile.passwordChanged(a.store, to: key, fileURL: a.fileURL, center: a.center)
            let ticket = SessionFile.willSave(a.store, inPlace: true)
            try a.write(a.store.model, key: key)
            SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
            SessionFile.closed(documentID: id, center: a.center)
            a.relaunch()
            for _ in 0..<2 {
                #expect(try a.open(key: key) == nil)
                #expect(a.store.passwordGone?.hasNewPassword == true)
                #expect(a.center.sessions.isEmpty && a.store.collab == nil)
                SessionFile.answer(.later, a.controller)
                #expect(try keptOf(a, id).files == before.files)
                #expect(try keptOf(a, id).secret == before.secret)
                for ext in ["json"] + CollabCenter.contentFiles {
                    #expect(a.center.versions(id)?.isBound(ext) == true, "\(ext)")
                }
            }
        }
        #expect(b.session?.people.isEmpty == true, "nothing connected")
        // The real file isn't asked about.
        try a.write(real, key: original)
        let s = try #require(try a.open(key: original))
        #expect(s.pending == nil && a.store.passwordGone == nil)
    }

    /// Rejoin, for one that has a new password: the session's files are sealed with it.
    @Test func rejoiningWithANewPasswordIsAnAnswer() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        try plant(a, id)
        #expect(try a.openFile() == nil)
        let key = CollabMac.key("Battery staple")
        SessionFile.passwordChanged(a.store, to: key, fileURL: a.fileURL, center: a.center)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: key)
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: a.fileURL, center: a.center)
        #expect(try a.open(key: key) == nil)
        let s = try #require(SessionFile.answer(.rejoin, a.controller))
        #expect(s.pending != nil)
        await whenReplica(s) { s.status == .live && s.pending == nil }
        await whenSaved(s) { $0.outbox.isEmpty }
        try a.save()
        SessionFile.closed(documentID: id, center: a.center)
        #expect(throws: Never.self) { try PackageCrypto.open(try a.sessionFile("replica"), with: key) }
        #expect(try plainCopies(a).isEmpty)
        a.relaunch()
        let again = try #require(try a.open(key: key))
        #expect(a.store.passwordGone == nil && again.pending == nil)
    }

    /// Save As while the question is up, through AppKit, then Rejoin: the new file is another
    /// document, and doesn't go into the session (D880).
    @Test func anAnswerAfterSaveAsDoesntPutTheNewFileInTheSession() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        try plant(a, id)
        let url = try #require(a.fileURL)
        let doc = SavingDocument()
        defer { doc.close() }
        doc.store.replace(with: try a.readFile())
        doc.fileBase.read(doc.store.model)
        doc.fileURL = url
        doc.fileType = SavePathTests.type
        let controller = CanvasController(store: doc.store)
        controller.collabCenter = a.center
        #expect(SessionFile.opened(controller, documentID: id, fileURL: url, center: a.center) == nil)
        let asked = try #require(doc.store.passwordGone)
        let other = folder("Ana").appending(path: "Other plan.nexus")
        let error = await withCheckedContinuation { c in
            doc.save(to: other, ofType: SavePathTests.type, for: .saveAsOperation) { c.resume(returning: $0) }
        }
        #expect(error == nil)
        // The click may come from a sheet drawn before the save.
        doc.store.passwordGone = asked
        #expect(SessionFile.answer(.rejoin, controller) == nil)
        #expect(doc.store.collab == nil && a.center.sessions.isEmpty && doc.store.passwordGone == nil)
        #expect(try keptOf(a, id) == before)
        #expect(try NexusPackage.read(from: other).manifestExtra["documentID"] != .string(id))
    }

    /// The window's file is another one with the same id by the time of the answer: it does nothing,
    /// and the question is asked again, about that file.
    @Test func anAnswerForAnotherPlaceAsksAgain() async throws {
        let (a, _, _, id) = try await closedSealedSession()
        let before = try keptOf(a, id)
        try plant(a, id)
        #expect(try a.openFile() == nil)
        try FileManager.default.removeItem(at: try #require(a.fileURL))
        a.fileURL = folder("Elsewhere").appending(path: "Plan.nexus")
        try a.saveToDisk()
        #expect(SessionFile.answer(.rejoin, a.controller) == nil)
        #expect(a.store.collab == nil && a.center.sessions.isEmpty)
        #expect(a.store.passwordGone?.fileURL == a.fileURL)
        #expect(try keptOf(a, id) == before)
    }

    /// Someone points the record at a copy of the original, whose password is then removed with live
    /// sessions off: the path alone doesn't make the copy the session's, so the versions stay (D880).
    @Test func anEditedPathDoesntClearTheOriginalsVersions() async throws {
        let (a, _, key, id) = try await closedSealedSession()
        let doc = try a.read(key: key)
        let original = try #require(a.fileURL)
        let copy = folder("Copy").appending(path: "Secret plan.nexus")
        var record = try #require(a.center.record(id))
        record.file = copy.path(percentEncoded: false)
        try ShareStore.encoder.encode(record).write(to: a.center.file(id, "json"), options: .atomic)
        let before = try keptOf(a, id)
        a.fileURL = copy
        try a.write(doc, key: key)
        a.prefs.set("network.collab", false)
        #expect(try a.open(key: key) == nil)
        SessionFile.passwordChanged(a.store, to: nil, fileURL: copy, center: a.center)
        let ticket = SessionFile.willSave(a.store, inPlace: true)
        try a.write(a.store.model, key: nil)
        SessionFile.wrote(a.store, ok: true, ticket: ticket, fileURL: copy, center: a.center)
        #expect(try keptOf(a, id) == before)
        for ext in ["json"] + CollabCenter.contentFiles {
            #expect(a.center.versions(id)?.isBound(ext) == true, "\(ext)")
        }
        // The original swapped for a plain file is still asked about, once the record names it again.
        try FileManager.default.removeItem(at: copy)
        a.fileURL = original
        try plant(a, id)
        a.prefs.set("network.collab", true)
        #expect(try a.openFile() == nil)
        #expect(a.store.passwordGone != nil)
    }

    /// Return and Escape are both Decide Later on the Mac's sheet, and neither reaches the canvas.
    @Test(arguments: ["\r", "\u{1B}"]) func theSheetsDefaultIsDecideLater(_ key: String) throws {
        let h = CanvasHarness(model: launchPlanDocument())
        let id = try #require(h.store.model.canvases["c1"]?.root)
        h.controller.select(id)
        h.store.passwordGone = PasswordGone(documentID: "doc", fileURL: nil, unsent: true)
        h.window.layoutIfNeeded()
        h.host.layoutSubtreeIfNeeded()
        let before = h.store.model
        let e = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: h.window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: key == "\r" ? 36 : 53))
        #expect(h.window.performKeyEquivalent(with: e))
        #expect(h.store.passwordGone == nil)
        #expect(h.store.model == before)
    }
}
