import AppKit
import Foundation
import FoundationModels
import Testing
import TimingBudget

@testable import NexusAI
@testable import NexusCore

private func canvas(_ tree: [(String, [String])], notes: [String: String] = [:]) -> Canvas {
    var c = Canvas(id: "c1", title: "Launch plan", rootText: "Launch plan")
    var undo = UndoStack()
    c.edit("Sample", undo: &undo) { e in
        for (main, subs) in tree {
            let m = try! e.addChild(of: e.canvas.root, text: main)
            for s in subs { try! e.addChild(of: m, text: s) }
        }
    }
    for (text, note) in notes {
        let id = c.nodes.first { $0.value.text == text }!.key
        c.nodes[id]!.note = Note(text: note)
    }
    return c
}

@Suite struct MaskerTests {
    @Test func findsEachKindAndMasksACopy() {
        let c = canvas(
            [
                ("Contacts", ["Ask maria.lopez@acme.io", "Call +1 (415) 555-0134"]),
                ("Secrets", ["Key sk_live_51HxQe2KfR8vTn3", "Build"]),
            ],
            notes: ["Build": "Tim Cook approved the budget."])
        let hits = Masker.scan(c)
        let byKind = Dictionary(grouping: hits, by: \.kind)
        #expect(byKind[.emails]?.map(\.text) == ["maria.lopez@acme.io"])
        #expect(byKind[.phones]?.map(\.text) == ["+1 (415) 555-0134"])
        #expect(byKind[.keys]?.map(\.text) == ["sk_live_51HxQe2KfR8vTn3"])
        #expect(byKind[.names]?.contains { $0.text == "Tim Cook" && $0.field == "note" } == true)
        #expect(Masker.counts(hits).map(\.1).reduce(0, +) == hits.count)

        // Unticking a hit keeps it.
        let kept = hits.filter { $0.kind != .phones }
        let copy = Masker.maskedCopy(c, hits: kept, id: "c2")
        #expect(copy.id == "c2" && copy.title == "Launch plan (masked)")
        let texts = Set(copy.nodes.values.map(\.text))
        #expect(texts.contains("Ask ████████████"))
        #expect(texts.contains("Call +1 (415) 555-0134"))
        // A key keeps its type prefix and loses the secret (artboard 41).
        #expect(texts.contains("Key sk_live_████████████"))
        // A custom pattern that covers the prefix masks it too.
        var custom = Masker.Options()
        custom.custom = [#"sk_live_\w+"#]
        #expect(Masker.mask("Key sk_live_51HxQe2KfR8vTn3", options: custom) == "Key ████████████")
        // Also when the pattern needs context outside the key.
        custom.custom = [#"(?<=token=)sk_live_"#]
        #expect(Masker.mask("token=sk_live_abcdefghijklmnop", options: custom) == "token=████████████")
        custom.custom = []
        #expect(Masker.mask("token=sk_live_abcdefghijklmnop", options: custom) == "token=sk_live_████████████")
        #expect(copy.nodes.values.compactMap(\.note?.text).allSatisfy { !$0.contains("Tim Cook") })
        #expect(c.nodes.values.contains { $0.text == "Ask maria.lopez@acme.io" }, "the original stays")
    }

    @Test func plainMapHasNoHits() {
        #expect(Masker.scan(canvas([("Pricing", ["Free tier", "Pro"])])).isEmpty)
    }
}

@Suite struct TranslatorTests {
    @Test func stringsAndCopy() {
        var c = canvas([("Pricing", ["Free tier"]), ("Code", [])], notes: ["Pricing": "Keep it simple."])
        let code = c.nodes.first { $0.value.text == "Code" }!.key
        c.nodes[code]!.textFormat = "code"
        let pricing = c.nodes.first { $0.value.text == "Pricing" }!.key
        c.nodes[pricing]!.labels = ["Q4"]
        var o = MapTranslator.Options()
        #expect(
            Set(MapTranslator.strings(c, o)) == [
                "Launch plan", "Pricing", "Q4", "Keep it simple.", "Free tier", "Code",
            ])
        o.keepCode = true
        o.notes = false
        #expect(!MapTranslator.strings(c, o).contains("Code"))
        #expect(!MapTranslator.strings(c, o).contains("Keep it simple."))

        let table = [
            "Launch plan": "Plan de lanzamiento", "Pricing": "Precios", "Q4": "T4", "Free tier": "Nivel gratuito",
        ]
        let copy = MapTranslator.translatedCopy(c, o, translations: table, id: "c2", language: "Spanish")
        #expect(copy.title == "Plan de lanzamiento (Spanish)")
        #expect(copy.nodes[pricing]!.text == "Precios" && copy.nodes[pricing]!.labels == ["T4"])
        #expect(copy.nodes[pricing]!.note?.text == "Keep it simple.", "notes were left out")
        #expect(copy.nodes[code]!.text == "Code")
        #expect(copy.nodes.count == c.nodes.count && copy.nodes.keys == c.nodes.keys, "structure untouched")
    }
}

@Suite struct StickerTests {
    @Test func promptUsesTopicAndParent() {
        let c = canvas([("Channels", ["Product Hunt"])])
        let id = c.nodes.first { $0.value.text == "Product Hunt" }!.key
        #expect(StickerMaker.prompt(for: id, in: c) == "product hunt for channels")
    }
}

/// Vision and the language model share the Neural Engine; run them one at a time so the
/// latency measurement isn’t competing with a cut-out.
@Suite(.serialized) struct OnDeviceModelTests {
    @Suite struct SubjectLiftTests {
        /// A red disc on a white field: the cut-out keeps the disc and clears the corners.
        @Test func removesBackground() async throws {
            let size = 256
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: size, height: size).fill()
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: 64, y: 64, width: 128, height: 128)).fill()
            NSGraphicsContext.restoreGraphicsState()
            let png = rep.representation(using: .png, properties: [:])!
            do {
                let out = try await SubjectLift.removeBackground(png)
                let cut = try #require(NSBitmapImageRep(data: out))
                #expect(cut.colorAt(x: 2, y: 2)!.alphaComponent < 0.1)
                #expect(cut.colorAt(x: cut.pixelsWide / 2, y: cut.pixelsHigh / 2)!.alphaComponent > 0.9)
            } catch is SubjectLift.NoSubject {
                // Vision may decline a synthetic shape; the error is the documented outcome.
            }
        }
    }

    @Suite struct AppleEngineTests {
        /// Acceptance: the first ghost arrives in under 1.5 s on Apple silicon (warm session; D81).
        /// Runs only where Apple Intelligence is ready, and alone, in ci.yml's `TIMED` list.
        /// One request first, not judged: its answer is the signal that the model is loaded, which
        /// `prewarm()` doesn't give, and a process's first request can take 1.8 s when the rest
        /// take 1 s. Then the median of five, as a person asks: one engine, a new session each
        /// time. The model answers one request at a time, so any one of them can wait behind another
        /// app's; the median moves only when most of them are slow (OPN-314).
        @Test(.enabled(if: AppleEngine().availability == .ready)) func firstGhostUnderOneAndAHalfSeconds() async throws
        {
            let engine = AppleEngine()
            engine.prewarm()
            let warmUp = try await firstGhost(engine)
            var latencies: [Duration] = []
            for _ in 0..<5 { latencies.append(try await firstGhost(engine)) }
            print("first ghost: warm-up \(warmUp), then \(latencies)")
            let median = latencies.sorted()[latencies.count / 2] / .milliseconds(1)
            let note = timed("first ghost, median of five", median, under: FirstGhostBudget.limit / .milliseconds(1))
            #expect(FirstGhostBudget.met(latencies), "\(note)")
        }

        /// The time from asking for ideas under “Risks” to the first one.
        private func firstGhost(_ engine: AppleEngine) async throws -> Duration {
            let c = canvas([("Pricing", ["Free tier", "Pro"]), ("Risks", ["Competitor response"])])
            let risks = c.nodes.first { $0.value.text == "Risks" }!.key
            let req = AIRequest(
                action: .ideas, outline: MapContext.outline(c), anchorPath: MapContext.path(c, to: risks),
                anchorText: "Risks",
                existingChildren: ["Competitor response"])
            let start = SuspendingClock.now
            var first: Duration?
            var count = 0
            for try await idea in engine.ideas(req) {
                if first == nil { first = SuspendingClock.now - start }
                #expect(!idea.text.isEmpty)
                count += 1
            }
            #expect(count >= 3)
            return try #require(first)
        }

        /// The verdict on rows measured on the CI Mac (docs/plans/0.5-ghost-latency-2.md): it must
        /// pass a healthy row, and fail when every request gets half a second or so slower.
        @Test func theFirstGhostBudgetFailsWhenTheEngineSlowsDown() {
            let healthy = [984, 979, 1009, 973, 1013].map { Duration.milliseconds($0) }
            #expect(FirstGhostBudget.met(healthy))
            #expect(!FirstGhostBudget.met(healthy.map { $0 + .milliseconds(550) }))
            // Two requests that waited behind another app's don't decide it; three do.
            #expect(FirstGhostBudget.met(Array(healthy.dropLast(2)) + [.seconds(12), .seconds(13)]))
            #expect(!FirstGhostBudget.met(Array(healthy.dropLast(3)) + [.seconds(12), .seconds(13), .seconds(12)]))
            #expect(!FirstGhostBudget.met([]))
        }

        @Test func unavailableEngineExplains() async {
            let e = UnavailableEngine(.off)
            await #expect(throws: (any Error).self) { try await e.draft(AIRequest(action: .explain, prompt: "q")) }
        }
    }
}

/// The product's promise for a warm engine: the median first ghost comes in under 1.5 s (D81).
private enum FirstGhostBudget {
    static let limit = Duration.milliseconds(1500)

    static func met(_ latencies: [Duration]) -> Bool {
        guard !latencies.isEmpty else { return false }
        return latencies.sorted()[latencies.count / 2] < limit
    }
}

/// OPN-313: ideas become ghosts in order, each as soon as the stream shows it finished, without
/// waiting for the next idea to start. Snapshots are fed as the engine reads them from
/// Foundation Models (each idea's text so far, and whether that string is complete).
@Suite struct IdeaStreamTests {
    @Test func aFinishedIdeaIsEmittedBeforeTheNextStarts() {
        var s = IdeaStream()
        // Seen on macOS 27: the first block of the ideas response often holds exactly one idea.
        #expect(s.ready([("Supply chain disruption", true)]) == ["Supply chain disruption"])
        #expect(s.ready([("Supply chain disruption", true), ("Regul", false)]) == [])
        #expect(s.ready([("Supply chain disruption", true), ("Regulatory delay", true)]) == ["Regulatory delay"])
        #expect(s.finish(["Supply chain disruption", "Regulatory delay", "User attrition"]) == ["User attrition"])
    }

    @Test func anUnfinishedIdeaWaitsForItsEndOrTheNextOne() {
        var s = IdeaStream()
        #expect(s.ready([("Technical bug", false)]) == [])
        // The next idea has started, so the one before it is final (the rule D81 described).
        #expect(s.ready([("Technical bug outbreak", false), ("Infra", false)]) == ["Technical bug outbreak"])
        #expect(s.ready([("Technical bug outbreak", true), ("Infrastructure strain", false)]) == [])
        #expect(s.finish(["Technical bug outbreak", "Infrastructure strain"]) == ["Infrastructure strain"])
        #expect(s.finish(["Technical bug outbreak", "Infrastructure strain"]) == [])
    }

    @Test func readsEachIdeaAndWhetherItIsFinished() throws {
        let raw = GeneratedContent(properties: ["ideas": ["Supply chain disruption", "Regulatory delay"]])
        let items = IdeaStream.items(raw)
        #expect(items.map { $0.text } == ["Supply chain disruption", "Regulatory delay"])
        #expect(items.allSatisfy { $0.complete })
        let other = GeneratedContent(properties: ["other": "x"])
        #expect(IdeaStream.items(other).isEmpty)
    }
}

/// M12: the image-grouping prompt numbers the recognised lines; the model answers by number.
@Suite struct ImageStructurerTests {
    @Test func promptNumbersLines() {
        let p = ImageStructurer.prompt(title: "Shopping", lines: ["Groceries", "Milk"])
        #expect(p.contains("Title: Shopping\n") && p.contains("0. Groceries\n1. Milk\n"))
        #expect(ImageStructurer.instructions.contains("no headings"))
    }
}

/// A text shortened before it's masked (`Masker.cut`): it ends before anything masking would have
/// found that the rest of the text is needed to recognise.
@Suite struct MaskerCutTests {
    static func options(_ kinds: Set<Masker.Kind> = [], custom: [String] = []) -> Masker.Options {
        var o = Masker.Options()
        o.kinds = kinds.union([.custom])
        o.custom = custom
        return o
    }

    @Test func aTextIsCutOutsideWhatWouldBeMasked() {
        let o = Self.options()
        #expect(Masker.cut("short", to: 20, options: o) == "short")
        #expect(Masker.cut("abcdefghij", to: 4, options: o) == "abcd")
        #expect(Masker.cut("mail dana.ruiz@example.com now", to: 19, options: o) == "mail ")
        #expect(Masker.cut("mail dana.ruiz@example.com now", to: 27, options: o) == "mail dana.ruiz@example.com ")
        #expect(Masker.cut("call +1 (415) 555-0134 now", to: 14, options: o) == "call ")
        #expect(Masker.cut("key sk_live_abcdefghijklmnop now", to: 14, options: o) == "key ")
    }

    /// Hits that share text with one another, in every order the kinds can meet: each stretch of the
    /// text belongs to the first that found it, wherever the later ones start.
    @Test func overlappingHitsAreFoundOnce() {
        let key = String(repeating: "a1", count: 20)
        let o = Self.options([.emails, .keys, .phones], custom: ["mail \\S+", "x\\d", "\\w+ end"])
        let s = "mail dana@example.com x1 +1 (415) 555-0134 \(key) end x2"
        let hits = Masker.scan(s, node: "n", field: "text", options: o)
        #expect(hits.map(\.text) == ["dana@example.com", key, "+1 (415) 555-0134", "x1", "x2"])
    }

    /// A provider's message is cut the same way: a piece of a key or an address isn't left at its end.
    @Test func aProvidersMessageIsCutOutsideWhatWouldBeMasked() {
        let before = String(repeating: "ab ", count: 50)
        #expect(ProviderHTTP.short(before + "dana.ruiz@example.com and more") == before + "…")
        #expect(ProviderHTTP.short(before + "plain words to the end of it") == before + "plain word…")
        #expect(ProviderHTTP.short("short\nand more") == "short")
    }

    /// A pattern of the person's own that reads past the cut: what it hides goes too.
    @Test func aPatternThatNeedsTheRestCounts() {
        let o = Self.options(custom: [#"T-\d+(?= secret)"#, #"Project \w+"#])
        #expect(Masker.cut("see T-1234 secret plans", to: 12, options: o) == "see ")
        #expect(Masker.cut("on Project Falcon today", to: 13, options: o) == "on ")
    }

    /// A key's type prefix that a pattern of the person's own hides, where that pattern needs text
    /// the cut takes away: the key's own match doesn't stand in for it, as it leaves the prefix.
    @Test func aKeysMatchDoesntStandInForAPattern() {
        let o = Self.options([.keys, .emails], custom: ["(?<=token=)sk_live_(?=abcdefghijklmnop secret)"])
        let text = "token=sk_live_abcdefghijklmnop secret@example.com now"
        #expect(!Masker.mask(text, options: o).contains("sk_live_"))
        let cut = Masker.cut(text, to: 40, options: o)
        #expect(cut == "token=")
        #expect(!Masker.mask(cut, options: o).contains("sk_live_"))
    }
}
