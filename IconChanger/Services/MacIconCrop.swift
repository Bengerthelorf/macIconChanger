import AppKit
import SwiftUI

enum MacIconCrop {
    static let bodyFraction: CGFloat = 824.0 / 1024

    static func profile(forSide side: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: side * (182.0 / 824), style: .continuous)
    }

    static func render(_ source: NSImage) -> NSImage? {
        let size = source.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }

        // The opaque body of a classic Mac icon occupies about 80% of its canvas.
        let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        let inset = canvas.width * (1 - bodyFraction) / 2
        let body = canvas.insetBy(dx: inset, dy: inset)
        guard let context = CGContext(
            data: nil, width: Int(canvas.width), height: Int(canvas.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Center-fill the mask while preserving the artwork's aspect ratio.
        let scale = max(body.width / size.width, body.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        let destination = CGRect(x: body.midX - width / 2, y: body.midY - height / 2,
                                 width: width, height: height)
        let mask = profile(forSide: body.width).path(in: body)
        context.setShadow(offset: CGSize(width: 0, height: -7), blur: 12,
                          color: CGColor(gray: 0, alpha: 0.18))
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.addPath(mask.cgPath)
        context.clip()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        source.draw(in: destination, from: .zero, operation: .sourceOver, fraction: 1,
                    respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()
        context.endTransparencyLayer()

        guard let result = context.makeImage() else { return nil }
        return NSImage(cgImage: result, size: canvas.size)
    }
}
