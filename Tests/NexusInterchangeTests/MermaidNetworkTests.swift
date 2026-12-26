import Foundation
import Testing

@testable import NexusCore
@testable import NexusInterchange

/// OPN-202: a network diagram as a Mermaid flowchart, both ways (D864). See
/// `docs/plans/0.6-network-diagram.md`, "Mermaid". Every text here that is an export, and every
/// one imported but those said not to be Mermaid's, was run through the parsers of Mermaid 11.17.2
/// and 13.0.0, and so was every text of `anyNameAndLabelSurvives`, whose hash is pinned.
@Suite struct MermaidNetworkTests {
    static let type = DiagramType(rawValue: "networkDiagram")

    /// What a network says, independent of ids, layout and the order of its devices.
    struct Net: Equatable {
        var title: String
        /// "text (kind)"
        var devices: [String]
        /// "meaning title [devices]"
        var groups: [String]
        /// "from - to: label (kind)"
        var links: [String]

        init(_ c: Canvas) {
            let parents = c.parentMap()
            title = c.nodes[c.root]?.text ?? ""
            func text(_ id: NodeID) -> String { c.nodes[id]?.text ?? "∅" }
            let ids = c.subtree(c.root).filter { $0 != c.root }
            devices = ids.map { id in
                "\(text(id)) (\(DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue ?? "-"))"
            }.sorted()
            groups = c.boundaries.map { "\($0.meaning) \($0.title) \($0.nodes.map(text).sorted())" }.sorted()
            func end(_ e: RelationshipEnd) -> String {
                if let b = e.boundary { return "{\(c.boundaries.first { $0.id == b }?.title ?? "∅")}" }
                return e.topic.map(text) ?? "∅"
            }
            links =
                ids.compactMap { id in
                    guard let p = parents[id], p != c.root else { return nil }
                    return "\(text(p)) - \(text(id)): \(c.nodes[id]?.edgeLabel ?? "") (link)"
                } + c.relationships.map { "\(end($0.from)) - \(end($0.to)): \($0.label) (\($0.kind ?? "-"))" }
        }
    }

    func load(_ text: String) throws -> (canvas: Canvas, report: ImportReport) {
        let imported = try Interchange.importFile(name: "s.mmd", data: Data(text.utf8))
        return (try #require(imported.canvases.first), imported.report)
    }

    func blank() -> CanvasEditor {
        var e = CanvasEditor(Canvas(id: "c1", title: "", type: Self.type))
        e.update(e.canvas.root) { $0.text = "" }
        return e
    }

    /// `c` exports to `text`, which imports back as the same network, nothing reported, and
    /// exports again to the same text.
    func roundTrip(_ c: Canvas, _ text: String? = nil, _ location: SourceLocation = #_sourceLocation) throws {
        let out = MermaidFormat.export(c)
        if let text { #expect(out == text, sourceLocation: location) }
        let (back, report) = try load(out)
        #expect(back.type == Self.type, sourceLocation: location)
        var before = Net(c)
        // An untitled diagram takes the file's name.
        if before.title.isEmpty { before.title = "s" }
        #expect(Net(back) == before, "\(out)", sourceLocation: location)
        #expect(report.notConverted == 0 && report.approximations == 0, "\(report.lines)", sourceLocation: location)
        #expect(MermaidFormat.export(back).hasSuffix(out), "\(out)", sourceLocation: location)
    }

    // MARK: Export

    /// Every device kind has a shape and a class, every link kind a line. A subnet in a zone nests,
    /// ended on or not, and a subnet may be called what a device is.
    @Test func exportsEveryKind() throws {
        var e = blank()
        e.update(e.canvas.root) { $0.text = "Office: HQ" }
        var ids: [String: NodeID] = [:]
        for kind in [
            "cloud", "firewall", "router", "switch", "lb", "host", "storage", "client", "mobile", "device",
        ] {
            let id = try e.addChild(of: e.canvas.root, text: kind == "device" ? "10.0.0.1" : "My \(kind)")
            e.update(id) { $0.nodeType = NodeType(rawValue: kind) }
            ids[kind] = id
        }
        func link(_ a: RelationshipEnd, _ b: RelationshipEnd, _ label: String, _ kind: String) {
            let id = e.connect(a, to: b, label: label)
            e.updateRelationship(id) { $0.kind = kind }
        }
        let n = try ["cloud", "firewall", "router", "switch", "lb", "host", "storage", "client", "mobile", "device"]
            .map { try #require(ids[$0]) }
        let zone = try e.addBoundary(around: [n[4], n[5], n[6]], title: "DMZ")
        e.updateBoundary(zone) { $0.meaning = "zone" }
        let subnet = try e.addBoundary(around: [n[5], n[6]], title: "10.0.0.1")
        e.updateBoundary(subnet) { $0.meaning = "subnet" }
        _ = try e.addBoundary(around: [n[7]], title: "")
        link(.topic(n[0]), .topic(n[1]), "203.0.113.0/30", "link")
        link(.topic(n[1]), .topic(n[2]), "", "vpn")
        link(.topic(n[2]), .topic(n[3]), "Gi0/1", "trunk")
        link(.topic(n[3]), .topic(n[8]), "", "wireless")
        link(.topic(n[3]), .boundary(subnet), "eth0:1", "link")
        try roundTrip(
            e.canvas,
            """
            ---
            title: "Office: HQ"
            ---
            flowchart TD
                classDef openNexusNetwork stroke-width:1px
                MyCloud((("My cloud"))):::openNexus-cloud
                MyFirewall{{"My firewall"}}:::openNexus-firewall
                MyRouter(("My router")):::openNexus-router
                MySwitch[["My switch"]]:::openNexus-switch
                subgraph DMZ["DMZ"]
                    MyLb[/"My lb"\\]:::openNexus-lb
                    subgraph Group10001["10.0.0.1"]
                        MyHost["My host"]:::openNexus-host
                        MyStorage[("My storage")]:::openNexus-storage
                    end
                    class Group10001 openNexus-subnet
                end
                class DMZ openNexus-zone
                subgraph Group["#32;"]
                    MyClient(["My client"]):::openNexus-client
                end
                MyMobile>"My mobile"]:::openNexus-mobile
                Device10001("10.0.0.1"):::openNexus-device
                MyCloud ---|"203.0.113.0/30"| MyFirewall
                MyFirewall o-.-o MyRouter
                MyRouter ===|"Gi0/1"| MySwitch
                MySwitch -.- MyMobile
                MySwitch ---|"eth0:1"| Group10001

            """)
    }

    /// A kind the type has no shape for keeps its name in its class; a device under another is
    /// linked to it, and comes back beside it.
    @Test func otherKindsAndTreesSurvive() throws {
        var e = blank()
        let db = try e.addChild(of: e.canvas.root, text: "Orders")
        e.update(db) { $0.nodeType = "db" }
        let under = try e.addChild(of: db, text: "Reports")
        e.update(under) { $0.edgeLabel = "5432" }
        try roundTrip(
            e.canvas,
            """
            flowchart TD
                classDef openNexusNetwork stroke-width:1px
                Orders["Orders"]:::openNexus-db
                Reports("Reports"):::openNexus-device
                Orders ---|"5432"| Reports

            """)
    }

    /// Words Mermaid reads as its own, and the names a network is full of.
    @Test func namesMermaidReserves() throws {
        for word in [
            "end", "End", "subgraph", "graph", "default", "style", "class", "click", "linkStyle", "href", "call",
            "_self",
            "my direction", "10.0.0.0/24", "eth0:1", "Gi0/1", "fe80::1%eth0", "web-01.example.com", "[core]", "a \"b\"",
            "", "Büro", "本社", "x", "o", "---", "A --> B", "a|b", "a;b",
        ] {
            var e = blank()
            let a = try e.addChild(of: e.canvas.root, text: word)
            let b = try e.addChild(of: e.canvas.root, text: word)
            let c = try e.addBoundary(around: [b], title: word)
            e.updateBoundary(c) { $0.meaning = "subnet" }
            e.connect(a, to: b, label: word)
            e.connect(.topic(a), to: .boundary(c), label: word)
            for r in e.canvas.relationships { e.updateRelationship(r.id) { $0.kind = "trunk" } }
            try roundTrip(e.canvas)
        }
    }

    // MARK: Import

    static let sample = """
        flowchart LR
            classDef openNexusNetwork stroke-width:1px
        """

    /// A network edited by hand, in the other ways Mermaid writes nodes, lines and subgraphs.
    @Test func importsWhatMermaidWrites() throws {
        let (c, report) = try load(
            """
            \(Self.sample)
                %% a comment
                isp["Internet; #quot;WAN#quot;"] --- fw{{Edge firewall}} & web-1[Web server];
                fw-- 10.0.0.1 ---core
                fw -. guest .- ap@{ shape: circle, label: "Access point" }
                core == LAG 1 === sw
                core e1@-.- sw
                fw o-.-o |site to site| 10.9.0.1
                subgraph Servers
                    web-1
                    subgraph db [Data tier]
                        nas[(NAS)]
                    end
                end
                subgraph "Guest LAN"
                    ap
                end
                core --- db
                class db openNexus-subnet
                class core,sw openNexus-switch
            """)
        #expect(
            Net(c).devices == [
                "10.9.0.1 (device)", "Access point (device)", "Edge firewall (firewall)",
                "Internet; \"WAN\" (cloud)", "NAS (storage)", "Web server (host)", "core (switch)", "sw (switch)",
            ])
        #expect(
            Net(c).groups == [
                "group Guest LAN [\"Access point\"]", "group Servers [\"NAS\", \"Web server\"]",
                "subnet Data tier [\"NAS\"]",
            ])
        #expect(
            Net(c).links == [
                "Internet; \"WAN\" - Edge firewall:  (link)", "Internet; \"WAN\" - Web server:  (link)",
                "Edge firewall - core: 10.0.0.1 (link)", "Edge firewall - Access point: guest (wireless)",
                "core - sw: LAG 1 (trunk)", "core - sw:  (wireless)", "Edge firewall - 10.9.0.1: site to site (vpn)",
                "core - {Data tier}:  (link)",
            ])
        #expect(c.type == Self.type && c.validate().isEmpty)
        #expect(c.relationships.allSatisfy { $0.ends == ["none", "none"] && $0.line == "straight" })
        #expect(report.notConverted == 0 && report.approximations == 0, "\(report.lines)")
    }

    /// Arrows added to a network by hand: the links stay, without them, and the report says so.
    @Test func arrowsAreReported() throws {
        let (c, report) = try load("\(Self.sample)\n    A --> B\n    B <-->|x| C\n    C -.-> A\n    A --- C\n")
        #expect(Net(c).links == ["A - B:  (link)", "B - C: x (link)", "C - A:  (wireless)", "A - C:  (link)"])
        #expect(c.relationships.allSatisfy { $0.ends == ["none", "none"] })
        #expect(report.approximationLines == ["Arrows on a network’s links (the links are kept) ×3"])
        #expect(report.notConverted == 0)
    }

    /// What can't be kept is reported and makes no device: styling, clicks, hidden lines, an empty
    /// subgraph, and lines that aren't Mermaid's (the last two here).
    @Test func reportsWhatItLeavesOut() throws {
        let kept = """
            \(Self.sample)
                direction LR
                classDef red fill:#f00
                A:::red ~~~ B
                style A fill:#f00
                click A "https://example.com"
                subgraph nothing
                end
            """
        let (c, report) = try load(kept)
        #expect(Net(c).devices == ["A (device)", "B (device)"] && c.relationships.isEmpty && c.boundaries.isEmpty)
        #expect(
            report.lines == [
                "Mermaid styling and direction ×4", "Mermaid styling and click handlers ×2",
                "Subnets and zones with nothing in them",
            ])
        let (d, broken) = try load("\(Self.sample)\n    A --- B\n    C -> D\n    E[\"open --- F\n")
        #expect(Net(d).devices == ["A (device)", "B (device)"])
        #expect(broken.lines == ["Network diagram statement ×2"])
    }

    /// A statement that can't be read gives no device its kind, wherever in it the reading stopped.
    @Test(arguments: ["A:::openNexus-router &", "A:::openNexus-router --- B &", "A:::openNexus-router -> B"])
    func anUnreadStatementGivesNoKind(_ broken: String) throws {
        let (c, report) = try load("\(Self.sample)\n    \(broken); A[\"Plain\"]\n")
        #expect(Net(c).devices == ["Plain (device)"])
        #expect(report.lines == ["Network diagram statement"])
    }

    /// The other characters Mermaid takes in a name, and the ones that end it (OPN-397).
    @Test func importsHandWrittenNames() throws {
        let (c, report) = try load(
            """
            \(Self.sample)
                sw#1 --- A:x
                A'["Core"]:::openNexus-router ---|x| R&D & 50%!
                a+b*c --- web-1---why?
                C:\\x --- $5,00:::openNexus-host
                subgraph lan#1["LAN"]
                    sw#1
                end
                A' --- lan#1
                class A:x openNexus-switch
                class lan#1 openNexus-subnet
            """)
        #expect(
            Net(c).devices == [
                "$5,00 (host)", "50%! (device)", "A:x (switch)", "C:\\x (device)", "Core (router)", "R&D (device)",
                "a+b*c (device)", "sw#1 (switch)", "web-1 (device)", "why? (device)",
            ])
        #expect(Net(c).groups == ["subnet LAN [\"sw#1\"]"])
        #expect(
            Net(c).links == [
                "sw#1 - A:x:  (link)", "Core - R&D: x (link)", "Core - 50%!: x (link)", "a+b*c - web-1:  (link)",
                "web-1 - why?:  (link)", "C:\\x - $5,00:  (link)", "Core - {LAN}:  (link)",
            ])
        #expect(report.notConverted == 0 && report.approximations == 0, "\(report.lines)")
    }

    /// Text in quotes and backticks is Markdown, which Mermaid draws without them (OPN-397). Backticks
    /// a name has stay its own.
    @Test func markdownLabelsLoseTheirBackticks() throws {
        let (c, report) = try load(
            """
            \(Self.sample)
                subgraph s["`Lab`"]
                    A["`Core **switch**`"] ---|"`Gi0/1`"| B@{ shape: rect, label: "`Edge`" }
                end
                A -- "`up`" --- C["x`y"]
            """)
        #expect(Net(c).devices == ["Core **switch** (switch)", "Edge (device)", "x`y (device)"])
        #expect(Net(c).groups == ["group Lab [\"Core **switch**\", \"Edge\"]"])
        #expect(
            Net(c).links == ["Core **switch** - Edge: Gi0/1 (link)", "Core **switch** - x`y: up (link)"])
        #expect(report.notConverted == 0)
        var e = blank()
        _ = try e.addChild(of: e.canvas.root, text: "`ls`")
        try roundTrip(e.canvas)
    }

    /// A zone with nothing in it is in the text, by itself (OPN-397). A boundary here is around
    /// something, so importing the text reports it.
    @Test func emptyZonesAreWritten() throws {
        var e = blank()
        let a = try e.addChild(of: e.canvas.root, text: "Core")
        _ = try e.addBoundary(around: [a], title: "LAN")
        let zone = e.addZone(title: "DMZ", origin: CanvasPoint(x: 600, y: 0))
        e.addZone(title: "Guests", origin: CanvasPoint(x: 900, y: 0))
        let link = e.connect(.topic(a), to: .zone(zone), label: "later")
        e.updateRelationship(link) { $0.kind = "link" }
        let text = MermaidFormat.export(e.canvas)
        #expect(
            text == """
                flowchart TD
                    classDef openNexusNetwork stroke-width:1px
                    subgraph LAN["LAN"]
                        Core("Core"):::openNexus-device
                    end
                    subgraph DMZ["DMZ"]
                    end
                    subgraph Guests["Guests"]
                    end
                    Core ---|"later"| DMZ

                """)
        let (back, report) = try load(text)
        #expect(Net(back).devices == ["Core (device)"] && Net(back).groups == ["group LAN [\"Core\"]"])
        #expect(report.lines == ["Subnets and zones with nothing in them ×2", "Relationship to a missing topic"])
    }

    // MARK: Telling a network from a flowchart

    /// Only our mark makes a flowchart a network: not lines without arrows, subgraphs, or the
    /// mark's name in a label. A flowchart type's own export stays a flowchart too.
    @Test func ordinaryFlowchartsStayFlowcharts() throws {
        for text in [
            "flowchart TD\n    A[Router] --- B[Switch]\n    subgraph LAN\n        B\n    end\n",
            "graph LR\n    A[\"classDef openNexusNetwork\"] === B\n    classDef red fill:#f00\n",
            "flowchart TD\n    classDef openNexusNetworks fill:#f00\n    A --> B\n",
        ] {
            #expect(try load(text).canvas.type == .flowchart, "\(text)")
            let (pasted, _) = try #require(Interchange.parsePasted(text))
            #expect(pasted.type == .flowchart, "\(text)")
        }
        let c = Canvas(id: "c1", title: "F", type: .flowchart, rootText: "Start")
        #expect(try load(MermaidFormat.export(c)).canvas.type == .flowchart)
    }

    /// Pasted text is known for Mermaid with a title before it, as our exports have, and a
    /// network pastes as one. Markdown with front matter is still Markdown.
    @Test func pastedNetworksAreNetworks() throws {
        var e = blank()
        e.update(e.canvas.root) { $0.text = "Office" }
        let a = try e.addChild(of: e.canvas.root, text: "Edge firewall")
        let b = try e.addChild(of: e.canvas.root, text: "Core switch")
        e.connect(a, to: b)
        let text = MermaidFormat.export(e.canvas)
        #expect(text.hasPrefix("---\ntitle: Office\n---\nflowchart TD\n"))
        #expect(Interchange.sniff(text: text) == .mermaid)
        let (pasted, report) = try #require(Interchange.parsePasted(text))
        #expect(pasted.type == Self.type && pasted.synthesizedRoot, "its title isn't a device")
        #expect(pasted.root.children.map(\.text) == ["Edge firewall", "Core switch"] && pasted.links.count == 1)
        #expect(report.notConverted == 0)
        for markdown in ["---\ntitle: Graphs\n---\n# Graphs\n\nText", "---\na: b\n---\ngraph theory is old\n\n- one\n"]
        {
            #expect(Interchange.sniff(text: markdown) == .markdown, "\(markdown)")
        }
    }

    // MARK: Any name

    /// The names every flavour is tried with, and a network's.
    static let names =
        MermaidNamesTests.awkwardNames + [
            "10.0.0.0/24", "192.168.1.1", "2001:db8::/32", "fe80::1%eth0", "eth0:1", "Gi0/1", "Gi1/0/1.20", "Te1/1/4",
            "VLAN 20 (voice)", "web-01.example.com", "sw-core-1", "AS65001", "[core]", "a/b", "tcp/443; udp/53",
            "graph", "subgraph", "flowchart", "Default", "linkStyle", "interpolate", "end", "END", "A---B", "o--o",
            "x-.-x", "A@{ shape: circle }", ":::openNexus-router", "classDef openNexusNetwork", "((", "))", "[/x\\]",
            "Device", "Device2", "Group2", "~~~",
        ]

    /// Fifty networks of six devices each, of any kind, with links of every kind, a subnet in a zone
    /// and labels as awkward: each comes back the same with nothing reported.
    @Test func anyNameAndLabelSurvives() throws {
        var rng = MermaidNamesTests.Seeded(state: 142)
        let kinds = DiagramCatalog.nodeTypes(for: Self.type).map(\.id) + ["db", "end"]
        var texts: [String] = []
        for _ in 0..<50 {
            var e = blank()
            var ids: [NodeID] = []
            for _ in 0..<6 {
                let id = try e.addChild(of: e.canvas.root, text: rng.pick(Self.names))
                let kind = rng.pick(kinds)
                e.update(id) { $0.nodeType = kind }
                ids.append(id)
            }
            for (held, meaning) in [([ids[2], ids[3], ids[5]], "zone"), ([ids[3], ids[5]], "subnet")] {
                let b = try e.addBoundary(around: held, title: rng.pick(Self.names))
                e.updateBoundary(b) { $0.meaning = meaning }
            }
            for _ in 0..<5 {
                let from = RelationshipEnd.topic(rng.pick(ids))
                let to =
                    rng.next() % 4 == 0
                    ? RelationshipEnd.boundary(e.canvas.boundaries[1].id) : .topic(rng.pick(ids))
                let id = e.connect(from, to: to, label: rng.pick(Self.names))
                let kind = rng.pick(["link", "trunk", "wireless", "vpn"])
                e.updateRelationship(id) { $0.kind = kind }
            }
            texts.append(MermaidFormat.export(e.canvas))
            try roundTrip(e.canvas)
        }
        // The texts are the ones Mermaid's parsers accepted. When the export changes on purpose, run
        // the new ones through them as the plan says, then change the hash.
        #expect(MermaidNamesTests.hash(texts.joined()) == "83fc390cc7397676")
    }
}
