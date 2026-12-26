//
//  FavoriteImageView.swift
//  IconChanger
//

import SwiftUI

struct FavoriteImageView: View {
    let favorite: FavoriteIcon
    let setPath: AppItem
    let onRemove: () -> Void

    @State private var nsimage: NSImage?
    @State private var isLoading = true

    var body: some View {
        ImageViewCore(
            nsimage: $nsimage,
            setPath: setPath,
            isLoading: $isLoading,
            applicationSource: .favorite
        )
            .contextMenu {
                AppearanceIconContextMenuItems(image: nsimage, app: setPath)

                Divider()

                Button(role: .destructive) {
                    onRemove()
                } label: {
                    Label("Remove from Favorites", systemImage: "star.slash")
                }
            }
            .task(id: favorite.id) {
                let url = IconFavoriteManager.shared.getIconURL(for: favorite)
                let image = try? await IconImageLoader.shared.image(for: url)
                guard !Task.isCancelled else { return }
                nsimage = image
                isLoading = false
            }
    }
}
