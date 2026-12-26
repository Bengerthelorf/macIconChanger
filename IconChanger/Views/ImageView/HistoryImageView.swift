//
//  HistoryImageView.swift
//  IconChanger
//

import SwiftUI

struct HistoryImageView: View {
    let entry: IconHistoryEntry
    let setPath: AppItem
    let onFavorite: (NSImage) -> Void
    let onRemove: () -> Void

    @State private var nsimage: NSImage?
    @State private var isLoading = true

    var body: some View {
        ImageViewCore(
            nsimage: $nsimage,
            setPath: setPath,
            isLoading: $isLoading,
            applicationSource: .history
        )
            .contextMenu {
                Button {
                    if let image = nsimage {
                        onFavorite(image)
                    }
                } label: {
                    Label("Add to Favorites", systemImage: "star")
                }
                .disabled(nsimage == nil)

                Divider()

                AppearanceIconContextMenuItems(image: nsimage, app: setPath)

                Divider()

                Button(role: .destructive) {
                    onRemove()
                } label: {
                    Label("Remove from History", systemImage: "trash")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Text(entry.timestamp, style: .date)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .allowsHitTesting(false)
            }
            .task(id: entry.id) {
                let url = IconHistoryManager.shared.getIconURL(for: entry)
                let image = try? await IconImageLoader.shared.image(for: url)
                guard !Task.isCancelled else { return }
                nsimage = image
                isLoading = false
            }
    }
}
