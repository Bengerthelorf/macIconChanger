import SwiftUI

struct IconCropWell: View {
    static let sheetSpace = "IconApplicationPreview"

    struct Feed {
        static let duration: TimeInterval = 0.30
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
                    IconCutFrame(artwork: source)
                }
            } else {
                // A quick release keeps the same landing clock. A held icon rests on the paper.
                let feedFrames = landing.map { frames(from: $0.started, duration: Feed.duration) } ?? []
                let cutFrames = cut.map { frames(from: $0.started, duration: IconCutFrame.duration) } ?? []
                let dates = (feedFrames + cutFrames).sorted()
                TimelineView(.explicit(dates)) { tick in
                    let date = max(Date(), tick.date)
                    let origin = landing.map { CGPoint(x: $0.origin.x - bed.minX, y: $0.origin.y - bed.minY) }
                    IconCutFrame(artwork: cut?.source ?? source, result: cut?.image,
                                 elapsed: cut.map { max(0, date.timeIntervalSince($0.started)) } ?? 0,
                                 feedOrigin: origin, feedRemaining: landing?.remaining(at: date) ?? 0)
                }
                .id(cut?.started ?? landing?.started)
            }
        }
        .frame(width: 96, height: 96)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func frames(from start: Date, duration: TimeInterval) -> [Date] {
        (0...Int(ceil(duration * 60))).map { start.addingTimeInterval(Double($0) / 60) }
    }
}

struct IconCutFrame: View {
    static let duration: TimeInterval = 1.30
    var artwork: NSImage?
    var result: NSImage?
    var elapsed: TimeInterval = 0
    var feedOrigin: CGPoint?
    var feedRemaining: CGFloat = 0

    // The two transparent tool layers share a 288 px artboard, displayed at 96 pt.
    // The print sits on the sheet, immediately to the left of the transparent clamp.
    private let printSide: CGFloat = 39
    private let printCenter = CGPoint(x: 46, y: 44)
    private let hinge = UnitPoint(x: 220.0 / 288, y: 53.0 / 288)

    var body: some View {
        if let result, elapsed >= Self.duration {
            Image(nsImage: result).resizable().scaledToFit()
        } else {
            let down = ease(from: 0.14, to: 0.59)
            let flash = ease(from: 0.59, to: 0.70) * (1 - ease(from: 0.72, to: 0.90))
            let removed = ease(from: 0.76, to: 1.00)
            let lift = ease(from: 0.70, to: Self.duration)
            let toolOpacity = 1 - ease(from: 0.86, to: 1.23)
            let side = printSide + (96 * MacIconCrop.bodyFraction - printSide) * lift

            ZStack {
                Image("CropPaperTrimmer").resizable().opacity(toolOpacity)
                if let artwork {
                    let moving = feedRemaining
                    let origin = feedOrigin ?? printCenter
                    let center = CGPoint(x: printCenter.x + (origin.x - printCenter.x) * moving,
                                         y: printCenter.y + (origin.y - printCenter.y) * moving)
                    let fit = 96 / max(1, max(artwork.size.width, artwork.size.height))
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
                // From overhead a lowering lever projects farther down the bed.
                // Keep its pivot fixed and tighten its shadow as the blade meets the paper.
                Image("CropTrimmerBlade").resizable()
                    .scaleEffect(x: 1, y: 1 + 0.38 * down, anchor: hinge)
                    .shadow(color: .black.opacity(0.22 - 0.15 * down),
                            radius: 0.8 - 0.6 * down, x: 0.8 * (1 - down), y: 0.9 * (1 - down))
                    .opacity(toolOpacity)
            }
            .frame(width: 96, height: 96)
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
