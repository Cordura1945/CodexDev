import Foundation
import Security

/// Small values in the iOS keychain, on this device only and never in a backup or in iCloud.
enum Keychain {
    static let service = "com.codexdev.studio"

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    static func data(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    static func set(_ data: Data?, for account: String) throws {
        guard let data else {
            let status = SecItemDelete(query(account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        // Readable after the first unlock, so that a token can be renewed while the device is locked during a long task.
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(account) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query(account).merging(values) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    static func value<T: Decodable>(_ type: T.Type, _ account: String) -> T? {
        data(account).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
    static func store<T: Encodable>(_ value: T?, _ account: String) throws {
        try set(value.map { try JSONEncoder().encode($0) }, for: account)
    }
}

struct KeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        "Der Schlüsselbund ist nicht verfügbar (\(status)): \(SecCopyErrorMessageString(status, nil) as String? ?? "")"
    }
}
