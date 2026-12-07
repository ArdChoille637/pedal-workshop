// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Pedal Workshop Contributors
// https://github.com/ArdChoille637/pedal-workshop

import Foundation
import Security

/// Stores small secrets, such as API keys, in the login keychain.
/// "Not stored" is nil or false; every other problem is thrown, so a locked
/// or refused keychain is never mistaken for a missing key.
enum KeychainHelper {

    static func read(_ key: String) throws -> String? {
        var query = item(key)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let string = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode)
        }
        return string
    }

    /// Looks for the item without reading the secret, so macOS has no reason
    /// to ask the user for access.
    static func exists(_ key: String) throws -> Bool {
        var query = item(key)
        query[kSecReturnAttributes] = true
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return false }
        try check(status)
        return true
    }

    /// Updates in place, so a failed write leaves the old value stored.
    static func set(_ value: String, forKey key: String) throws {
        let data = Data(value.utf8)
        let status = SecItemUpdate(item(key) as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        var new = item(key)
        new[kSecValueData] = data
        new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
        try check(SecItemAdd(new as CFDictionary, nil))
    }

    static func delete(_ key: String) throws {
        let status = SecItemDelete(item(key) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    /// Moves a plain-text value left in UserDefaults by an old version into
    /// the keychain. A value already in the keychain is newer and wins. The
    /// old copy stays if the keychain can't be read or written.
    static func migrateFromDefaults(
        key: String,
        defaults: UserDefaults = .standard,
        exists: (String) throws -> Bool = KeychainHelper.exists,
        set: (String, String) throws -> Void = { try KeychainHelper.set($0, forKey: $1) }
    ) {
        guard let old = defaults.string(forKey: key) else { return }
        do {
            if !old.isEmpty, try !exists(key) { try set(old, key) }
            defaults.removeObject(forKey: key)
        } catch {
            // Tried again at the next launch.
        }
    }

    private static func item(_ key: String) -> [CFString: Any] {
        [kSecClass:       kSecClassGenericPassword,
         kSecAttrService: Bundle.main.bundleIdentifier ?? "com.pedalworkshop",
         kSecAttrAccount: key]
    }

    private static func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw KeychainError(status: status) }
    }
}

struct KeychainError: LocalizedError {
    let status: OSStatus
    var errorDescription: String? {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "Keychain: \(reason)"
    }
}
