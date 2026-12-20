//
//  DisplaySettingsView.swift
//  IconChanger
//

import SwiftUI

struct DisplaySettingsView: View {
    @AppStorage(IconGridLayout.sizeKey) private var iconGridSize = IconGridLayout.defaultSize
    @AppStorage("showCustomIconBadge") private var showCustomIconBadge = true
    @AppStorage("dockGlassIntensity") private var dockGlassIntensity: Double = 0.5
    @AppStorage("dockPreviewWallpaper") private var dockPreviewWallpaper = true
    @AppStorage("wallpaperBleed") private var wallpaperBleed: Double = 60
    @AppStorage("wallpaperBlur") private var wallpaperBlur: Double = 28
    @AppStorage("dockPreviewMode") private var dockPreviewMode: String = "dockOnly"
    @AppStorage("appAppearance") private var appAppearance: String = AppAppearance.system.rawValue
    @StateObject private var languageManager = LanguageManager.shared
    @State private var showRestartAlert = false

    private var iconSizeLabel: String {
        "\(Int(IconGridLayout.size(for: iconGridSize))) pt"
    }

    private func preferenceSlider(
        _ title: LocalizedStringKey, icon: String, value: Binding<Double>,
        range: ClosedRange<Double>, step: Double, percent: Bool = false
    ) -> some View {
        let amount = percent
            ? value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
            : value.wrappedValue.formatted(.number.precision(.fractionLength(0))) + " pt"
        return LabeledContent {
            HStack {
                Slider(value: value, in: range, step: step)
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
            } header: {
                Label(NSLocalizedString("Appearance", comment: "Settings section"), systemImage: "paintbrush")
            } footer: {
                SettingsFooter {
                    Text(NSLocalizedString("Show a green checkmark badge on apps with custom icons in the sidebar.", comment: "Display setting description"))
                }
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

                    if dockPreviewWallpaper {
                        preferenceSlider("Wallpaper Spread", icon: "arrow.up.left.and.arrow.down.right",
                                         value: $wallpaperBleed, range: 50...120, step: 5)
                        preferenceSlider("Wallpaper Blur", icon: "aqi.medium",
                                         value: $wallpaperBlur, range: 28...40, step: 2)
                    }

                    if #available(macOS 26, *) {
                        preferenceSlider("Dock Glass Intensity", icon: "cube.transparent",
                                         value: $dockGlassIntensity, range: 0...1, step: 0.1, percent: true)
                    }
                }
            } header: {
                Label(NSLocalizedString("Dock Preview", comment: "Settings section"), systemImage: "dock.rectangle")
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
