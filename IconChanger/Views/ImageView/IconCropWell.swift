import SwiftUI

struct IconCropWell: View {
    static let side: CGFloat = 124
    static let sheetSpace = "IconApplicationPreview"

    struct Feed {
        static let duration: TimeInterval = 0.22
        let origin: CGPoint   // Center of the dragged artwork in sheet coordinates.
        let started: Date

        init(origin: CGPoint, started: Date = Date()) {
            self.origin = origin
            self.started = started
        }

        var settled: Date { started.addingTimeInterval(Self.duration) }

        func remaining(at date: Date) -> CGFloat {
            let t = min(1, max(0, date.timeIntervalSince(started) / Self.duration))
            return (1 - t) * (1 - t) * (1 - t)
        }
    }

    struct Cut {
        let source: NSImage
        let image: NSImage
        let feed: Feed?
        let started: Date

        init(source: NSImage, image: NSImage, feed: Feed?) {
            self.source = source
            self.image = image
            self.feed = feed
            started = max(Date(), feed?.settled ?? .distantPast)
        }
    }

    let source: NSImage
    let feed: Feed?
    let cut: Cut?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let bed = geometry.frame(in: .named(Self.sheetSpace))
            let landing = feed ?? cut?.feed
            if reduceMotion {
                if let cut {
                    Image(nsImage: cut.image).resizable().scaledToFit()
                } else {
                    Image(nsImage: source).resizable().scaledToFit()
                }
            } else {
                // A quick release keeps the same landing clock. A held icon rests on the paper.
                let feedFrames = landing.map { frames(from: $0.started, duration: Feed.duration) } ?? []
                let cutFrames = cut.map { frames(from: $0.started, duration: IconCutFrame.duration) } ?? []
                let dates = (feedFrames + cutFrames).sorted()
                TimelineView(.explicit(dates)) { tick in
                    let date = max(Date(), tick.date)
                    // Work in the trimmer's 96-point coordinate space. Translate the
                    // actual drag origin so release and click converge on the same cut.
                    let scale = IconCropWell.side / IconCutFrame.side
                    let origin = landing.map { CGPoint(x: ($0.origin.x - bed.minX) / scale,
                                                       y: ($0.origin.y - bed.minY) / scale) }
                    IconCutFrame(artwork: cut?.source ?? source, result: cut?.image,
                                 elapsed: cut.map { max(0, date.timeIntervalSince($0.started)) } ?? 0,
                                 feedOrigin: origin, feedRemaining: landing?.remaining(at: date) ?? 0)
                        .frame(width: IconCutFrame.side, height: IconCutFrame.side)
                        .scaleEffect(scale)
                        .frame(width: Self.side, height: Self.side)
                }
                .id(cut?.started ?? landing?.started)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func frames(from start: Date, duration: TimeInterval) -> [Date] {
        (0...Int(ceil(duration * 60))).map { start.addingTimeInterval(Double($0) / 60) }
    }
}

struct IconCutFrame: View {
    static let side: CGFloat = 96
    static let duration: TimeInterval = 0.94
    var artwork: NSImage?
    var result: NSImage?
    var elapsed: TimeInterval = 0
    var feedOrigin: CGPoint?
    var feedRemaining: CGFloat = 0

    // The two transparent tool layers share a 288 px artboard, displayed at 96 pt.
    // The print sits on the sheet, immediately to the left of the transparent clamp.
    private static let trimmer = NSImage(named: "CropPaperTrimmer") ?? NSImage()
    private static let blade = NSImage(named: "CropTrimmerBlade") ?? NSImage()
    private let printSide: CGFloat = 39
    private let printCenter = CGPoint(x: 46, y: 44)
    private let hinge = UnitPoint(x: 220.0 / 288, y: 53.0 / 288)

    var body: some View {
        if let result, elapsed >= Self.duration {
            Image(nsImage: result).resizable().scaledToFit()
        } else {
            let entry = feedOrigin == nil ? 1 - ease(from: 0, to: 0.22) : feedRemaining
            let down = ease(from: 0.24, to: 0.49)
            let flash = ease(from: 0.44, to: 0.50) * (1 - ease(from: 0.53, to: 0.66))
            let removed = ease(from: 0.50, to: 0.67)
            let lift = ease(from: 0.58, to: Self.duration)
            let toolOpacity = (1 - entry) * (1 - ease(from: 0.62, to: 0.85))
            let side = printSide + (Self.side * MacIconCrop.bodyFraction - printSide) * lift
            let toolScale = 1 - 0.10 * (1 - toolOpacity)

            ZStack {
                Image(nsImage: Self.trimmer).resizable()
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 2)
                    .scaleEffect(toolScale)
                    .opacity(toolOpacity)
                if let artwork {
                    let moving = entry
                    let origin = feedOrigin ?? CGPoint(x: Self.side / 2, y: Self.side / 2)
                    let center = CGPoint(x: printCenter.x + (origin.x - printCenter.x) * moving,
                                         y: printCenter.y + (origin.y - printCenter.y) * moving)
                    let fit = Self.side / max(1, max(artwork.size.width, artwork.size.height))
                    let size = CGSize(width: side + (artwork.size.width * fit - side) * moving,
                                      height: side + (artwork.size.height * fit - side) * moving)
                    Group {
                        if removed >= 1, let result {
                            Image(nsImage: result).resizable().scaledToFit()
                                .frame(width: side / MacIconCrop.bodyFraction,
                                       height: side / MacIconCrop.bodyFraction)
                        } else {
                            printOnPaper(artwork, size: size, flash: flash, removed: removed)
                        }
                    }
                    .position(x: center.x + (48 - center.x) * lift,
                              y: center.y + (48 - center.y) * lift)
                }
                // The raised handle is foreshortened. Rotate the full-length lever
                // about the pin and tighten its contact shadow as it meets the bed.
                Image(nsImage: Self.blade).resizable()
                    .scaleEffect(x: 1, y: 1.38, anchor: hinge)
                    .rotation3DEffect(.degrees(43 * (1 - down)), axis: (x: 1, y: 0, z: 0),
                                      anchor: hinge, perspective: 0.14)
                    .shadow(color: .black.opacity(0.28 - 0.15 * down),
                            radius: 1.5 - 1.2 * down, x: 1.8 * (1 - down), y: 2 * (1 - down))
                    .scaleEffect(toolScale)
                    .opacity(toolOpacity)
            }
            .frame(width: Self.side, height: Self.side)
        }
    }

    private func printOnPaper(_ image: NSImage, size: CGSize, flash: Double, removed: Double) -> some View {
        let side = min(size.width, size.height)
        let profile = MacIconCrop.profile(forSide: side)
        return Image(nsImage: image).resizable().scaledToFill()
            .frame(width: size.width, height: size.height).clipped()
            .mask {
                ZStack {
                    Rectangle().opacity(1 - removed)
                    profile.fill(.white)
                }
            }
            .overlay {
                if flash > 0 {
                    ZStack {
                        Color.accentColor
                        profile.stroke(.white, lineWidth: 2)
                    }
                    .mask {
                        Path { path in
                            let rect = CGRect(x: 0, y: 0, width: side, height: side)
                            path.addRect(rect)
                            path.addPath(profile.path(in: rect))
                        }
                        .fill(style: FillStyle(eoFill: true))
                    }
                    .opacity(flash * (1 - removed))
                }
            }
    }

    private func ease(from start: TimeInterval, to end: TimeInterval) -> Double {
        let t = min(1, max(0, (elapsed - start) / (end - start)))
        return t * t * (3 - 2 * t)
    }
}
