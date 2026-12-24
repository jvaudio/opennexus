import Darwin
import Foundation
import FoundationModels
import Testing

@testable import NexusAI
@testable import NexusCore

// OPN-314 probe: temporary, removed before the pull request.
//
// Is only the first request after `prewarm()` slow, or all of them? Does a fresh engine per
// request matter? Where does the time go? And does a fixed reference request, sent straight to
// Foundation Models next to the engine's, slow down with the machine as the engine's does?

@Suite(.serialized) struct GhostLatencyProbe {
    struct Sample: Sendable {
        var first = -1.0
        var total = -1.0
        var snapshots: [Double] = []
        var note = ""
    }

    /// Resumes once: with the sample, or with the timeout, whichever comes first.
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var k: CheckedContinuation<Sample, Never>?
        init(_ k: CheckedContinuation<Sample, Never>) { self.k = k }
        @discardableResult func resume(_ s: Sample) -> Bool {
            lock.lock()
            let k = self.k
            self.k = nil
            lock.unlock()
            k?.resume(returning: s)
            return k != nil
        }
    }

    static func log(_ line: String) {
        FileHandle.standardOutput.write(Data(("probe " + line + "\n").utf8))
    }

    static func ms(since start: SuspendingClock.Instant) -> Double {
        (SuspendingClock.now - start) / .milliseconds(1)
    }

    static func timed(_ work: @escaping @Sendable () async throws -> Sample) async -> Sample {
        await withCheckedContinuation { k in
            let once = Once(k)
            let task = Task {
                do {
                    once.resume(try await work())
                } catch {
                    once.resume(Sample(note: "FAILED \(error)"))
                }
            }
            Task {
                try? await Task.sleep(for: .seconds(25), clock: .suspending)
                if once.resume(Sample(note: "TIMEOUT")) { task.cancel() }
            }
        }
    }

    static func machine(_ label: String) {
        var load = [0.0, 0.0, 0.0]
        getloadavg(&load, 3)
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        let info = ProcessInfo.processInfo
        let loads = load.map { String(format: "%.1f", $0) }.joined(separator: "/")
        log(
            "machine \(label) \(Date.now.formatted(.iso8601)) load=\(loads) thermal=\(info.thermalState.rawValue) "
                + "lowPower=\(info.isLowPowerModeEnabled) swapMB=\(swap.xsu_used >> 20)"
        )
    }

    static let request: AIRequest = {
        var c = Canvas(id: "c1", title: "Launch plan", rootText: "Launch plan")
        var undo = UndoStack()
        c.edit("Sample", undo: &undo) { e in
            for (main, subs) in [("Pricing", ["Free tier", "Pro"]), ("Risks", ["Competitor response"])] {
                let m = try! e.addChild(of: e.canvas.root, text: main)
                for s in subs { try! e.addChild(of: m, text: s) }
            }
        }
        let risks = c.nodes.first { $0.value.text == "Risks" }!.key
        return AIRequest(
            action: .ideas, outline: MapContext.outline(c), anchorPath: MapContext.path(c, to: risks),
            anchorText: "Risks", existingChildren: ["Competitor response"])
    }()

    /// What a person's ⌥Space runs.
    static func engineAsk(_ engine: AppleEngine) async -> Sample {
        await timed {
            var s = Sample()
            var n = 0
            let start = SuspendingClock.now
            for try await _ in engine.ideas(request) {
                if n == 0 { s.first = ms(since: start) }
                n += 1
            }
            s.total = ms(since: start)
            s.note = "ideas=\(n)"
            return s
        }
    }

    /// The engine's prompt straight to a session, timing every snapshot.
    static func rawAsk(_ session: LanguageModelSession, anchor: String = "Risks") async -> Sample {
        await timed {
            var s = Sample()
            var stream = IdeaStream()
            let prompt = "\(AppleEngine.context(request))\n\nSuggest new child topics for “\(anchor)”. "
            let start = SuspendingClock.now
            for try await p in session.streamResponse(to: prompt, generating: IdeaList.self) {
                s.snapshots.append(ms(since: start))
                if s.first < 0, !stream.ready(IdeaStream.items(p.rawContent)).isEmpty { s.first = ms(since: start) }
            }
            s.total = ms(since: start)
            return s
        }
    }

    /// A one-word answer: reading a short prompt and starting to answer.
    static func shortAsk() async -> Sample {
        let session = fresh()
        return await timed {
            var s = Sample()
            let start = SuspendingClock.now
            for try await _ in session.streamResponse(to: "Reply with the single word: ready") {
                s.snapshots.append(ms(since: start))
                if s.first < 0 { s.first = ms(since: start) }
            }
            s.total = ms(since: start)
            return s
        }
    }

    static func fresh() -> LanguageModelSession {
        let s = LanguageModelSession(model: .default, instructions: AppleEngine.base)
        s.prewarm()
        return s
    }

    static func report(_ name: String, _ i: Int, _ s: Sample) {
        let snaps = s.snapshots.map { String(Int($0)) }.joined(separator: ",")
        log("req \(name) \(i) first=\(Int(s.first)) total=\(Int(s.total)) snapshots=[\(snaps)] \(s.note)")
    }

    static func summary(_ name: String, _ all: [Sample]) {
        let v = all.map(\.first).filter { $0 >= 0 }.sorted()
        guard !v.isEmpty else { return log("summary \(name) n=0") }
        let median = (v[(v.count - 1) / 2] + v[v.count / 2]) / 2
        log("summary \(name) n=\(v.count) median=\(Int(median)) range=\(Int(v[0]))-\(Int(v[v.count - 1]))")
    }

    static func row(_ name: String, _ count: Int = 8, _ ask: (Int) async throws -> Sample) async rethrows {
        machine(name)
        var all: [Sample] = []
        for i in 1...count {
            let s = try await ask(i)
            report(name, i, s)
            all.append(s)
        }
        summary(name, all)
    }

    static func wait(_ d: Duration) async throws { try await Task.sleep(for: d, clock: .suspending) }

    /// Straight after what ci.yml runs before the latency test: is the slow state only the first
    /// request, does it pass, and does the reference slow down with the engine?
    @Test(.enabled(if: AppleEngine().availability == .ready)) func afterTheSuites() async throws {
        for block in 1...2 {
            let a = AppleEngine()
            a.prewarm()
            try await Self.wait(.seconds(2))
            await Self.row("A\(block)-wait2-then-row") { _ in await Self.engineAsk(a) }

            Self.machine("G\(block)-triples")
            var engine: [Sample] = []
            var raw: [Sample] = []
            var short: [Sample] = []
            for i in 1...14 {
                engine.append(await Self.engineAsk(a))
                Self.report("G\(block)-engine", i, engine[i - 1])
                raw.append(await Self.rawAsk(Self.fresh()))
                Self.report("G\(block)-raw", i, raw[i - 1])
                short.append(await Self.shortAsk())
                Self.report("G\(block)-short", i, short[i - 1])
            }
            Self.summary("G\(block)-engine", engine)
            Self.summary("G\(block)-raw", raw)
            Self.summary("G\(block)-short", short)
        }
        Self.machine("end")
    }
}
