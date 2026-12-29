import Foundation
import CoreGraphics

private func checkDockWallpaperBand() {
    // A landscape image with a bright middle and a dark lower strip, or vice versa.
    func image(lowerValue: UInt8) -> CGImage {
        let width = 600, height = 300
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = y >= 220 ? lowerValue : 255 - lowerValue
                let index = (y * width + x) * 4
                pixels[index] = value
                pixels[index + 1] = value
                pixels[index + 2] = value
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(pixels) as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }
    let screen = CGSize(width: 480, height: 300)
    let dark = image(lowerValue: 24)
    let lower = DockWallpaperBand(image: dark, display: screen)!
    precondition(lower.desktop.width == 480 && lower.desktop.height == 300 && lower.size == screen)
    precondition(lower.tone == .dark, "the middle of the photo must not dictate the Dock's contrast")
    precondition(DockWallpaperBand(image: image(lowerValue: 230), display: screen)?.tone == .light)
    precondition(DockWallpaperBand(image: dark, display: .zero) == nil)
    let wide = DockWallpaperBand(image: dark, display: CGSize(width: 600, height: 120))!
    precondition(wide.tone == .light, "respect vertical cropping on a wide display")
    print("PASS: Dock samples the lower display crop and isolates the fade from the icons")
}

func checkDesktopWallpaper(store: URL, picture: URL) async throws {
    checkDockWallpaperBand()
    let stock = URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")
    let index = store.appendingPathComponent("Store/Index.plist")
    let shared = UUID(), external = UUID()
    func plist(_ contents: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0)
    }
    func selection(_ asset: String, key: String = "Desktop") throws -> [String: Any] {
        let choice: [String: Any] = [
            "Provider": "com.apple.wallpaper.choice.aerials",
            "Configuration": try plist(["assetID": asset])
        ]
        return [key: ["Content": ["Choices": [choice]]]]
    }
    func resolve(_ url: URL? = nil, display: String? = nil) -> DesktopWallpaper {
        DesktopWallpaper.resolve(desktopURL: url, displayID: display, store: store)
    }
    precondition(resolve() == .unavailable)
    precondition(resolve(URL(string: "https://example.com/background")) == .unavailable)
    try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
    let all = try selection(shared.uuidString, key: "Linked")
    let override = try selection(external.uuidString)
    try plist(["AllSpacesAndDisplays": all, "Displays": ["external": override]]).write(to: index)
    precondition(resolve(stock) == .aerial(shared))
    precondition(resolve(stock, display: "external") == .aerial(external))
    precondition(resolve(picture) == .picture(picture), "an explicit desktop photo wins over an old aerial")
    let photo = await resolve(picture).image(store: store)
    precondition(photo != nil)
    let thumbnail = store.appendingPathComponent("aerials/thumbnails/\(shared.uuidString).png")
    try FileManager.default.createDirectory(at: thumbnail.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: picture, to: thumbnail)
    let preview = await resolve(stock).image(store: store)
    precondition(preview != nil, "use the local thumbnail when the video is unavailable")
    let missing = await resolve(stock, display: "external").image(store: store)
    precondition(missing == nil, "never show an unrelated aerial from another display")
    try plist(["AllSpacesAndDisplays": selection("../../not-an-asset")]).write(to: index)
    precondition(resolve(stock) == .unavailable)
    try plist(["Displays": ["external": override], "SystemDefault": all]).write(to: index)
    precondition(resolve() == .unavailable, "do not guess from SystemDefault when displays are configured separately")
    try Data("invalid".utf8).write(to: index)
    precondition(resolve(stock) == .picture(stock))
    print("PASS: local photos, linked and per-display aerials, thumbnail fallback and malformed wallpaper metadata")
}
