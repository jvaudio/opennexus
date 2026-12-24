import Foundation
import NexusFormat
import Security

// Secrets on both platforms (M47b): the Mac's login Keychain and the iPad's own.

/// The Keychain: generic passwords, this app only (the login Keychain on the Mac).
public struct KeychainSecrets: SecretStore {
    public var service: String
    public init(service: String = "org.opennexus.sharing") { self.service = service }

    func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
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
        _ = add(data, account)
    }

    private func add(_ data: Data, _ account: String) -> OSStatus {
        var q = query(account)
        q[kSecValueData as String] = data
        q[kSecAttrLabel as String] = "OpenNexus sharing"
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(q as CFDictionary, nil)
    }

    @discardableResult public func updateSecret(_ data: Data, _ account: String) -> Bool {
        let new = [kSecValueData as String: data]
        var status = SecItemUpdate(query(account) as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound { status = add(data, account) }
        return status == errSecSuccess
    }

    public func deleteSecret(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}

/// The document passwords the person had remembered, in the Keychain (this app only). They're used
/// here to open files beside a document that are sealed with a password it no longer has (D788).
public struct RememberedPasswords: Sendable {
    /// The app's; tests have their own.
    @TaskLocal public static var current: RememberedPasswords = RememberedPasswords()

    var secrets: any SecretStore
    /// Settings › Security: whether one may be used without asking.
    var allowed: @Sendable () -> Bool

    public init(
        secrets: any SecretStore = KeychainSecrets(service: "org.opennexus.document-password"),
        allowed: @escaping @Sendable () -> Bool = {
            let d = UserDefaults.standard
            return d.object(forKey: "files.keychain") as? Bool ?? true && !d.bool(forKey: "files.touchID")
        }
    ) {
        self.secrets = secrets
        self.allowed = allowed
    }

    public func key(for info: PackageCrypto.Info) -> PackageCrypto.Key? {
        guard allowed(), let data = secrets.secret(info.keychainAccount) else { return nil }
        return PackageCrypto.derive(password: String(decoding: data, as: UTF8.self), info: info)
    }

    func forget(_ info: PackageCrypto.Info) { secrets.deleteSecret(info.keychainAccount) }

    /// `keys`, and those remembered.
    func ring(_ keys: PackageCrypto.Key?...) -> KeyRing { KeyRing(keys) { self.key(for: $0) } }
}
