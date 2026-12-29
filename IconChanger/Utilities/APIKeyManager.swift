//
//  APIKeyManager.swift
//  IconChanger
//

import Foundation

/// The primary and additional macOSicons credentials have one Keychain ACL.
/// The archive still exposes the two legacy fields, only for encrypted backups.
struct APIKeys: Codable, Equatable, Sendable {
    var primary = ""
    var additional: [String] = []

    func enabled(in defaults: UserDefaults = .standard) -> [String] {
        let candidates = [primary] + (defaults.bool(forKey: "t2e") ? additional : [])
        return candidates.compactMap(IconRemoteRequestPolicy.normalizedAPIKey)
    }

    static func decodeAdditional(_ data: Data) throws -> [String] {
        guard !data.isEmpty else { return [] }
        return try JSONDecoder().decode([String].self, from: data)
    }
}

final class APIKeyManager: @unchecked Sendable {
    static let shared = APIKeyManager()
    private static let account = "macOSicons.keys.v1"
    private static let migrated = "macOSicons.keys.v1.migrated"
    private let defaults: UserDefaults
    private let lock = NSLock()
    // All access, including the initial user prompt and read-modify-write, is
    // serialized. No credential is cached in preferences or a disk file.
    private var cached: APIKeys?
    private var exists = false
    private var loadError: AccessError?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    enum AccessError: LocalizedError {
        case unavailable, saveFailed

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return NSLocalizedString("Couldn’t read the macOSicons API key from Keychain. Retry to allow access.", comment: "Keychain unavailable")
            case .saveFailed:
                return NSLocalizedString("Couldn’t save the API keys to Keychain. Your previous keys are unchanged.", comment: "Keychain write failed")
            }
        }
    }

    static var selectedIndex: Int {
        get { max(0, UserDefaults.standard.integer(forKey: "t2ki")) }
        set { UserDefaults.standard.set(newValue, forKey: "t2ki") }
    }

    func load(retry: Bool = false) throws -> APIKeys {
        lock.lock()
        defer { lock.unlock() }
        if retry { loadError = nil }
        return try loadLocked()
    }

    func update(primary: String? = nil, additional: [String]? = nil) throws {
        lock.lock()
        defer { lock.unlock() }
        var keys = try loadLocked()
        if let primary { keys.primary = primary }
        if let additional { keys.additional = additional }
        if keys != cached { try saveLocked(keys) }
    }

    private func loadLocked() throws -> APIKeys {
        if let cached { return cached }
        if let loadError { throw loadError }
        do {
            if let data = try KeychainHelper.read(account: Self.account) {
                let keys = try JSONDecoder().decode(APIKeys.self, from: data)
                exists = true
                cached = keys
                if !defaults.bool(forKey: Self.migrated) { defaults.set(true, forKey: Self.migrated) }
                return keys
            }
            // Don't resurrect obsolete credentials after the user has removed
            // the consolidated item in Keychain Access.
            if defaults.bool(forKey: Self.migrated) {
                cached = APIKeys()
                return APIKeys()
            }

            // Migration is all-or-nothing. A refusal on either old account must
            // not produce an incomplete bundle or overwrite any existing item.
            let primaryData = try KeychainHelper.read(account: "apiKey")
            let extraData = try KeychainHelper.read(account: "t2k") ?? KeychainHelper.read(account: "apiExtraKeys")
            let legacy = defaults.string(forKey: "apiKey")
            var keys = APIKeys()
            if let primaryData {
                guard let value = String(data: primaryData, encoding: .utf8) else { throw AccessError.unavailable }
                keys.primary = value
            } else if let legacy {
                keys.primary = legacy
            }
            if let extraData { keys.additional = try APIKeys.decodeAdditional(extraData) }
            if primaryData != nil || extraData != nil || legacy != nil {
                try saveLocked(keys)
                if legacy == keys.primary { defaults.removeObject(forKey: "apiKey") }
            } else {
                cached = keys
            }
            return keys
        } catch {
            let problem = error as? AccessError ?? AccessError.unavailable
            loadError = problem
            throw problem
        }
    }

    private func saveLocked(_ keys: APIKeys) throws {
        do {
            let data = try JSONEncoder().encode(keys)
            try KeychainHelper.write(account: Self.account, data: data, creating: !exists)
        } catch {
            throw AccessError.saveFailed
        }
        if !exists { defaults.set(true, forKey: Self.migrated) }
        exists = true
        cached = keys
    }

    /// Launch only migrates non-sensitive preferences. Defer Keychain access
    /// until an uncached search or a feature that actually uses the keys.
    static func migrateIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "developerOptionsEnabled") != nil {
            defaults.set(defaults.bool(forKey: "developerOptionsEnabled"), forKey: "t2e")
            defaults.removeObject(forKey: "developerOptionsEnabled")
        }
        if defaults.object(forKey: "com.iconchanger.currentKeyIndex") != nil {
            defaults.set(defaults.integer(forKey: "com.iconchanger.currentKeyIndex"), forKey: "t2ki")
            defaults.removeObject(forKey: "com.iconchanger.currentKeyIndex")
        }
    }
}
