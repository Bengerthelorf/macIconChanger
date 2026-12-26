import Foundation

enum IconAppearance: String, Codable, CaseIterable, Sendable {
    case light
    case dark

    var displayName: String {
        switch self {
        case .light:
            return NSLocalizedString("Light", comment: "Light icon appearance")
        case .dark:
            return NSLocalizedString("Dark", comment: "Dark icon appearance")
        }
    }

    var systemImage: String {
        switch self {
        case .light:
            return "sun.max"
        case .dark:
            return "moon"
        }
    }
}

struct AppearanceIconConfiguration: Codable, Identifiable, Equatable, Sendable {
    var id: String { appPath }

    let appPath: String
    var appName: String
    var lightIconFileName: String?
    var darkIconFileName: String?
    var lastAppliedAppearance: IconAppearance?
    var updatedAt: Date
    var appVersion: String?

    func fileName(for appearance: IconAppearance) -> String? {
        let candidate: String?
        switch appearance {
        case .light:
            candidate = lightIconFileName
        case .dark:
            candidate = darkIconFileName
        }
        return Self.validatedFileName(candidate)
    }

    mutating func setFileName(_ fileName: String?, for appearance: IconAppearance) {
        switch appearance {
        case .light:
            lightIconFileName = fileName
        case .dark:
            darkIconFileName = fileName
        }
    }

    var isComplete: Bool {
        fileName(for: .light) != nil && fileName(for: .dark) != nil
    }

    var isEmpty: Bool {
        fileName(for: .light) == nil && fileName(for: .dark) == nil
    }

    private static func validatedFileName(_ candidate: String?) -> String? {
        guard let candidate,
              candidate.utf8.count <= 40,
              candidate.hasSuffix(".png"),
              !candidate.contains("/"),
              !candidate.contains("\\") else {
            return nil
        }
        let uuidPart = String(candidate.dropLast(4))
        guard UUID(uuidString: uuidPart) != nil else { return nil }
        return candidate
    }
}

enum IconCacheSelectionTarget: Hashable, Sendable {
    case application(String)
    case appearance(String, IconAppearance)

    var appPath: String {
        switch self {
        case .application(let appPath), .appearance(let appPath, _):
            return appPath
        }
    }
}

enum IconAppearancePolicy {
    static func iconFileName(
        for appearance: IconAppearance,
        configuration: AppearanceIconConfiguration,
        switchingEnabled: Bool
    ) -> String? {
        guard switchingEnabled, configuration.isComplete else { return nil }
        guard configuration.lastAppliedAppearance != appearance else { return nil }
        return configuration.fileName(for: appearance)
    }

    static func toggling(
        _ target: IconCacheSelectionTarget,
        in selection: Set<IconCacheSelectionTarget>
    ) -> Set<IconCacheSelectionTarget> {
        var result = selection
        let appPath = target.appPath

        switch target {
        case .application:
            result.remove(.appearance(appPath, .light))
            result.remove(.appearance(appPath, .dark))
        case .appearance:
            result.remove(.application(appPath))
        }

        if result.contains(target) {
            result.remove(target)
        } else {
            result.insert(target)
        }
        return result
    }

    static func selectedApplicationPaths(
        in selection: Set<IconCacheSelectionTarget>
    ) -> Set<String> {
        Set(selection.compactMap { target in
            guard case .application(let appPath) = target else { return nil }
            return appPath
        })
    }

    /// Both slots can be deleted together, but an app can display only one icon.
    static func restoreTargets(
        for paths: [String],
        selection: Set<IconCacheSelectionTarget>,
        currentAppearance: IconAppearance
    ) -> [IconCacheSelectionTarget] {
        paths.compactMap { path in
            if selection.contains(.application(path)) { return .application(path) }
            if selection.contains(.appearance(path, currentAppearance)) {
                return .appearance(path, currentAppearance)
            }
            let other: IconAppearance = currentAppearance == .dark ? .light : .dark
            return selection.contains(.appearance(path, other)) ? .appearance(path, other) : nil
        }
    }

    static func restoreChoice(
        configuration: AppearanceIconConfiguration?,
        normalIconAvailable: Bool,
        switchingEnabled: Bool,
        currentAppearance: IconAppearance
    ) -> CachedIconRestoreChoice {
        if switchingEnabled,
           let configuration,
           configuration.isComplete,
           configuration.fileName(for: currentAppearance) != nil {
            return .appearance(currentAppearance)
        }
        return normalIconAvailable ? .normal : .none
    }

    static func shouldAcknowledgeAppUpdate(
        after choice: CachedIconRestoreChoice,
        hasCachedMetadata: Bool
    ) -> Bool {
        guard hasCachedMetadata else { return false }
        switch choice {
        case .appearance, .normal:
            return true
        case .none:
            return false
        }
    }
}

enum CachedIconRestoreChoice: Equatable, Sendable {
    case appearance(IconAppearance)
    case normal
    case none
}

enum RestoreDefaultErrorPolicy {
    /// A hint, not a write decision. Preserve the user's ability to try.
    static func isSystemApp(_ path: String) -> Bool {
        path.hasPrefix("/System/") && !path.hasPrefix("/System/Volumes/Data/") && path.hasSuffix(".app")
    }

    static func friendlyMessage(_ raw: String, appPath: String? = nil) -> String {
        // Helper diagnostics include file names, which can themselves contain words
        // such as "read-only" or "permission denied".
        let detail = appPath.map { raw.replacingOccurrences(of: $0, with: "") } ?? raw
        let lowered = detail.lowercased()
        if lowered.contains("image_path does not exist or is not a file") {
            return NSLocalizedString("The helper couldn’t read the prepared icon. Your original image may still be available. Try again and check whether a security tool blocked access.", comment: "Prepared image unavailable to helper")
        }
        let readOnly = ["read-only", "read only", "erofs"].contains(where: lowered.contains)
        let storageFailure = lowered.contains("resource fork")
        let denied = [
            "permission denied", "have permission", "have read permissions", "have write permissions",
            "operation not permitted", "eperm", "eacces", "没有权限", "无权限", "沒有權限"
        ].contains(where: lowered.contains)
        // System/Volumes/Data also contains normal, writable user apps.
        if let path = appPath, isSystemApp(path),
           denied || readOnly || storageFailure || lowered.contains("outside an approved application directory") {
            return NSLocalizedString("macOS may restrict changes to this system app. If helper setup is ready, this app may not support custom icons on your macOS version.", comment: "System app modification restriction")
        }
        if readOnly {
            return NSLocalizedString("This app or folder is on a read-only disk or is protected by macOS. Choose a writable target for custom icons.", comment: "Read-only icon target")
        }
        if storageFailure {
            return NSLocalizedString("macOS could not store the custom icon. Check access to the app or folder, use a valid image, and make sure the disk supports custom icons.", comment: "Custom icon storage failure")
        }
        if denied {
            return NSLocalizedString(
                "IconChanger could not modify this app or folder. Check App Management access in System Settings and the helper status in IconChanger Settings, then try again.",
                comment: "Permission error explanation"
            )
        }
        return raw
    }
}
