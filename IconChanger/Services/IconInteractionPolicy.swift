import Foundation

enum IconGridLayout {
    static let sizeKey = "iconGridSize"
    static let defaultSize = 96
    static let sizes = 64...192
    static let spacing: CGFloat = 8
    static let inset: CGFloat = 16

    static func size(for storedValue: Int) -> CGFloat {
        CGFloat(min(sizes.upperBound, max(sizes.lowerBound, storedValue)))
    }

    static func columnCount(width: CGFloat, iconSize: CGFloat) -> Int {
        let available = max(0, width - 2 * inset)
        return max(1, Int((available + spacing) / (iconSize + spacing)))
    }
}

enum IconFetchInteractionEvent {
    case viewAppeared
    case styleChanged
    case localIconChanged
    case userRequestedLoad
    case userRequestedRefresh

    var isAutomatic: Bool {
        switch self {
        case .viewAppeared, .styleChanged:
            return true
        case .localIconChanged, .userRequestedLoad, .userRequestedRefresh:
            return false
        }
    }
}

enum IconFetchInteractionAction: Equatable {
    case none
    case loadAllowingCache
    case refreshFromNetwork
}

enum IconFetchInteractionPolicy {
    static let automaticallyLoadIconsKey = "automaticallyLoadIcons"
    static let defaultAutomaticallyLoadIcons = true

    static func action(
        for event: IconFetchInteractionEvent,
        automaticallyLoadIcons: Bool,
        hasRequestedIcons: Bool,
        requiresExplicitSearch: Bool = false
    ) -> IconFetchInteractionAction {
        if requiresExplicitSearch && event.isAutomatic { return .none }
        switch event {
        case .viewAppeared:
            return automaticallyLoadIcons && !hasRequestedIcons
                ? .loadAllowingCache
                : .none
        case .styleChanged:
            return automaticallyLoadIcons ? .loadAllowingCache : .none
        case .localIconChanged:
            return .none
        case .userRequestedLoad:
            return .loadAllowingCache
        case .userRequestedRefresh:
            return .refreshFromNetwork
        }
    }
}

enum IconRemoteRequestPolicy {
    static func normalizedAPIKey(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum IconApplicationSource {
    case local
    case remote
    case favorite
    case history
}

enum IconApplicationPolicy {
    static func shouldRecordHistory(source: IconApplicationSource) -> Bool {
        source != .history
    }
}

/// Keep the last successful cache until the helper has accepted the new icon.
enum IconApplicationTransaction {
    @discardableResult
    static func perform<Prepared>(
        prepare: () throws -> Prepared,
        apply: (Prepared) throws -> Void,
        commit: (Prepared) throws -> Void,
        discard: (Prepared) -> Void
    ) throws -> Prepared {
        let prepared = try prepare()
        do {
            try apply(prepared)
            try commit(prepared)
            return prepared
        } catch {
            discard(prepared)
            throw error
        }
    }
}

/// One cell per tile. The running light stays inside the lower inset, so
/// names, running state and accessibility labels never move the artwork.
struct DockStripMetrics {
    static let standard = DockStripMetrics(scale: 1)
    static let settings = DockStripMetrics(scale: 0.72)

    let scale: CGFloat
    var iconSize: CGFloat { (50 * scale).rounded() }
    var pitch: CGFloat { (54 * scale).rounded() }
    var height: CGFloat { (70 * scale).rounded() }
    var cornerRadius: CGFloat { (20 * scale).rounded() }
    var inset: CGFloat { (10 * scale).rounded() }

    /// The glass insets stay outside the scroller. A half-visible neighbour
    /// would otherwise peek through the rounded ends even at rest.
    func viewportWidth(count: Int, available: CGFloat) -> CGFloat {
        let room = max(0, available - 2 * inset)
        let slots = max(1, (room / pitch).rounded(.down))
        return min(room, min(slots, CGFloat(count)) * pitch)
    }
}

enum DockPreviewPolicy {
    // wallpaperBlur in 1.5.1 was a mask radius (28–40 pt), not a photo blur.
    static let imageBlurKey = "wallpaperImageBlur"
    static let imageBlurRange = 0.0...24.0
    static let fadeRange = 20.0...160.0
    static let followsSystemKey = "dockGlassFollowsSystem"
    static let tintKey = "dockGlassIntensity"
    static let defaultTint = 0.5
    static let tintRange = 0.0...1.0

    enum GlassStyle: Equatable {
        case regular
        case clear
        case tinted(Double)
    }

    static func glassStyle(followsSystem: Bool, hasWallpaper: Bool, reduceTransparency: Bool,
                           value: Double) -> GlassStyle {
        guard !reduceTransparency else { return .regular }
        // Keep macOS in charge of untinted glass. A strip of icons over a photo
        // can use clear glass, unlike a text control on the window background.
        if followsSystem { return hasWallpaper ? .clear : .regular }
        let tint = bounded(value, to: tintRange)
        return tint > 0 ? .tinted(tint) : .clear
    }

    // Only the unmodified system Calendar gets a live date in the preview.
    static func showsCalendarDate(path: String, hasCustomIcon: @autoclosure () -> Bool) -> Bool {
        path == "/System/Applications/Calendar.app" && !hasCustomIcon()
    }

    static func calendarLabel(for date: Date, calendar: Calendar = .autoupdatingCurrent,
                              locale: Locale = .autoupdatingCurrent) -> (weekday: String, day: String) {
        var format = Date.FormatStyle().weekday(.abbreviated).locale(locale)
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        let day = calendar.component(.day, from: date)
        return (date.formatted(format), day.formatted(.number.grouping(.never).locale(locale)))
    }

    static func bounded(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    static func shouldShow(mode: String, isDockFilter: Bool, isFolderFilter: Bool) -> Bool {
        !isFolderFilter && mode != "never" && (mode == "always" || isDockFilter)
    }
}

/// A successful process exit alone must not commit an icon the OS did not retain.
enum IconWriteVerification {
    struct Failure: LocalizedError {
        var errorDescription: String? {
            NSLocalizedString("macOS did not retain the requested icon change. This app may be protected or may manage its own icon.", comment: "Icon write verification failure")
        }
    }

    static func verify(removing: Bool, hasCustomIcon: Bool) throws {
        guard hasCustomIcon == !removing else { throw Failure() }
    }
}
