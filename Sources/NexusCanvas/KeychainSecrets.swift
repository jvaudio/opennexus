import Foundation
import NexusFormat
import Security

// Secrets on both platforms (M47b): the Mac's login Keychain and the iPad's own.

/// The Keychain: generic passwords, this app only (the login Keychain on the Mac).
public struct KeychainSecrets: SecretStore {
    public var service: String
    /// What Keychain Access shows as the item's name.
    public var label: String
    /// Items stay on this device: never in a backup restored to another one, never synced
    /// (`…ThisDeviceOnly`). AI provider keys; sharing's items and document passwords keep
    /// `kSecAttrAccessibleWhenUnlocked`, as they always had.
    public var thisDeviceOnly: Bool

    public init(
        service: String = "org.opennexus.sharing", label: String = "OpenNexus sharing", thisDeviceOnly: Bool = false
    ) {
        self.service = service
        self.label = label
        self.thisDeviceOnly = thisDeviceOnly
    }

    var accessibility: CFString {
        thisDeviceOnly ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleWhenUnlocked
    }

    func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    /// The item `setSecret` and `storeSecret` add: readable only while the device is
    /// unlocked, and never synced (no `kSecAttrSynchronizable`).
    func item(_ data: Data, _ account: String) -> [String: Any] {
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrLabel as String] = label
        q[kSecAttrAccessible as String] = accessibility
        return q
    }

    public func secret(_ account: String) -> Data? {
        if case .found(let data) = lookUp(account) { data } else { nil }
    }

    public func lookUp(_ account: String) -> SecretLookup {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        // Locked, damaged, not allowed: anything else isn't "there is none".
        switch SecItemCopyMatching(q as CFDictionary, &out) {
        case errSecSuccess: return (out as? Data).map(SecretLookup.found) ?? .failed
        case errSecItemNotFound: return .missing
        default: return .failed
        }
    }

    public func setSecret(_ data: Data, _ account: String) {
        deleteSecret(account)
        SecItemAdd(item(data, account) as CFDictionary, nil)
    }

    @discardableResult public func updateSecret(_ data: Data, _ account: String) -> Bool {
        storeSecret(data, account)
    }

    public func deleteSecret(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }

    /// Replaces the secret in place, or adds it: the old one is never deleted first, so a
    /// write the Keychain refuses leaves it as it was.
    public func storeSecret(_ data: Data, _ account: String) -> Bool {
        let change = [kSecValueData as String: data] as CFDictionary
        switch SecItemUpdate(query(account) as CFDictionary, change) {
        case errSecSuccess: return true
        case errSecItemNotFound: return SecItemAdd(item(data, account) as CFDictionary, nil) == errSecSuccess
        default: return false
        }
    }

    /// The Keychain itself refuses a second item for the same account.
    public func addSecret(_ data: Data, _ account: String) -> Bool {
        SecItemAdd(item(data, account) as CFDictionary, nil) == errSecSuccess
    }

    /// Asks whether the item exists, reading neither its data nor its attributes.
    public func hasSecret(_ account: String) -> Bool {
        var q = query(account)
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }
}

/// The document passwords the person had remembered, in the Keychain (this app only), as far as
/// what's kept beside a document goes: none is ever used to open a file here (D790).
public struct RememberedPasswords: Sendable {
    /// The app's; tests have their own.
    @TaskLocal static var current: RememberedPasswords = RememberedPasswords()

    var secrets: any SecretStore = KeychainSecrets(service: "org.opennexus.document-password")

    func forget(_ info: PackageCrypto.Info) { secrets.deleteSecret(info.keychainAccount) }
}
