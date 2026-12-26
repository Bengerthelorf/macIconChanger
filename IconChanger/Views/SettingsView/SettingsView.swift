//
//  SettingView.swift
//  IconChanger
//

import SwiftUI
import Sparkle

// Language manager and related types
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case english = "en"
    case french = "fr"
    case german = "de"
    case spanish = "es"
    case portuguese = "pt"
    case italian = "it"
    case russian = "ru"
    case dutch = "nl"
    case turkish = "tr"
    case polish = "pl"
    case arabic = "ar"
    case thai = "th"
    case vietnamese = "vi"
    case indonesian = "id"
    case ukrainian = "uk"
    case swedish = "sv"
    case danish = "da"
    case norwegian = "nb"
    case finnish = "fi"
    case czech = "cs"
    case hungarian = "hu"
    case greek = "el"
    case romanian = "ro"
    case hindi = "hi"
    case malay = "ms"
    case japanese = "ja"
    case korean = "ko"
    case chinese_simplified = "zh-Hans"
    case chinese_traditional = "zh-Hant"
    case chinese_hongkong = "zh-HK"

    var id: String { self.rawValue }

    var displayName: String {
        switch self {
        case .system:
            return NSLocalizedString("System Default", comment: "Language selection")
        case .english:
            return NSLocalizedString("English", comment: "Language selection")
        case .french:
            return NSLocalizedString("French", comment: "Language selection")
        case .german:
            return NSLocalizedString("German", comment: "Language selection")
        case .spanish:
            return NSLocalizedString("Spanish", comment: "Language selection")
        case .portuguese:
            return NSLocalizedString("Portuguese", comment: "Language selection")
        case .italian:
            return NSLocalizedString("Italian", comment: "Language selection")
        case .russian:
            return NSLocalizedString("Russian", comment: "Language selection")
        case .dutch:
            return NSLocalizedString("Dutch", comment: "Language selection")
        case .turkish:
            return NSLocalizedString("Turkish", comment: "Language selection")
        case .polish:
            return NSLocalizedString("Polish", comment: "Language selection")
        case .arabic:
            return NSLocalizedString("Arabic", comment: "Language selection")
        case .thai:
            return NSLocalizedString("Thai", comment: "Language selection")
        case .vietnamese:
            return NSLocalizedString("Vietnamese", comment: "Language selection")
        case .indonesian:
            return NSLocalizedString("Indonesian", comment: "Language selection")
        case .ukrainian:
            return NSLocalizedString("Ukrainian", comment: "Language selection")
        case .swedish:
            return NSLocalizedString("Swedish", comment: "Language selection")
        case .danish:
            return NSLocalizedString("Danish", comment: "Language selection")
        case .norwegian:
            return NSLocalizedString("Norwegian", comment: "Language selection")
        case .finnish:
            return NSLocalizedString("Finnish", comment: "Language selection")
        case .czech:
            return NSLocalizedString("Czech", comment: "Language selection")
        case .hungarian:
            return NSLocalizedString("Hungarian", comment: "Language selection")
        case .greek:
            return NSLocalizedString("Greek", comment: "Language selection")
        case .romanian:
            return NSLocalizedString("Romanian", comment: "Language selection")
        case .hindi:
            return NSLocalizedString("Hindi", comment: "Language selection")
        case .malay:
            return NSLocalizedString("Malay", comment: "Language selection")
        case .japanese:
            return NSLocalizedString("Japanese", comment: "Language selection")
        case .korean:
            return NSLocalizedString("Korean", comment: "Language selection")
        case .chinese_simplified:
            return NSLocalizedString("Simplified Chinese", comment: "Language selection")
        case .chinese_traditional:
            return NSLocalizedString("Traditional Chinese", comment: "Language selection")
        case .chinese_hongkong:
            return NSLocalizedString("Chinese (Hong Kong)", comment: "Language selection")
        }
    }

    var locale: Locale {
        Locale(identifier: rawValue == "system" ? Locale.current.identifier : rawValue)
    }
}

class LanguageManager: ObservableObject {
    static let shared = LanguageManager()

    @AppStorage("appLanguage") private var storedLanguage: String = AppLanguage.system.rawValue

    @Published var currentLanguage: AppLanguage {
        didSet {
            if oldValue != currentLanguage {
                applyLanguage()
            }
        }
    }

    private init() {
        let language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? AppLanguage.system.rawValue) ?? .system
        self.currentLanguage = language
        applyLanguage()
    }

    private func applyLanguage() {
        storedLanguage = currentLanguage.rawValue

        if currentLanguage != .system {
            UserDefaults.standard.set([currentLanguage.rawValue], forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }

    }
}

@MainActor
private final class SettingsNavigation: ObservableObject {
    enum Pane { case application, cache, background, display, advanced, developer, about }
    static let shared = SettingsNavigation()
    @Published var selected = Pane.application
}

struct APISettingsButton: View {
    var body: some View {
        if #available(macOS 14, *) {
            ModernButton()
        } else {
            Button("API Settings…") {
                SettingsNavigation.shared.selected = .advanced
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        }
    }

    @available(macOS 14, *)
    private struct ModernButton: View {
        @Environment(\.openSettings) private var openSettings
        var body: some View {
            Button("API Settings…") {
                SettingsNavigation.shared.selected = .advanced
                openSettings()
            }
        }
    }
}

struct SettingsView: View {
    let updater: SPUUpdater
    @AppStorage("t2e") private var developerModeEnabled = false
    @ObservedObject private var languageManager = LanguageManager.shared
    @ObservedObject private var navigation = SettingsNavigation.shared

    private var layoutDirection: LayoutDirection {
        Locale.Language(identifier: languageManager.currentLanguage.locale.identifier)
            .characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }

    var body: some View {
        TabView(selection: $navigation.selected) {
            ApplicationSettingsView()
                .tag(SettingsNavigation.Pane.application)
                .tabItem {
                    Label("Application", systemImage: "square.grid.2x2")
                }

            CachedIconsView()
                .tag(SettingsNavigation.Pane.cache)
                .tabItem {
                    Label("Icon Cache", systemImage: "arrow.triangle.2.circlepath")
                }

            BackgroundSettingsView()
                .tag(SettingsNavigation.Pane.background)
                .tabItem {
                    Label("Background", systemImage: "clock.arrow.circlepath")
                }

            DisplaySettingsView()
                .tag(SettingsNavigation.Pane.display)
                .tabItem {
                    Label("Display", systemImage: "eye")
                }

            AdvancedSettingsView()
                .tag(SettingsNavigation.Pane.advanced)
                .tabItem {
                    Label("Advanced", systemImage: "gearshape.2")
                }

            if developerModeEnabled {
                DeveloperSettingsView()
                    .tag(SettingsNavigation.Pane.developer)
                    .tabItem {
                        Label("Developer", systemImage: "hammer")
                    }
            }

            AboutSettingsView(updater: updater)
                .tag(SettingsNavigation.Pane.about)
                .tabItem {
                    Label("About", systemImage: "info.circle")
                }
        }
        .onChange(of: developerModeEnabled) { enabled in
            if !enabled && navigation.selected == .developer { navigation.selected = .advanced }
        }
        .padding(.horizontal, 6)
        .frame(width: 500)
        .frame(minHeight: 540, idealHeight: 620)
        .background(SettingsToolbarSizing())
        .environment(\.locale, languageManager.currentLanguage.locale)
        .environment(\.layoutDirection, layoutDirection)
    }
}

/// Preserve access to every pane when translated titles outgrow the compact window.
/// AppKit keeps the localized labels as tooltips and accessibility names in icon mode.
private struct SettingsToolbarSizing: NSViewRepresentable {
    func makeNSView(context: Context) -> ToolbarSizingView { ToolbarSizingView() }

    func updateNSView(_ view: ToolbarSizingView, context: Context) {
        view.scheduleToolbarLayout()
    }

    final class ToolbarSizingView: NSView {
        private var layoutPending = false
        private var compactLabels: [String] = []
        private var previousMode: NSToolbar.DisplayMode?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleToolbarLayout()
        }

        override func layout() {
            super.layout()
            scheduleToolbarLayout()
        }

        func scheduleToolbarLayout() {
            guard !layoutPending else { return }
            layoutPending = true
            DispatchQueue.main.async { [weak self] in
                self?.updateToolbar()
            }
        }

        private func updateToolbar() {
            layoutPending = false
            guard let toolbar = window?.toolbar, let visible = toolbar.visibleItems, !visible.isEmpty else { return }
            let panes = toolbar.items.filter { $0.itemIdentifier != .space && $0.itemIdentifier != .flexibleSpace }
            for item in panes where item.toolTip != item.label {
                item.toolTip = item.label
            }

            // Recheck the original display mode after changing language or hiding
            // the Developer pane, but leave a user's own icon-only choice alone.
            if toolbar.displayMode == .iconOnly {
                guard let previousMode, panes.map(\.label) != compactLabels else { return }
                self.previousMode = nil
                toolbar.displayMode = previousMode
                scheduleToolbarLayout()
            } else if !Set(panes.map(\.itemIdentifier)).isSubset(of: visible.map(\.itemIdentifier)) {
                previousMode = toolbar.displayMode
                compactLabels = panes.map(\.label)
                toolbar.displayMode = .iconOnly
            }
        }
    }
}

/// Keep descriptive text independent of the grouped Form's platform defaults.
/// Leading alignment follows the language direction, including right-to-left text.
struct SettingsFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
