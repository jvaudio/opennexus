import Foundation
import NexusFormat
import NexusInterchange

/// Reads a file another app made, for the iPad's Import… and Open Xmind File… (OPN-350): the
/// file's bytes and their conversion, off the main actor, inside its security-scoped access. The steps can be
/// replaced, so tests see where and when each runs.
public struct FileImport: Sendable {
    /// A file's bytes, or a folder's files (`.mindnode`, `.textbundle`).
    public enum Contents: Sendable {
        case data(Data)
        case folder([String: Data])
    }

    /// What a file turned out to hold.
    public enum Found: Sendable {
        case document(Imported)
        /// A picture's or PDF's bytes: image to map reads them next (`ImageImportProgress`).
        case image(Data)
    }

    var begin: @Sendable (URL) -> Bool = { $0.startAccessingSecurityScopedResource() }
    var end: @Sendable (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    var read: @Sendable (URL) throws -> Contents = { try FileImport.contents(of: $0) }
    var convert: @Sendable (String, Contents) throws -> Imported = { try FileImport.imported(name: $0, $1) }

    public init() {}

    /// Reads and converts `url`; `done` gets what it holds, or why it couldn't be read, on the
    /// main actor. `onlyXmind` refuses anything but an .xmind file. The returned task ends
    /// after `done`. Cancelling it answers with a `CancellationError` at once, also while a
    /// Files provider is stuck; the access is still ended when the read lets go.
    @MainActor
    @discardableResult
    public func start(
        _ url: URL, onlyXmind: Bool = false, done: @escaping @MainActor (Result<Found, any Error>) -> Void
    ) -> Task<Void, Never> {
        // The access opens here, while the picker's URL is fresh, and is held until the file has
        // been read, however long a Files provider takes over it.
        let scoped = begin(url)
        return Task { @MainActor in
            let answer = Answer()
            let result = await withTaskCancellationHandler {
                await withCheckedContinuation { c in
                    answer.wait(c)
                    // A queue rather than a task: a stuck read would hold one of the few threads
                    // every task shares.
                    DispatchQueue.global(qos: .userInitiated).async {
                        let found = self.found(url, onlyXmind: onlyXmind) { answer.isGiven }
                        if scoped { self.end(url) }
                        answer.give(found)
                    }
                }
            } onCancel: {
                answer.give(.failure(CancellationError()))
            }
            done(result)
        }
    }

    /// The first answer: what was found, or that the import was cancelled.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: Result<Found, any Error>?
        private var waiting: CheckedContinuation<Result<Found, any Error>, Never>?

        var isGiven: Bool { lock.withLock { answer != nil } }

        func wait(_ c: CheckedContinuation<Result<Found, any Error>, Never>) {
            let given = lock.withLock {
                if answer == nil { waiting = c }
                return answer
            }
            if let given { c.resume(returning: given) }
        }

        func give(_ result: Result<Found, any Error>) {
            let c = lock.withLock { () -> CheckedContinuation<Result<Found, any Error>, Never>? in
                guard answer == nil else { return nil }
                answer = result
                defer { waiting = nil }
                return waiting
            }
            c?.resume(returning: result)
        }
    }

    /// `cancelled` is asked between the steps: nobody waits for the rest then.
    private func found(_ url: URL, onlyXmind: Bool, cancelled: () -> Bool) -> Result<Found, any Error> {
        do {
            let name = url.lastPathComponent
            if onlyXmind, url.pathExtension.lowercased() != "xmind" { throw ImportError.unrecognised(name) }
            if cancelled() { throw CancellationError() }
            let contents = try read(url)
            if cancelled() { throw CancellationError() }
            if case .data(let data) = contents, InterchangeFormat.detect(name: name) == .image {
                return .success(.image(data))
            }
            return .success(.document(try convert(name, contents)))
        } catch {
            return .failure(error)
        }
    }

    static func contents(of url: URL) throws -> Contents {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return .folder(NexusPackage.flatten(try FileWrapper(url: url, options: .immediate)))
        }
        return .data(try Data(contentsOf: url))
    }

    static func imported(name: String, _ contents: Contents) throws -> Imported {
        switch contents {
        case .data(let data): try Interchange.importFile(name: name, data: data)
        case .folder(let files): try Interchange.importFile(name: name, files: files)
        }
    }
}

/// What a window shows, by turn, so work that ends later can tell whether it's still that
/// (D784): an import never replaces what the person has opened since.
public struct ShownDocument: Sendable {
    /// One thing the window showed.
    public struct Moment: Equatable, Sendable { let turn: Int }

    private var turn = 0

    public init() {}

    public var now: Moment { Moment(turn: turn) }

    /// The window shows something else, or was asked to.
    public mutating func changed() { turn += 1 }

    public func isStill(_ moment: Moment) -> Bool { moment == now }
}
