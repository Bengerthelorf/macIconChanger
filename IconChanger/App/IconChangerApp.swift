//
//  IconChangerApp.swift
//  IconChanger
//

import SwiftUI
import Sparkle

@main
struct IconChangerApp: App {
    @StateObject var folderPermission = FolderPermission.shared
    @FocusedValue(\.showFileIcons) private var showFileIcons
    @FocusedValue(\.focusIconSearch) private var focusIconSearch
    private let updaterDelegate = UpdaterDelegate()
    private let updaterController: SPUStandardUpdaterController

    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var backgroundService = BackgroundService.shared
    @StateObject private var cliManager = CLIManager.shared

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--install-cli") {
            Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                CLIManager.shared.installCLI()
            }
        }

        AppPaths.migrateLegacyDirectoryIfNeeded()
        // Start discovery while the first window and its setup check are prepared.
        IconManager.shared.refreshOnAppearance()

        updaterController = SPUStandardUpdaterController(startingUpdater: !UIReviewMode.isEnabled, updaterDelegate: updaterDelegate, userDriverDelegate: nil)
        APIKeyManager.migrateIfNeeded()
        migrateAPIKeyToKeychain()
        setupDefaultAliasNames()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: (folderPermission.hasPermission || UIReviewMode.isEnabled) ? 900 : 500,
                       minHeight: (folderPermission.hasPermission || UIReviewMode.isEnabled) ? 550 : 300)
                .animation(.easeInOut, value: folderPermission.hasPermission)
                .onAppear {
                    if !UIReviewMode.isEnabled {
                        cliManager.checkInstallation()
                        ConfigManager.shared.checkForCLIImports()
                    }
                    let saved = AppAppearance(rawValue: UserDefaults.standard.string(forKey: "appAppearance") ?? "") ?? .system
                    AppAppearance.apply(saved)
                }
        }
        .commands {
            SidebarCommands()
            CommandGroup(after: .newItem) {
                Button("Change File Icons…") { showFileIcons?() }
                    .disabled(showFileIcons == nil)
            }
            CommandGroup(after: .textEditing) {
                if #available(macOS 15, *) {
                    Button("Search apps and folders") { focusIconSearch?() }
                        .keyboardShortcut("f", modifiers: .command)
                        .disabled(focusIconSearch == nil)
                }
            }
            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: updaterController.updater)
            }

            CommandGroup(after: .windowSize) {
                Menu("Background Service") {
                    Toggle("Run in Background", isOn: $backgroundService.runInBackground)
                        .onChange(of: backgroundService.runInBackground) { newValue in
                            if newValue {
                                backgroundService.startBackgroundService()
                            } else {
                                backgroundService.stopBackgroundService()
                            }
                        }

                    if backgroundService.runInBackground {
                        Divider()

                        Button("Restore All Cached Icons") {
                            Task { @MainActor in
                                do {
                                    let result = try await IconManager.shared.restoreAllCachedIcons()
                                    let alert = NSAlert()
                                    alert.alertStyle = .informational
                                    alert.messageText = result.failed.isEmpty
                                        ? NSLocalizedString("Restore Complete", comment: "")
                                        : NSLocalizedString("Icon Restoration Failed", comment: "")
                                    alert.informativeText = result.details
                                    alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
                                    alert.runModal()
                                } catch {
                                    let alert = NSAlert()
                                    alert.alertStyle = .critical
                                    alert.messageText = NSLocalizedString("Error Restoring Icons", comment: "")
                                    alert.informativeText = error.localizedDescription
                                    alert.addButton(withTitle: NSLocalizedString("OK", comment: ""))
                                    alert.runModal()
                                }
                            }
                        }

                        Divider()

                        Toggle("Show in Menu Bar", isOn: $backgroundService.showInMenuBar)
                            .disabled(!backgroundService.runInBackground)

                        Toggle("Show in Dock", isOn: $backgroundService.showInDock)
                            .disabled(!backgroundService.runInBackground)
                    }
                }
            }

            CommandGroup(replacing: .help) {
                Button("IconChanger Help") {
                    if let url = URL(string: "https://app.snaix.homes/iconchanger/") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .keyboardShortcut("?", modifiers: .command)
            }

            CommandGroup(after: .appSettings) {
                Menu("Command Line Tool") {
                    if cliManager.isInstalled {
                        Button("Uninstall CLI Tool") {
                            cliManager.uninstallCLI()
                        }
                    } else {
                        Button("Install CLI Tool") {
                            cliManager.installCLI()
                        }
                    }
                }
            }
        }

        Settings {
            SettingsView(updater: updaterController.updater)
        }
        .windowResizability(.contentSize)
    }

    private func migrateAPIKeyToKeychain() {
        let defaults = UserDefaults.standard
        if let key = defaults.string(forKey: "apiKey"), !key.isEmpty {
            KeychainHelper.save(key: "apiKey", value: key)
            defaults.removeObject(forKey: "apiKey")
        }
    }
}
