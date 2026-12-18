import Foundation
import Security

public protocol SecretStore: Sendable {
    func read(account: String) -> String?
    func write(_ value: String, account: String) throws
    func delete(account: String)
}

public struct KeychainError: Error, Sendable, Equatable {
    public var status: OSStatus
}

/// API keys live here and nowhere else (C13). Only this app's own service name is ever touched.
///
/// Items go in the data-protection keychain (`kSecUseDataProtectionKeychain`), which isn't tied to the
/// app's code signature, so a rebuild doesn't trigger a password prompt. If that keychain refuses
/// (-34018, missing entitlement: verified for ad-hoc and unsigned builds) the store falls back to the legacy login
/// keychain. Items found there are copied into the data-protection keychain when that works.
/// Call these from a background task: Keychain calls can block (and prompt).
public struct KeychainStore: SecretStore {
    public static let defaultService = "local.hutototo.AIReader"
    public var service: String

    public init(service: String = KeychainStore.defaultService) {
        self.service = service
    }

    /// The attribute dictionary for one account. Exposed for tests (no Keychain access happens here).
    func query(_ account: String, dataProtection: Bool) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if dataProtection { q[kSecUseDataProtectionKeychain as String] = true }
        return q
    }

    func addAttributes(_ account: String, data: Data, dataProtection: Bool) -> [String: Any] {
        var q = query(account, dataProtection: dataProtection)
        q[kSecValueData as String] = data
        if dataProtection { q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock }
        return q
    }

    private func copy(_ account: String, dataProtection: Bool) -> String? {
        var q = query(account, dataProtection: dataProtection)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func store(_ data: Data, account: String, dataProtection: Bool) -> OSStatus {
        let status = SecItemUpdate(query(account, dataProtection: dataProtection) as CFDictionary,
                                   [kSecValueData as String: data] as CFDictionary)
        if status != errSecItemNotFound { return status }
        return SecItemAdd(addAttributes(account, data: data, dataProtection: dataProtection) as CFDictionary, nil)
    }

    public func read(account: String) -> String? {
        if let value = copy(account, dataProtection: true) { return value }
        guard let legacy = copy(account, dataProtection: false) else { return nil }
        // Move an early-version key across so later reads (and rebuilds) don't touch the legacy keychain.
        if store(Data(legacy.utf8), account: account, dataProtection: true) == errSecSuccess {
            SecItemDelete(query(account, dataProtection: false) as CFDictionary)
        }
        return legacy
    }

    public func write(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let status = store(data, account: account, dataProtection: true)
        if status == errSecSuccess {
            SecItemDelete(query(account, dataProtection: false) as CFDictionary)
            return
        }
        // errSecMissingEntitlement: this signing identity can't use the data-protection keychain.
        let legacy = store(data, account: account, dataProtection: false)
        if legacy != errSecSuccess { throw KeychainError(status: legacy) }
    }

    public func delete(account: String) {
        SecItemDelete(query(account, dataProtection: true) as CFDictionary)
        SecItemDelete(query(account, dataProtection: false) as CFDictionary)
    }
}

/// For tests: never touches the Keychain.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    // Safe: all access goes through the lock.
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init() {}
    public func read(account: String) -> String? { lock.withLock { values[account] } }
    public func write(_ value: String, account: String) throws { lock.withLock { values[account] = value } }
    public func delete(account: String) { _ = lock.withLock { values.removeValue(forKey: account) } }
}
