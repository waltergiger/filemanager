import Foundation
import Security

public protocol SecretStore: Sendable {
    func secret(for id: String) -> String?
    func setSecret(_ secret: String?, for id: String)
}

/// Passwords and key passphrases live only in the login Keychain; the volume file stores no secret, just the id used as the account.
public struct KeychainSecretStore: SecretStore {
    private let service: String

    public init(service: String = "dev.dualis.volume") {
        self.service = service
    }

    private func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id]
    }

    public func secret(for id: String) -> String? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func setSecret(_ secret: String?, for id: String) {
        SecItemDelete(query(id) as CFDictionary)
        guard let secret, !secret.isEmpty else { return }
        var q = query(id)
        q[kSecValueData as String] = Data(secret.utf8)
        // Not synced to iCloud and not readable while the Mac is locked.
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func secret(for id: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[id]
    }

    public func setSecret(_ secret: String?, for id: String) {
        lock.lock(); defer { lock.unlock() }
        values[id] = secret
    }
}
