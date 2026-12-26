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

    /// What `ai` says besides the lock.
    public static func rest(of ai: JSONValue?) -> [String: JSONValue] {
        var ai = ai?.objectValue ?? [:]
        ai[flag] = nil
        return ai
    }

    /// A file of a document, a JSON object, saying that the document is locked, or saying nothing of it.
    public static func setting(_ on: Bool, inFile file: JSONValue) -> JSONValue {
        guard case .object(var file) = file else { return file }
        file[key] = setting(on, in: file[key])
        return .object(file)
    }

    /// Whether what's merged of two copies of a document that both changed is locked, wherever they
    /// come from: if either is, whichever of them merges, and whatever both came from (D937). What was
    /// typed under the lock in one stays under it, though it was turned off in the other.
    public static func merged(_ one: Bool, _ other: Bool) -> Bool { one || other }
}
