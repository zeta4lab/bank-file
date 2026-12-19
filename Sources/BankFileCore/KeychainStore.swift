import Foundation
import Security

/// macOS Keychain wrapper (`Security.framework`) for storing bank XLSX passwords safely
/// under `net.zeta4.bank-file`. Intentionally exposes only write/delete/existence/list-profile
/// operations and internal retrieval for decryption — never print raw secrets in CLI output.
public protocol PasswordKeychainStore: Sendable {
    func set(password: String, profile: String) throws
    func get(profile: String) throws -> String?
    func exists(profile: String) throws -> Bool
    func listProfiles() throws -> [String]
    func delete(profile: String) throws -> Bool
}

public struct MacOSKeychainStore: PasswordKeychainStore {
    public static let defaultService = "net.zeta4.bank-file"
    public static let defaultProfile = "default"

    public let service: String

    public init(service: String = MacOSKeychainStore.defaultService) {
        self.service = service
    }

    public func set(password: String, profile: String = MacOSKeychainStore.defaultProfile) throws {
        guard !password.isEmpty else {
            throw BankFileError.invalidArgument("빈 비밀번호는 Keychain에 저장할 수 없습니다.")
        }
        let account = normalizeProfile(profile)
        var secretData = Data(password.utf8)
        defer { SecureBytes.zero(&secretData) }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        let updateAttrs: [String: Any] = [
            kSecValueData as String: secretData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrLabel as String: "BankFile (\(account))",
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw keychainError(updateStatus, action: "update")
        }

        var addQuery = baseQuery
        for (k, v) in updateAttrs {
            addQuery[k] = v
        }
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw keychainError(addStatus, action: "add")
        }
    }

    public func get(profile: String = MacOSKeychainStore.defaultProfile) throws -> String? {
        let account = normalizeProfile(profile)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw keychainError(status, action: "read")
        }
        guard var data = item as? Data else {
            return nil
        }
        defer { SecureBytes.zero(&data) }
        return String(data: data, encoding: .utf8)
    }

    public func exists(profile: String = MacOSKeychainStore.defaultProfile) throws -> Bool {
        let account = normalizeProfile(profile)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecItemNotFound {
            return false
        }
        guard status == errSecSuccess else {
            throw keychainError(status, action: "status")
        }
        return true
    }

    public func listProfiles() throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw keychainError(status, action: "list")
        }
        guard let items = result as? [[String: Any]] else {
            return []
        }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    public func delete(profile: String = MacOSKeychainStore.defaultProfile) throws -> Bool {
        let account = normalizeProfile(profile)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound {
            return false
        }
        guard status == errSecSuccess else {
            throw keychainError(status, action: "delete")
        }
        return true
    }

    private func normalizeProfile(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultProfile : trimmed
    }

    private func keychainError(_ status: OSStatus, action: String) -> BankFileError {
        let detail = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
        return .corruptFile("Keychain \(action) 실패: \(detail)")
    }
}
