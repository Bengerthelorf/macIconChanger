//
//  IconImageLoader.swift
//  IconChanger
//

import Foundation
@preconcurrency import AppKit

/// The picker and drag providers own their files. Keep only the decoded image.
struct LocalIconImport: Identifiable {
    let id = UUID()
    let image: NSImage

    init?(item: Any?, isFileURL: Bool) {
        let candidate: NSImage?
        if let image = item as? NSImage {
            candidate = image
        } else if let data = item as? Data, !isFileURL {
            candidate = NSImage(data: data)
        } else {
            let url = (item as? URL) ?? (item as? Data).flatMap {
                URL(dataRepresentation: $0, relativeTo: nil)
            }
            guard let url, url.isFileURL,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { return nil }
            candidate = NSImage(contentsOf: url)
        }
        guard let candidate, candidate.isValid else { return nil }
        self.image = candidate
    }
}

/// Sample a small sRGB buffer and ignore transparency and antialiased edges.
enum IconArtworkTone {
    case dark, light, mixed

    static func sample(_ image: NSImage) -> Self {
        let side = 16
        guard let raster = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return .mixed }
        context.draw(raster, in: CGRect(x: 0, y: 0, width: side, height: side))
        var dark = 0, light = 0, visible = 0
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let alpha = Int(bytes[i + 3])
            guard alpha >= 64 else { continue }
            visible += 1
            if Int(max(bytes[i], bytes[i + 1], bytes[i + 2])) * 4 < alpha { dark += 1 }
            if Int(min(bytes[i], bytes[i + 1], bytes[i + 2])) * 4 > alpha * 3 { light += 1 }
        }
        if dark * 10 > visible * 9 { return .dark }
        if light * 10 > visible * 9 { return .light }
        return .mixed
    }
}

/// Wrapper to safely pass NSImage across concurrency boundaries.
private struct SendableImage: @unchecked Sendable {
    let image: NSImage?
}

/// Shared image loader with in-memory caching and request de-duplication.
actor IconImageLoader {
    static let shared = IconImageLoader()

    private let cache = NSCache<NSURL, NSImage>()
    private let session: URLSession
    private var inFlightTasks: [NSURL: Task<SendableImage, Error>] = [:]

    init(session: URLSession? = nil) {
        self.session = session ?? Self.makeSession()
        cache.countLimit = 150
        cache.totalCostLimit = 30 * 1024 * 1024
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.requestCachePolicy = .returnCacheDataElseLoad

        // Rely on NSCache for in-memory; use modest URLSession disk cache only.
        configuration.urlCache = URLCache(
            memoryCapacity: 10 * 1024 * 1024,
            diskCapacity: 100 * 1024 * 1024,
            diskPath: "IconImageLoaderCache"
        )

        return URLSession(configuration: configuration)
    }

    /// Resolve the original only after an explicit preview, favorite or appearance action.
    func bestImage(originalURL: URL, thumbnail: NSImage) async -> NSImage {
        guard !Task.isCancelled, RemoteImagePolicy.acceptsRemoteURL(originalURL),
              let original = try? await image(for: originalURL),
              Self.pixelCount(original) >= Self.pixelCount(thumbnail) else {
            return thumbnail
        }
        return original
    }

    private static func pixelCount(_ image: NSImage) -> Double {
        image.representations.map { Double($0.pixelsWide) * Double($0.pixelsHigh) }.max() ?? 0
    }

    func image(for url: URL) async throws -> NSImage? {
        if UIReviewMode.isEnabled && !url.isFileURL {
            guard url.host == "ui-review.invalid" else { return nil }
            let samples = ["/System/Applications/Notes.app", "/System/Applications/Calendar.app", "/System/Applications/Mail.app"]
            let index = max(0, Int(url.deletingPathExtension().lastPathComponent) ?? 0)
            return NSWorkspace.shared.icon(forFile: samples[index % samples.count])
        }
        let nsURL = url as NSURL

        if let cachedImage = cache.object(forKey: nsURL) {
            return cachedImage
        }

        if let existingTask = inFlightTasks[nsURL] {
            return try await existingTask.value.image
        }

        let task = Task<SendableImage, Error> {
            let img = try await self.fetchImage(for: url)
            return SendableImage(image: img)
        }

        inFlightTasks[nsURL] = task

        do {
            let result = try await task.value
            finish(taskFor: nsURL, with: result.image)
            return result.image
        } catch {
            finish(taskFor: nsURL, with: nil)
            throw error
        }
    }

    private func finish(taskFor url: NSURL, with image: NSImage?) {
        inFlightTasks.removeValue(forKey: url)

        if let image {
            cache.setObject(image, forKey: url, cost: imageCacheCost(for: image))
        }
    }

    private func fetchImage(for url: URL) async throws -> NSImage? {
        if url.isFileURL {
            return loadLocalImage(from: url)
        } else {
            guard RemoteImagePolicy.acceptsRemoteURL(url) else {
                return nil
            }
            return try await downloadImage(from: url)
        }
    }

    private func downloadImage(from url: URL) async throws -> NSImage? {
        let (bytes, response) = try await session.bytes(from: url)

        guard let httpResponse = response as? HTTPURLResponse,
              200..<300 ~= httpResponse.statusCode,
              let finalURL = response.url, RemoteImagePolicy.acceptsRemoteURL(finalURL),
              RemoteImagePolicy.acceptsContentLength(response.expectedContentLength) else {
            return nil
        }

        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in bytes {
            guard data.count < RemoteImagePolicy.maxResponseBytes else {
                return nil
            }
            data.append(byte)
        }

        guard !data.isEmpty else { return nil }
        return makeDetachedImage(from: data)
    }

    private func loadLocalImage(from url: URL) -> NSImage? {
        let image = NSImage(byReferencing: url)
        guard image.isValid else { return nil }
        return largestBitmap(in: image) ?? image
    }

    private func makeDetachedImage(from data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.isValid else { return nil }
        return largestBitmap(in: image)
    }

    private func largestBitmap(in image: NSImage) -> NSImage? {
        // ICNS files contain several raster sizes. Select by pixels, not point size
        // or screen scale, before flattening the image for saving and cropping.
        let representations = image.representations.compactMap { $0 as? NSBitmapImageRep }
            .sorted { Double($0.pixelsWide) * Double($0.pixelsHigh) > Double($1.pixelsWide) * Double($1.pixelsHigh) }
        guard let bitmap = representations.lazy.compactMap({ $0.cgImage }).first
                ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
    }

    /// Drop all in-memory cached images to reduce memory footprint (e.g. when entering background).
    func purgeMemoryCache() {
        cache.removeAllObjects()
    }

    private func imageCacheCost(for image: NSImage) -> Int {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return 1
        }

        let bytesPerPixel = 4
        return Int(cgImage.width * cgImage.height * bytesPerPixel)
    }
}

/// Caches NSWorkspace thumbnails for application bundles to avoid repeated disk lookups.
final class AppIconCache {
    static let shared = AppIconCache()

    private let cache = NSCache<NSURL, NSImage>()

    private init() {
        cache.countLimit = 200
        cache.totalCostLimit = 20 * 1024 * 1024
    }

    /// Keep workspace lookups off the main thread. The returned image is only
    /// displayed, never mutated. NSImage gains Sendable conformance in macOS 14.
    @MainActor
    func displayIcon(for url: URL, isFolder: Bool = false) async -> NSImage? {
        if !isFolder, let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        let result = await Task.detached(priority: .userInitiated) {
            let image = isFolder
                ? NSWorkspace.shared.icon(forFile: url.path)
                : AppIconCache.shared.icon(for: url)
            return SendableImage(image: image)
        }.value
        return result.image
    }

    /// Returns the cached icon if available, otherwise loads from disk synchronously.
    private func icon(for appURL: URL) -> NSImage {
        let key = appURL as NSURL
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        cache.setObject(icon, forKey: key, cost: cacheCost(for: icon))
        return icon
    }

    func remove(for appURL: URL) {
        let key = appURL as NSURL
        cache.removeObject(forKey: key)
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    private func cacheCost(for image: NSImage) -> Int {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return 1
        }
        return Int(cgImage.width * cgImage.height * 4)
    }
}
