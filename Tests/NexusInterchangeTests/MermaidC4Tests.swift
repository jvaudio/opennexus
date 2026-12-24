import Foundation
import Testing

@testable import NexusCore
@testable import NexusInterchange

/// OPN-199: a C4 diagram as Mermaid's `C4Context`, `C4Container` or `C4Component`, both ways
/// (D747). See `docs/plans/0.6-c4-diagram.md`, "Mermaid". Every text here that is an export, and
/// every one imported but those said not to be Mermaid's, was run through the parsers of Mermaid
/// 11.17.2 and 13.0.0, and so was every text of `anyNameAndTextSurvives`, whose hash is pinned.
@Suite struct MermaidC4Tests {
    static let type = DiagramType(rawValue: "c4Diagram")

    /// What a C4 diagram says, independent of ids, layout and the order of its elements.
    struct Model: Equatable {
        var title: String
        /// "text (kind)"
        var elements: [String]
        /// "meaning title [elements]"
        var boundaries: [String]
        /// "from → to: label (kind)"
        var relationships: [String]

        init(_ c: Canvas) {
            let parents = c.parentMap()
            title = c.nodes[c.root]?.text ?? ""
            func text(_ id: NodeID) -> String { c.nodes[id]?.text ?? "∅" }
            let ids = c.subtree(c.root).filter { $0 != c.root }
            elements = ids.map { id in
                "\(text(id)) (\(DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue ?? "-"))"
            }.sorted()
            boundaries = c.boundaries.map { "\($0.meaning) \($0.title) \($0.nodes.map(text).sorted())" }.sorted()
            func end(_ e: RelationshipEnd) -> String {
                if let b = e.boundary { return "{\(c.boundaries.first { $0.id == b }?.title ?? "∅")}" }
                return e.topic.map(text) ?? "∅"
            }
            relationships =
                ids.compactMap { id in
                    guard let p = parents[id], p != c.root else { return nil }
                    return "\(text(p)) → \(text(id)): \(c.nodes[id]?.edgeLabel ?? "") (relationship)"
                } + c.relationships.map { "\(end($0.from)) → \(end($0.to)): \($0.label) (\($0.kind ?? "-"))" }
        }
    }

    func load(_ text: String) throws -> (canvas: Canvas, report: ImportReport) {
        let imported = try Interchange.importFile(name: "s.mmd", data: Data(text.utf8))
        return (try #require(imported.canvases.first), imported.report)
    }

    func blank(_ title: String = "") -> CanvasEditor {
        var e = CanvasEditor(Canvas(id: "c1", title: "", type: Self.type))
        e.update(e.canvas.root) { $0.text = title }
        return e
    }

    func add(_ e: inout CanvasEditor, _ text: String, _ kind: NodeType) throws -> NodeID {
        let id = try e.addChild(of: e.canvas.root, text: text)
        e.update(id) { $0.nodeType = kind }
        return id
    }

    func bound(_ e: inout CanvasEditor, _ ids: [NodeID], _ title: String, _ meaning: String) throws -> String {
        let id = try e.addBoundary(around: ids, title: title)
        e.updateBoundary(id) { $0.meaning = meaning }
        return id
    }

    func relate(
        _ e: inout CanvasEditor, _ a: RelationshipEnd, _ b: RelationshipEnd, _ label: String,
        _ kind: String = "relationship"
    ) {
        let id = e.connect(a, to: b, label: label)
        e.updateRelationship(id) {
            $0.kind = kind
            $0.ends = [kind == "twoWay" ? "filled-arrow" : "none", "filled-arrow"]
        }
    }

    /// `c` exports to `text`, which imports back as the same diagram, nothing reported, and
    /// exports again to the same text.
    func roundTrip(_ c: Canvas, _ text: String? = nil, _ location: SourceLocation = #_sourceLocation) throws {
        let out = MermaidFormat.export(c)
        if let text { #expect(out == text, sourceLocation: location) }
        let (back, report) = try load(out)
        #expect(back.type == Self.type, sourceLocation: location)
        var before = Model(c)
        // An untitled diagram takes the file's name.
        if before.title.isEmpty { before.title = "s" }
        #expect(Model(back) == before, "\(out)", sourceLocation: location)
        #expect(report.notConverted == 0 && report.approximations == 0, "\(report.lines)", sourceLocation: location)
        var again = CanvasEditor(back)
        if Model(c).title.isEmpty { again.update(back.root) { $0.text = "" } }
        #expect(MermaidFormat.export(again.canvas) == out, "\(out)", sourceLocation: location)
    }

    // MARK: Export

    /// People and systems: a context diagram, with a description each and a relationship's
    /// technology in its label.
    @Test func exportsAContextDiagram() throws {
        var e = blank("Internet banking: #1")
        let customer = try add(&e, "Customer\nHas an account, and a card", "person")
        let clerk = try add(&e, "Clerk", "externalPerson")
        let bank = try add(&e, "Banking\nShows accounts\nMakes payments", "system")
        let mail = try add(&e, "Mail\n[SaaS]", "externalSystem")
        _ = try bound(&e, [clerk, bank], "Big Bank", "enterprise")
        relate(&e, .topic(customer), .topic(bank), "Uses")
        relate(&e, .topic(bank), .topic(mail), "Sends mail with [SMTP]")
        relate(&e, .topic(clerk), .topic(bank), "", "twoWay")
        try roundTrip(
            e.canvas,
            """
            C4Context
                title Internet banking#58; #35;1
                Person(Customer, "Customer", "Has an account, and a card")
                Enterprise_Boundary(BigBank, "Big Bank") {
                    Person_Ext(Clerk, "Clerk")
                    System(Banking, "Banking", "Shows accounts<br/>Makes payments")
                }
                System_Ext(Mail, "Mail", "[SaaS]")
                Rel(Customer, Banking, "Uses")
                Rel(Banking, Mail, "Sends mail with", "SMTP")
                BiRel(Clerk, Banking, "#32;")

            """)
    }

    /// Containers and components, whose technology is a line of its own; boundaries of every kind,
    /// nested; and the header each level has.
    @Test func exportsContainersAndComponents() throws {
        var e = blank()
        let app = try add(&e, "Web app\n[React]\nWhat customers use", "container")
        let api = try add(&e, "API\nNo technology", "container")
        let db = try add(&e, "Accounts\n[PostgreSQL 17]", "db")
        let queue = try add(&e, "Payments", "queue")
        let old = try add(&e, "Mainframe\n[COBOL]", "externalContainer")
        _ = try bound(&e, [app, api, db, queue], "Banking", "system")
        _ = try bound(&e, [db, queue], "Data", "vpc")
        _ = try bound(&e, [queue], "", "group")
        relate(&e, .topic(app), .topic(api), "Calls [JSON/HTTPS]")
        relate(&e, .topic(api), .topic(old), "[MQ [v9]]")
        let containers = """
            Container(WebApp, "Web app", "React", "What customers use")
                    Container(API, "API", "", "No technology")
                    Boundary(Data, "Data", "vpc") {
                        ContainerDb(Accounts, "Accounts", "PostgreSQL 17")
                        Boundary(Boundary, "#32;", "group") {
                            ContainerQueue(Payments, "Payments")
                        }
                    }
            """
        try roundTrip(
            e.canvas,
            """
            C4Container
                System_Boundary(Banking, "Banking") {
                    \(containers)
                }
                Container_Ext(Mainframe, "Mainframe", "COBOL")
                Rel(WebApp, API, "Calls", "JSON/HTTPS")
                Rel(API, Mainframe, "#32;", "MQ [v9]")

            """)

        let login = try add(&e, "Login\n[Spring bean]\nChecks passwords", "component")
        let sso = try add(&e, "SSO", "externalComponent")
        _ = try bound(&e, [login], "API internals", "container")
        relate(&e, .topic(login), .topic(sso), "Asks")
        try roundTrip(
            e.canvas,
            """
            C4Component
                System_Boundary(Banking, "Banking") {
                    \(containers)
                }
                Container_Ext(Mainframe, "Mainframe", "COBOL")
                Container_Boundary(APIInternals, "API internals") {
                    Component(Login, "Login", "Spring bean", "Checks passwords")
                }
                Component_Ext(SSO, "SSO")
                Rel(WebApp, API, "Calls", "JSON/HTTPS")
                Rel(API, Mainframe, "#32;", "MQ [v9]")
                Rel(Login, SSO, "Asks")

            """)
    }

    /// Mermaid 11 draws nothing of a diagram in which a relationship ends on a boundary, though it
    /// parses it, so that one is a comment, which only this importer reads. Nobody else's is read.
    @Test func aRelationshipToABoundaryIsAComment() throws {
        var e = blank("Shop")
        let a = try add(&e, "Buyer", "person")
        let b = try add(&e, "Web", "container")
        let shop = try bound(&e, [b], "Shop", "system")
        relate(&e, .topic(a), .boundary(shop), "Buys %% \"things\" [HTTPS]")
        try roundTrip(
            e.canvas,
            """
            C4Container
                title Shop
                Person(Buyer, "Buyer")
                System_Boundary(Shop, "Shop") {
                    Container(Web, "Web")
                }
                %% OpenNexus: Rel(Buyer, Shop, "Buys #37;#37; #quot;things#quot;", "HTTPS")

            """)
        let (c, report) = try load("C4Context\nPerson(a, \"A\")\nSystem(b, \"B\")\n%% Rel(a, b, \"x\")\n")
        #expect(c.relationships.isEmpty && report.notConverted == 0)
    }

    /// The arrow says which way a relationship goes, whichever end it was drawn from; a kind of
    /// another type is the nearest here; a topic under another is related to it; and a diagram with
    /// nothing in it is still one Mermaid reads.
    @Test func otherShapesHaveAnAnswer() throws {
        var e = blank()
        #expect(MermaidFormat.export(e.canvas) == "C4Context\n    title #32;\n")
        let a = try add(&e, "Buyer", "actor")
        let b = try add(&e, "Stripe", "saas")
        let c = try add(&e, "Checkout\n[Go]", "service")
        let d = try e.addChild(of: c, text: "Orders")
        e.update(d) { n in
            n.nodeType = "db"
            n.edgeLabel = "Writes [SQL]"
        }
        relate(&e, .topic(b), .topic(a), "Pays")
        e.updateRelationship(e.canvas.relationships[0].id) { $0.ends = ["arrow", "none"] }
        #expect(
            MermaidFormat.export(e.canvas) == """
                C4Container
                    Person(Buyer, "Buyer")
                    System_Ext(Stripe, "Stripe")
                    Container(Checkout, "Checkout", "Go")
                    ContainerDb(Orders, "Orders")
                    Rel(Checkout, Orders, "Writes", "SQL")
                    Rel(Buyer, Stripe, "Pays")

                """)
    }

    /// Mermaid 11 draws a code in an element as it is written (`#58;`) unless the text also holds
    /// markup, so one with a code ends in `</b>`, which neither version draws; two colons need no
    /// code, and an element with no name is an empty text (OPN-399). Checked as drawn, in a browser.
    @Test func elementsAreDrawnAsTheyAreNamed() throws {
        var e = blank()
        let a = try add(&e, "Auth::Token\n[C++ std::map]\nSays \"yes\"", "container")
        let b = try add(&e, "The \"core\" app", "system")
        let c = try add(&e, "", "person")
        _ = try add(&e, "a <b> #1;</b>\nOne\nTwo", "system")
        _ = try bound(&e, [b], "A \"b\" c::d", "system")
        relate(&e, .topic(a), .topic(b), "Asks \"why\" [a::b]")
        relate(&e, .topic(c), .topic(b), "")
        try roundTrip(
            e.canvas,
            """
            C4Container
                Container(AuthToken, "Auth::Token", "C++ std::map", "Says #quot;yes#quot;</b>")
                System_Boundary(ABCD, "A #quot;b#quot; c::d") {
                    System(TheCoreApp, "The #quot;core#quot; app</b>")
                }
                Person(Element, "")
                System(AB1B, "a #60;b> #35;1;#60;/b></b>", "One<br/>Two")
                Rel(AuthToken, TheCoreApp, "Asks #quot;why#quot;", "a::b")
                Rel(Element, TheCoreApp, "#32;")

            """)
        // Markup of somebody else's stays as it is.
        let (other, _) = try load("C4Context\n    Person(a, \"<b>#quot;A#quot;</b>\")\n    Person(b, \"B</b>\")\n")
        #expect(Model(other).elements == ["<b>\"A\"</b> (person)", "B</b> (person)"])
    }

    /// A relationship with no arrowheads: Mermaid has none, so it draws one with an arrow, and a tag
    /// brings it back without (OPN-399).
    @Test func aLineWithNoArrowheadsStaysOne() throws {
        var e = blank()
        let a = try add(&e, "A", "person")
        let b = try add(&e, "B", "system")
        let around = try bound(&e, [b], "Z", "system")
        relate(&e, .topic(a), .topic(b), "Knows [HTTPS]")
        relate(&e, .topic(b), .topic(a), "")
        relate(&e, .topic(a), .boundary(around), "Near")
        for r in e.canvas.relationships { e.updateRelationship(r.id) { $0.ends = ["none", "none"] } }
        try roundTrip(
            e.canvas,
            """
            C4Context
                Person(A, "A")
                System_Boundary(Z, "Z") {
                    System(B, "B")
                }
                Rel(A, B, "Knows", "HTTPS", $tags="openNexus-line")
                Rel(B, A, "#32;", $tags="openNexus-line")
                %% OpenNexus: Rel(A, Z, "Near", $tags="openNexus-line")

            """)
        let back = try load(MermaidFormat.export(e.canvas)).canvas
        #expect(back.relationships.map(\.ends) == Array(repeating: ["none", "none"], count: 3))
    }

    /// Mermaid 11 draws only the last relationship from one element to another, so a second is written
    /// from its other end, where nothing else runs that way (OPN-397). A third is only 13's to draw.
    @Test func twoRelationshipsOneWayAreBothDrawn() throws {
        var e = blank()
        let a = try add(&e, "A", "person")
        let b = try add(&e, "B", "system")
        let c = try add(&e, "C", "system")
        relate(&e, .topic(a), .topic(b), "Reads")
        relate(&e, .topic(a), .topic(b), "Writes [SQL]")
        relate(&e, .topic(a), .topic(b), "Deletes")
        relate(&e, .topic(b), .topic(c), "Asks")
        relate(&e, .topic(c), .topic(b), "Answers")
        relate(&e, .topic(b), .topic(c), "Asks again")
        relate(&e, .topic(a), .topic(c), "Sees")
        relate(&e, .topic(a), .topic(c), "Talks to", "twoWay")
        try roundTrip(
            e.canvas,
            """
            C4Context
                Person(A, "A")
                System(B, "B")
                System(C, "C")
                Rel(A, B, "Reads")
                Rel_Back(B, A, "Writes", "SQL")
                Rel(A, B, "Deletes")
                Rel(B, C, "Asks")
                Rel(C, B, "Answers")
                Rel(B, C, "Asks again")
                Rel_Back(C, A, "Sees")
                BiRel(A, C, "Talks to")

            """)
    }

    // MARK: Import

    /// Mermaid's own example, shortened, with the other ways it writes elements and relationships.
    @Test func importsWhatMermaidWrites() throws {
        let (c, report) = try load(
            """
            ---
            title: Not drawn by Mermaid 11
            ---
              C4Context
              title System Context diagram for Internet Banking System
              %% a comment
              Enterprise_Boundary(b0, "BankBoundary0") {
                Person(customerA, "Banking Customer A", "A customer of the bank, <br/> with accounts.")
                Person_Ext(customerC, "Banking (C)", $descr="desc")

                System_Boundary(b2, "BankBoundary2")
                {
                  System(SystemA, "Banking System A")
                }
                Boundary(b3, "BankBoundary3", "boundary") {
                  Container("spa", "SPA", "JavaScript,
            Angular", "Runs in
            the browser")
                  ContainerDb(db, Accounts, , "Kept here")
                }
              }
              Component(sign, "Sign in", "Bean")
              Component_Ext(x, "")
              BiRel(customerA, SystemA, "Uses")
              Rel_Back(SystemA, customerC, "Asks", "HTTPS")
              RelIndex(1, spa, db, "Reads", $techn="JDBC")
              Rel(spa, b2, "Calls")
            """)
        #expect(c.type == Self.type && c.validate().isEmpty)
        #expect(Model(c).title == "System Context diagram for Internet Banking System")
        #expect(
            Model(c).elements == [
                " (externalComponent)", "Accounts\nKept here (db)",
                "Banking (C)\ndesc (externalPerson)",
                "Banking Customer A\nA customer of the bank, \n with accounts. (person)",
                "Banking System A (system)", "SPA\n[JavaScript, Angular]\nRuns in\nthe browser (container)",
                "Sign in\n[Bean] (component)",
            ])
        #expect(
            c.boundaries.map { "\($0.meaning) \($0.title) \($0.nodes.count)" } == [
                "enterprise BankBoundary0 5", "system BankBoundary2 1", "group BankBoundary3 2",
            ])
        #expect(
            c.relationships.map { "\($0.label) \($0.kind ?? "-") \($0.ends) \($0.line)" } == [
                "Uses twoWay [\"filled-arrow\", \"filled-arrow\"] elbow",
                "Asks [HTTPS] relationship [\"none\", \"filled-arrow\"] elbow",
                "Reads [JDBC] relationship [\"none\", \"filled-arrow\"] elbow",
                "Calls relationship [\"none\", \"filled-arrow\"] elbow",
            ])
        let asks = try #require(c.relationships.first { $0.label.hasPrefix("Asks") }?.from.topic)
        #expect(c.nodes[asks]?.text.hasPrefix("Banking (C)") == true, "Rel_Back points the other way")
        #expect(c.relationships.last?.to.boundary != nil)
        #expect(report.notConverted == 0 && report.approximations == 0, "\(report.lines)")
    }

    /// What isn't kept is reported, and a line that isn't Mermaid's makes no element.
    @Test func reportsWhatItLeavesOut() throws {
        let (c, report) = try load(
            """
            C4Context
                accTitle: T
                SystemDb(a, "A", "d", "sprite", $link="https://example.com")
                ContainerQueue_Ext(b, "B")
                Boundary(z, "Z", "Region 5") {
                    System(c, "C")
                }
                Rel_U(a, b, "x", "t", "why")
                UpdateRelStyle(a, b, $textColor="red")
                UpdateLayoutConfig($c4ShapeInRow="3")
            """)
        #expect(Model(c).elements == ["A\nd (system)", "B (externalContainer)", "C (system)"])
        #expect(
            Model(c).boundaries == ["group Z [\"C\"]"] && Model(c).relationships == ["A\nd → B: x [t] (relationship)"])
        #expect(
            report.lines == [
                "Mermaid accessibility title and description", "C4 sprites, tags and links ×2",
                "Descriptions on C4 relationships", "Mermaid styling and direction ×3",
            ])
        #expect(
            report.approximationLines == [
                "C4 database and queue shapes (the elements are kept) ×2",
                "C4 boundary types (the boundaries are kept)",
            ])
        // None of these lines is Mermaid's.
        let (d, broken) = try load(
            "C4Context\nPerson(a, \"A\")\nperson b\nPerson(c, \"C\"\nRobot(d, \"D\")\n}\nSystem_Boundary(e, \"E\")\n")
        #expect(Model(d).elements == ["A (person)"] && d.boundaries.isEmpty)
        #expect(broken.lines == ["C4 diagram statement ×5"])
    }

    /// Only a relationship is read from a comment of ours, which anybody can write: an element, a title
    /// or two statements in one change nothing and are reported (OPN-399).
    @Test func commentsHoldOnlyRelationships() throws {
        let (c, report) = try load(
            """
            C4Context
                title Shop
                Person(a, "A")
                System(b, "B")
                %% OpenNexus: Person(evil, "Evil")
                %% OpenNexus: title Hacked
                %% OpenNexus: System_Boundary(z, "Z") {
                %% OpenNexus: }
                %% OpenNexus: Rel_Back(a, b, "back")
                %% OpenNexus: Rel(a, b, "one") Person(evil, "Evil")
                %% OpenNexus: Rel(a, b, "open
                %% OpenNexus: UpdateRelStyle(a, b)
                %% OpenNexus:
                %% OpenNexus: BiRel(a, b, "both")
                System(c, "C")
            """)
        #expect(Model(c).title == "Shop" && Model(c).elements == ["A (person)", "B (system)", "C (system)"])
        #expect(c.boundaries.isEmpty && Model(c).relationships == ["A → B: both (twoWay)"])
        #expect(report.lines == ["C4 diagram statement ×8"] && report.approximations == 0)
    }

    /// A deployment node is kept as a boundary, and what a boundary can't hold is reported as what it
    /// is: its description, by place or by name, and arguments nobody knows (OPN-399).
    @Test func deploymentNodesReportWhatTheyLose() throws {
        func lines(_ statement: String) throws -> [String] {
            let (c, report) = try load("C4Context\n    \(statement) {\n        System(c, \"C\")\n    }\n")
            #expect(c.boundaries.map(\.title) == ["N"] && Model(c).elements == ["C (system)"], "\(statement)")
            #expect(report.approximationLines == ["C4 boundary types (the boundaries are kept)"], "\(statement)")
            return report.lines
        }
        let notes = "Descriptions on C4 boundaries"
        #expect(try lines("Deployment_Node(n, \"N\", \"Ubuntu\")") == [])
        #expect(try lines("Deployment_Node(n, \"N\", \"Ubuntu\", \"D\")") == [notes])
        #expect(try lines("Node(n, \"N\", $descr=\"D\", $type=\"Ubuntu\")") == [notes])
        #expect(
            try lines("Node_L(n, \"N\", \"Ubuntu\", \"\", \"img\", \"tag\", \"https://example.com\")") == [
                "C4 sprites, tags and links ×3"
            ])
        #expect(
            try lines("Deployment_Node(n, \"N\", \"Ubuntu\", $descr=\"D\", $foo=\"x\")") == [
                "Other C4 arguments", notes,
            ])
        let (c, report) = try load(
            "C4Context\n    Person(a, \"A\", $colour=\"red\")\n    Rel(a, a, \"x\", $foo=\"y\")\n")
        #expect(Model(c).elements == ["A (person)"] && c.relationships.count == 1)
        #expect(report.lines == ["Other C4 arguments ×2"])
    }

    /// Mermaid's other two C4 diagrams stay unsupported, and say so; our three are known when
    /// pasted.
    @Test func whichDiagramsAreRead() throws {
        for header in ["C4Dynamic", "C4Deployment"] {
            #expect(throws: ImportError.self) { try load("\(header)\nPerson(a, \"A\")\n") }
        }
        for header in ["C4Context", "C4Container", "C4Component"] {
            let text = "\(header)\n    title Pasted\n    Person(a, \"A\")\n"
            #expect(Interchange.sniff(text: text) == .mermaid)
            #expect(Interchange.sniff(text: "---\ntitle: T\n---\n" + text) == .mermaid)
            let (pasted, _) = try #require(Interchange.parsePasted(text))
            #expect(pasted.type == Self.type && pasted.synthesizedRoot && pasted.root.children.map(\.text) == ["A"])
        }
    }

    // MARK: Any name

    /// The names every flavour is tried with, and those a C4 diagram's own words and punctuation
    /// could break.
    static let names =
        MermaidNamesTests.awkwardNames + [
            "global", "end", "title", "Person", "Rel", "Boundary", "System_Ext", "C4Context", "accDescription",
            "toString", "hasOwnProperty", "a, b", "a\", \"b", "f(x), g(y)", "Rel(a, b, \"c\")", "}", "{ x",
            "$techn=\"x\"", "$", "[Java]", "[]", "A\n[Java]", "A\n[]", "A\n[Java]\nRuns \"jobs\", (all)", "A\n\nB",
            "A\n[x]\n", "\n", "Uses [HTTPS]", "Uses  [HTTPS]", "[HTTPS]", "x]", "x [a] b]", "a [b [c]]", "C#", "#1",
            "title x #1;", "flow direction\nTB", "%% OpenNexus: Rel(a, b)", ",,", "Element", "Element2", "Boundary2",
        ]

    /// Words Mermaid or JavaScript has a use for, as an element's name and a boundary's at once.
    @Test func namesMermaidReserves() throws {
        for word in Self.names {
            var e = blank(word)
            let a = try add(&e, word, "person")
            let b = try add(&e, word, "component")
            let c = try bound(&e, [b], word, "container")
            relate(&e, .topic(a), .topic(b), word)
            relate(&e, .topic(a), .boundary(c), word, "twoWay")
            try roundTrip(e.canvas)
        }
    }

    /// Fifty diagrams of six elements each, of any kind, with relationships, a boundary in a boundary
    /// and texts as awkward: each comes back the same with nothing reported.
    @Test func anyNameAndTextSurvives() throws {
        var rng = MermaidNamesTests.Seeded(state: 141)
        let kinds = DiagramCatalog.nodeTypes(for: Self.type).map(\.id)
        try #require(kinds.count == 10)
        var texts: [String] = []
        for _ in 0..<50 {
            var e = blank(rng.pick(Self.names))
            var ids: [NodeID] = []
            for i in 0..<6 {
                // Half of them with a second text under the first.
                let text = rng.pick(Self.names) + (i % 2 == 0 ? "" : "\n" + rng.pick(Self.names))
                ids.append(try add(&e, text, rng.pick(kinds)))
            }
            let outer = try bound(
                &e, [ids[2], ids[3], ids[5]], rng.pick(Self.names), rng.pick(["enterprise", "system", "zone"]))
            _ = try bound(&e, [ids[3], ids[5]], rng.pick(Self.names), rng.pick(["container", "group"]))
            for _ in 0..<5 {
                let to = rng.next() % 5 == 0 ? RelationshipEnd.boundary(outer) : .topic(rng.pick(ids))
                relate(
                    &e, .topic(rng.pick(ids)), to, rng.pick(Self.names), rng.pick(["relationship", "twoWay"]))
            }
            texts.append(MermaidFormat.export(e.canvas))
            try roundTrip(e.canvas)
        }
        // The texts are the ones Mermaid's parsers accepted. When the export changes on purpose, run
        // the new ones through them as the plan says, then change the hash.
        #expect(MermaidNamesTests.hash(texts.joined()) == "11f316814c530f5c")
    }
}
