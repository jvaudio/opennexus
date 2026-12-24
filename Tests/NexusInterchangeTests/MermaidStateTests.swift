import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange

/// OPN-140: Mermaid `stateDiagram-v2` imports as the state machine type and exports from it.
/// See `docs/plans/0.6-state-diagram.md`, "Mermaid". Every text here that is an export, and
/// every one imported but those said not to be Mermaid's, was run through the parsers of
/// Mermaid 11.17.2 and 13.0.0.
@Suite struct MermaidStateTests {
    static let type = DiagramType(rawValue: "stateDiagram")

    /// What a state machine says, independent of ids and layout.
    struct Machine: Equatable {
        var title: String
        /// "text (kind)", with " # note" when it has one.
        var states: [String]
        /// "title [states]"
        var groups: [String]
        /// "from -> to: label"
        var transitions: [String]

        init(_ c: Canvas) {
            let parents = c.parentMap()
            title = c.nodes[c.root]?.text ?? ""
            func text(_ id: NodeID) -> String { c.nodes[id]?.text ?? "∅" }
            let ids = c.subtree(c.root).filter { $0 != c.root }
            states = ids.map { id in
                let kind = DiagramCatalog.effectiveType(id, in: c, parents: parents)?.rawValue ?? "-"
                return "\(text(id)) (\(kind))" + (c.nodes[id]?.note.map { " # \($0.text)" } ?? "")
            }
            groups = c.boundaries.map { b in "\(b.title) [\(b.nodes.map(text).joined(separator: ", "))]" }
            func end(_ e: RelationshipEnd) -> String {
                if let b = e.boundary { return "{\(c.boundaries.first { $0.id == b }?.title ?? "∅")}" }
                return e.topic.map(text) ?? "∅"
            }
            transitions =
                ids.compactMap { id in
                    guard let p = parents[id], p != c.root else { return nil }
                    return "\(text(p)) -> \(text(id)): \(c.nodes[id]?.edgeLabel ?? "")"
                } + c.relationships.map { "\(end($0.from)) -> \(end($0.to)): \($0.label)" }
        }
    }

    func load(_ text: String) throws -> (canvas: Canvas, report: ImportReport) {
        let imported = try Interchange.importFile(name: "s.mmd", data: Data(text.utf8))
        return (try #require(imported.canvases.first), imported.report)
    }

    /// A canvas of the type with these states, in order; kinds by index.
    func machine(_ texts: [String], kinds: [Int: NodeType] = [:]) throws -> (CanvasEditor, [NodeID]) {
        var e = CanvasEditor(Canvas(id: "c1", title: "", type: Self.type))
        e.update(e.canvas.root) { $0.text = "" }
        var ids: [NodeID] = []
        for (i, t) in texts.enumerated() {
            let id = try e.addChild(of: e.canvas.root, text: t)
            e.update(id) { $0.nodeType = kinds[i] }
            ids.append(id)
        }
        return (e, ids)
    }

    /// `c` exports to `text`, which imports back as the same machine, nothing reported, and
    /// exports again to the same text.
    func roundTrip(_ c: Canvas, _ text: String, _ location: SourceLocation = #_sourceLocation) throws {
        let out = MermaidFormat.export(c)
        #expect(out == text, sourceLocation: location)
        let (back, report) = try load(out)
        #expect(back.type == Self.type, sourceLocation: location)
        var before = Machine(c)
        // An untitled diagram takes the file's name.
        if before.title.isEmpty { before.title = "s" }
        #expect(Machine(back) == before, sourceLocation: location)
        #expect(report.notConverted == 0 && report.approximations == 0, sourceLocation: location)
        let again = MermaidFormat.export(back)
        #expect(again.hasSuffix(text) || again == text, "\(again)", sourceLocation: location)
    }

    // MARK: Import

    /// `[*]` as start and end, events with a guard, an action and a colon, a named state,
    /// a description, a choice, a fork, a join, and notes on one line and over several.
    @Test func importsWhatMermaidWrites() throws {
        let (c, report) = try load(
            """
            ---
            title: Traffic
            ---
            stateDiagram-v2
                [*] --> Still
                Still --> [*]
                %% a comment
                Still --> Moving : go: now [ready] / log
                Moving-->Still
                state "Has crashed" as Crash
                Moving --> Crash:hit %% kept
                Waiting : Waits for a lane
                state if_state <<choice>>
                Crash --> if_state
                state fork_state [[fork]]
                if_state --> fork_state : #quot;yes#quot;
                state join_state <<join>>
                fork_state --> join_state
                Moving --> Moving : tick
                note right of Moving
                    Two
                    lines
                end note
                note left of Still : A short one
            """)
        #expect(
            Machine(c).states == [
                "Start (start)", "Still (state) # A short one", "End (end)", "Moving (state) # Two\nlines",
                "Has crashed (state)", "Waits for a lane (state)", "if_state (choice)", "fork_state (fork)",
                "join_state (join)",
            ])
        #expect(
            Machine(c).transitions == [
                "Start -> Still: ", "Still -> End: ", "Still -> Moving: go: now [ready] / log", "Moving -> Still: ",
                "Moving -> Has crashed: hit %% kept", "Has crashed -> if_state: ", "if_state -> fork_state: \"yes\"",
                "fork_state -> join_state: ", "Moving -> Moving: tick",
            ])
        #expect(c.type == Self.type && Machine(c).title == "Traffic")
        #expect(
            c.relationships.allSatisfy {
                $0.kind == "transition" && $0.dash == "solid" && $0.ends == ["none", "filled-arrow"]
            })
        #expect(report.notConverted == 0 && report.approximations == 0)
    }

    /// A composite state is a boundary around its states, nested when it is, each with a
    /// start and an end of its own; transitions may end on it. One with nothing in it is a state.
    @Test func compositeStatesAreBoundaries() throws {
        let (c, report) = try load(
            """
            stateDiagram-v2
                [*] --> Active
                state Active {
                    [*] --> Idle
                    Idle --> Busy : work
                    state "Doing work" as Busy { [*] --> One
                        One --> [*] }
                    Busy --> [*]
                }
                Active --> Off : power off
                state Off {
                }
            """)
        #expect(
            Machine(c).groups == ["Active [Start, Idle, Start, One, End, End]", "Doing work [Start, One, End]"])
        #expect(
            Machine(c).transitions == [
                "Start -> {Active}: ", "Start -> Idle: ", "Idle -> {Doing work}: work", "Start -> One: ",
                "One -> End: ", "{Doing work} -> End: ", "{Active} -> Off: power off",
            ])
        #expect(
            Machine(c).states == [
                "Start (start)", "Start (start)", "Idle (state)", "Start (start)", "One (state)", "End (end)",
                "End (end)", "Off (state)",
            ])
        #expect(report.notConverted == 0)
    }

    /// Direction, styling, links, accessibility text and concurrent regions are reported; the
    /// regions' states are kept, as one region.
    @Test func whatIsNotKeptIsReported() throws {
        let (c, report) = try load(
            """
            stateDiagram-v2
                direction LR
                accTitle: A title
                accDescr {
                    over
                    lines
                }
                classDef hot fill:#f00
                A:::hot --> B
                class A,B hot
                style A fill:red
                scale 350 width
                hide empty description
                click A "https://example.com" "tip"
                state Both {
                    [*] --> C
                    --
                    [*] --> D
                }
            """)
        #expect(
            Machine(c).states == ["A (state)", "B (state)", "Start (start)", "C (state)", "D (state)"])
        #expect(Machine(c).transitions == ["A -> B: ", "Start -> C: ", "Start -> D: "])
        #expect(Machine(c).groups == ["Both [Start, C, D]"])
        #expect(
            report.lines == [
                "Mermaid styling and direction ×7", "Mermaid accessibility title and description ×2",
                "Mermaid styling and click handlers", "State diagram concurrent regions",
            ])
    }

    /// Lines Mermaid itself refuses are reported and nothing on them becomes a state. (Not
    /// Mermaid's: its parsers stop at the first.)
    @Test func brokenLinesInventNoStates() throws {
        let (c, report) = try load(
            """
            stateDiagram-v2
                A --> B
                class-room --> C
                some words here
                "Quoted" --> D
                -->
                note over A : x
                {
            """)
        #expect(Machine(c).states == ["A (state)", "B (state)"])
        #expect(Machine(c).transitions == ["A -> B: "])
        #expect(report.lines == ["State diagram statement ×6"])
    }

    /// The older `stateDiagram` header reads the same.
    @Test func theOlderHeaderReads() throws {
        let (c, _) = try load("stateDiagram\n    [*] --> A\n")
        #expect(c.type == Self.type && Machine(c).states == ["Start (start)", "A (state)"])
    }

    // MARK: Export, and back

    /// Names and labels the app lets a person type, and Mermaid would misread as they are: its
    /// own words, spaces, hyphens, dots, quotes, other alphabets, nothing at all, repeated
    /// names, statements, codes and markup. Each is a state's name, a transition's label and a
    /// note.
    @Test func anyNameAndLabelSurvives() throws {
        let texts = [
            "State", "note", "end", "root", "class-room", "v1.2", "Order placed", "Order placed", "say \"hi\"",
            "Café", "注文", "", "a: b; c::d", "#quot; 50% {x} <b>", "go direction LR now", "wait <<fork>> [[join]]",
            "line one\nline two", " padded ", "constructor", "root_start", "2nd try", "\\n & $$x$$ `*_~|^", "--> [*]",
            "❤️ ok", "\u{301}odd", "state \"x\" as y",
        ]
        let (made, ids) = try machine(texts)
        var e = made
        for (i, t) in texts.enumerated() {
            if i + 1 < ids.count { e.connect(ids[i], to: ids[i + 1], label: t) }
            let note = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { e.update(ids[i]) { $0.note = Note(text: note) } }
        }
        try roundTrip(
            e.canvas,
            #"""
            stateDiagram-v2
                state "State" as State2
                state "note" as Note2
                end
                state "root" as Root2
                state "class-room" as ClassRoom
                state "v1.2" as V12
                state "Order placed" as OrderPlaced
                state "Order placed" as OrderPlaced2
                state "say #quot;hi#quot;" as SayHi
                state "Café" as Caf
                state "注文" as State3
                state "#32;" as State4
                state "a#58; b#59; c#58;#58;d" as ABCD
                state "#35;quot#59; 50#37; #123;x#125; #60;b#62;" as Quot50XB
                state "go direction#32;LR now" as GoDirectionLRNow
                state "wait #60;#60;fork#62;#62; [#91;join]]" as WaitForkJoin
                state "line one<br/>line two" as LineOneLineTwo
                state "#32;padded#32;" as Padded
                state "constructor" as Constructor
                state "root_start" as RootStart
                state "2nd try" as State2ndTry
                state "#92;n #38; #36;#36;x#36;#36; #96;#42;_#126;#124;#94;" as NX
                state "--#62; [#42;]" as State5
                state "❤#65039; ok" as Ok
                state "#769;odd" as Odd
                state "state #quot;x#quot; as y" as StateXAsY
                State2 --> Note2 : State
                Note2 --> end : note
                end --> Root2 : end
                Root2 --> ClassRoom : root
                ClassRoom --> V12 : class-room
                V12 --> OrderPlaced : v1.2
                OrderPlaced --> OrderPlaced2 : Order placed
                OrderPlaced2 --> SayHi : Order placed
                SayHi --> Caf : say #quot;hi#quot;
                Caf --> State3 : Café
                State3 --> State4 : 注文
                State4 --> ABCD
                ABCD --> Quot50XB : a#58; b#59; c#58;#58;d
                Quot50XB --> GoDirectionLRNow : #35;quot#59; 50#37; #123;x#125; #60;b#62;
                GoDirectionLRNow --> WaitForkJoin : go direction#32;LR now
                WaitForkJoin --> LineOneLineTwo : wait #60;#60;fork#62;#62; [#91;join]]
                LineOneLineTwo --> Padded : line one<br/>line two
                Padded --> Constructor : #32;padded#32;
                Constructor --> RootStart : constructor
                RootStart --> State2ndTry : root_start
                State2ndTry --> NX : 2nd try
                NX --> State5 : #92;n #38; #36;#36;x#36;#36; #96;#42;_#126;#124;#94;
                State5 --> Ok : --#62; [#42;]
                Ok --> Odd : ❤#65039; ok
                Odd --> StateXAsY : #769;odd
                note right of State2 : State
                note right of Note2 : note
                note right of end : end
                note right of Root2 : root
                note right of ClassRoom : class-room
                note right of V12 : v1.2
                note right of OrderPlaced : Order placed
                note right of OrderPlaced2 : Order placed
                note right of SayHi : say #quot;hi#quot;
                note right of Caf : Café
                note right of State3 : 注文
                note right of ABCD : a#58; b#59; c#58;#58;d
                note right of Quot50XB : #35;quot#59; 50#37; #123;x#125; #60;b#62;
                note right of GoDirectionLRNow : go direction#32;LR now
                note right of WaitForkJoin : wait #60;#60;fork#62;#62; [#91;join]]
                note right of LineOneLineTwo : line one<br/>line two
                note right of Padded : padded
                note right of Constructor : constructor
                note right of RootStart : root_start
                note right of State2ndTry : 2nd try
                note right of NX : #92;n #38; #36;#36;x#36;#36; #96;#42;_#126;#124;#94;
                note right of State5 : --#62; [#42;]
                note right of Ok : ❤#65039; ok
                note right of Odd : #769;odd
                note right of StateXAsY : state #quot;x#quot; as y

            """#)
    }

    /// Boundaries are composite states, one in another, and one may share a state's name. A
    /// transition between composite states is written outside them all: Mermaid would move a
    /// state into the last one that names it.
    @Test func boundariesExportAsCompositeStates() throws {
        let (made, s) = try machine(
            ["Start", "Idle", "Start", "Running", "Paused", "Failed"], kinds: [0: .start, 2: .start])
        var e = made
        let active = try e.addBoundary(around: [s[2], s[3], s[4]], title: "Active mode")
        _ = try e.addBoundary(around: [s[4]], title: "Paused")
        e.connect(s[0], to: s[1])
        e.connect(.topic(s[1]), to: .boundary(active), label: "power on")
        e.connect(s[2], to: s[3])
        e.connect(s[3], to: s[4], label: "pause")
        e.connect(.boundary(active), to: .topic(s[5]), label: "fault")
        let text = """
            stateDiagram-v2
                Idle
                state "Active mode" as ActiveMode {
                    Running
                    state "Paused" as Paused2 {
                        Paused
                    }
                    [*] --> Running
                }
                Failed
                [*] --> Idle
                Idle --> ActiveMode : power on
                Running --> Paused : pause
                ActiveMode --> Failed : fault

            """
        #expect(MermaidFormat.export(e.canvas) == text)
        let (back, report) = try load(text)
        var (a, b) = (Machine(e.canvas), Machine(back))
        a.title = b.title
        // The start's own transition comes first: it is written in its composite state.
        a.transitions.sort()
        b.transitions.sort()
        #expect(a == b)
        #expect(report.notConverted == 0)
    }

    /// An untitled boundary stays untitled.
    @Test func anUntitledBoundaryStaysUntitled() throws {
        let (made, s) = try machine(["A", "B"])
        var e = made
        _ = try e.addBoundary(around: [s[0]])
        e.connect(s[0], to: s[1])
        try roundTrip(
            e.canvas,
            """
            stateDiagram-v2
                state "#32;" as Group {
                    A
                }
                A --> B

            """)
    }

    /// `[*]` has no name, and Mermaid draws one start and one end: a start with another name, a
    /// second one and an end with another name are named states, marked by a style class that
    /// brings their kind back.
    @Test func startsAndEndsThatArentMermaidsKeepTheirNames() throws {
        let (made, s) = try machine(
            ["Start", "Power on", "Idle", "Start", "Done", "End"],
            kinds: [0: .start, 1: .start, 3: .start, 4: .end, 5: .end])
        var e = made
        for i in [0, 1, 3] { e.connect(s[i], to: s[2]) }
        e.connect(s[2], to: s[4], label: "finish")
        e.connect(s[2], to: s[5], label: "stop")
        try roundTrip(
            e.canvas,
            """
            stateDiagram-v2
                classDef openNexusStart fill:black,color:white
                classDef openNexusEnd fill:white,stroke:black,stroke-width:4px
                state "Power on" as PowerOn
                class PowerOn openNexusStart
                Idle
                Start
                class Start openNexusStart
                Done
                class Done openNexusEnd
                [*] --> Idle
                PowerOn --> Idle
                Start --> Idle
                Idle --> Done : finish
                Idle --> [*] : stop

            """)
    }

    /// States keep their order: they are declared when the transitions don't name them in it,
    /// and an end that isn't last is written where it is.
    @Test func statesKeepTheirOrder() throws {
        let (made, s) = try machine(["Start", "Idle", "End", "Failed", "Stuck"], kinds: [0: .start, 2: .end])
        var e = made
        e.connect(s[0], to: s[1])
        e.connect(s[1], to: s[3], label: "error")
        e.connect(s[1], to: s[2], label: "done")
        let text = """
            stateDiagram-v2
                Idle
                Idle --> [*] : done
                Failed
                Stuck
                [*] --> Idle
                Idle --> Failed : error

            """
        #expect(MermaidFormat.export(e.canvas) == text)
        let (back, _) = try load(text)
        #expect(Machine(back).states == Machine(e.canvas).states)
        #expect(Machine(back).transitions.sorted() == Machine(e.canvas).transitions.sorted())
        #expect(MermaidFormat.export(back).hasSuffix(text))
    }

    /// A choice, a fork and a join, their names kept.
    @Test func choicesForksAndJoins() throws {
        let (made, s) = try machine(
            ["Order valid?", "Fork", "Pick", "Pack", "both done"], kinds: [0: "choice", 1: "fork", 4: "join"])
        var e = made
        e.connect(s[0], to: s[1], label: "[yes]")
        for i in [2, 3] {
            e.connect(s[1], to: s[i])
            e.connect(s[i], to: s[4])
        }
        try roundTrip(
            e.canvas,
            """
            stateDiagram-v2
                state OrderValid <<choice>>
                OrderValid : Order valid?
                state Fork <<fork>>
                Pick
                Pack
                state BothDone <<join>>
                BothDone : both done
                OrderValid --> Fork : [yes]
                Fork --> Pick
                Pick --> BothDone
                Fork --> Pack
                Pack --> BothDone

            """)
    }

    /// A fork with no text has a name in Mermaid and none again when it is back.
    @Test func aForkWithNoTextStaysUnnamed() throws {
        let (made, s) = try machine(["A", ""], kinds: [1: "fork"])
        var e = made
        e.connect(s[0], to: s[1])
        try roundTrip(
            e.canvas,
            """
            stateDiagram-v2
                A
                state State2 <<fork>>
                State2 : #32;
                A --> State2

            """)
    }

    /// A topic under another is drawn as a transition to it, so it is written as one, its edge
    /// label the transition's; the root's note is the diagram's.
    @Test func topicsUnderTopicsAreTransitions() throws {
        let (made, s) = try machine(["A"])
        var e = made
        e.update(e.canvas.root) {
            $0.text = "Orders: 2026"
            $0.note = Note(text: "All of them")
        }
        let b = try e.addChild(of: s[0], text: "B")
        e.update(b) { $0.edgeLabel = "next [ok]" }
        let text = """
            ---
            title: "Orders: 2026"
            ---
            stateDiagram-v2
                A --> B : next [ok]
                note "All of them" as DiagramNote

            """
        try roundTrip(e.canvas, text)
        #expect(try load(text).canvas.nodes.values.contains { $0.kind == .root && $0.note?.text == "All of them" })
    }

    /// Any type exports in the flavour: a flowchart's root is its start, not a title.
    @Test func aFlowchartExportsAsAStateDiagram() throws {
        var e = CanvasEditor(Canvas(id: "c1", title: "F", type: .flowchart, rootText: "Start"))
        let a = try e.addChild(of: e.canvas.root, text: "Pack")
        _ = try e.addChild(of: a, text: "Ship")
        let flavour = try #require(MermaidFormat.Flavour(rawValue: "state"))
        #expect(
            MermaidFormat.export(e.canvas, flavour: flavour) == """
                stateDiagram-v2
                    [*] --> Pack
                    Pack --> Ship

                """)
    }
}
