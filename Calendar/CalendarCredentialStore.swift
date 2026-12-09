import Foundation
import Security

struct CalendarCredentialStore {
    private let service = "today.topshelf.calendar.caldav"

    func save(password: String, for accountID: UUID) throws {
        let query = key(for: accountID)
        let data = Data(password.utf8)
        let status = SecItemUpdate(query as CFDictionary, [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status)
        }
    }

    func password(for accountID: UUID) throws -> String {
        var query = key(for: accountID)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { throw KeychainError(status) }
        guard let data = result as? Data, let password = String(data: data, encoding: .utf8) else {
            throw KeychainError(errSecDecode)
        }
        return password
    }

    func delete(for accountID: UUID) throws {
        let status = SecItemDelete(key(for: accountID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status)
        }
    }

    private func key(for accountID: UUID) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: accountID.uuidString,
            kSecAttrSynchronizable: false
        ]
    }
}

struct KeychainError: Error {
    let status: OSStatus
    init(_ status: OSStatus) { self.status = status }
}
