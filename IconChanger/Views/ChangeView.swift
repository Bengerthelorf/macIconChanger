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
    @State private var activeFetch: IconFetchInteractionEvent?
    @State private var remoteIcons: [IconRes] = []
    let setPath: AppItem
    let showsDockPreview: Bool
    let requestRestore: () -> Void

    @StateObject private var iconManager = IconManager.shared

    @State var isExpanded: Bool = false

    @State private var importedPreview: LocalIconImport?
    @State private var selectedLocalFile: URL?
    @State private var favoriteNotice: UUID?
    @State private var favoriteSaveFailed = false
    @State private var showClearHistoryConfirm = false

    @State var setAlias: String? = nil

    @State var selectedStyle: IconStyle = .all
    @State private var loadIconsTask: Task<Void, Never>? = nil
    @State private var currentLoadToken = UUID()
    @State private var showImportError = false
    @State private var isDragOver = false
    @State private var fetchError: Error?
    @State private var appFavorites: [FavoriteIcon] = []
    @State private var appHistory: [IconHistoryEntry] = []
    @State private var appearanceConfiguration: AppearanceIconConfiguration?
    @State private var isHistoryExpanded = false
    @State private var hasLoadedLocalIcons = false
    @State private var hasRequestedIcons = false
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
            let fadeHeight: CGFloat = showsDockPreview ? 28 : 0

            ScrollView() {
                VStack {
                    targetHeader
                    if isSystemApp {
                        Label("macOS may prevent changes to this system app. Online icons load only on request.",
                              systemImage: "lock.shield")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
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

                    onlineSection(columns: columns, imageSize: imageSize)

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
                .padding(.top, max(0, fadeHeight - IconGridLayout.inset))
            }
            .mask {
                // The first row starts below the fade. Only content moving under the Dock fades.
                VStack(spacing: 0) {
                    if showsDockPreview {
                        LinearGradient(colors: [.clear, .black.opacity(0.2), .black.opacity(0.8), .black],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: fadeHeight)
                    }
                    Color.black
                }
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
        .padding([.horizontal, .bottom], 10)
        .padding(.top, showsDockPreview ? 0 : 10)
        .overlay(alignment: .bottom) {
            if let favoriteNotice {
                Label("Saved to Favorites", systemImage: "star.fill")
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
                    .allowsHitTesting(false)
                    .task(id: favoriteNotice) {
                        do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                        if self.favoriteNotice == favoriteNotice { self.favoriteNotice = nil }
                    }
            }
        }
        .task(id: selectedLocalFile) {
            guard let selectedLocalFile else { return }
            let preview = await LocalIconImport.load(from: selectedLocalFile)
            guard !Task.isCancelled else { return }
            self.selectedLocalFile = nil
            presentImport(preview)
        }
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
        .task(id: iconManager.iconRefreshTrigger) {
            let icons = await AppDiscoveryPolicy.bundledIcons(in: setPath.url)
            guard !Task.isCancelled else { return }
            inIcons = icons
            hasLoadedLocalIcons = true
        }
        .onAppear {
            remoteAlias = AliasName.getName(for: setPath.url)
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
            handleIconFetchEvent(.localIconChanged)
            refreshFavorites()
            refreshHistory()
        }
        .onChange(of: automaticallyLoadIcons) { enabled in
            if enabled && activeFetch == nil {
                handleIconFetchEvent(.viewAppeared)
            } else if !enabled && activeFetch?.isAutomatic == true {
                cancelIncompleteIconLoad()
            }
        }
        .alert("Couldn’t open image", isPresented: $showImportError) {
            Button("Choose Another Image…", action: chooseLocalIcon)
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("The selected file is not a valid image.")
        }
        .alert("Couldn’t save favorite", isPresented: $favoriteSaveFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Check available disk space and try again.")
        }
    }

    private var isSystemApp: Bool {
        RestoreDefaultErrorPolicy.isSystemApp(setPath.comparisonPath)
    }

    @ViewBuilder
    private func onlineSection(columns: [GridItem], imageSize: CGFloat) -> some View {
        HStack {
            Label("macOSicons.com", systemImage: "globe")
                .font(.headline).lineLimit(1)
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
            if activeFetch != nil {
                ProgressView().controlSize(.small).accessibilityLabel("Loading")
                Button("Stop") { cancelIncompleteIconLoad() }
            } else if fetchError == nil {
                Button {
                    handleIconFetchEvent(hasRequestedIcons ? .userRequestedRefresh : .userRequestedLoad)
                } label: {
                    Label(
                        hasRequestedIcons ? NSLocalizedString("Refresh", comment: "Remote icons") : NSLocalizedString("Load Icons", comment: "Remote icons"),
                        systemImage: hasRequestedIcons ? "arrow.clockwise" : "icloud.and.arrow.down"
                    )
                }
            }
        }
        HStack(spacing: 12) {
            if !isSystemApp {
                Toggle("Auto-load", isOn: Binding(
                    get: { automaticallyLoadIcons },
                    set: { enabled in
                        automaticallyLoadIcons = enabled
                        if !enabled && activeFetch?.isAutomatic == true { cancelIncompleteIconLoad() }
                    }
                )).toggleStyle(.checkbox).fixedSize()
            }
            if !remoteIcons.isEmpty {
                Text("\(remoteIcons.count) results").foregroundStyle(.secondary)
            }
            Spacer()
            Text("Online searches use your API allowance.").foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.vertical, 4)

        if let fetchError {
            searchProblem(fetchError)
        } else if hasRequestedIcons && activeFetch == nil && remoteIcons.isEmpty {
            VStack(spacing: 8) {
                Text("No Icons Found").font(.title3)
                Text("You can modify the alias name for better results")
                    .font(.subheadline).foregroundStyle(.secondary)
                Button("Set Alias Name") { setAlias = AliasName.key(for: setPath.url) }
            }
            .padding(.vertical)
        }

        // Keep usable thumbnails (and any open preview) during refresh and failures.
        if !remoteIcons.isEmpty {
            LazyVGrid(columns: columns, alignment: .leading) {
                ForEach(remoteIcons) { icon in
                    ImageView(icon: icon, setPath: setPath, onFavorite: { image in
                        addToFavorites(image: image, source: "macOSicons.com")
                    })
                    .frame(width: imageSize, height: imageSize)
                }
            }
        }
    }

    private func searchProblem(_ error: Error) -> some View {
        let needsKey: Bool
        switch error as? APIError {
        case .apiKeyMissing, .httpError(401, _), .httpError(403, _): needsKey = true
        default: needsKey = false
        }
        return HStack(spacing: 10) {
            Image(systemName: needsKey ? "key" : "exclamationmark.triangle")
                .foregroundStyle(needsKey ? Color.secondary : .orange)
            Text(error.localizedDescription)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            if needsKey { APISettingsButton() }
            Button("Retry") { handleIconFetchEvent(.userRequestedRefresh) }
        }
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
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
            .layoutPriority(1)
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
                if selectedLocalFile == nil {
                    Label("Choose Image…", systemImage: "photo")
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading icon")
                }
            }
            .disabled(selectedLocalFile != nil)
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
        let path = setPath.id
        Task { @MainActor in
            let saved = await IconFavoriteManager.shared.addFavorite(image: image, sourceName: source, appPath: path)
            if saved {
                refreshFavorites()
                favoriteNotice = UUID()
            } else {
                favoriteSaveFailed = true
            }
        }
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
            showImportError = true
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
                selectedLocalFile = url
            }
        }
    }

    private func triggerIconFetch(_ event: IconFetchInteractionEvent, forceRefresh: Bool = false) {
        loadIconsTask?.cancel()
        let token = UUID()
        currentLoadToken = token
        let style = selectedStyle
        activeFetch = event
        fetchError = nil
        loadIconsTask = Task { @MainActor in
            defer {
                if currentLoadToken == token {
                    activeFetch = nil
                    loadIconsTask = nil
                }
            }
            do {
                if event.isAutomatic { try await Task.sleep(nanoseconds: 250_000_000) }
                try Task.checkCancellation()
                let results = try await iconManager.getIcons(
                    setPath, style: style, forceRefresh: forceRefresh, retryAccess: !event.isAutomatic
                )
                guard !Task.isCancelled, currentLoadToken == token else { return }
                remoteIcons = results
                hasRequestedIcons = true
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, currentLoadToken == token else { return }
                fetchError = error
                hasRequestedIcons = true
            }
        }
    }

    private func cancelIncompleteIconLoad() {
        loadIconsTask?.cancel()
        currentLoadToken = UUID()
        loadIconsTask = nil
        activeFetch = nil
    }

    private func handleIconFetchEvent(_ event: IconFetchInteractionEvent) {
        switch IconFetchInteractionPolicy.action(
            for: event,
            automaticallyLoadIcons: automaticallyLoadIcons,
            hasRequestedIcons: hasRequestedIcons,
            requiresExplicitSearch: isSystemApp
        ) {
        case .none:
            return
        case .loadAllowingCache:
            triggerIconFetch(event)
        case .refreshFromNetwork:
            triggerIconFetch(event, forceRefresh: true)
        }
    }

    private func resetRemoteIcons() {
        cancelIncompleteIconLoad()
        remoteIcons = []
        fetchError = nil
        hasRequestedIcons = false
    }
}
