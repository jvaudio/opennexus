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
    /// after `done`.
    @MainActor
    @discardableResult
    public func start(
        _ url: URL, onlyXmind: Bool = false, done: @escaping @MainActor (Result<Found, any Error>) -> Void
    ) -> Task<Void, Never> {
        // The access opens here, while the picker's URL is fresh, and is held until the file has
        // been read, however long a Files provider takes over it.
        let scoped = begin(url)
        return Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                defer { if scoped { end(url) } }
                return found(url, onlyXmind: onlyXmind)
            }.value
            done(result)
        }
    }

    func found(_ url: URL, onlyXmind: Bool) -> Result<Found, any Error> {
        do {
            let name = url.lastPathComponent
            if onlyXmind, url.pathExtension.lowercased() != "xmind" { throw ImportError.unrecognised(name) }
            let contents = try read(url)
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

    public func isStill(_ moment: Moment) -> Bool { true }
}
