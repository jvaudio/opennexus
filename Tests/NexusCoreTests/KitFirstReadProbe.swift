import Foundation
import Testing

@testable import NexusCore

/// TEMPORARY (removed before the pull request): what the first descriptor read costs.
@Suite struct KitFirstReadProbe {
    static func ms(_ d: Duration) -> String {
        String(format: "%.2f", Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000)
    }

    static func timed(_ n: Int, _ body: () throws -> Void) rethrows -> String {
        var runs: [Duration] = []
        for _ in 0..<n {
            let c = ContinuousClock()
            let t = c.now
            try body()
            runs.append(c.now - t)
        }
        runs.sort()
        return "min \(ms(runs[0])) median \(ms(runs[runs.count / 2])) max \(ms(runs[runs.count - 1]))"
    }

    @Test func firstRead() throws {
        let clock = ContinuousClock()
        let t0 = clock.now
        let all = DiagramDescriptor.all
        let cold = clock.now - t0
        print("KIT-PROBE cold first DiagramDescriptor.all: \(Self.ms(cold)) ms (\(all.count) types)")
        let folder = try #require(DiagramKit.builtInFolder)
        let dirs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var files = 0
        var bytes = 0
        var starters = 0
        for d in dirs {
            let f = try DiagramKit.readFiles(d)
            files += f.count
            bytes += f.values.map(\.count).reduce(0, +)
            starters += f.keys.filter { $0.hasPrefix("starters/") }.count
        }
        print("KIT-PROBE read: \(dirs.count) folders, \(files) files, \(starters) starters, \(bytes) bytes")
        let full = Self.timed(20) { _ = DiagramKit.loadAll(in: folder) }
        print("KIT-PROBE warm loadAll, all folders: \(full)")
        let dfd = folder.appending(path: "dfd")
        let base = try Self.timed(20) { _ = try DiagramKit.load(folder: dfd) }
        print("KIT-PROBE warm load, dfd only (the base's set): \(base)")
        // Manifests only: every package without its starters and guide (starters on demand).
        var manifests: [Data] = []
        for d in dirs {
            let data = try Data(contentsOf: d.appending(path: "type.json"))
            var m = try JSONDecoder().decode(JSONValue.self, from: data).objectValue ?? [:]
            m.removeValue(forKey: "starters")
            m.removeValue(forKey: "guide")
            manifests.append(try JSONEncoder().encode(JSONValue.object(m)))
        }
        let lean = try Self.timed(20) {
            for d in dirs { _ = try Data(contentsOf: d.appending(path: "type.json")) }
            for m in manifests { _ = try DiagramKit.decode(manifest: m, files: [:], source: "x") }
        }
        print("KIT-PROBE warm manifests only, all folders: \(lean)")
    }
}
