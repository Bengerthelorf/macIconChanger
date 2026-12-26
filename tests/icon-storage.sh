#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(mktemp -d "${TMPDIR:-/tmp}/iconchanger-storage.XXXXXX")"
trap 'rm -rf "$root"' EXIT

# Keep the real encoder, apply transaction and stores. Only the privileged
# helper and app UI dependencies are replaced in this disposable executable.
{
    cat <<'SWIFT'
import AppKit
import os
struct AppItem { let url: URL; let name: String }
struct AppIconCache {
    static let shared = AppIconCache()
    func remove(for url: URL) {}
}
enum Injected: Error { case rejected }
final class IconManager {
    private let logger = Logger(subsystem: "local.tests", category: "storage")
    private let diagnostics = DiagnosticsLogger.shared
    private var iconRefreshTrigger = UUID()
    var receivedURL: URL?
    var reject = false

    private func ensureSetupCompleted(for app: AppItem) throws {}
    private func auditLog(operation: String, appName: String, appPath: String) {}
    private func runHelperTool(appPath: String, imagePath: String, diagnosticsContext: DiagnosticsContext) throws {
        receivedURL = URL(fileURLWithPath: imagePath)
        precondition(NSImage(contentsOfFile: imagePath)?.isValid == true)
        if reject { throw Injected.rejected }
    }
SWIFT
    sed -n '/^    enum ImageSaveError:/,/^    private func ensureSetupCompleted(allowRepair:/{
        /private func ensureSetupCompleted(allowRepair:/!p
    }' IconChanger/Services/IconManager.swift
    sed -n '/^    func setImage(/,/^    func setIconWithoutCaching(/{
        /func setIconWithoutCaching(/!p
    }' IconChanger/Services/IconManager.swift
    echo '}'
} > "$root/Fixture.swift"

swiftc -swift-version 5 \
    IconChanger/Services/{BackgroundSchedulePolicy,IconAppearancePolicy,IconCache,IconInteractionPolicy,IconHistoryManager,IconFavoriteManager}.swift \
    IconChanger/Extensions/URL+Universal.swift IconChanger/Utilities/DiagnosticsLogger.swift \
    "$root/Fixture.swift" tests/icon-storage.swift -o "$root/${root##*/}"

HOME="$root" CFFIXED_USER_HOME="$root" "$root/${root##*/}" "$root"
