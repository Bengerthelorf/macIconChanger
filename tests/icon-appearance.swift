import Foundation

private func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: String
) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@main
struct IconAppearancePolicyTests {
    static func main() {
        let appPath = "/Applications/Test.app"
        let lightFileName = "11111111-1111-1111-1111-111111111111.png"
        let darkFileName = "22222222-2222-2222-2222-222222222222.png"
        var configuration = AppearanceIconConfiguration(
            appPath: appPath,
            appName: "Test",
            lightIconFileName: lightFileName,
            darkIconFileName: darkFileName,
            lastAppliedAppearance: nil,
            updatedAt: Date()
        )

        expect(
            IconAppearancePolicy.iconFileName(
                for: .light,
                configuration: configuration,
                switchingEnabled: false
            ) == nil,
            "disabled switching must not choose an icon"
        )
        expect(
            IconAppearancePolicy.iconFileName(
                for: .dark,
                configuration: configuration,
                switchingEnabled: true
            ) == darkFileName,
            "complete configuration should choose the current appearance icon"
        )

        configuration.lastAppliedAppearance = .dark
        expect(
            IconAppearancePolicy.iconFileName(
                for: .dark,
                configuration: configuration,
                switchingEnabled: true
            ) == nil,
            "already-applied appearance must not be applied again"
        )

        configuration.lightIconFileName = nil
        configuration.lastAppliedAppearance = nil
        expect(
            IconAppearancePolicy.iconFileName(
                for: .dark,
                configuration: configuration,
                switchingEnabled: true
            ) == nil,
            "incomplete Light/Dark pair must pause switching"
        )

        configuration.lightIconFileName = "../../Documents/private.png"
        expect(
            configuration.fileName(for: .light) == nil && configuration.isEmpty == false,
            "appearance icon paths outside the managed UUID namespace must be rejected"
        )
        configuration.darkIconFileName = "../dark.png"
        expect(
            configuration.isEmpty,
            "configuration with no valid managed icon files must be treated as empty"
        )

        var selection: Set<IconCacheSelectionTarget> = []
        selection = IconAppearancePolicy.toggling(
            .appearance(appPath, .light),
            in: selection
        )
        selection = IconAppearancePolicy.toggling(
            .appearance(appPath, .dark),
            in: selection
        )
        expect(
            selection == [
                .appearance(appPath, .light),
                .appearance(appPath, .dark)
            ],
            "Light and Dark slots should be independently selectable"
        )

        let secondPath = "/Applications/Second.app"
        let thirdPath = "/Applications/Third.app"
        let mixedSelection = selection.union([.application(secondPath), .appearance(thirdPath, .dark)])
        for appearance in IconAppearance.allCases {
            expect(
                IconAppearancePolicy.restoreTargets(
                    for: [thirdPath, appPath, secondPath, "/Applications/Other.app"],
                    selection: mixedSelection,
                    currentAppearance: appearance
                ) == [.appearance(thirdPath, .dark), .appearance(appPath, appearance), .application(secondPath)],
                "restore in visible order and resolve two slots to the active appearance only once"
            )
        }

        selection = IconAppearancePolicy.toggling(.application(appPath), in: selection)
        expect(
            selection == [.application(appPath)],
            "selecting the application should replace its slot selections"
        )

        selection = IconAppearancePolicy.toggling(
            .appearance(appPath, .light),
            in: selection
        )
        expect(
            selection == [.appearance(appPath, .light)],
            "selecting a slot should replace the whole-application selection"
        )

        var completeConfiguration = configuration
        completeConfiguration.lightIconFileName = lightFileName
        completeConfiguration.darkIconFileName = darkFileName
        expect(
            IconAppearancePolicy.restoreChoice(
                configuration: completeConfiguration,
                normalIconAvailable: true,
                switchingEnabled: true,
                currentAppearance: .dark
            ) == .appearance(.dark),
            "appearance icon should win over normal cache while switching is enabled"
        )
        expect(
            IconAppearancePolicy.restoreChoice(
                configuration: completeConfiguration,
                normalIconAvailable: true,
                switchingEnabled: false,
                currentAppearance: .dark
            ) == .normal,
            "normal cache should be used while appearance switching is disabled"
        )
        expect(
            IconAppearancePolicy.restoreChoice(
                configuration: completeConfiguration,
                normalIconAvailable: false,
                switchingEnabled: false,
                currentAppearance: .dark
            ) == .none,
            "restore should skip apps without an eligible icon"
        )

        expect(
            IconAppearancePolicy.shouldAcknowledgeAppUpdate(
                after: .appearance(.dark),
                hasCachedMetadata: true
            ),
            "appearance restores must advance cached app update metadata"
        )
        expect(
            IconAppearancePolicy.shouldAcknowledgeAppUpdate(
                after: .normal,
                hasCachedMetadata: true
            ),
            "normal restores must advance cached app update metadata"
        )
        expect(
            !IconAppearancePolicy.shouldAcknowledgeAppUpdate(
                after: .none,
                hasCachedMetadata: true
            ),
            "skipped restores must not advance cached app update metadata"
        )

        expect(RestoreDefaultErrorPolicy.isSystemApp("/System/Applications/Utilities/Terminal.app"), "recognize system utilities")
        for path in ["/Applications/Pages.app", "/System/Volumes/Data/Applications/Example.app",
                     "/System/Applications", "/Users/test/System/Applications/Copied.app"] {
            expect(!RestoreDefaultErrorPolicy.isSystemApp(path), "avoid system warnings for regular targets")
        }
        let permissionMessage = RestoreDefaultErrorPolicy.friendlyMessage(
            "Failed to remove custom icon file: You don’t have permission."
        )
        for raw in [
            "Operation not permitted", "EPERM", "Failed to create resource fork", "Read-only file system",
            "fileicon: ERROR: Cannot modify '/System/Applications/Mail.app': you do not have write permissions.",
            "Administrator approval failed: execution error: Permission denied (1)",
            "ERROR: privileged app target is outside an approved application directory."
        ] {
            let message = RestoreDefaultErrorPolicy.friendlyMessage(raw, appPath: "/System/Applications/Mail.app")
            expect(message.contains("system app"), "protected system apps must not suggest a repeated helper repair")
        }
        let writableVolume = RestoreDefaultErrorPolicy.friendlyMessage("Permission denied", appPath: "/System/Volumes/Data/Applications/Test.app")
        expect(writableVolume.contains("App Management"), "data volume apps must retain the ordinary access guidance")
        let missingPath = "/Applications/Read-only.app"
        let missingMessage = "ERROR: APP_PATH does not exist: \(missingPath)"
        let imageMessage = RestoreDefaultErrorPolicy.friendlyMessage(
            "ERROR: IMAGE_PATH does not exist or is not a file: /tmp/icon_123.png", appPath: "/Applications/Example.app"
        )
        expect(imageMessage.contains("prepared icon") && !imageMessage.contains("/tmp/"),
               "a failed helper transfer must not imply the user's source has disappeared")
        expect(RestoreDefaultErrorPolicy.friendlyMessage(missingMessage, appPath: missingPath) == missingMessage,
               "the target's name must not be used to classify helper errors")
        for raw in [
            "Background automation is paused until permanent helper permission is repaired.",
            "This application needs to repair permissions.",
            "ERROR: APP_PATH does not exist: /Applications/Permissions.app"
        ] {
            expect(RestoreDefaultErrorPolicy.friendlyMessage(raw, appPath: "/System/Applications/Mail.app") == raw,
                   "the word permission alone must not be mistaken for a target write error")
        }
        let diskMessage = RestoreDefaultErrorPolicy.friendlyMessage("Read-only file system", appPath: "/Applications/Safari.app")
        expect(diskMessage.contains("read-only"), "read-only targets outside /System need accurate guidance")
        expect(RestoreDefaultErrorPolicy.friendlyMessage("Administrator approval was canceled.", appPath: "/System/Applications/Mail.app").contains("canceled"), "cancellation must not be mislabeled as OS protection")
        expect(
            !permissionMessage.localizedCaseInsensitiveContains("closing"),
            "permission failures must not falsely claim that the app is running"
        )

        print("Icon appearance policy tests passed")
    }
}
