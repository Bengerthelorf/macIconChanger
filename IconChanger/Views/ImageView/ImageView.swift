//
//  ImageView.swift
//  IconChanger
//

import SwiftUI
import LaunchPadManagerDBHelper

struct ImageView: View {
    let icon: IconRes
    let setPath: AppItem
    @State var preview: NSImage?
    @State var isLoading: Bool = true
    @State private var savingFavorite = false
    
    var onStatusUpdate: ((Bool) -> Void)? = nil

    var onFavorite: ((NSImage) -> Void)? = nil

    var body: some View {
        ImageViewCore(
            nsimage: $preview,
            setPath: setPath,
            isLoading: $isLoading,
            applicationSource: .remote,
            originalURL: icon.icnsUrl,
            iconDescription: String(format: NSLocalizedString("%@, %d downloads", comment: "Icon accessibility description"), icon.appName, icon.downloads)
        )
            .overlay {
                if savingFavorite {
                    ProgressView().controlSize(.small)
                        .padding(6).background(.regularMaterial, in: Circle())
                        .allowsHitTesting(false)
                }
            }
            .contextMenu {
                Button {
                    guard let preview, let onFavorite, !savingFavorite else { return }
                    savingFavorite = true
                    Task { @MainActor in
                        let image = await IconImageLoader.shared.bestImage(originalURL: icon.icnsUrl, thumbnail: preview)
                        onFavorite(image)
                        savingFavorite = false
                    }
                } label: {
                    Label("Add to Favorites", systemImage: "star")
                }
                .disabled(preview == nil || onFavorite == nil || savingFavorite)

                Divider()

                AppearanceIconContextMenuItems(image: preview, app: setPath, originalURL: icon.icnsUrl)
            }
            .task(id: icon.id) {
                do {
                    isLoading = true
                    let iconUrl = icon.lowResPngUrl

                    let image = try await IconImageLoader.shared.image(for: iconUrl)

                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        preview = image
                        isLoading = false
                        onStatusUpdate?(image != nil)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        isLoading = false
                        onStatusUpdate?(false)
                    }
                }
            }
    }
}
