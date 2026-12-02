import Foundation
import Testing

@testable import NexusCore

/// The diagram type kit (OPN-134, OPN-135): reading and checking packages, refusing broken
/// ones with their reasons, and the data flow diagram run from its package giving the
/// answers the tables and switches it replaced gave.
@Suite struct DiagramKitTests {
    /// The built-in data flow package's files, by path in its folder.
    static func dfdFiles() throws -> [String: Data] {
        guard let folder = DiagramKit.builtInFolder else { throw DiagramKitError(package: "Types", problems: []) }
        return try DiagramKit.readFiles(folder.appending(path: "dfd"))
    }

    static func manifest(_ files: [String: Data]) throws -> [String: JSONValue] {
        try JSONDecoder().decode(JSONValue.self, from: files["type.json"] ?? Data()).objectValue ?? [:]
    }

    /// The data flow package changed by `change` (its manifest) and `edit` (its files), read
    /// and checked: the error's text, or "" when it loads.
    static func refusal(
        _ change: (inout [String: JSONValue]) -> Void = { _ in }, files edit: (inout [String: Data]) -> Void = { _ in }
    ) throws -> String {
        var files = try dfdFiles()
        edit(&files)
        var m = try manifest(files)
        change(&m)
        let data = try JSONEncoder().encode(JSONValue.object(m))
        do {
            _ = try DiagramKit.decode(manifest: data, files: files, source: "dfd")
            return ""
        } catch let e as DiagramKitError {
            return e.description
        }
    }

    static func editArray(_ m: inout [String: JSONValue], _ key: String, _ body: (inout [JSONValue]) -> Void) {
        var a = m[key]?.arrayValue ?? []
        body(&a)
        m[key] = .array(a)
    }

    // MARK: The format

    /// The built-ins load, each with every part a registered type needs, and they are the
    /// types the descriptors take from the kit.
    @Test func builtInsLoadWithEveryRequiredPart() throws {
        #expect(DiagramKit.builtInErrors.isEmpty, "\(DiagramKit.builtInErrors)")
        #expect(
            DiagramKit.builtIns.map(\.id) == [
                "architecture", "brace", "dfd", "fishbone", "flowchart", "logic", "matrix", "mindmap", "org",
                "sequence", "swimlane", "threatModel", "timeline", "tree", "treeTable", "whiteboard",
            ])
        #expect(try Self.refusal() == "", "the data flow package as shipped")
        let kitTypes = DiagramDescriptor.all.filter { $0.kit != nil }
        #expect(
            kitTypes.map(\.type) == [
                .mindmap, .logic, .brace, .org, .tree, .treeTable, .timeline, .fishbone, .matrix, .flowchart,
                .swimlane, .dfd, .threatModel, .architecture, .sequence, .whiteboard,
            ])
        for d in kitTypes {
            let p = try #require(d.kit)
            #expect(DiagramKit.problems(p).isEmpty, "\(p.id): \(DiagramKit.problems(p))")
            #expect(p.format == DiagramTypePackage.formatVersion && !p.version.isEmpty)
            // Each label says what the package declares, never a legacy value.
            #expect(d.palette == (p.nodeKinds.isEmpty ? .none : .kit), "\(p.id)")
            #expect(d.inference == (p.inference == nil ? .none : .kit), "\(p.id)")
            #expect(p.rules == nil ? d.ruleSource == nil : d.ruleSource === p, "\(p.id)")
        }
        // The hierarchy types keep the legacy rows' values: no palette, no inference, no rules.
        let hierarchy: [DiagramType] = [
            .mindmap, .logic, .brace, .org, .tree, .treeTable, .timeline, .fishbone, .matrix, .whiteboard,
        ]
        for t in hierarchy {
            let d = DiagramDescriptor[t]
            #expect(d.palette == .none && d.inference == .none && d.ruleSource == nil, "\(t.rawValue)")
        }
        // The data flow diagram declares all three.
        let dfd = try #require(DiagramDescriptor[.dfd].kit)
        let flow = DiagramDescriptor[.dfd]
        #expect(flow.palette == .kit && flow.inference == .kit && flow.ruleSource === dfd)
    }

    /// A type registered without the parts it needs is refused, each missing part named.
    @Test func aTypeWithoutItsRequiredPartsIsRefused() throws {
        let bare: JSONValue = [
            "format": 1, "id": "kanban", "version": "0.1.0", "order": 90, "name": "Kanban",
            "summary": "Cards in columns", "category": "planning", "aliases": ["kanban"], "tint": "#123456",
            "root": ["text": "Board"], "layout": ["structure": "graph.right"], "technical": true,
            "asksForNodeTypes": true,
        ]
        let error = #expect(throws: DiagramKitError.self) {
            _ = try DiagramKit.decode(manifest: JSONEncoder().encode(bare), files: [:], source: "kanban")
        }
        let problems = error?.problems ?? []
        #expect(problems.contains("a technical type needs node kinds"))
        #expect(problems.contains("a technical type needs an edge kind for its flows"))
        #expect(problems.contains("a type that asks for node types needs inference to suggest them"))
        #expect(problems.contains("a type says how it exports to Mermaid"))
        #expect(error?.description.hasPrefix("The “kanban” diagram type can’t be used: ") == true)
        // Without a name it doesn't get as far: the manifest's shape is wrong.
        var nameless = bare.objectValue ?? [:]
        nameless.removeValue(forKey: "name")
        let shape = #expect(throws: DiagramKitError.self) {
            let data = try JSONEncoder().encode(JSONValue.object(nameless))
            _ = try DiagramKit.decode(manifest: data, files: [:], source: "k")
        }
        #expect(shape?.problems == ["type.json.name: is missing"])
    }

    /// A malformed package is refused with what's wrong and where.
    @Test func malformedPackagesAreRefusedWithTheReason() throws {
        #expect(try Self.refusal { $0["colour"] = "violet" }.contains("type.json.colour: isn’t a key this format has"))
        #expect(
            try Self.refusal {
                Self.editArray(&$0, "nodeKinds") { kinds in
                    var k = kinds[0].objectValue ?? [:]
                    k["look"] = "blob"
                    kinds[0] = .object(k)
                }
            }.contains("type.json.nodeKinds[0].look: “blob” isn’t a look"))
        #expect(
            try Self.refusal {
                Self.editArray(&$0, "nodeKinds") { kinds in
                    var k = kinds[1].objectValue ?? [:]
                    var style = k["style"]?.objectValue ?? [:]
                    style["fillColour"] = "process"
                    k["style"] = .object(style)
                    kinds[1] = .object(k)
                }
            }.contains("type.json.nodeKinds[1].style.fillColour: isn’t a style key"))
        // A newer format says so, even with keys this build doesn't know.
        let newer = try Self.refusal {
            $0["format"] = 2
            $0["swimlanes"] = true
        }
        #expect(newer.contains("format 2 needs a newer OpenNexus; this one reads format 1"))
        #expect(
            try Self.refusal {
                Self.editArray(&$0, "connections") {
                    $0.insert(["from": "queue", "allowed": false, "why": "No."], at: 0)
                }
            }.contains("a connection names “queue”, which isn’t one of the type’s node kinds"))
        #expect(
            try Self.refusal {
                var rules = $0["rules"]?.objectValue ?? [:]
                var checks = rules["checks"]?.arrayValue ?? []
                checks.append(["id": "noCycles", "severity": "error"])
                rules["checks"] = .array(checks)
                $0["rules"] = .object(rules)
            }.contains("rule provider “dfd” has no check “noCycles”"))
        #expect(
            try Self.refusal { $0["rules"] = ["provider": "uml", "checks": [["id": "x", "severity": "error"]]] }
                .contains("no rule provider is called “uml”"))
        #expect(
            try Self.refusal(files: { $0.removeValue(forKey: "guide.json") })
                .contains("type.json.guide: names “guide.json”, which isn’t in the package"))
        #expect(
            try Self.refusal(files: { files in
                let old = try? JSONDecoder().decode(JSONValue.self, from: files["starters/dfd.json"] ?? Data())
                var s = old?.objectValue ?? [:]
                s["type"] = "flowchart"
                files["starters/dfd.json"] = try? JSONEncoder().encode(JSONValue.object(s))
            }).contains("starters/dfd.json: is a “flowchart” starter, not a “dfd” one"))
        #expect(
            try Self.refusal { $0["export"] = ["mermaid": "gantt"] }.contains("“gantt” isn’t a Mermaid flavour"))
        let notJSON = #expect(throws: DiagramKitError.self) {
            _ = try DiagramKit.decode(manifest: Data("{".utf8), files: [:], source: "broken")
        }
        #expect(notJSON?.problems == ["type.json: isn’t JSON"])
    }

    /// Packages are folders: found by `loadAll`, their files by path inside them. A folder
    /// without a manifest, or repeating another's id, is left out with its reason.
    @Test func packagesAreFoundInFolders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "kit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try Self.dfdFiles()
        for folder in ["a-dfd", "b-dfd-again"] {
            for (path, data) in files {
                let url = root.appending(path: folder).appending(path: path)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
            }
        }
        try FileManager.default.createDirectory(at: root.appending(path: "c-empty"), withIntermediateDirectories: true)
        let p = try DiagramKit.load(folder: root.appending(path: "a-dfd"))
        #expect(p.id == "dfd" && p.starters.count == 3 && p.guide?.id == "dfd")
        let all = DiagramKit.loadAll(in: root)
        #expect(all.packages.map(\.id) == ["dfd"])
        #expect(
            all.errors == [
                DiagramKitError(package: "b-dfd-again", problems: ["has the same id “dfd” as “dfd”"]),
                DiagramKitError(package: "c-empty", problems: ["type.json is missing"]),
            ])
    }

    /// A package folder is sized up before it's read: too large a file, or too many, is
    /// refused naming the limit.
    @Test func oversizedPackagesAreRefusedBeforeReading() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "kit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let big = root.appending(path: "big")
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: big.appending(path: "type.json"))
        try Data(count: DiagramKit.maxFileBytes + 1).write(to: big.appending(path: "huge.json"))
        let tooBig = #expect(throws: DiagramKitError.self) { _ = try DiagramKit.load(folder: big) }
        let limit = DiagramKit.maxFileBytes
        #expect(tooBig?.problems == ["“huge.json” is \(limit + 1) bytes; a file may be \(limit) at most"])
        let many = root.appending(path: "many")
        try FileManager.default.createDirectory(at: many, withIntermediateDirectories: true)
        for i in 0...DiagramKit.maxFiles { try Data("{}".utf8).write(to: many.appending(path: "f\(i).json")) }
        let tooMany = #expect(throws: DiagramKitError.self) { _ = try DiagramKit.load(folder: many) }
        #expect(tooMany?.problems == ["has more than \(DiagramKit.maxFiles) files"])
    }

    /// A package can't take the id or the order of a type still in the legacy table; a type
    /// moving onto the kit loses its legacy row in the same change, and then it fits.
    @Test func packagesCantTakeALegacyTypesIdOrOrder() throws {
        func package(_ change: (inout [String: JSONValue]) -> Void) throws -> DiagramTypePackage {
            let files = try Self.dfdFiles()
            var m = try Self.manifest(files)
            m.removeValue(forKey: "guide")
            m.removeValue(forKey: "starters")
            change(&m)
            return try DiagramKit.decode(manifest: JSONEncoder().encode(JSONValue.object(m)), files: files, source: "x")
        }
        let legacy = DiagramDescriptor.legacy.map { (type: $0.type, order: $0.order) }
        let dfd = try #require(DiagramKit.package("dfd"))
        #expect(DiagramKit.admit([dfd], beside: legacy).packages.map(\.id) == ["dfd"])
        // The flowchart's id and order, held by its built-in package since stage C batch 2, are refused too.
        func unplaced(_ change: @escaping (inout [String: JSONValue]) -> Void) throws -> DiagramTypePackage {
            try package {
                $0.removeValue(forKey: "convert")
                $0.removeValue(forKey: "home")
                change(&$0)
            }
        }
        let flowID = try unplaced {
            $0["id"] = "flowchart"
            $0["order"] = 40
        }
        let flowOrder = try unplaced {
            $0["id"] = "kitTest"
            $0["order"] = 10
        }
        let heldID = DiagramKitError(package: "flowchart", problems: ["its id “flowchart” is already “Flowchart”’s"])
        #expect(throws: heldID) { try DiagramKit.withTypes([flowID]) {} }
        let heldOrder = DiagramKitError(package: "kitTest", problems: ["its order 10 is “flowchart”’s"])
        #expect(throws: heldOrder) { try DiagramKit.withTypes([flowOrder]) {} }
        // The threat model's, held by its built-in package since stage C batch 4, the same way.
        let threatID = try unplaced {
            $0["id"] = "threatModel"
            $0["order"] = 40
        }
        let threatOrder = try unplaced {
            $0["id"] = "kitTest"
            $0["order"] = 13
        }
        let heldThreatID = DiagramKitError(
            package: "threatModel", problems: ["its id “threatModel” is already “Threat Model”’s"])
        #expect(throws: heldThreatID) { try DiagramKit.withTypes([threatID]) {} }
        let heldThreatOrder = DiagramKitError(package: "kitTest", problems: ["its order 13 is “threatModel”’s"])
        #expect(throws: heldThreatOrder) { try DiagramKit.withTypes([threatOrder]) {} }
    }

    // MARK: The data flow diagram from its package

    /// The node kinds are the table they replaced, and the threat model still starts from them.
    @Test func dataFlowKindsAreTheTableTheyReplaced() {
        let before: [(NodeType, String, String, String, String, NodeTypeInfo.Look)] = [
            (.entity, "External entity", "EXTERNAL ENTITY", "entity", "rectangle", .entity),
            (.process, "Process", "PROCESS", "process", "stadium", .process),
            (.store, "Data store", "DATA STORE", "store", "rectangle", .store),
        ]
        let kinds = DiagramCatalog.nodeTypes(for: .dfd)
        #expect(kinds.map(\.id) == before.map(\.0))
        for (k, b) in zip(kinds, before) {
            #expect(k.name == b.1 && k.caption == b.2 && k.slug == b.3 && k.shape == b.4, "\(k.id.rawValue)")
            #expect(k.look == b.5 && k.icon == nil && k.category == "Data flow" && k.style != nil, "\(k.id.rawValue)")
        }
        #expect(Array(DiagramCatalog.nodeTypes(for: .threatModel).prefix(3)) == kinds)
        #expect(DiagramCatalog.info(.store, in: .dfd) == kinds[2])
    }

    /// The old keyword inference, word for word.
    static func dfdBefore(_ text: String) -> NodeType {
        let lower = text.lowercased()
        let words = Set(lower.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        func matches(_ keys: [String]) -> Bool {
            keys.contains { k in k.contains(" ") ? lower.contains(k) : words.contains(k) }
        }
        if matches(storeWords) { return .store }
        if matches(entityWords) { return .entity }
        return .process
    }

    static let storeWords = [
        "db", "database", "store", "table", "tables", "repository", "ledger", "tokens", "bucket", "storage",
        "warehouse", "orders db", "log", "logs", "cache", "queue",
    ]
    static let entityWords = [
        "customer", "customers", "user", "users", "client", "provider", "bank", "partner", "vendor", "admin",
        "external", "merchant", "supplier", "visitor", "browser", "regulator", "courier",
    ]

    /// Untyped topics get the kinds they got before: the same words, in the same order.
    @Test func dataFlowInferenceMatchesTheOldRules() {
        let texts =
            Self.storeWords + Self.entityWords
            + [
                "", "Orders DB", "Customer", "Fraud check", "Bank ledger", "user logs", "Payment provider",
                "Queue worker", "Admin console", "Ship order", "CUSTOMERS", "orders-db", "Reorder stock", "Logbook",
            ]
        for t in texts {
            #expect(NodeTypeSuggester.dfd(t) == Self.dfdBefore(t), "“\(t)”")
            #expect(NodeTypeSuggester.suggest(t, for: .dfd) == Self.dfdBefore(t), "“\(t)”")
            #expect(NodeTypeSuggester.suggest(t, for: .threatModel) == Self.dfdBefore(t), "“\(t)”")
        }
        var c = Canvas(id: "c1", title: "", type: .dfd, rootText: "Context")
        var undo = UndoStack()
        var kids: [NodeID] = []
        c.edit("x", undo: &undo) { e in
            kids = ["Customer", "Orders DB", "Check out"].map { try! e.addChild(of: e.canvas.root, text: $0) }
        }
        #expect(DiagramCatalog.effectiveType(c.root, in: c) == nil, "the root is the title")
        #expect(kids.map { DiagramCatalog.effectiveType($0, in: c) } == [.entity, .store, .process])
    }

    /// Allowed connections: every flow touches a process; each refused pair keeps its reason.
    @Test func dataFlowConnectionsMatchTheOldRule() throws {
        let p = try #require(DiagramKit.package("dfd"))
        let before: [String: String] = [
            "entity>store": "Entities can’t write to stores directly.",
            "store>entity": "Entities can’t read stores directly.",
            "store>store": "Stores can’t move data between themselves.",
            "entity>entity": "Entities exchange data through a process.",
        ]
        let kinds: [NodeType] = [.entity, .process, .store]
        for a in kinds {
            for b in kinds {
                let pair = "\(a.rawValue)>\(b.rawValue)"
                #expect(p.refusal(from: a, to: b) == before[pair], "\(pair)")
            }
        }
    }

    /// The rules: the five checks with their old severities, run on the data flow diagram and
    /// (borrowed) the threat model, and nowhere else.
    @Test func dataFlowRulesComeFromThePackage() throws {
        let p = try #require(DiagramKit.package("dfd"))
        #expect(p.rules?.provider == DFDRules.id)
        #expect(DFDRules.checkIDs == DFDRules.Rule.allCases.map(\.rawValue))
        let severities = DFDRules.Rule.allCases.map { p.rules?.severity(of: $0.rawValue) }
        #expect(severities == [.error, .error, .error, .warning, .error])
        // The threat model names the same provider and checks in its own package (stage C batch 4).
        let threat = try #require(DiagramKit.package("threatModel"))
        #expect(DiagramDescriptor[.threatModel].ruleSource === threat && DiagramDescriptor[.threatModel].kit === threat)
        #expect(threat.rules?.provider == DFDRules.id && threat.rules?.checks == p.rules?.checks)
        var c = checkoutDFD()
        let v = DFDRules.check(c)
        #expect(v.filter { $0.rule == .touchesProcess }.map(\.severity) == [.error])
        let detail = v.first { $0.rule == .touchesProcess }?.detail ?? ""
        #expect(detail.hasSuffix("Entities can’t write to stores directly."))
        c.type = .threatModel
        #expect(DFDRules.check(c).map(\.id) == v.map(\.id), "the threat model runs the same checks")
        for t in [DiagramType.mindmap, .flowchart, .architecture, .sequence] {
            c.type = t
            #expect(DFDRules.check(c).isEmpty, "\(t.rawValue)")
        }
        var unlabelled = checkoutDFD()
        var undo = UndoStack()
        unlabelled.edit("x", undo: &undo) { e in
            let r = e.canvas.relationships[0].id
            e.updateRelationship(r) { $0.label = "" }
        }
        #expect(DFDRules.check(unlabelled).filter { $0.rule == .labelled }.map(\.severity) == [.warning])
    }

    /// Layout, flows, export, hints, guide and starters.
    @Test func dataFlowTheRestOfThePackage() throws {
        let p = try #require(DiagramKit.package("dfd"))
        #expect(p.layout == .init(structure: .graphRight, direction: "right", rankGap: 120, nodeGap: 56))
        #expect(DiagramType.dfd.defaultStructure == .graphRight)
        var r = Relationship(id: "t:x", from: NodeID("a"), to: NodeID("b"), label: "")
        r.dash = "solid"
        r.width = 1.5
        r.ends = ["none", "filled-arrow"]
        r.labelStyle = "plain"
        var drawn = r
        try #require(p.edgeKinds.first).apply(to: &drawn)
        r.line = "elbow"
        #expect(drawn == r, "the flow the default branch drew")
        #expect(p.export.mermaid == "flowchart")
        #expect(p.hints.map(\.command) == ["topic.addChild", "topic.addSiblingAfter", "view.focus"])
        #expect(p.hints.map(\.label) == ["downstream + flow", "sibling fed by same source", "drill into process"])
        #expect(p.guide?.id == "dfd" && p.guide?.type == .dfd && p.guide?.steps.map(\.id).count == 5)
        #expect(p.starters.map(\.id) == ["dfd", "eventDriven", "dataPipeline"])
    }
}
