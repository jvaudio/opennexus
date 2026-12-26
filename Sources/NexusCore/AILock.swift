#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// The document's AI lock as its files say it: `"ai": {"localOnly": true}`, in the manifest, in each canvas and in
/// the chats (OPN-173, D936). Other keys in `ai` are a later version's, and stay as they are.
public enum AILock {
    public static let key = "ai"
    static let reasonKey = "localOnlyReason"
    private static let flag = "localOnly"

    /// Fails closed: anything but an absent key, null or false is a lock.
    public static func isOn(_ ai: JSONValue?) -> Bool {
        switch ai {
        case nil, .null?: return false
        case .object(let ai)?:
            switch ai[flag] {
            case nil, .null?, .bool(false)?: return false
            default: return true
            }
        default: return true
        }
    }

    /// `ai` with the lock on, or without it; nil when nothing is left in it.
    public static func setting(_ on: Bool, in ai: JSONValue?) -> JSONValue? {
        var ai = ai?.objectValue ?? [:]
        ai[flag] = on ? .bool(true) : nil
        if !on { ai[reasonKey] = nil }
        return ai.isEmpty ? nil : .object(ai)
    }

    /// A file of a document, a JSON object, saying that the document is locked, or saying nothing of it.
    public static func setting(_ on: Bool, inFile file: JSONValue) -> JSONValue {
        guard case .object(var file) = file else { return file }
        file[key] = setting(on, in: file[key])
        return .object(file)
    }

    /// Whether what's merged of two copies of a document is locked, wherever they come from (OPN-558). `base`: what
    /// both came from; nil when that isn't known.
    /// A lock on this side stays, also when the other side turned it off since: that's for each copy to do, as with
    /// a file that changed (D684). One on the other side is taken, unless this side had it too and turned it off.
    public static func merged(base: Bool?, mine: Bool, theirs: Bool) -> Bool {
        mine || theirs && base != true
    }
}
