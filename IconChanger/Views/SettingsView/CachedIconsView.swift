//
//  CachedIconsView.swift
//  IconChanger
//

import SwiftUI

private struct CachedIconDisplayItem: Identifiable {
    let appPath: String
    let appName: String
    let timestamp: Date
    let cache: IconCache?
    let appearanceConfiguration: AppearanceIconConfiguration?

    var id: String { appPath }

    func iconURL(for appearance: IconAppearance) -> URL? {
        guard let fileName = appearanceConfiguration?.fileName(for: appearance) else {
            return nil
        }
        return AppPaths.appearanceIconsDirectory.appendingPathComponent(fileName)
    }
}

private struct CacheRemoval {
    let targets: Set<IconCacheSelectionTarget>
    let isAll: Bool
    let appName: String?
}

struct CachedIconsView: View {
    @StateObject private var iconManager = IconManager.shared
    @State private var items: [CachedIconDisplayItem] = []
    @State private var selection: Set<IconCacheSelectionTarget> = []
    @State private var restoreTask: Task<Void, Never>?
    @State private var showingRestore = false
    @State private var restoreResult: IconManager.RestoreResult?
    @State private var restoreError: String?
    @State private var stopRequested = false
    @State private var currentAppName = ""
    @State private var completed = 0
    @State private var total = 0
    @State private var pendingRemoval: CacheRemoval?
    @FocusState private var listFocused: Bool

    private var isBusy: Bool { restoreTask != nil || iconManager.isRestoring }

    private var selectedPaths: Binding<Set<String>> {
        Binding(
            get: { IconAppearancePolicy.selectedApplicationPaths(in: selection) },
            set: { paths in
                // Native row selection replaces slot selections. A slot button
                // can subsequently narrow a specific row to just Light or Dark.
                guard paths != IconAppearancePolicy.selectedApplicationPaths(in: selection) else { return }
                selection = Set(paths.map(IconCacheSelectionTarget.application))
            }
        )
    }

    private var isAllSelected: Bool {
        !items.isEmpty && items.allSatisfy {
            selection.contains(.application($0.appPath))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                emptyState
            } else {
                cacheList
                actionBar
            }
        }
        .disabled(isBusy)
        .onAppear(perform: loadItems)
        .onChange(of: iconManager.iconRefreshTrigger) { _ in
            if restoreTask == nil { loadItems() }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .appearanceIconStoreDidChange)
        ) { _ in
            if restoreTask == nil { loadItems() }
        }
        .sheet(isPresented: $showingRestore) {
            restoreProgress
                .interactiveDismissDisabled(restoreTask != nil)
        }
        .confirmationDialog(
            deleteConfirmationTitle,
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingRemoval
        ) { removal in
            Button(
                removal.isAll ? "Clear All Cache" : "Remove Selected",
                role: .destructive
            ) {
                remove(removal)
            }
            Button("Cancel", role: .cancel) { }
        } message: { _ in
            Text("This action cannot be undone. Removed icons must be assigned again.")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "archivebox")
                .font(.system(size: 50))
                .foregroundColor(.secondary)
                .padding(.bottom, 10)

            Text("No cached icons found")
                .font(.headline)
                .foregroundColor(.secondary)

            Text("Applied icons and Light/Dark icon choices appear here.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var cacheList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Name")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Light")
                    .frame(width: 54)
                Text("Dark")
                    .frame(width: 54)
            }
            .font(.caption)
            .foregroundColor(.secondary)
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 5)

            List(items, selection: selectedPaths) { item in
                CachedIconRow(
                    item: item,
                    lightSelected: selection.contains(.appearance(item.appPath, .light)),
                    darkSelected: selection.contains(.appearance(item.appPath, .dark)),
                    onSelectAppearance: { appearance in
                        listFocused = true
                        selection = IconAppearancePolicy.toggling(
                            .appearance(item.appPath, appearance),
                            in: selection
                        )
                    },
                    onRestore: {
                        startRestore(targets: [.application(item.appPath)])
                    },
                    onRemove: {
                        pendingRemoval = CacheRemoval(
                            targets: [.application(item.appPath)], isAll: false, appName: item.appName
                        )
                    }
                )
                .padding(.vertical, 3)
                .tag(item.appPath)
            }
            .accessibilityLabel("Icon Cache")
            .focused($listFocused)
            .onDeleteCommand(perform: selection.isEmpty ? nil : requestRemoval)
            .onExitCommand { selection.removeAll() }

            if selection.count > Set(selection.map(\.appPath)).count {
                Text("When both icons are selected, Restore Selected uses the current system appearance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal)
            }
        }
    }

    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                cacheActions
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 8) {
                cacheActions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    @ViewBuilder
    private var cacheActions: some View {
        Button {
            startRestore()
        } label: {
            Label("Restore All", systemImage: "arrow.clockwise")
        }
        .disabled(items.isEmpty)

        Button {
            startRestore(targets: selection)
        } label: {
            Label("Restore Selected", systemImage: "arrow.clockwise.circle")
        }
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(selection.isEmpty)

        Button(role: .destructive, action: requestRemoval) {
            Label("Remove Selected", systemImage: "trash")
        }
        .disabled(selection.isEmpty)
    }

    private var restoreProgress: some View {
        VStack(spacing: 16) {
            if restoreTask != nil {
                let progress = iconManager.restoreProgress
                let name = total == 0 ? iconManager.restoringAppName : currentAppName
                let count = total == 0 ? progress.total : total
                let finished = total == 0 ? progress.current : completed

                Text("Restoring icons...").font(.headline)
                if count > 0 {
                    ProgressView(value: Double(finished), total: Double(count)) {
                        Text(name).lineLimit(1).truncationMode(.middle)
                    } currentValueLabel: {
                        Text(verbatim: "\(finished) / \(count)").monospacedDigit()
                    }
                } else {
                    ProgressView()
                }
                if stopRequested {
                    Text("Please wait for the current operation to finish.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Button("Cancel") {
                    stopRequested = true
                    restoreTask?.cancel()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(stopRequested)
            } else {
                if stopRequested {
                    Text("Restore Canceled").font(.headline)
                } else if restoreError != nil {
                    Text("Icon Restoration Failed").font(.headline)
                } else {
                    Text("Restore Complete").font(.headline)
                }
                if let result = restoreResult {
                    Text(result.summary).multilineTextAlignment(.center)
                }
                if let restoreError {
                    ScrollView {
                        Text(restoreError)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 120)
                }
                Button("Done") { showingRestore = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 340)
    }

    private var deleteConfirmationTitle: String {
        guard let removal = pendingRemoval else { return "" }
        if let appName = removal.appName {
            return NSLocalizedString("Remove Application Cache", comment: "Cache confirmation") + " — " + appName
        }
        if removal.isAll {
            return String(
                format: NSLocalizedString(
                    "Are you sure you want to clear all %lld cached applications?",
                    comment: "Clear all icon caches confirmation"
                ),
                removal.targets.count
            )
        }
        return String(
            format: NSLocalizedString(
                "Are you sure you want to remove %lld selected cache item(s)?",
                comment: "Remove selected icon cache entries confirmation"
            ),
            removal.targets.count
        )
    }

    private func loadItems() {
        let caches = IconCacheManager.shared.getAllCachedIcons()
        let configurations = AppearanceIconStore.shared.getAllConfigurations()
        let cacheByPath = Dictionary(uniqueKeysWithValues: caches.map { ($0.appPath, $0) })
        let configurationByPath = Dictionary(
            uniqueKeysWithValues: configurations.map { ($0.appPath, $0) }
        )
        let allPaths = Set(cacheByPath.keys).union(configurationByPath.keys)

        items = allPaths.map { appPath in
            let cache = cacheByPath[appPath]
            let configuration = configurationByPath[appPath]
            return CachedIconDisplayItem(
                appPath: appPath,
                appName: cache?.appName
                    ?? configuration?.appName
                    ?? URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent,
                timestamp: max(
                    cache?.timestamp ?? Date.distantPast,
                    configuration?.updatedAt ?? Date.distantPast
                ),
                cache: cache,
                appearanceConfiguration: configuration
            )
        }
        .sorted {
            $0.timestamp == $1.timestamp ? $0.appPath < $1.appPath : $0.timestamp > $1.timestamp
        }

        let validPaths = Set(items.map(\.appPath))
        selection = Set(selection.filter { target in
            guard validPaths.contains(target.appPath) else { return false }
            switch target {
            case .application:
                return true
            case .appearance(let appPath, let appearance):
                return configurationByPath[appPath]?.fileName(for: appearance) != nil
            }
        })
    }

    private func startRestore(targets: Set<IconCacheSelectionTarget>? = nil) {
        guard !isBusy, targets?.isEmpty != true else { return }
        restoreResult = nil
        restoreError = nil
        currentAppName = ""
        completed = 0
        total = 0
        stopRequested = false
        showingRestore = true
        restoreTask = Task { @MainActor in
            defer {
                restoreTask = nil
                loadItems()
            }
            do {
                let result: IconManager.RestoreResult
                if let targets {
                    result = await restoreSelected(targets)
                } else {
                    result = try await iconManager.restoreAllCachedIcons()
                }
                restoreResult = result
                if !result.failed.isEmpty {
                    restoreError = result.failed.prefix(5).map { name, error in
                        "\(name): \(error.localizedDescription)"
                    }.joined(separator: "\n")
                }
            } catch {
                restoreError = error.localizedDescription
            }
        }
    }

    private func restoreSelected(
        _ selection: Set<IconCacheSelectionTarget>
    ) async -> IconManager.RestoreResult {
        let targets = IconAppearancePolicy.restoreTargets(
            for: items.map(\.appPath),
            selection: selection,
            currentAppearance: SystemAppearanceMonitor.readAppearance()
        )
        let byPath = Dictionary(uniqueKeysWithValues: items.map { ($0.appPath, $0) })
        total = targets.count
        var result = IconManager.RestoreResult()
        for target in targets {
            guard !Task.isCancelled, let item = byPath[target.appPath] else { break }
            currentAppName = item.appName
            defer { completed += 1 }
            guard FileManager.default.fileExists(atPath: item.appPath) else {
                result.skippedNotInstalled += 1
                continue
            }
            do {
                switch target {
                case .application:
                    if try await iconManager.restoreCachedIcon(
                        for: try appItem(path: item.appPath, name: item.appName),
                        refreshDock: false
                    ) {
                        result.restored += 1
                    } else {
                        result.skippedNoEligibleIcon += 1
                    }
                case .appearance(_, let appearance):
                    try await restore(item: item, appearance: appearance)
                    result.restored += 1
                }
            } catch {
                result.failed.append((item.appName, error))
            }
        }
        if result.restored > 0 {
            _ = await DockRefreshService.refreshTwice()
        }
        return result
    }

    private func restore(
        item: CachedIconDisplayItem,
        appearance: IconAppearance
    ) async throws {
        guard let iconURL = item.iconURL(for: appearance),
              let image = NSImage(contentsOf: iconURL) else {
            throw RestoreError.iconFileNotFound(item.appName)
        }
        try await iconManager.setIconWithoutCaching(
            image,
            app: try appItem(path: item.appPath, name: item.appName),
            diagnosticsOperation: .restore,
            diagnosticsSource: .manual,
            diagnosticsIconKind: "appearance_\(appearance.rawValue)",
            diagnosticsIconPath: iconURL.path
        )
        AppearanceIconStore.shared.markApplied(appearance, for: item.appPath)
        IconCacheManager.shared.updateTimestamp(for: item.appPath)
    }

    private func appItem(path: String, name: String) throws -> AppItem {
        guard FileManager.default.fileExists(atPath: path) else {
            throw RestoreError.appNotFound(name)
        }
        if let existing = iconManager.apps.first(where: { $0.url.universalPath() == path }) {
            return existing
        }
        return AppItem(
            name: name,
            url: URL(fileURLWithPath: path),
            originalAppInfo: nil
        )
    }

    private func requestRemoval() {
        guard !isBusy, !selection.isEmpty else { return }
        pendingRemoval = CacheRemoval(targets: selection, isAll: isAllSelected, appName: nil)
    }

    private func remove(_ removal: CacheRemoval) {
        guard !isBusy else { return }
        let cache = IconCacheManager.shared
        let appearances = AppearanceIconStore.shared
        // Clear both stores in one pass only if the confirmed set still covers every row.
        if removal.isAll,
           cache.getAllCachedIcons().allSatisfy({ removal.targets.contains(.application($0.appPath)) }),
           appearances.getAllConfigurations().allSatisfy({ removal.targets.contains(.application($0.appPath)) }) {
            cache.clearCache()
            appearances.clearAll()
            loadItems()
            return
        }
        for target in removal.targets {
            switch target {
            case .application(let appPath):
                cache.removeCachedIcon(for: appPath)
                appearances.removeConfiguration(for: appPath)
            case .appearance(let appPath, let appearance):
                appearances.removeSlot(for: appPath, appearance: appearance)
            }
        }
        loadItems()
    }
}

private struct CachedIconRow: View {
    let item: CachedIconDisplayItem
    let lightSelected: Bool
    let darkSelected: Bool
    let onSelectAppearance: (IconAppearance) -> Void
    let onRestore: () -> Void
    let onRemove: () -> Void

    @State private var cachedImage: NSImage?
    @State private var lightImage: NSImage?
    @State private var darkImage: NSImage?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        HStack(spacing: 10) {
            iconPreview(image: cachedImage, fallbackSystemImage: item.appPath.lowercased().hasSuffix(".app") ? "app" : "folder")
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.appName)
                    .font(.headline)
                    .lineLimit(1)
                    .help(item.appPath)

                Label(Self.dateFormatter.string(from: item.timestamp), systemImage: "clock")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)

            appearanceSlot(.light, image: lightImage, selected: lightSelected)
            appearanceSlot(.dark, image: darkImage, selected: darkSelected)
        }
        .contextMenu {
            Button(action: onRestore) {
                Label("Restore This Icon", systemImage: "arrow.clockwise")
            }

            Divider()

            Button(role: .destructive, action: onRemove) {
                Label("Remove Application Cache", systemImage: "trash")
            }
        }
        .task(id: [item.cache?.iconFileName, item.appearanceConfiguration?.lightIconFileName,
                   item.appearanceConfiguration?.darkIconFileName]) {
            cachedImage = nil
            lightImage = nil
            darkImage = nil
            async let cached = loadImage(
                item.cache.map {
                    IconCacheManager.cacheDirectory.appendingPathComponent($0.iconFileName)
                }
            )
            async let light = loadImage(item.iconURL(for: .light))
            async let dark = loadImage(item.iconURL(for: .dark))
            let images = await (cached, light, dark)
            guard !Task.isCancelled else { return }
            (cachedImage, lightImage, darkImage) = images
            if item.cache == nil {
                let url = URL(fileURLWithPath: item.appPath)
                let current = await AppIconCache.shared.displayIcon(
                    for: url, isFolder: url.pathExtension.lowercased() != "app"
                )
                if !Task.isCancelled { cachedImage = current }
            }
        }
    }

    private func appearanceSlot(
        _ appearance: IconAppearance,
        image: NSImage?,
        selected: Bool
    ) -> some View {
        let hasAssignment = item.appearanceConfiguration?.fileName(for: appearance) != nil
        return Button {
            onSelectAppearance(appearance)
        } label: {
            iconPreview(image: image, fallbackSystemImage: appearance.systemImage)
                .frame(width: 32, height: 32)
                .frame(width: 54, height: 40)
                .background(selectionBackground(selected: selected))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!hasAssignment)
        .accessibilityLabel(Text(verbatim: item.appName + ", " + appearance.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .topTrailing) {
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .help(
            !hasAssignment
                ? String(
                    format: NSLocalizedString(
                        "No %@ icon assigned",
                        comment: "Missing appearance icon tooltip"
                    ),
                    appearance.displayName
                )
                : String(
                    format: NSLocalizedString(
                        "Select %@ icon",
                        comment: "Appearance icon selection tooltip"
                    ),
                    appearance.displayName
                )
        )
    }

    private func iconPreview(
        image: NSImage?,
        fallbackSystemImage: String
    ) -> some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: fallbackSystemImage)
                    .resizable()
                    .scaledToFit()
                    .padding(6)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func selectionBackground(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(selected ? Color.accentColor.opacity(0.2) : Color.clear)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.accentColor.opacity(0.7), lineWidth: 1)
                }
            }
    }

    private func loadImage(_ url: URL?) async -> NSImage? {
        guard let url else { return nil }
        let data = await Task.detached(priority: .utility) {
            try? Data(contentsOf: url)
        }.value
        return data.flatMap(NSImage.init(data:))
    }
}
