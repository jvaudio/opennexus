import Foundation
import Testing

@testable import NexusAgent
@testable import NexusCore
@testable import NexusFormat
@testable import NexusInterchange
@testable import NexusScene

/// M45 (A8): the user's own `git` merges maps topic by topic with `nexus merge-driver`, and
/// diffs them as outlines with `nexus git textconv`, once `nexus git setup` has run. Real
/// Git in a temporary repository, running the `nexus` this package builds.
@MainActor
@Suite(.serialized) struct GitDriverTests {
    static let nexus = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: ".build/debug/nexus").path

    @MainActor struct Repo {
        let dir: URL
        var plan: URL { dir.appending(path: "Launch.nexus", directoryHint: .isDirectory) }

        init() throws {
            dir = FileManager.default.temporaryDirectory.appending(path: "git-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try git("init", "-q", "-b", "main")
            try git("config", "user.name", "Test")
            try git("config", "user.email", "test@example.com")
            try git("config", "commit.gpgsign", "false")
        }

        @discardableResult func git(_ args: String...) throws -> (status: Int32, output: String) {
            try NexusCLI.runGit(args, in: dir)
        }

        func commit(_ message: String) throws {
            try git("add", "-A")
            let r = try git("commit", "-q", "-m", message)
            #expect(r.status == 0, "\(r.output)")
        }

        func read() throws -> DocumentModel { try NexusPackage.read(from: plan) }

        func edit(_ body: (inout CanvasEditor) throws -> Void) throws {
            var doc = try read()
            var e = CanvasEditor(doc.canvases["c1"]!)
            try body(&e)
            doc.canvases["c1"] = e.canvas
            try NexusPackage.write(doc, to: plan)
        }

        func run(_ args: [String]) -> (status: Int32, out: String, err: String) {
            let out = CLITests.Capture()
            let io = NexusCLI.IO(
                out: { out.out.append($0) }, err: { out.err += $0 }, readLine: { nil }, stdoutIsTerminal: false)
            let status = NexusCLI.run(
                args, io: io,
                env: .init(cwd: dir, home: dir, variables: [:], team: nil, executable: GitDriverTests.nexus))
            return (status, String(decoding: out.out, as: UTF8.self), out.err)
        }
    }

    /// The launch plan sample: five main topics with subtopics.
    func launchPlanDocument() -> DocumentModel {
        var c = Canvas(id: "c1", title: "Launch plan", rootText: "Launch plan")
        var undo = UndoStack()
        c.edit("Sample", undo: &undo) { e in
            let tree: [(String, [String])] = [
                ("Positioning", ["Developers", "Teams"]), ("Pricing", ["Free tier", "Pro", "Annual discount"]),
                ("Channels", ["Product Hunt", "Newsletter"]), ("Timeline", ["Beta · Nov", "GA · Jan"]),
                ("Risks", ["Competitor response"]),
            ]
            for (m, subs) in tree {
                let id = try! e.addChild(of: e.canvas.root, text: m)
                for s in subs { try! e.addChild(of: id, text: s) }
            }
        }
        return DocumentModel(canvases: [c])
    }

    func node(_ e: CanvasEditor, _ text: String) -> NodeID { e.canvas.nodes.first { $0.value.text == text }!.key }

    func texts(_ doc: DocumentModel) -> Set<String> { Set(doc.canvases["c1"]!.nodes.values.map(\.text)) }

    /// main and feature each rename a topic and add one; returns the repository on main.
    func branches(sameTopic: Bool = false) throws -> Repo {
        let repo = try Repo()
        try NexusPackage.write(launchPlanDocument(), to: repo.plan)
        try repo.commit("Launch plan")
        try repo.git("checkout", "-q", "-b", "feature")
        try repo.edit { e in
            e.setText(node(e, sameTopic ? "Pricing" : "Channels"), sameTopic ? "Pricing (feature)" : "Go-to-market")
            _ = try e.addChild(of: node(e, "Timeline"), text: "Q3")
        }
        try repo.commit("Feature")
        try repo.git("checkout", "-q", "main")
        try repo.edit { e in
            e.setText(node(e, "Pricing"), sameTopic ? "Pricing (main)" : "Pricing model")
            _ = try e.addChild(of: node(e, "Risks"), text: "Churn")
        }
        try repo.commit("Main")
        return repo
    }

    @Test func differentTopicsMergeCleanlyWhereGitAloneConflicts() throws {
        #expect(FileManager.default.isExecutableFile(atPath: Self.nexus), "swift build makes \(Self.nexus)")
        let repo = try branches()
        // Plain Git: both branches added a topic, so the canvas file conflicts.
        #expect(try repo.git("merge", "--no-edit", "feature").status != 0)
        try repo.git("merge", "--abort")

        #expect(repo.run(["git", "setup"]).status == 0)
        try repo.commit("Set up OpenNexus merges")
        let r = try repo.git("merge", "--no-edit", "feature")
        #expect(r.status == 0, "\(r.output)")
        let doc = try repo.read()
        #expect(texts(doc).isSuperset(of: ["Go-to-market", "Q3", "Pricing model", "Churn"]))
        #expect(!texts(doc).contains("Channels") && !texts(doc).contains("Pricing"))
        #expect(doc.canvases["c1"]!.validate().isEmpty)
        #expect(repo.run(["validate", "Launch.nexus"]).status == 0)
        // Written as the app writes it.
        let file = try Data(contentsOf: repo.plan.appending(path: "canvases/c1.json"))
        #expect(file == CanonicalJSON.data(doc.canvases["c1"]!.json))
    }

    @Test func theSameTopicExitsWithTheClash() throws {
        let repo = try branches(sameTopic: true)
        #expect(repo.run(["git", "setup"]).status == 0)
        try repo.commit("Set up OpenNexus merges")
        let r = try repo.git("merge", "--no-edit", "feature")
        #expect(r.status != 0)
        #expect(r.output.contains("canvases/c1.json: both branches changed “Pricing (main)”"), "\(r.output)")
        let unmerged = try repo.git("diff", "--name-only", "--diff-filter=U").output
        #expect(unmerged.contains("Launch.nexus/canvases/c1.json"))
        // This branch's side is in the file, with everything else merged.
        let doc = try repo.read()
        #expect(
            texts(doc).isSuperset(of: ["Pricing (main)", "Q3", "Churn"]) && !texts(doc).contains("Pricing (feature)"))
    }

    @Test func setupIsIdempotent() throws {
        let repo = try Repo()
        let first = repo.run(["git", "setup"])
        #expect(first.status == 0 && first.out.contains("Added 6 lines"))
        let attributes = try String(contentsOf: repo.dir.appending(path: ".gitattributes"), encoding: .utf8)
        let second = repo.run(["git", "setup"])
        #expect(second.status == 0 && second.out.contains("Already set up"))
        #expect(try String(contentsOf: repo.dir.appending(path: ".gitattributes"), encoding: .utf8) == attributes)
        let driver = try repo.git("config", "--get-all", "merge.nexus.driver").output
        #expect(driver == "\(Self.nexus) merge-driver %O %A %B %P\n")
        #expect(try repo.git("config", "--get-all", "diff.nexus.textconv").output == "\(Self.nexus) git textconv\n")
        // Lines already there are kept, not repeated.
        try Data("*.png binary\n**/*.nexus/theme.json merge=nexus".utf8).write(
            to: repo.dir.appending(path: ".gitattributes"))
        #expect(repo.run(["git", "setup"]).out.contains("Added 5 lines"))
        let lines = try String(contentsOf: repo.dir.appending(path: ".gitattributes"), encoding: .utf8)
            .split(separator: "\n")
        #expect(lines.first == "*.png binary" && lines.filter { $0.contains("theme.json") }.count == 1)
        // Outside a repository it says so.
        let outside = FileManager.default.temporaryDirectory.appending(path: "nogit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let out = CLITests.Capture()
        let status = NexusCLI.run(
            ["git", "setup"],
            io: .init(out: { out.out.append($0) }, err: { out.err += $0 }, readLine: { nil }, stdoutIsTerminal: false),
            env: .init(cwd: outside, home: outside, variables: [:], team: nil))
        #expect(status == 64 && out.err.contains("not in a Git repository"))
    }

    @Test func diffsReadAsOutlines() throws {
        let repo = try Repo()
        try NexusPackage.write(launchPlanDocument(), to: repo.plan)
        let canvas = try Data(contentsOf: repo.plan.appending(path: "canvases/c1.json"))
        let outline = NexusCLI.textconv(canvas)
        #expect(outline.hasPrefix("# Launch plan\nLaunch plan\nPositioning (under Launch plan)\n"))
        #expect(outline.contains("\nPro (under Pricing)\n"))
        #expect(repo.run(["git", "setup"]).status == 0)
        try repo.commit("Launch plan")
        try repo.edit { e in
            let q3 = try e.addChild(of: node(e, "Timeline"), text: "Q3")
            e.update(q3) { $0.note = Note(format: "plain", text: "Board review\nand more") }
        }
        let diff = try repo.git("diff", "--", "Launch.nexus/canvases/c1.json").output
        #expect(diff.contains("+Q3 (under Timeline) · note: Board review"), "\(diff)")
        // A single-file document reads the same way.
        let json = Data(DocumentJSON.export(launchPlanDocument()).utf8)
        #expect(NexusCLI.textconv(json).contains("Risks (under Launch plan)"))
    }

    @Test func manifestsAndSingleFilesMergeToo() throws {
        let base = launchPlanDocument()
        var mine = base
        mine.canvases["c2"] = Canvas(id: "c2", title: "Roadmap", rootText: "Roadmap")
        mine.canvasOrder.append("c2")
        var theirs = base
        theirs.canvases["c3"] = Canvas(id: "c3", title: "Team", rootText: "Team")
        theirs.canvasOrder.append("c3")
        theirs.manifestExtra["documentID"] = .string("doc-1")
        let files = { (d: DocumentModel) in NexusPackage.files(for: d)["manifest.json"]! }
        let m = try NexusCLI.mergeFile(
            "Launch.nexus/manifest.json", base: files(base), mine: files(mine), theirs: files(theirs))
        #expect(m.clashes.isEmpty)
        let manifest = try CanonicalJSON.parse(m.data).objectValue!
        #expect(manifest["canvases"] == JSONValue.array([.string("c1"), .string("c2"), .string("c3")]))
        #expect(manifest["documentID"] == JSONValue.string("doc-1"))

        // .nexusjson: one rename on each side.
        func json(_ edit: (inout CanvasEditor) -> Void) -> Data {
            var d = base
            var e = CanvasEditor(d.canvases["c1"]!)
            edit(&e)
            d.canvases["c1"] = e.canvas
            return Data(DocumentJSON.export(d).utf8)
        }
        let a = json { e in e.setText(node(e, "Pricing"), "Prices") }
        let b = json { e in e.setText(node(e, "Risks"), "Open risks") }
        let j = try NexusCLI.mergeFile(
            "Launch.nexusjson", base: Data(DocumentJSON.export(base).utf8), mine: a, theirs: b)
        #expect(j.clashes.isEmpty)
        let merged = try DocumentJSON.parse(j.data, name: "Launch.nexusjson")
        #expect(texts(merged).isSuperset(of: ["Prices", "Open risks"]))
        let clash = try NexusCLI.mergeFile(
            "Launch.nexusjson", base: Data(DocumentJSON.export(base).utf8), mine: a,
            theirs: json { e in e.setText(node(e, "Pricing"), "Cost") })
        #expect(clash.clashes == ["“Prices”"])
    }

    /// OPN-558, OPN-559: two branches of a single-file document. The merge has the AI lock that either of them has,
    /// whether or not they started with it, and the chats of both.
    @Test(arguments: [true, false], [true, false])
    func aSingleFilesMergeKeepsTheLockAndTheChats(_ isTheirs: Bool, _ wasLocked: Bool) throws {
        var base = launchPlanDocument()
        base.aiLocalOnly = wasLocked
        func branch(_ name: String, _ isLocked: Bool) -> Data {
            var d = base
            d.canvases["c1"]?.title = name == "mine" ? "Mine" : "Launch plan"
            d.aiLocalOnly = isLocked
            var chat = AIChat(id: name, title: name)
            chat.messages = [AIMessage(role: "user", text: name)]
            d.chats = [chat]
            return Data(DocumentJSON.export(d).utf8)
        }
        let merged = try NexusCLI.mergeFile(
            "Launch.nexusjson", base: Data(DocumentJSON.export(base).utf8), mine: branch("mine", !isTheirs),
            theirs: branch("theirs", isTheirs))
        let doc = try DocumentJSON.parse(merged.data, name: "Launch.nexusjson")
        #expect(doc.aiLocalOnly && doc.chats.map(\.id) == ["mine", "theirs"] && merged.clashes.isEmpty)
    }

    /// OPN-548, D937: Git merges a package one file at a time. A canvas or a manifest that both branches changed has
    /// the lock if either branch's does, also when the other turned it off.
    @Test func aMergedCanvasKeepsTheLock() throws {
        func canvas(_ title: String, _ isLocked: Bool, _ topic: String) throws -> Data {
            var d = DocumentModel(canvases: [Canvas(id: "c1", title: title, rootText: topic)])
            d.aiLocalOnly = isLocked
            return try #require(NexusPackage.files(for: d)["canvases/c1.json"])
        }
        let cases: [(base: Bool, mine: Bool, theirs: Bool, isLocked: Bool)] = [
            (false, false, true, true), (false, true, false, true), (true, true, false, true),
            (true, false, true, true), (true, false, false, false), (false, false, false, false),
        ]
        for c in cases {
            let merged = try NexusCLI.mergeFile(
                "Launch.nexus/canvases/c1.json", base: canvas("Plan", c.base, "Plan"),
                mine: canvas("Mine", c.mine, "Plan"), theirs: canvas("Plan", c.theirs, "Theirs"))
            #expect(merged.clashes.isEmpty, "\(c)")
            let json = try CanonicalJSON.parse(merged.data)
            #expect(json["ai"] == (c.isLocked ? ["localOnly": true] : nil), "\(c)")
            #expect(json["title"] == "Mine", "\(c)")
            func manifest(_ id: String, _ isLocked: Bool) throws -> Data {
                var d = DocumentModel(canvases: [Canvas(id: "c1", title: "Plan"), Canvas(id: CanvasID(id), title: id)])
                d.aiLocalOnly = isLocked
                return try #require(NexusPackage.files(for: d)["manifest.json"])
            }
            let both = try NexusCLI.mergeFile(
                "Launch.nexus/manifest.json", base: manifest("c2", c.base), mine: manifest("c3", c.mine),
                theirs: manifest("c4", c.theirs))
            #expect(both.clashes.isEmpty, "\(c)")
            #expect(try CanonicalJSON.parse(both.data)["ai"] == json["ai"], "\(c)")
        }
    }

    static func chat(_ id: String, _ texts: String...) -> AIChat {
        var chat = AIChat(id: id, title: "Chat")
        chat.messages = texts.map { AIMessage(role: "user", text: $0) }
        return chat
    }

    static func chatsFile(_ isLocked: Bool, _ chats: [AIChat]) throws -> Data {
        var d = DocumentModel(canvases: [Canvas(id: "c1", title: "Plan", rootText: "Plan")])
        d.aiLocalOnly = isLocked
        d.chats = chats
        return try #require(NexusPackage.files(for: d)["ai/chats.json"])
    }

    /// A package's chats: both branches' are there, one that went on in each of them as two, as in any merge (D891), and
    /// the file has the lock if either branch's has (D937).
    @Test(arguments: [true, false], [true, false]) func aPackagesChatsMerge(_ mine: Bool, _ theirs: Bool) throws {
        let merged = try NexusCLI.mergeFile(
            "Launch.nexus/ai/chats.json", base: Self.chatsFile(true, [Self.chat("a", "Asked")]),
            mine: Self.chatsFile(mine, [Self.chat("a", "Asked", "Mine"), Self.chat("b", "New")]),
            theirs: Self.chatsFile(theirs, [Self.chat("a", "Asked", "Theirs")]))
        #expect(merged.clashes.isEmpty)
        let json = try CanonicalJSON.parse(merged.data)
        #expect(json["ai"] == (mine || theirs ? ["localOnly": true] : nil))
        guard case .array(let chats)? = json["chats"] else { Issue.record("no chats"); return }
        let read = try chats.map { try AIChat(json: $0, path: "chats") }
        let texts = read.map { $0.messages.map(\.text) }
        #expect(texts == [["Asked", "Mine"], ["New"], ["Asked", "Theirs"]] && Set(read.map(\.id)).count == 3)
        #expect(merged.data == (try Self.chatsFile(mine || theirs, read)), "as the app writes it")
    }

    /// What else the chats file says stays, as in the manifest: a later version's keys, and why it's locked.
    @Test func aPackagesChatsKeepTheRestOfTheirFile() throws {
        func file(_ chat: String, _ more: [String: JSONValue], ai: [String: JSONValue]) throws -> Data {
            var file = try #require(
                try CanonicalJSON.parse(Self.chatsFile(false, [Self.chat(chat, "Asked")])).objectValue)
            file.merge(more) { $1 }
            file["ai"] = .object(ai)
            return CanonicalJSON.data(.object(file))
        }
        func merge(_ base: Data?, _ mine: Data, _ theirs: Data) throws -> (JSONValue, [String]) {
            let m = try NexusCLI.mergeFile("Launch.nexus/ai/chats.json", base: base, mine: mine, theirs: theirs)
            return (try CanonicalJSON.parse(m.data), m.clashes)
        }
        let why: [String: JSONValue] = ["localOnly": .bool(true), "localOnlyReason": .string("Contract")]
        let base = try file("a", ["later": .string("kept")], ai: why)
        let mine = try file("b", ["later": .string("kept"), "ours": .number(1)], ai: why)
        let theirs = try file("c", ["later": .string("kept"), "theirs": .number(2)], ai: why)
        for base in [base, nil] {
            let (json, clashes) = try merge(base, mine, theirs)
            #expect(json["later"] == .string("kept") && json["ours"] == .number(1) && json["theirs"] == .number(2))
            #expect(json["ai"] == .object(why) && clashes.isEmpty)
        }
        // The lock is the document's, and no clash, however each branch says it.
        let off = try file("c", ["later": .string("kept")], ai: ["localOnly": .bool(false)])
        let more = try file("b", ["later": .string("kept")], ai: why.merging(["later": .number(3)]) { $1 })
        let (json, clashes) = try merge(base, more, off)
        #expect(AILock.isOn(json["ai"]) && json["ai"]?["later"] == .number(3) && clashes.isEmpty)
        // Both changed the same key: this branch's is kept, and it's said.
        let one = try file("b", ["later": .string("one")], ai: why)
        let two = try file("c", ["later": .string("two")], ai: why)
        let (kept, said) = try merge(base, one, two)
        #expect(kept["later"] == .string("one") && said == ["chats.later"])
    }

    /// With Git itself: one branch turns the lock off, and the other goes on with a chat under it.
    @Test func gitMergesAPackagesChatsUnderTheirLock() throws {
        let repo = try Repo()
        func save(_ body: (inout DocumentModel) -> Void) throws {
            var doc = try repo.read()
            body(&doc)
            try NexusPackage.write(doc, to: repo.plan)
        }
        var plan = launchPlanDocument()
        plan.aiLocalOnly = true
        plan.chats = [Self.chat("a", "Asked")]
        try NexusPackage.write(plan, to: repo.plan)
        #expect(repo.run(["git", "setup"]).status == 0)
        try repo.commit("Launch plan")
        try repo.git("checkout", "-q", "-b", "feature")
        try save { $0.chats = [Self.chat("a", "Asked", "On feature")] }
        try repo.commit("Feature")
        try repo.git("checkout", "-q", "main")
        try save {
            $0.aiLocalOnly = false
            $0.chats.append(Self.chat("b", "On main"))
        }
        try repo.commit("Main")
        let r = try repo.git("merge", "--no-edit", "feature")
        #expect(r.status == 0, "\(r.output)")
        let doc = try repo.read()
        #expect(doc.aiLocalOnly)
        #expect(doc.chats.map { $0.messages.map(\.text) } == [["Asked", "On feature"], ["On main"]])
    }

    /// A repository that was set up before chats were merged this way: a merge says what to do, once for each file it's
    /// run for, and changes no file of the person's. Set up again, it says nothing.
    @Test func aMergeSaysToSetUpAgain() throws {
        let repo = try branches()
        #expect(repo.run(["git", "setup"]).status == 0)
        let file = repo.dir.appending(path: ".gitattributes")
        let now = try String(contentsOf: file, encoding: .utf8)
        let before = now.split(separator: "\n").filter { !$0.contains("chats.json") }.joined(separator: "\n") + "\n"
        try Data(before.utf8).write(to: file)
        try repo.commit("Set up earlier")
        let r = try repo.git("merge", "--no-edit", "feature")
        #expect(r.status == 0 && r.output.contains("Run “nexus git setup” again"), "\(r.output)")
        #expect(try String(contentsOf: file, encoding: .utf8) == before)
        try repo.git("reset", "-q", "--hard", "HEAD^")
        #expect(repo.run(["git", "setup"]).out.contains("Added 1 line"))
        try repo.commit("Set up again")
        #expect(try !repo.git("merge", "--no-edit", "feature").output.contains("nexus git setup"))
    }
}
