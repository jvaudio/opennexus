import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// Spotlight as the apps use it: what's filed under each key, and every call.
@MainActor
final class SearchIndexDouble {
    private(set) var items: [String: Set<String>] = [:]
    private(set) var deleted: [[String]] = []
    /// Deleting doesn't call back until `finish`.
    var isSlow = false
    private var waiting: [@MainActor @Sendable () -> Void] = []

    private(set) lazy var search = SearchItems { [unowned self] keys, done in
        deleted.append(keys)
        for key in keys { items[key] = nil }
        if isSlow { waiting.append(done) } else { done() }
    }

    func finish() {
        let all = waiting
        waiting = []
        for done in all { done() }
    }

    func add(_ model: DocumentModel, _ key: String) {
        items[key] = Set(model.canvases.values.flatMap { $0.nodes.values.map(\.text) })
    }

    /// `Integrations.index` for a window, and again whenever its password changes, as the apps wire it.
    func follow(_ w: SecondFileTests.Window, locked: Bool = false) {
        func index(_ w: SecondFileTests.Window) {
            w.mac.use {
                SessionFile.index(
                    w.store, at: w.url, isOn: true, locked: locked, in: search, center: w.mac.center
                ) { key, _ in
                    let model = w.store.model
                    return { [unowned self] in add(model, key) }
                }
            }
        }
        w.store.onSealChange = { [weak w] in if let w { index(w) } }
        index(w)
    }
}

/// OPN-380: a document's text is in Spotlight, and its picture in the widgets, while it has no password. Both go
/// when it's given one.
extension SecondFileTests {
    @Test func settingAPasswordRemovesItsSpotlightItems() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, index) = (mac(), SearchIndexDouble())
        let url = try original(mac)
        let other = place("Other.nexus")
        var m = launchPlanDocument()
        m.manifestExtra["documentID"] = .string("other")
        try Self.write(m, to: other, nil)
        index.follow(try open(mac, other))
        let w = try open(mac, url)
        index.follow(w)
        #expect(Set(index.items.keys) == [id, "other"] && index.items[id]?.contains("Pricing") == true)

        w.setPassword(CollabMac.key())
        #expect(Set(index.items.keys) == ["other"], "before the save")
        try w.save()
        #expect(Set(index.items.keys) == ["other"])

        // Rid of it, it's back once the file says so.
        w.setPassword(nil)
        #expect(Set(index.items.keys) == ["other"], "its file still has the password")
        try w.save()
        #expect(Set(index.items.keys) == [id, "other"] && index.items[id]?.contains("Pricing") == true)
    }

    /// Given a password elsewhere, the document is locked when the app starts and can't say which it is. What was
    /// there from before goes all the same, and not that of a document that was only moved away from there.
    @Test func aDocumentLockedAtTheStartLosesItsEarlierItems() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = mac()
        let url = try original(mac)
        let known = try #require(SessionFile.searchKeys(try open(mac, url).store, at: url))
        try Self.write(try Self.read(url, nil), to: url, CollabMac.key())
        let index = SearchIndexDouble()
        for key in [known.key, try #require(known.old), "other"] { index.add(launchPlanDocument(), key) }
        func openLocked(_ url: URL) {
            let store = DocumentStore(model: .blank())
            SessionFile.openedLocked(store)
            mac.use {
                SessionFile.index(store, at: url, isOn: true, locked: true, in: index.search, center: mac.center) {
                    _, _ in { Issue.record("a locked document was indexed") }
                }
            }
            #expect(store.model.manifestExtra["documentID"] == nil)
        }
        // Another encrypted file, elsewhere, takes nothing of it along.
        openLocked(try copy(url, to: "Elsewhere.nexus"))
        #expect(index.items.count == 3)
        openLocked(url)
        #expect(Set(index.items.keys) == ["other"])
    }

    /// A copy with its original's id is given a password: only its own items go.
    @Test func aCopysPasswordLeavesTheOriginalsItems() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, index) = (mac(), SearchIndexDouble())
        let url = try original(mac)
        let c = try open(mac, try copy(url, to: "Plan copy.nexus"))
        index.follow(try open(mac, url))
        index.follow(c)
        #expect(index.items.count == 2)
        c.setPassword(CollabMac.key())
        #expect(Set(index.items.keys) == [id])
        try c.save()
        #expect(Set(index.items.keys) == [id])
    }

    /// The earlier items are still being deleted, to make place for new ones, when the password is set: the new
    /// ones aren't added after it.
    @Test func itemsOnTheirWayArentAddedAfterAPassword() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, index) = (mac(), SearchIndexDouble())
        let w = try open(mac, try original(mac))
        index.isSlow = true
        index.follow(w)
        w.setPassword(CollabMac.key())
        index.finish()
        #expect(index.items.isEmpty)
        #expect(index.deleted.count == 2)
    }

    /// Of every file that was ever indexed, those with a password now are found, open or not.
    @Test func filesThatGotAPasswordAreFound() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files: [String: PackageCrypto.Key?] = ["plain": nil, "sealed": CollabMac.key()]
        for (name, key) in files { try Self.write(launchPlanDocument(), to: place(name), key) }
        let bookmarks = Dictionary(
            uniqueKeysWithValues: ["plain", "sealed", "gone"].map { ($0, Data($0.utf8)) })
        let found = SearchItems.sealed(among: bookmarks) { bookmark in
            let name = String(decoding: bookmark, as: UTF8.self)
            return name == "gone" ? nil : root.appending(path: "Files").appending(path: name)
        }
        #expect(found == ["sealed": root.appending(path: "Files").appending(path: "sealed")])
    }

    /// The files are looked through while a document loses its password: its items, back by the time the search
    /// is done, stay. Also when what was found is an earlier key of the same file. One that kept its password
    /// loses what it had.
    @Test(arguments: [false, true])
    func aPasswordRemovedDuringTheSearchKeepsTheItems(_ underAnEarlierKey: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, index) = (mac(), SearchIndexDouble())
        let url = try original(mac)
        let w = try open(mac, url)
        index.follow(w)
        w.setPassword(CollabMac.key())
        try w.save()
        #expect(index.items.isEmpty)
        let other = place("Other.nexus")
        try Self.write(launchPlanDocument(), to: other, CollabMac.key())
        index.add(launchPlanDocument(), "other")

        let files = [underAnEarlierKey ? "earlier" : id: url, "other": other]
        await index.search.removeSealed(among: files.mapValues { Data($0.path.utf8) }) { bookmarks in
            let found = SearchItems.sealed(among: bookmarks) { URL(filePath: String(decoding: $0, as: UTF8.self)) }
            #expect(found.count == 2)
            await MainActor.run {
                w.setPassword(nil)
                #expect(throws: Never.self) { try w.save() }
                #expect(Set(index.items.keys) == [id, "other"])
            }
            return found
        }
        #expect(Set(index.items.keys) == [id])
    }

    enum Leftover: CaseIterable {
        /// The map was renamed, and then given a password: its picture has the old name's token.
        case renamed
        /// The map was given a password on another device after it left the recent ones.
        case leftTheRecents
    }

    /// A picture that no map in the snapshot has goes at each refresh, also when the widgets would show the
    /// same as before, and when the snapshot can't be written.
    @Test(arguments: Leftover.allCases, [true, false])
    func aRefreshRemovesPicturesOfNoRecentMap(_ leftover: Leftover, _ canWrite: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (group, url) = (root.appending(path: "Group"), place("New name.nexus"))
        let widgets = WidgetSnapshot.directory(in: group)
        try FileManager.default.createDirectory(at: widgets, withIntermediateDirectories: true)
        try Self.write(launchPlanDocument(), to: url, CollabMac.key())
        // As a refresh makes it: the map under the name it has now, locked, or not among them any more.
        var recents = [WidgetSnapshot.Map(token: "other", title: "Other", detail: "", thumbnail: "other.png")]
        if leftover == .renamed {
            let thumb = WidgetSnapshot.thumbnail(of: url, token: "new", sealed: false, in: group)
            recents.append(.init(token: "new", title: "New name", detail: "Locked", thumbnail: thumb))
        }
        let snap = WidgetSnapshot(inbox: [], inboxCount: 0, recents: recents)
        let file = widgets.appending(path: "snapshot.json")
        if canWrite {
            #expect(snap.publish(to: group), "the widgets show it from now on")
        } else {
            // A folder in the file's place: writing it fails.
            try FileManager.default.createDirectory(
                at: file.appending(path: "in the way"), withIntermediateDirectories: true)
        }
        for name in ["old.png", "other.png"] { try Data("picture".utf8).write(to: widgets.appending(path: name)) }
        #expect(snap.publish(to: group) == !canWrite)
        #expect(
            Set(try FileManager.default.contentsOfDirectory(atPath: widgets.path)) == ["snapshot.json", "other.png"])
    }

    /// The Inbox has a password and is open: its topics aren't handed to the widgets from the window.
    @Test func anInboxWithAPasswordShowsNothingInTheWidgets() {
        let model = launchPlanDocument()
        #expect(WidgetSnapshot.inbox(of: model, sealed: false).contains("Pricing"))
        #expect(WidgetSnapshot.inbox(of: model, sealed: true).isEmpty)
        #expect(WidgetSnapshot.inbox(of: nil, sealed: false).isEmpty)
    }

    /// The widgets' picture of a map goes with its password, from the folder and from what they show; another
    /// map's stays.
    @Test func settingAPasswordRemovesItsWidgetThumbnail() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (url, group) = (place("Plan.nexus"), root.appending(path: "Group"))
        let widgets = WidgetSnapshot.directory(in: group)
        try FileManager.default.createDirectory(at: widgets, withIntermediateDirectories: true)
        func pictures() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: widgets.path).filter { $0.hasSuffix(".png") })
        }
        func thumbnail(sealed: Bool) -> String? {
            WidgetSnapshot.thumbnail(of: url, token: "plan", sealed: sealed, in: group)
        }
        let preview = url.appending(path: NexusPackage.previewName)
        try Self.write(launchPlanDocument(), to: url, nil)
        try Data("picture".utf8).write(to: preview)
        #expect(thumbnail(sealed: false) == "plan.png")
        try Data("picture".utf8).write(to: widgets.appending(path: "other.png"))
        try WidgetSnapshot(
            inbox: [], inboxCount: 0,
            recents: ["plan", "other"].map { .init(token: $0, title: $0, detail: "", thumbnail: "\($0).png") }
        ).write(to: group)
        #expect(try pictures() == ["plan.png", "other.png"])

        // At once, and not made again from a file that isn't saved with the password yet.
        #expect(WidgetSnapshot.removeThumbnail(token: "plan", in: group))
        #expect(try pictures() == ["other.png"])
        #expect(WidgetSnapshot.read(from: group)?.recents.map(\.thumbnail) == [nil, "other.png"])
        #expect(thumbnail(sealed: true) == nil)
        #expect(try pictures() == ["other.png"])

        // Nor from an encrypted file that has a picture beside it, which isn't open; one from before goes.
        try Self.write(launchPlanDocument(), to: url, CollabMac.key())
        try Data("picture".utf8).write(to: preview)
        try Data("picture".utf8).write(to: widgets.appending(path: "plan.png"))
        #expect(thumbnail(sealed: false) == nil)
        #expect(try pictures() == ["other.png"])
    }
}
