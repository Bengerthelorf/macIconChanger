//
//  KeychainHelper.swift
//  IconChanger
//

import Foundation
import Security

enum KeychainHelper {
    private static func item(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.zhuhaoyu.IconChanger",
            kSecAttrAccount as String: account
        ]
    }

    static func read(account: String) throws -> Data? {
        guard !UIReviewMode.isEnabled else { return nil }
        var query = item(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        // Denied, cancelled or locked is NOT equivalent to an empty Keychain.
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return data
    }

    static func write(account: String, data: Data, creating: Bool) throws {
        guard !UIReviewMode.isEnabled else { return }
        var query = item(account)
        let status: OSStatus
        if creating {
            query[kSecValueData as String] = data
            query[kSecAttrLabel as String] = "IconChanger — macOSicons.com API Keys"
            status = SecItemAdd(query as CFDictionary, nil)
        } else {
            // Preserve the ACL, including the user's Always Allow decision.
            let update = [kSecValueData as String: data]
            status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
