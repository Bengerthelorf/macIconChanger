//
//  AdvancedSettingsView.swift
//  IconChanger
//

import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return NSLocalizedString("System", comment: "Appearance option")
        case .light: return NSLocalizedString("Light", comment: "Appearance option")
        case .dark: return NSLocalizedString("Dark", comment: "Appearance option")
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    static func apply(_ appearance: AppAppearance) {
        NSApp.appearance = appearance.nsAppearance
    }
}

struct AdvancedSettingsView: View {
    @State private var apiKey = ""
    @State private var keychainError: String?
    @State private var apiTest: Task<Void, Never>?
    @State private var testResult: String? = nil
    @State private var testSuccess = false
    @StateObject private var cliManager = CLIManager.shared
    @AppStorage("cacheAPIResults") private var cacheAPIResults = true
    @State private var fetchCacheCount: Int = IconFetchCacheManager.shared.getCacheCount()
    @AppStorage("apiRetryCount") private var apiRetryCount = 0
    @AppStorage("apiTimeoutSeconds") private var apiTimeoutSeconds: Double = 15.0
    @AppStorage("apiMonthlyLimit") private var apiMonthlyLimit = 50
    @State private var timeoutDraft: Double? = 15
    @State private var limitDraft: Int? = 50
    @AppStorage("extendedSearch") private var extendedSearch = false
    @AppStorage(IconFetchInteractionPolicy.automaticallyLoadIconsKey)
    private var automaticallyLoadIcons =
        IconFetchInteractionPolicy.defaultAutomaticallyLoadIcons
    @AppStorage("enablePreRelease") private var enablePreRelease = false
    @State private var showExportPasswordPrompt = false
    @State private var exportPassword = ""
    @State private var usageCount = 0
    @State private var appearanceIconCount = 0
    @StateObject private var setupMonitor = SetupMonitor.shared
    @StateObject private var iconManager = IconManager.shared
    @State private var isRepairingPermission = false
    @State private var permissionRepairError: String?
    @State private var showManagedCompatibilityAlert = false

    private var isManualMode: Bool {
        if case .manualMode = setupMonitor.health {
            return true
        }
        return false
    }

    private var aliasCount: Int {
        AliasNames.getAll().count
    }

    private var cachedIconsCount: Int {
        IconCacheManager.shared.getCachedIconsCount()
    }

    private var validTimeout: Bool {
        guard let timeoutDraft else { return false }
        return timeoutDraft > 0 && (timeoutDraft * 2).isFinite
    }

    // Loading an imported or saved key should never rewrite its Keychain entry.
    private var apiKeyInput: Binding<String> {
        Binding(get: { apiKey }, set: { value in
            guard apiKey != value else { return }
            cancelAPITest()
            testResult = nil
            do { try APIKeyManager.shared.update(primary: value) }
            catch {
                keychainError = error.localizedDescription
                return
            }
            apiKey = value
            usageCount = APIUsageTracker.shared.currentCount
        })
    }

    @ViewBuilder
    private var configurationActions: some View {
        Button {
            showExportPasswordPrompt = true
        } label: {
            Label("Export Configuration", systemImage: "square.and.arrow.up")
        }
        Button {
            ConfigManager.shared.showImportDialog()
        } label: {
            Label("Import Configuration", systemImage: "square.and.arrow.down")
        }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Label(
                        setupMonitor.health.permissionStatusTitle,
                        systemImage: setupMonitor.health.statusSymbolName
                    )
                    .foregroundStyle(setupMonitor.health == .ready ? .green : .orange)
                } label: {
                    Text("Permission Status")
                }

                if isManualMode {
                    Button {
                        repairBackgroundPermission()
                    } label: {
                        if isRepairingPermission {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Repairing Permissions…")
                            }
                        } else {
                            Label(
                                "Repair Background Permission",
                                systemImage: "lock.open"
                            )
                        }
                    }
                    .disabled(isRepairingPermission || setupMonitor.isChecking || UIReviewMode.isEnabled)
                }

                if let permissionRepairError {
                    Label(
                        permissionRepairError,
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.red)
                }
            } header: {
                Label("Administrator Access", systemImage: "lock.shield")
            } footer: {
                SettingsFooter {
                    if !setupMonitor.health.allowsIconBrowsing {
                        Text(setupMonitor.health.statusDescription)
                    } else if isManualMode {
                        Text("Manual icon changes remain available and request administrator approval when needed. Scheduled restore, update restore, and automatic appearance changes are paused until permanent permission is repaired.")
                    } else {
                        Text("The protected helper is authorized for both manual changes and background automation.")
                    }
                }
            }

            // MARK: - API
            Section {
                SecureField("API Key", text: apiKeyInput, prompt: Text("API Key"))
                    .labelsHidden()
                    .disabled(keychainError != nil)
                if let keychainError {
                    Text(keychainError).foregroundStyle(.secondary)
                    Button("Retry") { refreshAPISettings(retry: true) }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Button(action: testAPI) {
                        if apiTest != nil {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(NSLocalizedString("Testing...", comment: "API testing status"))
                            }
                        } else {
                            Text(NSLocalizedString("Test API Connection", comment: "API settings button"))
                        }
                    }
                    .disabled(keychainError != nil || IconRemoteRequestPolicy.normalizedAPIKey(apiKey) == nil || apiTest != nil || UIReviewMode.isEnabled)

                    if let result = testResult {
                        Label(result, systemImage: testSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundColor(testSuccess ? .green : .red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Label(NSLocalizedString("API Key", comment: "Settings section"), systemImage: "key")
            } footer: {
                SettingsFooter {
                    Text(NSLocalizedString("You need to obtain an API key from macosicons.com", comment: "API settings instruction"))
                }
            }

            // MARK: - API Settings
            Section {
                Picker(NSLocalizedString("Retry Count", comment: "API setting"), selection: $apiRetryCount) {
                    Text(NSLocalizedString("No Retry", comment: "Retry option")).tag(0)
                    Text("1").tag(1)
                    Text("2").tag(2)
                    Text("3").tag(3)
                }

                HStack {
                    Text(NSLocalizedString("Timeout", comment: "API setting"))
                    Spacer()
                    TextField("", value: $timeoutDraft, format: .number)
                        .accessibilityLabel("Timeout")
                        .frame(width: 84)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: timeoutDraft) { value in
                            if validTimeout, let value { apiTimeoutSeconds = value }
                        }
                    Text(NSLocalizedString("seconds", comment: "Timeout unit"))
                        .foregroundColor(.secondary)
                }
                if !validTimeout {
                    Label("Use a positive number.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }

                HStack {
                    Text(NSLocalizedString("Monthly Limit", comment: "API setting"))
                    Spacer()
                    TextField("", value: $limitDraft, format: .number)
                        .accessibilityLabel("Monthly Limit")
                        .frame(width: 84)
                        .multilineTextAlignment(.trailing)
                        .onChange(of: limitDraft) { value in
                            if let value, value > 0 { apiMonthlyLimit = value }
                        }
                    Text(NSLocalizedString("queries", comment: "Limit unit"))
                        .foregroundColor(.secondary)
                }
                if (limitDraft ?? 0) <= 0 {
                    Label("Use a positive number.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }

                LabeledContent {
                    let limit = apiMonthlyLimit > 0 ? apiMonthlyLimit : 50
                    let remaining = max(0, limit - usageCount)
                    HStack(spacing: 4) {
                        Text("\(usageCount)/\(limit)")
                            .monospacedDigit()
                        Text("(\(remaining) remaining)")
                            .foregroundColor(remaining > 10 ? .secondary : .orange)
                    }
                } label: {
                    Label(NSLocalizedString("Estimated Monthly Usage", comment: "API setting"), systemImage: "chart.bar")
                }

                Button(role: .destructive) {
                    APIUsageTracker.shared.resetCount()
                    usageCount = 0
                } label: {
                    Label(NSLocalizedString("Reset Local Counter", comment: "API setting"), systemImage: "arrow.counterclockwise")
                }
                .disabled(keychainError != nil)
                Toggle(isOn: $extendedSearch) {
                    Label(NSLocalizedString("Extended Search", comment: "API setting"), systemImage: "text.magnifyingglass")
                }
            } header: {
                Label(NSLocalizedString("API Settings", comment: "Settings section"), systemImage: "gearshape")
            } footer: {
                SettingsFooter {
                    Text(NSLocalizedString("Usage is estimated on this Mac. Resetting the local counter does not reset your provider quota.\n\nRetry count controls how many times a failed request is retried. Timeout applies to each individual request attempt.\n\nExtended Search uses multiple queries per search to find more icons. This uses 2–3× more API calls.", comment: "API settings description"))
                }
            }

            Section {
                Toggle(isOn: $automaticallyLoadIcons) {
                    Label(
                        NSLocalizedString(
                            "Automatically Load Icons",
                            comment: "Icon loading setting"
                        ),
                        systemImage: "icloud.and.arrow.down"
                    )
                }
            } header: {
                Label(
                    NSLocalizedString("Icon Loading", comment: "Settings section"),
                    systemImage: "square.grid.2x2"
                )
            } footer: {
                SettingsFooter {
                    Text(
                        NSLocalizedString(
                            "Automatically loads macOSicons.com results when you open an app or change the icon style. Cached results are used when available, but loading may use your monthly API allowance.",
                            comment: "Icon loading setting description"
                        )
                    )
                }
            }

            // MARK: - Icon Search Cache
            Section {
                Toggle(isOn: $cacheAPIResults) {
                    Label(NSLocalizedString("Cache API Results", comment: "Cache setting"), systemImage: "arrow.down.doc")
                }
                .onChange(of: cacheAPIResults) { newValue in
                    if newValue {
                        IconFetchCacheManager.shared.saveToDisk(force: true)
                    } else {
                        IconFetchCacheManager.shared.deleteDiskCache()
                    }
                    fetchCacheCount = IconFetchCacheManager.shared.getCacheCount()
                }

                LabeledContent {
                    Text("\(fetchCacheCount)")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                } label: {
                    Label(NSLocalizedString("Cached Search Results", comment: "Cache setting"), systemImage: "magnifyingglass")
                }

                Button(role: .destructive) {
                    IconFetchCacheManager.shared.clearAllCache()
                    IconFetchCacheManager.shared.deleteDiskCache()
                    fetchCacheCount = 0
                } label: {
                    Label(NSLocalizedString("Clear Icon Search Cache", comment: "Cache setting"), systemImage: "trash")
                }
                .disabled(fetchCacheCount == 0)
            } header: {
                Label(NSLocalizedString("Icon Search Cache", comment: "Settings section"), systemImage: "magnifyingglass")
            } footer: {
                SettingsFooter {
                    Text(NSLocalizedString("When enabled, icon search results are saved to disk and persist across app restarts. Use the refresh button to fetch fresh results.", comment: "Cache setting description"))
                }
            }

            // MARK: - Configuration
            Section {
                LabeledContent {
                    Text("\(aliasCount)")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                } label: {
                    Label("App Aliases", systemImage: "text.quote")
                }

                LabeledContent {
                    Text("\(cachedIconsCount)")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                } label: {
                    Label("Cached Icons", systemImage: "photo.on.rectangle")
                }

                LabeledContent {
                    Text("\(appearanceIconCount)")
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                } label: {
                    Label("Light / Dark Icons", systemImage: "circle.lefthalf.filled")
                }

                ViewThatFits(in: .horizontal) {
                    HStack { configurationActions }.fixedSize()
                    VStack(alignment: .leading) { configurationActions }
                }
            } header: {
                Label("Configuration", systemImage: "doc.badge.gearshape")
            } footer: {
                SettingsFooter {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Export aliases, cached icons, light/dark icons, and settings for backup or another Mac.")
                        Text("Import adds missing aliases and icons without replacing local choices, then restores included settings.")
                    }
                }
            }
            .alert("Export Configuration", isPresented: $showExportPasswordPrompt) {
                SecureField("Password (optional)", text: $exportPassword)
                Button("Export") {
                    let pw = exportPassword.isEmpty ? nil : exportPassword
                    ConfigManager.shared.showExportDialog(password: pw)
                    exportPassword = ""
                }
                Button("Cancel", role: .cancel) { exportPassword = "" }
            } message: {
                Text("Set a password to encrypt the export, or leave blank for unencrypted JSON.")
            }

            // MARK: - CLI
            Section {
                LabeledContent {
                    HStack(spacing: 6) {
                        Image(systemName: cliManager.isInstalled ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundColor(cliManager.isInstalled ? .green : .red)
                        Text(cliManager.isInstalled ? "Installed" : "Not Installed")
                    }
                } label: {
                    Text("Status")
                }

                HStack(spacing: 12) {
                    Button(role: cliManager.isInstalled ? .destructive : nil) {
                        if cliManager.isInstalled {
                            cliManager.uninstallCLI()
                        } else {
                            cliManager.installCLI()
                        }
                    } label: {
                        Label(
                            cliManager.isInstalled ? "Uninstall" : "Install",
                            systemImage: cliManager.isInstalled ? "trash" : "square.and.arrow.down"
                        )
                    }
                    .disabled(cliManager.isInstalling || UIReviewMode.isEnabled)

                    if cliManager.isInstalling {
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                if let error = cliManager.lastError {
                    Label("Error: \(error)", systemImage: "exclamationmark.triangle")
                        .foregroundColor(.red)
                }
            } header: {
                Label("Command Line Tool", systemImage: "terminal")
            } footer: {
                SettingsFooter {
                    Text("Install path: \(cliManager.installLocation)")
                }
            }

            Section {
                Toggle("Enable Pre-Release Updates", isOn: $enablePreRelease)
            } header: {
                Label("Updates", systemImage: "arrow.triangle.2.circlepath")
            } footer: {
                SettingsFooter {
                    Text("Receive beta versions before they are officially released.")
                }
            }

        }
        .formStyle(.grouped)
        .onAppear {
            setupMonitor.check()
            cliManager.checkInstallation()
            ConfigManager.shared.checkForCLIImports()
            refreshAPISettings()
            fetchCacheCount = IconFetchCacheManager.shared.getCacheCount()
            updateAppearanceIconCount()
        }
        .onDisappear { cancelAPITest() }
        .onReceive(NotificationCenter.default.publisher(for: ConfigManager.didImportNotification)) { _ in
            refreshAPISettings()
            fetchCacheCount = IconFetchCacheManager.shared.getCacheCount()
            updateAppearanceIconCount()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .appearanceIconStoreDidChange)
        ) { _ in
            updateAppearanceIconCount()
        }
        .alert(
            "Managed Mac Compatibility",
            isPresented: $showManagedCompatibilityAlert
        ) {
            Button("Keep Manual Mode", role: .cancel) {}
            Button("Install Compatibility Rule") {
                repairBackgroundPermission(allowManagedCompatibility: true)
            }
        } message: {
            Text("This Mac does not apply IconChanger's validated /etc/sudoers.d rule. Compatibility mode adds one marked rule to /etc/sudoers for the fixed, root-owned helper only. The complete file is validated before replacement.")
        }
    }

    private func repairBackgroundPermission(
        allowManagedCompatibility: Bool = false
    ) {
        permissionRepairError = nil
        isRepairingPermission = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try iconManager.configureSudoers(
                    allowManagedCompatibility: allowManagedCompatibility
                )
                DispatchQueue.main.async {
                    isRepairingPermission = false
                    switch result {
                    case .configured:
                        setupMonitor.check()
                    case .managedCompatibilityRequired:
                        showManagedCompatibilityAlert = true
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    isRepairingPermission = false
                    permissionRepairError = error.localizedDescription
                }
            }
        }
    }

    private func updateAppearanceIconCount() {
        appearanceIconCount = AppearanceIconStore.shared.getAllConfigurations().reduce(0) {
            count,
            configuration in
            count + IconAppearance.allCases.filter {
                configuration.fileName(for: $0) != nil
            }.count
        }
    }

    private func refreshAPISettings(retry: Bool = false) {
        let storedKey: String
        do {
            storedKey = try APIKeyManager.shared.load(retry: retry).primary
            keychainError = nil
        } catch {
            storedKey = ""
            keychainError = error.localizedDescription
        }
        if apiKey != storedKey {
            cancelAPITest()
            testResult = nil
            apiKey = storedKey
        }
        timeoutDraft = apiTimeoutSeconds > 0 && (apiTimeoutSeconds * 2).isFinite ? apiTimeoutSeconds : 15
        limitDraft = apiMonthlyLimit > 0 ? apiMonthlyLimit : 50
        usageCount = APIUsageTracker.shared.currentCount
    }

    private func cancelAPITest() {
        apiTest?.cancel()
        apiTest = nil
    }

    private func testAPI() {
        guard apiTest == nil, let key = IconRemoteRequestPolicy.normalizedAPIKey(apiKey) else { return }
        testResult = nil
        apiTest = Task { @MainActor in
            do {
                let result = try await MyQueryRequestController().testAPIConnection(apiKey: key)
                guard !Task.isCancelled else { return }
                testResult = result.iconCount == 0
                    ? NSLocalizedString("API connection established but no results returned.", comment: "API testing result")
                    : NSLocalizedString("API connection successful!", comment: "API testing result")
                testSuccess = true
            } catch {
                guard !Task.isCancelled else { return }
                let errorMessage = extractErrorMessage(from: error)
                testResult = String(format: NSLocalizedString("API test failed: %@", comment: "API testing error"), errorMessage)
                testSuccess = false
            }
            apiTest = nil
            usageCount = APIUsageTracker.shared.currentCount
        }
    }

    private func extractErrorMessage(from error: Error) -> String {
        let nsError = error as NSError
        let code = nsError.code

        // Handle known HTTP status codes with clean messages
        if code == 429 {
            return NSLocalizedString("Too many requests. The API server is rate-limiting you. Try again later.", comment: "API 429 error")
        }
        if code == 401 || code == 403 {
            return NSLocalizedString("Invalid or expired API key. Check your key in Settings.", comment: "API auth error")
        }
        if code == 500 || code == 502 || code == 503 {
            return NSLocalizedString("The macosicons.com server is temporarily unavailable. Try again later.", comment: "API server error")
        }

        // For NSURLError codes
        if nsError.domain == NSURLErrorDomain {
            if code == NSURLErrorTimedOut {
                return NSLocalizedString("Request timed out. Check your network connection.", comment: "Timeout error")
            }
            if code == NSURLErrorNotConnectedToInternet {
                return NSLocalizedString("No internet connection.", comment: "No internet error")
            }
        }

        // Try to extract "message" field from JSON in the error description
        let desc = error.localizedDescription
        if let data = desc.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = json["message"] as? String {
            return message
        }
        if desc.contains("\"message\"") {
            if let msgStart = desc.range(of: "\"message\":"),
               let quoteStart = desc.range(of: "\"", range: msgStart.upperBound..<desc.endIndex),
               let quoteEnd = desc.range(of: "\"", range: quoteStart.upperBound..<desc.endIndex) {
                return String(desc[quoteStart.upperBound..<quoteEnd.lowerBound])
            }
        }

        // Strip "API error: " prefix if present, to avoid showing raw JSON
        if desc.hasPrefix("API error: ") {
            return String(desc.dropFirst("API error: ".count).prefix(80))
        }

        return desc
    }
}
