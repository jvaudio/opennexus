import Foundation
import NexusCore
import NexusFormat

/// Why it isn't known what an open document's own file holds (OPN-514).
public enum FileDoubt: Equatable, Sendable {
    case sealed
    case unread
}

/// What a locked document holds, sealed, compared with its file.
public enum HeldContent: Sendable {
    case asRead
    case saved
    case unsaved
}

/// The places for the tests of OPN-514, with what happened before.
extension SessionFile {
    public enum OnDisk: Sendable {
        case missing
        case document(DocumentModel)
    }

    public struct EarlierPassword: Error {}
}
