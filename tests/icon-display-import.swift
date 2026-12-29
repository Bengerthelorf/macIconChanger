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
        precondition(initial["wallpaperBleed"] == .double(60))
        precondition(initial["wallpaperBlur"] == .double(28))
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
        for (key, value) in preferences { precondition(result[key] == value, key) }

        let invalidSize = try settings.importSettings([IconGridLayout.sizeKey: .string("96")])
        let large = try settings.importSettings([IconGridLayout.sizeKey: .int(Int.max)])
        precondition(invalidSize == 0 && large == 1)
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
        }

        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("dropped_icon_本地 图片.png")
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        try data.write(to: file)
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
}
