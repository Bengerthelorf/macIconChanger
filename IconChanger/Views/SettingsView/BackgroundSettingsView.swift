//
//  BackgroundSettingsView.swift
//  IconChanger
//

import SwiftUI
import ServiceManagement

struct BackgroundSettingsView: View {
    @StateObject private var setupMonitor = SetupMonitor.shared
    @StateObject private var backgroundService = BackgroundService.shared
    @StateObject private var appearanceSwitchService = IconAppearanceSwitchService.shared

    private let intervalOptions: [(Int, LocalizedStringKey)] = [
        (1, "Every Hour"),
        (3, "Every 3 Hours"),
        (6, "Every 6 Hours"),
        (12, "Every 12 Hours"),
        (24, "Every Day"),
        (48, "Every 2 Days"),
        (72, "Every 3 Days"),
        (0, "Custom...")
    ]

    private let checkIntervalOptions: [(Int, LocalizedStringKey)] = [
        (5, "Every 5 Minutes"),
        (15, "Every 15 Minutes"),
        (30, "Every 30 Minutes"),
        (60, "Every Hour"),
        (120, "Every 2 Hours"),
        (0, "Custom...")
    ]

    private enum IntervalEditor: String, Identifiable {
        case restore, check
        var id: String { rawValue }
    }

    @State private var intervalEditor: IntervalEditor?
    @State private var intervalInput = ""
    @FocusState private var editingInterval: Bool

    private var usesCustomRestoreInterval: Bool {
        backgroundService.useCustomScheduledRestoreInterval ||
            !intervalOptions.contains { $0.0 == backgroundService.scheduledRestoreInterval }
    }

    private func editInterval(_ editor: IntervalEditor) {
        let value: Int
        if editor == .restore {
            value = usesCustomRestoreInterval
                ? backgroundService.getActiveRestoreInterval()
                : backgroundService.customScheduledRestoreInterval
        } else {
            value = backgroundService.autoRestoreCheckInterval
        }
        intervalInput = String(value)
        intervalEditor = editor
    }

    var body: some View {
        Form {
            Section {
                Toggle("Launch at Login", isOn: Binding(
                    get: { backgroundService.launchAtLogin },
                    set: backgroundService.setLaunchAtLogin
                ))
                .disabled(backgroundService.loginItemNeedsApproval)

                if backgroundService.loginItemNeedsApproval {
                    Label("Allow IconChanger in Login Items to launch it at login.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Button("Open System Settings") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                } else if let error = backgroundService.loginItemError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }

                if backgroundService.launchAtLogin {
                    Picker("Launch Behavior", selection: $backgroundService.launchBehavior) {
                        Text("Open Main Window").tag(BackgroundService.LaunchBehavior.openWindow)
                        Text("Start Hidden").tag(BackgroundService.LaunchBehavior.hidden)
                    }

                    if backgroundService.launchBehavior == .hidden && !backgroundService.runInBackground {
                        Label("\"Start Hidden\" requires \"Run in Background\" to be enabled.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
            } header: {
                Label("Login", systemImage: "power")
            }

            Section {
                Toggle("Run in Background", isOn: $backgroundService.runInBackground)
                    .onChange(of: backgroundService.runInBackground) { newValue in
                        if newValue {
                            backgroundService.startBackgroundService()
                        } else {
                            backgroundService.stopBackgroundService()
                        }
                    }
            } header: {
                Label("Background Service", systemImage: "clock.arrow.circlepath")
            }

            Section {
                Toggle(
                    "Switch Icons with System Appearance",
                    isOn: $backgroundService.enableAppearanceIconSwitching
                )

                if appearanceSwitchService.isSwitching {
                    LabeledContent("Status") {
                        Label("Switching icons…", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundColor(.secondary)
                    }
                } else if appearanceSwitchService.failedApplicationCount > 0 {
                    LabeledContent("Status") {
                        Label(
                            "\(appearanceSwitchService.failedApplicationCount) failed",
                            systemImage: "exclamationmark.triangle"
                        )
                        .foregroundColor(.orange)
                    }
                }
            } header: {
                Label("Icon Appearance", systemImage: "circle.lefthalf.filled")
            } footer: {
                SettingsFooter {
                    Text("Apps with both Light and Dark icons switch automatically while IconChanger is running. The Dock refreshes after a successful switch.")
                }
            }

            if backgroundService.runInBackground {
                Section {
                    Toggle("Show in Menu Bar", isOn: $backgroundService.showInMenuBar)
                    Toggle("Show in Dock", isOn: $backgroundService.showInDock)
                } header: {
                    Label("App Visibility", systemImage: "eye")
                }

                Section {
                    Toggle("Restore Icons on Schedule", isOn: $backgroundService.enableScheduledRestore)

                    if backgroundService.enableScheduledRestore {
                        Picker("Interval", selection: Binding(
                            get: {
                                usesCustomRestoreInterval ? 0 : backgroundService.scheduledRestoreInterval
                            },
                            set: { newValue in
                                if newValue == 0 {
                                    editInterval(.restore)
                                } else {
                                    backgroundService.scheduledRestoreInterval = newValue
                                    backgroundService.useCustomScheduledRestoreInterval = false
                                }
                            }
                        )) {
                            ForEach(intervalOptions, id: \.0) { option in
                                Text(option.1).tag(option.0)
                            }
                        }

                        if usesCustomRestoreInterval {
                            LabeledContent("Custom Interval") {
                                HStack(spacing: 6) {
                                    Text(backgroundService.formatInterval(backgroundService.getActiveRestoreInterval()))
                                        .foregroundColor(.blue)
                                    Button {
                                        editInterval(.restore)
                                    } label: {
                                        Image(systemName: "pencil.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Set Custom Restoration Interval")
                                    .accessibilityLabel("Set Custom Restoration Interval")
                                }
                            }
                        }

                        if backgroundService.lastScheduledRestore != Date.distantPast {
                            LabeledContent("Last Restore") {
                                Text(formatDate(backgroundService.lastScheduledRestore))
                                    .foregroundColor(.secondary)
                            }
                        }

                        LabeledContent("Next Restore") {
                            if let next = backgroundService.nextScheduledRestore {
                                Text(formatDate(next)).foregroundStyle(.secondary)
                            } else {
                                Text("Not scheduled").foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Label("Scheduled Restoration", systemImage: "calendar.badge.clock")
                }

                Section {
                    Toggle("Restore Icons When Apps Update", isOn: $backgroundService.enableAutoRestoreOnUpdate)

                    if backgroundService.enableAutoRestoreOnUpdate {
                        Picker("Check Interval", selection: Binding(
                            get: {
                                checkIntervalOptions.contains(where: { $0.0 == backgroundService.autoRestoreCheckInterval }) ?
                                backgroundService.autoRestoreCheckInterval : 0
                            },
                            set: { newValue in
                                if newValue == 0 {
                                    editInterval(.check)
                                } else {
                                    backgroundService.autoRestoreCheckInterval = newValue
                                }
                            }
                        )) {
                            ForEach(checkIntervalOptions, id: \.0) { option in
                                Text(option.1).tag(option.0)
                            }
                        }

                        if !checkIntervalOptions.dropLast().contains(where: { $0.0 == backgroundService.autoRestoreCheckInterval }) {
                            LabeledContent("Custom Interval") {
                                HStack(spacing: 6) {
                                    Text(backgroundService.formatMinuteInterval(backgroundService.autoRestoreCheckInterval))
                                        .foregroundColor(.blue)
                                    Button {
                                        editInterval(.check)
                                    } label: {
                                        Image(systemName: "pencil.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Set Custom Check Interval")
                                    .accessibilityLabel("Set Custom Check Interval")
                                }
                            }
                        }

                        if backgroundService.lastUpdateCheck != Date.distantPast {
                            LabeledContent("Last Check") {
                                Text(formatDate(backgroundService.lastUpdateCheck))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                } header: {
                    Label("App Update Detection", systemImage: "arrow.triangle.2.circlepath")
                } footer: {
                    SettingsFooter {
                        if backgroundService.enableAutoRestoreOnUpdate {
                            Text("The app will monitor your cached applications for updates and automatically restore their custom icons when updates are detected.")
                        }
                    }
                }

                Section {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Image(systemName: setupMonitor.health.statusSymbolName)
                                .foregroundColor(setupMonitor.health.backgroundAutomationAvailable ? .green : .orange)
                            Text(setupMonitor.health.backgroundAutomationAvailable ? NSLocalizedString("Running", comment: "Service status") : setupMonitor.health.statusDescription)
                                .foregroundColor(.secondary)
                        }
                    } label: {
                        Text("Service Status")
                    }

                    if IconCacheManager.shared.getCachedIconsCount() > 0 {
                        LabeledContent("Cached Icons") {
                            Text("\(IconCacheManager.shared.getCachedIconsCount()) ready for restoration")
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { backgroundService.refreshLoginItemStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            backgroundService.refreshLoginItemStatus()
        }
        .sheet(item: $intervalEditor) { editor in
            customIntervalDialog(editor)
        }
    }

    private func customIntervalDialog(_ editor: IntervalEditor) -> some View {
        let restore = editor == .restore
        let value = restore
            ? BackgroundSchedulePolicy.validRestoreInterval(intervalInput)
            : BackgroundSchedulePolicy.validCheckInterval(intervalInput)
        let range: LocalizedStringKey = restore ? "1–8,760 hours" : "1–525,600 minutes"
        let unit: LocalizedStringKey = restore ? "Hours" : "Minutes"
        let title: LocalizedStringKey = restore ? "Set Custom Restoration Interval" : "Set Custom Check Interval"
        let instruction: LocalizedStringKey = restore
            ? "Enter a custom interval (in hours) for automatic icon restoration."
            : "Enter a custom interval (in minutes) for checking app updates."
        let suffix: LocalizedStringKey = restore ? "hours" : "minutes"
        return VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.headline)
            Text(instruction).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField(unit, text: $intervalInput)
                        .frame(width: 105)
                        .textFieldStyle(.roundedBorder)
                        .focused($editingInterval)
                        .accessibilityLabel(Text(unit))
                        .accessibilityHint(Text(range))
                    Text(suffix)
                }
                if value == nil {
                    Label(range, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .font(.callout)
                } else {
                    Text(range).font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { intervalEditor = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let value else { return }
                    if restore {
                        backgroundService.customScheduledRestoreInterval = value
                        backgroundService.useCustomScheduledRestoreInterval = true
                    } else {
                        backgroundService.autoRestoreCheckInterval = value
                    }
                    intervalEditor = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(value == nil)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { editingInterval = true }
    }

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private func formatDate(_ date: Date) -> String {
        Self.shortDateFormatter.string(from: date)
    }
}
