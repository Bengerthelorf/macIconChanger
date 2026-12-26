import AppKit

enum AppPaths {
    static let bundleID = "local.icon-storage-tests"
    static let applicationSupportRoot = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let iconCacheDirectory = applicationSupportRoot.appendingPathComponent("Cache")
    static let iconHistoryDirectory = applicationSupportRoot.appendingPathComponent("History")
    static let iconFavoritesDirectory = applicationSupportRoot.appendingPathComponent("Favorites")
}

@main
enum IconStorageTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        for directory in [AppPaths.iconCacheDirectory, AppPaths.iconHistoryDirectory, AppPaths.iconFavoritesDirectory] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let app = AppItem(url: AppPaths.applicationSupportRoot.appendingPathComponent("示例 100%.app"), name: "Test")
        let path = app.url.path
        let manager = IconManager()
        let cache = IconCacheManager.shared
        let history = IconHistoryManager.shared
        let favorites = IconFavoriteManager.shared
        let artwork = NSImage(contentsOfFile: "Github/icon.png")!
        try manager.setImage(artwork, app: app)
        let prepared = cache.getCachedIconURL(for: path)!
        precondition(manager.receivedURL == prepared, "helper must receive the prepared PNG directly")
        let record = history.getHistory(for: path).first!
        let copy = history.getIconURL(for: record)
        let originalBytes = try Data(contentsOf: prepared)
        let historyBytes = try Data(contentsOf: copy)
        precondition(copy != prepared && historyBytes == originalBytes)

        manager.reject = true
        do {
            try manager.setImage(artwork, app: app)
            preconditionFailure("failed writes must propagate")
        } catch Injected.rejected {}
        precondition(!fm.fileExists(atPath: manager.receivedURL!.path))
        precondition(cache.getCachedIconURL(for: path) == prepared && history.getTotalCount() == 1)
        cache.removeCachedIcon(for: path)
        let preserved = try Data(contentsOf: copy)
        precondition(preserved == originalBytes, "clearing the cache must leave history usable")
        manager.reject = false
        try manager.setImage(NSImage(contentsOf: copy)!, app: app, source: .history)
        precondition(history.getTotalCount() == 1, "replaying history cannot duplicate entries")
        let saved = await favorites.addFavorite(image: artwork, sourceName: "Local", appPath: path)
        precondition(saved && favorites.getFavoritesCount() == 1)
        let moved = AppPaths.applicationSupportRoot.appendingPathComponent("Moved")
        try fm.moveItem(at: AppPaths.iconFavoritesDirectory, to: moved)
        let failed = await favorites.addFavorite(image: artwork, sourceName: "Local", appPath: path)
        precondition(!failed && favorites.getFavoritesCount() == 1, "never publish failed favorite writes")
        print("PASS: one prepared PNG, independent history, failed helper rollback and favorite write errors")
    }
}
