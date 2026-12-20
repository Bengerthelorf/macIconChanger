import Foundation

// The production model also holds optional Launchpad metadata, unused for folders.
struct AppItem {
    let name: String
    let url: URL
    let originalAppInfo: String?
    var id: String { url.path }
}

@main
enum FolderManagerTests {
    @MainActor static func main() throws {
        let suite = "IconChanger.FolderTests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: root)
            defaults.removePersistentDomain(forName: suite)
        }

        let first = root.appendingPathComponent("Projects.v2")
        let second = root.appendingPathComponent("Other folder")
        let moved = root.appendingPathComponent("Renamed")
        let app = root.appendingPathComponent("Bundle.APP")
        let file = root.appendingPathComponent("image.png")
        let link = root.appendingPathComponent("Link")
        let missing = root.appendingPathComponent("Missing")
        for directory in [first, second, app] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        try Data().write(to: file)
        try fileManager.createSymbolicLink(at: link, withDestinationURL: first)

        let manager = FolderManager(defaults: defaults)
        precondition(manager.addFolders([file, app, link, missing]) == nil)
        precondition(manager.folders.isEmpty && manager.addError?.contains(link.path) == true)
        precondition(manager.addFolder(url: first) && manager.addError == nil)
        precondition(!manager.addFolder(url: first) && manager.addError == nil)
        let selection = manager.addFolders([first, second, second, file])
        precondition(selection?.name == second.lastPathComponent && manager.folders.count == 2)
        precondition(manager.addError?.contains(file.path) == true)
        precondition(manager.addFolders([first])?.name == first.lastPathComponent && manager.addError == nil)

        try fileManager.moveItem(at: first, to: moved)
        let restored = FolderManager(defaults: defaults)
        precondition(restored.folders.count == 2)
        let renamed = restored.folders.first { $0.name == moved.lastPathComponent }!
        precondition(!restored.addFolder(url: moved))
        restored.removeFolder(at: renamed.id)
        let reloaded = FolderManager(defaults: defaults)
        precondition(reloaded.folders.map(\.name) == [second.lastPathComponent])

        let bookmarkKey = "com.iconchanger.folderBookmarks"
        let plainBookmark = try second.bookmarkData()
        defaults.set([second.path: plainBookmark, "oldPath": plainBookmark,
                      "file": try file.bookmarkData(), "bad": Data([1, 2, 3])], forKey: bookmarkKey)
        let plain = FolderManager(defaults: defaults)
        precondition(plain.folders.map(\.name) == [second.lastPathComponent])
        precondition(defaults.dictionary(forKey: bookmarkKey)?.count == 1)
        print("PASS: folder validation, multi-selection, duplicate handling, moved and ordinary bookmarks")
    }
}
