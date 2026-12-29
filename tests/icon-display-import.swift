import AppKit

@main
enum IconDisplayImportTests {
    static func main() async throws {
        let suite = "IconChangerTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let initial = try settings.exportSettings()
        precondition(initial[IconGridLayout.sizeKey] == .int(96))
        precondition(initial["showCustomIconBadge"] == .bool(true))
        precondition(initial["dockPreviewMode"] == .string("dockOnly"))
        precondition(initial["dockGlassFollowsSystem"] == .bool(true))
        precondition(initial["dockGlassIntensity"] == .double(0.5))
        precondition(initial["wallpaperBleed"] == .double(60))
        precondition(initial["wallpaperBlur"] == .double(28))
        precondition(initial["wallpaperImageBlur"] == .double(0))
        precondition(initial["apiKey"] == nil && initial["t2k"] == nil)
        let preferences: [String: ConfigurationValue] = [
            IconGridLayout.sizeKey: .int(160),
            "wallpaperBleed": .double(85), "wallpaperBlur": .double(32),
            "dockGlassIntensity": .double(1), "showCustomIconBadge": .bool(false)
        ]
        let archive = try JSONEncoder().encode(preferences)
        let decoded = try JSONDecoder().decode([String: ConfigurationValue].self, from: archive)
        let imported = try settings.importSettings(decoded)
        precondition(imported == preferences.count)
        let result = try settings.exportSettings()
        precondition(result["dockGlassFollowsSystem"] == .bool(true), "a legacy tint must not opt out of system glass")
        precondition(result["wallpaperImageBlur"] == .double(0), "legacy mask radius must not blur the photo")
        _ = try settings.importSettings(["wallpaperImageBlur": .int(10)])
        precondition(defaults.double(forKey: "wallpaperImageBlur") == 10)
        for (key, value) in preferences { precondition(result[key] == value, key) }

        let invalidSize = try settings.importSettings([IconGridLayout.sizeKey: .string("96")])
        let large = try settings.importSettings([IconGridLayout.sizeKey: .int(Int.max)])
        precondition(invalidSize == 0 && large == 1)
        precondition(DockPreviewPolicy.bounded(.nan, to: DockPreviewPolicy.imageBlurRange) == 0)
        precondition(DockPreviewPolicy.bounded(-1, to: DockPreviewPolicy.fadeRange) == 20)
        precondition(DockPreviewPolicy.bounded(35, to: DockPreviewPolicy.imageBlurRange) == 24)
        try checkDockGlass(settings: settings)
        precondition(defaults.integer(forKey: IconGridLayout.sizeKey) == 192)
        precondition(IconGridLayout.size(for: Int.min) == 64)
        precondition(IconGridLayout.columnCount(width: 0, iconSize: 96) == 1)
        precondition(IconGridLayout.columnCount(width: 648, iconSize: 96) == 6)
        precondition(IconGridLayout.columnCount(width: 647, iconSize: 96) == 5)
        precondition(IconGridLayout.columnCount(width: 648, iconSize: 192) == 3)

        for (color, expected) in [(NSColor.black, IconArtworkTone.dark), (.white, .light), (.red, .mixed), (.clear, .mixed)] {
            let artwork = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { rect in
                color.setFill()
                rect.insetBy(dx: 8, dy: 8).fill()
                return true
            }
            precondition(IconArtworkTone.sample(artwork) == expected, "Contrast preview must ignore transparent margins")
            if expected == .dark || expected == .light {
                let face: DockImageTone = expected == .dark ? .dark : .light
                precondition(DockImageTone.calendarFace(artwork) == face, "Calendar follows the icon artwork")
            }
        }

        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("dropped_icon_本地 图片.png")
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        try data.write(to: file)
        try await checkDesktopWallpaper(store: root, picture: file)
        let fromPicker = await LocalIconImport.load(from: file)
        precondition(fromPicker?.image.isValid == true)
        let remote = await LocalIconImport.load(from: URL(string: "https://example.com/a.png")!)
        precondition(remote == nil)
        precondition(LocalIconImport(item: file, isFileURL: true) != nil)
        precondition(LocalIconImport(item: file.dataRepresentation, isFileURL: true) != nil)
        precondition(LocalIconImport(item: data, isFileURL: false) != nil)
        precondition(LocalIconImport(item: NSImage(data: data), isFileURL: false) != nil)
        precondition(LocalIconImport(item: URL(string: "https://example.com/a.png"), isFileURL: true) == nil)
        precondition(LocalIconImport(item: root, isFileURL: true) == nil)
        let original = try Data(contentsOf: file)
        precondition(original == data)
        let badImage = Data("invalid image".utf8)
        try badImage.write(to: file)
        let invalid = await LocalIconImport.load(from: file)
        precondition(invalid == nil)
        precondition(LocalIconImport(item: file, isFileURL: true) == nil)
        let preserved = try Data(contentsOf: file)
        precondition(preserved == badImage)
        print("PASS: display settings round-trip, icon grid sizing and non-destructive local image import")
    }

    private static func checkDockGlass(settings: AppSettings) throws {
        func style(_ value: Double, system: Bool = false, wallpaper: Bool = true,
                   reduced: Bool = false) -> DockPreviewPolicy.GlassStyle {
            DockPreviewPolicy.glassStyle(followsSystem: system, hasWallpaper: wallpaper,
                                         reduceTransparency: reduced, value: value)
        }
        for value in [0.0, 0.17, 0.5, 1.0] {
            precondition(style(value, system: true) == .clear, "photographic backdrops need untinted clear glass")
            precondition(style(value, system: true, wallpaper: false) == .regular)
            precondition(style(value, system: true, reduced: true) == .regular)
            precondition(style(value, reduced: true) == .regular)
            precondition(style(value) == (value == 0 ? .clear : .tinted(value)))
        }
        precondition(style(.nan) == .clear && style(-1) == .clear)
        precondition(style(2) == .tinted(1))
        let strip = DockStripMetrics.standard
        precondition(strip.height == 70 && strip.pitch == 54 && strip.iconSize == 50)
        precondition(strip.viewportWidth(count: 5, available: 644) + 2 * strip.inset == 290)
        precondition(strip.viewportWidth(count: 0, available: 644) == 0)
        precondition(strip.viewportWidth(count: 1, available: 15) == 0)
        let viewport = strip.viewportWidth(count: 17, available: 643.5)
        precondition(viewport == 11 * strip.pitch, "end on the last whole tile in a narrow window")
        precondition(17 * strip.pitch - viewport == 324, "the last six icons must scroll fully into view")
        for width in stride(from: CGFloat(330), through: 1650, by: 0.5) {
            let inner = strip.viewportWidth(count: 17, available: width)
            precondition(inner.truncatingRemainder(dividingBy: strip.pitch) == 0)
            precondition(inner <= 17 * strip.pitch && inner + 2 * strip.inset <= width)
            precondition(inner == 17 * strip.pitch || inner + strip.pitch + 2 * strip.inset > width)
        }
        let compact = DockStripMetrics.settings
        precondition(compact.viewportWidth(count: 5, available: 268) + 2 * compact.inset < 268 && compact.height < 68)
        let custom: [String: ConfigurationValue] = [
            "dockGlassFollowsSystem": .bool(false), "dockGlassIntensity": .double(0.37)
        ]
        let encoded = try JSONEncoder().encode(custom)
        let imported = try settings.importSettings(JSONDecoder().decode([String: ConfigurationValue].self, from: encoded))
        precondition(imported == 2)
        for followsSystem in [true, false] {
            _ = try settings.importSettings(["dockGlassFollowsSystem": .bool(followsSystem)])
            let result = try settings.exportSettings()
            precondition(result["dockGlassFollowsSystem"] == .bool(followsSystem))
            precondition(result["dockGlassIntensity"] == .double(0.37), "switching modes must preserve the manual tint")
        }
        _ = try settings.importSettings(["dockGlassIntensity": .int(3), "dockGlassFollowsSystem": .string("true")])
        let clamped = try settings.exportSettings()
        precondition(clamped["dockGlassIntensity"] == .double(1) && clamped["dockGlassFollowsSystem"] == .bool(false))
        print("PASS: system glass, tint range, accessibility, legacy settings and manual tint retention")
    }
}
