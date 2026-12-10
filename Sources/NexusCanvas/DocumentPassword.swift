import Foundation
import NexusFormat

/// Set Password… and Remove Password, as the Mac's and the iPad's documents both do them: the
/// Keychain item for the old key goes, the new key is derived, and it's remembered when asked
/// and Settings › Files allows. Refused while the document is read-only (OPN-297), before
/// anything changes: no save would write the file with the new key, so the file would keep the
/// old password while the one remembered for it was gone.
@MainActor
public enum DocumentPassword {
    /// Whether it applied; `key` is the document's.
    public static func set(
        _ password: String, hint: String?, remember: Bool, key: inout PackageCrypto.Key?, store: DocumentStore,
        keychain: any SecretStore, prefs: Preferences = .shared
    ) -> Bool {
        guard store.passwordRefusal == nil else { return false }
        if let old = key { keychain.deleteSecret(old.info.keychainAccount) }
        let new = PackageCrypto.derive(password: password, info: PackageCrypto.newInfo(hint: hint))
        key = new
        if remember && prefs.bool("files.keychain") {
            keychain.setSecret(Data(password.utf8), new.info.keychainAccount)
        }
        return true
    }

    /// Whether it applied; `key` is the document's.
    public static func remove(key: inout PackageCrypto.Key?, store: DocumentStore, keychain: any SecretStore) -> Bool {
        guard store.passwordRefusal == nil else { return false }
        if let old = key { keychain.deleteSecret(old.info.keychainAccount) }
        key = nil
        return true
    }
}
