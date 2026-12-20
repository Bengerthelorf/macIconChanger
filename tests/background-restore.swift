import Foundation

struct AppItem {
    let name: String
}

enum DiagnosticsSource: Equatable {
    case appUpdate
}

enum FixtureError: Error {
    case missingIcon
}

@MainActor
final class IconManager {
    var calls: [String] = []

    func restoreCachedIcon(
        for app: AppItem,
        allowRepair: Bool,
        refreshDock: Bool,
        source: DiagnosticsSource
    ) async throws -> Bool {
        precondition(!allowRepair && !refreshDock && source == .appUpdate)
        return try await restoreCachedIcon(for: app, refreshDock: refreshDock)
    }

    func restoreCachedIcon(for app: AppItem, refreshDock: Bool) async throws -> Bool {
        precondition(!refreshDock)
        calls.append(app.name)
        switch app.name {
        case "Broken": throw FixtureError.missingIcon
        case "No Eligible Icon": return false
        case "Stop":
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        default: return true
        }
    }
}

enum SystemAppearanceMonitor {
    static func readAppearance() -> IconAppearance { .dark }
}

@MainActor
final class CacheSelectionHarness {
    struct Item {
        let appName: String
        let appPath: String
    }

    let iconManager = IconManager()
    var items: [Item] = []
    var total = 0, completed = 0, currentAppName = ""

    func appItem(path: String, name: String) throws -> AppItem { AppItem(name: name) }

    func restore(item: Item, appearance: IconAppearance) async throws {
        iconManager.calls.append("\(item.appName) \(appearance.rawValue)")
    }

    func run(_ names: [String]) async throws -> IconManager.RestoreResult {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var targets = Set<IconCacheSelectionTarget>()
        for name in names {
            let url = root.appendingPathComponent(name)
            if name != "Missing" {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            }
            items.append(Item(appName: name, appPath: url.path))
            if name == "Pair" {
                targets.insert(.appearance(url.path, .light))
                targets.insert(.appearance(url.path, .dark))
            } else {
                targets.insert(.application(url.path))
            }
        }
        return await restoreSelected(targets)
    }
}

struct TestLogger {
    func error(_ message: String) {}
}

@MainActor
enum DockRefreshService {
    static var calls = 0

    static func refreshTwice() async -> Bool {
        calls += 1
        return true
    }
}

enum UNNotificationSound {
    case `default`
}

final class UNMutableNotificationContent {
    var title = ""
    var body = ""
    var sound: UNNotificationSound?
}

struct UNNotificationRequest {
    let identifier: String
    let content: UNMutableNotificationContent
    let trigger: String?
}

@MainActor
final class UNUserNotificationCenter {
    private static let instance = UNUserNotificationCenter()
    var requests: [UNNotificationRequest] = []

    static func current() -> UNUserNotificationCenter { instance }

    func add(_ request: UNNotificationRequest, completionHandler: (Error?) -> Void) {
        requests.append(request)
        completionHandler(nil)
    }
}

@main
enum BackgroundRestoreTests {
    @MainActor
    static func main() async throws {
        let harness = BackgroundRestoreHarness()
        let result = await harness.restoreUpdatedApps([
            AppItem(name: "Broken"),
            AppItem(name: "Healthy"),
            AppItem(name: "No Eligible Icon"),
        ])
        guard harness.iconManager.calls == ["Broken", "Healthy", "No Eligible Icon"] else {
            fail("every updated app must receive its own restoration attempt")
        }
        guard result.restored == 1,
              result.failed.count == 1,
              result.failed.first?.0 == "Broken",
              result.failed.first?.1 is FixtureError else {
            fail("batch counts must distinguish a success, a failure, and an ineligible icon")
        }
        guard DockRefreshService.calls == 1 else {
            fail("a successful batch must refresh the Dock once")
        }

        DockRefreshService.calls = 0
        let unsuccessfulHarness = BackgroundRestoreHarness()
        let unsuccessfulResult = await unsuccessfulHarness.restoreUpdatedApps([
            AppItem(name: "Broken"),
            AppItem(name: "No Eligible Icon"),
        ])
        guard unsuccessfulResult.restored == 0,
              unsuccessfulResult.failed.count == 1,
              unsuccessfulHarness.iconManager.calls == ["Broken", "No Eligible Icon"],
              DockRefreshService.calls == 0 else {
            fail("failed and ineligible icons must not count as restored or refresh the Dock")
        }

        let emptyResult = await BackgroundRestoreHarness().restoreUpdatedApps([])
        guard emptyResult.restored == 0,
              emptyResult.failed.isEmpty,
              DockRefreshService.calls == 0 else {
            fail("an empty update batch must have no side effects")
        }

        let center = UNUserNotificationCenter.current()
        harness.showUpdateNotification(restored: 0, failed: 0)
        harness.showRestoreNotification(result: IconManager.RestoreResult())
        guard center.requests.isEmpty else {
            fail("an empty restore result must not produce a success notification")
        }

        harness.showUpdateNotification(restored: 2, failed: 3)
        guard let updateNotification = center.requests.last?.content,
              updateNotification.title == "Icon Restoration Failed",
              updateNotification.body.contains("2 updated app(s)"),
              updateNotification.body.contains("3 failed") else {
            fail("update notifications must report actual successes and failures")
        }

        var partialResult = IconManager.RestoreResult()
        partialResult.restored = 2
        partialResult.skippedNotInstalled = 5
        partialResult.failed = (1...3).map { ("Broken \($0)", FixtureError.missingIcon) }
        harness.showRestoreNotification(result: partialResult)
        guard center.requests.count == 2,
              let restoreNotification = center.requests.last?.content,
              restoreNotification.title == "Icon Restoration Failed",
              restoreNotification.body.contains("2 icons restored"),
              restoreNotification.body.contains("5 skipped"),
              restoreNotification.body.contains("3 failed") else {
            fail("scheduled restore notifications must retain partial results")
        }
        print("PASS: background app restore continues after failures and reports actual successes")

        let selected = CacheSelectionHarness()
        let summary = try await selected.run(["Missing", "Broken", "Pair", "No Eligible Icon", "Healthy"])
        guard summary.skippedNoEligibleIcon == 1, summary.skippedNotInstalled == 1,
              summary.restored == 2, summary.failed.count == 1,
              summary.summary.contains("2 icons restored."), summary.summary.contains("1 failed."),
              summary.summary.contains("1 skipped (no applicable icon)."),
              summary.summary.contains("1 skipped (app not installed)."),
              summary.details.contains("Broken:"), !summary.summary.contains("Broken:"),
              selected.total == 5, selected.completed == 5,
              selected.iconManager.calls == ["Broken", "Pair dark", "No Eligible Icon", "Healthy"],
              DockRefreshService.calls == 1 else {
            fail("selected restore must report real outcomes and write at most one appearance per app")
        }
        let stopped = CacheSelectionHarness()
        let partial = try await Task { @MainActor in
            try await stopped.run(["Stop", "After Stop"])
        }.value
        guard stopped.iconManager.calls == ["Stop"], partial.restored == 1, stopped.completed == 1 else {
            fail("Cancel must let the current app finish and skip subsequent writes")
        }
        print("PASS: cache selection handles skips, errors, two-slot selection and cancellation")
    }

    private static func fail(_ message: String) -> Never {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}
