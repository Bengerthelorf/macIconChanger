import Foundation
import os

struct SettingDef {
    let key: String
    let type: ValueType
    let flags: Flags

    enum ValueType {
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
    }

    struct Flags: OptionSet {
        let rawValue: Int
        static let exported = Flags(rawValue: 1 << 0)
        static let secured  = Flags(rawValue: 1 << 1)
        static let tier2    = Flags(rawValue: 1 << 2)
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults: UserDefaults

    private let keyManager: APIKeyManager

    init(defaults: UserDefaults = .standard, keyManager: APIKeyManager = .shared) {
        self.defaults = defaults
        self.keyManager = keyManager
    }
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "IconChanger", category: "Settings")

    static let definitions: [SettingDef] = [
        // API
        .init(key: "apiRetryCount",     type: .int(0),          flags: .exported),
        .init(key: "apiTimeoutSeconds", type: .double(15.0),    flags: .exported),
        .init(key: "apiMonthlyLimit",   type: .int(50),         flags: .exported),
        .init(key: "cacheAPIResults",   type: .bool(true),      flags: .exported),
        .init(key: "extendedSearch",    type: .bool(false),     flags: .exported),
        .init(
            key: IconFetchInteractionPolicy.automaticallyLoadIconsKey,
            type: .bool(IconFetchInteractionPolicy.defaultAutomaticallyLoadIcons),
            flags: .exported
        ),

        // Display
        .init(key: "appAppearance",       type: .string("system"), flags: .exported),
        .init(key: IconGridLayout.sizeKey, type: .int(IconGridLayout.defaultSize), flags: .exported),
        .init(key: "showCustomIconBadge", type: .bool(true),       flags: .exported),
        .init(key: "dockPreviewMode",     type: .string("dockOnly"), flags: .exported),
        .init(key: "dockPreviewWallpaper", type: .bool(true),      flags: .exported),
        .init(key: DockPreviewPolicy.followsSystemKey, type: .bool(true), flags: .exported),
        .init(key: DockPreviewPolicy.tintKey, type: .double(DockPreviewPolicy.defaultTint), flags: .exported),
        .init(key: "wallpaperBleed",      type: .double(60),      flags: .exported),
        .init(key: DockPreviewPolicy.imageBlurKey, type: .double(0), flags: .exported),
        // Preserve the old mask radius when round-tripping backups for earlier releases.
        .init(key: "wallpaperBlur",       type: .double(28),      flags: .exported),

        // Background service
        .init(key: "runInBackground", type: .bool(false), flags: .exported),
        .init(key: "showInDock", type: .bool(true), flags: .exported),
        .init(key: "showInMenuBar", type: .bool(true), flags: .exported),
        .init(key: "launchBehavior", type: .int(0), flags: .exported),
        .init(key: "enableScheduledRestore", type: .bool(false), flags: .exported),
        .init(key: "scheduledRestoreInterval", type: .int(24), flags: .exported),
        .init(key: "customScheduledRestoreInterval", type: .int(36), flags: .exported),
        .init(key: "useCustomScheduledRestoreInterval", type: .bool(false), flags: .exported),
        .init(key: "enableAutoRestoreOnUpdate", type: .bool(false), flags: .exported),
        .init(key: "autoRestoreCheckInterval", type: .int(15), flags: .exported),
        .init(key: "enableAppearanceIconSwitching", type: .bool(false), flags: .exported),

        // Application
        .init(key: "appLanguage", type: .string("system"), flags: .exported),

        // Updates
        .init(key: "enablePreRelease", type: .bool(false), flags: .exported),

        // Secured (Keychain)
        .init(key: "apiKey", type: .string(""), flags: [.exported, .secured]),

        // Tier 2
        .init(key: "t2e",    type: .bool(false), flags: [.exported, .tier2]),
        .init(key: "t2k",    type: .string(""),  flags: [.exported, .secured, .tier2]),
        .init(key: "t2ki",   type: .int(0),      flags: .tier2),

        // Developer diagnostics
        .init(key: DiagnosticsSettings.enabled, type: .bool(false), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordReplace, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordRestore, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordRemove, type: .bool(true), flags: [.exported, .tier2]),
        .init(
            key: DiagnosticsSettings.recordAppearance, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordSetup, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordPermission, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordBackground, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordDiscovery, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordCache, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordNetwork, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordSteps, type: .bool(true), flags: [.exported, .tier2]),
        .init(
            key: DiagnosticsSettings.recordPerformance, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordFailures, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.recordSkipped, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.includeAppNames, type: .bool(true), flags: [.exported, .tier2]),
        .init(key: DiagnosticsSettings.includeAppPaths, type: .bool(true), flags: [.exported, .tier2]),
        .init(
            key: DiagnosticsSettings.includeIconDetails, type: .bool(false), flags: [.exported, .tier2]),
        .init(
            key: DiagnosticsSettings.includeIconPaths, type: .bool(false), flags: [.exported, .tier2]),
        .init(
            key: DiagnosticsSettings.includeErrorMessages, type: .bool(true), flags: [.exported, .tier2]),
        .init(
            key: DiagnosticsSettings.includeProcessOutput, type: .bool(false), flags: [.exported, .tier2]),
        .init(
            key: DiagnosticsSettings.includeSystemInfo, type: .bool(true), flags: [.exported, .tier2]),
    ]

    // MARK: - Read / Write

    private func value(for def: SettingDef) -> Any {
        precondition(!def.flags.contains(.secured))
        switch def.type {
        case .bool(let d):   return defaults.object(forKey: def.key) as? Bool ?? d
        case .int(let d):    return defaults.object(forKey: def.key) as? Int ?? d
        case .double(let d): return defaults.object(forKey: def.key) as? Double ?? d
        case .string(let d): return defaults.object(forKey: def.key) as? String ?? d
        }
    }

    // MARK: - Export / Import

    func exportSettings(
        tier2Enabled: Bool = false,
        includeSensitive: Bool = false
    ) throws -> [String: ConfigurationValue] {
        var result: [String: ConfigurationValue] = [:]
        // Both sensitive fields must describe the same snapshot, even if the
        // user edits a key while an encrypted export is being prepared.
        let credentials = includeSensitive ? try keyManager.load() : nil
        for def in Self.definitions {
            guard def.flags.contains(.exported) else { continue }
            if def.flags.contains(.tier2) && !tier2Enabled { continue }
            if def.flags.contains(.secured) && !includeSensitive { continue }
            if def.flags.contains(.secured) {
                guard let keys = credentials else { continue }
                if def.key == "apiKey" { result[def.key] = .string(keys.primary) }
                if def.key == "t2k" {
                    let data = try JSONEncoder().encode(keys.additional)
                    result[def.key] = .string(String(decoding: data, as: UTF8.self))
                }
            } else if let value = ConfigurationValue(value: value(for: def)) {
                result[def.key] = value
            }
        }
        return result
    }

    func importSettings(
        _ dict: [String: ConfigurationValue],
        includeSensitive: Bool = false
    ) throws -> Int {
        var imported = 0
        // Commit both encrypted archive fields in one update. Missing fields
        // (for example a backup made with Developer Mode off) are preserved.
        if includeSensitive {
            var primary: String?
            var additional: [String]?
            if case .string(let value) = dict["apiKey"] { primary = value }
            if case .string(let value) = dict["t2k"] ?? dict["apiExtraKeys"] {
                additional = try APIKeys.decodeAdditional(Data(value.utf8))
            }
            if primary != nil || additional != nil {
                try keyManager.update(primary: primary, additional: additional)
                imported += (primary == nil ? 0 : 1) + (additional == nil ? 0 : 1)
            }
        }
        for def in Self.definitions {
            guard def.flags.contains(.exported) else { continue }
            guard !def.flags.contains(.secured) else { continue }
            guard let val = dict[def.key] else { continue }
            guard let value = importedValue(val, for: def) else { continue }
            defaults.set(value, forKey: def.key)
            imported += 1
        }
        objectWillChange.send()
        return imported
    }

    // MARK: - Migration helpers

    static func definition(forLegacyKey key: String) -> SettingDef? {
        let map: [String: String] = [
            "developerOptionsEnabled": "t2e",
            "apiExtraKeys": "t2k",
            "com.iconchanger.currentKeyIndex": "t2ki",
        ]
        let resolved = map[key] ?? key
        return definitions.first { $0.key == resolved }
    }

    private func importedValue(_ value: ConfigurationValue, for def: SettingDef) -> Any? {
        switch (def.type, value) {
        case (.int, .int(let size)) where def.key == IconGridLayout.sizeKey:
            return Int(IconGridLayout.size(for: size))
        case (.double, .int(let number)) where def.key == DockPreviewPolicy.tintKey:
            return DockPreviewPolicy.bounded(Double(number), to: DockPreviewPolicy.tintRange)
        case (.double, .double(let number)) where def.key == DockPreviewPolicy.tintKey:
            return DockPreviewPolicy.bounded(number, to: DockPreviewPolicy.tintRange)
        case (.double, .int(let number)):
            // JSON encodes whole-valued slider settings such as 60.0 as 60.
            return Double(number)
        case (.bool, .bool), (.int, .int), (.double, .double), (.string, .string):
            return value.value
        default:
            return nil
        }
    }
}
