import AppKit
import Foundation
import NexusFormat
import Testing

@testable import NexusCanvas
@testable import NexusCore

/// Diagnostics only (branch wip/save-path-diag, not for merging): where an autosave in place
/// overlapping a Save To stops under the parallel run.
final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [String] = []
    private let start = Date()
    func add(_ s: String) {
        lock.lock()
        let at = String(format: "%.2f ", Date().timeIntervalSince(start))
        steps.append(at + s + (Thread.isMainThread ? " [main]" : ""))
        lock.unlock()
    }
    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return steps
    }
}

final class LoggingDocument: FileBaseDocument {
    let log = StepLog()
    nonisolated override class var autosavesInPlace: Bool { true }

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        log.add("fileWrapper")
        return NexusPackage.directoryWrapper(from: NexusPackage.files(for: store.model))
    }

    override func save(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        log.add("save(to:) enter op \(saveOperation.rawValue)")
        super.save(to: url, ofType: typeName, for: saveOperation) { [log] e in
            log.add("save(to:) completion op \(saveOperation.rawValue) error \(String(describing: e))")
            completionHandler(e)
        }
        log.add("save(to:) return op \(saveOperation.rawValue)")
    }
}

@MainActor
@Suite(.serialized) struct SaveHangDiagnostics {
    let root = FileManager.default.temporaryDirectory.appending(path: "save-hang-\(UUID().uuidString)")

    nonisolated static func sampleMain(_ pid: Int32) {
        let out = FileManager.default.temporaryDirectory.appending(path: "sample-\(pid).txt")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = ["\(pid)", "2", "-mayDie", "-file", out.path]
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            print("DIAG sample failed: \(error)")
            return
        }
        let text = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard let i = lines.firstIndex(where: { $0.contains("com.apple.main-thread") }) else {
            print("DIAG sample status \(p.terminationStatus), no main thread in \(lines.count) lines")
            return
        }
        for l in lines[i..<min(i + 90, lines.count)] { print("DIAG main| \(l.prefix(220))") }
    }

    func run(hold: Bool) async throws {
        let url = root.appending(path: "Plan \(hold).nexus")
        try CollabMac.write(launchPlanDocument(), to: url)
        let doc = LoggingDocument()
        let model = try NexusPackage.read(from: url)
        doc.store.replace(with: model)
        doc.fileBase.read(model)
        doc.fileURL = url
        doc.fileType = "com.opennexus.document"
        doc.fileModificationDate = try url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        let log = doc.log
        let done = StepLog()
        // Watchdog off the main thread: is the main queue answering, and where are we?
        let pid = getpid()
        let start = Date()
        Thread.detachNewThread {
            for t in [5.0, 15.0, 35.0] {
                Thread.sleep(until: start.addingTimeInterval(t))
                if !done.all.isEmpty { return }
                let ping = StepLog()
                DispatchQueue.main.async { ping.add("pong") }
                Thread.sleep(forTimeInterval: 2)
                print("DIAG hold=\(hold) t=\(t) main queue answered: \(!ping.all.isEmpty); steps: \(log.all)")
                if t == 15 { Self.sampleMain(pid) }
            }
        }
        if hold {
            doc.performAsynchronousFileAccess { release in
                nonisolated(unsafe) let release = release
                log.add("hold granted")
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    log.add("hold released")
                    release()
                }
            }
        }
        doc.updateChangeCount(.changeDone)
        log.add("autosave call")
        doc.autosave(withImplicitCancellability: false) { e in
            log.add("autosave completion \(String(describing: e))")
        }
        log.add("autosave returned; save to call")
        var finished = 0
        let copy = root.appending(path: "Copy \(hold).nexus")
        doc.save(to: copy, ofType: "com.opennexus.document", for: .saveToOperation) { _ in finished += 1 }
        log.add("save to returned")
        try await waitUntil("saves done", seconds: 20) {
            log.all.contains { $0.contains("autosave completion") } && finished == 1
        }
        done.add("done")
        print("DIAG hold=\(hold) finished: \(log.all)")
    }

    @Test(.timeLimit(.minutes(1))) func autosaveAndSaveToWithAHeldFile() async throws {
        try await run(hold: true)
    }

    @Test(.timeLimit(.minutes(1))) func autosaveAndSaveToAlone() async throws {
        try await run(hold: false)
    }
}
