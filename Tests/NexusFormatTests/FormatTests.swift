import Foundation
import Testing

@testable import NexusCore
@testable import NexusFormat

/// Loads a fixture package directory as relative path → bytes.
func fixtureFiles(_ name: String) throws -> [String: Data] {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "nexus", subdirectory: "Fixtures"))
    return try readTree(url)
}

func readTree(_ url: URL) throws -> [String: Data] {
    var out: [String: Data] = [:]
    let fm = FileManager.default
    let base = url.standardizedFileURL.path
    let e = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [])!
    for case let f as URL in e {
        guard try f.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
        let rel = String(f.standardizedFileURL.path.dropFirst(base.count + 1))
        out[rel] = try Data(contentsOf: f)
    }
    return out
}

func launchPlanDocument() -> DocumentModel {
    var c = Canvas(id: "c1", title: "Launch plan", rootText: "Launch plan")
    var undo = UndoStack()
    c.edit("Sample", undo: &undo) { e in
        let tree: [(String, [String])] = [
            ("Positioning", ["Developers", "Teams"]),
            ("Pricing", ["Free tier", "Pro", "Annual discount"]),
            ("Channels", ["Product Hunt", "Newsletter"]),
            ("Timeline", ["Beta · Nov", "GA · Jan"]),
            ("Risks", ["Competitor response"]),
        ]
        var mains: [NodeID] = []
        for (main, subs) in tree {
            let m = try! e.addChild(of: e.canvas.root, text: main)
            mains.append(m)
            for s in subs { try! e.addChild(of: m, text: s) }
        }
        e.connect(mains[2], to: mains[3], label: "drives")
        e.update(mains[0]) {
            $0.markers = ["priority-1"]
            $0.labels = ["Q4"]
            $0.todo = Todo(done: false)
            $0.note = Note(text: "Who is this for?\n\n- Developers\n- Teams")
            $0.link = "https://example.com/brief"
        }
        e.update(mains[4]) { $0.folded = true }
        e.addFloating(at: CanvasPoint(x: -420, y: 180.5), text: "Launch event")
    }
    var flow = Canvas(id: "c2", title: "Rollout flow", type: .flowchart, rootText: "Start")
    flow.edit("Sample", undo: &undo) { e in
        let a = try! e.addChild(of: e.canvas.root, text: "Build")
        try! e.addChild(of: a, text: "Ship?")
    }
    return DocumentModel(canvases: [c, flow], theme: ["name": "classic"])
}

/// A small plan with every M11 task field, a dependency of each kind and a custom
/// work calendar (the TaskPlan golden).
func taskPlanDocument() -> DocumentModel {
    var c = Canvas(id: "c1", title: "Release plan", rootText: "Release 2.0")
    var undo = UndoStack()
    c.edit("Sample", undo: &undo) { e in
        let phase = try! e.addChild(of: e.canvas.root, text: "Build")
        let design = try! e.addChild(of: phase, text: "Design")
        let code = try! e.addChild(of: phase, text: "Code")
        let docs = try! e.addChild(of: phase, text: "Docs")
        let launch = try! e.addChild(of: e.canvas.root, text: "Launch")
        e.updateTask(design) {
            $0.start = TaskDate("2026-11-02")
            $0.due = TaskDate("2026-11-06")
            $0.owner = "Ana"
            $0.done = true
        }
        e.updateTask(code) {
            $0.start = TaskDate("2026-11-09")
            $0.due = TaskDate("2026-11-20")
            $0.owner = "Sam, Lee"
            $0.progress = 40
        }
        e.updateTask(docs) { $0.start = TaskDate("2026-11-10") }
        e.updateTask(launch) { $0.due = TaskDate("2026-11-24") }
        e.update(code) { $0.priority = 1 }
        try! e.addDependency(code, on: design)
        try! e.addDependency(docs, on: code, type: .startToStart, lag: 1)
        try! e.addDependency(launch, on: code, type: .finishToStart, lag: 1)
        try! e.addDependency(launch, on: docs, type: .finishToFinish)
        e.updateMeta {
            $0.schedule.holidays = [TaskDate("2026-11-26")!]
            $0.schedule.workdays = [1, 2, 3, 4, 5]
        }
    }
    return DocumentModel(canvases: [c], theme: ["name": "classic"])
}

/// A reviewed map (M14): comments on two topics, one with an unknown key and one
/// without a date (the Review golden).
func reviewDocument() -> DocumentModel {
    var c = Canvas(id: "c1", title: "Pricing review", rootText: "Pricing")
    var undo = UndoStack()
    c.edit("Sample", undo: &undo) { e in
        let annual = try! e.addChild(of: e.canvas.root, text: "Annual tier")
        let pro = try! e.addChild(of: e.canvas.root, text: "Pro")
        e.update(annual) {
            $0.markers = ["priority-1", "flag-red"]
            $0.comments = [
                TopicComment(author: "Ana", date: "2026-10-20T14:03:00Z", text: "Drop it?"),
                TopicComment(author: "Sam", date: "2026-10-20T16:30:05+02:00", text: "Keep it,\nbut discount it."),
            ]
        }
        e.update(pro) {
            var c = TopicComment(author: "Lee", date: "", text: "Check margins")
            c.extra["resolved"] = true
            $0.comments = [c]
            $0.labels = ["Q4"]
        }
        e.updateMeta {
            $0.legend = Legend(position: CanvasPoint(x: 320, y: -140.5), markers: ["flag-red": "Blocked"])
        }
    }
    return DocumentModel(canvases: [c], theme: ["name": "classic"])
}

@Suite struct FormatTests {
    /// What `JSONDecoder` makes of a text, or the kind of error it refuses it with and its words, and what
    /// `CanonicalJSON.parse` does. Not all an error can say of itself: what is under it holds a dictionary, which is
    /// written in any order.
    static func both(_ data: Data) -> (decoder: String, parse: String) {
        func say(_ body: () throws -> JSONValue) -> String {
            do {
                return "\(try body())"
            } catch let error as DecodingError {
                switch error {
                case .dataCorrupted(let c): return "corrupted: \(c.debugDescription)"
                case .typeMismatch(_, let c): return "mismatch: \(c.debugDescription)"
                case .valueNotFound(_, let c): return "no value: \(c.debugDescription)"
                case .keyNotFound(_, let c): return "no key: \(c.debugDescription)"
                @unknown default: return "\(error)"
                }
            } catch { return "\(error)" }
        }
        // Compared as values, not as text: a dictionary is written in any order.
        let a = Result { try JSONDecoder().decode(JSONValue.self, from: data) }
        let b = Result { try CanonicalJSON.parse(data) }
        if case .success(let x) = a, case .success(let y) = b { return x == y ? ("same", "same") : ("\(x)", "\(y)") }
        return (say { try a.get() }, say { try b.get() })
    }

    /// `CanonicalJSON.parse` reads without calling itself for each level (OPN-499), and gives what
    /// `JSONDecoder` does, or refuses it in the same words.
    @Test func parsesAsTheDecoderDoes() throws {
        let deep: String = Self.levels(100)
        let texts: [String] = [
            "null", "true", " false ", "0", "-0", "-0.0", "1.5e3", "1E+2", "1e-7", "123456789012345678901234567890",
            "9007199254740993", "2147483648", "999999999999999",
            "0.1", "1e308", "1e309", "-1e999", "1e-400", "4.9e-324", "\"\"", "\"a\\n\\u00e9\\/\"",
            "\"\\ud83d\\ude00\"", "\"\\ud83d\"", "\"\\ude00x\"", "\"\\u0000\"", "\"日本\"", "[]", "{}",
            "[1,[2,[]],{\"a\":[null]}]",
            "{\"a\":1,\"a\":2}", "{\"a\":{\"b\":1e999}}", "[1,\"\\ud800\"]", "{\"\\ud800\":1}",
            "{\"é\":1,\"e\\u0301\":2}", "",
            " ", "[1,]", "[,1]", "{\"a\":1,}", "{a:1}", "{\"a\" 1}", "[1 2]", "01", "1.", ".5", "+1", "1e", "-", "tru",
            "nul",
            "\"a", "\"\t\"", "\"a\nb\"", "\"\\x\"", "\"\\u12\"", "[", "]", "{", "[1", "{\"a\":", "[]x", "[] []",
            "// c\n1", "NaN",
            "'a'", deep, "[[1e999]]",
        ]
        for text in texts {
            let (decoder, parse) = Self.both(Data(text.utf8))
            #expect(decoder == parse, "\(text)")
        }
        let wide = "{\"é日\":[1,\"😀\"]}"
        let little: [UInt8] = Self.utf16(wide, bigEndian: false)
        let big: [UInt8] = Self.utf16(wide, bigEndian: true)
        var long: [UInt8] = []
        for scalar in wide.unicodeScalars {
            var value: UInt32 = scalar.value
            for _ in 0..<4 {
                long.append(UInt8(truncatingIfNeeded: value))
                value >>= 8
            }
        }
        // Each a mark, or none, and what comes after it.
        let none: [UInt8] = []
        let parts: [(mark: [UInt8], rest: [UInt8])] = [
            (mark: [0xEF, 0xBB, 0xBF], rest: [UInt8](wide.utf8)),
            (mark: [0xFF, 0xFE], rest: little),
            (mark: [0xFE, 0xFF], rest: big),
            (mark: none, rest: little),
            (mark: none, rest: big),
            (mark: none, rest: long),
            (mark: [0xFF, 0xFE, 0, 0], rest: long),
            (mark: none, rest: [0x22, 0xFF, 0x22]),
            (mark: none, rest: [0x22, 0xC3, 0x22]),
            (mark: none, rest: [0x5B, 0x22, 0xED, 0xA0, 0x80, 0x22, 0x5D]),
            (mark: none, rest: [0x7B, 0x22, 0xFF, 0x22, 0x3A, 0x31, 0x7D]),
            (mark: none, rest: [0, 0]),
        ]
        for part in parts {
            var data = Data(part.mark)
            data.append(contentsOf: part.rest)
            let (decoder, parse) = Self.both(data)
            #expect(decoder == parse, "\(Array(data))")
        }
    }

    /// `open` `n` times, `middle`, and `close` as often.
    static func levels(_ n: Int, _ open: String = "[", _ middle: String = "", _ close: String = "]") -> String {
        var text = String(repeating: open, count: n)
        text += middle
        text += String(repeating: close, count: n)
        return text
    }

    /// A text's bytes in UTF-16, without a mark.
    static func utf16(_ text: String, bigEndian: Bool) -> [UInt8] {
        var bytes: [UInt8] = []
        for unit in text.utf16 {
            let high = UInt8(truncatingIfNeeded: unit >> 8)
            let low = UInt8(truncatingIfNeeded: unit)
            bytes.append(bigEndian ? high : low)
            bytes.append(bigEndian ? low : high)
        }
        return bytes
    }

    /// As deep as the decoder reads, on the stack a thread has that isn't the main one.
    @Test func parsesDeepOnASmallStack() throws {
        final class Box: @unchecked Sendable { var answers: [String] = [] }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            for n in [100, 256, 500, 5_000] {
                for (open, close) in [("[", "]"), ("{\"a\":", "}")] {
                    let text = FormatTests.levels(n, open, "1", close)
                    var depth = 0
                    do {
                        var left = [try CanonicalJSON.parse(Data(text.utf8))]
                        while let v = left.popLast() {
                            depth += 1
                            if let list = v.arrayValue {
                                left += list
                            } else if let object = v.objectValue {
                                left += Array(object.values)
                            }
                        }
                    } catch { depth = "\(error)".contains("not valid JSON") ? -1 : -2 }
                    box.answers.append("\(n) \(depth)")
                }
            }
            done.signal()
        }
        thread.stackSize = 512 << 10
        thread.start()
        done.wait()
        let expected: [String] = [
            "100 101", "100 101", "256 257", "256 257", "500 501", "500 501", "5000 -1", "5000 -1",
        ]
        #expect(box.answers == expected)
    }

    /// What `parse` answers on a stack of 512 KB: "read", or the words it refuses in.
    static func answers(_ texts: [Data]) -> [String] {
        final class Box: @unchecked Sendable { var answers: [String] = [] }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            for text in texts {
                do {
                    _ = try CanonicalJSON.parse(text)
                    box.answers.append("read")
                } catch DecodingError.dataCorrupted(let c) {
                    box.answers.append(c.debugDescription)
                } catch { box.answers.append("\(error)") }
            }
            done.signal()
        }
        thread.stackSize = 512 << 10
        thread.start()
        done.wait()
        return box.answers
    }

    /// `JSONDecoder` itself crashes on a text that ends with the bracket that opens its 513th level, so nothing nested
    /// deeper than the 512 it reads gets to it.
    static func openBrackets() {
        let deep = "The given data was not valid JSON: it is nested too deep to be read."
        let broken = "The given data was not valid JSON."
        for open in ["[", "{\"a\":"] {
            for n in [512, 513, 514, 100_000] {
                let text = String(repeating: open, count: n)
                let wide = Data(utf16(text, bigEndian: false))
                let expected: String = n > 512 ? deep : broken
                let made: [String] = answers([Data(text.utf8), wide])
                let wanted: [String] = [expected, expected]
                #expect(made == wanted, "\(n) of \(open)")
            }
        }
        // The last bracket may come after lists that are closed, and brackets in a text are none.
        var shut = "[[\"]]]]\",\"\\\"]]\"],"
        shut += String(repeating: "[", count: 512)
        let ofShut: [String] = answers([Data(shut.utf8)])
        #expect(ofShut == [deep])
        let brackets = String(repeating: "[{", count: 2_000)
        let inText: String = "[\"\(brackets)\\\"\(brackets)\"]"
        let ofBrackets: [String] = answers([Data(inText.utf8)])
        #expect(ofBrackets == ["read"])
        let closed: [(Int, String)] = [(512, "read"), (513, deep)]
        for (n, answer) in closed {
            let made: [String] = answers([Data(levels(n).utf8)])
            #expect(made == [answer], "\(n), closed")
        }
    }

    @Test func openBracketsAreRefused() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { FormatTests.openBrackets() }
        #else
        Self.openBrackets()
        #endif
    }

    /// What the reader leaves to the decoder (here a number too large) goes there only when it isn't deep, and a text
    /// with closing brackets in it doesn't make it look less deep than it is.
    static func hiddenDepth() {
        let pairs: [(String, String)] = [("[\"]\",", "]"), ("{\"}\":0,\"a\":", "}")]
        for (open, close) in pairs {
            let text: String = levels(500, open, "1e999", close)
            let made: [String] = answers([Data(text.utf8)])
            #expect(made == ["The given data was not valid JSON."], "\(open)")
        }
    }

    @Test func aTextDoesntHideHowDeepAFileIs() async throws {
        #if os(macOS) && compiler(>=6.2)
        await #expect(processExitsWith: .success) { FormatTests.hiddenDepth() }
        #else
        Self.hiddenDepth()
        #endif
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REGENERATE_FIXTURES"] == "1"))
    func regenerateReviewFixture() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Review.nexus")
        try? FileManager.default.removeItem(at: dir)
        try NexusPackage.write(reviewDocument(), to: dir)
    }

    /// M14: comments and the legend round-trip byte-identically (dates as written, unknown
    /// keys kept) and match the schema.
    @Test func reviewGoldenRoundTrips() throws {
        let files = try fixtureFiles("Review")
        let doc = try NexusPackage.read(files: files)
        let out = NexusPackage.files(for: doc)
        #expect(out.keys.sorted() == files.keys.sorted())
        for (path, data) in files { #expect(out[path] == data, "\(path) changed on round trip") }
        for (path, data) in NexusPackage.files(for: reviewDocument()) where files[path] != nil {
            #expect(files[path] == data, "\(path) differs from the golden fixture")
        }
        let issues = SchemaValidator.bundled.validate(package: files)
        #expect(issues.isEmpty, "\(issues)")
        let c = try #require(doc.canvases["c1"])
        let annual = try #require(c.nodes.values.first { $0.text == "Annual tier" })
        #expect(annual.comments[1].date == "2026-10-20T16:30:05+02:00")
        #expect(annual.comments[1].instant == Date(timeIntervalSince1970: 1_792_506_605))
        let pro = try #require(c.nodes.values.first { $0.text == "Pro" })
        #expect(pro.comments[0].extra["resolved"] == true)
        let json = String(decoding: try #require(files["canvases/c1.json"]), as: UTF8.self)
        #expect(!json.contains("\"date\": \"\""), "an unknown date is omitted")
        #expect(c.legend == Legend(position: CanvasPoint(x: 320, y: -140.5), markers: ["flag-red": "Blocked"]))
        #expect(c.legendContents.markers == ["priority-1", "flag-red"] && c.legendContents.labels == ["Q4"])
        #expect(try NexusPackage.read(files: try fixtureFiles("LaunchPlan")).canvases["c1"]?.legend == nil)
    }

    @Test func schemaRejectsBadLegends() {
        let v = SchemaValidator.bundled
        func canvas(_ legend: JSONValue) -> JSONValue {
            [
                "id": "c1", "type": "mindmap", "root": "n1",
                "nodes": ["n1": ["text": "a", "kind": "root", "children": []]],
                "legend": legend,
            ]
        }
        #expect(
            v.validate(canvas(["visible": true, "markers": ["flag-red": "Blocked"]]), definition: "canvas").isEmpty)
        #expect(!v.validate(canvas(["visible": "yes"]), definition: "canvas").isEmpty)
        #expect(!v.validate(canvas(["markers": ["flag-red": 3]]), definition: "canvas").isEmpty)
        #expect(throws: (any Error).self) {
            try Legend(json: ["markers": ["flag-red": 3]], path: "legend")
        }
    }

    @Test func schemaRejectsBadComments() {
        let v = SchemaValidator.bundled
        func node(_ comment: JSONValue) -> JSONValue {
            ["text": "a", "kind": "topic", "children": [], "comments": [comment]]
        }
        #expect(
            v.validate(node(["author": "Ana", "text": "ok", "date": "2026-10-20T14:03:00Z"]), definition: "node")
                .isEmpty)
        #expect(!v.validate(node(["author": "Ana", "text": "ok", "date": "20/10/2026"]), definition: "node").isEmpty)
        #expect(!v.validate(node(["author": "Ana"]), definition: "node").isEmpty)
        #expect(
            TopicComment(author: "", at: Date(timeIntervalSince1970: 1_792_504_980.7), text: "").date
                == "2026-10-20T14:03:00Z")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["REGENERATE_FIXTURES"] == "1"))
    func regenerateTaskPlanFixture() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/TaskPlan.nexus")
        try? FileManager.default.removeItem(at: dir)
        try NexusPackage.write(taskPlanDocument(), to: dir)
    }

    /// M11: task fields round-trip byte-identically and match the schema.
    @Test func taskPlanGoldenRoundTrips() throws {
        let files = try fixtureFiles("TaskPlan")
        let doc = try NexusPackage.read(files: files)
        let out = NexusPackage.files(for: doc)
        #expect(out.keys.sorted() == files.keys.sorted())
        for (path, data) in files { #expect(out[path] == data, "\(path) changed on round trip") }
        for (path, data) in NexusPackage.files(for: taskPlanDocument()) where files[path] != nil {
            #expect(files[path] == data, "\(path) differs from the golden fixture")
        }
        let issues = SchemaValidator.bundled.validate(package: files)
        #expect(issues.isEmpty, "\(issues)")
        let c = try #require(doc.canvases["c1"])
        #expect(c.schedule.holidays == [TaskDate("2026-11-26")!])
        #expect(TaskSchedule(c).violations.isEmpty)
    }

    @Test func schemaRejectsBadTaskFields() {
        let v = SchemaValidator.bundled
        let node: JSONValue = ["text": "a", "kind": "topic", "children": [], "todo": ["done": false, "start": "2/11"]]
        #expect(!v.validate(node, definition: "node").isEmpty)
        let dep: JSONValue = [
            "text": "a", "kind": "topic", "children": [],
            "todo": ["done": false, "after": [["task": "n1", "type": "XY"]]],
        ]
        #expect(!v.validate(dep, definition: "node").isEmpty)
    }

    /// Set REGENERATE_FIXTURES=1 to rewrite the golden fixture after an intended format change.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["REGENERATE_FIXTURES"] == "1"))
    func regenerateFixture() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/LaunchPlan.nexus")
        try? FileManager.default.removeItem(at: dir)
        try NexusPackage.write(launchPlanDocument(), to: dir)
    }

    @Test func goldenRoundTripIsByteIdentical() throws {
        let files = try fixtureFiles("LaunchPlan")
        let doc = try NexusPackage.read(files: files)
        let out = NexusPackage.files(for: doc)
        #expect(out.keys.sorted() == files.keys.sorted())
        for (path, data) in files {
            #expect(out[path] == data, "\(path) changed on round trip")
        }
    }

    /// M48's A2: a document 0.3 wrote (built from the v0.3 tag), with `/math` topics,
    /// inline formulas, `\$`, prices and a note with formulas, reads and writes back byte
    /// for byte. The package's `.gitignore` gains the viewer copy's `render/` (M43, D314).
    @Test func mathFromV03RoundTrips() throws {
        let files = try fixtureFiles("MathV03")
        let doc = try NexusPackage.read(files: files)
        #expect(doc.canvases["c1"]?.nodes.values.filter { $0.textFormat == "math" }.count == 6)
        let out = NexusPackage.files(for: doc)
        #expect(out.keys.sorted() == files.keys.sorted())
        for (path, data) in files where path != ".gitignore" {
            #expect(out[path] == data, "\(path) changed on round trip")
        }
        #expect(out[".gitignore"] == files[".gitignore"].map { $0 + Data("render/\n".utf8) })
    }

    @Test func generatedDocumentMatchesGolden() throws {
        let files = try fixtureFiles("LaunchPlan")
        let out = NexusPackage.files(for: launchPlanDocument())
        for (path, data) in files {
            #expect(out[path] == data, "\(path) differs from the golden fixture")
        }
    }

    @Test func writeIsDeterministic() {
        let a = NexusPackage.files(for: launchPlanDocument())
        let b = NexusPackage.files(for: launchPlanDocument())
        #expect(a == b)
    }

    @Test func unknownKeysRoundTrip() throws {
        let files = try fixtureFiles("FutureKeys")
        let doc = try NexusPackage.read(files: files)
        #expect(doc.manifestExtra["generator"] == "OpenNexus 2.0")
        let c = try #require(doc.canvases["c1"])
        #expect(c.extra["futureElements"] != nil)
        #expect(c.nodes["n2"]?.extra["sparkles"] == 3)
        #expect(c.nodes["n2"]?.todo?.extra["dueDate"] == "2027-01-01")
        let out = NexusPackage.files(for: doc)
        for (path, data) in files {
            #expect(out[path] == data, "\(path) lost or reordered unknown keys")
        }
    }

    @Test func goldenValidatesAgainstSchema() throws {
        let issues = SchemaValidator.bundled.validate(package: try fixtureFiles("LaunchPlan"))
        #expect(issues.isEmpty, "\(issues)")
        let future = SchemaValidator.bundled.validate(package: try fixtureFiles("FutureKeys"))
        #expect(future.isEmpty, "\(future)")
    }

    @Test func schemaRejectsBrokenFiles() throws {
        let v = SchemaValidator.bundled
        #expect(
            !v.validate(["format": "opennexus", "schemaVersion": 1, "canvases": []], definition: "manifest").isEmpty)
        #expect(
            !v.validate(["format": "other", "schemaVersion": 1, "canvases": ["c1"]], definition: "manifest").isEmpty)
        #expect(
            !v.validate(
                ["id": "c1", "type": "mindmap", "root": "n1", "nodes": ["n1": ["text": 3]]],
                definition: "canvas"
            ).isEmpty)
        #expect(!v.validate(["id": "c1", "type": "mindmap", "nodes": [:]], definition: "canvas").isEmpty)
        #expect(
            !v.validate(
                ["id": "bad id!", "type": "mindmap", "root": "n1", "nodes": [:]],
                definition: "canvas"
            ).isEmpty)
        #expect(
            v.validate(["format": "opennexus", "schemaVersion": 1, "canvases": ["c1"]], definition: "manifest")
                .isEmpty)
    }

    /// What Swift writes for Present and saved filters is in the published schema (M39 A6),
    /// and typed: a wrong value is an issue, not an unknown key passed through.
    @Test func schemaDeclaresPresentationFiltersAndHiddenTopics() throws {
        var c = Canvas(id: "c1", title: "Deck", rootText: "Plan")
        c.presentation.order = ["title", "branch:n2"]
        c.presentation.skipped = ["branch:n3"]
        c.presentation.transition = "zoom"
        c.presentation.legend = false
        c.filters = [NodeFilter(name: "Risky", clauses: [try #require(NodeFilter.parse("risk: high"))], hide: true)]
        c.nodes[c.root]?.presentHidden = true
        let files = NexusPackage.files(for: DocumentModel(canvases: [c]))
        let canvas = try CanonicalJSON.parse(try #require(files["canvases/c1.json"]))
        #expect(canvas["presentation"] != nil && canvas["filters"] != nil, "the canvas writes both")
        #expect(SchemaValidator.bundled.validate(package: files).isEmpty)
        let v = SchemaValidator.bundled
        #expect(!v.validate(["legend": "yes"], definition: "presentation").isEmpty)
        #expect(!v.validate(["clauses": "risk: high"], definition: "filter").isEmpty)
        #expect(!v.validate(["text": "x", "children": [], "presentHidden": 1], definition: "node").isEmpty)
        // M41: a canvas's skipped guide steps.
        #expect(v.validate(["id": "dfd", "skipped": ["stores"]], definition: "guide").isEmpty)
        #expect(!v.validate(["id": "dfd", "skipped": "stores"], definition: "guide").isEmpty)
    }

    /// The most items masked that the schema takes is the most `AIVia` reads: above it the badge
    /// would be dropped from a file the schema calls right.
    @Test func theSchemasMaskedCountIsWhatIsRead() throws {
        for (masked, reads) in [(0, true), (1_000_000, true), (1_000_001, false)] {
            let via: JSONValue = ["name": "OpenAI", "runs": "cloud", "masked": .number(Double(masked))]
            #expect(((try? AIVia(json: via, path: "via")) != nil) == reads)
            let message: JSONValue = ["role": "assistant", "text": "Hello", "via": via]
            #expect(SchemaValidator.bundled.validate(message, definition: "chatMessage").isEmpty == reads, "\(masked)")
        }
    }

    @Test func publishedSchemaMatchesBundledCopy() throws {
        let published = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("schema/nexus.schema.json")
        let bundled = try #require(SchemaValidator.bundledSchemaURL)
        #expect(try Data(contentsOf: published) == Data(contentsOf: bundled))
    }

    @Test func schemaFileIsCanonical() throws {
        let bundled = try #require(SchemaValidator.bundledSchemaURL)
        let data = try Data(contentsOf: bundled)
        #expect(CanonicalJSON.data(try CanonicalJSON.parse(data)) == data)
    }

    @Test func canonicalWriterFormatting() {
        let v: JSONValue = ["b": [1, 2.5, "x\n\"y\""], "a": [:], "c": [], "é": true, "n": nil]
        #expect(
            CanonicalJSON.string(v) == """
                {
                  "a": {},
                  "b": [
                    1,
                    2.5,
                    "x\\n\\"y\\""
                  ],
                  "c": [],
                  "n": null,
                  "é": true
                }

                """)
    }

    @Test func positionsRoundToHalfPoint() throws {
        var c = Canvas(id: "c1", title: "t")
        var u = UndoStack()
        let f = c.edit("f", undo: &u) { $0.addFloating(at: CanvasPoint(x: 10.26, y: -3.74)) }
        let json = CanonicalJSON.string(c.json)
        #expect(json.contains("\"x\": 10.5"))
        #expect(json.contains("\"y\": -3.5"))
        #expect(c.nodes[f]!.position!.x == 10.5)
    }

    @Test func rejectsWrongFormatAndNewerSchema() throws {
        var files = try fixtureFiles("LaunchPlan")
        files["manifest.json"] = CanonicalJSON.data(["format": "xmind", "schemaVersion": 1, "canvases": ["c1"]])
        #expect(throws: NexusPackage.ReadError.notOpenNexus("xmind")) { try NexusPackage.read(files: files) }
        files["manifest.json"] = CanonicalJSON.data(["format": "opennexus", "schemaVersion": 99, "canvases": ["c1"]])
        #expect(throws: NexusPackage.ReadError.newerSchema(99)) { try NexusPackage.read(files: files) }
        files["manifest.json"] = nil
        #expect(throws: NexusPackage.ReadError.missingFile("manifest.json")) { try NexusPackage.read(files: files) }
    }

    @Test func diskRoundTripThroughFileWrapper() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rt-\(UUID().uuidString).nexus")
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = launchPlanDocument()
        try NexusPackage.write(doc, to: dir)
        let back = try NexusPackage.read(from: dir)
        #expect(back == doc)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".gitignore").path))
    }

    @Test func garbageInputThrowsInsteadOfCrashing() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let bytes = (0..<Int.random(in: 0..<200, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            let files = ["manifest.json": Data(bytes), "canvases/c1.json": Data(bytes)]
            _ = try? NexusPackage.read(files: files)
        }
    }
}

@Suite struct ChatFormatTests {
    /// AI chats live in `ai/chats.json`, only when there are any (artboard 52's chat list).
    @Test func chatsRoundTrip() throws {
        var doc = launchPlanDocument()
        #expect(NexusPackage.files(for: doc)["ai/chats.json"] == nil)
        var chat = AIChat(id: "chat1", title: "Pricing review")
        chat.canvas = "c1"
        chat.discussion = true
        chat.messages = [
            AIMessage(role: "user", text: "Where is @Risks thin?"),
            AIMessage(
                role: "assistant", text: "Risks has one child.",
                plan: ChangePlan(summary: "s", ops: [.rename(NodeID("n1"), from: "Risks", to: "Risks & churn")])),
        ]
        doc.chats = [chat]
        let files = NexusPackage.files(for: doc)
        let json = try #require(files["ai/chats.json"].flatMap { String(data: $0, encoding: .utf8) })
        #expect(json.contains("\"chats\""))
        let back = try NexusPackage.read(files: files)
        #expect(back.chats == [chat])
        #expect(NexusPackage.files(for: back) == files, "byte-identical")
        #expect(SchemaValidator.bundled.validate(package: files).isEmpty)
        let bad: JSONValue = ["chats": [["id": "c", "messages": [["role": "robot", "text": "x"]]]]]
        #expect(!SchemaValidator.bundled.validate(bad, definition: "chats").isEmpty)
    }
}
