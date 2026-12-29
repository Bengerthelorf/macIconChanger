//
//  ContentView.swift
//  IconChanger
//

import SwiftUI
import LaunchPadManagerDBHelper

struct ContentView: View {
    @StateObject var folderPermission = FolderPermission.shared
    @StateObject var iconManager = IconManager.shared
    @StateObject private var setupMonitor = SetupMonitor.shared
    @State private var showSetupOKAlert = false
    @State private var isConfiguring = false
    @State private var configError: String?
    @State private var showManagedCompatibilityAlert = false
    @State private var showManualModeAlert = false
    @State private var hasPresentedManualModeAlert = false
    @State private var showPermissionRepairError = false
    @State private var showFileIcons = false
    @State private var isInstallingHelper = false
    @State private var helperInstallError: String?
    @State private var requestingAppManagement = false
    @State private var returningFromPrivacySettings = false

    var body: some View {
        Group {
            switch setupMonitor.health {
            case .checking:
                ProgressView("Checking Setup...")
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .needsFolderPermission:
                setupPage("We Need Access to /Applications", symbol: "folder.badge.gearshape") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. A dialog will appear requesting access to /Applications")
                        Text("2. Please choose /Applications and click OK")
                        Text("3. If no dialog appears, you might need to grant access manually in System Settings > Privacy & Security > Files and Folders")
                    }
                    .multilineTextAlignment(.leading)
                } actions: {
                    Button("Request / Check Access") {
                        folderPermission.add()
                    }
                    .buttonStyle(.borderedProminent)
                }

            case .missingHelperFiles:
                setupPage("Finish Setup", symbol: "wrench.and.screwdriver") {
                    Text("Install IconChanger's helper to enable icon changes. macOS will ask for administrator approval.")
                } actions: {
                    helperInstallationAction {
                        Text("Install Helper Files")
                    }
                }

            case .outdatedHelperFiles:
                setupPage("Helper Update Required", symbol: "exclamationmark.shield", tint: .orange) {
                    Text("The installed privileged helper does not match this version of IconChanger. Repair it before changing or restoring icons.")
                } actions: {
                    helperInstallationAction {
                        Label("Repair Helper Files", systemImage: "wrench.and.screwdriver.fill")
                    }
                }

            case .needsLegacyPermissionCleanup:
                setupPage("Permission Cleanup Required", symbol: "exclamationmark.shield", tint: .orange) {
                    Text("An older IconChanger version left an administrator rule pointing to a user-writable helper. Repair permissions to remove only that legacy rule and keep the current protected helper.")
                } actions: {
                    if isConfiguring {
                        ProgressView("Cleaning Up...")
                    } else {
                        Button {
                            configurePermissions()
                        } label: {
                            Label("Repair Permissions", systemImage: "wrench.and.screwdriver.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if let configError {
                        setupFailure(configError)
                    }
                }

            case .needsAppManagementPermission, .appManagementDenied:
                setupPage("App Management Permission", symbol: "lock.shield") {
                    Text("IconChanger needs App Management to change app icons. macOS may ask again after an update if the app’s signing identity changes.")
                } actions: {
                    if setupMonitor.health == .needsAppManagementPermission {
                        Button {
                            requestingAppManagement = true
                            iconManager.requestAppManagementPermission { _ in
                                requestingAppManagement = false
                                checkFullSetup()
                            }
                        } label: {
                            Label("Request Permission", systemImage: "lock.open.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(requestingAppManagement)
                    }

                    Button {
                        returningFromPrivacySettings = true
                        NSWorkspace.shared.openLocationService(for: .appManagement)
                    } label: {
                        Label("Open System Settings", systemImage: "gear")
                    }

                    Button {
                        checkFullSetup()
                    } label: {
                        Label("Check Again", systemImage: "checkmark.circle")
                    }
                }

            case .ready, .manualMode:
                IconList { showFileIcons = true }

            case .error(let errorMessage):
                setupPage("Setup Error", symbol: "exclamationmark.triangle", tint: .red) {
                    Text(errorMessage).textSelection(.enabled)
                } actions: {
                    Button("Retry") { checkFullSetup() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .focusedSceneValue(\.showFileIcons, { showFileIcons = true })
        .sheet(isPresented: $showFileIcons) { FileIconBatchView() }
        .onAppear {
            presentManualModeAlertIfNeeded(setupMonitor.health)
            if setupMonitor.health == .checking && !setupMonitor.isChecking {
                checkFullSetup()
            }
        }
        .onChange(of: setupMonitor.health) { health in
            presentManualModeAlertIfNeeded(health)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard returningFromPrivacySettings else { return }
            returningFromPrivacySettings = false
            if setupMonitor.health == .needsAppManagementPermission || setupMonitor.health == .appManagementDenied {
                checkFullSetup()
            }
        }
        .onChange(of: folderPermission.hasPermission) { _ in
             checkFullSetup()
        }
         .onChange(of: iconManager.needsSetupCheck) { needsCheck in
              if needsCheck {
                   setupMonitor.check { newState in
                       if newState == .ready {
                           showSetupOKAlert = true
                       } else {
                           presentManualModeAlertIfNeeded(newState, userRequested: true)
                       }
                       iconManager.needsSetupCheck = false
                   }
              }
         }
        .alert("Setup Status", isPresented: $showSetupOKAlert) {
             Button("OK", role: .cancel) { }
         } message: {
             Text("Everything is set up correctly.")
         }
        .alert(
            "Managed Mac Compatibility",
            isPresented: $showManagedCompatibilityAlert
        ) {
            Button("Use Manual Mode", role: .cancel) {}
            Button("Install Compatibility Rule") {
                configurePermissions(allowManagedCompatibility: true)
            }
        } message: {
            Text("This Mac does not apply IconChanger's validated /etc/sudoers.d rule. Compatibility mode adds one marked rule to /etc/sudoers for the fixed, root-owned helper only. The complete file is validated before it replaces the current configuration.")
        }
        .alert(
            "Background Automation Paused",
            isPresented: $showManualModeAlert
        ) {
            Button("Continue in Manual Mode", role: .cancel) {}
            Button("Repair Permissions") {
                configurePermissions()
            }
        } message: {
            Text("Manual icon changes are still available and will request administrator approval when needed. Scheduled restore, update restore, and automatic appearance changes remain paused until permanent helper permission is repaired.")
        }
        .alert(
            "Unable to Repair Permissions",
            isPresented: $showPermissionRepairError
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(configError ?? "An unknown permission error occurred.")
        }

    }

    func checkFullSetup() {
        setupMonitor.check { health in
            presentManualModeAlertIfNeeded(health)
        }
    }

    private func presentManualModeAlertIfNeeded(_ health: SetupHealth, userRequested: Bool = false) {
        if health == .manualMode && (userRequested || !hasPresentedManualModeAlert) {
            hasPresentedManualModeAlert = true
            showManualModeAlert = true
        }
    }

    private func setupPage<Details: View, Actions: View>(
        _ title: LocalizedStringKey,
        symbol: String,
        tint: Color = .accentColor,
        @ViewBuilder details: () -> Details,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        let description = details()
        let controls = actions()
        return GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: symbol)
                        .font(.system(size: 44))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    description
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                    VStack(spacing: 10) {
                        controls
                    }
                    .controlSize(.large)
                    .padding(.top, 4)
                    if !isInstallingHelper && !isConfiguring {
                        Button {
                            showFileIcons = true
                        } label: {
                            Label("Change file icons without the helper…", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.link)
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
    }

    private func setupFailure(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .foregroundStyle(.red)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private func helperInstallationAction<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        if isInstallingHelper {
            ProgressView("Installing helper files…")
        } else {
            Button(action: repairHelperFiles, label: label)
                .buttonStyle(.borderedProminent)
            if let helperInstallError {
                setupFailure(helperInstallError)
            }
        }
    }

    private func repairHelperFiles() {
        guard !isInstallingHelper else { return }
        isInstallingHelper = true
        helperInstallError = nil
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try iconManager.ensureHelperFilesCopied()
                DispatchQueue.main.async {
                    isInstallingHelper = false
                    checkFullSetup()
                }
            } catch {
                DispatchQueue.main.async {
                    isInstallingHelper = false
                    helperInstallError = error.localizedDescription
                }
            }
        }
    }

    private func configurePermissions(allowManagedCompatibility: Bool = false) {
        configError = nil
        isConfiguring = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try iconManager.configureSudoers(
                    allowManagedCompatibility: allowManagedCompatibility
                )
                DispatchQueue.main.async {
                    isConfiguring = false
                    switch result {
                    case .configured:
                        checkFullSetup()
                    case .managedCompatibilityRequired:
                        showManagedCompatibilityAlert = true
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    isConfiguring = false
                    configError = error.localizedDescription
                    showPermissionRepairError = true
                }
            }
        }
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}

extension NSWorkspace {

    enum SystemServiceType: String {
        case appManagement = "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles"
    }

    func openLocationService(for type: SystemServiceType) {
        guard let url = URL(string: type.rawValue) else { return }
        NSWorkspace.shared.open(url)
    }
}
