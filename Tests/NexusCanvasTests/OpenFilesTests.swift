import Foundation
import Testing

@testable import NexusCanvas

/// OPN-305: a file open in one iPad window is brought forward there, never opened in a second
/// (D731). The windows stand in for `TouchScene`, which only an iPad has; the files are real.
@MainActor
@Suite struct OpenFilesTests {
    final class Window: FileWindow {
        var heldFiles: [URL]
        var isConnected = true
        init(_ files: URL...) { heldFiles = files }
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

    // MARK: Which windows count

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
