import Foundation
import NexusFormat

/// Set Password… and Remove Password, as the Mac's and the iPad's documents both do them: the
/// Keychain item for the old key goes, the new key is derived, and it's remembered when asked
/// and Settings › Files allows. Refused while the document is read-only (OPN-297), before
/// anything changes: no save would write the file with the new key, so the file would keep the
/// old password while the one remembered for it was gone.
///
/// The document's key is its store's (`FileSeal`), so this only makes the new one: the caller
/// hands what comes back to `SessionFile.passwordChanged`, which also seals what a live session
/// keeps on disk (D730).
@MainActor
public enum DocumentPassword {
    /// The document's new key, or nil when refused; `key` is the one it has now.
    public static func set(
        _ password: String, hint: String?, remember: Bool, key: PackageCrypto.Key?, store: DocumentStore,
        keychain: any SecretStore, prefs: Preferences = .shared
    ) -> PackageCrypto.Key? {
        guard store.passwordRefusal == nil else { return nil }
        if let old = key { keychain.deleteSecret(old.info.keychainAccount) }
        let new = PackageCrypto.derive(password: password, info: PackageCrypto.newInfo(hint: hint))
        if remember && prefs.bool("files.keychain") {
            keychain.setSecret(Data(password.utf8), new.info.keychainAccount)
        }
        return new
    }

    /// Whether it applied; `key` is the one the document has now.
    public static func remove(key: PackageCrypto.Key?, store: DocumentStore, keychain: any SecretStore) -> Bool {
        guard store.passwordRefusal == nil else { return false }
        if let old = key { keychain.deleteSecret(old.info.keychainAccount) }
        return true
    }
}
