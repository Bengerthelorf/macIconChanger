//
//  IconManager.swift
//  IconChanger
//

import SwiftUI
import SwiftyJSON
import LaunchPadManagerDBHelper
import os
import CommonCrypto

enum SetupStatus {
    case completed
    case helperFilesMissing(missingFiles: [String])
    case helperFilesOutdated
    case sudoersPermissionMissing
    case legacySudoersPermissionPresent
    case unknownError(String)
}

class IconManager: ObservableObject {
    static let shared = IconManager()
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "IconChanger", category: "IconManager")
    private let diagnostics = DiagnosticsLogger.shared
    
    @Published var icons = [(String, String)]()
    @Published var apps: [AppItem] = []
    @Published private(set) var isRefreshing = false
    @Published var needsSetupCheck: Bool = false
    @Published var iconRefreshTrigger = UUID()
    @Published var isRestoring: Bool = false
    @Published var restoreProgress: (current: Int, total: Int) = (0, 0)
    @Published var restoringAppName: String = ""

    private var refreshTask: Task<Void, Never>?
    private var lastScanFinished: ContinuousClock.Instant?

    var helperDirectoryURL: URL {
        URL(fileURLWithPath: "/usr/local/lib/iconchanger", isDirectory: true)
    }

    var helperScriptURL: URL {
        helperDirectoryURL.appendingPathComponent("helper.sh")
    }
    
    var fileiconURL: URL {
        helperDirectoryURL.appendingPathComponent("fileicon")
    }

    private var legacyHelperScriptPath: String {
        LegacySudoersPolicy.legacyHelperPath(
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path
        )
    }
    
    private static let auditDateFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        return f
    }()

    private static let auditLogURL: URL = {
        AppPaths.applicationSupportRoot.appendingPathComponent("audit.log")
    }()

    private func auditLog(operation: String, appName: String, appPath: String, detail: String = "") {
        let timestamp = Self.auditDateFormatter.string(from: Date())
        let user = NSUserName()
        let entry = "[\(timestamp)] user=\(user) op=\(operation) app=\"\(appName)\" path=\"\(appPath)\"\(detail.isEmpty ? "" : " \(detail)")\n"
        logger.log("AUDIT: \(entry.trimmingCharacters(in: .newlines))")
        if let data = entry.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: Self.auditLogURL.path) {
                if let handle = try? FileHandle(forWritingTo: Self.auditLogURL) {
                    handle.seekToEndOfFile()
                    handle.write(data)
                    handle.closeFile()
                }
            } else {
                try? data.write(to: Self.auditLogURL)
            }
        }
    }

    @objc func refresh() {
        Task { @MainActor in scheduleRefresh() }
    }

    @MainActor
    func refreshOnAppearance() {
        if AppDiscoveryPolicy.shouldRefreshOnAppearance(inProgress: isRefreshing, lastFinished: lastScanFinished) {
            scheduleRefresh()
        }
    }

    @MainActor
    private func scheduleRefresh() {
        let replacingActiveScan = refreshTask != nil
        refreshTask?.cancel()
        isRefreshing = true
        let grantedRoots = FolderPermission.shared.permissions.map(\.bookmarkedURL)
        refreshTask = Task.detached(priority: .userInitiated) { [self] in
            // Only coalesce repeated requests. Launch and individual refreshes start immediately.
            if replacingActiveScan { try? await Task.sleep(nanoseconds: 150_000_000) }
            guard !Task.isCancelled else { return }
            let sortedApps = loadAppItems(grantedRoots: grantedRoots)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                apps = sortedApps
                refreshTask = nil
                lastScanFinished = .now
                isRefreshing = false
            }
        }
    }
    
    private func loadAppItems(grantedRoots: [URL]) -> [AppItem] {
        if UIReviewMode.isEnabled {
            var paths = ["/System/Applications/Notes.app", "/System/Applications/Mail.app", "/System/Applications/Calendar.app",
                         "/System/Applications/Messages.app", "/Applications/Safari.app", "/Applications/Arc.app",
                         "/Applications/ChatGPT.app", "/Applications/Zotero.app"]
            // Opt in to a full row of local Dock icons when checking overflow.
            // Ordinary UI reviews keep their small, deterministic list.
            if ProcessInfo.processInfo.environment["ICONCHANGER_UI_REVIEW_DOCK"] == "1" {
                paths += DockLayout.load().allPaths.filter {
                    $0.hasPrefix("/Applications/") || $0.hasPrefix("/System/Applications/")
                }
            }
            let urls = paths.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
            return AppDiscoveryPolicy.uniqueByPath(urls, path: { $0.path })
                .compactMap { url in
                    guard let discovery = AppDiscoveryPolicy.application(at: url) else { return nil }
                    return AppItem(
                        name: url.deletingPathExtension().lastPathComponent,
                        url: url,
                        originalAppInfo: nil,
                        discovery: discovery
                    )
                }
                .sorted { $0.name < $1.name }
        }
        guard !Task.isCancelled else { return [] }
        let diagnosticsContext = DiagnosticsContext(
            operation: .discovery,
            source: .system
        )
        let timer = DiagnosticsTimer()
        diagnostics.log(
            .operation,
            phase: "app_discovery.start",
            context: diagnosticsContext,
            details: [
                "folder_permission_count": String(grantedRoots.count)
            ]
        )
        var launchpadApps: [AppItem] = []
        var launchpadCount = 0

        do {
            let helper = try LaunchPadManagerDBHelper()
            let dbApps = try helper.getAllAppInfos()
            launchpadCount = dbApps.count
            launchpadApps = dbApps.compactMap { entry in
                guard !Task.isCancelled, let discovery = AppDiscoveryPolicy.application(at: entry.url) else { return nil }
                return AppItem(name: entry.name, url: entry.url, originalAppInfo: entry, discovery: discovery)
            }
            diagnostics.log(
                .step,
                phase: "app_discovery.launchpad_loaded",
                context: diagnosticsContext,
                details: ["count": String(launchpadCount), "valid_count": String(launchpadApps.count)]
            )
        } catch {
            logger.error("Error fetching LaunchPad apps: \(error.localizedDescription)")
            diagnostics.log(
                .failure,
                phase: "app_discovery.launchpad_failed",
                context: diagnosticsContext,
                details: DiagnosticsLogger.errorDetails(error)
            )
        }
        
        guard !Task.isCancelled else { return [] }
        let localApps = scanLocalApps(grantedRoots: grantedRoots, diagnosticsContext: diagnosticsContext)
        guard !Task.isCancelled else { return [] }

        let result = AppDiscoveryPolicy.uniqueByPath(launchpadApps + localApps, path: \.comparisonPath)
            .sorted {
                let byName = $0.name.localizedStandardCompare($1.name)
                return byName == .orderedSame ? $0.id < $1.id : byName == .orderedAscending
            }
        diagnostics.log(
            .operation,
            phase: "app_discovery.completed",
            context: diagnosticsContext,
            durationMilliseconds: timer.elapsedMilliseconds,
            details: [
                "launchpad_count": String(launchpadCount),
                "folder_scan_count": String(localApps.count),
                "combined_count": String(result.count),
            ]
        )
        return result
    }
    
    private func scanLocalApps(grantedRoots: [URL], diagnosticsContext: DiagnosticsContext) -> [AppItem] {
        let standardRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
        ].filter { FileManager.default.isReadableFile(atPath: $0.path) }
        let roots = grantedRoots + standardRoots
        let discovered = AppDiscoveryPolicy.scan(roots: roots) { [diagnostics] url, error in
            diagnostics.log(
                .failure,
                phase: "app_discovery.folder_enumerator_failed",
                context: DiagnosticsContext(
                    operation: .discovery,
                    operationID: diagnosticsContext.operationID,
                    source: diagnosticsContext.source,
                    appName: url.lastPathComponent,
                    appPath: url.path
                ),
                details: DiagnosticsLogger.errorDetails(error)
            )
        }
        diagnostics.log(
            .step,
            phase: "app_discovery.folder_scan_completed",
            context: diagnosticsContext,
            details: ["folder_count": String(roots.count), "app_count": String(discovered.count)]
        )
        return discovered.map { app in
            AppItem(
                name: app.url.deletingPathExtension().lastPathComponent,
                url: app.url,
                originalAppInfo: nil,
                discovery: app
            )
        }
    }
    
    func ensureHelperFilesCopied() throws {
        try UIReviewMode.requireLiveApplication()
        let diagnosticsContext = DiagnosticsContext(operation: .setup)
        let timer = DiagnosticsTimer()
        diagnostics.log(
            .operation,
            phase: "helper_install_check.start",
            context: diagnosticsContext
        )
        guard let fileiconBundlePath = Bundle.main.path(forResource: "fileicon", ofType: nil) else {
            logger.error("Cannot find 'fileicon' in bundle.")
            diagnostics.log(
                .failure,
                phase: "helper_install_check.bundled_fileicon_missing",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds
            )
            throw HelperInstallationError.missingResources
        }
        guard let helperBundlePath = Bundle.main.path(forResource: "helper", ofType: "sh") else {
            logger.error("Cannot find 'helper.sh' in bundle.")
            diagnostics.log(
                .failure,
                phase: "helper_install_check.bundled_helper_missing",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds
            )
            throw HelperInstallationError.missingResources
        }

        let helperDir   = helperDirectoryURL.path
        let fileiconDst = fileiconURL.path
        let helperDst   = helperScriptURL.path

        if verifyHelperIntegrity() {
            logger.debug("Helper files are up to date, skipping install.")
            diagnostics.log(
                .skipped,
                phase: "helper_install_check.already_current",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds
            )
            return
        }

        let esc = { (s: String) -> String in s.shellEscaped }
        let commands = [
            "mkdir -p '\(esc(helperDir))'",
            "cp '\(esc(fileiconBundlePath))' '\(esc(fileiconDst))'",
            "cp '\(esc(helperBundlePath))' '\(esc(helperDst))'",
            "chown root:wheel '\(esc(helperDir))' '\(esc(fileiconDst))' '\(esc(helperDst))'",
            "chmod 755 '\(esc(helperDir))' '\(esc(fileiconDst))' '\(esc(helperDst))'"
        ].joined(separator: " && ")

        let escaped = commands
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript = "do shell script \"\(escaped)\" with administrator privileges"

        logger.log("Installing helper files to \(helperDir) via osascript...")

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", appleScript]
        task.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        task.standardError = errPipe

        do {
            try task.run()
        } catch {
            logger.error("Failed to launch osascript for helper install: \(error.localizedDescription)")
            diagnostics.log(
                .failure,
                phase: "helper_install.launch_failed",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw HelperInstallationError.failed
        }

        let errorData = errPipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            let errMsg = String(decoding: errorData, as: UTF8.self)
            logger.error("Helper file install failed (status \(task.terminationStatus)): \(errMsg)")
            diagnostics.log(
                .failure,
                phase: "helper_install.failed",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: [
                    "exit_status": String(task.terminationStatus),
                    "process_stderr": errMsg,
                ]
            )
            throw HelperInstallationError.failure(stderr: errMsg)
        } else {
            logger.log("Helper files installed successfully at \(helperDir).")
            cleanupLegacyHelperFiles()
            diagnostics.log(
                .operation,
                phase: "helper_install.completed",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds
            )
        }
    }

    private func cleanupLegacyHelperFiles() {
        let fm = FileManager.default
        let legacyDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".iconchanger", isDirectory: true)
        let legacyFiles = ["helper.sh", "fileicon"]
        for file in legacyFiles {
            let path = legacyDir.appendingPathComponent(file).path
            if fm.fileExists(atPath: path) {
                try? fm.removeItem(atPath: path)
                logger.log("Removed legacy helper file: \(path)")
            }
        }
    }

    private func sha256(of path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { buffer in
            _ = CC_SHA256(buffer.baseAddress, CC_LONG(data.count), &hash)
        }
        return hash.map { String(format: "%02x", $0) }.joined()
    }

    private func verifyHelperIntegrity() -> Bool {
        guard let bundledFileicon = Bundle.main.path(forResource: "fileicon", ofType: nil),
              let bundledHelper = Bundle.main.path(forResource: "helper", ofType: "sh") else {
            logger.error("Cannot find bundled helper files for integrity check.")
            return false
        }

        let installedFileicon = fileiconURL.path
        let installedHelper = helperScriptURL.path

        guard let bundledFileiconHash = sha256(of: bundledFileicon),
              let installedFileiconHash = sha256(of: installedFileicon),
              let bundledHelperHash = sha256(of: bundledHelper),
              let installedHelperHash = sha256(of: installedHelper) else {
            logger.error("Failed to compute hash for helper file integrity check.")
            return false
        }

        if bundledFileiconHash != installedFileiconHash {
            logger.error("SECURITY: Installed fileicon hash mismatch! Expected \(bundledFileiconHash), got \(installedFileiconHash)")
            return false
        }
        if bundledHelperHash != installedHelperHash {
            logger.error("SECURITY: Installed helper.sh hash mismatch! Expected \(bundledHelperHash), got \(installedHelperHash)")
            return false
        }

        logger.debug("Helper file integrity verified.")
        return true
    }

    enum ImageSaveError: Error, LocalizedError {
        case cgImageConversionFailed
        case pngEncodingFailed

        var errorDescription: String? {
            switch self {
            case .cgImageConversionFailed: return "Failed to convert NSImage to CGImage."
            case .pngEncodingFailed: return "Failed to encode image as PNG."
            }
        }
    }

    @discardableResult
    static func saveImage(_ image: NSImage, atUrl url: URL) -> Error? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return ImageSaveError.cgImageConversionFailed
        }
        let newRep = NSBitmapImageRep(cgImage: cgImage)
        newRep.size = image.size
        guard let pngData = newRep.representation(using: .png, properties: [:]) else {
            return ImageSaveError.pngEncodingFailed
        }
        do {
            try pngData.write(to: url)
            return nil
        } catch {
            return error
        }
    }

    private func ensureSetupCompleted(allowRepair: Bool = true) throws {
        if UIReviewMode.isEnabled { return }
        if allowRepair {
            try ensureHelperFilesCopied()
        }

        let status = checkSetupStatus()
        if case .completed = status {
            return
        }
        if case .sudoersPermissionMissing = status, allowRepair {
            diagnostics.log(
                .step,
                phase: "setup_check.manual_authorization_available",
                context: DiagnosticsContext(operation: .permission),
                details: ["background_automation": "paused"]
            )
            return
        }
        do {
            logger.error("Setup incomplete: \(String(describing: status))")
            let errorDescription: String
            switch status {
            case .helperFilesMissing(let missingFiles):
                errorDescription = "Required helper files are missing: \(missingFiles.joined(separator: ", ")). Please check setup."
            case .helperFilesOutdated:
                errorDescription = "Installed helper files are outdated or failed integrity verification. Please repair setup."
            case .sudoersPermissionMissing:
                errorDescription = "Background automation is paused until permanent helper permission is repaired."
            case .legacySudoersPermissionPresent:
                errorDescription = "A legacy user-writable sudoers rule must be removed before changing icons. Please repair permissions."
            default:
                errorDescription = "An unknown setup error occurred. Please check setup."
            }
            throw NSError(domain: "IconManager", code: 11, userInfo: [NSLocalizedDescriptionKey: errorDescription])
        }
    }

    private func ensureSetupCompleted(for app: AppItem, allowRepair: Bool = true) throws {
        guard app.url.pathExtension.lowercased() == "app" else { return }
        try ensureSetupCompleted(allowRepair: allowRepair)
    }

    private func applyIcon(
        _ image: NSImage,
        to app: AppItem,
        diagnosticsContext: DiagnosticsContext
    ) throws {
        let tempDir = FileManager.default.temporaryDirectory
        let imageURL = tempDir.appendingPathComponent("icon_\(UUID().uuidString).png")
        let encodeTimer = DiagnosticsTimer()

        diagnostics.log(
            .step,
            phase: "image_encode.start",
            context: diagnosticsContext
        )
        if let saveError = Self.saveImage(image, atUrl: imageURL) {
            diagnostics.log(
                .failure,
                phase: "image_encode.failed",
                context: diagnosticsContext,
                durationMilliseconds: encodeTimer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(saveError)
            )
            throw saveError
        }
        diagnostics.log(
            .performance,
            phase: "image_encode.finish",
            context: diagnosticsContext,
            durationMilliseconds: encodeTimer.elapsedMilliseconds
        )
        defer { try? FileManager.default.removeItem(at: imageURL) }

        try runHelperTool(
            appPath: app.url.universalPath(),
            imagePath: imageURL.path,
            diagnosticsContext: diagnosticsContext
        )
    }

    func captureUndoSnapshot(for app: AppItem) -> IconUndoSnapshot {
        let image = NSWorkspace.shared.icon(forFile: app.url.path).copy() as! NSImage
        let width = max(image.representations.map(\.pixelsWide).max() ?? 0, Int(image.size.width), 1)
        let height = max(image.representations.map(\.pixelsHigh).max() ?? 0, Int(image.size.height), 1)
        image.size = NSSize(width: width, height: height)
        return IconUndoSnapshot(
            image: image,
            hadCustomIcon: hasCustomIcon(app: app),
            cache: IconCacheManager.shared.getIconCache(for: app.id)
        )
    }

    func restoreUndoSnapshot(_ snapshot: IconUndoSnapshot, app: AppItem) throws {
        try ensureSetupCompleted(for: app)
        let context = DiagnosticsContext(operation: .replace, appName: app.name, appPath: app.id)
        if snapshot.hadCustomIcon {
            try applyIcon(snapshot.image, to: app, diagnosticsContext: context)
        } else {
            try runHelperRemove(appPath: app.id, diagnosticsContext: context)
        }
        try IconCacheManager.shared.restoreRecord(snapshot.cache, for: app.id)
        auditLog(operation: "undo_icon", appName: app.name, appPath: app.id)
        Task { @MainActor in
            AppIconCache.shared.remove(for: app.url)
            self.iconRefreshTrigger = UUID()
        }
    }

    func removeIcon(from app: AppItem) throws {
        let appPath = app.url.universalPath()
        let context = DiagnosticsContext(
            operation: .remove,
            appName: app.name,
            appPath: appPath
        )
        let timer = DiagnosticsTimer()
        logger.log("removeIcon called for app: \(app.name) at \(appPath)")
        diagnostics.log(.operation, phase: "remove.start", context: context)

        do {
            diagnostics.log(.step, phase: "setup_check.start", context: context)
            try ensureSetupCompleted(for: app)
            diagnostics.log(.step, phase: "setup_check.finish", context: context)
            try runHelperRemove(appPath: appPath, diagnosticsContext: context)

            IconCacheManager.shared.removeCachedIcon(for: appPath)
            AppearanceIconStore.shared.removeConfiguration(for: appPath)

            Task { @MainActor in
                AppIconCache.shared.remove(for: app.url)
                self.iconRefreshTrigger = UUID()
            }

            auditLog(operation: "remove_icon", appName: app.name, appPath: appPath)
            diagnostics.log(
                .operation,
                phase: "remove.completed",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds
            )
            logger.log("Icon restored to default for \(app.name)")
        } catch {
            diagnostics.log(
                .failure,
                phase: "remove.failed",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }
    }

    func setImage(
        _ image: NSImage,
        app: AppItem,
        source: IconApplicationSource = .local
    ) throws {
        let appPath = app.url.universalPath()
        let sourceName: String
        switch source {
        case .local: sourceName = "local"
        case .remote: sourceName = "remote"
        case .favorite: sourceName = "favorite"
        case .history: sourceName = "history"
        }
        let context = DiagnosticsContext(
            operation: .replace,
            appName: app.name,
            appPath: appPath,
            iconKind: sourceName
        )
        let timer = DiagnosticsTimer()
        logger.log("setImage called for app: \(app.name)")
        diagnostics.log(.operation, phase: "replace.start", context: context)

        do {
            diagnostics.log(.step, phase: "setup_check.start", context: context)
            try ensureSetupCompleted(for: app)
            diagnostics.log(.step, phase: "setup_check.finish", context: context)
            let cache = IconCacheManager.shared
            // The cache candidate is already a full-resolution PNG. Keep it
            // alive through helper verification and reuse it for history.
            let applied = try IconApplicationTransaction.perform(
                prepare: { try cache.prepareIcon(image: image, for: appPath, appName: app.name) },
                apply: { prepared in
                    try self.runHelperTool(appPath: appPath, imagePath: prepared.url.path, diagnosticsContext: context)
                },
                commit: { try cache.commitPreparedIcon($0) },
                discard: { cache.discardPreparedIcon($0) }
            )

            auditLog(operation: "set_icon", appName: app.name, appPath: appPath)

            if IconApplicationPolicy.shouldRecordHistory(source: source) {
                diagnostics.log(.step, phase: "history_write.start", context: context)
                do {
                    try IconHistoryManager.shared.addEntry(copying: applied.url, for: appPath, appName: app.name)
                    diagnostics.log(.step, phase: "history_write.finish", context: context)
                } catch {
                    // The icon has already changed. Do not report the write as a failure.
                    diagnostics.log(.failure, phase: "history_write.failed", context: context,
                                    details: DiagnosticsLogger.errorDetails(error))
                }
            }

            Task { @MainActor in
                AppIconCache.shared.remove(for: app.url)
                self.iconRefreshTrigger = UUID()
            }
            diagnostics.log(
                .operation,
                phase: "replace.completed",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds
            )
        } catch {
            diagnostics.log(
                .failure,
                phase: "replace.failed",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }
    }

    func setIconWithoutCaching(
        _ image: NSImage,
        app: AppItem,
        allowRepair: Bool = true,
        diagnosticsOperation: DiagnosticsOperation = .restore,
        diagnosticsSource: DiagnosticsSource = .manual,
        diagnosticsIconKind: String? = nil,
        diagnosticsIconPath: String? = nil,
        diagnosticsBatchID: UUID? = nil
    ) async throws {
        let context = DiagnosticsContext(
            operation: diagnosticsOperation,
            batchID: diagnosticsBatchID,
            source: diagnosticsSource,
            appName: app.name,
            appPath: app.url.universalPath(),
            iconKind: diagnosticsIconKind,
            iconPath: diagnosticsIconPath
        )
        let timer = DiagnosticsTimer()
        logger.log("setIconWithoutCaching called for app: \(app.name)")
        diagnostics.log(
            .operation,
            phase: "\(diagnosticsOperation.rawValue).start",
            context: context
        )

        do {
            diagnostics.log(.step, phase: "setup_check.start", context: context)
            try ensureSetupCompleted(for: app, allowRepair: allowRepair)
            diagnostics.log(.step, phase: "setup_check.finish", context: context)
            try applyIcon(image, to: app, diagnosticsContext: context)

            await MainActor.run {
                AppIconCache.shared.remove(for: app.url)
                self.iconRefreshTrigger = UUID()
            }

            let auditOperation = diagnosticsOperation == .appearance
                ? "appearance_switch"
                : "restore_icon"
            auditLog(
                operation: auditOperation,
                appName: app.name,
                appPath: app.url.universalPath(),
                detail: diagnosticsIconKind.map { "icon_kind=\($0)" } ?? ""
            )
            diagnostics.log(
                .operation,
                phase: "\(diagnosticsOperation.rawValue).completed",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds
            )
        } catch {
            diagnostics.log(
                .failure,
                phase: "\(diagnosticsOperation.rawValue).failed",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }
    }

    struct RestoreResult {
        var restored: Int = 0
        var skippedNotInstalled: Int = 0
        var skippedNoEligibleIcon: Int = 0
        var failed: [(String, Error)] = []

        var summary: String {
            var lines = [String(format: NSLocalizedString("%lld icons restored.", comment: ""), restored)]
            if skippedNotInstalled > 0 {
                lines.append(String(format: NSLocalizedString("%lld skipped (app not installed).", comment: ""), skippedNotInstalled))
            }
            if skippedNoEligibleIcon > 0 {
                lines.append(String(format: NSLocalizedString("%lld skipped (no applicable icon).", comment: ""), skippedNoEligibleIcon))
            }
            if !failed.isEmpty {
                lines.append(String(format: NSLocalizedString("%lld failed.", comment: ""), failed.count))
            }
            return lines.joined(separator: "\n")
        }

        var details: String {
            let errors = failed.prefix(5).map { "\($0.0): \($0.1.localizedDescription)" }
            return errors.isEmpty ? summary : summary + "\n\n" + errors.joined(separator: "\n")
        }
    }

    @discardableResult
    func restoreCachedIcon(
        for app: AppItem,
        allowRepair: Bool = true,
        refreshDock: Bool = true,
        source: DiagnosticsSource = .manual
    ) async throws -> Bool {
        let context = DiagnosticsContext(
            operation: .restore,
            source: source,
            appName: app.name,
            appPath: app.url.universalPath()
        )
        let timer = DiagnosticsTimer()
        diagnostics.log(.operation, phase: "restore.start", context: context)

        do {
            diagnostics.log(.step, phase: "setup_check.start", context: context)
            try ensureSetupCompleted(for: app, allowRepair: allowRepair)
            diagnostics.log(.step, phase: "setup_check.finish", context: context)
            guard
                let restoredContext = try applyBestCachedIcon(
                    for: app,
                    diagnosticsContext: context
                )
            else {
                diagnostics.log(
                    .skipped,
                    phase: "restore.no_eligible_icon",
                    context: context,
                    durationMilliseconds: timer.elapsedMilliseconds
                )
                return false
            }
            if refreshDock {
                _ = await DockRefreshService.refreshTwice(
                    diagnosticsContext: restoredContext
                )
            }
            auditLog(
                operation: "restore_icon",
                appName: app.name,
                appPath: app.url.universalPath(),
                detail: restoredContext.iconKind.map { "icon_kind=\($0)" } ?? ""
            )
            diagnostics.log(
                .operation,
                phase: "restore.completed",
                context: restoredContext,
                durationMilliseconds: timer.elapsedMilliseconds
            )
            return true
        } catch {
            diagnostics.log(
                .failure,
                phase: "restore.failed",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }
    }

    func restoreAllCachedIcons(
        allowRepair: Bool = true,
        source: DiagnosticsSource = .manual
    ) async throws -> RestoreResult {
        let batchID = UUID()
        let batchContext = DiagnosticsContext(
            operation: .restore,
            batchID: batchID,
            source: source
        )
        let batchTimer = DiagnosticsTimer()
        logger.log("Starting restoreAllCachedIcons...")
        diagnostics.log(.operation, phase: "restore_batch.start", context: batchContext)

        do {
            diagnostics.log(.step, phase: "setup_check.start", context: batchContext)
            try ensureSetupCompleted(allowRepair: allowRepair)
            diagnostics.log(.step, phase: "setup_check.finish", context: batchContext)
        } catch {
            diagnostics.log(
                .failure,
                phase: "restore_batch.setup_failed",
                context: batchContext,
                durationMilliseconds: batchTimer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }

        let cachedIcons = IconCacheManager.shared.getAllCachedIcons()
        let appearanceConfigurations = AppearanceIconStore.shared.getAllConfigurations()
        let cacheByPath = Dictionary(uniqueKeysWithValues: cachedIcons.map { ($0.appPath, $0) })
        let appearanceByPath = Dictionary(
            uniqueKeysWithValues: appearanceConfigurations.map { ($0.appPath, $0) }
        )
        let allPaths = Set(cacheByPath.keys).union(appearanceByPath.keys).sorted()
        var result = RestoreResult()

        await MainActor.run {
            isRestoring = true
            restoreProgress = (0, allPaths.count)
        }

        for (index, appPath) in allPaths.enumerated() {
            guard !Task.isCancelled else { break }
            let appName = cacheByPath[appPath]?.appName
                ?? appearanceByPath[appPath]?.appName
                ?? URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
            await MainActor.run {
                restoreProgress = (index, allPaths.count)
                restoringAppName = appName
            }

            let appContext = DiagnosticsContext(
                operation: .restore,
                batchID: batchID,
                source: source,
                appName: appName,
                appPath: appPath
            )
            let appTimer = DiagnosticsTimer()
            diagnostics.log(.operation, phase: "restore.start", context: appContext)

            do {
                guard FileManager.default.fileExists(atPath: appPath) else {
                    result.skippedNotInstalled += 1
                    diagnostics.log(
                        .skipped,
                        phase: "restore.app_not_installed",
                        context: appContext,
                        durationMilliseconds: appTimer.elapsedMilliseconds
                    )
                    continue
                }
                let app = AppItem(
                    name: appName,
                    url: URL(fileURLWithPath: appPath),
                    originalAppInfo: nil
                )
                if let restoredContext = try applyBestCachedIcon(
                    for: app,
                    diagnosticsContext: appContext,
                    refreshImmediately: false
                ) {
                    result.restored += 1
                    auditLog(
                        operation: "restore_icon",
                        appName: appName,
                        appPath: appPath,
                        detail: restoredContext.iconKind.map { "icon_kind=\($0)" } ?? ""
                    )
                    diagnostics.log(
                        .operation,
                        phase: "restore.completed",
                        context: restoredContext,
                        durationMilliseconds: appTimer.elapsedMilliseconds
                    )
                } else {
                    result.skippedNoEligibleIcon += 1
                    diagnostics.log(
                        .skipped,
                        phase: "restore.no_eligible_icon",
                        context: appContext,
                        durationMilliseconds: appTimer.elapsedMilliseconds
                    )
                }
            } catch {
                logger.error("Failed to restore icon for \(appName): \(error.localizedDescription)")
                result.failed.append((appName, error))
                diagnostics.log(
                    .failure,
                    phase: "restore.failed",
                    context: appContext,
                    durationMilliseconds: appTimer.elapsedMilliseconds,
                    details: DiagnosticsLogger.errorDetails(error)
                )
            }
        }

        if result.restored > 0 {
            _ = await DockRefreshService.refreshTwice(
                diagnosticsContext: batchContext
            )
        }

        await MainActor.run {
            isRestoring = false
            restoreProgress = (0, 0)
            restoringAppName = ""
            AppIconCache.shared.removeAll()
            iconRefreshTrigger = UUID()
        }

        diagnostics.log(
            .operation,
            phase: "restore_batch.completed",
            context: batchContext,
            durationMilliseconds: batchTimer.elapsedMilliseconds,
            details: [
                "restored": String(result.restored),
                "skipped": String(
                    max(0, allPaths.count - result.restored - result.failed.count)
                ),
                "skipped_not_installed": String(result.skippedNotInstalled),
                "failed": String(result.failed.count),
                "total": String(allPaths.count),
            ]
        )
        return result
    }

    private func applyBestCachedIcon(
        for app: AppItem,
        diagnosticsContext: DiagnosticsContext,
        refreshImmediately: Bool = true
    ) throws -> DiagnosticsContext? {
        let appPath = app.url.universalPath()
        let cache = IconCacheManager.shared.getIconCache(for: appPath)
        let normalURL = cache.map {
            IconCacheManager.cacheDirectory.appendingPathComponent($0.iconFileName)
        }
        let normalAvailable = normalURL.map {
            FileManager.default.fileExists(atPath: $0.path)
        } ?? false
        let storedConfiguration = AppearanceIconStore.shared.configuration(for: appPath)
        let configuration = storedConfiguration.flatMap { candidate -> AppearanceIconConfiguration? in
            guard candidate.isComplete,
                  IconAppearance.allCases.allSatisfy({ appearance in
                      AppearanceIconStore.shared.iconURL(
                          for: appPath,
                          appearance: appearance
                      ).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                  }) else {
                return nil
            }
            return candidate
        }
        let currentAppearance = SystemAppearanceMonitor.readAppearance()
        let choice = IconAppearancePolicy.restoreChoice(
            configuration: configuration,
            normalIconAvailable: normalAvailable,
            switchingEnabled: UserDefaults.standard.bool(forKey: "enableAppearanceIconSwitching"),
            currentAppearance: currentAppearance
        )

        let restoredContext: DiagnosticsContext
        switch choice {
        case .appearance(let appearance):
            guard let iconURL = AppearanceIconStore.shared.iconURL(
                for: appPath,
                appearance: appearance
            ), let image = NSImage(contentsOf: iconURL) else {
                throw RestoreError.iconFileNotFound(app.name)
            }
            restoredContext = diagnosticsContext.withIcon(
                kind: "appearance_\(appearance.rawValue)",
                path: iconURL.path
            )
            diagnostics.log(
                .step,
                phase: "restore.icon_selected",
                context: restoredContext
            )
            try applyIcon(
                image,
                to: app,
                diagnosticsContext: restoredContext
            )
            AppearanceIconStore.shared.markApplied(appearance, for: appPath)
        case .normal:
            guard let normalURL, let image = NSImage(contentsOf: normalURL) else {
                throw RestoreError.iconFileNotFound(app.name)
            }
            restoredContext = diagnosticsContext.withIcon(
                kind: "cached_normal",
                path: normalURL.path
            )
            diagnostics.log(
                .step,
                phase: "restore.icon_selected",
                context: restoredContext
            )
            try applyIcon(
                image,
                to: app,
                diagnosticsContext: restoredContext
            )
            AppearanceIconStore.shared.resetAppliedAppearance(for: appPath)
        case .none:
            return nil
        }

        if IconAppearancePolicy.shouldAcknowledgeAppUpdate(
            after: choice,
            hasCachedMetadata: cache != nil
        ) {
            IconCacheManager.shared.updateTimestamp(for: appPath)
        }
        // restoreAllCachedIcons publishes one refresh after the whole batch.
        if refreshImmediately {
            Task { @MainActor in
                AppIconCache.shared.remove(for: app.url)
                self.iconRefreshTrigger = UUID()
            }
        }
        return restoredContext
    }
    
    // MARK: - Squircle Jail Escape (macOS Tahoe)

    /// Gets the primary bundled icon file URL for an app by reading CFBundleIconFile from Info.plist.
    func getBundledIconURL(for app: AppItem) -> URL? {
        let plistURL = app.url.appendingPathComponent("Contents").appendingPathComponent("Info.plist")
        guard let plist = NSDictionary(contentsOf: plistURL) as? [String: Any] else { return nil }

        guard var iconFileName = plist["CFBundleIconFile"] as? String else { return nil }
        if !iconFileName.hasSuffix(".icns") {
            iconFileName += ".icns"
        }

        let iconURL = app.url
            .appendingPathComponent("Contents")
            .appendingPathComponent("Resources")
            .appendingPathComponent(iconFileName)

        return FileManager.default.fileExists(atPath: iconURL.path) ? iconURL : nil
    }

    /// Checks if an app currently has a custom icon set (via extended attributes).
    func hasCustomIcon(app: AppItem) -> Bool {
        let appPath = app.id
        let finderInfoName = "com.apple.FinderInfo"
        var finderInfo = [UInt8](repeating: 0, count: 32)
        let size = getxattr(appPath, finderInfoName, &finderInfo, 32, 0, 0)
        return size > 0 && (finderInfo[8] & 0x04 != 0)
    }

    func customizedPaths(for items: [AppItem]) async -> Set<String> {
        var paths = Set<String>()
        for item in items {
            guard !Task.isCancelled else { return [] }
            if hasCustomIcon(app: item) { paths.insert(item.id) }
        }
        return paths
    }

    /// Escapes the squircle jail for a single app by re-applying its own bundled icon as a custom icon.
    /// This bypasses macOS Tahoe's squircle enforcement because custom icons are not subject to it.
    /// Uses the .icns file directly to preserve all icon resolutions.
    func escapeSquircleJail(for app: AppItem) throws {
        guard let iconURL = getBundledIconURL(for: app) else {
            throw NSError(domain: "IconManager", code: 40,
                          userInfo: [NSLocalizedDescriptionKey: "Could not find the bundled icon for \(app.name)."])
        }

        try applyBundledIcon(iconURL, for: app)
        Task { @MainActor in
            AppIconCache.shared.remove(for: app.url)
            self.iconRefreshTrigger = UUID()
        }
    }

    private func applyBundledIcon(_ iconURL: URL, for app: AppItem) throws {
        let context = DiagnosticsContext(
            operation: .replace,
            appName: app.name,
            appPath: app.url.universalPath(),
            iconKind: "bundled_icon",
            iconPath: iconURL.path
        )
        try ensureSetupCompleted()
        // Pass the .icns file directly to fileicon to preserve all resolutions
        try runHelperTool(
            appPath: app.url.universalPath(),
            imagePath: iconURL.path,
            diagnosticsContext: context
        )

        auditLog(operation: "escape_squircle", appName: app.name, appPath: app.url.universalPath())
        logger.log("Escaped squircle jail for \(app.name)")
    }

    /// Escapes the squircle jail for all apps that don't already have a custom icon.
    /// Returns the count of apps processed and any failures.
    func escapeSquircleJailAll() async throws -> (processed: Int, skipped: Int, failed: [(String, Error)]) {
        try ensureSetupCompleted()

        let currentApps: [AppItem] = await MainActor.run { apps }
        let appList: [AppItem]
        if currentApps.isEmpty {
            let roots = await MainActor.run { FolderPermission.shared.permissions.map(\.bookmarkedURL) }
            let loaded = loadAppItems(grantedRoots: roots)
            try Task.checkCancellation()
            await MainActor.run { apps = loaded }
            appList = loaded
        } else {
            appList = currentApps
        }

        var processed = 0
        var skipped = 0
        var failures: [(String, Error)] = []

        for app in appList {
            // Skip apps that already have custom icons set by the user (cached icons)
            if IconCacheManager.shared.getIconCache(for: app.url.universalPath()) != nil {
                skipped += 1
                continue
            }

            // Skip apps that already have custom icons (but not cached by us)
            if hasCustomIcon(app: app) {
                skipped += 1
                continue
            }

            guard let iconURL = getBundledIconURL(for: app) else {
                skipped += 1
                continue
            }

            do {
                try applyBundledIcon(iconURL, for: app)
                processed += 1
            } catch {
                logger.error("Failed to escape squircle jail for \(app.name): \(error.localizedDescription)")
                failures.append((app.name, error))
            }
        }

        if processed > 0 {
            await MainActor.run {
                AppIconCache.shared.removeAll()
                iconRefreshTrigger = UUID()
            }
        }
        return (processed, skipped, failures)
    }

    func getIcons(_ app: AppItem, style: IconStyle = .all, forceRefresh: Bool = false, retryAccess: Bool = false) async throws -> [IconRes] {
        if UIReviewMode.isEnabled {
            switch ProcessInfo.processInfo.environment["ICONCHANGER_UI_REVIEW_SEARCH"] {
            case "empty": return []
            case "missingKey": throw APIError.apiKeyMissing
            case "slow": try await Task.sleep(nanoseconds: 3_000_000_000)
            case "refreshError" where forceRefresh: throw APIError.requestTimeout
            default: break
            }
            return (1...18).compactMap { index in
                IconRes(appName: app.name + " \(index)",
                        icnsUrl: URL(string: "https://ui-review.invalid/\(index).icns")!,
                        lowResPngUrl: URL(string: "https://ui-review.invalid/\(index).png")!, downloads: index * 10)
            }
        }
        let extendedSearch = UserDefaults.standard.bool(forKey: "extendedSearch")
        let queries = IconSearchCoordinator.queries(
            appName: app.name,
            fileName: AliasName.key(for: app.url),
            bundleName: try getAppBundleName(app),
            alias: AliasName.getName(for: app.url),
            isFolder: app.url.pathExtension.lowercased() != "app"
        )
        let cache = IconFetchCacheManager.shared
        if !forceRefresh,
           let cachedIcons = cache.getCachedIcons(queries: queries, style: style.rawValue, extendedSearch: extendedSearch) {
            return cachedIcons
        }

        try Task.checkCancellation()
        if retryAccess { _ = try APIKeyManager.shared.load(retry: true) }
        let result = try await IconSearchCoordinator.fetch(queries: queries, extendedSearch: extendedSearch) { query in
            try await MyQueryRequestController.shared.sendRequest(query, style: style)
        }
        try Task.checkCancellation()
        if result.isComplete {
            cache.cacheIcons(result.icons, queries: queries, style: style.rawValue, extendedSearch: extendedSearch)
        }
        return result.icons
    }
    
    func getAppBundleName(_ app: AppItem) throws -> String? {
        let plistURL = app.url.universalappending(path: "Contents").universalappending(path: "Info.plist")
        let plist = (try? NSDictionary(contentsOf: plistURL, error: ())) as? Dictionary<String, AnyObject>
        
        return (plist?["CFBundleDisplayName"] as? String) ?? (plist?["CFBundleName"] as? String)
    }
    
    func runHelperTool(
        appPath: String,
        imagePath: String,
        diagnosticsContext: DiagnosticsContext? = nil
    ) throws {
        if URL(fileURLWithPath: appPath).pathExtension.lowercased() != "app" {
            guard let image = NSImage(contentsOfFile: imagePath) else {
                throw ImageSaveError.cgImageConversionFailed
            }
            try setFolderIcon(image, at: URL(fileURLWithPath: appPath))
            return
        }
        let context =
            diagnosticsContext
            ?? DiagnosticsContext(
                operation: .replace,
                appPath: appPath,
                iconKind: "file",
                iconPath: imagePath
            )
        try runHelper(
            arguments: [fileiconURL.path, appPath, imagePath],
            operation: "set",
            appPath: appPath,
            diagnosticsContext: context
        )
    }

    private func runHelperRemove(
        appPath: String,
        diagnosticsContext: DiagnosticsContext
    ) throws {
        if URL(fileURLWithPath: appPath).pathExtension.lowercased() != "app" {
            try setFolderIcon(nil, at: URL(fileURLWithPath: appPath))
            return
        }
        try runHelper(
            arguments: ["--remove", fileiconURL.path, appPath],
            operation: "remove",
            appPath: appPath,
            diagnosticsContext: diagnosticsContext
        )
    }

    /// User-selected folders use the public API with the user's existing access.
    /// The administrator helper remains restricted to application bundles.
    private func setFolderIcon(_ image: NSImage?, at url: URL) throws {
        try UIReviewMode.requireLiveApplication()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw NSError(domain: "IconManager", code: 41, userInfo: [
                NSLocalizedDescriptionKey: NSLocalizedString("Select an existing folder to change its icon.", comment: "Invalid folder icon target")
            ])
        }
        guard NSWorkspace.shared.setIcon(image, forFile: url.path, options: []) else {
            throw NSError(domain: "IconManager", code: 42, userInfo: [
                NSLocalizedDescriptionKey: NSLocalizedString("macOS could not change this folder's icon. Check that the folder is writable and its disk supports custom icons.", comment: "Folder icon write failure")
            ])
        }
        let folder = AppItem(name: url.lastPathComponent, url: url, originalAppInfo: nil)
        try IconWriteVerification.verify(removing: image == nil, hasCustomIcon: hasCustomIcon(app: folder))
    }

    private func runHelper(
        arguments: [String],
        operation: String,
        appPath: String,
        diagnosticsContext: DiagnosticsContext
    ) throws {
        try UIReviewMode.requireLiveApplication()
        let helperToolPath = self.helperScriptURL.path
        let helperTimer = DiagnosticsTimer()

        let task = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()

        task.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        task.arguments = ["-n", helperToolPath] + arguments
        task.standardOutput = outPipe
        task.standardError = errPipe
        task.standardInput = nil

        logger.debug(
            "Executing privileged icon \(operation, privacy: .public) for \(appPath, privacy: .private)"
        )
        let targetURL = URL(fileURLWithPath: appPath)
        let resourceValues = try? targetURL.resourceValues(
            forKeys: [.volumeIsInternalKey, .isWritableKey]
        )
        let targetRunning = NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.standardizedFileURL.path
                == targetURL.standardizedFileURL.path
        }
        diagnostics.log(
            .step,
            phase: "helper.start",
            context: diagnosticsContext,
            details: [
                "mode": operation,
                "target_exists": String(
                    FileManager.default.fileExists(atPath: appPath)
                ),
                "target_running": String(targetRunning),
                "target_user_writable": String(resourceValues?.isWritable ?? false),
                "target_volume_internal": String(
                    resourceValues?.volumeIsInternal ?? false
                ),
            ]
        )

        // Read pipes concurrently to avoid deadlock when buffers fill up
        var outputData = Data()
        var errorData = Data()
        let pipeGroup = DispatchGroup()

        pipeGroup.enter()
        DispatchQueue.global().async {
            outputData = outPipe.fileHandleForReading.readDataToEndOfFile()
            pipeGroup.leave()
        }
        pipeGroup.enter()
        DispatchQueue.global().async {
            errorData = errPipe.fileHandleForReading.readDataToEndOfFile()
            pipeGroup.leave()
        }

        let semaphore = DispatchSemaphore(value: 0)
        var timedOut = false

        task.terminationHandler = { _ in
            semaphore.signal()
        }

        do {
            try task.run()
        } catch {
            diagnostics.log(
                .failure,
                phase: "helper.launch_failed",
                context: diagnosticsContext,
                durationMilliseconds: helperTimer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw NSError(domain: "IconManager", code: 15,
                          userInfo: [NSLocalizedDescriptionKey: "Failed to start helper tool process: \(error.localizedDescription)"])
        }

        let waitResult = semaphore.wait(timeout: .now() + 15.0)
        if waitResult == .timedOut {
            timedOut = true
            task.terminate()
        }

        pipeGroup.wait()
        var output = String(data: outputData, encoding: .utf8) ?? ""
        var errorOutput = String(data: errorData, encoding: .utf8) ?? ""
        var exitStatus = task.terminationStatus

        if timedOut {
            diagnostics.log(
                .failure,
                phase: "helper.timed_out",
                context: diagnosticsContext,
                durationMilliseconds: helperTimer.elapsedMilliseconds
            )
            throw NSError(domain: "IconManager", code: 14,
                          userInfo: [NSLocalizedDescriptionKey: "Helper tool timed out"])
        }

        if exitStatus != 0 {
            let permissionResult = SudoPermissionProbePolicy.classify(
                exitStatus: exitStatus,
                output: output + "\n" + errorOutput
            )
            if permissionResult == .permissionMissing,
               diagnosticsContext.source == .manual {
                diagnostics.log(
                    .step,
                    phase: "helper.manual_authorization_requested",
                    context: diagnosticsContext,
                    durationMilliseconds: helperTimer.elapsedMilliseconds,
                    details: ["initial_exit_status": String(exitStatus)]
                )
                output = try runHelperWithAdministratorPrivileges(
                    arguments: arguments,
                    appPath: appPath,
                    diagnosticsContext: diagnosticsContext
                )
                errorOutput = ""
                exitStatus = 0
            } else {
                diagnostics.log(
                    .failure,
                    phase: "helper.failed",
                    context: diagnosticsContext,
                    durationMilliseconds: helperTimer.elapsedMilliseconds,
                    details: [
                        "exit_status": String(exitStatus),
                        "process_stdout": output,
                        "process_stderr": errorOutput,
                        "interactive_authorization_allowed":
                            String(diagnosticsContext.source == .manual),
                    ]
                )
                let combined = "Stdout:\n\(output)\nStderr:\n\(errorOutput)".trimmingCharacters(in: .whitespacesAndNewlines)
                let message: String
                if permissionResult == .permissionMissing {
                    message = "Background automation is paused until permanent helper permission is repaired."
                } else {
                    // Classify only the helper's target errors. Cache and setup errors
                    // must retain their own descriptions, even for a system app.
                    message = RestoreDefaultErrorPolicy.friendlyMessage(
                        "Helper tool failed (status: \(exitStatus)): \(combined)",
                        appPath: appPath
                    )
                }
                throw NSError(
                    domain: "IconManager",
                    code: 10,
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            }
        }

        let combinedLower = (output + errorOutput).lowercased()
        if combinedLower.contains("incorrect password") || combinedLower.contains("try again") {
            diagnostics.log(
                .failure,
                phase: "helper.unexpected_password_prompt",
                context: diagnosticsContext,
                durationMilliseconds: helperTimer.elapsedMilliseconds
            )
            throw NSError(domain: "IconManager", code: 16,
                          userInfo: [NSLocalizedDescriptionKey: "Helper tool unexpectedly asked for a password: \(output)\(errorOutput)"])
        }

        let app = AppItem(
            name: diagnosticsContext.appName ?? targetURL.deletingPathExtension().lastPathComponent,
            url: targetURL,
            originalAppInfo: nil
        )
        let customIconPresent = hasCustomIcon(app: app)
        let postconditionSatisfied =
            operation == "remove" ? !customIconPresent : customIconPresent
        diagnostics.log(
            postconditionSatisfied ? .step : .failure,
            phase: "helper.postcondition_checked",
            context: diagnosticsContext,
            details: [
                "custom_icon_present": String(customIconPresent),
                "expected_custom_icon": String(operation != "remove"),
            ]
        )
        try IconWriteVerification.verify(removing: operation == "remove", hasCustomIcon: customIconPresent)
        diagnostics.log(
            .performance,
            phase: "helper.finish",
            context: diagnosticsContext,
            durationMilliseconds: helperTimer.elapsedMilliseconds,
            details: [
                "exit_status": String(exitStatus),
                "authorization_mode":
                    diagnosticsContext.source == .manual && task.terminationStatus != 0
                    ? "interactive"
                    : "permanent",
                "process_stdout": output,
                "process_stderr": errorOutput,
            ]
        )
    }

    private func runHelperWithAdministratorPrivileges(
        arguments: [String],
        appPath: String,
        diagnosticsContext: DiagnosticsContext
    ) throws -> String {
        let command = (
            ["/usr/bin/env", "SUDO_UID=\(getuid())", helperScriptURL.path]
            + arguments
        )
            .map { "'\($0.shellEscaped)'" }
            .joined(separator: " ")
        let escapedCommand = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let appleScript =
            "do shell script \"\(escapedCommand)\" with administrator privileges"
        let task = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", appleScript]
        task.standardOutput = outputPipe
        task.standardError = errorPipe
        task.standardInput = nil

        do {
            try task.run()
        } catch {
            diagnostics.log(
                .failure,
                phase: "helper.manual_authorization_launch_failed",
                context: diagnosticsContext,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }
        task.waitUntilExit()

        let output = String(
            data: outputPipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        let errorOutput = String(
            data: errorPipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""

        guard task.terminationStatus == 0 else {
            let cancelled =
                errorOutput.contains("User canceled")
                || errorOutput.contains("-128")
            diagnostics.log(
                cancelled ? .skipped : .failure,
                phase: cancelled
                    ? "helper.manual_authorization_cancelled"
                    : "helper.manual_authorization_failed",
                context: diagnosticsContext,
                details: [
                    "exit_status": String(task.terminationStatus),
                    "process_stderr": errorOutput,
                ]
            )
            throw NSError(
                domain: "IconManager",
                code: cancelled ? 27 : 28,
                userInfo: [
                    NSLocalizedDescriptionKey: cancelled
                        ? NSLocalizedString(
                            "Administrator approval was canceled.",
                            comment: "Manual helper authorization canceled"
                        )
                        : RestoreDefaultErrorPolicy.friendlyMessage(
                            "Administrator approval failed: \(errorOutput)",
                            appPath: appPath
                        )
                ]
            )
        }

        diagnostics.log(
            .operation,
            phase: "helper.manual_authorization_completed",
            context: diagnosticsContext
        )
        return output
    }
    
    enum ShellError: Error, LocalizedError {
        case commandFailed(status: Int32, output: String)
        case timeout
        case taskCreationFailed(Error?)
        
        var errorDescription: String? {
            switch self {
            case .commandFailed(let status, let output):
                return "Command failed with status \(status). Output: \(output)"
            case .timeout:
                return "Command timed out."
            case .taskCreationFailed(let error):
                return "Failed to create shell task: \(error?.localizedDescription ?? "Unknown error")"
            }
        }
    }
    
    @discardableResult
    static func runProcess(
        executableURL: URL,
        arguments: [String],
        timeout: TimeInterval = 10.0
    ) throws -> String {
        let task = Process()
        let pipe = Pipe()
        let errorPipe = Pipe()

        task.standardOutput = pipe
        task.standardError = errorPipe
        task.arguments = arguments
        task.executableURL = executableURL
        task.standardInput = nil

        task.environment = ProcessInfo.processInfo.environment
        task.environment?["PATH"] = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (task.environment?["PATH"] ?? "")

        var outputData = Data()
        var errorData = Data()

        let outputHandle = pipe.fileHandleForReading
        let errorHandle = errorPipe.fileHandleForReading

        let outputQueue = DispatchQueue(label: "com.iconchanger.shell.stdout")
        let errorQueue = DispatchQueue(label: "com.iconchanger.shell.stderr")

        let outputGroup = DispatchGroup()
        outputGroup.enter()
        outputQueue.async {
            outputData = outputHandle.readDataToEndOfFile()
            outputGroup.leave()
        }
        outputGroup.enter()
        errorQueue.async {
            errorData = errorHandle.readDataToEndOfFile()
            outputGroup.leave()
        }

        let semaphore = DispatchSemaphore(value: 0)
        var timedOut = false

        task.terminationHandler = { _ in
            semaphore.signal()
        }

        do {
            try task.run()
        } catch {
            throw ShellError.taskCreationFailed(error)
        }

        let waitResult = semaphore.wait(timeout: .now() + timeout)
        if waitResult == .timedOut {
            timedOut = true
            task.terminate()
        }

        outputGroup.wait()

        let output = String(data: outputData, encoding: .utf8) ?? ""
        let errorOutput = String(data: errorData, encoding: .utf8) ?? ""
        let status = task.terminationStatus

        if timedOut {
            throw ShellError.timeout
        }

        if status != 0 {
            let combinedOutput = "Stdout:\n\(output)\nStderr:\n\(errorOutput)".trimmingCharacters(in: .whitespacesAndNewlines)
            throw ShellError.commandFailed(status: status, output: combinedOutput.isEmpty ? "No output" : combinedOutput)
        }

        return output
    }

    @discardableResult
    static func safeShell(_ command: String, timeout: TimeInterval = 10.0) throws -> String {
        try runProcess(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-c", command],
            timeout: timeout
        )
    }

    private func probeSudoPermission() -> SudoPermissionProbeResult {
        do {
            _ = try Self.runProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/sudo"),
                arguments: ["-k", "-n", "--", helperScriptURL.path, "--self-test"],
                timeout: 5.0
            )
            return .authorized
        } catch let error as ShellError {
            switch error {
            case .commandFailed(let status, let output):
                return SudoPermissionProbePolicy.classify(
                    exitStatus: status,
                    output: output
                )
            case .timeout:
                return .helperFailed("Privileged helper self-test timed out.")
            case .taskCreationFailed(let underlying):
                return .helperFailed(
                    "Could not start sudo: \(underlying?.localizedDescription ?? "unknown error")"
                )
            }
        } catch {
            return .helperFailed(error.localizedDescription)
        }
    }

    private func legacySudoersRuleIsActive() -> Bool {
        let output: String
        do {
            output = try Self.runProcess(
                executableURL: URL(fileURLWithPath: "/usr/bin/sudo"),
                arguments: ["-n", "-l"],
                timeout: 5.0
            )
        } catch let error as ShellError {
            if case .commandFailed(_, let commandOutput) = error {
                return LegacySudoersPolicy.containsLegacyRule(
                    in: commandOutput,
                    homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path
                )
            }
            return false
        } catch {
            return false
        }

        return LegacySudoersPolicy.containsLegacyRule(
            in: output,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser.path
        )
    }

    func configureSudoers(
        allowManagedCompatibility: Bool = false
    ) throws -> SudoersConfigurationResult {
        try UIReviewMode.requireLiveApplication()
        let diagnosticsContext = DiagnosticsContext(operation: .setup)
        let timer = DiagnosticsTimer()
        diagnostics.log(
            .operation,
            phase: "sudoers_configuration.start",
            context: diagnosticsContext,
            details: [
                "managed_compatibility_allowed": String(allowManagedCompatibility)
            ]
        )
        let helperPath = self.helperScriptURL.path
        let username = NSUserName()
        guard username.range(of: "^[a-zA-Z0-9._-]+$", options: .regularExpression) != nil else {
            let error = NSError(
                domain: "IconManager",
                code: 22,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Username contains characters not safe for sudoers configuration."
                ]
            )
            diagnostics.log(
                .failure,
                phase: "sudoers_configuration.invalid_username",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }
        guard let bundledHelper = Bundle.main.path(forResource: "helper", ofType: "sh"),
              let bundledFileicon = Bundle.main.path(forResource: "fileicon", ofType: nil),
              let helperHash = sha256(of: bundledHelper),
              let fileiconHash = sha256(of: bundledFileicon) else {
            throw NSError(
                domain: "IconManager",
                code: 26,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Could not verify the bundled privileged helper files."
                ]
            )
        }

        let sudoersLine = SudoersRulePolicy.currentRule(
            username: username,
            helperPath: helperPath
        )
        let homeDirectory = FileManager.default.homeDirectoryForCurrentUser.path
        let legacyLines = LegacySudoersPolicy.exactLegacyLines(
            username: username,
            homeDirectory: homeDirectory
        )
        let legacyFileiconPath = "\(homeDirectory)/.iconchanger/fileicon"
        let compatibilityFlag = allowManagedCompatibility ? "1" : "0"
        let commands = """
        set -eu
        DROPIN='/private/etc/sudoers.d/iconchanger'
        HELPER='\(helperPath.shellEscaped)'
        FILEICON='\(fileiconURL.path.shellEscaped)'
        USER_NAME='\(username.shellEscaped)'
        RULE='\(sudoersLine.shellEscaped)'
        RULE_TMP=''
        MAIN_TMP=''
        MAIN_BACKUP=$(/usr/bin/mktemp /tmp/iconchanger-main-backup.XXXXXX)
        DROPIN_BACKUP=$(/usr/bin/mktemp /tmp/iconchanger-dropin-backup.XXXXXX)
        DROPIN_EXISTED=0
        BACKUP_READY=0
        COMMITTED=0
        rollback_iconchanger() {
          [ "$BACKUP_READY" -eq 1 ] || return 0
          ROLLBACK_MAIN=$(/usr/bin/mktemp /private/etc/sudoers.iconchanger.rollback.XXXXXX)
          /bin/cp "$MAIN_BACKUP" "$ROLLBACK_MAIN"
          /usr/sbin/chown root:wheel "$ROLLBACK_MAIN"
          /bin/chmod 0440 "$ROLLBACK_MAIN"
          /bin/mv "$ROLLBACK_MAIN" /private/etc/sudoers
          if [ "$DROPIN_EXISTED" -eq 1 ]; then
            /bin/mkdir -p /private/etc/sudoers.d
            ROLLBACK_DROPIN=$(/usr/bin/mktemp /private/etc/sudoers.d/iconchanger.rollback.XXXXXX)
            /bin/cp "$DROPIN_BACKUP" "$ROLLBACK_DROPIN"
            /usr/sbin/chown root:wheel "$ROLLBACK_DROPIN"
            /bin/chmod 0440 "$ROLLBACK_DROPIN"
            /bin/mv "$ROLLBACK_DROPIN" "$DROPIN"
          else
            /bin/rm -f "$DROPIN"
          fi
        }
        finish_iconchanger() {
          status=$?
          trap - EXIT HUP INT TERM
          if [ "$COMMITTED" -ne 1 ]; then
            rollback_iconchanger
          fi
          [ -z "$RULE_TMP" ] || /bin/rm -f "$RULE_TMP"
          [ -z "$MAIN_TMP" ] || /bin/rm -f "$MAIN_TMP"
          /bin/rm -f "$MAIN_BACKUP" "$DROPIN_BACKUP"
          exit "$status"
        }
        trap finish_iconchanger EXIT HUP INT TERM

        /usr/sbin/visudo -c
        /bin/cp /private/etc/sudoers "$MAIN_BACKUP"
        if [ -e "$DROPIN" ]; then
          DROPIN_EXISTED=1
          /bin/cp "$DROPIN" "$DROPIN_BACKUP"
        fi
        BACKUP_READY=1
        /bin/mkdir -p /private/etc/sudoers.d
        RULE_TMP=$(/usr/bin/mktemp /private/etc/sudoers.d/iconchanger.XXXXXX)
        MAIN_TMP=$(/usr/bin/mktemp /private/etc/sudoers.iconchanger.XXXXXX)

        [ -f "$HELPER" ] && [ ! -L "$HELPER" ]
        [ -f "$FILEICON" ] && [ ! -L "$FILEICON" ]
        [ "$(/usr/bin/stat -f '%Su:%Sg:%Lp' "$HELPER")" = 'root:wheel:755' ]
        [ "$(/usr/bin/stat -f '%Su:%Sg:%Lp' "$FILEICON")" = 'root:wheel:755' ]
        [ "$(/usr/bin/shasum -a 256 "$HELPER" | /usr/bin/awk '{print $1}')" = '\(helperHash)' ]
        [ "$(/usr/bin/shasum -a 256 "$FILEICON" | /usr/bin/awk '{print $1}')" = '\(fileiconHash)' ]

        /usr/bin/printf '%s\\n' "$RULE" > "$RULE_TMP"
        /bin/chmod 0440 "$RULE_TMP"
        /usr/sbin/chown root:wheel "$RULE_TMP"
        /usr/sbin/visudo -c -f "$RULE_TMP"

        /usr/bin/awk \
          -v old_all='\(legacyLines[0].shellEscaped)' \
          -v old_user='\(legacyLines[1].shellEscaped)' \
          -v block_begin='\(SudoersRulePolicy.managedBlockBegin)' \
          -v block_end='\(SudoersRulePolicy.managedBlockEnd)' \
          'BEGIN { skip = 0 }
           $0 == block_begin { skip = 1; next }
           $0 == block_end { skip = 0; next }
           skip == 1 { next }
           $0 != old_all && $0 != old_user { print }' \
          /private/etc/sudoers > "$MAIN_TMP"
        /bin/chmod 0440 "$MAIN_TMP"
        /usr/sbin/chown root:wheel "$MAIN_TMP"
        /usr/sbin/visudo -c -f "$MAIN_TMP"

        /bin/mv "$RULE_TMP" "$DROPIN"
        /usr/sbin/chown root:wheel "$DROPIN"
        /bin/chmod 0440 "$DROPIN"

        # Probe the cleaned candidate, never a stale managed rule in the old main file.
        /bin/mv "$MAIN_TMP" /private/etc/sudoers
        MAIN_TMP=$(/usr/bin/mktemp /private/etc/sudoers.iconchanger.XXXXXX)
        /bin/cp /private/etc/sudoers "$MAIN_TMP"
        /bin/chmod 0440 "$MAIN_TMP"
        /usr/sbin/chown root:wheel "$MAIN_TMP"

        LIST_OUTPUT=$(/usr/bin/sudo -U "$USER_NAME" -l 2>&1 || true)
        if /usr/bin/printf '%s\\n' "$LIST_OUTPUT" | /usr/bin/grep -F 'NOPASSWD:' | /usr/bin/grep -F '\(legacyHelperScriptPath.shellEscaped)' >/dev/null; then
          /usr/bin/printf '%s\\n' 'ICONCHANGER_UNRECOGNIZED_LEGACY_RULE'
          exit 0
        fi
        if ! /usr/bin/printf '%s\\n' "$LIST_OUTPUT" | /usr/bin/grep -F 'NOPASSWD:' | /usr/bin/grep -F "$HELPER" >/dev/null; then
          if [ '\(compatibilityFlag)' -ne 1 ]; then
            /usr/bin/printf '%s\\n' 'ICONCHANGER_MANAGED_COMPATIBILITY_REQUIRED'
            exit 0
          fi
          /usr/bin/printf '\\n%s\\n%s\\n%s\\n' \
            '\(SudoersRulePolicy.managedBlockBegin)' \
            "$RULE" \
            '\(SudoersRulePolicy.managedBlockEnd)' >> "$MAIN_TMP"
          /usr/sbin/visudo -c -f "$MAIN_TMP"
          /bin/mv "$MAIN_TMP" /private/etc/sudoers
          /usr/sbin/chown root:wheel /private/etc/sudoers
          /bin/chmod 0440 /private/etc/sudoers
          /bin/rm -f "$DROPIN"
          /usr/bin/printf '%s\\n' 'ICONCHANGER_CONFIGURATION_MODE=main_file'
        else
          if ! /usr/bin/cmp -s /private/etc/sudoers "$MAIN_TMP"; then
            /bin/mv "$MAIN_TMP" /private/etc/sudoers
            /usr/sbin/chown root:wheel /private/etc/sudoers
            /bin/chmod 0440 /private/etc/sudoers
          fi
          /usr/bin/printf '%s\\n' 'ICONCHANGER_CONFIGURATION_MODE=drop_in'
        fi

        /usr/sbin/visudo -c
        LIST_OUTPUT=$(/usr/bin/sudo -U "$USER_NAME" -l 2>&1 || true)
        /usr/bin/printf '%s\\n' "$LIST_OUTPUT" | /usr/bin/grep -F 'NOPASSWD:' | /usr/bin/grep -F "$HELPER" >/dev/null
        /usr/bin/sudo -u "$USER_NAME" /usr/bin/sudo -k -n -- "$HELPER" --self-test
        /bin/rm -f '\(legacyHelperScriptPath.shellEscaped)' '\(legacyFileiconPath.shellEscaped)'
        COMMITTED=1
        """

        logger.log("Running sudoers configuration via osascript...")

        let task = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        let appleScript = "do shell script \"\(commands.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        task.arguments = ["-e", appleScript]
        task.standardOutput = outputPipe
        task.standardError = errorPipe

        do {
            try task.run()
        } catch {
            diagnostics.log(
                .failure,
                phase: "sudoers_configuration.launch_failed",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }
        task.waitUntilExit()

        let output = String(
            data: outputPipe.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""
        let errorOutput = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        if task.terminationStatus != 0 {
            if errorOutput.contains("User canceled") || errorOutput.contains("-128") {
                logger.log("User canceled the admin password dialog.")
                let error = NSError(
                    domain: "IconManager",
                    code: 20,
                    userInfo: [
                        NSLocalizedDescriptionKey:
                            NSLocalizedString("Setup was canceled.", comment: "User canceled admin dialog")
                    ]
                )
                diagnostics.log(
                    .skipped,
                    phase: "sudoers_configuration.cancelled",
                    context: diagnosticsContext,
                    durationMilliseconds: timer.elapsedMilliseconds
                )
                throw error
            }
            logger.error("Sudoers configuration failed: \(errorOutput)")
            let error = NSError(
                domain: "IconManager",
                code: 21,
                userInfo: [
                    NSLocalizedDescriptionKey: String(
                        format: NSLocalizedString(
                            "Failed to configure permissions: %@",
                            comment: "Sudoers config error"
                        ),
                        errorOutput
                    )
                ]
            )
            diagnostics.log(
                .failure,
                phase: "sudoers_configuration.failed",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: [
                    "exit_status": String(task.terminationStatus),
                    "process_stderr": errorOutput,
                    "error_domain": error.domain,
                    "error_code": String(error.code),
                    "error_message": error.localizedDescription,
                ]
            )
            throw error
        }

        if output.contains("ICONCHANGER_UNRECOGNIZED_LEGACY_RULE") {
            throw NSError(domain: "IconManager", code: 28, userInfo: [
                NSLocalizedDescriptionKey: NSLocalizedString(
                    "An unrecognized legacy administrator rule is still active. No permission changes were saved. Ask your administrator to review old IconChanger rules in /etc/sudoers and /etc/sudoers.d, then retry.",
                    comment: "Unrecognized legacy sudoers rule"
                )
            ])
        }

        if output.contains("ICONCHANGER_MANAGED_COMPATIBILITY_REQUIRED") {
            diagnostics.log(
                .step,
                phase: "sudoers_configuration.dropin_ineffective",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: [
                    "probe_source": "sudo_-U",
                    "rollback": "completed",
                ]
            )
            return .managedCompatibilityRequired
        }

        let configurationMode = output.contains("ICONCHANGER_CONFIGURATION_MODE=main_file")
            ? "main_file"
            : "drop_in"
        switch probeSudoPermission() {
        case .authorized:
            break
        case .permissionMissing:
            let error = NSError(
                domain: "IconManager",
                code: 23,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "The permission configuration passed validation but the cache-independent runtime self-test still requires a password."
                ]
            )
            diagnostics.log(
                .failure,
                phase: "sudoers_configuration.permission_missing_after_install",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        case .helperFailed(let detail):
            let error = NSError(
                domain: "IconManager",
                code: 24,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "The sudoers rule was installed, but the helper self-test failed: \(detail)"
                ]
            )
            diagnostics.log(
                .failure,
                phase: "sudoers_configuration.helper_self_test_failed",
                context: diagnosticsContext,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: DiagnosticsLogger.errorDetails(error)
            )
            throw error
        }
        diagnostics.log(
            .operation,
            phase: "sudoers_configuration.completed",
            context: diagnosticsContext,
            durationMilliseconds: timer.elapsedMilliseconds,
            details: [
                "configuration_mode": configurationMode,
                "probe_source": "sudo_-k_-n",
                "rollback": "not_needed",
            ]
        )
        return .configured
    }

    func checkSetupStatus(
        diagnosticsContext: DiagnosticsContext? = nil
    ) -> SetupStatus {
        var missingFiles: [String] = []
        let helperExists = FileManager.default.fileExists(atPath: self.helperScriptURL.path)
        let fileiconExists = FileManager.default.fileExists(atPath: self.fileiconURL.path)

        if let diagnosticsContext {
            diagnostics.log(
                .step,
                phase: "setup.helper_files_checked",
                context: diagnosticsContext,
                details: [
                    "helper_exists": String(helperExists),
                    "fileicon_exists": String(fileiconExists),
                ]
            )
        }
        
        if !helperExists {
            missingFiles.append(helperScriptURL.lastPathComponent)
            logger.warning("Helper script missing at \(self.helperScriptURL.path)")
        }
        if !fileiconExists {
            missingFiles.append(fileiconURL.lastPathComponent)
            logger.warning("Fileicon missing at \(self.fileiconURL.path)")
        }
        
        if !missingFiles.isEmpty {
            if let diagnosticsContext {
                diagnostics.log(
                    .failure,
                    phase: "setup.helper_files_missing",
                    context: diagnosticsContext,
                    details: ["missing_files": missingFiles.joined(separator: ",")]
                )
            }
            return .helperFilesMissing(missingFiles: missingFiles)
        }

        let integrityVerified = verifyHelperIntegrity()
        if let diagnosticsContext {
            diagnostics.log(
                integrityVerified ? .step : .failure,
                phase: "setup.helper_integrity_checked",
                context: diagnosticsContext,
                details: ["integrity_verified": String(integrityVerified)]
            )
        }
        guard integrityVerified else {
            return .helperFilesOutdated
        }

        let sudoProbe = probeSudoPermission()
        switch sudoProbe {
        case .authorized:
            if let diagnosticsContext {
                diagnostics.log(
                    .step,
                    phase: "setup.sudo_helper_probe",
                    context: diagnosticsContext,
                    details: ["authorization": "authorized"]
                )
            }
            let legacyRuleActive = legacySudoersRuleIsActive()
            if let diagnosticsContext {
                diagnostics.log(
                    legacyRuleActive ? .failure : .step,
                    phase: "setup.legacy_sudoers_checked",
                    context: diagnosticsContext,
                    details: ["legacy_rule_active": String(legacyRuleActive)]
                )
            }
            return legacyRuleActive ? .legacySudoersPermissionPresent : .completed
        case .permissionMissing:
            if let diagnosticsContext {
                diagnostics.log(
                    .failure,
                    phase: "setup.sudo_helper_probe",
                    context: diagnosticsContext,
                    details: ["authorization": "password_required"]
                )
            }
            return .sudoersPermissionMissing
        case .helperFailed(let detail):
            if let diagnosticsContext {
                diagnostics.log(
                    .failure,
                    phase: "setup.sudo_helper_probe",
                    context: diagnosticsContext,
                    details: [
                        "authorization": "helper_failed",
                        "error_message": detail,
                    ]
                )
            }
            return .unknownError("Privileged helper self-test failed: \(detail)")
        }
    }

    func recordDiagnosticsSnapshot(source: DiagnosticsSource = .manual) {
        let context = DiagnosticsContext(
            operation: .setup,
            source: source,
            appName: "IconChanger",
            appPath: Bundle.main.bundlePath
        )
        let timer = DiagnosticsTimer()
        diagnostics.log(
            .operation,
            phase: "diagnostic_snapshot.start",
            context: context
        )

        let fileManager = FileManager.default
        let helperAttributes = try? fileManager.attributesOfItem(
            atPath: helperScriptURL.path
        )
        let fileiconAttributes = try? fileManager.attributesOfItem(
            atPath: fileiconURL.path
        )
        let setupStatus = checkSetupStatus(diagnosticsContext: context)
        let appManagement = appManagementStatus()

        #if arch(arm64)
        let architecture = "arm64"
        #elseif arch(x86_64)
        let architecture = "x86_64"
        #else
        let architecture = "unknown"
        #endif

        var details: [String: String] = [
            "setup_status": diagnosticName(for: setupStatus),
            "app_management_status": diagnosticName(for: appManagement),
            "folder_permission_count": String(FolderPermission.shared.permissions.count),
            "icon_cache_count": String(IconCacheManager.shared.getCachedIconsCount()),
            "application_support_writable": String(
                fileManager.isWritableFile(atPath: AppPaths.applicationSupportRoot.path)
            ),
            "cache_root_writable": String(
                fileManager.isWritableFile(atPath: AppPaths.cachesRoot.path)
            ),
            "helper_owner_uid": String(
                (helperAttributes?[.ownerAccountID] as? NSNumber)?.intValue ?? -1
            ),
            "helper_owner_gid": String(
                (helperAttributes?[.groupOwnerAccountID] as? NSNumber)?.intValue ?? -1
            ),
            "helper_mode": String(
                format: "%o",
                (helperAttributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
            ),
            "fileicon_owner_uid": String(
                (fileiconAttributes?[.ownerAccountID] as? NSNumber)?.intValue ?? -1
            ),
            "fileicon_owner_gid": String(
                (fileiconAttributes?[.groupOwnerAccountID] as? NSNumber)?.intValue ?? -1
            ),
            "fileicon_mode": String(
                format: "%o",
                (fileiconAttributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
            ),
            "system_os_version": ProcessInfo.processInfo.operatingSystemVersionString,
            "system_architecture": architecture,
            "system_app_version":
                Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                as? String ?? "unknown",
            "system_app_build":
                Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion")
                as? String ?? "unknown",
            "system_installed_in_applications": String(
                Bundle.main.bundlePath.hasPrefix("/Applications/")
            ),
        ]
        details["background_enabled"] = String(
            UserDefaults.standard.bool(forKey: "runInBackground")
        )
        details["scheduled_restore_enabled"] = String(
            UserDefaults.standard.bool(forKey: "enableScheduledRestore")
        )
        details["app_update_detection_enabled"] = String(
            UserDefaults.standard.bool(forKey: "enableAutoRestoreOnUpdate")
        )

        diagnostics.log(
            setupStatus.isDiagnosticsReady ? .operation : .failure,
            phase: "diagnostic_snapshot.completed",
            context: context,
            durationMilliseconds: timer.elapsedMilliseconds,
            details: details
        )
    }

    private func diagnosticName(for status: SetupStatus) -> String {
        switch status {
        case .completed:
            return "completed"
        case .helperFilesMissing:
            return "helper_files_missing"
        case .helperFilesOutdated:
            return "helper_files_outdated"
        case .sudoersPermissionMissing:
            return "sudoers_permission_missing"
        case .legacySudoersPermissionPresent:
            return "legacy_sudoers_permission_present"
        case .unknownError:
            return "unknown_error"
        }
    }

    private func diagnosticName(for status: AppManagementStatus) -> String {
        switch status {
        case .authorized:
            return "authorized"
        case .denied:
            return "denied"
        case .notDetermined:
            return "not_determined"
        case .unknown:
            return "unknown"
        }
    }

    // MARK: - App Management (TCC) Permission

    private static let tccHandle: UnsafeMutableRawPointer? = {
        dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
    }()

    private static let tccPreflight: (@convention(c) (CFString, CFDictionary?) -> Int)? = {
        guard let handle = tccHandle, let sym = dlsym(handle, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(sym, to: (@convention(c) (CFString, CFDictionary?) -> Int).self)
    }()

    private static let tccRequest: (@convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void)? = {
        guard let handle = tccHandle, let sym = dlsym(handle, "TCCAccessRequest") else { return nil }
        return unsafeBitCast(sym, to: (@convention(c) (CFString, CFDictionary?, @escaping (Bool) -> Void) -> Void).self)
    }()

    private static let tccServiceAppBundles = "kTCCServiceSystemPolicyAppBundles" as CFString

    enum AppManagementStatus {
        case authorized, denied, notDetermined, unknown
    }

    func appManagementStatus() -> AppManagementStatus {
        guard Bundle.main.bundlePath.hasPrefix("/Applications/") else { return .authorized }
        guard let preflight = Self.tccPreflight else { return .unknown }

        // 0 = authorized, 1 = denied, 2 = not determined
        switch preflight(Self.tccServiceAppBundles, nil) {
        case 0: return .authorized
        case 1: return .denied
        case 2: return .notDetermined
        default: return .unknown
        }
    }

    // Triggers the system TCC prompt if status is notDetermined.
    func requestAppManagementPermission(completion: @escaping (Bool) -> Void) {
        guard !UIReviewMode.isEnabled else { completion(false); return }
        let context = DiagnosticsContext(operation: .permission)
        let timer = DiagnosticsTimer()
        diagnostics.log(
            .operation,
            phase: "app_management_request.start",
            context: context
        )
        guard let request = Self.tccRequest else {
            diagnostics.log(
                .failure,
                phase: "app_management_request.unavailable",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds
            )
            completion(false)
            return
        }
        request(Self.tccServiceAppBundles, nil) { granted in
            DiagnosticsLogger.shared.log(
                granted ? .operation : .failure,
                phase: "app_management_request.completed",
                context: context,
                durationMilliseconds: timer.elapsedMilliseconds,
                details: ["granted": String(granted)]
            )
            DispatchQueue.main.async { completion(granted) }
        }
    }
}

extension LaunchPadManagerDBHelper.AppInfo: @retroactive Identifiable {
    public var id: URL {
        url
    }
}

private extension SetupStatus {
    var isDiagnosticsReady: Bool {
        if case .completed = self {
            return true
        }
        return false
    }
}

extension String {
    var shellEscaped: String {
        self.replacingOccurrences(of: "'", with: "'\\''")
    }
}
