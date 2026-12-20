//
//  ApplicationFolderSettingsView.swift
//  IconChanger
//

import SwiftUI

struct ApplicationFolderSettingsView: View {
    @StateObject private var folderPermission = FolderPermission.shared
    @State private var selectedId: UUID?

    var body: some View {
        VStack {
            HStack {
                Text("Application Folders").font(.headline)
                Spacer()
                Button(action: folderPermission.add) {
                    Label("Add Folder", systemImage: "plus")
                }
                .help("Add Folder")

                Button(action: removeSelected) {
                    Label("Remove Folder", systemImage: "minus")
                }
                .help("Remove Folder")
                .disabled(selectedId == nil)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)

            Table(folderPermission.permissions, selection: $selectedId) {
                TableColumn("Folder") { folder in
                    Label(folder.displayPath, systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder.path)
                }
            }
            .onDeleteCommand(perform: removeSelected)
            .overlay {
                if folderPermission.permissions.isEmpty {
                    Text("No folders added yet").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func removeSelected() {
        guard let selectedId else { return }
        folderPermission.removeBookmark(id: selectedId)
        self.selectedId = nil
    }
}
