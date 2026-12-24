import Foundation
import Testing

@testable import NexusCanvas
@testable import NexusInterchange

/// OPN-350: the iPad's Import… and Open Xmind File… read and convert the file off the main
/// actor, inside its security-scoped access. `TouchLibrary.importFile` runs this for both.
@MainActor
@Suite struct FileImportTests {
    static let fixtures = XmindSwitchTests.fixtures

    /// What the steps did, in order, and whether each was on the main thread.
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(step: String, main: Bool)] = []
        func add(_ step: String) { lock.withLock { entries.append((step, Thread.isMainThread)) } }
        var steps: [String] { lock.withLock { entries.map(\.step) } }
        var onMain: [String] { lock.withLock { entries.filter(\.main).map(\.step) } }
    }

    /// The app's own steps, logged. `scoped`: whether the URL carries an access to end.
    static func logged(_ log: Log, scoped: Bool = true) -> FileImport {
        var f = FileImport()
        let (read, convert) = (f.read, f.convert)
        f.begin = { _ in
            log.add("begin")
            return scoped
        }
        f.end = { _ in log.add("end") }
        f.read = {
            log.add("read")
            return try read($0)
        }
        f.convert = {
            log.add("convert")
            return try convert($0, $1)
        }
        return f
    }

    static func run(_ f: FileImport, _ url: URL, onlyXmind: Bool = false) async throws -> FileImport.Found {
        var result: Result<FileImport.Found, any Error>?
        await f.start(url, onlyXmind: onlyXmind) { result = $0 }.value
        return try #require(result).get()
    }

    /// Both entry points: Import… (an outline) and Open Xmind File….
    @Test(arguments: [("outline.opml", false), ("zen.xmind", true)])
    func theFileWorkIsNotOnTheMainActor(_ name: String, _ onlyXmind: Bool) async throws {
        let log = Log()
        _ = try await Self.run(Self.logged(log), Self.fixtures.appending(path: name), onlyXmind: onlyXmind)
        #expect(log.steps.contains("read") && log.steps.contains("convert"))
        #expect(!log.onMain.contains("read"), "read on the main thread")
        #expect(!log.onMain.contains("convert"), "converted on the main thread")
    }

    /// The access opens as the picker answers, and ends once the file has been read.
    @Test func theAccessStaysOpenUntilTheReadFinishes() async throws {
        let log = Log()
        let task = Self.logged(log).start(Self.fixtures.appending(path: "zen.xmind")) { _ in log.add("done") }
        #expect(log.steps.first == "begin", "opened before the picker's callback returns")
        await task.value
        #expect(log.steps == ["begin", "read", "convert", "end", "done"])
    }

    /// An access that never opened isn't ended.
    @Test func aFileWithoutAnAccessIsReadAllTheSame() async throws {
        let log = Log()
        _ = try await Self.run(Self.logged(log, scoped: false), Self.fixtures.appending(path: "outline.opml"))
        #expect(log.steps == ["begin", "read", "convert"])
    }

    /// The document and the report are what the importer gives, for a file and a folder.
    @Test func whatOpensIsWhatTheImporterRead() async throws {
        for name in ["zen.xmind", "xmind8.xmind", "outline.opml", "notes.md"] {
            let url = Self.fixtures.appending(path: name)
            let want = try Interchange.importFile(name: name, data: try Data(contentsOf: url))
            guard case .document(let got) = try await Self.run(FileImport(), url) else {
                Issue.record("\(name) isn't a picture")
                continue
            }
            #expect(got.report == want.report && got.canvases.count == want.canvases.count, "\(name)")
        }

        let bundle = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/Notes.textbundle")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("# Notes\n\n- One\n- Two\n".utf8).write(to: bundle.appending(path: "text.md"))
        guard case .document(let notes) = try await Self.run(FileImport(), bundle) else {
            Issue.record("a folder isn't a picture")
            return
        }
        #expect(notes.report.topics > 0 && notes.report.source == "Notes.textbundle")
    }

    /// A picture's bytes come back for image to map, which reads them its own way (D733).
    @Test func aPictureIsHandedOnToImageToMap() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try Data([1, 2, 3]).write(to: url)
        let log = Log()
        guard case .image(let data) = try await Self.run(Self.logged(log), url) else {
            Issue.record("a picture was converted as a document")
            return
        }
        #expect(data == Data([1, 2, 3]))
        #expect(log.steps == ["begin", "read", "end"])
        #expect(!log.onMain.contains("read"), "read on the main thread")
    }

    /// A file that can't be read, or isn't what the picker asked for, says why, and its access
    /// still ends.
    @Test func aFileThatCantBeReadFailsAndEndsItsAccess() async throws {
        let missing = Log()
        await #expect(throws: (any Error).self) {
            _ = try await Self.run(Self.logged(missing), Self.fixtures.appending(path: "no-such-file.opml"))
        }
        #expect(missing.steps == ["begin", "read", "end"])

        let other = Log()
        await #expect(throws: ImportError.unrecognised("outline.opml")) {
            _ = try await Self.run(
                Self.logged(other), Self.fixtures.appending(path: "outline.opml"), onlyXmind: true)
        }
        #expect(other.steps == ["begin", "end"], "refused without reading it")
    }

    // MARK: Cancelling, and landing late (D784)

    /// A Files provider that never answers: Cancel ends the import at once. The access is
    /// ended when the read lets go, and nothing is converted.
    @Test func aStalledImportCanBeCancelled() async throws {
        let log = Log()
        var f = Self.logged(log)
        let gate = DispatchSemaphore(value: 0)
        let (reading, started) = AsyncStream<Void>.makeStream()
        let (ending, ended) = AsyncStream<Void>.makeStream()
        f.read = { _ in
            started.finish()
            // Opened only after the import has answered, however busy the main actor is: a Cancel
            // that waited for the read would leave this test waiting.
            gate.wait()
            log.add("read")
            return .data(Data("# Late".utf8))
        }
        f.end = { _ in
            log.add("end")
            ended.finish()
        }
        var failure: (any Error)?
        let task = f.start(Self.fixtures.appending(path: "notes.md")) { result in
            log.add("done")
            if case .failure(let error) = result { failure = error }
        }
        for await _ in reading {}
        task.cancel()
        await task.value
        #expect(log.steps == ["begin", "done"], "answered while the read was still stuck")
        #expect(failure is CancellationError)
        gate.signal()
        for await _ in ending {}
        #expect(log.steps == ["begin", "done", "read", "end"])
    }

    /// The window opened something else, or was asked to, while the import ran.
    @Test func anImportKnowsWhenTheWindowHasMovedOn() {
        var shown = ShownDocument()
        let first = shown.now
        #expect(shown.isStill(first))
        shown.changed()
        #expect(!shown.isStill(first))
        #expect(shown.isStill(shown.now))
    }

    // MARK: Merge Documents on the iPad (OPN-373)

    /// Holds a read until the test lets it go.
    final class Held: @unchecked Sendable {
        private let gate = DispatchSemaphore(value: 0)
        func wait() { gate.wait() }
        func letGo() { gate.signal() }
    }

    static func merging() -> CanvasController {
        let c = CanvasController(store: DocumentStore(model: launchPlanDocument()))
        c.host = MemoryCanvasHost()
        c.prefs = .isolated()
        c.openMerge()
        return c
    }

    /// The row is there at once, Merge waits for it, and the file is read off the main thread.
    @Test func aFileToMergeIsReadOffTheMainActor() async throws {
        let (log, held) = (Log(), Held())
        var file = Self.logged(log)
        let read = file.read
        file.read = {
            held.wait()
            return try read($0)
        }
        let c = Self.merging()
        let reading = c.readMergeSource(Self.fixtures.appending(path: "outline.opml"), with: file)
        let row = try #require(c.mergeState?.sources.first)
        #expect(row.name == "outline.opml" && row.kind == "OP" && row.progress == 0)
        #expect(c.mergeState?.reading == true)
        c.applyMerge()
        #expect(c.mergeState != nil, "Merge waits for the reading")
        held.letGo()
        await reading?.value
        let done = try #require(c.mergeState?.sources.first)
        #expect(done.progress == nil && done.canvases.count == 1 && c.mergeState?.sources.count == 1)
        #expect(log.steps == ["begin", "read", "convert", "end"])
        #expect(log.onMain == ["begin"])
        c.applyMerge()
        #expect(c.store.model.canvasOrder.count == 3, "the outline's canvas and the map of content")
        #expect(c.importReport?.source == "outline.opml")
    }

    /// A row removed while its file is read, or a sheet closed and opened again, doesn't get it.
    @Test(arguments: [false, true]) func aFileNoLongerWantedDoesntJoinTheMerge(_ closed: Bool) async throws {
        let held = Held()
        var file = FileImport()
        let read = file.read
        file.read = {
            held.wait()
            return try read($0)
        }
        let c = Self.merging()
        let reading = c.readMergeSource(Self.fixtures.appending(path: "outline.opml"), with: file)
        if closed {
            c.closeMerge()
            c.openMerge()
        } else {
            c.removeMergeSource("outline.opml")
        }
        await reading?.value
        #expect(c.mergeState?.sources.isEmpty == true && c.toast == nil)
        held.letGo()
    }

    /// A file that can't be read says why, and its row goes.
    @Test func aFileThatCantBeMergedSaysWhy() async throws {
        let c = Self.merging()
        await c.readMergeSource(Self.fixtures.appending(path: "no-such-file.opml"))?.value
        #expect(c.mergeState?.sources.isEmpty == true)
        #expect(c.toast?.text.hasPrefix("no-such-file.opml: ") == true)
    }
}
