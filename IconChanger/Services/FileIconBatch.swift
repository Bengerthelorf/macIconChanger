import AppKit

/// A one-time preview. Only the files in this snapshot can be changed.
struct FileIconBatch {
    struct Item: Identifiable {
        let url: URL
        let relativePath: String
        fileprivate let stamp: Stamp
        var id: URL { url }
    }

    /// ctime changes on icon writes, even if a later edit keeps the same filename and size.
    fileprivate struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    enum Failure: Error {
        case noLongerEligible, writeRejected, unverified
    }

    struct Result {
        // Entries still safe to try undoing. A write refusal can be retried.
        fileprivate(set) var changed: [URL: Item] = [:]
        fileprivate(set) var restored: Set<URL> = []
        fileprivate(set) var failures: [URL: Failure] = [:]
        fileprivate(set) var stopped = false

        var changedCount: Int {
            changed.count - failures.keys.lazy.filter { changed[$0] != nil }.count
        }
    }

    private let folder: URL
    let items: [Item]
    let skipped: Int

    /// A rescan may narrow the selection. Never silently add a new file or a
    /// replacement at the same path to a selection the user already reviewed.
    func selection(after previous: FileIconBatch?, selected: Set<URL>) -> Set<URL> {
        guard let previous else { return Set(items.map(\.url)) }
        let stamps = Dictionary(uniqueKeysWithValues: previous.items.lazy
            .filter { selected.contains($0.url) }.map { ($0.url, $0.stamp) })
        return Set(items.lazy.filter { stamps[$0.url] == $0.stamp }.map(\.url))
    }

    static func normalizedExtension(_ input: String) -> String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.first == "." { value.removeFirst() }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-+"))
        guard value.utf8.count <= 255,
              value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.unicodeScalars.allSatisfy(allowed.contains)
              }), !value.isEmpty else { return nil }
        return value
    }

    static func preview(in folder: URL, extension input: String, recursive: Bool) async throws -> Self {
        try scan(in: folder, input: input, recursive: recursive)
    }

    // Foundation can enumerate /var and /tmp using their /private paths.
    // Standardize both sides before computing the relative path. Resolving
    // links on the entry here would hide redirects from the snapshot check.
    static func previewPath(for entry: URL, rootComponents: [String]) -> (url: URL, relativePath: String)? {
        let url = entry.standardizedFileURL
        let parts = url.pathComponents
        guard parts.count > rootComponents.count, parts.starts(with: rootComponents) else { return nil }
        return (url, parts.dropFirst(rootComponents.count).joined(separator: "/"))
    }

    private static func scan(in folder: URL, input: String, recursive: Bool) throws -> Self {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        guard folder.isFileURL, let ext = normalizedExtension(input),
              let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink == false, values.isPackage == false else {
            throw CocoaError(.fileReadInvalidFileName)
        }

        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        guard !root.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        var skipped = 0
        var rootError: Error?
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey],
            options: options, errorHandler: { url, error in
                if url.standardizedFileURL.path == root.path { rootError = error; return false }
                skipped += 1
                return true
            }
        ) else { throw CocoaError(.fileReadNoPermission) }

        var items: [Item] = []
        let rootComponents = root.pathComponents
        let suffix = "." + ext
        for case let url as URL in entries {
            try Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink == false, values.isPackage == false,
                  url.pathExtension.lowercased() != "app" else {
                entries.skipDescendants()
                continue
            }
            guard values.isDirectory == false, url.lastPathComponent.lowercased().hasSuffix(suffix) else { continue }
            guard let path = previewPath(for: url, rootComponents: rootComponents),
                  let stamp = snapshot(path.url, expectingIcon: false) else { skipped += 1; continue }
            items.append(Item(url: path.url, relativePath: path.relativePath, stamp: stamp))
        }
        if let rootError { throw rootError }
        try Task.checkCancellation()
        items.sort { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        try Task.checkCancellation()
        return Self(folder: folder, items: items, skipped: skipped)
    }

    typealias Progress = @MainActor (Int, Int) -> Void

    func apply(_ image: NSImage, selection: Set<URL>, progress: Progress) async throws -> Result {
        guard image.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return try await change(items.filter { selection.contains($0.url) }, to: image, progress: progress)
    }

    func undo(_ applied: Result, progress: Progress) async throws -> Result {
        let pending = items.compactMap { applied.changed[$0.url] }
        return try await change(pending, to: nil, previous: applied, progress: progress)
    }

    private func change(
        _ targets: [Item], to image: NSImage?, previous: Result = Result(), progress: Progress
    ) async throws -> Result {
        try UIReviewMode.requireLiveApplication()
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        var result = previous
        result.stopped = false
        var lastUpdate = ContinuousClock.now
        for (index, item) in targets.enumerated() {
            if Task.isCancelled { result.stopped = true; break }
            let updated = autoreleasepool { () -> Swift.Result<Item, Failure> in
                // Never send file targets to the application helper or rescan at apply time.
                guard Self.snapshot(item.url, expectingIcon: image == nil) == item.stamp else {
                    return .failure(.noLongerEligible)
                }
                guard NSWorkspace.shared.setIcon(image, forFile: item.url.path, options: []) else {
                    return .failure(.writeRejected)
                }
                guard let after = Self.snapshot(item.url, expectingIcon: image != nil),
                      after.device == item.stamp.device, after.inode == item.stamp.inode else {
                    return .failure(.unverified)
                }
                return .success(Item(url: item.url, relativePath: item.relativePath, stamp: after))
            }
            switch updated {
            case .success(let updated):
                result.failures.removeValue(forKey: item.url)
                if image == nil {
                    result.changed.removeValue(forKey: item.url)
                    result.restored.insert(item.url)
                } else {
                    result.changed[item.url] = updated
                }
            case .failure(let reason):
                result.failures[item.url] = reason
                if reason != .writeRejected { result.changed.removeValue(forKey: item.url) }
            }
            let done = index + 1
            // Still check cancellation before each file, without re-rendering the
            // whole list for every write on fast disks.
            if done == 1 || done == targets.count || lastUpdate.duration(to: .now) >= .milliseconds(100) {
                await progress(done, targets.count)
                lastUpdate = .now
            }
        }
        return result
    }

    private static func snapshot(_ url: URL, expectingIcon: Bool) -> Stamp? {
        let path = url.path
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              url.resolvingSymlinksInPath().path == path,
              FileManager.default.isWritableFile(atPath: path),
              let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
                  .isAliasFileKey, .isHiddenKey, .isPackageKey, .ubiquitousItemDownloadingStatusKey
              ]), values.isAliasFile != true, values.isHidden != true, values.isPackage != true,
              values.ubiquitousItemDownloadingStatus != .notDownloaded else { return nil }

        var finder = [UInt8](repeating: 0, count: 32)
        let size = getxattr(path, "com.apple.FinderInfo", &finder, finder.count, 0, XATTR_NOFOLLOW)
        guard size == 32 || (size < 0 && errno == ENOATTR),
              (finder[8] & 0x04 != 0) == expectingIcon else { return nil }
        if !expectingIcon && !hasEmptyResourceFork(path) { return nil }
        return Stamp(info)
    }

    private static func hasEmptyResourceFork(_ path: String) -> Bool {
        // Removing a Finder icon may leave an empty resource map. Never overwrite a data-bearing fork.
        var bytes = [UInt8](repeating: 0, count: 286)
        let size = getxattr(path, "com.apple.ResourceFork", &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        if size < 0 { return errno == ENOATTR }
        if size == 0 { return true }
        let emptyHeader: [UInt8] = [0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 30]
        return size == bytes.count && bytes.starts(with: emptyHeader)
            && bytes[256...].starts(with: emptyHeader) && bytes.suffix(2) == [255, 255]
    }
}
