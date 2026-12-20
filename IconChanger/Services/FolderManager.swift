//
//  FolderManager.swift
//  IconChanger
//

import Foundation
import AppKit

@MainActor final class FolderManager: ObservableObject {
    static let shared = FolderManager()

    private let defaults: UserDefaults
    private let bookmarkKey = "com.iconchanger.folderBookmarks"
    private var scopes: [String: FolderScope] = [:]
    @Published private(set) var folders: [AppItem] = []
    @Published var addError: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadFolders()
    }

    private var bookmarks: [String: Data] {
        get { defaults.dictionary(forKey: bookmarkKey) as? [String: Data] ?? [:] }
        set { defaults.set(newValue, forKey: bookmarkKey) }
    }

    // A non-sandboxed app may already have access without a security scope.
    // Balance only successful starts, including when a selection is rejected.
    private final class FolderScope {
        let url: URL

        init?(_ url: URL) {
            guard url.isFileURL, url.startAccessingSecurityScopedResource() else { return nil }
            self.url = url
        }

        deinit { url.stopAccessingSecurityScopedResource() }
    }

    private static func isValidFolder(_ url: URL) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() != "app",
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return false }
        return FileManager.default.isReadableFile(atPath: url.path)
    }

    private static func bookmark(for url: URL) -> Data? {
        (try? url.bookmarkData(options: .withSecurityScope)) ?? (try? url.bookmarkData())
    }

    private func loadFolders() {
        let stored = bookmarks
        var updated: [String: Data] = [:]
        var unavailable: [String: Data] = [:]
        var resolved: [AppItem] = []
        var seen = Set<String>()

        let options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        for (oldPath, data) in stored {
            var stale = false
            let url: URL
            do {
                let scopedURL = try? URL(resolvingBookmarkData: data, options: options.union(.withSecurityScope),
                                         relativeTo: nil, bookmarkDataIsStale: &stale)
                url = try scopedURL ?? URL(resolvingBookmarkData: data, options: options,
                                           relativeTo: nil, bookmarkDataIsStale: &stale)
            } catch CocoaError.fileReadCorruptFile {
                continue
            } catch {
                // A volume may be offline. Retain the bookmark without showing a dead row.
                unavailable[oldPath] = data
                continue
            }
            let scope = FolderScope(url)
            guard Self.isValidFolder(url) else {
                if !FileManager.default.isReadableFile(atPath: url.path) { unavailable[oldPath] = data }
                continue
            }
            guard seen.insert(url.resolvingSymlinksInPath().path).inserted else { continue }

            let item = AppItem(name: url.lastPathComponent, url: url, originalAppInfo: nil)
            resolved.append(item)
            scopes[item.id] = scope
            // A bookmark can follow a renamed folder. Removal always uses the resolved ID.
            updated[item.id] = stale ? (Self.bookmark(for: url) ?? data) : data
        }

        folders = resolved.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        updated.merge(unavailable) { current, _ in current }
        if updated != stored { bookmarks = updated }
    }

    func addFolder(url: URL) -> Bool {
        let originalCount = folders.count
        _ = addFolders([url])
        return folders.count > originalCount
    }

    /// Prefer the first newly added folder, even when an existing one was picked first.
    func addFolders(_ urls: [URL]) -> AppItem? {
        var updated = bookmarks
        var added: [AppItem] = []
        var existing: AppItem?
        var failures: [String] = []
        var known = Dictionary(folders.map { ($0.url.resolvingSymlinksInPath().path, $0) },
                               uniquingKeysWith: { first, _ in first })

        for url in urls {
            let scope = FolderScope(url)
            guard Self.isValidFolder(url) else {
                failures.append(url.path)
                continue
            }
            let key = url.resolvingSymlinksInPath().path
            if let item = known[key] {
                if existing == nil { existing = item }
                continue
            }
            guard let data = Self.bookmark(for: url) else {
                failures.append(url.path)
                continue
            }

            let item = AppItem(name: url.lastPathComponent, url: url, originalAppInfo: nil)
            updated[item.id] = data
            scopes[item.id] = scope
            known[key] = item
            added.append(item)
        }

        if !added.isEmpty {
            bookmarks = updated
            folders = (folders + added).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        addError = failures.isEmpty ? nil : (
            NSLocalizedString("Could not add the following folders. Make sure you can access them and try again.",
                              comment: "Folder picker error followed by unavailable paths")
            + "\n" + failures.joined(separator: "\n")
        )
        return added.first ?? existing
    }

    func removeFolder(at path: String) {
        folders.removeAll { $0.id == path }
        scopes.removeValue(forKey: path)
        bookmarks.removeValue(forKey: path)
    }

    func addFolderViaPanel(completion: @escaping (AppItem?) -> Void = { _ in }) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = NSLocalizedString("Select folders to customize their icons", comment: "Folder picker message")
        panel.begin { [weak self] response in
            completion(response == .OK ? self?.addFolders(panel.urls) : nil)
        }
    }
}
