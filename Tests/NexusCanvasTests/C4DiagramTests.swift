import AppKit
import Foundation
import NexusTheme
import Testing

@testable import NexusCanvas
@testable import NexusCore
@testable import NexusInterchange
@testable import NexusKeys
@testable import NexusScene

/// OPN-141: a C4 context and a container diagram, built with keys only. As the other kit types'
/// tests, this drives the canvas through the key handling the app's window uses (`CanvasHarness`:
/// real key events into the canvas view and its editor), which stands in for an XCUITest (D749).
@MainActor
@Suite(.serialized) struct C4DiagramTests {
    static let type = DiagramType(rawValue: "c4Diagram")

    /// "text (kind)" for each element, in order, its lines joined with "|".
    func elements(_ c: Canvas) -> [String] {
        let parents = c.parentMap()
        return c.subtree(c.root).filter { $0 != c.root }.map { id in
            let text = (c.nodes[id]?.text ?? "").replacingOccurrences(of: "\n", with: "|")
            return "\(text) (\(DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue ?? "-"))"
        }
    }

    func name(_ c: Canvas, _ id: NodeID?) -> String {
        id.flatMap { c.nodes[$0]?.text.components(separatedBy: "\n").first } ?? "-"
    }

    /// Each relationship, with its kind and how it is drawn.
    func relationships(_ c: Canvas) -> [String] {
        c.relationships.map { r in
            "\(name(c, r.from.topic)) → \(name(c, r.to.topic)): \(r.label) (\(r.kind ?? "-") \(r.line) \(r.ends))"
        }
    }

    func boundaries(_ c: Canvas) -> [String] {
        c.boundaries.map { b in "\(b.meaning) \(b.title): \(b.nodes.map { name(c, $0) }.sorted())" }
    }

    /// The type's answers, from its package.
    @Test func theTypeAnswersAsItsPackageSays() {
        let t = Self.type
        #expect(DiagramKit.failure(t) == nil)
        #expect(t.defaultStructure == .flowDown)
        #expect(t.displayName == "C4 Diagram")
        #expect(DiagramDescriptor[t].rootText == "Software system")
        #expect(defaultTopicText(type: t, depth: 1) == "System" && defaultTopicText(type: t, depth: 2) == "System")
        #expect(DiagramCatalog.isTechnical(t) && !DiagramCatalog.asksForNodeTypes(t) && DiagramCatalog.rootIsTitle(t))
        #expect(
            DiagramCatalog.nodeTypes(for: t).map(\.slug) == [
                "person", "external-person", "system", "external-system", "container", "db", "queue",
                "external-container", "component", "external-component",
            ])
        let kinds = DiagramDescriptor[t].kit?.edgeKinds ?? []
        #expect(kinds.map(\.id) == ["relationship", "twoWay"])
        #expect(
            DiagramDescriptor[t].relationships.router == "ranks" && DiagramDescriptor[t].relationships.feedback == nil)
        for request in ["convert into a C4 diagram", "turn this into a c4 model"] {
            #expect(CanvasController.conversionTarget(request) == t, "“\(request)”")
        }
        // Every kind has a word in Mermaid, and every icon named is one the app draws.
        #expect(Set(DiagramCatalog.nodeTypes(for: t).map(\.id)) == Set(MermaidC4.elements.map(\.kind)))
        for icon in DiagramCatalog.nodeTypes(for: t).compactMap(\.icon) {
            #expect(TechIcons.path(icon, in: CGRect(x: 0, y: 0, width: 24, height: 24)) != nil, "\(icon)")
        }
    }

    /// An element's kind is read from the last word of its name, not from its description; a
    /// technology under the name makes it a container.
    @Test func elementsAreKnownByTheirNames() throws {
        var e = CanvasEditor(Canvas(id: "c1", title: "C", type: Self.type))
        let texts = [
            "Customer": "person", "Bank customer\nHas an account": "person", "Support staff": "person",
            "Customer portal": "system", "User service": "system", "Internet Banking": "system", "": "system",
            "Banking\nLets customers pay": "system", "Banking\nReads the database": "system",
            "Accounts database": "db", "Orders DB\n[PostgreSQL]": "db", "Payment queue\n[SQS]": "queue",
            "Web app\n[React]": "container", "Web app\nRuns [React]": "system", "API\n[Go]\nServes it": "container",
        ]
        for (text, kind) in texts {
            let id = try e.addChild(of: e.canvas.root, text: text)
            #expect(DiagramCatalog.effectiveType(id, in: e.canvas)?.rawValue == kind, "\(text)")
        }
        #expect(DiagramCatalog.effectiveType(e.canvas.root, in: e.canvas) == nil, "the title is no element")
    }

    /// People and systems: a person, a system in an enterprise and an external one, each said with
    /// keys, with relationships that have a label and a technology.
    func buildContext() -> CanvasHarness {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Banking"), width: 1400, height: 1000)
        h.controller.beginEditing(replacingWith: "")
        h.type("Banking context")
        h.press("return")

        // Tab on the title: an element. Its description is the line under its name.
        h.press("tab")
        h.type("Customer")
        h.press("shift+return")
        h.type("Has an account")
        h.press("return")
        // Tab on an element: its relationship's label, then the next element.
        h.press("tab")
        #expect(h.controller.mode == .edit && h.controller.edit?.element != nil, "the relationship first")
        h.type("Uses")
        h.press("return")
        #expect(h.controller.mode == .edit && h.controller.edit?.element == nil, "then the name")
        h.type("Internet Banking")
        h.press("return")
        // `/enterprise`: a boundary round it, its title open.
        h.press("/")
        h.type("enterprise")
        h.press("return")
        #expect(h.controller.mode == .edit && h.controller.edit?.element != nil, "the boundary's title")
        h.type("Big Bank")
        h.press("return")
        h.press("esc")
        h.press("tab")
        h.type("Sends mail with [SMTP]")
        h.press("return")
        h.type("Mail")
        h.press("return")
        h.press("/")
        h.type("external-system")
        h.press("return")
        // Connect mode: back to an element there is.
        h.press("shift+cmd+l")
        h.type("customer")
        h.press("return")
        h.type("Sends mail to")
        h.press("return")
        h.press("esc")
        return h
    }

    /// A person, containers with their technologies and a database in a system boundary, and an
    /// external system.
    func buildContainers() -> CanvasHarness {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "Banking"), width: 1400, height: 1200)
        h.controller.beginEditing(replacingWith: "")
        h.type("Banking containers")
        h.press("return")
        h.press("tab")
        h.type("Customer")
        h.press("return")
        h.press("tab")
        h.type("Uses [HTTPS]")
        h.press("return")
        h.type("Web app")
        h.press("shift+return")
        h.type("[React]")
        h.press("return")
        h.press("tab")
        h.type("Calls [JSON/HTTPS]")
        h.press("return")
        h.type("API")
        h.press("return")
        h.press("/")
        h.type("container")
        h.press("return")
        h.press("tab")
        h.type("Reads and writes [SQL]")
        h.press("return")
        h.type("Accounts database")
        h.press("return")
        // The database, the API and the web app, in a system boundary.
        h.press("shift+up")
        h.press("shift+up")
        h.press("/")
        h.type("system-boundary")
        h.press("return")
        h.type("Internet Banking")
        h.press("return")
        h.press("esc")
        // Return: an element with no relationship, then one each way, its kind typed.
        h.press("return")
        h.type("Mail")
        h.press("return")
        h.press("/")
        h.type("external-system")
        h.press("return")
        h.press("shift+cmd+l")
        h.type("API")
        h.press("return")
        h.type("two-way relationship")
        h.press("return")
        h.press("esc")
        return h
    }

    /// Laid out with nothing on top of anything else, every line routed round the elements, every
    /// boundary round its own.
    func checkDrawn(_ h: CanvasHarness) throws {
        let c = h.canvas
        let scene = h.controller.scene
        #expect(c.validate().isEmpty && scene.refusals.isEmpty)
        #expect(scene.relationships.count == c.relationships.count)
        #expect(scene.relationships.allSatisfy { $0.route != nil }, "routed (D778)")
        let boxes = try c.subtree(c.root).map { try #require(scene.nodes[$0]?.frame.rect) }
        for (i, a) in boxes.enumerated() { for b in boxes.dropFirst(i + 1) { #expect(!a.intersects(b)) } }
        #expect(scene.boundaries.count == c.boundaries.count)
        for b in scene.boundaries {
            #expect(b.boundary.drawnDash == "dashed")
            for id in b.boundary.nodes {
                let element = try #require(scene.nodes[id]?.frame.rect)
                #expect(b.rect.contains(element), "\(b.boundary.title)")
            }
        }
    }

    /// The offscreen render, nothing selected.
    func render(_ h: CanvasHarness, _ name: String) throws {
        h.press("esc")
        h.press("shift+cmd+0")
        let rep = try #require(h.renderOffscreen(scale: 2))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let folder =
            ProcessInfo.processInfo.environment["OPENNEXUS_C4_RENDERS"].map(URL.init(fileURLWithPath:))
            ?? FileManager.default.temporaryDirectory
        try png.write(to: folder.appending(path: "opn-141-c4-\(name).png"))
    }

    @Test func buildsAContextDiagramWithKeysOnly() throws {
        let h = buildContext()
        let c = h.canvas
        #expect(c.nodes[c.root]?.text == "Banking context")
        #expect(
            elements(c) == [
                "Customer|Has an account (person)", "Internet Banking (system)", "Mail (externalSystem)",
            ])
        #expect(c.nodes[c.root]?.children.count == 3, "every element is under the title, none under another")
        let one = "(relationship elbow [\"none\", \"filled-arrow\"])"
        #expect(
            relationships(c) == [
                "Customer → Internet Banking: Uses \(one)", "Internet Banking → Mail: Sends mail with [SMTP] \(one)",
                "Mail → Customer: Sends mail to \(one)",
            ])
        #expect(boundaries(c) == ["enterprise Big Bank: [\"Internet Banking\"]"])
        try checkDrawn(h)
        try render(h, "context")
    }

    @Test func buildsAContainerDiagramWithKeysOnly() throws {
        let h = buildContainers()
        let c = h.canvas
        #expect(
            Set(elements(c)) == [
                "Customer (person)", "Web app|[React] (container)", "API (container)", "Accounts database (db)",
                "Mail (externalSystem)",
            ])
        #expect(c.nodes[c.root]?.children.count == 5)
        let one = "(relationship elbow [\"none\", \"filled-arrow\"])"
        #expect(
            relationships(c) == [
                "Customer → Web app: Uses [HTTPS] \(one)", "Web app → API: Calls [JSON/HTTPS] \(one)",
                "API → Accounts database: Reads and writes [SQL] \(one)",
                "Mail → API:  (twoWay elbow [\"filled-arrow\", \"filled-arrow\"])",
            ])
        #expect(boundaries(c) == ["system Internet Banking: [\"API\", \"Accounts database\", \"Web app\"]"])
        try checkDrawn(h)
        try render(h, "containers")
    }

    /// Both diagrams export to Mermaid, import back as the same elements, relationships and
    /// boundaries, drawn the same, and export again to the same text (D747).
    @Test func roundTripsThroughMermaid() throws {
        let texts = [
            """
            C4Context
                title Banking context
                Person(Customer, "Customer", "Has an account")
                Enterprise_Boundary(BigBank, "Big Bank") {
                    System(InternetBanking, "Internet Banking")
                }
                System_Ext(Mail, "Mail")
                Rel(Customer, InternetBanking, "Uses")
                Rel(InternetBanking, Mail, "Sends mail with", "SMTP")
                Rel(Mail, Customer, "Sends mail to")

            """,
            """
            C4Container
                title Banking containers
                Person(Customer, "Customer")
                System_Boundary(InternetBanking, "Internet Banking") {
                    Container(WebApp, "Web app", "React")
                    Container(API, "API")
                    ContainerDb(AccountsDatabase, "Accounts database")
                }
                System_Ext(Mail, "Mail")
                Rel(Customer, WebApp, "Uses", "HTTPS")
                Rel(WebApp, API, "Calls", "JSON/HTTPS")
                Rel(API, AccountsDatabase, "Reads and writes", "SQL")
                BiRel(Mail, API, "#32;")

            """,
        ]
        for (h, text) in zip([buildContext(), buildContainers()], texts) {
            #expect(MermaidFormat.export(h.canvas) == text)
            let imported = try Interchange.importFile(name: "c.mmd", data: Data(text.utf8))
            let back = try #require(imported.canvases.first)
            #expect(back.type == Self.type && back.nodes[back.root]?.text == h.text(h.canvas.root))
            #expect(Set(elements(back)) == Set(elements(h.canvas)))
            #expect(relationships(back) == relationships(h.canvas))
            #expect(boundaries(back) == boundaries(h.canvas))
            #expect(imported.report.notConverted == 0 && imported.report.approximations == 0)
            #expect(MermaidFormat.export(back) == text)
        }
    }

    /// The slash menu has the three boundaries beside the plain one, and the format panel offers
    /// the same three as meanings; elsewhere both are as they were.
    @Test func itsBoundariesAreOffered() throws {
        let h = CanvasHarness(model: .blank(type: Self.type, title: "C"))
        let slugs = h.controller.slashItems().map(\.slug)
        for slug in ["enterprise-boundary", "system-boundary", "container-boundary", "boundary", "zone"] {
            #expect(slugs.count { $0 == slug } == 1, "\(slug)")
        }
        #expect(slugs.count == Set(slugs).count)
        #expect(
            BoundarySection.meanings(h.controller.diagramChrome).map(\.0) == [
                "group", "enterprise", "system", "container",
            ])
        let usual = ["group", "zone", "region", "vpc", "subnet", "trust"]
        for type: DiagramType in [.architecture, DiagramType(rawValue: "networkDiagram"), .mindmap] {
            #expect(BoundarySection.meanings(DiagramChrome.of(type)).map(\.0) == usual, "\(type.rawValue)")
            let other = CanvasHarness(model: .blank(type: type, title: "O"))
            #expect(!other.controller.slashItems().contains { $0.slug == "system-boundary" })
        }
    }
}
