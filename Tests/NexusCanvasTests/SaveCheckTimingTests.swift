import Foundation
import NexusFormat
import Testing
import TimingBudget

@testable import NexusCanvas

/// OPN-551: what it costs, on the main thread on the Mac, to know a document's file again after a save. In `TIMED`.
@MainActor
@Suite(.serialized) struct SaveCheckTimingTests {
    /// 500 MB of recordings take no longer than none: they aren't read. The files are empty blocks, which take no room
    /// on the disk and are as long to read. 50 ms: three frames, and a tenth of what reading them takes.
    @Test(arguments: [true, false]) func mediaCostsASaveNothing(_ hasPassword: Bool) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "media-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let beside = root.appending(path: "Beside.nexus")
        try fm.createDirectory(at: beside.appending(path: "assets"), withIntermediateDirectories: true)
        try fm.createDirectory(at: beside.appending(path: "canvases"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: beside.appending(path: "manifest.json"))
        func empty(_ name: String, megabytes: UInt64) throws {
            let file = beside.appending(path: name)
            try Data().write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: megabytes << 20)
            try handle.close()
        }
        if hasPassword {
            try empty(PackageCrypto.payload, megabytes: 500)
        } else {
            try Data(repeating: 32, count: 1 << 20).write(to: beside.appending(path: "canvases/c1.json"))
            for i in 1...5 { try empty("assets/\(String(repeating: "\(i)", count: 20)).m4a", megabytes: 100) }
        }
        let url = root.appending(path: "Plan.nexus")
        let store = DocumentStore(model: .blank())
        let check = SaveCheck()
        var took = ContinuousClock().measure { check.wrote(at: beside) }
        try fm.moveItem(at: beside, to: url)
        took += ContinuousClock().measure { SessionFile.landed(store, at: url, check) }
        #expect(SessionFile.isChanged(store, at: url, check) == false)
        let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
        let measured = timed(hasPassword ? "500 MB with a password" : "500 MB of media", ms, under: 50)
        #expect(ms < 50, "\(measured)")
    }
}
