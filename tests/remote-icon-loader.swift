import AppKit

enum UIReviewMode {
    static var isEnabled = false
}

private final class IconFixture: URLProtocol {
    static var requests: [String] = []
    static var original = Data()
    static var preview = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let name = url.lastPathComponent
        Self.requests.append(name)
        if name == "offline.icns" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let data: Data
        switch name {
        case "original.icns": data = Self.original
        case "preview.png", "small.icns": data = Self.preview
        default: data = Data("broken icon".utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: name == "missing.icns" ? 404 : 200,
                                       httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
enum RemoteIconLoaderTests {
    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IconFixture.self]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let loader = IconImageLoader(session: session)
        let base = URL(string: "https://fixture.invalid/")!
        let originalURL = base.appendingPathComponent("original.icns")
        IconFixture.preview = png(64)
        let small = chunk("ic07", png(128))
        let large = chunk("ic10", png(1024))
        IconFixture.original = chunk("icns", small + large)
        let localURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".icns")
        try IconFixture.original.write(to: localURL)
        defer { try? FileManager.default.removeItem(at: localURL) }
        let local = try await loader.image(for: localURL)!
        precondition(width(local) == 1024, "preserve the largest local ICNS representation")
        let thumbnail = try await loader.image(for: base.appendingPathComponent("preview.png"))!
        precondition(width(thumbnail) == 64 && IconFixture.requests == ["preview.png"])

        async let first = loader.bestImage(originalURL: originalURL, thumbnail: thumbnail)
        async let second = loader.bestImage(originalURL: originalURL, thumbnail: thumbnail)
        let (a, b) = await (first, second)
        precondition(width(a) == 1024 && width(b) == 1024, "use the largest ICNS representation")
        let cached = await loader.bestImage(originalURL: originalURL, thumbnail: thumbnail)
        precondition(width(cached) == 1024)
        precondition(IconFixture.requests == ["preview.png", "original.icns"], "share originals across actions")

        for file in ["missing.icns", "offline.icns", "corrupt.icns", "small.icns"] {
            let best = await loader.bestImage(originalURL: base.appendingPathComponent(file), thumbnail: a)
            precondition(best === a, "keep available image if the original is missing, invalid or smaller")
        }
        let count = IconFixture.requests.count
        UIReviewMode.isEnabled = true
        let isolated = await loader.bestImage(originalURL: base.appendingPathComponent("other.icns"), thumbnail: thumbnail)
        precondition(isolated === thumbnail && IconFixture.requests.count == count, "UI review must not request remote images")
        print("PASS: on-demand ICNS resolution, request sharing, fallback and UI review isolation")
    }

    private static func png(_ size: Int) -> Data {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        memset(bitmap.bitmapData!, 255, bitmap.bytesPerRow * size)
        return bitmap.representation(using: .png, properties: [:])!
    }

    private static func chunk(_ type: String, _ data: Data) -> Data {
        var size = UInt32(data.count + 8).bigEndian
        return Data(type.utf8) + withUnsafeBytes(of: &size) { Data($0) } + data
    }

    private static func width(_ image: NSImage) -> Int {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width ?? 0
    }
}
