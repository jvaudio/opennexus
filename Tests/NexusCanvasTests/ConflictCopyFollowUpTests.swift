import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// OPN-338: follow-ups from the reviews of pull request 37 (conflict copies).
extension SavePathTests {
    /// Item 3. Two windows on one document each merge a copy that can't be moved to the Trash
    /// (`dropboxCopy`'s, and a second one from another day). One save writes both merges, so
    /// both copies are remembered: the second window's merge doesn't take the first's
    /// bookkeeping away.
    @Test func twoWindowsMergingCopiesOfOneDocumentBothRememberThem() async throws {
        let (url, first) = try dropboxCopy("Two windows")
        var theirs = launchPlanDocument()
        theirs.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "From the 2nd", rootText: "From the 2nd")
        theirs.canvasOrder.append("c9")
        let second = root.appending(path: "Two windows (Jerry's conflicted copy 2026-12-02).nexus")
        try CollabMac.write(theirs, to: second)
        func key(_ u: URL) -> String { ConflictCopies.key(ConflictCopy(url: u, source: "Dropbox")) }
        let prefs = Preferences.isolated()
        let store = DocumentStore(model: try NexusPackage.read(from: url))
        func window(merging copy: URL) async -> CanvasController {
            let c = CanvasController(store: store)
            c.prefs = prefs
            c.onConflictCopiesMerged = { [weak c] copies in
                c?.finishConflictCopies(copies, of: url, versions: NoVersions()) { _ in
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            let found = ConflictCopies.find(for: url, versions: NoVersions())
            await c.offerConflictCopies(found.filter { key($0.url) == key(copy) })
            return c
        }
        let a = await window(merging: first)
        let b = await window(merging: second)
        #expect(a.conflictCopies.count == 1 && b.conflictCopies.count == 1)
        a.mergeConflictCopies()
        b.mergeConflictCopies()
        #expect(store.model.canvases["c8"] != nil && store.model.canvases["c9"] != nil)
        try save(a, to: url)
        let remembered = Set(ConflictCopies.merged(prefs).keys)
        #expect(remembered.contains(key(first)) && remembered.contains(key(second)), "\(remembered)")
        #expect(try await untrashableWindow(url, prefs: prefs).conflictCopies.isEmpty)
    }

    /// Item 2. The iPad pairs a save's end with the contents made for that save, not with the
    /// oldest contents made. Here contents are made outside any save while a merge is applied
    /// (nothing documents that `UIDocument` does, but nothing stopped it), the merge is undone,
    /// and a save writes the document without it: the copy stays offered.
    @Test func aSavesEndGoesWithTheContentsThatSaveMade() async throws {
        let (url, _) = try dropboxCopy("Stray contents")
        let prefs = Preferences.isolated()
        let undo = StackUndoRegistrar()
        let c = try await untrashableWindow(url, prefs: prefs, undo: undo)
        c.mergeConflictCopies()
        let saves = DocumentSaves()
        let stray = SessionFile.willSave(c.store, inPlace: true)
        saves.made(stray)
        #expect(undo.undo(c.store) && c.store.model.canvases["c8"] == nil)
        let save = saves.begin()
        let own = SessionFile.willSave(c.store, inPlace: true)
        saves.made(own)
        saves.called(save)
        try CollabMac.write(c.store.model, to: url)
        let ended = saves.ended(save)
        #expect(ended == own && ended != stray)
        SessionFile.wrote(c.store, ok: true, ticket: ended)
        #expect(try await untrashableWindow(url, prefs: prefs).conflictCopies.count == 1, "hidden without its merge")
        // A save that made no contents (a locked document's) ends with no ticket.
        let locked = saves.begin()
        saves.called(locked)
        #expect(saves.ended(locked) == nil)
    }

    /// Item 1. Offering copies reads and hashes the ones remembered as merged off the main
    /// actor, and hides one only when its digest matches: unchanged, it's hidden; changed, or
    /// unreadable, it's offered.
    @Test func rememberedCopiesAreHashedOffTheMainActor() async throws {
        let (url, copy) = try dropboxCopy("Hashed off main")
        let prefs = Preferences.isolated()
        let c = try await untrashableWindow(url, prefs: prefs)
        c.mergeConflictCopies()
        try save(c, to: url)
        let seen = DigestCalls()
        let found = ConflictCopies.find(for: url, versions: NoVersions())
        let next = CanvasController(store: DocumentStore(model: try NexusPackage.read(from: url)))
        next.prefs = prefs
        await next.offerConflictCopies(found) { u in
            seen.add(Thread.isMainThread)
            return ConflictCopies.digest(u)
        }
        #expect(seen.onMain == [false], "read on the main thread: \(seen.onMain)")
        #expect(next.conflictCopies.isEmpty, "unchanged and merged")
        await next.offerConflictCopies(found) { _ in nil }
        #expect(next.conflictCopies.count == 1, "a copy that can't be read is offered")
        var theirs = try NexusPackage.read(from: copy)
        theirs.canvases["c8"]?.title = "From Dropbox, later"
        try CollabMac.write(theirs, to: copy)
        await next.offerConflictCopies(found)
        #expect(next.conflictCopies.count == 1, "changed since it was merged")
    }
}

/// Where a test's digest ran, from whichever thread.
final class DigestCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [Bool] = []
    var onMain: [Bool] { lock.withLock { calls } }
    func add(_ main: Bool) { lock.withLock { calls.append(main) } }
}
