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
    @Test func twoWindowsMergingCopiesOfOneDocumentBothRememberThem() throws {
        let (url, first) = try dropboxCopy("Two windows")
        var theirs = launchPlanDocument()
        theirs.canvases["c9"] = NexusCore.Canvas(id: "c9", title: "From the 2nd", rootText: "From the 2nd")
        theirs.canvasOrder.append("c9")
        let second = root.appending(path: "Two windows (Jerry's conflicted copy 2026-12-02).nexus")
        try CollabMac.write(theirs, to: second)
        func key(_ u: URL) -> String { ConflictCopies.key(ConflictCopy(url: u, source: "Dropbox")) }
        let prefs = Preferences.isolated()
        let store = DocumentStore(model: try NexusPackage.read(from: url))
        func window(merging copy: URL) -> CanvasController {
            let c = CanvasController(store: store)
            c.prefs = prefs
            c.onConflictCopiesMerged = { [weak c] copies in
                c?.finishConflictCopies(copies, of: url, versions: NoVersions()) { _ in
                    throw CocoaError(.fileWriteNoPermission)
                }
            }
            let found = ConflictCopies.find(for: url, versions: NoVersions())
            c.offerConflictCopies(found.filter { key($0.url) == key(copy) })
            return c
        }
        let a = window(merging: first)
        let b = window(merging: second)
        #expect(a.conflictCopies.count == 1 && b.conflictCopies.count == 1)
        a.mergeConflictCopies()
        b.mergeConflictCopies()
        #expect(store.model.canvases["c8"] != nil && store.model.canvases["c9"] != nil)
        try save(a, to: url)
        let remembered = Set(ConflictCopies.merged(prefs).keys)
        #expect(remembered.contains(key(first)) && remembered.contains(key(second)), "\(remembered)")
        #expect(try untrashableWindow(url, prefs: prefs).conflictCopies.isEmpty)
    }
}
