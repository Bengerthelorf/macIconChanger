import Foundation

enum AppDiscoveryPolicy {
    /// Setup can finish just after the launch scan. Reuse that list when
    /// presenting the window, without throttling an explicit refresh.
    static func shouldRefreshOnAppearance(
        inProgress: Bool, lastFinished: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard !inProgress else { return false }
        guard let lastFinished else { return true }
        return lastFinished.duration(to: now) >= .seconds(1)
    }

    struct Application {
        let url: URL
        let names: [String]
        let comparisonPath: String
    }

    static func comparisonPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func uniqueByPath<Item>(_ items: [Item], path: (Item) -> String) -> [Item] {
        var seen = Set<String>()
        return items.filter { seen.insert(path($0)).inserted }
    }

    /// Runs outside the main actor. A folder is not an application bundle,
    /// even when it happens to contain a Contents directory.
    static func bundledIcons(in url: URL) async -> [URL] {
        guard url.pathExtension.lowercased() == "app", !Task.isCancelled else { return [] }
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: resources.path)) ?? []
        let icons = files.filter { $0.lowercased().hasSuffix(".icns") }
        guard !icons.isEmpty, !Task.isCancelled else { return [] }
        let info = try? NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"), error: ())
        var primary = (info?["CFBundleIconFile"] as? String)?.lowercased() ?? ""
        if !primary.hasSuffix(".icns") { primary += ".icns" }
        return icons.sorted { a, b in
            let first = a.lowercased() == primary, second = b.lowercased() == primary
            if first != second { return first }
            return a.localizedStandardCompare(b) == .orderedAscending
        }.map { resources.appendingPathComponent($0, isDirectory: false) }
    }

    static func application(at url: URL) -> Application? {
        // Keep the same .app suffix accepted by the icon-writing helper.
        guard url.isFileURL, url.pathExtension == "app",
              !url.pathComponents.dropLast().contains(where: {
                  $0.hasPrefix(".") || $0.lowercased().hasSuffix(".app")
              }),
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey]),
              values.isDirectory == true, values.isSymbolicLink == false, values.isHidden != true,
              let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier, !bundleID.isEmpty else {
            return nil
        }

        let names = [
            url.lastPathComponent,
            url.deletingPathExtension().lastPathComponent,
            bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String,
            bundle.localizedInfoDictionary?["CFBundleName"] as? String,
            bundle.infoDictionary?["CFBundleDisplayName"] as? String,
            bundle.infoDictionary?["CFBundleName"] as? String,
            bundleID,
        ].compactMap { $0 }
        return Application(url: url, names: names, comparisonPath: comparisonPath(for: url))
    }

    static func scan(roots: [URL], onError: @escaping (URL, Error) -> Void) -> [Application] {
        let fileManager = FileManager.default
        var apps: [Application] = []
        let roots = uniqueByPath(roots, path: comparisonPath)

        for root in roots {
            guard !Task.isCancelled else { return [] }
            guard let entries = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, error in
                    onError(url, error)
                    return true
                }
            ) else { continue }

            for case let url as URL in entries {
                guard !Task.isCancelled else { return [] }
                if entries.level >= 5 { entries.skipDescendants() }
                guard url.pathExtension == "app" else { continue }
                entries.skipDescendants()
                if let app = application(at: url) { apps.append(app) }
            }
        }
        return uniqueByPath(apps, path: \.comparisonPath)
    }
}

/// Normalize once per app-list or alias update, rather than once per keystroke.
/// A term cannot span fields because the query is split on whitespace.
struct AppSidebarSearchEntry {
    let names: String
    let path: String

    init(names: [String], alias: String?, path: String) {
        let fields = alias.map { names + [$0] } ?? names
        self.names = Self.fold(AppDiscoveryPolicy.uniqueByPath(fields, path: { $0 }).joined(separator: "\n"))
        self.path = Self.fold(path)
    }

    static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }
}

struct AppSidebarQuery {
    private let terms: [String]
    private let includesPath: Bool

    init(_ query: String) {
        let folded = AppSidebarSearchEntry.fold(query)
        terms = folded.split(whereSeparator: \.isWhitespace).map(String.init)
        includesPath = folded.contains("/")
    }

    var isEmpty: Bool { terms.isEmpty }

    func matches(_ entry: AppSidebarSearchEntry) -> Bool {
        return terms.allSatisfy { term in
            entry.names.contains(term) || (includesPath && entry.path.contains(term))
        }
    }
}
