//
//  AliasNameCore.swift
//  IconChanger
//

import Foundation

extension Notification.Name {
    static let aliasNamesDidChange = Notification.Name("IconChanger.aliasNamesDidChange")
}

struct AliasName: Identifiable {
    let id: UUID
    var appName: String
    var aliasName: String

    init(appName: String, aliasName: String) {
        self.id = UUID()
        self.appName = appName
        self.aliasName = aliasName
    }

    enum ValidationError: Error {
        case incomplete, duplicate
    }

    /// Validate one complete row without storing intermediate keystrokes.
    func validated(among rows: [AliasName]) throws -> AliasName {
        var result = self
        result.appName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        result.aliasName = aliasName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.appName.isEmpty, !result.aliasName.isEmpty else { throw ValidationError.incomplete }
        guard !rows.contains(where: { $0.id != id && $0.appName == result.appName }) else {
            throw ValidationError.duplicate
        }
        return result
    }

    static func getName(for raw: String) -> String? {
        return AliasNames.getAll().first(where: { $0.appName == raw })?.aliasName
    }

    static func key(for url: URL) -> String {
        url.pathExtension.lowercased() == "app"
            ? url.deletingPathExtension().lastPathComponent
            : url.lastPathComponent
    }

    static func getName(for url: URL) -> String? {
        let aliases = Dictionary(AliasNames.getAll().map { ($0.appName, $0.aliasName) },
                                 uniquingKeysWith: { _, last in last })
        return getName(for: url, aliases: aliases)
    }

    static func getName(
        for url: URL,
        aliases: [String: String],
        removedAliases: [String] = UserDefaults.standard.stringArray(forKey: "RemovedDefaultAliases") ?? []
    ) -> String? {
        // Older versions stripped suffixes from folder names as well as apps.
        let currentKey = key(for: url)
        let legacy = removedAliases.contains(currentKey) ? nil : aliases[url.deletingPathExtension().lastPathComponent]
        let value = aliases[currentKey] ?? legacy
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    static func setName(_ name: String, for raw: String) {
        var aliases = AliasNames.getAll()
        if let index = aliases.firstIndex(where: { $0.appName == raw }) {
            aliases[index].aliasName = name
        } else {
            aliases.append(AliasName(appName: raw, aliasName: name))
        }
        AliasNames.save(aliases)
    }

    static func setEmpty(for raw: String) {
        let aliases = AliasNames.getAll().filter { $0.appName != raw }
        AliasNames.save(aliases, removing: [raw])
    }
}

struct AliasNames {
    static func getAll(keepingIDsFrom previous: [AliasName] = [], defaults: UserDefaults = .standard) -> [AliasName] {
        guard let data = defaults.data(forKey: "AliasName"),
              let stored = try? JSONDecoder().decode([String: String].self, from: data) else { return [] }
        let existing = Dictionary(uniqueKeysWithValues: previous.map { ($0.appName, $0) })
        return stored.map { key, value in
            var row = existing[key] ?? AliasName(appName: key, aliasName: value)
            row.aliasName = value
            return row
        }
    }

    static func save(_ aliasNames: [AliasName], removing names: [String] = [], defaults: UserDefaults = .standard) {
        let aliases = Dictionary(aliasNames.map { ($0.appName, $0.aliasName) }, uniquingKeysWith: { _, last in last })
        guard let data = try? JSONEncoder().encode(aliases) else { return }

        // A renamed built-in alias must stay removed on relaunch. Re-adding it
        // from either editor (or import) clears the previous removal.
        let previous = Set(defaults.stringArray(forKey: "RemovedDefaultAliases") ?? [])
        let removed = previous.union(names).subtracting(aliases.keys)
        if previous != removed {
            defaults.set(removed.sorted(), forKey: "RemovedDefaultAliases")
        }
        defaults.set(data, forKey: "AliasName")
        NotificationCenter.default.post(name: .aliasNamesDidChange, object: nil)
    }
}
