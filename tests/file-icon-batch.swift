import AppKit

@main
struct FileIconBatchTests {
    static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("Selected", isDirectory: true)
        let payload = Data("File contents must survive".utf8)
        func makeFile(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try payload.write(to: url)
            return url
        }
        func custom(_ url: URL) -> Bool {
            var info = [UInt8](repeating: 0, count: 32)
            return getxattr(url.path, "com.apple.FinderInfo", &info, 32, 0, XATTR_NOFOLLOW) == 32 && info[8] & 4 != 0
        }

        for bad in ["", ".", "..pdf", "/", "*.pdf", "../pdf", "pdf png", "a..b", "a."] {
            precondition(FileIconBatch.normalizedExtension(bad) == nil)
        }
        precondition(FileIconBatch.normalizedExtension(" .TAR.GZ ") == "tar.gz")
        // Exercise the system alias even when the test fixture lives on an external disk.
        let varRoot = URL(fileURLWithPath: "/var", isDirectory: true).standardizedFileURL
        let privateEntry = URL(fileURLWithPath: "/private/var/folders", isDirectory: true)
        let pathInVar = FileIconBatch.previewPath(for: privateEntry, rootComponents: varRoot.pathComponents)
        precondition(pathInVar?.url.path == privateEntry.resolvingSymlinksInPath().path)
        precondition(pathInVar?.relativePath == "folders", "the system alias must not add another directory")
        let sibling = root.appendingPathComponent("Selected-other/outside.pdf")
        precondition(FileIconBatch.previewPath(for: sibling, rootComponents: folder.pathComponents) == nil)
        precondition(FileIconBatch.previewPath(for: folder, rootComponents: folder.pathComponents) == nil)
        let first = try makeFile("Report 100% 中文.PDF")
        let second = try makeFile("nested/second.pdf")
        let excluded = try makeFile("excluded.pdf")
        let original = try makeFile("original.pdf")
        let fork = try makeFile("data.pdf")
        let archive = try makeFile("backup.TAR.GZ")
        let diskImage = try makeFile("Installer.DMG")
        let link = try makeFile("hardlink.pdf")
        try fm.linkItem(at: link, to: root.appendingPathComponent("outside"))
        let untouched = try ["no.pdfx", "not.pdf.txt", ".hidden.pdf", ".private/file.pdf", "Example.app/Contents/test.pdf"].map(makeFile)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link.pdf"), withDestinationURL: first)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("sub"), withDestinationURL: root)
        let image = NSImage(contentsOfFile: "Github/icon.png")!
        precondition(NSWorkspace.shared.setIcon(image, forFile: original.path, options: []))
        precondition(payload.withUnsafeBytes { setxattr(fork.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, 0) } == 0)
        let single = try await FileIconBatch.preview(in: folder, extension: ".pdf", recursive: false)
        precondition(Set(single.items.map(\.url)) == [first, excluded],
                     "unexpected preview: \(single.items.map(\.relativePath)), skipped: \(single.skipped)")
        let compressed = try await FileIconBatch.preview(in: folder, extension: "tar.gz", recursive: true)
        precondition(compressed.items.map(\.url) == [archive])
        let images = try await FileIconBatch.preview(in: folder, extension: ".dmg", recursive: false)
        precondition(images.items.map(\.url) == [diskImage])
        let customized = try await images.apply(image, selection: [diskImage]) { _, _ in }
        precondition(custom(diskImage) && customized.failures.isEmpty)
        let reverted = try await images.undo(customized) { _, _ in }
        precondition(!custom(diskImage) && reverted.failures.isEmpty)
        let batch = try await FileIconBatch.preview(in: folder, extension: "PDF", recursive: true)
        precondition(Set(batch.items.map(\.url)) == [first, second, excluded])
        precondition(batch.items.contains { $0.relativePath == "nested/second.pdf" })
        let late = try makeFile("late.pdf")
        let refreshed = try await FileIconBatch.preview(in: folder, extension: ".PDF", recursive: true)
        precondition(refreshed.selection(after: nil, selected: []) == [first, second, excluded, late])
        precondition(refreshed.selection(after: batch, selected: [first]) == [first],
                     "new and previously deselected files cannot become selected by a rescan")
        precondition(refreshed.selection(after: batch, selected: []).isEmpty)
        var updates = [Int]()
        let applied = try await batch.apply(image, selection: [first, second, original, late, link]) { done, total in
            precondition(total == 2)
            updates.append(done)
        }
        precondition(updates == [1, 2])
        precondition(applied.changedCount == 2 && applied.failures.isEmpty)
        precondition(custom(first) && custom(second))
        precondition(!custom(late) && !custom(excluded) && !custom(link) && custom(original))
        precondition(untouched.allSatisfy { !custom($0) })
        let undone = try await batch.undo(applied) { _, _ in }
        precondition(undone.restored.count == 2 && undone.changed.isEmpty && !custom(first) && !custom(second))
        for url in [first, second, original, excluded, late, fork, diskImage] {
            let after = try Data(contentsOf: url)
            precondition(after == payload)
        }
        var forkBytes = Data(count: payload.count)
        let length = forkBytes.withUnsafeMutableBytes {
            getxattr(fork.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        precondition(length == payload.count && forkBytes == payload)
        let reapplied = try await FileIconBatch.preview(in: folder, extension: "pdf", recursive: false)
        precondition(reapplied.items.contains { $0.url == first })
        try payload.write(to: late, options: .atomic)
        let replaced = try await FileIconBatch.preview(in: folder, extension: "pdf", recursive: false)
        precondition(replaced.selection(after: reapplied, selected: [late, first]) == [first],
                     "a new file at the same path needs explicit review")
        let changed = try await reapplied.apply(image, selection: [first, late]) { _, _ in }
        precondition(changed.changed.count == 1 && changed.failures == [late: .noLongerEligible] && !custom(late))
        precondition(NSWorkspace.shared.setIcon(NSImage(named: NSImage.folderName)!, forFile: first.path, options: []))
        let refused = try await reapplied.undo(changed) { _, _ in }
        precondition(refused.failures == [first: .noLongerEligible, late: .noLongerEligible] && custom(first))
        precondition(refused.changedCount == 0 && refused.changed.isEmpty, "no retry or double count after a later edit")
        let current = try await FileIconBatch.preview(in: folder, extension: "pdf", recursive: true)
        let task = Task {
            try await current.apply(image, selection: [late, second, excluded]) { index, _ in
                if index == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let partial = try await task.value
        precondition(partial.stopped && partial.changed.count == 1)
        let recovered = try await current.undo(partial) { _, _ in }
        precondition(!recovered.stopped && recovered.restored.count == 1 && recovered.failures.isEmpty)
        precondition(!custom(late) && !custom(excluded) && !custom(second))
        let path = folder.appendingPathComponent("nested", isDirectory: true)
        let preview = try await FileIconBatch.preview(in: folder, extension: "pdf", recursive: true)
        let outside = root.appendingPathComponent("moved", isDirectory: true)
        try fm.moveItem(at: path, to: outside)
        try fm.createSymbolicLink(at: path, withDestinationURL: outside)
        let redirected = try await preview.apply(image, selection: [second]) { _, _ in }
        precondition(redirected.failures == [second: .noLongerEligible] && !custom(outside.appendingPathComponent("second.pdf")))
        do {
            _ = try await FileIconBatch.preview(in: path, extension: "pdf", recursive: true)
            preconditionFailure("a symlink must not be accepted as the selected folder")
        } catch is CocoaError { }
        print("PASS: interrupted changes remain undoable and redirected folders are refused")
        print("PASS: batch rescans preserve exclusions, require review of replacements and report unique outcomes")
        print("PASS: file icon preview respects scope, extensions, packages, links, forks and existing icons")
        print("PASS: file icon changes preserve contents and safely undo without touching later edits")
    }
}
