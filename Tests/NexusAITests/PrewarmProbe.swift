import Darwin
import Foundation
import FoundationModels
import Testing

@testable import NexusAI
@testable import NexusCore

// OPN-314 probe: temporary, on `wip/prewarm-probe` only. Never to be merged.
//
// Does a request made at once after `prewarm()` differ from one made after an idle wait? The
// same session, instructions and prompt as `AppleEngine.ideas`. No child processes (two earlier
// probes that spawned pmset and ps hung the runner): machine state comes from in-process APIs.

/// Resumes a continuation once: with the answer, or with the timeout, whichever comes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var k: CheckedContinuation<PrewarmProbe.Outcome, Never>?

    func set(_ k: CheckedContinuation<PrewarmProbe.Outcome, Never>) {
        lock.lock()
        self.k = k
        lock.unlock()
    }

    @discardableResult func resume(_ o: PrewarmProbe.Outcome) -> Bool {
        lock.lock()
        let k = self.k
        self.k = nil
        lock.unlock()
        k?.resume(returning: o)
        return k != nil
    }
}

/// Milliseconds to the first ghost, per case.
private final class Tally {
    var ghosts: [String: [Double]] = [:]
    var timeouts: [String: Int] = [:]
    var order: [String] = []
    var timeoutsInARow = 0

    func add(_ name: String, _ o: PrewarmProbe.Outcome) {
        if !order.contains(name) { order.append(name) }
        switch o {
        case .done(let ghost, _, _):
            ghosts[name, default: []].append(ghost / .milliseconds(1))
            timeoutsInARow = 0
        case .timedOut:
            timeouts[name, default: 0] += 1
            timeoutsInARow += 1
        case .failed:
            timeoutsInARow = 0
        }
    }

    func summary() {
        for name in order {
            let v = (ghosts[name] ?? []).sorted()
            let median = v.isEmpty ? 0 : (v[(v.count - 1) / 2] + v[v.count / 2]) / 2
            let range = v.isEmpty ? "-" : "\(Int(v.first!))-\(Int(v.last!))"
            let all = v.map { String(Int($0)) }.joined(separator: ",")
            let out = timeouts[name] ?? 0
            PrewarmProbe.log("summary \(name) n=\(v.count) median=\(Int(median)) range=\(range) timeouts=\(out) \(all)")
        }
    }
}

@Suite(.serialized) struct PrewarmProbe {
    enum Outcome {
        case done(ghost: Duration, total: Duration, ideas: Int)
        case timedOut
        case failed(String)
    }

    static let born = ContinuousClock.now

    /// The prompt `AppleEngine.ideas` sends for the latency test's map.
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

    static func ms(_ d: Duration) -> Int { Int(d / .milliseconds(1)) }

    static func stamp() -> String { "wall=\(Date.now.formatted(.iso8601)) at=\(ms(ContinuousClock.now - born))" }

    /// Written at once, so a run that stops early still shows how far it got.
    static func log(_ line: String) {
        FileHandle.standardOutput.write(Data(("probe " + line + "\n").utf8))
    }

    static func session(prewarm: Bool) -> LanguageModelSession {
        let s = LanguageModelSession(model: .default, instructions: AppleEngine.base)
        if prewarm { s.prewarm() }
        return s
    }

    /// One ideas request, given up after `limit`.
    static func ask(_ session: LanguageModelSession, limit: Duration = .seconds(20)) async -> Outcome {
        let once = Once()
        return await withCheckedContinuation { k in
            once.set(k)
            let work = Task {
                let start = ContinuousClock.now
                var ghost: Duration?
                var ideas = 0
                do {
                    for try await p in session.streamResponse(to: Self.prompt, generating: IdeaList.self) {
                        let titles = (p.content.ideas ?? []).compactMap { $0 }
                        if ghost == nil && titles.count >= 2 { ghost = ContinuousClock.now - start }
                        ideas = titles.count
                    }
                    let total = ContinuousClock.now - start
                    once.resume(.done(ghost: ghost ?? total, total: total, ideas: ideas))
                } catch {
                    once.resume(.failed("\(error)"))
                }
            }
            Task {
                try? await Task.sleep(for: limit)
                if once.resume(.timedOut) { work.cancel() }
            }
        }
    }

    static func describe(_ name: String, _ round: Int, _ o: Outcome) -> String {
        switch o {
        case .done(let ghost, let total, let ideas):
            "req \(name) round=\(round) ghost=\(ms(ghost)) total=\(ms(total)) ideas=\(ideas) \(stamp())"
        case .timedOut:
            "req \(name) round=\(round) TIMEOUT \(stamp())"
        case .failed(let e):
            "req \(name) round=\(round) FAILED \(e) \(stamp())"
        }
    }

    // MARK: Machine state, in process

    static func sysctlInt(_ name: String) -> Int {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &size, nil, 0) == 0 ? Int(v) : -1
    }

    static func swapUsedMB() -> Int {
        var s = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &s, &size, nil, 0) == 0 ? Int(s.xsu_used >> 20) : -1
    }

    static func vm() -> String {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return "vm=error\(kr)" }
        let page = UInt64(getpagesize())
        func mb(_ pages: UInt64) -> UInt64 { pages * page >> 20 }
        let s = stats
        var line = "freeMB=\(mb(UInt64(s.free_count))) activeMB=\(mb(UInt64(s.active_count)))"
        line += " inactiveMB=\(mb(UInt64(s.inactive_count))) compressedMB=\(mb(UInt64(s.compressor_page_count)))"
        line += " wiredMB=\(mb(UInt64(s.wire_count))) swapins=\(s.swapins) swapouts=\(s.swapouts)"
        line += " pageins=\(s.pageins) pageouts=\(s.pageouts)"
        return line
    }

    static func machine(_ label: String) {
        let info = ProcessInfo.processInfo
        var line = "machine \(label) \(stamp()) thermal=\(info.thermalState.rawValue)"
        line += " lowPower=\(info.isLowPowerModeEnabled) ramGB=\(info.physicalMemory >> 30)"
        line += " uptimeS=\(Int(info.systemUptime)) \(vm())"
        line += " pressureLevel=\(sysctlInt("kern.memorystatus_vm_pressure_level")) swapUsedMB=\(swapUsedMB())"
        log(line)
    }

    // MARK: The probe

    @Test(.enabled(if: AppleEngine().availability == .ready)) func prewarmThenWait() async throws {
        let deadline = ContinuousClock.now + .seconds(12 * 60)
        let tally = Tally()
        let cases: [(String, Bool, Duration)] = [
            ("a-now", true, .zero), ("b-wait0.5s", true, .milliseconds(500)), ("c-wait2s", true, .seconds(2)),
            ("d-wait5s", true, .seconds(5)), ("e-noprewarm", false, .zero),
        ]
        Self.machine("start")
        var stopped = false
        rounds: for round in 0..<10 {
            // Round-robin, starting one case later each round, so drift doesn't favour a case.
            for i in 0..<cases.count {
                let (name, prewarm, wait) = cases[(i + round) % cases.count]
                if ContinuousClock.now > deadline {
                    Self.log("stop: time limit")
                    stopped = true
                    break rounds
                }
                let s = Self.session(prewarm: prewarm)
                if wait > .zero { try await Task.sleep(for: wait) }
                let o = await Self.ask(s)
                Self.log(Self.describe(name, round, o))
                tally.add(name, o)
                if tally.timeoutsInARow >= 2 {
                    Self.log("stop: two timeouts in a row")
                    stopped = true
                    break rounds
                }
            }
            Self.machine("round\(round)")
        }
        tally.summary()
        guard !stopped else { return }

        // Follow-up: does idling lose the model, or is a fresh session what is slow?
        // reuse: one session, prewarm, three requests back to back, idle 2 s, one more.
        // fresh: a new prewarmed session per request, asked at once, no idle.
        let follow = Tally()
        for round in 0..<3 {
            guard ContinuousClock.now < deadline, follow.timeoutsInARow < 2 else { break }
            let s = Self.session(prewarm: true)
            for n in 1...3 {
                let o = await Self.ask(s)
                Self.log(Self.describe("reuse-\(n)", round, o))
                follow.add("reuse-\(n)", o)
            }
            try await Task.sleep(for: .seconds(2))
            let o = await Self.ask(s)
            Self.log(Self.describe("reuse-4-after-idle2s", round, o))
            follow.add("reuse-4-after-idle2s", o)
            for n in 1...4 {
                let o = await Self.ask(Self.session(prewarm: true))
                Self.log(Self.describe("fresh-\(n)", round, o))
                follow.add("fresh-\(n)", o)
            }
            Self.machine("follow\(round)")
        }
        follow.summary()
        Self.machine("end")
    }
}
