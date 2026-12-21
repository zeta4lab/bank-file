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

    public let service: String

    public init(service: String = MacOSKeychainStore.defaultService) {
        self.service = service
    }

    public func set(password: String, profile: String) throws {
        guard !password.isEmpty else {
            throw BankFileError.invalidArgument("빈 비밀번호는 Keychain에 저장할 수 없습니다.")
        }
        var secretData = Data(password.utf8)
        defer { SecureBytes.zero(&secretData) }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profile,
        ]

        let updateAttrs: [String: Any] = [
            kSecValueData as String: secretData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrLabel as String: SavedPassword.keychainLabel(for: profile),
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

    public func get(profile: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profile,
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

    public func exists(profile: String) throws -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profile,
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

    public func delete(profile: String) throws -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: profile,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound {
            return false
        }
        if status == errSecInvalidOwnerEdit {
            return try deleteItemsOwnedByAnotherExecutable(matching: query)
        }
        guard status == errSecSuccess else {
            throw keychainError(status, action: "delete")
        }
        return true
    }

    /// In the file-based login keychain, `SecItemDelete` succeeds only for the executable that
    /// created the item. BankFile.app and `bank-file-cli` are separate executables, so the
    /// other one gets `errSecInvalidOwnerEdit` even though it may read and update the item.
    /// `SecKeychainItemDelete` on a reference to the same item is not limited that way.
    private func deleteItemsOwnedByAnotherExecutable(matching query: [String: Any]) throws -> Bool {
        var refQuery = query
        refQuery[kSecReturnRef as String] = true
        refQuery[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(refQuery as CFDictionary, &result)
        if status == errSecItemNotFound {
            return false
        }
        guard status == errSecSuccess else {
            throw keychainError(status, action: "delete")
        }
        let items = (result as? [AnyObject]) ?? []
        for item in items {
            // Deprecated since macOS 10.10, but it is the only call that deletes another
            // executable's item in the file-based keychain without a prompt.
            let deleteStatus = SecKeychainItemDelete(item as! SecKeychainItem)
            guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
                throw keychainError(deleteStatus, action: "delete")
            }
        }
        return !items.isEmpty
    }

    /// Maps a Keychain `OSStatus` to the error BankFile reports.
    public static func error(for status: OSStatus, action: String) -> BankFileError {
        let detail = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
        return .keychain("Keychain \(action) 실패: \(detail)")
    }

    private func keychainError(_ status: OSStatus, action: String) -> BankFileError {
        Self.error(for: status, action: action)
    }
}
