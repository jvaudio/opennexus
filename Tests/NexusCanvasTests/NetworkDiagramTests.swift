import AppKit
import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange
@testable import NexusKeys
@testable import NexusScene

/// OPN-142: the network diagram, built with keys only. As the class, entity relationship and
/// state machine tests, this drives the canvas through the key handling the app's window uses
/// (`CanvasHarness`: real key events into the canvas view and its editor), which stands in for
/// an XCUITest (D749).
@MainActor
@Suite(.serialized) struct NetworkDiagramTests {
    static let type = DiagramType(rawValue: "networkDiagram")

    /// "text (kind)" for each device, in order.
    func devices(_ c: Canvas) -> [String] {
        let parents = c.parentMap()
        return c.subtree(c.root).filter { $0 != c.root }.map { id in
            "\(c.nodes[id]?.text ?? "") (\(DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue ?? "-"))"
        }
    }

    /// Each link, with its kind and how it is drawn.
    func links(_ c: Canvas) -> [String] {
        c.relationships.map { r in
            let ends = [r.from, r.to].map { $0.topic.flatMap { c.nodes[$0]?.text } ?? "-" }
            return "\(ends[0]) - \(ends[1]) [\(r.label)] \(r.kind ?? "-") \(r.line) \(r.dash) \(r.width)"
        }
    }

    func node(_ h: CanvasHarness, _ text: String) throws -> NodeID {
        try #require(h.canvas.nodes.first { $0.value.text == text }?.key, "no topic \(text)")
    }

    /// The type's answers, from its package.
    @Test func theTypeAnswersAsItsPackageSays() {
        let t = Self.type
        #expect(DiagramKit.failure(t) == nil)
        #expect(t.defaultStructure == .flowDown)
        #expect(t.displayName == "Network Diagram")
        #expect(DiagramDescriptor[t].rootText == "Network")
        #expect(defaultTopicText(type: t, depth: 1) == "Device" && defaultTopicText(type: t, depth: 2) == "Device")
        #expect(DiagramCatalog.isTechnical(t) && !DiagramCatalog.asksForNodeTypes(t) && DiagramCatalog.rootIsTitle(t))
        #expect(
            DiagramCatalog.nodeTypes(for: t).map(\.slug) == [
                "device", "router", "switch", "firewall", "lb", "host", "storage", "client", "mobile", "cloud",
            ])
        let kinds = DiagramDescriptor[t].kit?.edgeKinds ?? []
        #expect(kinds.map(\.id) == ["link", "trunk", "wireless", "vpn"])
        #expect(kinds.allSatisfy { $0.ends == ["none", "none"] }, "a link has no direction")
        #expect(DiagramDescriptor[t].relationships.router == nil, "links are straight, not routed (D778)")
        for request in ["convert into a network diagram", "turn this into a network topology"] {
            #expect(CanvasController.conversionTarget(request) == t, "“\(request)”")
        }
    }

    /// A device's kind is read from its name; every icon named is one the app draws.
    @Test func devicesAreKnownByTheirNames() throws {
        var e = CanvasEditor(Canvas(id: "c1", title: "N", type: Self.type))
        let names = [
            "Internet": "cloud", "Edge firewall": "firewall", "FW-1": "firewall", "Core switch": "switch",
            "SW-2": "switch", "VPN gateway": "router", "Branch router": "router", "Load balancer": "lb",
            "Mail server": "host", "NAS": "storage", "Laptop": "client", "Phone": "mobile", "Camera": "device",
        ]
        for (name, kind) in names {
            let id = try e.addChild(of: e.canvas.root, text: name)
            #expect(DiagramCatalog.effectiveType(id, in: e.canvas)?.rawValue == kind, "\(name)")
        }
        for info in DiagramCatalog.nodeTypes(for: Self.type) where info.id != "device" {
            let icon = try #require(info.icon, "\(info.id)")
            #expect(TechIcons.path(icon, in: CGRect(x: 0, y: 0, width: 24, height: 24)) != nil, "\(icon)")
        }
    }

    /// Tab, Return, `/` and Connect mode: an office's network, its links of every kind, a zone and
    /// a subnet.
    func build() -> CanvasHarness {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Office"), width: 1400, height: 1000)
        #expect(h.canvas.type == Self.type)
        h.controller.beginEditing(replacingWith: "")
        h.type("Office")
        h.press("return")

        // Tab on the title: a device. Tab on a device: its link's label, then the next device.
        h.press("tab")
        h.type("Internet")
        h.press("return")
        h.press("tab")
        #expect(h.controller.mode == .edit && h.controller.edit?.element != nil, "the link first")
        h.type("WAN 203.0.113.0/30")
        h.press("return")
        #expect(h.controller.mode == .edit && h.controller.edit?.element == nil, "then the name")
        h.type("Edge firewall")
        h.press("return")
        h.press("tab")
        h.press("return")
        h.type("Core switch")
        h.press("return")
        // A kind's name typed on a new link sets its kind.
        h.press("tab")
        h.type("trunk")
        h.press("return")
        h.type("Access switch")
        h.press("return")
        #expect(h.text(h.controller.selection.primary) == "Access switch")
        // Connect mode to a name nothing has: a new device, linked.
        h.press("shift+cmd+l")
        h.type("Laptop")
        h.press("return")
        h.type("wireless")
        h.press("return")
        h.press("esc")
        #expect(h.text(h.controller.selection.primary) == "Access switch")
        h.press("tab")
        h.press("return")
        h.type("File server")
        h.press("return")

        // The switch and the server, in a subnet: `/subnet`, then its title.
        h.press("shift+up")
        h.press("/")
        h.type("subnet")
        h.press("return")
        #expect(h.controller.mode == .edit && h.controller.edit?.element != nil, "the subnet's title")
        h.type("10.0.20.0/24")
        h.press("return")
        h.press("esc")
        // The firewall and the core switch, in a zone.
        h.press("up")
        h.press("shift+up")
        h.press("/")
        h.type("zone")
        h.press("return")
        h.type("Secure")
        h.press("return")
        h.press("esc")

        // Return: a device with no link, its kind given with `/`, linked with Connect mode.
        h.press("return")
        h.type("Branch")
        h.press("return")
        h.press("/")
        h.type("router")
        h.press("return")
        h.press("shift+cmd+l")
        h.type("edge firewall")
        h.press("return")
        h.type("vpn")
        h.press("return")
        h.press("esc")
        return h
    }

    @Test func buildsANetworkWithKeysOnly() throws {
        let h = build()
        let c = h.canvas
        #expect(c.nodes[c.root]?.text == "Office")
        #expect(
            Set(devices(c)) == [
                "Internet (cloud)", "Edge firewall (firewall)", "Core switch (switch)", "Access switch (switch)",
                "Laptop (client)", "File server (host)", "Branch (router)",
            ])
        #expect(c.nodes[c.root]?.children.count == 7, "every device is under the title, none under another")
        #expect(
            links(c) == [
                "Internet - Edge firewall [WAN 203.0.113.0/30] link straight solid 1.5",
                "Edge firewall - Core switch [] link straight solid 1.5",
                "Core switch - Access switch [] trunk straight solid 3.0",
                "Access switch - Laptop [] wireless straight dotted 1.5",
                "Access switch - File server [] link straight solid 1.5",
                "Branch - Edge firewall [] vpn straight dashed 1.5",
            ])
        #expect(c.relationships.allSatisfy { $0.ends == ["none", "none"] })
        let boundaries = c.boundaries.map { b in
            "\(b.meaning) \(b.title): \(b.nodes.compactMap { c.nodes[$0]?.text }.sorted())"
        }
        #expect(
            boundaries == [
                "subnet 10.0.20.0/24: [\"Access switch\", \"File server\"]",
                "zone Secure: [\"Core switch\", \"Edge firewall\"]",
            ])
        #expect(c.validate().isEmpty && c.zones.isEmpty)

        // Laid out from the Internet down, nothing on top of anything else.
        let scene = h.controller.scene
        #expect(scene.refusals.isEmpty)
        #expect(scene.relationships.count == 6 && scene.relationships.allSatisfy { $0.route == nil })
        let order = try ["Internet", "Edge firewall", "Core switch", "Access switch", "File server"].map {
            try #require(scene.nodes[try node(h, $0)]?.frame.rect)
        }
        for (a, b) in zip(order, order.dropFirst()) { #expect(a.maxY < b.minY) }
        let boxes = try c.subtree(c.root).map { try #require(scene.nodes[$0]?.frame.rect) }
        for (i, a) in boxes.enumerated() { for b in boxes.dropFirst(i + 1) { #expect(!a.intersects(b)) } }
        for b in scene.boundaries {
            for id in b.boundary.nodes {
                let device = try #require(scene.nodes[id]?.frame.rect)
                #expect(b.rect.contains(device), "\(b.boundary.title)")
            }
        }

        // The offscreen render, nothing selected.
        h.press("esc")
        h.press("shift+cmd+0")
        let rep = try #require(h.renderOffscreen(scale: 2))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let out =
            ProcessInfo.processInfo.environment["OPENNEXUS_NETWORK_RENDER"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory.appending(path: "opn-142-network-diagram.png")
        try png.write(to: out)
    }

    /// Undo takes back a subnet's title and then the subnet, as two steps; the free-standing Zone
    /// keeps its own command.
    @Test func aSubnetIsOneStepToUndo() throws {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Lab"), width: 1200, height: 800)
        h.press("tab")
        h.type("Router")
        h.press("return")
        #expect(h.controller.slashItems().filter { $0.slug == "zone" }.count == 1)
        h.press("/")
        h.type("subnet")
        h.press("return")
        h.type("Lab LAN")
        h.press("return")
        #expect(h.canvas.boundaries.map(\.title) == ["Lab LAN"] && h.canvas.boundaries.first?.meaning == "subnet")
        h.press("esc")
        h.undo.undo(h.store)
        #expect(h.canvas.boundaries.map(\.title) == [""])
        h.undo.undo(h.store)
        #expect(h.canvas.boundaries.isEmpty)

        // Elsewhere the slash menu is as it was.
        let state = CanvasHarness(model: .blank(type: DiagramType(rawValue: "stateDiagram"), title: "S"))
        let slugs = state.controller.slashItems().map(\.slug)
        #expect(!slugs.contains("subnet") && slugs.filter { $0 == "zone" }.count == 1)
    }

    /// Text that names no kind is the link's label; Connect mode doesn't offer the device it
    /// starts from; Reset Style keeps a link's kind.
    @Test func aLinksLabelAndKind() throws {
        let h = build()
        let id = try #require(h.canvas.relationships.first { $0.kind == "trunk" }?.id)
        func r() throws -> Relationship { try #require(h.canvas.relationships.first { $0.id == id }) }
        h.controller.beginEditingElement(.relationship(id))
        #expect(h.controller.protocolSuggestions == ["Link", "Trunk", "Wireless", "VPN tunnel"].map { Loc.t($0) })
        h.controller.commitEdit()
        h.controller.commitElementText(.relationship(id), "Gi1/0/1 · VLAN 20")
        #expect(try r().label == "Gi1/0/1 · VLAN 20" && r().kind == "trunk")
        h.controller.commitElementText(.relationship(id), "VPN tunnel")
        #expect(try r().label == "Gi1/0/1 · VLAN 20" && r().kind == "vpn" && r().dash == "dashed")
        h.controller.perform("Style") { $0.updateRelationship(id) { $0.dash = "dotted" } }
        h.controller.resetElementStyle(.relationship(id))
        #expect(try r().kind == "vpn" && r().dash == "dashed" && r().ends == ["none", "none"])

        let core = try node(h, "Core switch")
        h.controller.select(core)
        h.press("shift+cmd+l")
        #expect(h.controller.connect?.candidates.contains { $0.end == .topic(core) } == false)
        h.press("esc")
    }

    /// The built network exports to Mermaid, imports back as the same devices, links, subnet and
    /// zone, drawn the same, and exports again to the same text (D864).
    @Test func roundTripsThroughMermaid() throws {
        let h = build()
        let text = MermaidFormat.export(h.canvas)
        #expect(
            text == """
                ---
                title: Office
                ---
                flowchart TD
                    classDef openNexusNetwork stroke-width:1px
                    Internet((("Internet"))):::openNexus-cloud
                    subgraph Secure["Secure"]
                        EdgeFirewall{{"Edge firewall"}}:::openNexus-firewall
                        CoreSwitch[["Core switch"]]:::openNexus-switch
                    end
                    class Secure openNexus-zone
                    Branch(("Branch")):::openNexus-router
                    subgraph Group10020024["10.0.20.0/24"]
                        AccessSwitch[["Access switch"]]:::openNexus-switch
                        FileServer["File server"]:::openNexus-host
                    end
                    class Group10020024 openNexus-subnet
                    Laptop(["Laptop"]):::openNexus-client
                    Internet ---|"WAN 203.0.113.0/30"| EdgeFirewall
                    EdgeFirewall --- CoreSwitch
                    CoreSwitch === AccessSwitch
                    AccessSwitch -.- Laptop
                    AccessSwitch --- FileServer
                    Branch o-.-o EdgeFirewall

                """)
        let imported = try Interchange.importFile(name: "n.mmd", data: Data(text.utf8))
        let back = try #require(imported.canvases.first)
        #expect(back.type == Self.type && back.nodes[back.root]?.text == "Office")
        #expect(Set(devices(back)) == Set(devices(h.canvas)))
        #expect(links(back) == links(h.canvas))
        func boundaries(_ c: Canvas) -> Set<String> {
            Set(
                c.boundaries.map { b in
                    "\(b.meaning) \(b.title) \(b.nodes.compactMap { c.nodes[$0]?.text }.sorted())"
                })
        }
        #expect(boundaries(back) == boundaries(h.canvas))
        #expect(imported.report.notConverted == 0 && imported.report.approximations == 0)
        #expect(MermaidFormat.export(back) == text)
    }

    /// Copy as Mermaid on one network and paste on the title of another: its devices with their
    /// kinds, links, subnets and zones, and not its title, in one step (OPN-393).
    @Test func aCopiedNetworkPastes() throws {
        let from = build()
        let pasteboard = MemoryPasteboard()
        from.controller.pasteboard = pasteboard
        #expect(from.controller.perform(.copyMermaid))
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Branch"), width: 1200, height: 800)
        h.controller.pasteboard = pasteboard
        let title = h.text(h.canvas.root)
        h.controller.paste()
        #expect(Set(devices(h.canvas)) == Set(devices(from.canvas)))
        #expect(h.text(h.canvas.root) == title)
        #expect(joins(h.canvas) == joins(from.canvas) && !h.canvas.boundaries.isEmpty)
        #expect(h.canvas.validate().isEmpty)
        h.undo.undo(h.store)
        #expect(h.canvas.nodes.count == 1 && h.canvas.relationships.isEmpty && h.canvas.boundaries.isEmpty)
    }

    /// Copy and paste of several devices, under the title and where the empty-canvas menu opened: the
    /// links and boundaries among them come too (OPN-393).
    @Test func severalCopiedDevicesPaste() throws {
        let from = build()
        let pasteboard = MemoryPasteboard()
        from.controller.pasteboard = pasteboard
        let all = from.canvas.nodes[from.canvas.root]?.children ?? []
        from.controller.setSelection(Selection(primary: try #require(all.first), nodes: all))
        from.controller.copySelection()
        for atPoint in [false, true] {
            let h = CanvasHarness(model: .blank(type: Self.type, title: "Branch"), width: 1200, height: 800)
            h.controller.pasteboard = pasteboard
            if atPoint { h.controller.paste(at: CGPoint(x: 400, y: 300)) } else { h.controller.paste() }
            #expect(h.canvas.floating.count == (atPoint ? all.count : 0))
            #expect(joins(h.canvas) == joins(from.canvas) && h.canvas.validate().isEmpty)
            h.undo.undo(h.store)
            #expect(h.canvas.nodes.count == 1 && h.canvas.relationships.isEmpty)
        }
    }

    /// Text that isn't a diagram isn't lost: a file name, YAML and a header alone paste as they are,
    /// under the title and at the pointer (D883).
    @Test func textThatLooksLikeAHeaderPastes() throws {
        for (text, topics) in [
            ("StateDiagramReport.swift", ["StateDiagramReport.swift"]), ("ClassDiagramView", ["ClassDiagramView"]),
            ("sequenceDiagram.png", ["sequenceDiagram.png"]), ("erDiagram:\n  tables: 3", ["erDiagram:", "tables: 3"]),
            ("erDiagram", ["erDiagram"]), ("stateDiagram", ["stateDiagram"]),
        ] {
            for atPoint in [false, true] {
                let h = CanvasHarness(model: .blank(type: Self.type, title: "Branch"), width: 1200, height: 800)
                h.controller.pasteboard = MemoryPasteboard()
                h.controller.pasteboard.setString(text, forType: .string)
                if atPoint { h.controller.paste(at: CGPoint(x: 400, y: 300)) } else { h.controller.paste() }
                let added = h.canvas.nodes.filter { $0.key != h.canvas.root }.map(\.value.text)
                #expect(added.sorted() == topics.sorted(), "\(text)")
            }
        }
    }

    /// A pasted chain longer than a document is opened with comes whole, in trees that are not too deep where
    /// they land, joined as they were (OPN-459, D912).
    @Test func aLongChainPastesWhole() throws {
        // The topic it is pasted under is a step too (D914).
        let n = LongestChain.limit - 1
        let text = "flowchart TD\n" + (1..<n).map { "a\($0) --> a\($0 + 1)\n" }.joined()
        for atPoint in [false, true] {
            let h = CanvasHarness(model: .blank(type: .flowchart, title: "Branch"), width: 1200, height: 800)
            h.controller.pasteboard = MemoryPasteboard()
            h.controller.pasteboard.setString(text, forType: .string)
            if atPoint { h.controller.paste(at: CGPoint(x: 400, y: 300)) } else { h.controller.paste() }
            let c = h.canvas
            let steps = c.nodes.keys.filter { $0 != c.root }
            let parents = c.parentMap()
            #expect(steps.count == n)
            // Every connection there is: the chain's own and, pasted under a topic, the one to its first step.
            let joined = steps.filter { parents[$0] != nil }.count + c.relationships.count
            #expect(joined == (atPoint ? n - 1 : n))
            #expect(c.nodes[c.root]?.children.count == (atPoint ? 0 : 1))
            #expect(c.relationships.allSatisfy { $0.from != .topic(c.root) && $0.to != .topic(c.root) })
            let tallest = c.tops.map { c.height(of: $0) }.max() ?? 0
            #expect(tallest < Canvas.maxDepth)
            var opened = c
            let repairs = opened.repair()
            #expect(repairs.isEmpty)
        }
    }

    /// A paste that would make a chain over the limit is refused in the words an import has (D914), and
    /// changes nothing.
    @Test func aChainTooLongIsNotPasted() {
        let text = "flowchart TD\n" + (1...LongestChain.limit).map { "a\($0) --> a\($0 + 1)\n" }.joined()
        for atPoint in [false, true] {
            let h = CanvasHarness(model: .blank(type: .flowchart, title: "Branch"), width: 1200, height: 800)
            h.controller.pasteboard = MemoryPasteboard()
            h.controller.pasteboard.setString(text, forType: .string)
            let before = h.canvas
            if atPoint { h.controller.paste(at: CGPoint(x: 400, y: 300)) } else { h.controller.paste() }
            #expect(h.canvas == before)
            #expect(
                h.controller.toast?.text
                    == "Clipboard: it has a chain of more than \(LongestChain.limit) topics, each joined to the next")
        }
    }

    /// What a paste that would make a chain over the limit is answered with.
    static let tooLong = "Clipboard: it has a chain of more than \(LongestChain.limit) topics, each joined to the next"

    /// One line of text is measured as an outline is: refused at the end of a chain at the limit, and pasted where it
    /// makes no chain longer.
    @Test func aLinePastedOnAChainAtTheLimitIsRefused() throws {
        let h = CanvasHarness(model: .blank(type: .flowchart, title: "Branch"), width: 1200, height: 800)
        h.controller.pasteboard = MemoryPasteboard()
        // The topic the chain is pasted under is its first step.
        let n = LongestChain.limit - 1
        var chain = "flowchart TD\n"
        for i in 1..<n { chain += "a\(i) --> a\(i + 1)\n" }
        h.controller.pasteboard.setString(chain, forType: .string)
        h.controller.paste()
        #expect(h.canvas.nodes.count == LongestChain.limit)
        h.controller.pasteboard.setString("One more", forType: .string)
        let parents: [(String, Bool)] = [("a\(n)", true), ("a7", false), ("Central Topic", false)]
        for (name, isRefused) in parents {
            let parent = try #require(h.canvas.nodes.first { $0.value.text == name }?.key)
            h.controller.select(parent)
            let before = h.canvas
            h.controller.paste()
            if isRefused {
                #expect(h.canvas == before, "\(name)")
                #expect(h.controller.toast?.text == Self.tooLong)
            } else {
                let last = try #require(h.canvas.nodes[parent]?.children.last)
                let count: Int = before.nodes.count + 1
                #expect(h.canvas.nodes[last]?.text == "One more" && h.canvas.nodes.count == count)
            }
        }
    }

    /// A copied zone is measured too, by either way to paste one: a chain at the limit in it is pasted, and one
    /// over it, which a document can bring, isn't.
    @Test func aZoneWithAChainTooLongIsNotPasted() throws {
        for n in [LongestChain.limit, LongestChain.limit + 1] {
            var c = Canvas(id: "c1", title: "", rootText: "Map")
            var undo = UndoStack()
            let zone = c.edit("Zone", undo: &undo) { e -> String in
                var steps: [NodeID] = []
                for i in 1...n {
                    let y: Double = Double(i) * 80
                    steps.append(e.addFloating(at: CanvasPoint(x: 0, y: y), text: "z\(i)"))
                }
                for (a, b) in zip(steps, steps.dropFirst()) { e.connect(a, to: b) }
                return e.addZone(
                    title: "Steps", origin: CanvasPoint(x: -40, y: 0), width: 400, height: 400, members: steps)
            }
            let copied = CanonicalJSON.data(c.zoneFragment([zone]).json)
            for atPoint in [false, true] {
                let h = CanvasHarness(model: .blank(type: .flowchart, title: "Branch"), width: 1200, height: 800)
                h.controller.pasteboard = MemoryPasteboard()
                h.controller.pasteboard.setData(copied, forType: .nexusFragment)
                let before = h.canvas
                if atPoint { h.controller.paste(at: CGPoint(x: 400, y: 300)) } else { h.controller.paste() }
                if n > LongestChain.limit {
                    #expect(h.canvas == before && h.controller.selectedElement == nil)
                    #expect(h.controller.toast?.text == Self.tooLong)
                } else {
                    let pasted = try #require(h.canvas.zones.first)
                    #expect(pasted.members.count == n && h.canvas.relationships.count == n - 1)
                    #expect(h.controller.selectedElement == .zone(pasted.id))
                }
            }
        }
    }

    /// A map whose central topic is the first of `n` in a row: the others are under it, each joined to the next.
    static func chain(_ n: Int) throws -> Canvas {
        var c = Canvas(id: "c1", title: "Steps", rootText: "s1")
        var undo = UndoStack()
        try c.edit("Steps", undo: &undo) { e in
            var last: NodeID?
            for i in 2...n {
                let step = try e.addChild(of: e.canvas.root, text: "s\(i)")
                if let last { e.connect(last, to: step) }
                last = step
            }
        }
        return c
    }

    /// Paste Canvas measures the canvas on the clipboard whole, as an import does: one at the limit becomes a canvas,
    /// and one over it, which a document can bring, is refused and changes nothing.
    @Test func aCanvasWithAChainTooLongIsNotPasted() throws {
        for n in [LongestChain.limit, LongestChain.limit + 1] {
            let h = CanvasHarness(width: 1200, height: 800)
            h.controller.pasteboard = MemoryPasteboard()
            h.controller.pasteboard.setData(CanonicalJSON.data(try Self.chain(n).json), forType: .nexusCanvas)
            let before = h.store.model
            h.controller.pasteCanvas()
            if n > LongestChain.limit {
                #expect(h.store.model == before && h.controller.canvasID == "c1")
                #expect(h.controller.toast?.text == Self.tooLong)
            } else {
                #expect(h.store.model.canvasOrder.count == 2 && h.controller.canvasID != "c1")
                #expect(h.canvas.nodes.count == n)
            }
        }
    }

    /// An outline of two branches gets a root made up to hold them, which is no step of a chain. So one whose longer
    /// branch is at the limit is imported, and its copy is a canvas too, here and in another document.
    @Test func aCopiedCanvasWithAMadeUpRootIsPasted() throws {
        var text = "aside\n"
        for i in 0..<LongestChain.limit { text += String(repeating: "\t", count: i) + "s\(i)\n" }
        let made = try Interchange.importFile(name: "Steps.txt", data: Data(text.utf8))
        let c = made.canvases[0]
        // Through the document's own file, as it is when it's copied another day.
        let saved = try NexusPackage.read(files: NexusPackage.files(for: DocumentModel(canvases: [c])))
        let from = CanvasHarness(model: saved, width: 1200, height: 800)
        from.controller.pasteboard = MemoryPasteboard()
        from.controller.copyCanvas()
        let copied = try #require(from.controller.pasteboard.data(forType: .nexusCanvas))
        for h in [from, CanvasHarness(width: 1200, height: 800)] {
            h.controller.pasteboard = MemoryPasteboard()
            h.controller.pasteboard.setData(copied, forType: .nexusCanvas)
            h.controller.pasteCanvas()
            #expect(h.controller.toast?.text != Self.tooLong)
            #expect(h.store.model.canvasOrder.count == 2 && h.canvas.nodes.count == LongestChain.limit + 2)
        }
        // A step more is one too many, whoever says its root was made up.
        var longer = c
        let last = try #require(longer.nodes.first { $0.value.text == "s\(LongestChain.limit - 1)" }?.key)
        longer.nodes["more"] = Node(text: "more")
        longer.nodes[last]?.children = ["more"]
        #expect(throws: ImportError.self) { try LongestChain.check(longer, name: "Clipboard") }
    }

    /// Merge into this canvas measures a file's topics with what they are joined to here, the topic they go under
    /// among it. A file that makes a chain too long is named, nothing of any file is kept, and the sheet stays open.
    @Test func aFileThatMakesAChainTooLongIsNotMerged() throws {
        let short = Canvas(id: "c1", title: "Short", rootText: "Short")
        // This map's central topic is one step more.
        for n in [LongestChain.limit - 1, LongestChain.limit] {
            let h = CanvasHarness(width: 1200, height: 800)
            h.controller.openMerge()
            h.controller.mergeState?.intoThisCanvas = true
            let files: [(String, Canvas)] = [("Short.nexus", short), ("Steps.nexus", try Self.chain(n))]
            for (name, c) in files {
                let report = ImportReport(source: name, format: "OpenNexus")
                h.controller.addMergeSource(
                    name: name, Imported(canvases: [c], assets: ["\(name).png": Data([1])], report: report))
            }
            let before = h.store.model
            h.controller.applyMerge()
            if n == LongestChain.limit {
                #expect(h.store.model == before)
                #expect(h.controller.mergeState?.sources.map(\.name) == ["Short.nexus", "Steps.nexus"])
                let why: String = "it has a chain of more than \(LongestChain.limit) topics, each joined to the next"
                let toast: String = "Steps.nexus: \(why). Nothing was merged."
                #expect(h.controller.toast?.text == toast)
            } else {
                #expect(h.controller.mergeState == nil)
                let had: Int = before.canvases["c1"]!.nodes.count
                let count: Int = had + 1 + n
                #expect(h.canvas.nodes.count == count)
                #expect(h.store.model.assets.count == 2)
            }
        }
    }

    /// While a name is being edited the slash menu leaves out what wraps or sits beside a topic: it
    /// can't be made there (D883). In Select mode it is all there.
    @Test func boundariesAreNotOfferedWhileEditing() throws {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Office"), width: 1200, height: 800)
        let left: Set<String> = ["boundary", "summary", "callout", "zone", "subnet"]
        #expect(left.isSubset(of: h.controller.slashItems().map(\.slug)))
        h.press("tab")
        h.type("/")
        #expect(h.controller.slash?.inEditor == true)
        let offered = Set(h.controller.slashResults.map(\.slug))
        #expect(offered.isDisjoint(with: left) && offered.isSuperset(of: ["router", "math", "note"]))
        h.type("subnet")
        #expect(h.controller.slashResults.isEmpty)
        h.press("return")
        #expect(h.controller.edit?.text == "/subnet", "the text stays")
    }

    /// A relationship to the title isn't in the Mermaid text, and Copy says so.
    @Test func aRelationshipToTheTitleIsReported() throws {
        for type in ["architecture", "dfd", "threatModel", "networkDiagram"] {
            var c = Canvas(id: "c1", title: "Shop", type: DiagramType(rawValue: type), rootText: "Shop")
            var undo = UndoStack()
            try c.edit("Sample", undo: &undo) { e in
                let a = try e.addChild(of: e.canvas.root, text: "Web")
                let b = try e.addChild(of: e.canvas.root, text: "API")
                e.connect(a, to: b)
            }
            let h = CanvasHarness(model: DocumentModel(canvases: [c]))
            h.controller.pasteboard = MemoryPasteboard()
            h.controller.copyMermaid()
            #expect(h.controller.toast?.text == "Copied as Mermaid", "\(type)")
            h.controller.perform("Connect") { e in
                e.connect(e.canvas.nodes[e.canvas.root]!.children[0], to: e.canvas.root)
            }
            h.controller.copyMermaid()
            #expect(h.controller.toast?.text == "Copied as Mermaid · 1 item not carried over", "\(type)")
        }
    }

    /// Reset Style keeps what a boundary is: a subnet stays a subnet, a trust boundary its level
    /// (OPN-397).
    @Test func resetStyleKeepsABoundarysMeaning() throws {
        let h = build()
        let id = try #require(h.canvas.boundaries.first { $0.meaning == "subnet" }?.id)
        h.controller.updateBoundary(id) {
            $0.color = "#FF0000"
            $0.trust = "low"
        }
        h.controller.resetElementStyle(.boundary(id))
        let b = try #require(h.canvas.boundaries.first { $0.id == id })
        #expect(b.color == nil && b.meaning == "subnet" && b.trust == "low")
    }

    /// The links and boundaries of a network, by the names of what they join.
    func joins(_ c: Canvas) -> [String] {
        func name(_ e: RelationshipEnd) -> String {
            e.topic.flatMap { c.nodes[$0]?.text } ?? c.boundaries.first { $0.id == e.boundary }?.title ?? "∅"
        }
        return
            (c.relationships.map { "\(name($0.from)) - \(name($0.to)): \($0.label) (\($0.kind ?? "-"))" }
            + c.boundaries.map { b in
                "\(b.meaning) \(b.title) \(b.nodes.compactMap { c.nodes[$0]?.text }.sorted())"
            }).sorted()
    }

    /// draw.io gets the network as drawn: a cell a device, each link once with its label and look
    /// and no arrow, every subnet and zone behind its devices, and the title joined to nothing.
    @Test func exportsToDrawIO() throws {
        let h = build()
        let c = h.canvas
        let text = DrawIOFormat.export(c, frames: h.controller.drawioFrames())
        let doc = try XMLDocument(data: Data(text.utf8))
        func cells(_ path: String) throws -> [XMLElement] {
            try doc.nodes(forXPath: "//mxCell[\(path)]").compactMap { $0 as? XMLElement }
        }
        func value(_ e: XMLElement, _ name: String) -> String { e.attribute(forName: name)?.stringValue ?? "" }
        func name(_ id: String) -> String { c.nodes[NodeID(id)]?.text ?? id }

        let edges = try cells("@edge='1'")
        #expect(
            edges.map { "\(name(value($0, "source"))) - \(name(value($0, "target"))) [\(value($0, "value"))]" } == [
                "Internet - Edge firewall [WAN 203.0.113.0/30]", "Edge firewall - Core switch []",
                "Core switch - Access switch []", "Access switch - Laptop []", "Access switch - File server []",
                "Branch - Edge firewall []",
            ])
        let plain = "html=1;startArrow=none;endArrow=none;"
        #expect(
            edges.map { value($0, "style") } == [
                plain + "strokeWidth=1.5;", plain + "strokeWidth=1.5;", plain + "strokeWidth=3;",
                plain + "strokeWidth=1.5;dashed=1;dashPattern=1 3;", plain + "strokeWidth=1.5;",
                plain + "strokeWidth=1.5;dashed=1;",
            ])
        let title = try #require(try cells("@id='\(c.root.rawValue)'").first)
        #expect(value(title, "value") == "Office" && value(title, "style").hasPrefix("text;"))
        for id in c.nodes.keys { #expect(try cells("@id='\(id.rawValue)'").count == 1) }

        func box(_ id: String) throws -> CGRect {
            let g = try #require(try cells("@id='\(id)'").first?.elements(forName: "mxGeometry").first)
            func n(_ k: String) -> CGFloat { CGFloat(Double(value(g, k)) ?? .nan) }
            return CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
        }
        let order = try cells("@vertex='1'").map { value($0, "id") }
        for b in c.boundaries {
            let id = "boundary_\(b.id)"
            #expect(try cells("@id='\(id)' and @value='\(b.title)'").count == 1)
            let outline = try box(id)
            let place = try #require(order.firstIndex(of: id))
            for n in b.nodes {
                let device = try box(n.rawValue)
                #expect(outline.contains(device), "\(b.title) holds \(name(n.rawValue))")
                let front = try #require(order.firstIndex(of: n.rawValue))
                #expect(place < front, "drawn behind it")
            }
        }
        _ = try Interchange.importFile(name: "n.drawio", data: Data(text.utf8))
    }

    /// The network starters in draw.io (OPN-143): a cell a device, a line a link with its label,
    /// and a box a subnet or zone, all with their names; and read back, all of them again.
    @Test func startersExportToDrawIO() throws {
        let starters = StarterLibrary.templates.filter { $0.type == Self.type }
        #expect(starters.count >= 3)
        for s in starters {
            let h = CanvasHarness(model: s.document())
            let c = h.canvas
            let text = DrawIOFormat.export(c, frames: h.controller.drawioFrames())
            let doc = try XMLDocument(data: Data(text.utf8))
            func cells(_ path: String) throws -> [[String]] {
                try doc.nodes(forXPath: "//mxCell[\(path)]").compactMap { $0 as? XMLElement }.map { e in
                    ["id", "value", "source", "target"].map { e.attribute(forName: $0)?.stringValue ?? "" }
                }
            }
            let names = Dictionary(uniqueKeysWithValues: try cells("@vertex='1'").map { ($0[0], $0[1]) })
            for (id, n) in c.nodes { #expect(names[id.rawValue] == n.text, "\(s.id): \(n.text)") }
            for b in c.boundaries { #expect(names["boundary_\(b.id)"] == b.title, "\(s.id): \(b.title)") }
            #expect(names.count == c.nodes.count + c.boundaries.count, "\(s.id)")
            #expect(
                try cells("@edge='1'").map { Array($0[1...]) }
                    == c.relationships.map { [$0.label, $0.from.topic!.rawValue, $0.to.topic!.rawValue] }, "\(s.id)")
            // Read back, it is a graph: a topic for the title, each device and each box, and every
            // link, down the tree or beside it, with its label.
            let read = try Interchange.importFile(name: "n.drawio", data: Data(text.utf8))
            #expect(read.canvases.count == 1 && read.report.notConverted == 0, "\(s.id): \(read.report.text)")
            #expect(Self.graph(read.canvases[0]) == Self.graph(c, boxes: c.boundaries.map(\.title)), "\(s.id)")
        }
    }

    /// A canvas's topics, with `boxes` as topics too, and its links as ends and label, both sorted.
    /// A canvas read from draw.io has a root of its own, over the parts that aren't joined; its
    /// other branches are links.
    static func graph(_ c: Canvas, boxes: [String]? = nil) -> [[String]] {
        let parents = c.parentMap()
        func text(_ id: NodeID) -> String { c.nodes[id]?.text ?? "" }
        let ids = boxes == nil ? c.nodes.keys.filter { $0 != c.root } : Array(c.nodes.keys)
        let under = ids.compactMap { id in
            parents[id].flatMap { $0 == c.root ? nil : [text($0), text(id), c.nodes[id]?.edgeLabel ?? ""] }
        }
        let across = c.relationships.map { r in [r.from, r.to].map { $0.topic.map(text) ?? "?" } + [r.label] }
        return [(ids.map(text) + (boxes ?? [])).sorted()] + (under + across).sorted { $0.joined() < $1.joined() }
    }

    /// A subnet inside a zone: the zone's box is around the subnet's, and behind it. A link that
    /// ends on a subnet ends on its box, and a device under another is linked to it.
    @Test func nestedSubnetsNestInDrawIO() throws {
        var c = Canvas(id: "c1", title: "N", type: Self.type)
        var undo = UndoStack()
        var (subnet, zone) = ("", "")
        try c.edit("Setup", undo: &undo) { e in
            let web = try e.addChild(of: e.canvas.root, text: "Web server")
            let db = try e.addChild(of: e.canvas.root, text: "Data server")
            let edge = try e.addChild(of: e.canvas.root, text: "Router")
            _ = try e.addChild(of: edge, text: "Laptop")
            zone = try e.addBoundary(around: [web, db], title: "Zone")
            subnet = try e.addBoundary(around: [web, db], title: "Subnet")
            e.connect(.topic(edge), to: .boundary(subnet), label: "10.0.1.0/24")
        }
        let doc = try XMLDocument(data: Data(DrawIOFormat.export(c).utf8))
        func box(_ id: String) throws -> CGRect {
            let g = try #require(
                try doc.nodes(forXPath: "//mxCell[@id='boundary_\(id)']/mxGeometry").first as? XMLElement)
            func n(_ k: String) -> CGFloat {
                CGFloat(Double(g.attribute(forName: k)?.stringValue ?? "") ?? .nan)
            }
            return CGRect(x: n("x"), y: n("y"), width: n("width"), height: n("height"))
        }
        let outer = try box(zone)
        let inner = try box(subnet)
        #expect(outer.minX < inner.minX && outer.maxX > inner.maxX)
        #expect(outer.minY < inner.minY && outer.maxY > inner.maxY)
        let ids = try doc.nodes(forXPath: "//mxCell/@id").compactMap(\.stringValue)
        let behind = try #require(ids.firstIndex(of: "boundary_\(zone)"))
        let front = try #require(ids.firstIndex(of: "boundary_\(subnet)"))
        #expect(behind < front)
        #expect(
            try doc.nodes(forXPath: "//mxCell[@target='boundary_\(subnet)' and @value='10.0.1.0/24']").count == 1)
        let styles = try doc.nodes(forXPath: "//mxCell[@edge='1']/@style").compactMap(\.stringValue)
        #expect(styles.count == 2 && styles.first == "html=1;startArrow=none;endArrow=none;strokeWidth=1.5;")
    }
}
