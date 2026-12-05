import Foundation
import FoundationModels
import Testing

@testable import NexusAI
@testable import NexusCore

// OPN-313 probe: temporary. Logs every snapshot of an ideas request, per schema shape, so the
// order of events (first idea vs. response complete) can be read. Run with
// GHOST_PROBE=1 swift test --filter GhostStreamProbe

@Generable struct ProbeIdea {
    @Guide(description: "A short title of one to five words")
    var title: String
}

@Generable(description: "New child topics for a mind-map branch")
struct ProbeIdeaObjects {
    @Guide(description: "Three to five new child topics.", .count(3...5))
    var ideas: [ProbeIdea]
}

@Generable(description: "Three new child topics for a mind-map branch")
struct ProbeThree {
    @Guide(description: "The first new child topic, one to five words")
    var first: String
    @Guide(description: "The second new child topic, one to five words")
    var second: String
    @Guide(description: "The third new child topic, one to five words")
    var third: String
}

@Generable(description: "New child topics for a mind-map branch")
struct ProbeEight {
    @Guide(description: "Eight new child topics. Each is a short title of one to five words.", .count(8...8))
    var ideas: [String]
}

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["GHOST_PROBE"] != nil))
struct GhostStreamProbe {
    static let prompt: String = {
        var c = Canvas(id: "c1", title: "Launch plan", rootText: "Launch plan")
        var undo = UndoStack()
        c.edit("Sample", undo: &undo) { e in
            for (main, subs) in [("Pricing", ["Free tier", "Pro"]), ("Risks", ["Competitor response"])] {
                let m = try! e.addChild(of: e.canvas.root, text: main)
                for s in subs { try! e.addChild(of: m, text: s) }
            }
        }
        let risks = c.nodes.first { $0.value.text == "Risks" }!.key
        let r = AIRequest(
            action: .ideas, outline: MapContext.outline(c), anchorPath: MapContext.path(c, to: risks),
            anchorText: "Risks", existingChildren: ["Competitor response"])
        return "\(AppleEngine.context(r))\n\nSuggest new child topics for “\(r.anchorText)”. \(r.prompt)"
    }()

    static func log(_ s: String) { FileHandle.standardOutput.write(Data(("probe " + s + "\n").utf8)) }
    static func ms(_ d: Duration) -> Int { Int(d / .milliseconds(1)) }

    static func session() -> LanguageModelSession {
        let s = LanguageModelSession(model: .default, instructions: AppleEngine.base)
        s.prewarm()
        return s
    }

    static func run<C: Generable>(
        _ name: String, _ type: C.Type, includeSchema: Bool = true, extra: String = ""
    ) async {
        let s = session()
        let start = ContinuousClock.now
        var n = 0
        do {
            for try await snap in s.streamResponse(
                to: prompt + extra, generating: type, includeSchemaInPrompt: includeSchema)
            {
                n += 1
                let out = snap.usage.output
                var flags = ""
                if case .structure(let props, _) = snap.rawContent.kind, let ideas = props["ideas"],
                    case .array(let items) = ideas.kind
                {
                    flags = " complete=" + items.map { $0.isComplete ? "1" : "0" }.joined()
                }
                log(
                    "\(name) snap#\(n) t=\(ms(ContinuousClock.now - start))\(flags) outTok=\(out.totalTokenCount) reasonTok=\(out.reasoningTokenCount) raw=\(snap.rawContent.jsonString.prefix(200))"
                )
            }
            log("\(name) done t=\(ms(ContinuousClock.now - start)) snaps=\(n)")
        } catch {
            log("\(name) error t=\(ms(ContinuousClock.now - start)) \(error)")
        }
    }

    static func runText(
        _ name: String,
        ask: String = "Reply with three to five topics, one per line, with no numbering or bullets."
    ) async {
        let s = session()
        let start = ContinuousClock.now
        var n = 0
        do {
            for try await snap in s.streamResponse(
                to: prompt + ask)
            {
                n += 1
                let out = snap.usage.output
                var flags = ""
                if case .structure(let props, _) = snap.rawContent.kind, let ideas = props["ideas"],
                    case .array(let items) = ideas.kind
                {
                    flags = " complete=" + items.map { $0.isComplete ? "1" : "0" }.joined()
                }
                log(
                    "\(name) snap#\(n) t=\(ms(ContinuousClock.now - start))\(flags) outTok=\(out.totalTokenCount) reasonTok=\(out.reasoningTokenCount) chars=\(snap.content.count)"
                )
            }
            log("\(name) done t=\(ms(ContinuousClock.now - start)) snaps=\(n)")
        } catch {
            log("\(name) error t=\(ms(ContinuousClock.now - start)) \(error)")
        }
    }

    @Test func snapshots() async throws {
        guard AppleEngine().availability == .ready else { return }
        if ProcessInfo.processInfo.environment["GHOST_PROBE"] == "engine" {
            for round in 1...10 {
                let engine = AppleEngine()
                engine.prewarm()
                var c = Canvas(id: "c1", title: "Launch plan", rootText: "Launch plan")
                var undo = UndoStack()
                c.edit("Sample", undo: &undo) { e in
                    for (main, subs) in [("Pricing", ["Free tier", "Pro"]), ("Risks", ["Competitor response"])] {
                        let m = try! e.addChild(of: e.canvas.root, text: main)
                        for s in subs { try! e.addChild(of: m, text: s) }
                    }
                }
                let risks = c.nodes.first { $0.value.text == "Risks" }!.key
                let r = AIRequest(
                    action: .ideas, outline: MapContext.outline(c), anchorPath: MapContext.path(c, to: risks),
                    anchorText: "Risks", existingChildren: ["Competitor response"])
                let start = ContinuousClock.now
                var times: [Int] = []
                for try await _ in engine.ideas(r) { times.append(Self.ms(ContinuousClock.now - start)) }
                Self.log("engine round \(round) ghosts=\(times) end=\(Self.ms(ContinuousClock.now - start))")
            }
            return
        }
        if ProcessInfo.processInfo.environment["GHOST_PROBE"] == "cadence" {
            for round in 1...10 {
                Self.log("round \(round)")
                await Self.run("IdeaList", IdeaList.self)
            }
            for _ in 1...3 {
                await Self.runText("Paragraph", ask: "Write a paragraph of about 120 words on these risks.")
            }
            return
        }
        let rounds = Int(ProcessInfo.processInfo.environment["GHOST_PROBE_ROUNDS"] ?? "") ?? 2
        for round in 1...rounds {
            Self.log("round \(round)")
            await Self.run("IdeaList", IdeaList.self)
            await Self.run("Eight", ProbeEight.self)
            await Self.runText("OneWord", ask: "Reply with the single word: ready")
            await Self.runText("Paragraph", ask: "Write a paragraph of about 120 words on these risks.")
            let s = Self.session()
            let t0 = ContinuousClock.now
            let r = try? await s.respond(to: Self.prompt, generating: IdeaList.self)
            Self.log(
                "IdeaList-respond total t=\(Self.ms(ContinuousClock.now - t0)) ideas=\(r?.content.ideas.count ?? -1)")
        }
    }
}
