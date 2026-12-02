import AppKit

@main
enum MacIconCropTests {
    static func main() {
        for size in [NSSize(width: 400, height: 200), NSSize(width: 200, height: 400)] {
            let source = NSImage(size: size, flipped: false) { rect in
                NSColor.red.setFill()
                rect.fill()
                let side = min(rect.width, rect.height)
                let center = CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
                NSColor.green.setFill()
                center.fill()
                // Leave a hole in the artwork to check that the crop preserves alpha.
                center.insetBy(dx: side * 0.4, dy: side * 0.4).fill(using: .clear)
                return true
            }
            let cropped = MacIconCrop.render(source)!
            let bitmap = NSBitmapImageRep(cgImage: cropped.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
            precondition(bitmap.pixelsWide == 1024 && bitmap.pixelsHigh == 1024)
            func pixel(_ x: Int, _ y: Int) -> NSColor {
                bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            }
            precondition(pixel(10, 512).alphaComponent == 0, "transparent margin")
            precondition(pixel(105, 105).alphaComponent == 0, "rounded corner")
            precondition(pixel(512, 512).alphaComponent == 0, "source transparency")
            for (x, y) in [(105, 512), (918, 512), (512, 105), (512, 918)] {
                let color = pixel(x, y)
                precondition(color.greenComponent > 0.9 && color.redComponent < 0.1 && color.alphaComponent == 1,
                             "the center square should fill the mask without stretching the outer bands")
            }
        }
        let icon = NSImage(size: NSSize(width: 96, height: 96))
        let now = Date()
        let feed = IconCropWell.Feed(origin: CGPoint(x: 60, y: 12), started: now)
        precondition(feed.remaining(at: now) == 1)
        let halfway = feed.remaining(at: now.addingTimeInterval(IconCropWell.Feed.duration / 2))
        precondition(halfway > 0 && halfway < 1)
        precondition(feed.remaining(at: feed.settled.addingTimeInterval(0.001)) == 0)
        let quickDrop = IconCropWell.Cut(source: icon, image: icon, feed: feed)
        precondition(quickDrop.started >= feed.settled && quickDrop.feed?.started == feed.started,
                     "a quick release must finish the same landing before lowering the blade")
        let held = IconCropWell.Feed(origin: .zero, started: now.addingTimeInterval(-2))
        let released = Date()
        let heldDrop = IconCropWell.Cut(source: icon, image: icon, feed: held)
        precondition(heldDrop.started >= released && held.remaining(at: heldDrop.started) == 0,
                     "a settled icon should stay on the paper when the blade starts")
        print("PASS: fast and held drops keep their landing clock through the cut")
        print("PASS: Mac icon crop preserves aspect ratio, transparent artwork, margins, and rounded corners")
    }
}
