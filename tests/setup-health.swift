import Foundation

@main
enum SetupHealthTests {
    static func main() {
        assertEqual(HelperInstallationError.failure(stderr: "执行错误：用户取消。 (-128)"), .cancelled)
        assertEqual(HelperInstallationError.failure(stderr: "User canceled."), .cancelled)
        assertEqual(HelperInstallationError.failure(stderr: "cp: /tmp/File-128: Permission denied"), .failed)
        assertEqual(HelperInstallationError.failure(stderr: ""), .failed)
        assertTrue(
            HelperInstallationError.missingResources.localizedDescription != HelperInstallationError.failed.localizedDescription,
            "a missing bundled helper requires different guidance than a rejected install"
        )
        assertEqual(SetupHealth.ready.statusSymbolName, "app.badge.checkmark.fill")
        assertEqual(SetupHealth.manualMode.statusSymbolName, "exclamationmark.triangle.fill")
        assertFalse(
            SetupHealth.checking.needsAttention,
            "checking is a transient state, not a failure"
        )
        assertTrue(
            SetupHealth.outdatedHelperFiles.needsAttention,
            "outdated privileged helpers require user attention"
        )
        assertTrue(
            SetupHealth.needsLegacyPermissionCleanup.needsAttention,
            "a legacy user-writable sudoers rule requires explicit cleanup"
        )
        assertTrue(
            SetupHealth.ready.backgroundAutomationAvailable,
            "healthy setup enables background automation"
        )
        assertFalse(
            SetupHealth.manualMode.backgroundAutomationAvailable,
            "manual mode must pause root-required background automation"
        )

        assertTrue(SetupHealth.manualMode.allowsIconBrowsing, "manual mode must retain the same browsing view")
        assertFalse(SetupHealth.needsAppManagementPermission.allowsIconBrowsing, "missing app management permission blocks changes")
        assertFalse(SetupHealth.appManagementDenied.backgroundAutomationAvailable, "denied management must pause automation")
        assertTrue(SetupHealth.appManagementDenied.needsAttention, "a refusal should direct the user to System Settings")
        assertFalse(SetupHealth.appManagementDenied == .needsAppManagementPermission, "denied and not determined need different actions")
        assertEqual(SetupHealth.ready.permissionStatusTitle, NSLocalizedString("Ready", comment: ""))
        assertEqual(SetupHealth.checking.permissionStatusTitle, NSLocalizedString("Checking…", comment: ""))
        assertFalse(SetupHealth.missingHelperFiles(["helper.sh"]).permissionStatusTitle == SetupHealth.ready.permissionStatusTitle, "missing helpers must never be displayed as ready")

        var queue = SetupCheckQueue()
        assertTrue(queue.request(), "the first request starts a check")
        assertFalse(queue.request(), "in-flight requests queue a fresh check")
        assertTrue(queue.finish(), "a state change during a check requires a new snapshot")
        assertTrue(queue.request(), "the queued check can start")
        assertFalse(queue.finish(), "the latest result can be published when no recheck is pending")

        let contentViewSource = try! String(
            contentsOfFile: "IconChanger/App/ContentView.swift",
            encoding: .utf8
        )
        precondition(
            contentViewSource.contains(".onChange(of: setupMonitor.health)"),
            "manual mode alerts must observe the shared health state instead of relying on one check completion"
        )
        precondition(
            contentViewSource.contains(
                "presentManualModeAlertIfNeeded(setupMonitor.health)"
            ),
            "manual mode must also be presented when the view appears after health was already published"
        )

        assertTrue(
            SetupNotificationPolicy.shouldNotify(
                previousReady: nil,
                current: .needsFolderPermission,
                launchedHidden: true
            ),
            "a hidden launch must notify when setup needs attention"
        )

        assertFalse(
            SetupNotificationPolicy.shouldNotify(
                previousReady: nil,
                current: .needsFolderPermission,
                launchedHidden: false
            ),
            "a visible first-run setup screen should not also notify"
        )

        assertTrue(
            SetupNotificationPolicy.shouldNotify(
                previousReady: true,
                current: .outdatedHelperFiles,
                launchedHidden: false
            ),
            "a regression from a previously healthy setup should notify"
        )

        assertFalse(
            SetupNotificationPolicy.shouldNotify(
                previousReady: true,
                current: .ready,
                launchedHidden: true
            ),
            "a healthy setup must never post an attention notification"
        )

        print("PASS: setup health drives menu and notification behavior")
    }

    private static func assertEqual<T: Equatable>(
        _ actual: T,
        _ expected: T
    ) {
        guard actual == expected else {
            fputs("FAIL: expected \(expected), got \(actual)\n", stderr)
            exit(1)
        }
    }

    private static func assertTrue(_ value: Bool, _ message: String) {
        guard value else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func assertFalse(_ value: Bool, _ message: String) {
        assertTrue(!value, message)
    }
}
