//
//  IconList.swift
//  IconChanger
//

import SwiftUI

enum AppFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case applications = "Applications"
    case dock = "Dock"
    case customized = "Customized"
    case notCustomized = "Not Customized"
    case folders = "Folders"

    var id: String { rawValue }
}

/// Holds the Dock layout: pinned apps (ordered) + running-only apps, with running state.
struct DockLayout: Equatable {
    var pinnedPaths: [String] = []         // ordered pinned app paths
    var runningPaths: Set<String> = []     // all currently running app paths
    var runningOnlyOrdered: [String] = []  // running-but-not-pinned, in launch order
    var allPaths: Set<String> = []         // union for filtering
    var showsRunningIndicators = true

    /// Reads the full Dock layout: pinned apps (ordered) + running apps.
    static func load() -> DockLayout {
        var layout = DockLayout()
        var pinnedSet = Set<String>()

        // 1. Pinned (persistent) apps — ordered as they appear in Dock
        let plistPath = NSHomeDirectory() + "/Library/Preferences/com.apple.dock.plist"
        if let dict = NSDictionary(contentsOfFile: plistPath) {
            layout.showsRunningIndicators = dict["show-process-indicators"] as? Bool ?? true
            let persistentApps = dict["persistent-apps"] as? [[String: Any]] ?? []
            for app in persistentApps {
                if let tileData = app["tile-data"] as? [String: Any],
                   let fileData = tileData["file-data"] as? [String: Any],
                   let urlString = fileData["_CFURLString"] as? String {
                    let url = urlString.hasPrefix("/") ? URL(fileURLWithPath: urlString) : URL(string: urlString)
                    guard let url, url.isFileURL else { continue }
                    let path = AppDiscoveryPolicy.comparisonPath(for: url)
                    if pinnedSet.insert(path).inserted {
                        layout.pinnedPaths.append(path)
                    }
                }
            }
        }

        // 2. Currently running GUI apps (ordered by runningApplications array ≈ launch order)
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bundleURL = app.bundleURL else { continue }
            let path = AppDiscoveryPolicy.comparisonPath(for: bundleURL)
            if layout.runningPaths.insert(path).inserted && !pinnedSet.contains(path) {
                layout.runningOnlyOrdered.append(path)
            }
        }

        // 3. Union for filtering
        layout.allPaths = pinnedSet.union(layout.runningPaths)

        return layout
    }

    func indicatesRunning(_ app: AppItem) -> Bool {
        showsRunningIndicators && runningPaths.contains(app.comparisonPath)
    }

    func resolvedApps(in apps: [AppItem]) -> (pinned: [AppItem], runningOnly: [AppItem]) {
        let lookup = Dictionary(apps.map { ($0.comparisonPath, $0) }, uniquingKeysWith: { first, _ in first })
        return (pinnedPaths.compactMap { lookup[$0] }, runningOnlyOrdered.compactMap { lookup[$0] })
    }
}

private struct FocusIconSearch: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var focusIconSearch: (() -> Void)? {
        get { self[FocusIconSearch.self] }
        set { self[FocusIconSearch.self] = newValue }
    }
}

private struct IconSearch: ViewModifier {
    @Binding var text: String
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .searchable(text: $text, prompt: Text("Search apps and folders"))
                .searchFocused($focused)
                .focusedSceneValue(\.focusIconSearch, { focused = true })
        } else {
            content.searchable(text: $text, prompt: Text("Search apps and folders"))
        }
    }
}

private struct SidebarTarget: Identifiable {
    let item: AppItem
    let isFolder: Bool
    let search: AppSidebarSearchEntry
    var id: String { item.id }

    func matches(_ filter: AppFilter, customizedPaths: Set<String>, dockLayout: DockLayout) -> Bool {
        switch filter {
        case .all: return true
        case .applications: return !isFolder
        case .dock: return !isFolder && dockLayout.allPaths.contains(item.comparisonPath)
        case .customized: return customizedPaths.contains(id)
        case .notCustomized: return !customizedPaths.contains(id)
        case .folders: return isFolder
        }
    }

    static func build(apps: [AppItem], folders: [AppItem]) async -> [Self] {
        let aliases = Dictionary(uniqueKeysWithValues: AliasNames.getAll().map { ($0.appName, $0.aliasName) })
        let removed = UserDefaults.standard.stringArray(forKey: "RemovedDefaultAliases") ?? []
        var seen = Set<String>()
        var targets = [Self]()
        for (items, isFolder) in [(apps, false), (folders, true)] {
            for item in items {
                guard !Task.isCancelled else { return [] }
                guard seen.insert(item.id).inserted else { continue }
                let alias = AliasName.getName(for: item.url, aliases: aliases, removedAliases: removed)
                let search = AppSidebarSearchEntry(names: item.searchNames, alias: alias, path: item.id)
                targets.append(Self(item: item, isFolder: isFolder, search: search))
            }
        }
        return targets
    }
}

struct IconList: View {
    let showFileIcons: () -> Void

    @StateObject private var iconManager = IconManager.shared
    @StateObject private var folderManager = FolderManager.shared
    @AppStorage("showCustomIconBadge") private var showCustomIconBadge = true
    @AppStorage("dockPreviewMode") private var dockPreviewMode: String = "dockOnly"
    @AppStorage("dockPreviewWallpaper") private var dockPreviewWallpaper = true

    @State private var selectedApp: AppItem?
    @State private var pendingFolder: AppItem?

    @State var searchText: String = ""
    @State private var aliasTarget: URL?
    @State private var appToRestore: AppItem?
    @State private var confirmAllApps = false
    @State private var confirmRestoreSaved = false
    @State private var actionProgress: LocalizedStringKey?
    @State private var actionAlert: IconActionAlert?
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var appFilter: AppFilter = .all
    @State private var dockLayout = DockLayout()
    @State private var customizedPaths: Set<String> = []
    @State private var targets: [SidebarTarget] = []
    @State private var indexRevision = 0
    @State private var badgeRevision = 0
    @State private var hasIndexed = false
    @State private var dockBarHeight: CGFloat = 0
    @State private var dockWallpaper: DockImageTone?

    private var customIconScanRevision: Int? {
        showCustomIconBadge || appFilter == .customized || appFilter == .notCustomized ? badgeRevision : nil
    }

    private var shouldShowDockPreview: Bool {
        DockPreviewPolicy.shouldShow(mode: dockPreviewMode, isDockFilter: appFilter == .dock, isFolderFilter: appFilter == .folders)
    }

    private var availableFilters: [AppFilter] {
        if dockPreviewMode == "always" {
            return AppFilter.allCases.filter { $0 != .dock }
        }
        return AppFilter.allCases.map { $0 }
    }

    private func filteredTargets(matching query: AppSidebarQuery) -> [SidebarTarget] {
        if appFilter == .all && query.isEmpty { return targets }
        return targets.filter { target in
            target.matches(appFilter, customizedPaths: customizedPaths, dockLayout: dockLayout)
                && (query.isEmpty || query.matches(target.search))
        }
    }

    private func reconcileSelection(query: AppSidebarQuery, filter: AppFilter) {
        guard let selectedApp else { return }
        guard let row = targets.first(where: { $0.id == selectedApp.id }),
              row.matches(filter, customizedPaths: customizedPaths, dockLayout: dockLayout),
              query.matches(row.search) else {
            self.selectedApp = nil
            return
        }
        self.selectedApp = row.item
    }

    private func refreshTargets() {
        indexRevision &+= 1
        badgeRevision &+= 1
    }

    private func refreshDockLayoutIfVisible() {
        if shouldShowDockPreview || appFilter == .dock {
            dockLayout = DockLayout.load()
        }
    }

    private func refreshDisplayedIcons() {
        AppIconCache.shared.removeAll()
        iconManager.iconRefreshTrigger = UUID()
    }

    private func addFolder() {
        folderManager.addFolderViaPanel { item in
            guard let item else { return }
            appFilter = .folders
            searchText = ""
            columns = .all
            pendingFolder = item
        }
    }

    @ViewBuilder
    private func targetMenu(for app: AppItem, isFolder: Bool) -> some View {
        Button("Copy the Name") { copy(app.name) }
        Menu("Path") {
            Button("Copy") { copy(app.id) }
            if !isFolder {
                Button("Copy the Path Name") { copy(app.url.deletingPathExtension().lastPathComponent) }
            }
        }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([app.url])
        }
        Divider()
        Button("Set the Alias") { aliasTarget = app.url }
        Button("Restore Default Icon") { appToRestore = app }
        if isFolder {
            Divider()
            Button("Remove Folder", role: .destructive) {
                if selectedApp?.id == app.id { selectedApp = nil }
                folderManager.removeFolder(at: app.id)
            }
        } else {
            Button("Escape Squircle Jail") {
                Task { await escapeIcon(for: app) }
            }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func rows(_ items: ArraySlice<SidebarTarget>) -> some View {
        ForEach(items) { target in
            let app = target.item
            IconView(app: app, refreshTrigger: iconManager.iconRefreshTrigger,
                     isCustomized: showCustomIconBadge && customizedPaths.contains(app.id),
                     isFolder: target.isFolder)
                .tag(app)
                .help(app.url.displayPath())
                .contextMenu { targetMenu(for: app, isFolder: target.isFolder) }
        }
    }

    private func sidebar(_ matches: [SidebarTarget]) -> some View {
        // build() appends folders after applications. Filtering preserves that order.
        let boundary = matches.firstIndex(where: \.isFolder) ?? matches.endIndex
        let apps = matches[..<boundary]
        let folders = matches[boundary...]
        return List(selection: $selectedApp) {
            if appFilter == .all || appFilter == .customized || appFilter == .notCustomized {
                if !apps.isEmpty {
                    Section("Applications") { rows(apps) }
                }
                if !folders.isEmpty {
                    Section("Folders") { rows(folders) }
                }
            } else {
                rows(matches[...])
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if appFilter == .folders {
                HStack {
                    Button(action: addFolder) {
                        Label("Add Folder", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 225, max: 340)
        .task(id: pendingFolder.flatMap { folder in matches.first { $0.id == folder.id }?.id }) {
            // An empty List can clear selection while installing its first rows.
            guard let pendingFolder, matches.contains(where: { $0.id == pendingFolder.id }) else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            selectedApp = pendingFolder
            self.pendingFolder = nil
        }
    }

    @ViewBuilder
    private func emptyDetail(empty: Bool, query: AppSidebarQuery) -> some View {
        let folders = appFilter == .folders
        let addingFolder = folders && folderManager.folders.isEmpty
        let title: LocalizedStringKey = folders
            ? "Select a folder to customize its icon"
            : (appFilter == .applications || appFilter == .dock
                ? "Select an app to customize its icon" : "Select an item to customize its icon")
        VStack(spacing: 10) {
            if !hasIndexed || (targets.isEmpty && (iconManager.isRefreshing || !iconManager.apps.isEmpty)) {
                ProgressView("Loading").controlSize(.small)
            } else if addingFolder {
                Image(systemName: "folder.badge.plus").font(.largeTitle)
                Text("No folders added yet").font(.title3.weight(.medium))
                Button("Add Folder", action: addFolder)
            } else if empty {
                Image(systemName: query.isEmpty ? "line.3.horizontal.decrease.circle" : "magnifyingglass")
                    .font(.largeTitle)
                Text(query.isEmpty ? "No items in this filter" : "No Matches")
                    .font(.title3.weight(.medium))
                if !query.isEmpty {
                    Text("Try another name or clear the search.").font(.callout)
                    Button("Clear Search") { searchText = "" }
                } else if appFilter != .all {
                    Button("Show All") { appFilter = .all }
                } else {
                    Button("Refresh App List") { iconManager.refresh() }
                }
            } else {
                Image(systemName: folders ? "folder" : "app.dashed").font(.largeTitle)
                Text(title).font(.title3.weight(.medium))
                Text("Choose an item in the sidebar to get started.").font(.callout)
                if columns == .detailOnly {
                    Button("Show Sidebar") { columns = .all }
                }
                if appFilter == .all && query.isEmpty {
                    HStack(spacing: 10) {
                        Button(action: addFolder) {
                            Label("Add Folder", systemImage: "folder.badge.plus")
                        }
                        Button(action: showFileIcons) {
                            Label("Change File Icons…", systemImage: "doc.on.doc")
                        }
                    }
                    .foregroundStyle(.primary)
                    .padding(.top, 8)
                }
            }
        }
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding()
    }

    var body: some View {
        let query = AppSidebarQuery(searchText)
        let matches = filteredTargets(matching: query)
        NavigationSplitView(columnVisibility: $columns) {
            sidebar(matches)
        } detail: {
            ZStack(alignment: .top) {
                // Wallpaper layer — ignores safe area, stays fixed when sidebar toggles
                if shouldShowDockPreview, dockPreviewWallpaper, dockBarHeight > 0 {
                    DockPreviewWallpaper(barHeight: dockBarHeight)
                        .ignoresSafeArea(edges: .leading)
                }

                // Content layer — respects safe area, moves with sidebar
                VStack(spacing: 0) {
                    if shouldShowDockPreview {
                        DockPreviewBar(
                            allApps: iconManager.apps,
                            dockLayout: dockLayout,
                            selection: selectedApp?.id,
                            refreshTrigger: iconManager.iconRefreshTrigger,
                            wallpaper: dockWallpaper,
                            appFilter: appFilter,
                            customizedPaths: customizedPaths,
                            onSelectApp: { app in
                                if !matches.contains(where: { $0.id == app.id }) {
                                    searchText = ""
                                }
                                selectedApp = app
                            }
                        )
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(key: DockBarHeightKey.self, value: geo.size.height)
                            }
                        )
                    }

                    if let app = selectedApp {
                        ChangeView(setPath: app, showsDockPreview: shouldShowDockPreview,
                                   requestRestore: { appToRestore = app })
                            .id(app.id)
                    } else {
                        emptyDetail(empty: matches.isEmpty, query: query)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .onPreferenceChange(DockBarHeightKey.self) { dockBarHeight = $0 }
            .onPreferenceChange(DockWallpaperToneKey.self) { dockWallpaper = $0 }
        }
        .navigationSplitViewStyle(.prominentDetail)
        .overlay(alignment: .bottomTrailing) {
            if iconManager.isRestoring {
                RestoreProgressView(
                    appName: iconManager.restoringAppName,
                    current: iconManager.restoreProgress.current,
                    total: iconManager.restoreProgress.total
                )
                .padding(16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.easeInOut, value: iconManager.isRestoring)
            }
        }

        .sheet(isPresented: Binding(
            get: { aliasTarget != nil },
            set: { if !$0 { aliasTarget = nil } }
        )) {
            if let aliasTarget {
                SetAliasNameView(
                    raw: AliasName.key(for: aliasTarget),
                    lastText: AliasName.getName(for: aliasTarget) ?? ""
                )
            }
        }
        .alert("Add Folder", isPresented: Binding(
            get: { folderManager.addError != nil },
            set: { if !$0 { folderManager.addError = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(folderManager.addError ?? "")
        }
        .modifier(IconSearch(text: $searchText))
        .confirmationDialog("Reapply saved custom icons?", isPresented: $confirmRestoreSaved) {
            Button("Reapply") { Task { await restoreCachedIcons() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This replaces current icons with your saved icons, including light and dark variants. The system Dock will restart if any icons change.")
        }
        .confirmationDialog("Reapply bundled icons to all eligible apps?", isPresented: $confirmAllApps) {
            Button("Continue") { Task { await escapeAllIcons() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each eligible app will use its original artwork as a custom icon. Apps with custom icons will be skipped. There is no batch undo.")
        }
        .onChange(of: searchText) { text in
            // The macOS 13 onChange closure can capture the previous list of matches.
            let current = AppSidebarQuery(text)
            if !current.isEmpty { columns = .all }
            reconcileSelection(query: current, filter: appFilter)
        }
        .onChange(of: appFilter) { filter in
            columns = .all
            refreshDockLayoutIfVisible()
            reconcileSelection(query: AppSidebarQuery(searchText), filter: filter)
        }
        .toolbar { appToolbar }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .onAppear {
            iconManager.refreshOnAppearance()
            refreshDockLayoutIfVisible()
        }
        .onReceive(iconManager.$apps.dropFirst()) { _ in refreshTargets() }
        .onReceive(folderManager.$folders.dropFirst()) { _ in refreshTargets() }
        .task(id: indexRevision) {
            let updated = await SidebarTarget.build(apps: iconManager.apps, folders: folderManager.folders)
            guard !Task.isCancelled else { return }
            targets = updated
            hasIndexed = true
            reconcileSelection(query: AppSidebarQuery(searchText), filter: appFilter)
        }
        .task(id: customIconScanRevision) {
            guard customIconScanRevision != nil else { return }
            let paths = await iconManager.customizedPaths(for: iconManager.apps + folderManager.folders)
            if !Task.isCancelled { customizedPaths = paths }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aliasNamesDidChange).receive(on: RunLoop.main)) { _ in
            indexRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshDockLayoutIfVisible()
            badgeRevision &+= 1
        }
        .onReceive(DistributedNotificationCenter.default()
            .publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            .receive(on: RunLoop.main)) { _ in
            // Refresh cached workspace artwork even if the window's own theme is fixed.
            refreshDisplayedIcons()
        }
        .onChange(of: dockPreviewMode) { newMode in
            if newMode == "always" {
                dockLayout = DockLayout.load()
            }
        }
        .onChange(of: iconManager.iconRefreshTrigger) { _ in
            badgeRevision &+= 1
        }
        .modifier(IconActionFeedback(
            appToRestore: $appToRestore,
            actionAlert: $actionAlert,
            actionProgress: actionProgress,
            showingBatchProgress: iconManager.isRestoring,
            restore: { app in Task { await restoreDefault(for: app) } }
        ))
    }

    private struct IconActionFeedback: ViewModifier {
        @Binding var appToRestore: AppItem?
        @Binding var actionAlert: IconActionAlert?
        let actionProgress: LocalizedStringKey?
        let showingBatchProgress: Bool
        let restore: (AppItem) -> Void

        func body(content: Content) -> some View {
            content
                .confirmationDialog("Restore Default Icon", isPresented: Binding(
                    get: { appToRestore != nil },
                    set: { if !$0 { appToRestore = nil } }
                ), presenting: appToRestore) { app in
                    Button("Restore", role: .destructive) {
                        restore(app)
                    }
                    Button("Cancel", role: .cancel) { }
                } message: { app in
                    Text("This will remove the custom icon and restore the original icon for \(app.name).")
                }
                .disabled(actionProgress != nil)
                .overlay {
                    if let actionProgress, !showingBatchProgress {
                        ProgressView(actionProgress)
                            .padding(20)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .alert(
                    Text(actionAlert?.title ?? LocalizedStringKey("Restore Failed")),
                    isPresented: Binding(
                        get: { actionAlert != nil },
                        set: { if !$0 { actionAlert = nil } }
                    ),
                    presenting: actionAlert
                ) { _ in
                    Button("OK", role: .cancel) { }
                } message: { alert in
                    Text(alert.message)
                }
        }
    }

    @ToolbarContentBuilder
    private var appToolbar: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Menu {
                Picker("Filter", selection: $appFilter) {
                    ForEach(availableFilters) { filter in
                        Text(NSLocalizedString(filter.rawValue, comment: "App filter option")).tag(filter)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                    Text(NSLocalizedString(appFilter.rawValue, comment: "App filter option"))
                }
                .fixedSize()
            }
            .help("Filter apps and folders")
            .accessibilityLabel("Filter")
            .accessibilityValue(Text(NSLocalizedString(appFilter.rawValue, comment: "App filter option")))
            .onChange(of: dockPreviewMode) { _ in
                if appFilter == .dock && dockPreviewMode == "always" {
                    appFilter = .all
                }
            }
        }

        ToolbarItem(placement: .automatic) {
            Button(action: refreshDisplayedIcons) {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("Refresh Icon Display")
            .help("Refresh Icon Display")
            .keyboardShortcut("r", modifiers: .command)
        }

        ToolbarItem(placement: .automatic) {
            Menu {
                Button(action: showFileIcons) {
                    Label("Change File Icons…", systemImage: "doc.on.doc")
                }

                Divider()

                Button {
                    iconManager.refresh()
                } label: {
                    Label("Refresh App List", systemImage: "arrow.triangle.2.circlepath")
                }

                Button {
                    iconManager.needsSetupCheck = true
                } label: {
                    Label("Check Setup Status", systemImage: "stethoscope")
                }

                Button {
                    Task {
                        _ = await DockRefreshService.refreshTwice()
                    }
                } label: {
                    Label("Refresh Dock", systemImage: "dock.rectangle")
                }

                Divider()

                Button {
                    confirmRestoreSaved = true
                } label: {
                    Label("Restore Cached Icons", systemImage: "arrow.clockwise")
                }
                .disabled(iconManager.isRestoring || actionProgress != nil)

                Divider()

                Button {
                    confirmAllApps = true
                } label: {
                    Label("Escape Squircle Jail (All Apps)", systemImage: "square.dashed")
                }
                .disabled(iconManager.isRestoring || iconManager.isRefreshing)
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .help("Actions")
            .accessibilityLabel("Actions")
        }
    }

    @MainActor
    private func restoreCachedIcons() async {
        await performIconAction(progress: "Restoring icons...", failure: "Error Restoring Icons") {
            let result = try await iconManager.restoreAllCachedIcons()
            return IconActionAlert(
                title: result.failed.isEmpty ? "Restore Complete" : "Icon Restoration Failed",
                message: result.details
            )
        }
    }

    @MainActor
    private func escapeAllIcons() async {
        await performIconAction(progress: "Escape Squircle Jail (All Apps)", failure: "Escape Failed") {
            let result = try await iconManager.escapeSquircleJailAll()
            if result.processed == 0 && result.failed.isEmpty {
                return IconActionAlert(
                    title: "No Apps to Process",
                    message: NSLocalizedString("All apps already have custom icons or could not be processed.", comment: "")
                )
            }
            let counts = String(
                format: NSLocalizedString("%d apps escaped, %d skipped, %d failed.", comment: ""),
                result.processed, result.skipped, result.failed.count
            )
            let errors = result.failed.prefix(5).map { "\($0.0): \($0.1.localizedDescription)" }
            return IconActionAlert(
                title: result.failed.isEmpty ? "Squircle Jail Escape Complete" : "Escape Failed",
                message: errors.isEmpty ? counts : counts + "\n\n" + errors.joined(separator: "\n")
            )
        }
    }

    @MainActor
    private func restoreDefault(for app: AppItem) async {
        await performIconAction(progress: "Restoring \(app.name)", failure: "Restore Failed") {
            try await Task.detached(priority: .userInitiated) {
                try IconManager.shared.removeIcon(from: app)
            }.value
            return IconActionAlert(title: "Restore Complete", message: app.name)
        }
    }

    @MainActor
    private func escapeIcon(for app: AppItem) async {
        await performIconAction(progress: "Applying icon…", failure: "Escape Failed") {
            try await Task.detached(priority: .userInitiated) {
                try IconManager.shared.escapeSquircleJail(for: app)
            }.value
            return IconActionAlert(title: "Squircle Jail Escape Complete", message: app.name)
        }
    }

    private struct IconActionAlert {
        let title: LocalizedStringKey
        let message: String
    }

    @MainActor
    private func performIconAction(
        progress: LocalizedStringKey,
        failure: LocalizedStringKey,
        operation: () async throws -> IconActionAlert
    ) async {
        guard actionProgress == nil else { return }
        guard !iconManager.isRestoring else {
            actionAlert = IconActionAlert(
                title: "Restoring icons...",
                message: NSLocalizedString("Please wait for the current operation to finish.", comment: "")
            )
            return
        }
        actionProgress = progress
        defer { actionProgress = nil }
        do {
            actionAlert = try await operation()
        } catch {
            actionAlert = IconActionAlert(title: failure, message: error.localizedDescription)
        }
    }

    /// Restarts the Dock process to force icon refresh.
    static func refreshDock() {
        Task {
            _ = await DockRefreshService.refreshTwice()
        }
    }
}

struct IconView: View {
    let app: AppItem
    let refreshTrigger: UUID
    var isCustomized: Bool = false
    var isFolder: Bool = false
    @State private var icon: NSImage?

    var body: some View {
        HStack {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(nsImage: isFolder
                              ? NSWorkspace.shared.icon(for: .folder)
                              : NSWorkspace.shared.icon(for: .applicationBundle))
                            .resizable()
                            .scaledToFit()
                            .opacity(0.3)
                    }
                }
                .frame(width: 32, height: 32)

                if isCustomized {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.green, Color(.windowBackgroundColor))
                        .offset(x: 2, y: 2)
                }
            }

            Text(app.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: refreshTrigger) {
            let loaded = await AppIconCache.shared.displayIcon(for: app.url, isFolder: isFolder)
            guard !Task.isCancelled else { return }
            icon = loaded
        }
    }
}

// MARK: - Dock Glass Effect

struct DockGlassModifier: ViewModifier {
    @AppStorage(DockPreviewPolicy.followsSystemKey) private var followsSystem = true
    @AppStorage(DockPreviewPolicy.tintKey) private var tint = DockPreviewPolicy.defaultTint
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var windowScheme
    let wallpaper: DockImageTone?
    var metrics: DockStripMetrics = .standard

    @available(macOS 26, *)
    private func glass(for style: DockPreviewPolicy.GlassStyle) -> Glass {
        switch style {
        case .regular: return .regular
        case .clear: return .clear
        case .tinted(let strength): return .clear.tint(Color(white: 0.20).opacity(0.68 * strength))
        }
    }

    private func scheme(for style: DockPreviewPolicy.GlassStyle) -> ColorScheme {
        if style == .regular { return windowScheme }
        if case .tinted(let amount) = style, amount > 0.7 { return .dark }
        switch wallpaper {
        case .dark: return .dark
        case .light: return .light
        case nil: return windowScheme
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: metrics.cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            let style = DockPreviewPolicy.glassStyle(
                followsSystem: followsSystem, hasWallpaper: wallpaper != nil,
                reduceTransparency: reduceTransparency, value: tint
            )
            content
                .glassEffect(glass(for: style), in: shape)
                .environment(\.colorScheme, scheme(for: style))
        } else {
            content.background(.regularMaterial, in: shape)
        }
    }
}

// MARK: - Dock Preview

struct DockBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct DockWallpaperToneKey: PreferenceKey {
    static let defaultValue: DockImageTone? = nil
    static func reduce(value: inout DockImageTone?, nextValue: () -> DockImageTone?) {
        value = nextValue() ?? value
    }
}

/// NSScreen.main can belong to Settings or another window on a different display.
private struct PreviewScreenReader: NSViewRepresentable {
    let changed: (NSScreen?) -> Void

    final class Probe: NSView {
        var changed: ((NSScreen?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(reportScreen),
                                                   name: NSWindow.didChangeScreenNotification, object: window)
            DispatchQueue.main.async { [weak self] in self?.reportScreen() }
        }

        @objc private func reportScreen() { changed?(window?.screen) }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.changed = changed }
}

struct DockPreviewWallpaper: View {
    let barHeight: CGFloat
    var metrics: DockStripMetrics = .standard
    var fadeScale: CGFloat = 1
    @AppStorage("wallpaperBleed") private var fadeLength: Double = 60
    @AppStorage(DockPreviewPolicy.imageBlurKey) private var imageBlur: Double = 0
    @State private var screen: NSScreen?
    @State private var refreshID = 0
    @State private var source: DesktopWallpaper?
    @State private var displaySize: CGSize = .zero
    @State private var band: DockWallpaperBand?

    var body: some View {
        GeometryReader { geo in
            if let band {
                let blur = DockPreviewPolicy.bounded(imageBlur, to: DockPreviewPolicy.imageBlurRange)
                let fade = DockPreviewPolicy.bounded(fadeLength, to: DockPreviewPolicy.fadeRange) * fadeScale
                let topFade: CGFloat = 56
                let extent = topFade + barHeight
                let scale = max(metrics.scale, geo.size.width / band.size.width, extent / band.size.height)
                let photo = Image(decorative: band.desktop, scale: 1)
                    .resizable()
                    .frame(width: band.size.width * scale, height: band.size.height * scale)
                // The picture ends at the screen edge. Mirror its last section
                // into the fade instead of stretching a few rows into streaks.
                VStack(spacing: 0) {
                    photo.frame(width: geo.size.width, height: extent, alignment: .bottom)
                        .clipped()
                    photo.frame(width: geo.size.width, height: DockPreviewPolicy.fadeRange.upperBound * fadeScale,
                                alignment: .bottom)
                        .clipped()
                        .scaleEffect(x: 1, y: -1)
                }
                .blur(radius: blur * metrics.scale, opaque: true)
                .clipped()
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black.opacity(0.25), .black],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: topFade)
                        Color.black.frame(height: barHeight)
                        LinearGradient(colors: [.black, .black.opacity(0.38), .black.opacity(0.12), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: fade)
                    }
                }
                .offset(y: -topFade)
            }
        }
        .frame(height: barHeight)
        .preference(key: DockWallpaperToneKey.self, value: band?.tone)
        .background(PreviewScreenReader { newScreen in
            screen = newScreen
            refreshID &+= 1
        })
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshID &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            refreshID &+= 1
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)) { _ in
            refreshID &+= 1
        }
        .task(id: refreshID) {
            guard let screen else { return }
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let uuid = number.flatMap { CGDisplayCreateUUIDFromDisplayID($0.uint32Value)?.takeRetainedValue() }
            let displayID = uuid.map { CFUUIDCreateString(nil, $0) as String }
            let next = DesktopWallpaper.resolve(desktopURL: NSWorkspace.shared.desktopImageURL(for: screen),
                                                displayID: displayID)
            let size = screen.frame.size
            guard next != source || size != displaySize || band == nil else { return }
            let frame = await next.dockBand(display: size)
            guard !Task.isCancelled else { return }
            source = next
            displaySize = size
            band = frame
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct DockPreviewBar: View {
    let allApps: [AppItem]
    let dockLayout: DockLayout
    let selection: AppItem.ID?
    let refreshTrigger: UUID
    let wallpaper: DockImageTone?
    var appFilter: AppFilter = .all
    var customizedPaths: Set<String> = []
    var onSelectApp: ((AppItem) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func shouldShow(_ app: AppItem) -> Bool {
        switch appFilter {
        case .customized:
            return customizedPaths.contains(app.id)
        case .notCustomized:
            return !customizedPaths.contains(app.id)
        default:
            return true
        }
    }

    private var resolvedApps: (pinned: [AppItem], runningOnly: [AppItem]) {
        let apps = dockLayout.resolvedApps(in: allApps)
        return (apps.pinned.filter(shouldShow), apps.runningOnly.filter(shouldShow))
    }

    private var restartButton: some View {
        Button {
            IconList.refreshDock()
        } label: {
            Label("Refresh Dock", systemImage: "arrow.clockwise")
                .font(.caption)
        }
        .controlSize(.small)
        .help("Restart the Dock to refresh all icons")
    }

    private func tile(_ app: AppItem) -> some View {
        Button {
            onSelectApp?(app)
        } label: {
            DockPreviewIcon(app: app, refreshTrigger: refreshTrigger,
                            isRunning: dockLayout.indicatesRunning(app))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: app.name))
        .help(Text(verbatim: app.name))
    }

    private func strip(pinned: [AppItem], runningOnly: [AppItem]) -> some View {
        let metrics = DockStripMetrics.standard
        let apps = pinned + runningOnly
        let divider = pinned.isEmpty ? nil : runningOnly.first?.id
        let row = HStack(spacing: 0) {
            ForEach(apps) { app in
                tile(app).overlay(alignment: .leading) {
                    if app.id == divider {
                        Capsule()
                            .fill(.primary.opacity(0.27))
                            .frame(width: 1, height: metrics.iconSize)
                            .accessibilityHidden(true)
                    }
                }
                .id(app.id)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        return GeometryReader { geo in
            let width = metrics.viewportWidth(count: apps.count, available: geo.size.width)
            Group {
                if width >= CGFloat(apps.count) * metrics.pitch {
                    row
                } else {
                    scrollingStrip(row, selection: apps.first(where: { $0.id == selection })?.id)
                }
            }
            .frame(width: width, height: metrics.height)
            .padding(.horizontal, metrics.inset)
            .modifier(DockGlassModifier(wallpaper: wallpaper))
            .frame(maxWidth: .infinity)
        }
        .frame(height: metrics.height)
    }

    private func scrollingStrip(_ row: some View, selection: AppItem.ID?) -> some View {
        ScrollViewReader { proxy in
            Group {
                if #available(macOS 14, *) {
                    ScrollView(.horizontal, showsIndicators: false) { row.scrollTargetLayout() }
                        .scrollTargetBehavior(.viewAligned)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) { row }
                }
            }
            .mask { scrollMask }
            .onAppear { if let selection { proxy.scrollTo(selection) } }
            .onChange(of: selection) { id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private var scrollMask: some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: 6)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: 6)
        }
    }

    var body: some View {
        let apps = resolvedApps
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Dock Preview")
                    .font(.headline)
                    .foregroundStyle(wallpaper == .dark ? Color.white : wallpaper == .light ? .black : .primary)
                    .shadow(color: wallpaper == .dark ? .black.opacity(0.8) : .clear, radius: 2, y: 1)
                Spacer()
                if #available(macOS 26, *) {
                    restartButton.buttonStyle(.glass)
                } else {
                    restartButton.buttonStyle(.bordered)
                }
            }
            .padding(.leading, 4)
            .frame(minHeight: 28)

            if apps.pinned.isEmpty && apps.runningOnly.isEmpty {
                Text("No Dock apps found")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding()
            } else {
                strip(pinned: apps.pinned, runningOnly: apps.runningOnly)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct DockPreviewIcon: View {
    let app: AppItem
    let refreshTrigger: UUID
    let isRunning: Bool
    var metrics: DockStripMetrics = .standard
    @Environment(\.colorScheme) private var scheme
    @State private var icon: NSImage?
    @State private var calendarFace: DockImageTone?

    @ViewBuilder
    private var artwork: some View {
        if let calendarFace {
            DockCalendarPreview(size: metrics.iconSize, tone: calendarFace)
        } else {
            Image(nsImage: icon ?? NSWorkspace.shared.icon(for: .applicationBundle))
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .opacity(icon == nil ? 0.3 : 1)
        }
    }

    var body: some View {
        artwork
            .frame(width: metrics.iconSize, height: metrics.iconSize)
            .frame(width: metrics.pitch, height: metrics.height)
            .overlay(alignment: .bottom) {
                if isRunning {
                    Circle()
                        .fill(scheme == .dark ? Color.white.opacity(0.88) : .black.opacity(0.68))
                        .frame(width: 3 * metrics.scale, height: 3 * metrics.scale)
                        .padding(.bottom, 4 * metrics.scale)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .task(id: refreshTrigger) {
                let loaded = await AppIconCache.shared.displayIcon(for: app.url)
                guard !Task.isCancelled else { return }
                icon = loaded
                let showsDate = DockPreviewPolicy.showsCalendarDate(
                    path: app.comparisonPath, hasCustomIcon: IconManager.shared.hasCustomIcon(app: app)
                )
                calendarFace = showsDate ? loaded.flatMap(DockImageTone.calendarFace) : nil
            }
    }
}

/// NSWorkspace supplies a static Calendar icon. Match the date locally,
/// without loading the system's Dock plug-in into IconChanger.
private struct DockCalendarPreview: View {
    let size: CGFloat
    let tone: DockImageTone

    private var background: LinearGradient {
        let colors: [Color] = tone == .dark
            ? [Color(white: 0.14), Color(white: 0.065)]
            : [.white, Color(white: 0.98)]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            let label = DockPreviewPolicy.calendarLabel(for: context.date)
            let side = size * 0.8125
            RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                .fill(background)
                .overlay {
                    RoundedRectangle(cornerRadius: side * 0.225, style: .continuous)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.18), radius: 1, y: 1)
                .frame(width: side, height: side)
                .overlay {
                    Text(verbatim: label.weekday)
                        .font(.system(size: side * 0.18, weight: .semibold))
                        .foregroundStyle(Color(red: 1, green: 0.18, blue: 0.17))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(width: side * 0.86)
                        .offset(y: -side * 0.28)
                    Text(verbatim: label.day)
                        .font(.system(size: side * 0.54, weight: .medium))
                        .foregroundStyle(tone == .dark ? Color.white : .black)
                        .offset(y: side * 0.12)
                }
        }
    }
}

private struct RestoreProgressView: View {
    let appName: String
    let current: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Restoring \(appName)")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer()
                Text("\(current)/\(total)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: Double(current), total: Double(max(total, 1)))
                .progressViewStyle(.linear)
        }
        .frame(width: 280)
        .padding(12)
        .modifier(RestoreProgressBackground())
    }
}

private struct RestoreProgressBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
        }
    }
}
