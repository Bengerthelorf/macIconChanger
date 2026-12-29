//
//  DeveloperSettingsView.swift
//  IconChanger
//

import SwiftUI

private struct DeveloperAPIKey: Identifiable {
    let id = UUID()
    var value: String
}

struct DeveloperSettingsView: View {
    @AppStorage("t2e") private var developerModeEnabled = false
    @AppStorage(DiagnosticsSettings.enabled) private var diagnosticsEnabled = false

    @AppStorage(DiagnosticsSettings.recordReplace) private var recordReplace = true
    @AppStorage(DiagnosticsSettings.recordRestore) private var recordRestore = true
    @AppStorage(DiagnosticsSettings.recordRemove) private var recordRemove = true
    @AppStorage(DiagnosticsSettings.recordAppearance) private var recordAppearance = true
    @AppStorage(DiagnosticsSettings.recordSetup) private var recordSetup = true
    @AppStorage(DiagnosticsSettings.recordPermission) private var recordPermission = true
    @AppStorage(DiagnosticsSettings.recordBackground) private var recordBackground = true
    @AppStorage(DiagnosticsSettings.recordDiscovery) private var recordDiscovery = true
    @AppStorage(DiagnosticsSettings.recordCache) private var recordCache = true
    @AppStorage(DiagnosticsSettings.recordNetwork) private var recordNetwork = true

    @AppStorage(DiagnosticsSettings.recordSteps) private var recordSteps = true
    @AppStorage(DiagnosticsSettings.recordPerformance) private var recordPerformance = true
    @AppStorage(DiagnosticsSettings.recordFailures) private var recordFailures = true
    @AppStorage(DiagnosticsSettings.recordSkipped) private var recordSkipped = true

    @AppStorage(DiagnosticsSettings.includeAppNames) private var includeAppNames = true
    @AppStorage(DiagnosticsSettings.includeAppPaths) private var includeAppPaths = true
    @AppStorage(DiagnosticsSettings.includeIconDetails) private var includeIconDetails = false
    @AppStorage(DiagnosticsSettings.includeIconPaths) private var includeIconPaths = false
    @AppStorage(DiagnosticsSettings.includeErrorMessages) private var includeErrorMessages = true
    @AppStorage(DiagnosticsSettings.includeProcessOutput) private var includeProcessOutput = false
    @AppStorage(DiagnosticsSettings.includeSystemInfo) private var includeSystemInfo = true

    @State private var extraAPIKeys: [DeveloperAPIKey] = []
    @State private var newAPIKey = ""
    @State private var keychainError: String?
    @State private var keyTestResults: [UUID: (success: Bool, message: String)] = [:]
    @State private var keyTests: [UUID: Task<Void, Never>] = [:]
    @State private var showDisableConfirmation = false
    @State private var showClearConfirmation = false
    @State private var diagnosticsFileSize: String?
    @State private var hasLogFiles = false
    @State private var recordingSnapshot = false

    var body: some View {
        Form {
            Section {
                Toggle("Enable Diagnostics Log", isOn: $diagnosticsEnabled)
                    .onChange(of: diagnosticsEnabled) { _ in
                        refreshDiagnosticsFileSize()
                    }

                if diagnosticsEnabled {
                    DisclosureGroup("Icon Operations") {
                        Toggle("Icon Replacement", isOn: $recordReplace)
                        Toggle("Cached Icon Restore", isOn: $recordRestore)
                        Toggle("Restore Default Icon", isOn: $recordRemove)
                        Toggle("Automatic Appearance Switching", isOn: $recordAppearance)
                    }

                    DisclosureGroup("Diagnostic Areas") {
                        Toggle("Setup and Helper", isOn: $recordSetup)
                        Toggle("Permissions", isOn: $recordPermission)
                        Toggle("Background and Update Detection", isOn: $recordBackground)
                        Toggle("Application Discovery", isOn: $recordDiscovery)
                        Toggle("Cache and Storage", isOn: $recordCache)
                        Toggle("Network and API", isOn: $recordNetwork)
                    }

                    DisclosureGroup("Event Types") {
                        Toggle("Operation Steps", isOn: $recordSteps)
                        Toggle("Performance Timings", isOn: $recordPerformance)
                        Toggle("Failures", isOn: $recordFailures)
                        Toggle("Skipped Work", isOn: $recordSkipped)
                    }

                    DisclosureGroup("Recorded Data") {
                        Toggle("Application Names", isOn: $includeAppNames)
                        Toggle("Application Paths", isOn: $includeAppPaths)
                        Toggle("Icon Selection Details", isOn: $includeIconDetails)
                        Toggle("Icon File Paths", isOn: $includeIconPaths)
                            .disabled(!includeIconDetails)
                        Toggle("Error Messages", isOn: $includeErrorMessages)
                        Toggle("Helper Process Output", isOn: $includeProcessOutput)
                        Toggle("System and Version Information", isOn: $includeSystemInfo)
                    }
                }

                LabeledContent("Log File") {
                    Text(diagnosticsFileSize ?? NSLocalizedString("No log file yet", comment: "Diagnostics log is absent"))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }

                HStack {
                    Button("Record System Snapshot") { recordSnapshot() }
                        .disabled(!diagnosticsEnabled || !recordSetup || recordingSnapshot || UIReviewMode.isEnabled)
                    if recordingSnapshot { ProgressView().controlSize(.small) }
                }
                if diagnosticsEnabled && !recordSetup {
                    Text("Enable Setup and Helper to record a system snapshot.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Open Log") { openDiagnosticsLog() }
                    Button("Reveal in Finder") { revealDiagnosticsLog() }
                }
                .disabled(diagnosticsFileSize == nil)

                Button("Clear Log", role: .destructive) {
                    showClearConfirmation = true
                }
                .disabled(recordingSnapshot || !hasLogFiles)
                .alert("Clear Diagnostics Log?", isPresented: $showClearConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear", role: .destructive) {
                        DiagnosticsLogger.shared.clear()
                        refreshDiagnosticsFileSize()
                    }
                } message: {
                    Text("This removes the current diagnostics log and its rotated archives.")
                }
            } header: {
                Label("Diagnostics", systemImage: "stethoscope")
            } footer: {
                SettingsFooter {
                    Text(
                        "Diagnostics require both Developer Mode and this switch. Helper output and icon file paths are off by default because they may contain sensitive local information."
                    )
                }
            }

            Section {
                if let keychainError {
                    Text(keychainError).foregroundStyle(.secondary)
                    Button("Retry") { loadExtraKeys(retry: true) }
                }
                ForEach($extraAPIKeys) { $key in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            SecureField("API Key", text: $key.value)
                                .onChange(of: key.value) { _ in
                                    cancelTest(for: key.id)
                                    syncExtraKeys()
                                }
                            Button {
                                testExtraKey(key)
                            } label: {
                                if keyTests[key.id] != nil {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "play.circle")
                                }
                            }
                            .buttonStyle(.borderless)
                            .help("Test API Connection")
                            .accessibilityLabel("Test API Connection")
                            .disabled(IconRemoteRequestPolicy.normalizedAPIKey(key.value) == nil || keyTests[key.id] != nil || UIReviewMode.isEnabled)

                            Button(role: .destructive) {
                                let id = key.id
                                cancelTest(for: id)
                                extraAPIKeys.removeAll { $0.id == id }
                                syncExtraKeys()
                            } label: {
                                Image(systemName: "minus.circle.fill")
                            }
                            .buttonStyle(.borderless)
                            .help("Remove API Key")
                            .accessibilityLabel("Remove API Key")
                        }

                        if let result = keyTestResults[key.id] {
                            Label(
                                result.message,
                                systemImage: result.success
                                    ? "checkmark.circle.fill"
                                    : "exclamationmark.triangle.fill"
                            )
                            .font(.caption)
                            .foregroundColor(result.success ? .green : .red)
                        }
                    }
                }

                HStack {
                    SecureField("Add API Key...", text: $newAPIKey)
                        .onSubmit { addExtraKey() }
                    Button {
                        addExtraKey()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Add API Key...")
                    .accessibilityLabel("Add API Key...")
                    .disabled(IconRemoteRequestPolicy.normalizedAPIKey(newAPIKey) == nil)
                }
                .disabled(keychainError != nil)
            } header: {
                Label("Additional API Keys", systemImage: "key.horizontal")
            } footer: {
                SettingsFooter {
                    Text("Additional API keys are rotated automatically to distribute usage.")
                }
            }

            Section {
                Button(role: .destructive) {
                    showDisableConfirmation = true
                } label: {
                    Label("Disable Developer Mode", systemImage: "xmark.circle")
                }
                .alert("Disable Developer Mode?", isPresented: $showDisableConfirmation) {
                    Button("Cancel", role: .cancel) {}
                    Button("Disable", role: .destructive) {
                        diagnosticsEnabled = false
                        developerModeEnabled = false
                    }
                } message: {
                    Text("Developer settings will be hidden and diagnostics logging will stop.")
                }
            } header: {
                Label("Developer Mode", systemImage: "hammer")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loadExtraKeys()
            refreshDiagnosticsFileSize()
        }
        .onReceive(NotificationCenter.default.publisher(for: ConfigManager.didImportNotification)) { _ in
            loadExtraKeys()
        }
        .onDisappear {
            keyTests.values.forEach { $0.cancel() }
            keyTests.removeAll()
            keyTestResults.removeAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshDiagnosticsFileSize()
        }
    }

    private func addExtraKey() {
        guard let trimmed = IconRemoteRequestPolicy.normalizedAPIKey(newAPIKey) else { return }
        extraAPIKeys.append(DeveloperAPIKey(value: trimmed))
        syncExtraKeys()
        if keychainError == nil { newAPIKey = "" }
    }

    private func loadExtraKeys(retry: Bool = false) {
        do {
            extraAPIKeys = try APIKeyManager.shared.load(retry: retry).additional.map { DeveloperAPIKey(value: $0) }
            keychainError = nil
        } catch {
            extraAPIKeys = []
            keychainError = error.localizedDescription
        }
    }

    private func syncExtraKeys() {
        do { try APIKeyManager.shared.update(additional: extraAPIKeys.map(\.value)) }
        catch {
            extraAPIKeys = []
            keychainError = error.localizedDescription
        }
    }

    private func cancelTest(for id: UUID) {
        keyTests.removeValue(forKey: id)?.cancel()
        keyTestResults.removeValue(forKey: id)
    }

    private func testExtraKey(_ key: DeveloperAPIKey) {
        guard keyTests[key.id] == nil, let value = IconRemoteRequestPolicy.normalizedAPIKey(key.value) else { return }
        keyTestResults.removeValue(forKey: key.id)
        keyTests[key.id] = Task { @MainActor in
            do {
                let result = try await MyQueryRequestController().testAPIConnection(apiKey: value)
                guard !Task.isCancelled else { return }
                keyTestResults[key.id] = (
                    true,
                    result.iconCount > 0
                        ? NSLocalizedString("Connected", comment: "API key connection test")
                        : NSLocalizedString("Connected (no results)", comment: "API key connection test")
                )
            } catch {
                guard !Task.isCancelled else { return }
                keyTestResults[key.id] = (false, error.localizedDescription)
            }
            keyTests.removeValue(forKey: key.id)
        }
    }

    private func recordSnapshot() {
        guard !recordingSnapshot, diagnosticsEnabled, recordSetup, !UIReviewMode.isEnabled else { return }
        recordingSnapshot = true
        DispatchQueue.global(qos: .userInitiated).async {
            IconManager.shared.recordDiagnosticsSnapshot()
            DiagnosticsLogger.shared.flush()
            DispatchQueue.main.async {
                recordingSnapshot = false
                refreshDiagnosticsFileSize()
            }
        }
    }

    private func refreshDiagnosticsFileSize() {
        hasLogFiles = DiagnosticsLogger.shared.hasLogFiles
        diagnosticsFileSize = FileManager.default.fileExists(atPath: DiagnosticsLogger.logURL.path)
            ? DiagnosticsLogger.shared.fileSizeDescription() : nil
    }

    private func openDiagnosticsLog() {
        let url = DiagnosticsLogger.logURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        }
        refreshDiagnosticsFileSize()
    }

    private func revealDiagnosticsLog() {
        let url = DiagnosticsLogger.logURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        refreshDiagnosticsFileSize()
    }
}
