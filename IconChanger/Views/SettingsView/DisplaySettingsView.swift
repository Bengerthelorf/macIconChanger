//
//  DisplaySettingsView.swift
//  IconChanger
//

import SwiftUI

struct DisplaySettingsView: View {
    @AppStorage(IconGridLayout.sizeKey) private var iconGridSize = IconGridLayout.defaultSize
    @AppStorage("showCustomIconBadge") private var showCustomIconBadge = true
    @AppStorage(DockPreviewPolicy.followsSystemKey) private var followsSystem = true
    @AppStorage(DockPreviewPolicy.tintKey) private var dockGlassTint = DockPreviewPolicy.defaultTint
    @AppStorage("dockPreviewWallpaper") private var dockPreviewWallpaper = true
    @AppStorage("wallpaperBleed") private var wallpaperBleed: Double = 60
    @AppStorage(DockPreviewPolicy.imageBlurKey) private var imageBlur: Double = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("dockPreviewMode") private var dockPreviewMode: String = "dockOnly"
    @AppStorage("appAppearance") private var appAppearance: String = AppAppearance.system.rawValue
    @StateObject private var languageManager = LanguageManager.shared
    @State private var showRestartAlert = false

    private var iconSizeLabel: String {
        "\(Int(IconGridLayout.size(for: iconGridSize))) pt"
    }

    private func preferenceSlider(
        _ title: LocalizedStringKey, icon: String, value: Binding<Double>,
        range: ClosedRange<Double>, step: Double
    ) -> some View {
        let boundedValue = Binding(
            get: { DockPreviewPolicy.bounded(value.wrappedValue, to: range) },
            set: { value.wrappedValue = $0 }
        )
        let amount = boundedValue.wrappedValue.formatted(.number.precision(.fractionLength(0))) + " pt"
        return LabeledContent {
            HStack {
                Slider(value: boundedValue, in: range, step: step)
                    .accessibilityLabel(title)
                    .accessibilityValue(Text(verbatim: amount))
                Text(verbatim: amount)
                    .monospacedDigit().foregroundStyle(.secondary)
                    .frame(minWidth: 45, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        } label: {
            Label(title, systemImage: icon)
        }
    }

    private var tintSlider: some View {
        let value = Binding(
            get: { DockPreviewPolicy.bounded(dockGlassTint, to: DockPreviewPolicy.tintRange) },
            set: { dockGlassTint = $0 }
        )
        return HStack(spacing: 7) {
            Image(systemName: "rectangle.on.rectangle")
                .help("Clear glass")
                .accessibilityHidden(true)
            Slider(value: value, in: DockPreviewPolicy.tintRange) { Text("Dock glass tint") }
                .labelsHidden()
                .accessibilityValue(Text(verbatim: value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))))
            Image(systemName: "rectangle.fill.on.rectangle.fill")
                .help("Tinted glass")
                .accessibilityHidden(true)
        }
        .foregroundStyle(.secondary)
    }

    private var dockGlassControls: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: "Liquid Glass")
                Picker("Dock glass appearance", selection: $followsSystem) {
                    Text("Follow System").tag(true)
                    Text("Custom").tag(false)
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .disabled(reduceTransparency)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 8) {
                DockSettingsPreview(showWallpaper: dockPreviewWallpaper)
                if !followsSystem && !reduceTransparency {
                    tintSlider
                }
            }
            .frame(width: 268)
        }
    }

    var body: some View {
        Form {
            // MARK: - Appearance
            Section {
                Picker(selection: Binding(
                    get: { AppAppearance(rawValue: appAppearance) ?? .system },
                    set: { newValue in
                        appAppearance = newValue.rawValue
                        AppAppearance.apply(newValue)
                    }
                )) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                } label: {
                    Label(NSLocalizedString("Appearance", comment: "Display setting"), systemImage: "circle.lefthalf.filled")
                }
                .pickerStyle(.segmented)

                LabeledContent {
                    HStack {
                        Slider(value: Binding(
                            get: { Double(IconGridLayout.size(for: iconGridSize)) },
                            set: { iconGridSize = Int($0.rounded()) }
                        ), in: Double(IconGridLayout.sizes.lowerBound)...Double(IconGridLayout.sizes.upperBound), step: 8)
                        .accessibilityLabel("Icon Size")
                        .accessibilityValue(Text(verbatim: iconSizeLabel))

                        Text(verbatim: iconSizeLabel)
                            .monospacedDigit().foregroundStyle(.secondary)
                            .frame(minWidth: 45, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                } label: {
                    Label("Icon Size", systemImage: "square.grid.2x2")
                }

                Toggle(isOn: $showCustomIconBadge) {
                    Label(NSLocalizedString("Show Custom Icon Badge", comment: "Display setting"), systemImage: "checkmark.circle.fill")
                }
                .help("Show a green checkmark badge on apps with custom icons in the sidebar.")
            } header: {
                Label(NSLocalizedString("Appearance", comment: "Settings section"), systemImage: "paintbrush")
            }

            // MARK: - Dock Preview
            Section {
                Picker(selection: $dockPreviewMode) {
                    Text(NSLocalizedString("Only When Dock Filter", comment: "Dock preview option")).tag("dockOnly")
                    Text(NSLocalizedString("Always", comment: "Dock preview option")).tag("always")
                    Text(NSLocalizedString("Never", comment: "Dock preview option")).tag("never")
                } label: {
                    Label(NSLocalizedString("Dock Preview", comment: "Display setting"), systemImage: "dock.rectangle")
                }

                if dockPreviewMode != "never" {
                    Toggle(isOn: $dockPreviewWallpaper) {
                        Label(NSLocalizedString("Show Wallpaper Background", comment: "Display setting"), systemImage: "photo")
                    }

                    if #available(macOS 26, *) {
                        dockGlassControls
                    } else {
                        DockSettingsPreview(showWallpaper: dockPreviewWallpaper)
                    }

                    if dockPreviewWallpaper {
                        preferenceSlider("Wallpaper Blur", icon: "aqi.medium",
                                         value: $imageBlur, range: DockPreviewPolicy.imageBlurRange, step: 1)
                        preferenceSlider("Wallpaper Fade Length", icon: "arrow.down.to.line",
                                         value: $wallpaperBleed, range: DockPreviewPolicy.fadeRange, step: 5)
                    }
                }
            } header: {
                Label(NSLocalizedString("Dock Preview", comment: "Settings section"), systemImage: "dock.rectangle")
            } footer: {
                if #available(macOS 26, *), dockPreviewMode != "never", reduceTransparency {
                    SettingsFooter {
                        Text("Reduce Transparency is enabled in macOS Accessibility settings.")
                    }
                }
            }

            // MARK: - Language
            Section {
                Picker(selection: Binding(
                    get: { languageManager.currentLanguage },
                    set: { newValue in
                        languageManager.currentLanguage = newValue
                        showRestartAlert = true
                    }
                )) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                } label: {
                    Label("Language", systemImage: "globe")
                }

            } footer: {
                SettingsFooter {
                    Label(NSLocalizedString("Changes will take full effect after restarting the app", comment: "Language settings instruction"), systemImage: "info.circle")
                }
            }
        }
        .formStyle(.grouped)
        .alert(isPresented: $showRestartAlert) {
            Alert(
                title: Text(NSLocalizedString("Language Changed", comment: "Language alert title")),
                message: Text(NSLocalizedString("The language has been changed. For the best experience, please restart the application.", comment: "Language alert message")),
                dismissButton: .default(Text("OK"))
            )
        }
    }
}

/// The Settings window can cover the main Dock. Keep the same artwork and
/// materials next to the sliders, without a second interactive Dock.
private struct DockSettingsPreview: View {
    let showWallpaper: Bool
    @ObservedObject private var manager = IconManager.shared
    @State private var layout = DockLayout()
    @State private var wallpaper: DockImageTone?

    var body: some View {
        let metrics = DockStripMetrics.settings
        let apps = layout.resolvedApps(in: manager.apps)
        let items = (apps.pinned + apps.runningOnly).prefix(5)
        ZStack(alignment: .top) {
            if showWallpaper {
                DockPreviewWallpaper(barHeight: 68, metrics: metrics, fadeScale: 0.18)
            }
            HStack(spacing: 0) {
                if items.isEmpty {
                    Image(systemName: "dock.rectangle").font(.largeTitle)
                        .frame(height: metrics.height)
                }
                ForEach(items) { app in
                    DockPreviewIcon(app: app, refreshTrigger: manager.iconRefreshTrigger,
                                    isRunning: layout.indicatesRunning(app), metrics: metrics)
                }
            }
            .padding(.horizontal, metrics.inset)
            .modifier(DockGlassModifier(wallpaper: wallpaper, metrics: metrics))
            .padding(.top, 9)
        }
        .frame(maxWidth: .infinity, minHeight: showWallpaper ? 96 : 68, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onPreferenceChange(DockWallpaperToneKey.self) { wallpaper = $0 }
        .onAppear { layout = DockLayout.load() }
    }
}
