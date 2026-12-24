import AppKit
import Foundation
import NexusCore
import NexusKeys
import SwiftUI
import Testing
import TimingBudget

@testable import NexusCanvas
@testable import NexusScene

/// The starter picker (M40, M50): what it lists, how search and the arrow keys move through
/// it, where it opens, what Create makes, and the user's own starters.
@MainActor
@Suite struct StarterGalleryTests {
    /// No starters of the user's own unless a test gives some.
    static func none() -> MyStarters { MyStarters(folder: nil) }

    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "starters-\(UUID().uuidString)")
    }

    func gallery(
        _ purpose: StarterGallery.Purpose = .canvas, role: Role = .engineer, mine: MyStarters = none()
    ) -> StarterGallery {
        StarterGallery(purpose: purpose, prefs: .isolated(), role: role, mine: mine)
    }

    /// Every type and template is listed; each collection holds its own (five or more), and
    /// every template is in exactly one.
    @Test func listsEveryTypeAndTemplate() {
        Self.countsMatch(.checkedIn)
        let g = gallery()
        #expect(g.visible.first?.id == "blank.mindmap", "Blank first: what ⌘N makes")
        #expect(Set(g.visible.filter(\.isBlank).map(\.type)) == Set(DiagramDescriptor.all.map(\.type)))
        #expect(g.starters(in: .mine).isEmpty)
        #expect(
            g.sections == [.all, .forYou, .mine, .blank] + StarterCollection.allCases.map { .collection($0) },
            "Recent and Favourites appear once there are some")
    }

    /// The picker's counts, from the kit's inventory (OPN-330): a Blank per type and every
    /// template, each template in one collection of five or more, and an empty search finds
    /// them all.
    static func countsMatch(_ kit: KitInventory) {
        let g = StarterGallery(purpose: .canvas, prefs: .isolated(), role: .engineer, mine: none())
        #expect(g.visible.count == kit.listed)
        let collections = StarterCollection.allCases.map { g.starters(in: .collection($0)).count }
        #expect(collections.reduce(0, +) == kit.starters.count && !collections.contains { $0 < 5 })
        #expect(g.starters(in: .blank).map(\.type.rawValue) == kit.types)
        #expect(StarterGallery.search("", in: StarterLibrary.all).count == kit.listed)
    }

    /// For You: the role's Home shelf, then the Blank starters of its kinds of work.
    @Test func forYouFollowsTheRole() {
        let eng = gallery(role: .engineer).starters(in: .forYou)
        #expect(eng.prefix(5).map(\.id) == StarterLibrary.shelf(.engineering).map(\.id))
        #expect(eng.contains { $0.id == "blank.flowchart" } && eng.contains { $0.id == "blank.sequence" })
        #expect(!eng.contains { $0.id == "blank.threatModel" })
        let sec = gallery(role: .security).starters(in: .forYou)
        #expect(sec.contains { $0.id == "threat" } && sec.contains { $0.id == "blank.dfd" })
    }

    /// Search matches names, aliases, kinds, categories and summaries, every word, names first.
    @Test func searchMatchesNamesAliasesAndCategories() {
        let all = StarterLibrary.all
        func ids(_ q: String) -> [String] { StarterGallery.search(q, in: all).map(\.id) }
        #expect(ids("").count == KitInventory.checkedIn.listed)
        #expect(ids("threat").prefix(2) == ["blank.threatModel", "threat"], "names first")
        #expect(ids("ishikawa").first == "ishikawa", "names first")
        #expect(Set(ids("ishikawa")).isSuperset(of: ["blank.fishbone", "fishbone"]), "aliases match")
        #expect(ids("bmc") == ["businessModelCanvas"] && ids("k8s") == ["kubernetes"])
        #expect(ids("STRIDE").contains("threat"), "case doesn't matter")
        #expect(ids("data flow").first == "blank.dfd" && ids("data flow").contains("dfd"))
        #expect(Set(ids("security")).isSuperset(of: ["threat", "dfd", "runbook", "access", "attackTree"]))
        #expect(ids("sequence oauth") == ["oauth"], "every word must match")
        #expect(ids("cafe\u{301}").isEmpty && ids("zzz").isEmpty)
    }

    /// ← → move a card, ↑ ↓ a row; the ends stop the selection.
    @Test func arrowKeysMoveThroughTheGrid() {
        let g = gallery()
        g.columns = 4
        g.selection = g.visible[0].id
        g.move(dx: 1)
        #expect(g.selection == g.visible[1].id)
        g.move(dy: 1)
        #expect(g.selection == g.visible[5].id)
        g.move(dy: -5)
        #expect(g.selection == g.visible[0].id)
        g.move(dx: 400)
        #expect(g.selection == g.visible.last?.id)
    }

    /// Typing keeps the selected card when it still shows, and otherwise takes the first.
    @Test func filteringKeepsTheSelectionVisible() {
        let g = gallery()
        g.selection = "dfd"
        g.query = "data"
        #expect(g.selection == "dfd")
        g.query = "roadmap"
        #expect(g.selection == "roadmap")
        g.query = "zzz"
        #expect(g.selection == nil && g.selected == nil)
        g.query = ""
        g.section = .collection(.security)
        #expect(g.selection == g.visible.first?.id)
    }

    /// The picker opens on the starter used last, so ⌘T ↩ repeats it; Recent lists it.
    @Test func opensOnTheLastStarter() {
        let prefs = Preferences.isolated()
        #expect(StarterLibrary.lastUsed(prefs: prefs).id == "blank.mindmap")
        #expect(StarterGallery(purpose: .canvas, prefs: prefs, mine: Self.none()).selection == "blank.mindmap")
        var made: [String] = []
        let g = StarterGallery(purpose: .canvas, prefs: prefs, mine: Self.none())
        g.onChoose = { made.append($0.id) }
        g.query = "swot"
        g.choose()
        g.choose()
        #expect(made == ["swot"], "↩ and the default button arriving together create once")
        let again = StarterGallery(purpose: .canvas, prefs: prefs, mine: Self.none())
        #expect(again.selection == "swot" && again.recent.map(\.id) == ["swot"])
        #expect(again.sections.contains(.recent) && StarterLibrary.lastUsed(prefs: prefs).id == "swot")
        for id in ["a", "b", "c", "d", "e", "f", "g", "h", "i"] { StarterHistory(prefs.defaults).note(id) }
        #expect(StarterHistory(prefs.defaults).recent.count == StarterHistory.limit)
        #expect(again.recent.isEmpty, "unknown ids are dropped")
        #expect(StarterLibrary.lastUsed(prefs: prefs).id == "blank.mindmap")
    }

    /// Create makes a canvas in this document as one undo step, with a caret on its root.
    @Test func createIsOneUndoStepWithACaret() throws {
        let h = CanvasHarness()
        h.controller.prefs = .isolated()
        let before = h.store.model.canvasOrder
        let dfd = try #require(StarterLibrary.starter("blank.dfd"))
        let id = try #require(h.controller.addCanvas(from: dfd))
        let c = try #require(h.store.model.canvases[id])
        #expect(h.store.model.canvasOrder == before + [id] && h.controller.canvasID == id)
        #expect(c.type == .dfd && c.nodes[c.root]?.text == "Context" && c.title == "Map 2")
        #expect(h.controller.edit?.node == c.root, "a live caret on the root")
        h.controller.commitEdit()
        h.undo.undo(h.store)
        #expect(h.store.model.canvasOrder == before, "one undo step")

        let oauth = try #require(StarterLibrary.starter("oauth"))
        let t = try #require(h.controller.addCanvas(from: oauth))
        let made = try #require(h.store.model.canvases[t])
        let built = oauth.canvas(id: t)
        #expect(made.title == "OAuth handshake" && made.nodes.count == built.nodes.count)
        #expect(made.relationships.count == built.relationships.count)
        #expect(h.controller.edit?.selectAll == true, "a template's root is selected, ready to retitle")
        #expect(StarterLibrary.lastUsed(prefs: h.controller.prefs).id == "oauth")
    }

    /// A Blank canvas takes the new-document settings, as ⌘T always did.
    @Test func blankCanvasesTakeTheDefaults() throws {
        let h = CanvasHarness()
        let prefs = Preferences.isolated()
        prefs.set("editing.newCanvasLayout", "free")
        prefs.set("appearance.theme", "graphite")
        h.controller.prefs = prefs
        let id = try #require(h.controller.addCanvas(from: StarterLibrary.blanks[0]))
        let c = try #require(h.store.model.canvases[id])
        #expect(c.layout.mode == .free && c.style.theme == "graphite" && c.type == .mindmap)
    }

    /// Budgets: the picker lays out under 100 ms with 150 starters (thumbnails draw
    /// afterwards) and the canvas appears under 150 ms after ↩.
    @Test func pickerAndCreateAreFast() throws {
        // The built-ins (116 at OPN-330) and 34 of the user's own.
        let mine = MyStarters(folder: Self.folder())
        for (i, t) in StarterLibrary.templates.prefix(34).enumerated() {
            var s = t
            s.id = "mine\(i)"
            s.name = "\(t.name) (mine)"
            try mine.install([s], clash: .keepBoth)
        }
        #expect(gallery(mine: mine).visible.count == KitInventory.checkedIn.listed + 34)
        func open() -> Double {
            let start = SuspendingClock.now
            let w = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered,
                defer: false)
            let v = NSHostingView(rootView: StarterGalleryView(model: gallery(mine: mine)))
            w.contentView = v
            w.layoutIfNeeded()
            v.layoutSubtreeIfNeeded()
            let d = SuspendingClock.now - start
            w.contentView = nil
            return Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000
        }
        _ = open()  // SwiftUI's first use in the process
        // The fastest of five is the picker's own cost; a slower one is the main thread
        // waiting on the suites running alongside (D486).
        let opens = (0..<5).map { _ in open() }
        print("picker opened in \(opens.map { Int($0) }) ms")
        let opened = timed("picker opened, best of five", opens.min()!, under: 100)
        #expect(opens.min()! < 100, "\(opened)")

        let h = CanvasHarness()
        h.controller.prefs = .isolated()
        let big = try #require(
            StarterLibrary.templates.filter { $0.order <= 25 }.max { $0.outline.count < $1.outline.count })
        let start = SuspendingClock.now
        h.controller.addCanvas(from: big)
        h.window.layoutIfNeeded()
        h.host.canvasView.layoutSubtreeIfNeeded()
        let d = SuspendingClock.now - start
        let ms = Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000
        let note = timed("\(big.id) appeared", ms, under: 150)
        #expect(ms < 150, "\(note)")
    }

    /// Thumbnails are the starter's own map, drawn once per appearance and scale.
    @Test func thumbnailsAreDrawnOnceAndFitTheCard() throws {
        let s = try #require(StarterLibrary.starter("c4"))
        let img = try #require(StarterThumbnails.image(s, prefs: .isolated(), dark: false, scale: 2))
        #expect(img.width <= Int(StarterThumbnails.size.width * 2) + 1)
        #expect(img.height <= Int(StarterThumbnails.size.height * 2) + 1)
        #expect(StarterThumbnails.cached(s, dark: false, scale: 2) === img)
        #expect(StarterThumbnails.cached(s, dark: true, scale: 2) == nil)
    }

    /// The starters that laid out as thin strips (OPN-60): three swimlanes now in columns, a
    /// story map whose activities stack their steps, and four timelines wrapped onto rows.
    static let wide = [
        "gitBranching", "onboardingSwimlane", "purchaseApproval", "storyMap", "workshopAgenda", "studySchedule",
        "valueStream", "killChain",
    ]
    static let today = TaskDate(year: 2026, month: 1, day: 5)!

    /// Each lays out between 1:2 and 3:1 (they were 5.7:1 to 16.9:1), so its card, 1.77:1,
    /// shows a picture rather than a strip; its thumbnail still fits the card.
    @Test func wideStartersLayOutNearTheCardsShape() throws {
        for id in Self.wide {
            let s = try #require(StarterLibrary.starter(id))
            let doc = s.document(today: Self.today)
            let b = ImageExporter.controller(doc, canvas: doc.canvasOrder[0], ImageExporter.Options()).scene.bounds
            let aspect = b.width / b.height
            print("\(id): \(Int(b.width)) × \(Int(b.height)), \((aspect * 100).rounded() / 100):1")
            #expect((0.5...3).contains(aspect), "\(id) is \(Int(b.width)) × \(Int(b.height))")
            let img = try #require(StarterThumbnails.image(s, prefs: .isolated(), dark: false, scale: 2))
            #expect(img.width <= Int(StarterThumbnails.size.width * 2) + 1, "\(id)'s thumbnail is \(img.width) wide")
            #expect(img.height <= Int(StarterThumbnails.size.height * 2) + 1, "\(id)'s thumbnail is \(img.height) high")
        }
    }

    /// A new document from each opens at 100% on the whole map, or for a swimlane (taller
    /// than the window) on every lane from its first step, with no empty band past the map.
    @Test func wideStartersOpenOnAReadableFirstView() throws {
        for id in Self.wide {
            let s = try #require(StarterLibrary.starter(id))
            let h = CanvasHarness(model: s.document(today: Self.today))
            let view = h.host.canvasView.bounds
            let camera = h.host.canvasView.camera
            let scene = h.controller.scene
            let map = camera.toView(scene.bounds)
            let root = try #require(scene.nodes[h.canvas.root]).frame.rect
            #expect(camera.zoom == 1, "\(id) opens at 100%")
            #expect(view.contains(camera.toView(root)), "\(id)'s first topic is in view")
            #expect(map.minX >= view.minX && map.maxX <= view.maxX, "\(id): every lane or event across is in view")
            if s.type == .swimlane {
                #expect(map.minY >= view.minY && map.minY <= view.minY + 41, "\(id) opens at its top")
                #expect(map.maxY >= view.maxY, "\(id) fills the view below")
            } else {
                #expect(map.minY >= view.minY && map.maxY <= view.maxY, "\(id) is whole at 100%")
            }
        }
    }

    /// A map taller than the window whose root is in its middle still opens on its root, as
    /// before: the first view only moves off the root to close an empty band past the map.
    @Test func aTallMindMapStillOpensOnItsRoot() throws {
        var c = Canvas(id: "c1", title: "Tall", rootText: "Root")
        var undo = UndoStack()
        c.edit("Sample", undo: &undo) { e in
            for m in 0..<6 {
                let id = try! e.addChild(of: e.canvas.root, text: "Main \(m)")
                for s in 0..<12 { try! e.addChild(of: id, text: "Topic \(m).\(s)") }
            }
        }
        let h = CanvasHarness(model: DocumentModel(canvases: [c]))
        let view = h.host.canvasView.bounds
        let camera = h.host.canvasView.camera
        #expect(camera.toView(h.controller.scene.bounds).height > view.height, "taller than the window")
        let root = camera.toView(h.controller.scene.nodes[h.canvas.root]!.frame.center)
        #expect(abs(root.x - view.midX) < 0.5 && abs(root.y - view.midY) < 0.5)

        // A map that fits still opens centred on itself.
        let small = CanvasHarness(model: try #require(StarterLibrary.starter("swot")).document())
        let fits = small.host.canvasView.camera.toView(small.controller.scene.bounds)
        let v = small.host.canvasView.bounds
        #expect(v.contains(fits) && abs(fits.midX - v.midX) < 0.5 && abs(fits.midY - v.midY) < 0.5)
    }

    /// In columns each step sits inside its own lane, and the lanes stand side by side.
    @Test func swimlaneColumnsKeepStepsInTheirLanes() throws {
        let swimlanes = try Self.wide.map { try #require(StarterLibrary.starter($0)) }.filter { $0.type == .swimlane }
        #expect(swimlanes.count == 3)
        for s in swimlanes {
            let id = s.id
            let doc = s.document(today: Self.today)
            let c = doc.orderedCanvases[0]
            #expect(c.layout.structure == .swimlaneColumns)
            let scene = ImageExporter.controller(doc, canvas: doc.canvasOrder[0], ImageExporter.Options()).scene
            let bands = scene.decor.compactMap { d -> CGRect? in if case .band(let r, _, _) = d { r } else { nil } }
            #expect(bands.count == c.diagram.lanes.count, "\(id)")
            for (a, b) in zip(bands, bands.dropFirst()) {
                #expect(abs(a.maxX - b.minX) < 0.5 && a.minY == b.minY && a.height == b.height, "\(id): side by side")
            }
            let parents = c.parentMap()
            for (nid, node) in scene.nodes {
                // A step without a lane takes its parent's, as the layout does.
                var cur: NodeID? = nid
                var lane: String?
                while let x = cur, lane == nil {
                    lane = c.nodes[x]?.lane
                    cur = parents[x]
                }
                let i = try #require(c.diagram.lanes.firstIndex { $0.id == lane }, "\(id): \(node.displayText)")
                #expect(bands[i].contains(node.frame.rect), "\(id): “\(node.displayText)” is in its lane")
            }
        }
    }

    func node(_ h: CanvasHarness, _ text: String) -> NodeID { h.canvas.nodes.first { $0.value.text == text }!.key }

    /// The lane a step is in, its own or its parent's, as the layout reads it.
    func lane(_ h: CanvasHarness, _ id: NodeID) -> String? {
        var cur: NodeID? = id
        while let x = cur {
            if let l = h.canvas.nodes[x]?.lane { return l }
            cur = h.canvas.parent(of: x)
        }
        return nil
    }

    /// Lanes in columns move a step with ⌥← and ⌥→ (“Move to Lane on the Left/Right”), and
    /// ⌥↑ ⌥↓ are off; lanes in rows keep ⌥↑ ⌥↓ and turn ⌥← ⌥→ off. One undo step each.
    @Test func laneMovesFollowTheLanesOrientation() throws {
        let h = CanvasHarness(model: try #require(StarterLibrary.starter("gitBranching")).document(today: Self.today))
        #expect(h.canvas.layout.structure == .swimlaneColumns)
        let lanes = h.canvas.diagram.lanes.map(\.id)
        let step = node(h, "Run tests and lint")
        h.controller.select(step)
        #expect(lane(h, step) == lanes[2])
        #expect(h.controller.canPerform(.laneLeft) && h.controller.canPerform(.laneRight))
        #expect(!h.controller.canPerform(.laneUp) && !h.controller.canPerform(.laneDown))
        #expect(h.controller.registry[.laneLeft]?.title == "Move to Lane on the Left")
        #expect(h.controller.bindings(for: .laneRight) == [KeyChord("opt+right")!])
        h.press("opt+up")
        h.press("opt+down")
        #expect(lane(h, step) == lanes[2], "⌥↑ ⌥↓ leave a column alone")
        h.press("opt+left")
        #expect(lane(h, step) == lanes[1], "one lane to the left")
        let band = { (i: Int) -> CGRect in
            let bands = h.controller.scene.decor.compactMap { d -> CGRect? in
                if case .band(let r, _, _) = d { r } else { nil }
            }
            return bands[i]
        }
        #expect(band(1).contains(h.controller.scene.nodes[step]!.frame.rect), "drawn in the Reviewer column")
        h.press("opt+left")
        h.press("opt+left")
        #expect(lane(h, step) == lanes[0], "stops at the first lane")
        h.press("opt+right")
        #expect(lane(h, step) == lanes[1])
        h.undo.undo(h.store)
        #expect(lane(h, step) == lanes[0], "each move is one undo step")

        // The same canvas with its lanes as rows.
        h.controller.restructure("Rows") { e in e.updateMeta { $0.layout.structure = .swimlanes } }
        h.controller.select(step)
        #expect(!h.controller.canPerform(.laneLeft) && h.controller.canPerform(.laneDown))
        h.press("opt+right")
        #expect(lane(h, step) == lanes[0], "⌥← ⌥→ leave a row alone")
        h.press("opt+down")
        #expect(lane(h, step) == lanes[1], "one lane down")
    }

    /// The wrapped timeline (OPN-60) edits as the horizontal one: arrow keys move spatially
    /// (along a row, down into the next, back to the root), a new event or detail lands in
    /// outline order, a fold closes its branch, and moving an event across rows (what a drop
    /// does) keeps the events in reading order.
    @Test func aWrappedTimelineEditsLikeTheHorizontalOne() throws {
        let h = CanvasHarness(model: try #require(StarterLibrary.starter("killChain")).document(today: Self.today))
        #expect(h.canvas.layout.structure == .timelineWrapped)
        let root = h.canvas.root
        func frame(_ id: NodeID) -> CGRect { h.controller.scene.nodes[id]!.frame.rect }
        /// The events by row, then left to right, are the outline's order.
        func inReadingOrder() -> Bool {
            let events = h.canvas.nodes[root]!.children
            let read = events.sorted { a, b in
                let (fa, fb) = (frame(a), frame(b))
                return abs(fa.midY - fb.midY) > 0.5 ? fa.midY < fb.midY : fa.minX < fb.minX
            }
            return read == events
        }
        func noOverlaps() -> Bool {
            let rects = h.controller.scene.nodes.values.map { $0.frame.rect.insetBy(dx: 1, dy: 1) }
            return !rects.indices.contains { i in
                rects.indices.contains { j in j > i && rects[i].intersects(rects[j]) }
            }
        }
        #expect(inReadingOrder() && noOverlaps())
        let rows = Set(h.canvas.nodes[root]!.children.map { frame($0).midY })
        #expect(rows.count == 3, "three rows")

        // Arrow keys.
        h.controller.select(node(h, "Weaponisation"))
        h.press("left")
        #expect(h.controller.selection.primary == node(h, "Reconnaissance"), "along a row")
        h.controller.select(node(h, "Break: quarantine attachments with macros"))
        h.press("down")
        let below = h.controller.selection.primary
        #expect(frame(below).minY > frame(node(h, "Break: quarantine attachments with macros")).maxY)
        #expect(
            h.canvas.parent(of: below) == node(h, "Command and control") || h.canvas.parent(of: below) == root,
            "down into the next row")
        h.controller.select(node(h, "Exploitation"))
        h.press("left")
        #expect(h.controller.selection.primary == root, "back to the root, as from a first event")

        // A new event after a wrapped row's event, and a detail under it.
        h.controller.select(node(h, "Installation"))
        #expect(h.controller.perform(.addSiblingAfter))
        h.type("Lateral movement")
        h.controller.commitEdit()
        let added = node(h, "Lateral movement")
        let events = h.canvas.nodes[root]!.children
        #expect(events.firstIndex(of: added) == events.firstIndex(of: node(h, "Installation"))! + 1)
        #expect(h.controller.perform(.addChild))
        h.type("Watch: admin logins")
        h.controller.commitEdit()
        let detail = node(h, "Watch: admin logins")
        #expect(h.canvas.parent(of: detail) == added && frame(detail).minY > frame(added).maxY)
        #expect(inReadingOrder() && noOverlaps())

        // Fold and unfold.
        let before = frame(node(h, "Delivery"))
        h.controller.restructure("Fold") { try $0.toggleFold(node(h, "Exploitation")) }
        #expect(h.controller.scene.nodes[node(h, "Watch: office apps starting scripts")] == nil)
        #expect(inReadingOrder() && noOverlaps())
        h.controller.restructure("Unfold") { try $0.toggleFold(node(h, "Exploitation")) }
        #expect(frame(node(h, "Delivery")) == before)

        // Moving the last event to second place, across the rows.
        h.controller.restructure("Move") { try $0.move(node(h, "Actions on objectives"), toParent: root, at: 1) }
        #expect(h.canvas.nodes[root]!.children[1] == node(h, "Actions on objectives"))
        #expect(inReadingOrder() && noOverlaps())
    }

    /// The setting that turns the picker off is on by default.
    @Test func thePickerIsOnByDefault() {
        #expect(Preferences.isolated().bool("editing.starterPicker"))
        #expect(SettingsSchema.search("starter").contains { $0.2.key == "editing.starterPicker" })
    }

    /// Favourites: a card's ☆ or ⌘D. They persist, and the sidebar lists them once there are some.
    @Test func favouritesPersist() throws {
        let prefs = Preferences.isolated()
        func make() -> StarterGallery { StarterGallery(purpose: .canvas, prefs: prefs, mine: Self.none()) }
        let g = make()
        g.toggleFavourite(try #require(StarterLibrary.starter("swot")))
        g.selection = "kubernetes"
        g.toggleFavourite()
        #expect(g.isFavourite(try #require(StarterLibrary.starter("swot"))) && g.sections.contains(.favourites))
        let again = make()
        #expect(again.favourites.map(\.id) == ["kubernetes", "swot"], "newest first, like Recent")
        again.toggleFavourite(try #require(StarterLibrary.starter("swot")))
        again.section = .favourites
        #expect(again.visible.map(\.id) == ["kubernetes"] && make().favourites.map(\.id) == ["kubernetes"])
        again.toggleFavourite(try #require(StarterLibrary.starter("kubernetes")))
        #expect(!make().sections.contains(.favourites))
    }

    /// Search covers the collection and the type's name as well as names and aliases.
    @Test func searchCoversCollectionsAndTypes() {
        let all = StarterLibrary.all
        func ids(_ q: String) -> Set<String> { Set(StarterGallery.search(q, in: all).map(\.id)) }
        func of(_ c: StarterCollection) -> Set<String> {
            Set(StarterLibrary.templates.filter { $0.collection == c }.map(\.id))
        }
        #expect(ids("personal life").isSuperset(of: of(.personal)))
        #expect(ids("meetings teams").isSuperset(of: of(.meetings)))
        let swimlanes = Set(StarterLibrary.all.filter { $0.type == .swimlane }.map(\.id))
        #expect(ids("swimlane").isSuperset(of: swimlanes) && swimlanes.count == 4)
    }

    /// My Starters: listed in their own section and their collection, found by search, and
    /// renamed, moved, deleted and restored from the picker.
    @Test func myStartersAreListedAndManaged() throws {
        let mine = MyStarters(folder: Self.folder())
        let g = gallery(mine: mine)
        let h = CanvasHarness(model: try #require(StarterLibrary.starter("swot")).document())
        let s = try mine.save(
            Starter.saved(
                from: h.canvas, in: h.store.model, name: "Shop SWOT", collection: .business, summary: "Our shop",
                aliases: ["corner shop"]))
        #expect(s.id == "shop-swot" && s.mine)
        #expect(g.starters(in: .mine).map(\.id) == ["shop-swot"])
        #expect(g.starters(in: .collection(.business)).last?.id == "shop-swot")
        #expect(g.starters(in: .all).count == KitInventory.checkedIn.listed + 1)
        #expect(StarterGallery.search("corner", in: g.starters(in: .all)).map(\.id) == ["shop-swot"])

        g.update(s) {
            $0.name = "Shop review"
            $0.collection = .planning
        }
        let renamed = try #require(MyStarters(folder: mine.folder).starter("shop-swot"))
        #expect(renamed.name == "Shop review" && renamed.collection == .planning, "kept on disk")
        #expect(g.starters(in: .collection(.planning)).contains { $0.id == "shop-swot" })

        g.delete(renamed)
        #expect(g.starters(in: .mine).isEmpty && g.notice == "Deleted “Shop review”" && g.deleted != nil)
        g.undoDelete()
        #expect(g.starters(in: .mine).map(\.name) == ["Shop review"] && g.selection == "shop-swot")
        #expect(g.deleted == nil && g.notice == nil)
    }

    /// Install through the picker: a preview first, refusals as a notice, and the installed
    /// starter selected in My Starters.
    @Test func installingFromThePicker() throws {
        let mine = MyStarters(folder: Self.folder())
        let g = gallery(mine: mine)
        #expect(g.preview(Data("nope".utf8), name: "plan.nexusstarter") == nil)
        #expect(g.notice == "“plan.nexusstarter” isn’t a starter file: it isn’t JSON.")
        var s = try #require(StarterLibrary.starter("trip"))
        s.id = "weekend"
        s.name = "Weekend away"
        let i = try #require(g.preview(StarterFile.data(s), name: "weekend.nexusstarter"))
        #expect(i.starters.map(\.id) == ["weekend"] && i.clashes.isEmpty)
        g.install(i, clash: .keepBoth)
        #expect(g.section == .mine && g.selection == "weekend" && g.notice == "Installed “Weekend away”")
        let again = try #require(g.preview(StarterFile.data(s), name: "weekend.nexusstarter"))
        #expect(again.clashes.map(\.id) == ["weekend"])
        g.install(again, clash: .keepBoth)
        #expect(mine.all.map(\.name) == ["Weekend away", "Weekend away 2"])
    }

    /// Create from a saved starter: the canvas as it was saved, under a fresh id.
    @Test func createFromASavedStarter() throws {
        let src = CanvasHarness(model: try #require(StarterLibrary.starter("project")).document())
        let s = Starter.saved(
            from: src.canvas, in: src.store.model, name: "Plan", collection: nil, summary: "", aliases: [])
        let h = CanvasHarness()
        h.controller.prefs = .isolated()
        let before = h.store.model.canvasOrder
        let id = try #require(h.controller.addCanvas(from: s))
        #expect(h.store.model.canvasOrder == before + [id] && h.controller.canvasID == id)
        var made = try #require(h.store.model.canvases[id])
        made.id = src.canvas.id
        #expect(made == src.canvas, "equal apart from its id")
    }
}
