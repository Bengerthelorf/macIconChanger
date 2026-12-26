import SwiftUI
import UniformTypeIdentifiers

private struct ShowFileIcons: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var showFileIcons: (() -> Void)? {
        get { self[ShowFileIcons.self] }
        set { self[ShowFileIcons.self] = newValue }
    }
}

struct FileIconBatchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var folder: URL?
    @State private var fileExtension = ""
    @State private var recursive = false
    @State private var image: NSImage?
    @State private var batch: FileIconBatch?
    @State private var selection = Set<URL>()
    @State private var result: FileIconBatch.Result?
    @State private var operation: Task<Void, Never>?
    @State private var progress: (done: Int, total: Int)?
    @State private var loadingImage = false
    @State private var failuresOnly = false
    @State private var confirmChanges = false
    @State private var errorMessage: String?

    private var busy: Bool { operation != nil }
    private var validExtension: Bool { FileIconBatch.normalizedExtension(fileExtension) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("File Icons by Extension").font(.title2.bold())
                Text("Only selected files will change. New files and default apps are unaffected.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            options.disabled(busy || result != nil)
            Divider()
            if let batch {
                fileList(batch)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "doc.on.doc").font(.largeTitle)
                    Text("Choose a folder and enter an extension to preview matching files.")
                    Text("Hidden files, links, packages and files with custom icons are skipped.")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).textSelection(.enabled)
            }
            Divider()
            footer
        }
        .padding(20)
        .frame(width: 620, height: 520)
        .interactiveDismissDisabled(busy || result?.changed.isEmpty == false)
        .onChange(of: folder) { _ in invalidatePreview() }
        .onChange(of: FileIconBatch.normalizedExtension(fileExtension)) { _ in invalidatePreview() }
        .onChange(of: recursive) { _ in invalidatePreview() }
        .onDisappear { operation?.cancel() }
        .alert("Change icons for \(selection.count) files?", isPresented: $confirmChanges) {
            Button("Cancel", role: .cancel) {}
            Button("Apply Icon") { applyOrUndo() }
        } message: {
            Text("Only the selected files will change. You can undo this batch before closing.")
        }
    }

    private var options: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("Choose Folder…", action: chooseFolder)
                    if let folder {
                        Text(verbatim: folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                    }
                }
                HStack {
                    Text("File extension")
                    TextField("File extension", text: $fileExtension, prompt: Text(verbatim: "pdf"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 115)
                        .accessibilityLabel("File extension")
                    if !fileExtension.isEmpty && !validExtension {
                        Text("Enter one extension.").font(.caption).foregroundStyle(.red)
                    }
                }
                Toggle("Include subfolders", isOn: $recursive)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 6) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: "photo").font(.title).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
                Button("Choose Image…", action: chooseImage)
            }
        }
    }

    @ViewBuilder
    private func fileList(_ preview: FileIconBatch) -> some View {
        HStack {
            if let result {
                Text("Changed: \(result.changedCount)   Restored: \(result.restored.count)   Failed: \(result.failures.count)")
                if result.stopped { Text("Stopped").foregroundStyle(.secondary) }
                Spacer()
                if !result.failures.isEmpty {
                    Toggle("Failures only", isOn: $failuresOnly).toggleStyle(.checkbox)
                }
            } else {
                Text("Selected: \(selection.count) of \(preview.items.count)")
                if preview.skipped > 0 {
                    Text("Skipped: \(preview.skipped)").foregroundStyle(.secondary)
                }
                Spacer()
                if !preview.items.isEmpty {
                    let all = selection.count == preview.items.count
                    Button(all ? LocalizedStringKey("Deselect All") : LocalizedStringKey("Select All")) {
                        selection = all ? [] : Set(preview.items.map(\.url))
                    }.buttonStyle(.link).disabled(busy)
                }
            }
        }.font(.callout)
        if preview.items.isEmpty {
            Text("No eligible files found.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let rows = failuresOnly ? preview.items.filter { result?.failures[$0.url] != nil } : preview.items
            List(rows) { item in
                HStack {
                    if let result {
                        if let failure = result.failures[item.url] {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                .accessibilityLabel("Failed")
                            VStack(alignment: .leading, spacing: 2) {
                                fileName(item)
                                Text(failure.message).font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            if result.restored.contains(item.url) {
                                Image(systemName: "arrow.uturn.backward").accessibilityLabel("Restored")
                            } else if result.changed[item.url] != nil {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                    .accessibilityLabel("Changed")
                            } else {
                                Image(systemName: "minus").foregroundStyle(.secondary).accessibilityLabel("Skipped")
                            }
                            fileName(item)
                        }
                    } else {
                        Toggle(isOn: Binding(
                            get: { selection.contains(item.url) },
                            set: { selected in
                                if selected { selection.insert(item.url) } else { selection.remove(item.url) }
                            }
                        )) {
                            fileName(item).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .toggleStyle(.checkbox)
                        .disabled(busy)
                    }
                }
            }
            .listStyle(.bordered)
        }
    }

    private func fileName(_ item: FileIconBatch.Item) -> some View {
        Text(verbatim: item.relativePath).lineLimit(1).truncationMode(.middle).help(item.url.path)
    }

    private var footer: some View {
        HStack {
            if busy {
                if let progress {
                    ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    Text("\(progress.done) of \(progress.total)").monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                    Text(loadingImage ? "Loading icon" : "Scanning…")
                    Spacer()
                }
                Button("Stop") { operation?.cancel() }.keyboardShortcut(.cancelAction)
            } else if let result {
                if !result.changed.isEmpty {
                    Button("Undo", action: applyOrUndo).keyboardShortcut("z", modifiers: .command)
                    Text("Undo is available until you close this window.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview Files", action: scan)
                    .disabled(folder == nil || !validExtension)
                    .keyboardShortcut(batch == nil ? .defaultAction : nil)
                Button("Apply Icon") { confirmChanges = true }
                    .disabled(selection.isEmpty || image == nil)
                    .keyboardShortcut(batch == nil ? nil : .defaultAction)
            }
        }
    }

    private func invalidatePreview() {
        batch = nil
        selection.removeAll()
        failuresOnly = false
        errorMessage = nil
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.resolvesAliases = false
        if panel.runModal() == .OK { folder = panel.url }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .icns]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        progress = nil
        loadingImage = true
        errorMessage = nil
        operation = Task { @MainActor in
            defer { operation = nil; loadingImage = false }
            let preview = await LocalIconImport.load(from: url)
            guard !Task.isCancelled else { return }
            image = preview?.image
            if image == nil {
                errorMessage = NSLocalizedString("The selected file is not a valid image.", comment: "Local icon load error")
            }
        }
    }

    private func scan() {
        guard let folder, validExtension, !busy else { return }
        errorMessage = nil
        progress = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                let preview = try await FileIconBatch.preview(in: folder, extension: fileExtension, recursive: recursive)
                try Task.checkCancellation()
                selection = preview.selection(after: batch, selected: selection)
                batch = preview
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func applyOrUndo() {
        guard let batch, let image, !busy else { return }
        progress = (0, result?.changed.count ?? selection.count)
        errorMessage = nil
        operation = Task { @MainActor in
            defer { operation = nil }
            let update: FileIconBatch.Progress = { done, total in
                progress = (done, total)
            }
            do {
                if let previous = result {
                    result = try await batch.undo(previous, progress: update)
                } else {
                    result = try await batch.apply(image, selection: selection, progress: update)
                }
                if result?.failures.isEmpty == true { failuresOnly = false }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private extension FileIconBatch.Failure {
    var message: LocalizedStringKey {
        switch self {
        case .noLongerEligible: return "File changed or is no longer accessible. Skipped to protect your changes."
        case .writeRejected: return "Finder could not change the icon. Check file permissions."
        case .unverified: return "Could not verify the change. Check this file in Finder."
        }
    }
}
