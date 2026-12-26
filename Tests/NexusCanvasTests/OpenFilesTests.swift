import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas

/// OPN-305: a file open in one iPad window is brought forward there, never opened in a second
/// (D731). The windows stand in for `TouchScene`, which only an iPad has; the files are real.
@MainActor
@Suite struct OpenFilesTests {
    final class Window: FileWindow {
        var heldFiles: [URL]
        var isConnected = true
        /// Its document's marks (one document in these tests).
        var marks: Set<String> = []
        /// Runs as the window is told to close what it has, before it lets go of it.
        var closing: () -> Void = {}
        init(_ files: URL...) { heldFiles = files }

        func marks(of held: URL) -> Set<String> { marks }
        func letGo() {
            closing()
            heldFiles = []
        }
    }

    let folder: URL
    let windows = OpenFiles<Window>()

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "open-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// A document's package (a folder, as `.nexus` is) at a path under the test's folder.
    func package(_ path: String) throws -> URL {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(path.utf8).write(to: url.appending(path: "document.json"))
        return url
    }

    /// The test's folder by another path, as `/var` and `/private/var` are one.
    func alias() throws -> URL {
        let link = folder.deletingLastPathComponent().appending(path: folder.lastPathComponent + "-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        return link
    }

    func describe(_ a: OpenFiles<Window>.Answer, _ expected: Window? = nil) -> String {
        switch a {
        case .open: "open"
        case .here: "here"
        case .elsewhere(let w): w === expected ? "elsewhere" : "elsewhere, in the wrong window"
        }
    }

    // MARK: Which window has the file

    @Test func aFileOpenInAnotherWindowIsFoundThere() throws {
        let plan = try package("Plan.nexus")
        let (first, second) = (Window(plan), Window())
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(plan, from: second), first) == "elsewhere")
    }

    /// By identity, not by how the path is spelled.
    @Test func anotherSpellingOfThePathIsTheSameFile() throws {
        let plan = try package("Plan.nexus")
        let other = try alias().appending(path: "Plan.nexus")
        let (first, second) = (Window(plan), Window())
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(other, from: second), first) == "elsewhere")
        #expect(describe(windows.ask(other, from: first)) == "here")
    }

    /// A save writes a new package in the old one's place: the file is still the window's.
    @Test func aFileSavedSinceIsStillTheSame() throws {
        let plan = try package("Plan.nexus")
        let other = try alias().appending(path: "Plan.nexus")
        let (first, second) = (Window(plan), Window())
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(other, from: second), first) == "elsewhere")
        let saved = try package("saving/Plan.nexus")
        _ = try FileManager.default.replaceItemAt(plan, withItemAt: saved)
        #expect(describe(windows.ask(other, from: second), first) == "elsewhere")
    }

    /// Two windows asked for one file at once, or a download still running: the first to ask
    /// has it before its document is on screen.
    @Test func aFileStillOpeningIsTaken() throws {
        let (old, plan) = (try package("Old.nexus"), try package("Plan.nexus"))
        let (first, second) = (Window(old), Window())
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(plan, from: first)) == "open")
        first.heldFiles.append(plan)
        #expect(describe(windows.ask(plan, from: second), first) == "elsewhere")
        #expect(describe(windows.ask(plan, from: first)) == "here")
    }

    @Test func otherFilesOpen() throws {
        let plan = try package("Plan.nexus")
        let (sameName, copy) = (try package("Work/Plan.nexus"), folder.appending(path: "Plan copy.nexus"))
        try FileManager.default.copyItem(at: plan, to: copy)
        let (first, second) = (Window(plan), Window())
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(sameName, from: second)) == "open")
        #expect(describe(windows.ask(copy, from: second)) == "open")
    }

    /// `CollabCenter.match` takes any file for one that's gone (a session's moved document). A
    /// window whose file was deleted must not claim every file the person opens next.
    @Test func aWindowWhoseFileIsGoneDoesntClaimOthers() throws {
        let (plan, other) = (try package("Plan.nexus"), try package("Other.nexus"))
        let sameName = try package("Work/Plan.nexus")
        try FileManager.default.removeItem(at: plan)
        let (first, second) = (Window(plan), Window())
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(other, from: second)) == "open")
        #expect(describe(windows.ask(sameName, from: second)) == "open")
        #expect(describe(windows.ask(plan, from: second), first) == "elsewhere", "its own path is still its own")
    }

    // MARK: A file renamed while it's open (D784)

    /// A document's package that says which document it is, as a saved one does.
    func document(_ path: String, id: String) throws -> URL {
        let url = try package(path)
        try Data(#"{"documentID": "\#(id)", "format": "opennexus"}"#.utf8).write(
            to: url.appending(path: "manifest.json"))
        return url
    }

    /// Files renames it, and the window hasn't heard: the place it holds is gone, but the
    /// document's own id says the file is the one it has open.
    @Test func aRenamedFileIsStillTheWindows() throws {
        let plan = try document("Plan.nexus", id: "A")
        let (first, second) = (Window(plan), Window())
        first.marks = FileIdentity.marks(manifest: ["documentID": "A"], encryption: nil)
        windows.add(first)
        windows.add(second)
        let renamed = folder.appending(path: "Launch.nexus")
        try FileManager.default.moveItem(at: plan, to: renamed)
        #expect(describe(windows.ask(renamed, from: second), first) == "elsewhere")
        #expect(describe(windows.ask(renamed, from: first)) == "here")
        // Another document is still another, whatever it's called.
        #expect(describe(windows.ask(try document("Other.nexus", id: "B"), from: second)) == "open")
        #expect(describe(windows.ask(try document("Work/Plan.nexus", id: "C"), from: second)) == "open")
    }

    @Test func aRenamedJSONFileIsStillTheWindows() throws {
        let (plan, renamed) = (folder.appending(path: "Plan.nexusjson"), folder.appending(path: "Launch.nexusjson"))
        try Data(#"{"manifest": {"documentID": "A"}, "canvases": []}"#.utf8).write(to: renamed)
        let (first, second) = (Window(plan), Window())
        first.marks = FileIdentity.marks(manifest: ["documentID": "A"], encryption: nil)
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(renamed, from: second), first) == "elsewhere")
    }

    /// An encrypted document's id is sealed; its salt tells it.
    @Test func aRenamedEncryptedFileIsStillTheWindows() throws {
        let key = PackageCrypto.derive(password: "p", info: PackageCrypto.newInfo(hint: nil))
        let files = try PackageCrypto.encrypt(["manifest.json": Data("{}".utf8)], with: key)
        let renamed = try package("Launch.nexus")
        for (name, data) in files { try data.write(to: renamed.appending(path: name)) }
        let (first, second) = (Window(folder.appending(path: "Plan.nexus")), Window())
        first.marks = FileIdentity.marks(manifest: ["documentID": "A"], encryption: key.info)
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(renamed, from: second), first) == "elsewhere")
    }

    /// A copy made in Files carries the original's id. With the original still in its place
    /// they're two files, which two windows may have.
    @Test func aCopyBesideTheOpenOriginalOpens() throws {
        let plan = try document("Plan.nexus", id: "A")
        let copy = folder.appending(path: "Plan copy.nexus")
        try FileManager.default.copyItem(at: plan, to: copy)
        let (first, second) = (Window(plan), Window())
        first.marks = FileIdentity.marks(manifest: ["documentID": "A"], encryption: nil)
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(copy, from: second)) == "open")
    }

    /// The file couldn't be read when it was asked for (still in iCloud); once it has been, its
    /// marks settle it.
    @Test func aFileReadSinceIsToldByItsOwnMarks() throws {
        let marks = FileIdentity.marks(manifest: ["documentID": "A"], encryption: nil)
        let (first, second) = (Window(folder.appending(path: "Plan.nexus")), Window())
        first.marks = marks
        windows.add(first)
        windows.add(second)
        let renamed = folder.appending(path: "Launch.nexus")
        #expect(windows.holder(of: renamed, except: second) == nil)
        #expect(windows.holder(of: renamed, marks: marks, except: second) === first)
        #expect(windows.file(renamed, marks: marks, heldBy: first) == folder.appending(path: "Plan.nexus"))
        #expect(windows.file(renamed, marks: marks, heldBy: second) == nil)
    }

    /// Two files that can't be compared are told by name. When that keeps one from opening in
    /// the window that has the other, the answer says it isn't sure, so the person is told.
    @Test func aFileRefusedForItsNameSaysSo() throws {
        let plan = try package("Plan.nexus")
        let window = Window(plan)
        windows.add(window)
        let unreadable = folder.appending(path: "Cloud/Plan.nexus")
        guard case .here(let sure) = windows.ask(unreadable, from: window) else {
            Issue.record("the name should decide")
            return
        }
        #expect(!sure)
        guard case .here(let its) = windows.ask(plan, from: window) else {
            Issue.record("its own file")
            return
        }
        #expect(its)
    }

    // MARK: Which windows count

    /// D784: a window that has gone saves and closes its document before the file is anyone
    /// else's, so an edit made just before isn't lost.
    @Test func aWindowThatGoesClosesItsDocumentFirst() throws {
        let plan = try package("Plan.nexus")
        let (first, second) = (Window(plan), Window())
        windows.add(first)
        windows.add(second)
        var heldAsItCloses: [String] = []
        first.closing = { [windows] in
            heldAsItCloses.append(windows.holder(of: plan, except: second) === first ? "held" : "free")
        }
        windows.windowGone(first)
        #expect(heldAsItCloses == ["held"], "closed once, and the file its own until then")
        #expect(first.heldFiles.isEmpty)
        #expect(describe(windows.ask(plan, from: second)) == "open")
        windows.windowGone(first)
        #expect(heldAsItCloses.count == 1)
    }

    /// The file is asked for before the system's word that the window has gone has arrived.
    @Test func aGoneWindowIsClosedWhenItsFileIsAskedFor() throws {
        let plan = try package("Plan.nexus")
        let (first, second) = (Window(plan), Window())
        windows.add(first)
        windows.add(second)
        var closed = 0
        first.closing = { closed += 1 }
        first.isConnected = false
        #expect(describe(windows.ask(plan, from: second)) == "open")
        #expect(closed == 1)
        windows.windowGone(first)
        #expect(closed == 1)
    }

    /// A closed window can't be brought forward, so it mustn't keep its file from opening.
    @Test func aClosedWindowHoldsNothing() throws {
        let plan = try package("Plan.nexus")
        let (first, second) = (Window(plan), Window())
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(plan, from: second), first) == "elsewhere")
        first.isConnected = false
        #expect(describe(windows.ask(plan, from: second)) == "open")
    }

    @Test func aWindowThatIsGoneHoldsNothing() throws {
        let plan = try package("Plan.nexus")
        var first: Window? = Window(plan)
        let second = Window()
        windows.add(try #require(first))
        windows.add(second)
        #expect(describe(windows.ask(plan, from: second), first) == "elsewhere")
        first = nil
        #expect(describe(windows.ask(plan, from: second)) == "open")
    }

    /// Windows restored after a relaunch start on Home with no file: the first to open the
    /// file they both had gets it, and the second is sent there.
    @Test func ofTwoRestoredWindowsTheFirstToOpenHasTheFile() throws {
        let plan = try package("Plan.nexus")
        let (first, second) = (Window(), Window())
        windows.add(first)
        windows.add(second)
        #expect(describe(windows.ask(plan, from: second)) == "open")
        second.heldFiles = [plan]
        #expect(describe(windows.ask(plan, from: first), second) == "elsewhere")
    }

    // MARK: New documents

    /// Two windows importing the same file at once each ask for a name before either has
    /// written its document: they mustn't be given one file between them.
    @Test func twoNewDocumentsNeverShareAFile() throws {
        var names = NewFileNames()
        let first = names.take("Plan", in: folder)
        let second = names.take("plan", in: folder)
        #expect(first.lastPathComponent == "Plan.nexus")
        #expect(second.lastPathComponent == "plan 2.nexus")
        // The first was never written (its save failed): its name is free again.
        names.release(first)
        #expect(names.take("Plan", in: folder).lastPathComponent == "Plan.nexus")
    }

    @Test func aNewDocumentsNameIsFreeInItsFolder() throws {
        _ = try package("Plan.nexus")
        var names = NewFileNames()
        #expect(names.take("Plan", in: folder).lastPathComponent == "Plan 2.nexus")
        #expect(names.take("a/b:c", in: folder).lastPathComponent == "a-b-c.nexus")
        #expect(names.take("  ", in: folder).lastPathComponent == "Untitled.nexus")
    }
}
