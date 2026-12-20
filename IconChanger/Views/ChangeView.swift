//
//  ChangeView.swift
//  IconChanger
//

import SwiftUI
import UniformTypeIdentifiers
import LaunchPadManagerDBHelper

struct ChangeView: View {
    @AppStorage(IconGridLayout.sizeKey) private var iconGridSize = IconGridLayout.defaultSize

    @State var inIcons: [URL] = []
    @State private var currentIcon: NSImage?
    @State var isLoadingIcons = false
    @State var totalIconsCount: Int = 0
    @State var validIcons: [IconRes] = []
    let setPath: AppItem
    let requestRestore: () -> Void

    @StateObject private var iconManager = IconManager.shared

    @State var isExpanded: Bool = false

    @State private var importedPreview: LocalIconImport?
    @State private var showClearHistoryConfirm = false

    @State var setAlias: String? = nil

    @State var selectedStyle: IconStyle = .all
    @State private var loadIconsTask: Task<Void, Never>? = nil
    @State private var currentLoadToken = UUID()
    @State private var setIconError: String?
    @State private var isDragOver = false
    @State private var fetchError: String? = nil
    @State private var appFavorites: [FavoriteIcon] = []
    @State private var appHistory: [IconHistoryEntry] = []
    @State private var appearanceConfiguration: AppearanceIconConfiguration?
    @State private var isHistoryExpanded = false
    @State private var hasLoadedLocalIcons = false
    @State private var hasRequestedIcons = false
    @State private var pendingAutomaticLoadToken: UUID?
    @State private var remoteAlias: String?
    @AppStorage(IconFetchInteractionPolicy.automaticallyLoadIconsKey)
    private var automaticallyLoadIcons =
        IconFetchInteractionPolicy.defaultAutomaticallyLoadIcons
    @AppStorage("extendedSearch") private var extendedSearch = false

    var body: some View {
        GeometryReader { geometry in
            let imageSize = IconGridLayout.size(for: iconGridSize)
            let numberOfColumns = IconGridLayout.columnCount(width: geometry.size.width, iconSize: imageSize)
            let columns = Array(repeating: GridItem(.fixed(imageSize), spacing: IconGridLayout.spacing), count: numberOfColumns)

            ScrollView() {
                VStack {
                    targetHeader
                    appearanceDetails
                    Divider().padding(.vertical, 6)

                    // MARK: - Favorites
                    if !appFavorites.isEmpty {
                        HStack {
                            Label("Favorites", systemImage: "star.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        LazyVGrid(columns: columns, alignment: .leading) {
                            ForEach(appFavorites) { fav in
                                FavoriteImageView(favorite: fav, setPath: setPath) {
                                    IconFavoriteManager.shared.removeFavorite(fav)
                                    refreshFavorites()
                                }
                                .frame(width: imageSize, height: imageSize)
                            }
                        }

                        Divider().padding(.vertical, 10)
                    }

                    // MARK: - Local
                    if !hasLoadedLocalIcons {
                        ProgressView("Loading").controlSize(.small)
                    } else if !inIcons.isEmpty {
                        sectionTitle("Local", icon: "folder", expanded: $isExpanded, canExpand: inIcons.count > numberOfColumns)
                        LazyVGrid(columns: columns, alignment: .leading) {
                            ForEach(inIcons.prefix(isExpanded ? inIcons.count : numberOfColumns), id: \.self) { icon in
                                LocalImageView(url: icon, setPath: setPath) { image in
                                    addToFavorites(image: image, source: "Local")
                                }
                                .frame(width: imageSize, height: imageSize)
                            }
                        }
                        Divider().padding(.vertical, 10)
                    }

                    // MARK: - macOSicons.com
                    HStack {
                        Label("macOSicons.com", systemImage: "globe")
                            .font(.headline)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Picker("Style", selection: $selectedStyle) {
                            ForEach(IconStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .pickerStyle(.menu)
                        .onChange(of: selectedStyle) { _ in
                            resetRemoteIcons()
                            handleIconFetchEvent(.styleChanged)
                        }

                        if fetchError == nil {
                            Button {
                                handleIconFetchEvent(
                                    hasRequestedIcons ? .userRequestedRefresh : .userRequestedLoad
                                )
                            } label: {
                                Label(
                                    hasRequestedIcons ? NSLocalizedString("Refresh", comment: "Remote icons") : NSLocalizedString("Load Icons", comment: "Remote icons"),
                                    systemImage: hasRequestedIcons ? "arrow.clockwise" : "icloud.and.arrow.down"
                                )
                            }
                            .disabled(isLoadingIcons)
                        }
                    }

                    HStack(spacing: 12) {
                        Toggle("Auto-load", isOn: $automaticallyLoadIcons)
                            .toggleStyle(.checkbox)
                            .fixedSize()
                        Spacer()
                        if !isLoadingIcons && !validIcons.isEmpty {
                            Text(String(format: NSLocalizedString("%d of %d icons", comment: "Loaded icon count"), validIcons.count, totalIconsCount))
                                .foregroundStyle(.secondary)
                        }
                        Text("Online searches use your API allowance.")
                            .foregroundStyle(.secondary)
                    }
                    .font(.caption)
                    .padding(.vertical, 4)

                    if isLoadingIcons {
                        ProgressView("Loading").controlSize(.small).padding(.vertical)
                    } else if let error = fetchError {
                        VStack(spacing: 8) {
                            Spacer()
                            Image(systemName: "exclamationmark.triangle")
                                .font(.largeTitle)
                                .foregroundColor(.orange)
                            Text(error)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal)
                            Button(NSLocalizedString("Retry", comment: "Retry button")) {
                                handleIconFetchEvent(.userRequestedRefresh)
                            }
                            .padding(.top, 4)
                            Spacer()
                        }
                    } else if hasRequestedIcons && validIcons.isEmpty {
                        VStack(spacing: 8) {
                            Text("No Icons Found")
                                .font(.title3)
                            Text("You can modify the alias name for better results")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Button("Set Alias Name") {
                                setAlias = AliasName.key(for: setPath.url)
                            }
                        }
                        .padding(.vertical)
                    } else if !validIcons.isEmpty {
                        LazyVGrid(columns: columns, alignment: .leading) {
                            ForEach(validIcons) { icon in
                                ImageView(icon: icon, setPath: setPath, onStatusUpdate: { isValid in
                                    if !isValid { validIcons.removeAll { $0.id == icon.id } }
                                }, onFavorite: { image in
                                    addToFavorites(image: image, source: "macOSicons.com")
                                })
                                .frame(width: imageSize, height: imageSize)
                            }
                        }
                    }

                    // MARK: - History
                    if !appHistory.isEmpty {
                        Divider().padding(.vertical, 10)

                        HStack {
                            sectionTitle("History", icon: "clock", expanded: $isHistoryExpanded, canExpand: appHistory.count > numberOfColumns)
                            Button(role: .destructive) {
                                showClearHistoryConfirm = true
                            } label: {
                                Text("Clear")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }

                        LazyVGrid(columns: columns, alignment: .leading) {
                            ForEach(appHistory.prefix(isHistoryExpanded ? appHistory.count : numberOfColumns)) { entry in
                                HistoryImageView(entry: entry, setPath: setPath, onFavorite: { image in
                                    addToFavorites(image: image, source: "History")
                                }, onRemove: {
                                    IconHistoryManager.shared.removeEntry(entry)
                                    refreshHistory()
                                })
                                .frame(width: imageSize, height: imageSize)
                            }
                        }

                    }
                }
                .padding(IconGridLayout.inset)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .background(Color.accentColor.opacity(0.1).cornerRadius(12))
                .opacity(isDragOver ? 1 : 0)
                .animation(.easeInOut(duration: 0.15), value: isDragOver)
        )
        .onDrop(of: [.image, .fileURL], isTargeted: $isDragOver) { providers in
            handleDrop(providers: providers)
        }
        .padding(10)
        .sheet(item: $importedPreview) { preview in
            IconApplicationPreview(image: preview.image, app: setPath)
        }
        .confirmationDialog("Clear icon history?", isPresented: $showClearHistoryConfirm) {
            Button("Clear History", role: .destructive) {
                IconHistoryManager.shared.clearHistory(for: setPath.id)
                refreshHistory()
            }
        } message: {
            Text("This removes saved history for this app. Its current icon will not change.")
        }
        .onAppear {
            remoteAlias = AliasName.getName(for: setPath.url)
            inIcons = iconManager.getIconInPath(setPath.url)
            hasLoadedLocalIcons = true
            refreshFavorites()
            refreshHistory()
            appearanceConfiguration = AppearanceIconStore.shared.configuration(for: setPath.id)
            handleIconFetchEvent(.viewAppeared)
        }
        .sheet(isPresented: Binding(
            get: { setAlias != nil },
            set: { if !$0 { setAlias = nil } }
        )) {
            if let alias = setAlias {
                SetAliasNameView(raw: alias, lastText: AliasName.getName(for: setPath.url) ?? "")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .aliasNamesDidChange)) { _ in
            let alias = AliasName.getName(for: setPath.url)
            guard alias != remoteAlias else { return }
            remoteAlias = alias
            resetRemoteIcons()
            handleIconFetchEvent(.viewAppeared)
        }
        .onChange(of: extendedSearch) { _ in
            resetRemoteIcons()
            handleIconFetchEvent(.viewAppeared)
        }
        .onReceive(NotificationCenter.default.publisher(for: .appearanceIconStoreDidChange)) { _ in
            appearanceConfiguration = AppearanceIconStore.shared.configuration(for: setPath.id)
        }
        .onDisappear {
            cancelIncompleteIconLoad()
        }
        .onChange(of: iconManager.iconRefreshTrigger) { _ in
            inIcons = iconManager.getIconInPath(setPath.url)
            handleIconFetchEvent(.localIconChanged)
            refreshFavorites()
            refreshHistory()
        }
        .onChange(of: automaticallyLoadIcons) { enabled in
            if enabled {
                handleIconFetchEvent(.viewAppeared)
            } else {
                cancelPendingAutomaticLoad()
            }
        }
        .alert("Failed to Set Icon", isPresented: Binding(
            get: { setIconError != nil },
            set: { if !$0 { setIconError = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(setIconError ?? "")
        }
    }

    private var targetHeader: some View {
        HStack(spacing: 12) {
            Group {
                if let currentIcon {
                    Image(nsImage: currentIcon).resizable().scaledToFit()
                } else {
                    Color.clear
                }
            }
            .frame(width: 52, height: 52)
            .accessibilityHidden(true)
            .task(id: iconManager.iconRefreshTrigger) {
                let icon = await AppIconCache.shared.displayIcon(
                    for: setPath.url, isFolder: setPath.url.pathExtension.lowercased() != "app"
                )
                if !Task.isCancelled { currentIcon = icon }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(setPath.name).font(.title2.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                Text(verbatim: setPath.displayPath).font(.callout)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(setPath.url.displayPath())
            .frame(maxWidth: .infinity, alignment: .leading)

            ViewThatFits(in: .horizontal) {
                headerActions.fixedSize()
                headerActions.labelStyle(.iconOnly).fixedSize()
            }
        }
    }

    private var headerActions: some View {
        HStack {
            Button(action: requestRestore) {
                Label("Restore Default", systemImage: "arrow.uturn.backward")
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .help("Restore Default Icon")

            Button(action: chooseLocalIcon) {
                Label("Choose Image…", systemImage: "photo")
            }
            .keyboardShortcut("o", modifiers: .command)
            .help("Choose Image…")
        }
    }

    private var appearanceDetails: some View {
        DisclosureGroup("Light and Dark Icons") {
            HStack(spacing: 20) {
                Label(appearanceConfiguration?.lightIconFileName == nil ? "Light: Not Set" : "Light: Configured", systemImage: "sun.max")
                Label(appearanceConfiguration?.darkIconFileName == nil ? "Dark: Not Set" : "Dark: Configured", systemImage: "moon")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            Text("Right-click an icon and choose Set as Light or Dark Icon to configure automatic appearance switching.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .padding(.top, 4)
    }

    private func sectionTitle(_ title: LocalizedStringKey, icon: String, expanded: Binding<Bool>, canExpand: Bool) -> some View {
        HStack {
            Label(title, systemImage: icon).font(.headline)
            Spacer()
            if canExpand {
                Button(expanded.wrappedValue ? "Show Less" : "Show More") {
                    expanded.wrappedValue.toggle()
                }
                .buttonStyle(.link)
            }
        }
    }

    private func refreshFavorites() {
        appFavorites = IconFavoriteManager.shared.getAppFavorites(for: setPath.url.universalPath())
    }

    private func refreshHistory() {
        appHistory = IconHistoryManager.shared.getHistory(for: setPath.url.universalPath())
    }

    private func addToFavorites(image: NSImage, source: String) {
        _ = IconFavoriteManager.shared.addFavorite(
            image: image,
            sourceName: source,
            appPath: setPath.url.universalPath()
        )
        refreshFavorites()
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        let isFile = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        let type = isFile ? UTType.fileURL : .image
        guard provider.hasItemConformingToTypeIdentifier(type.identifier) else { return false }
        provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
            // Resolve provider-owned URLs before the callback returns.
            let preview = LocalIconImport(item: item, isFileURL: isFile)
            DispatchQueue.main.async { presentImport(preview) }
        }
        return true
    }

    private func presentImport(_ preview: LocalIconImport?) {
        guard let preview else {
            setIconError = NSLocalizedString("The selected file is not a valid image.", comment: "Local icon load error")
            return
        }
        importedPreview = preview
    }

    private func chooseLocalIcon() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .icns]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            if response == .OK, let url = panel.url {
                presentImport(LocalIconImport(item: url, isFileURL: true))
            }
        }
    }

    private func triggerIconFetch(
        forceRefresh: Bool = false,
        debounceNanoseconds: UInt64 = 0
    ) {
        loadIconsTask?.cancel()
        let token = UUID()
        currentLoadToken = token
        let style = selectedStyle
        let appInfo = setPath
        pendingAutomaticLoadToken =
            debounceNanoseconds > 0 ? token : nil

        loadIconsTask = Task {
            if debounceNanoseconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: debounceNanoseconds)
                } catch {
                    return
                }
                await MainActor.run {
                    if pendingAutomaticLoadToken == token {
                        pendingAutomaticLoadToken = nil
                    }
                }
            }
            guard !Task.isCancelled else { return }
            await fetchIcons(for: appInfo, style: style, token: token, forceRefresh: forceRefresh)
        }
    }

    private func cancelPendingAutomaticLoad() {
        guard pendingAutomaticLoadToken != nil else { return }
        loadIconsTask?.cancel()
        currentLoadToken = UUID()
        pendingAutomaticLoadToken = nil
        isLoadingIcons = false
        hasRequestedIcons = false
    }

    private func cancelIncompleteIconLoad() {
        let shouldReset = IconFetchInteractionPolicy.shouldResetRequestAfterLeaving(
            pendingAutomaticLoad: pendingAutomaticLoadToken != nil,
            isLoadingIcons: isLoadingIcons
        )
        loadIconsTask?.cancel()
        currentLoadToken = UUID()
        pendingAutomaticLoadToken = nil
        if shouldReset {
            isLoadingIcons = false
            hasRequestedIcons = false
        }
    }

    private func handleIconFetchEvent(_ event: IconFetchInteractionEvent) {
        switch IconFetchInteractionPolicy.action(
            for: event,
            automaticallyLoadIcons: automaticallyLoadIcons,
            hasRequestedIcons: hasRequestedIcons
        ) {
        case .none:
            return
        case .loadAllowingCache:
            hasRequestedIcons = true
            if event.isAutomatic {
                isLoadingIcons = true
            }
            triggerIconFetch(
                debounceNanoseconds: event.isAutomatic ? 250_000_000 : 0
            )
        case .refreshFromNetwork:
            hasRequestedIcons = true
            triggerIconFetch(forceRefresh: true)
        }
    }

    private func resetRemoteIcons() {
        loadIconsTask?.cancel()
        currentLoadToken = UUID()
        pendingAutomaticLoadToken = nil
        validIcons = []
        totalIconsCount = 0
        fetchError = nil
        isLoadingIcons = false
        hasRequestedIcons = false
    }

    private func fetchIcons(for appInfo: AppItem,
                            style: IconStyle,
                            token: UUID,
                            forceRefresh: Bool = false) async {
        await MainActor.run {
            if currentLoadToken == token {
                isLoadingIcons = true
                fetchError = nil
            }
        }

        do {
            let fetchedIcons = try await iconManager.getIcons(appInfo, style: style, forceRefresh: forceRefresh)

            if Task.isCancelled {
                await MainActor.run {
                    if currentLoadToken == token {
                        isLoadingIcons = false
                    }
                }
                return
            }

            await MainActor.run {
                guard currentLoadToken == token else { return }
                totalIconsCount = fetchedIcons.count
                validIcons = fetchedIcons
                fetchError = nil
                isLoadingIcons = false
            }
        } catch is CancellationError {
            await MainActor.run {
                if currentLoadToken == token {
                    isLoadingIcons = false
                }
            }
        } catch {
            await MainActor.run {
                if currentLoadToken == token {
                    fetchError = error.localizedDescription
                    validIcons = []
                    totalIconsCount = 0
                    isLoadingIcons = false
                }
            }
        }
    }
}
