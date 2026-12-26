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
    
    @State private var retryCount = 0

    var onFavorite: ((NSImage) -> Void)? = nil

    var body: some View {
        Group {
            if !isLoading && preview == nil {
                Button {
                    isLoading = true
                    retryCount += 1
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise").font(.title3)
                        Text("Retry").font(.caption)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Retry image for \(icon.appName)"))
                .help("Retry this image without running another search.")
            } else {
                thumbnail
            }
        }
        .task(id: retryCount) {
            guard preview == nil, isLoading else { return }
            let image = try? await IconImageLoader.shared.image(for: icon.lowResPngUrl, retry: retryCount > 0)
            guard !Task.isCancelled else { return }
            preview = image
            isLoading = false
        }
    }

    private var thumbnail: some View {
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
    }
}
