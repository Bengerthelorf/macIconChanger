import AppKit

enum UIReviewMode {
    static var isEnabled = false
}

private final class IconFixture: URLProtocol {
    static var requests: [String] = []
    static var original = Data()
    static var preview = Data()
    static let started = AsyncStream<Void>.makeStream()
    static let stopped = AsyncStream<Void>.makeStream()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {
        if request.url?.lastPathComponent == "pending.png" { Self.stopped.continuation.yield(()) }
    }

    override func startLoading() {
        let url = request.url!
        let name = url.lastPathComponent
        Self.requests.append(name)
        if name == "pending.png" {
            Self.started.continuation.yield(())
            return
        }
        if name == "offline.icns" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let data: Data
        switch name {
        case "original.icns": data = Self.original
        case "preview.png", "small.icns", "declared.png", "oversized.png", "insecure.png": data = Self.preview
        case "retry.png": data = request.cachePolicy == .reloadIgnoringLocalCacheData ? Self.preview : Data()
        default: data = Data("broken icon".utf8)
        }
        let finalURL = name == "insecure.png" ? URL(string: "http://fixture.invalid/image")! : url
        let headers = name == "declared.png" ? ["Content-Length": String(RemoteImagePolicy.maxResponseBytes + 1)] : nil
        let response = HTTPURLResponse(url: finalURL, statusCode: name == "missing.icns" ? 404 : 200,
                                       httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data.prefix(data.count / 2))
        client?.urlProtocol(self, didLoad: data.suffix(data.count - data.count / 2))
        if name == "oversized.png" {
            let chunk = Data(count: 1024 * 1024)
            for _ in 0..<20 { client?.urlProtocol(self, didLoad: chunk) }
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
enum RemoteIconLoaderTests {
    static func main() async throws {
        // An uncancelled transport or a lost continuation must fail CI, not hang it.
        alarm(60)
        defer { alarm(0) }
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
        let localURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent(UUID().uuidString + ".icns")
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
        for name in ["declared.png", "oversized.png", "insecure.png"] {
            let rejected = try await loader.image(for: base.appendingPathComponent(name))
            precondition(rejected == nil, "reject invalid image response \(name)")
        }
        let retry = base.appendingPathComponent("retry.png")
        let failed = try await loader.image(for: retry)
        let retried = try await loader.image(for: retry, retry: true)
        precondition(failed == nil && retried.map(width) == 64)
        let pending = Task { try await loader.image(for: base.appendingPathComponent("pending.png")) }
        for await _ in IconFixture.started.stream { break }
        pending.cancel()
        do {
            _ = try await pending.value
            preconditionFailure("expected request cancellation")
        } catch is CancellationError {}
        for await _ in IconFixture.stopped.stream { break }
        print("PASS: bounded chunked downloads, cache-bypassing retry and transport cancellation")
        try await cancellationSharing()
        let count = IconFixture.requests.count
        UIReviewMode.isEnabled = true
        let isolated = await loader.bestImage(originalURL: base.appendingPathComponent("other.icns"), thumbnail: thumbnail)
        precondition(isolated === thumbnail && IconFixture.requests.count == count, "UI review must not request remote images")
        print("PASS: on-demand ICNS resolution, request sharing, fallback and UI review isolation")
    }

    private static func cancellationSharing() async throws {
        let pool = SharedTaskPool<String, Int>()
        let started = AsyncStream<Void>.makeStream()
        let joined = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let first = Task {
            try await pool.value(for: "icon") {
                started.continuation.yield(())
                for await _ in release.stream { break }
                try Task.checkCancellation()
                return 42
            }
        }
        for await _ in started.stream { break }
        let other = Task {
            try await pool.value(for: "icon", onJoin: { joined.continuation.yield(()) }) {
                fatalError("same request must be shared")
            }
        }
        for await _ in joined.stream { break }
        first.cancel()
        do {
            _ = try await first.value
            preconditionFailure("a cancelled subscriber should leave immediately")
        } catch is CancellationError {}
        release.continuation.yield(())
        let value = try await other.value
        precondition(value == 42, "the remaining subscriber should receive the original result")
        print("PASS: cancelling one subscriber preserves the other window's request")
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
