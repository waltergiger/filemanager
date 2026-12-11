import Foundation
#if canImport(Security)
import Security
#elseif os(Windows)
import CWinCred
#endif

public protocol SecretStore: Sendable {
    func secret(for id: String) -> String?
    func setSecret(_ secret: String?, for id: String)
}

#if canImport(Security)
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

public typealias SystemSecretStore = KeychainSecretStore
#elseif os(Windows)
/// Passwords and key passphrases live only in the user's Credential Manager vault, which Windows encrypts with the
/// sign-in of this account; the volume file stores no secret, just the id used in the target name.
public struct CredentialManagerSecretStore: SecretStore {
    private let service: String

    public init(service: String = "dev.dualis.volume") {
        self.service = service
    }

    private func target(_ id: String) -> [WCHAR] { Array("\(service):\(id)".utf16) + [0] }

    public func secret(for id: String) -> String? {
        var found: PCREDENTIALW?
        guard CredReadW(target(id), DWORD(CRED_TYPE_GENERIC), 0, &found), let found else { return nil }
        defer { CredFree(found) }
        guard let blob = found.pointee.CredentialBlob else { return nil }
        return String(data: Data(bytes: blob, count: Int(found.pointee.CredentialBlobSize)), encoding: .utf8)
    }

    public func setSecret(_ secret: String?, for id: String) {
        var name = target(id)
        guard let secret, !secret.isEmpty else {
            CredDeleteW(name, DWORD(CRED_TYPE_GENERIC), 0)
            return
        }
        var blob = Array(secret.utf8)
        var user = Array(id.utf16) + [0]
        name.withUnsafeMutableBufferPointer { name in
            blob.withUnsafeMutableBufferPointer { blob in
                user.withUnsafeMutableBufferPointer { user in
                    var credential = CREDENTIALW()
                    credential.Type = DWORD(CRED_TYPE_GENERIC)
                    credential.TargetName = name.baseAddress
                    credential.UserName = user.baseAddress
                    credential.CredentialBlob = blob.baseAddress
                    credential.CredentialBlobSize = DWORD(blob.count)
                    // Kept on this PC only: not roamed to other machines of a domain account.
                    credential.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                    CredWriteW(&credential, 0)
                }
            }
        }
    }
}

public typealias SystemSecretStore = CredentialManagerSecretStore
#endif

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
