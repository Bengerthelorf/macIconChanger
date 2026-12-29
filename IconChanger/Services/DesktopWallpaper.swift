import AppKit
import AVFoundation
import ImageIO

/// Project the wallpaper onto the display first. The Dock sees the bottom of
/// that projection, even when the preview lives in a much narrower window.
struct DockWallpaperBand {
    let desktop: CGImage
    let size: CGSize
    let tone: DockImageTone

    init?(image: CGImage, display: CGSize) {
        guard display.width.isFinite, display.height.isFinite,
              display.width > 0, display.height > 0 else { return nil }
        let pixels = CGSize(width: image.width, height: image.height)
        let scale = min(pixels.width / display.width, pixels.height / display.height)
        let width = display.width * scale, height = display.height * scale
        let visible = CGRect(x: (pixels.width - width) / 2, y: (pixels.height - height) / 2,
                             width: width, height: height).integral
        guard let crop = image.cropping(to: visible) else { return nil }
        desktop = crop
        size = display

        let sampleHeight = min(height, DockStripMetrics.standard.height * scale)
        let strip = CGRect(x: width / 4, y: height - sampleHeight, width: width / 2, height: sampleHeight)
        tone = DockImageTone.sample(crop.cropping(to: strip) ?? crop)
    }
}

enum DockImageTone {
    case light, dark

    // Icon appearance on macOS can differ from both the window and wallpaper.
    // Ignore the Calendar icon's colored header and transparent margins.
    static func calendarFace(_ icon: NSImage) -> Self? {
        guard let raster = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = CGFloat(raster.width), h = CGFloat(raster.height)
        let face = CGRect(x: w * 0.2, y: h * 0.35, width: w * 0.6, height: h * 0.45)
        return raster.cropping(to: face).map(sample)
    }

    // Sample once per loaded image, outside the glass and blur slider updates.
    static func sample(_ image: CGImage) -> Self {
        let width = 24, height = 4
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return .dark }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var luminance = 0
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            luminance += 21 * Int(bytes[i]) + 72 * Int(bytes[i + 1]) + 7 * Int(bytes[i + 2])
        }
        return luminance < 128 * 100 * width * height ? .dark : .light
    }
}

/// Read only local wallpaper assets. The wallpaper service can return the system's
/// stock picture for an Aerial even when the selected video is already on disk.
enum DesktopWallpaper: Equatable, Sendable {
    case picture(URL)
    case aerial(UUID)
    case unavailable

    static var store: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.apple.wallpaper", isDirectory: true)
    }

    static func resolve(desktopURL: URL?, displayID: String?, store: URL = store) -> Self {
        let picture = desktopURL.flatMap { $0.isFileURL ? $0 : nil }
        if let picture, picture.path != "/System/Library/CoreServices/DefaultDesktop.heic",
           !picture.path.hasPrefix("/System/Library/Wallpapers/.default/") {
            return .picture(picture)
        }

        // Apple's store is not a public API. Only accept an unambiguous Aerial
        // selection and a valid asset UUID, never a file path from the plist.
        if let data = try? Data(contentsOf: store.appendingPathComponent("Store/Index.plist")),
           let index = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let choice = desktopChoice(in: index, displayID: displayID),
           choice["Provider"] as? String == "com.apple.wallpaper.choice.aerials" {
            guard let configuration = choice["Configuration"] as? Data,
                  let object = try? PropertyListSerialization.propertyList(from: configuration, format: nil) as? [String: Any],
                  let asset = object["assetID"] as? String, let id = UUID(uuidString: asset)
            else { return .unavailable }
            return .aerial(id)
        }
        return picture.map(Self.picture) ?? .unavailable
    }

    private static func desktopChoice(in index: [String: Any], displayID: String?) -> [String: Any]? {
        typealias Record = [String: Any]
        let displays = index["Displays"] as? [String: Record]
        let display = displayID.flatMap { displays?[$0] }
        let shared = index["AllSpacesAndDisplays"] as? Record
        let hasSpaces = (index["Spaces"] as? Record)?.isEmpty == false
        let hasDisplayOverrides = displays?.isEmpty == false
        let fallback = hasSpaces || hasDisplayOverrides ? nil : index["SystemDefault"] as? Record
        let selection = display ?? shared ?? fallback
        guard let desktop = (selection?["Desktop"] ?? selection?["Linked"]) as? Record,
              let content = desktop["Content"] as? Record,
              let choices = content["Choices"] as? [Record], choices.count == 1 else { return nil }
        return choices.first
    }

    func dockBand(display: CGSize, store: URL = store) async -> DockWallpaperBand? {
        guard let image = await image(store: store), !Task.isCancelled else { return nil }
        return DockWallpaperBand(image: image, display: display)
    }

    func image(store: URL = store) async -> CGImage? {
        switch self {
        case .unavailable:
            return nil
        case .picture(let url):
            if ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()) {
                return await Self.videoFrame(at: url)
            }
            return Self.thumbnail(at: url)
        case .aerial(let id):
            let aerials = store.appendingPathComponent("aerials", isDirectory: true)
            let videos = [
                aerials.appendingPathComponent("videos", isDirectory: true),
                URL(fileURLWithPath: "/Library/Application Support/com.apple.idleassetsd/Customer/4KSDR240FPS", isDirectory: true)
            ]
            for folder in videos {
                guard !Task.isCancelled else { return nil }
                let file = folder.appendingPathComponent(id.uuidString).appendingPathExtension("mov")
                if let frame = await Self.videoFrame(at: file) { return frame }
            }
            return Self.thumbnail(at: aerials.appendingPathComponent("thumbnails/\(id.uuidString).png"))
        }
    }

    private static func videoFrame(at url: URL) async -> CGImage? {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 2560, height: 1600)
        return try? await generator.image(at: .zero).image
    }

    private static func thumbnail(at url: URL) -> CGImage? {
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2560,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
