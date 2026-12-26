//
//  ImageViewCore.swift
//  IconChanger
//

import SwiftUI

/// Transparent monochrome bundle resources can disappear into a matching
/// window background. The contrast surface belongs only to the preview.
private struct IconContrast: ViewModifier {
    var isThumbnail = false
    let image: NSImage
    @Environment(\.colorScheme) private var scheme
    @State private var tone: IconArtworkTone = .mixed

    func body(content: Content) -> some View {
        let lowContrast = (scheme == .dark && tone == .dark) || (scheme == .light && tone == .light)
        content
            .scaleEffect(isThumbnail && lowContrast ? 0.76 : 1)
            .background {
                if lowContrast {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.primary.opacity(0.32))
                        .padding(isThumbnail ? 3 : -3)
                }
            }
            .task(id: ObjectIdentifier(image)) {
                tone = IconArtworkTone.sample(image)
            }
    }
}

struct ImageViewCore: View {
    @Binding var nsimage: NSImage?
    let setPath: AppItem
    @State private var showPreview = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isLoading: Bool
    let applicationSource: IconApplicationSource
    let originalURL: URL?
    let iconDescription: String

    init(
        nsimage: Binding<NSImage?>,
        setPath: AppItem,
        isLoading: Binding<Bool> = .constant(true),
        applicationSource: IconApplicationSource = .local,
        originalURL: URL? = nil,
        iconDescription: String = ""
    ) {
        self._nsimage = nsimage
        self.setPath = setPath
        self._isLoading = isLoading
        self.applicationSource = applicationSource
        self.originalURL = originalURL
        self.iconDescription = iconDescription
    }

    var body: some View {
        Group {
            if let image = nsimage {
                Button { showPreview = true } label: {
                    Image(nsImage: image).resizable().scaledToFit()
                        .modifier(IconContrast(isThumbnail: true, image: image))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .scaleEffect(hovering && !reduceMotion ? 1.04 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
                .onHover { hovering = $0 }
                .help("Preview this icon before applying it")
                .accessibilityLabel(Text(iconDescription.isEmpty
                    ? String(format: NSLocalizedString("Preview icon for %@", comment: "Icon button"), setPath.name)
                    : iconDescription))
                .accessibilityHint("Opens a preview. Your icon will not change until you choose Apply.")
            } else if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading icon")
            } else {
                Label("No Icon", systemImage: "photo")
                    .font(.caption).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .sheet(isPresented: $showPreview) {
            if let image = nsimage {
                if let originalURL {
                    RemoteIconPreview(thumbnail: image, originalURL: originalURL, app: setPath)
                        .id(originalURL)
                } else {
                    IconApplicationPreview(image: image, app: setPath, source: applicationSource)
                }
            }
        }
    }
}

private struct RemoteIconPreview: View {
    let thumbnail: NSImage
    let originalURL: URL
    let app: AppItem
    @State private var selected: NSImage?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        IconApplicationPreview(image: selected ?? thumbnail, app: app, source: .remote)
            .disabled(selected == nil)
            .allowsHitTesting(selected != nil)
            .overlay(alignment: .bottom) {
                if selected == nil {
                    HStack {
                        ProgressView("Loading icon").controlSize(.small)
                        Spacer()
                        Button("Cancel") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                        Button("Use Preview Image") { selected = thumbnail }
                    }
                    .padding(22)
                    .frame(minHeight: 76)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
            }
            .task {
                let best = await IconImageLoader.shared.bestImage(originalURL: originalURL, thumbnail: thumbnail)
                // Keep the user's choice if the original arrives after they started editing.
                guard !Task.isCancelled, selected == nil else { return }
                selected = best
            }
    }
}

private struct HeldIcon {
    let artwork: NSImage
    var center: CGPoint
    var feed: IconCropWell.Feed?
}

/// All input routes share the same preview and explicit application action.
struct IconApplicationPreview: View {
    let image: NSImage
    let app: AppItem
    var source: IconApplicationSource = .local
    @Environment(\.dismiss) private var dismiss
    @State private var isApplying = false
    @State private var undoing = false
    @State private var didApply = false
    @State private var errorMessage: String?
    @State private var snapshot: IconUndoSnapshot?
    @State private var cropBounds = CGRect.zero
    @State private var held: HeldIcon?
    @State private var cut: IconCropWell.Cut?
    @GestureState private var trackingDrag = false
    @State private var cancelledDrag = false

    @State private var originalIcon: NSImage?

    private var outputTitle: LocalizedStringKey {
        if didApply { return "Current" }
        return cut == nil ? "Selected" : "Cropped"
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(app.name)
                .font(.title2.weight(.semibold))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .help(app.url.displayPath())

            HStack(alignment: .top, spacing: 24) {
                if let originalIcon {
                    iconPreview(originalIcon, title: didApply ? "Previous Icon" : "Current", isOutput: false)
                } else {
                    ProgressView()
                        .frame(width: IconCropWell.side, height: IconCropWell.side)
                        .accessibilityLabel("Loading icon")
                }
                Image(systemName: "arrow.forward")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                    .frame(height: IconCropWell.side)
                    .accessibilityHidden(true)
                iconPreview(image, title: outputTitle, isOutput: true)
            }
            .padding(.vertical, 4)

            Group {
                if let errorMessage {
                    Label {
                        Text(errorMessage).textSelection(.enabled)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                } else if isApplying {
                    ProgressView(undoing ? "Restoring…" : "Applying icon…")
                        .controlSize(.small)
                } else if didApply {
                    Label("Icon applied successfully.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.multicolor)
                } else if RestoreDefaultErrorPolicy.isSystemApp(app.comparisonPath) {
                    Label("macOS may prevent changes to this system app.", systemImage: "lock.shield")
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text("Preview only. Choose Apply to change this icon.")
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(minHeight: 20)

            Divider()
            HStack(spacing: 10) {
                if didApply {
                    Button("Undo") { apply(undo: true) }
                        .keyboardShortcut("z", modifiers: .command)
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    ViewThatFits(in: .horizontal) {
                        cropArea.fixedSize()
                        cropArea.labelStyle(.iconOnly).fixedSize()
                    }
                    .onGeometryChange(for: CGRect.self) { geometry in
                        geometry.frame(in: .named(IconCropWell.sheetSpace)).insetBy(dx: -10, dy: -12)
                    } action: { bounds in
                        cropBounds = bounds
                    }
                    Spacer(minLength: 8)
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .fixedSize()
                    Button(cut == nil ? "Apply Icon" : "Apply Cropped Icon") { apply(undo: false) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(originalIcon == nil)
                        .fixedSize()
                }
            }
            .frame(minHeight: 28)
            .disabled(isApplying)
        }
        .padding(22)
        .frame(width: 490)
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .topLeading) {
            if let held, held.feed == nil {
                Image(nsImage: held.artwork)
                    .resizable().scaledToFit()
                    .frame(width: IconCropWell.side, height: IconCropWell.side)
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 4)
                    .position(held.center)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .coordinateSpace(name: IconCropWell.sheetSpace)
        .onChange(of: trackingDrag) { active in
            if !active {
                held = nil
                cancelledDrag = false
            }
        }
        .onExitCommand {
            if held != nil {
                held = nil
                cancelledDrag = true
            } else if !isApplying {
                dismiss()
            }
        }
        .interactiveDismissDisabled(isApplying)
        .task(id: app.id) {
            let current = await AppIconCache.shared.displayIcon(for: app.url, isFolder: app.url.pathExtension.lowercased() != "app")
            if !Task.isCancelled && !didApply { originalIcon = current }
        }
    }

    private func iconPreview(_ icon: NSImage, title: LocalizedStringKey, isOutput: Bool) -> some View {
        let output = held?.feed == nil ? (cut?.image ?? icon) : (held?.artwork ?? icon)
        return VStack(spacing: 8) {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .named(IconCropWell.sheetSpace))
                ZStack {
                    if isOutput, cut != nil || held?.feed != nil {
                        IconCropWell(source: held?.artwork ?? icon,
                                     feed: held?.feed, cut: held?.feed == nil ? cut : nil)
                    } else {
                        Image(nsImage: icon).resizable().scaledToFit()
                    }
                }
                .frame(width: IconCropWell.side, height: IconCropWell.side)
                .modifier(IconContrast(image: isOutput ? output : icon))
                .contentShape(Rectangle())
                // The crop already includes the Mac icon margins. Feeding it back
                // through the mask would shrink the artwork on every drop.
                .gesture(iconDrag(icon, from: frame), including: isOutput && cut != nil ? .none : .all)
                .accessibilityHidden(true)
            }
            .frame(width: IconCropWell.side, height: IconCropWell.side)
            Text(title)
                .font(.callout)
                .foregroundStyle(isOutput && cut != nil && !didApply ? Color.accentColor : .secondary)
        }
    }

    private func iconDrag(_ icon: NSImage, from frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(IconCropWell.sheetSpace))
            .updating($trackingDrag) { _, active, _ in active = true }
            .onChanged { value in
                guard !isApplying, !didApply, !cancelledDrag else { return }
                let center = CGPoint(x: frame.midX + value.translation.width,
                                     y: frame.midY + value.translation.height)
                if held?.feed != nil && cropBounds.contains(value.location) { return }
                var drag = held ?? HeldIcon(artwork: icon, center: center)
                drag.center = center
                if cropBounds.contains(value.location) {
                    if drag.feed == nil { drag.feed = IconCropWell.Feed(origin: center) }
                } else {
                    drag.feed = nil
                }
                held = drag
            }
            .onEnded { value in
                defer { held = nil }
                guard !isApplying, !didApply, !cancelledDrag, cropBounds.contains(value.location) else { return }
                // A fast release can be the very first event inside the landing area.
                let center = CGPoint(x: frame.midX + value.translation.width,
                                     y: frame.midY + value.translation.height)
                crop(held?.artwork ?? icon, feed: held?.feed ?? IconCropWell.Feed(origin: center))
            }
    }

    private var cropArea: some View {
        let targeted = held?.feed != nil
        return Button {
            if cut != nil {
                cut = nil
                errorMessage = nil
            } else {
                crop(image)
            }
        } label: {
            Label {
                if held != nil {
                    Text(targeted ? "Release to Crop" : "Drag to Crop")
                } else {
                    Text(cut == nil ? "Crop" : "Remove Crop")
                }
            } icon: {
                Image(systemName: cut == nil || held != nil ? "crop" : "crop.rotate")
            }
        }
        .foregroundStyle(targeted ? Color.accentColor : .primary)
        .accessibilityLabel(cut == nil ? "Crop selected icon" : "Remove Crop")
        .help(cut == nil ? "Drag an icon here, or click to crop the selected icon." : "Remove Crop")
    }

    @discardableResult
    private func crop(_ input: NSImage, feed: IconCropWell.Feed? = nil) -> Bool {
        guard let result = MacIconCrop.render(input) else {
            errorMessage = NSLocalizedString("Unable to crop this image.", comment: "Icon crop error")
            return false
        }
        cut = IconCropWell.Cut(source: input, image: result, feed: feed)
        errorMessage = nil
        return true
    }

    private func apply(undo: Bool) {
        guard !isApplying else { return }
        undoing = undo
        isApplying = true
        errorMessage = nil
        let original = snapshot
        let imageToApply = cut?.image ?? image
        let applicationSource: IconApplicationSource = cut == nil ? source : .local
        Task {
            do {
                let previous = try await Task.detached(priority: .userInitiated) { () throws -> IconUndoSnapshot? in
                    if undo {
                        guard let original else { throw CocoaError(.fileReadNoSuchFile) }
                        try IconManager.shared.restoreUndoSnapshot(original, app: app)
                        return nil
                    } else {
                        let previous = IconManager.shared.captureUndoSnapshot(for: app)
                        try IconManager.shared.setImage(imageToApply, app: app, source: applicationSource)
                        return previous
                    }
                }.value
                didApply = !undo
                snapshot = previous
                if let previous { originalIcon = previous.image }
            } catch {
                errorMessage = error.localizedDescription
            }
            isApplying = false
        }
    }
}

struct AppearanceIconContextMenuItems: View {
    let image: NSImage?
    let app: AppItem
    var originalURL: URL? = nil
    @MainActor private static var latestAssignments: [IconCacheSelectionTarget: UUID] = [:]

    var body: some View {
        ForEach(IconAppearance.allCases, id: \.self) { appearance in
            Button {
                assign(appearance)
            } label: {
                Label(
                    appearance == .light ? "Set as Light Icon" : "Set as Dark Icon",
                    systemImage: appearance.systemImage
                )
            }
            .disabled(image == nil)
        }
    }

    private func assign(_ appearance: IconAppearance) {
        guard let image else { return }
        let target = IconCacheSelectionTarget.appearance(app.id, appearance)
        let token = UUID()
        Self.latestAssignments[target] = token
        Task { @MainActor in
            let selected: NSImage
            if let originalURL {
                selected = await IconImageLoader.shared.bestImage(originalURL: originalURL, thumbnail: image)
            } else {
                selected = image
            }
            guard Self.latestAssignments[target] == token else { return }
            Self.latestAssignments.removeValue(forKey: target)
            guard let imageCopy = selected.copy() as? NSImage else { return }
            do {
                try await IconAppearanceSwitchService.shared.assign(
                    image: imageCopy,
                    app: app,
                    appearance: appearance
                )
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .critical
                alert.messageText = NSLocalizedString(
                    "Unable to Save Appearance Icon",
                    comment: "Appearance icon assignment error title"
                )
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
                alert.runModal()
            }
        }
    }
}
