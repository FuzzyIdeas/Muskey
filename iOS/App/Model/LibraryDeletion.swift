import Foundation

/// Settings' Delete on the Library on this iPhone row: the songs of the Muskey folder are deleted for good, together
/// with the folder's Trash, so their storage is free at once. Moving them to the Trash would free nothing. The
/// Recordings folder stays, because its recordings may exist nowhere else.
enum LibraryDeletion {
    struct Size: Equatable, Sendable {
        /// The songs of the library: the audio files outside Recordings and the Trash, without a sync's unfinished copies.
        var songs = 0
        /// The files outside Recordings and the Trash.
        var bytes: Int64 = 0
        /// The files in the Trash, which a delete frees too.
        var trash: Int64 = 0
        /// The audio files in Recordings, which stay.
        var recordings = 0
    }

    /// The folders of the Muskey folder that a delete keeps.
    static let kept: Set<String> = ["Recordings"]

    nonisolated static func measure(root: URL, trash: URL) -> Size {
        var size = Size()
        let fm = FileManager.default
        for item in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let keep = kept.contains(item.lastPathComponent)
            // The Trash of the Muskey folder is a hidden folder in it, and is measured below.
            if inside(item, trash) { continue }
            for file in files(in: item) {
                let audio = Library.audioExtensions.contains(file.url.pathExtension.lowercased())
                if keep {
                    if audio { size.recordings += 1 }
                } else {
                    if audio, !file.url.lastPathComponent.hasPrefix(".") { size.songs += 1 }
                    size.bytes += file.bytes
                }
            }
        }
        size.trash = files(in: trash).reduce(0) { $0 + $1.bytes }
        return size
    }

    /// Deletes everything in `root` but the kept folders, and everything in `trash`. Gives the bytes freed. An item
    /// that can't be deleted stays, and the next delete tries it again.
    @discardableResult
    nonisolated static func delete(root: URL, trash: URL) -> Int64 {
        let fm = FileManager.default
        var freed: Int64 = 0
        func remove(_ item: URL) {
            let bytes = files(in: item).reduce(0) { $0 + $1.bytes }
            do {
                try fm.removeItem(at: item)
                freed += bytes
            } catch {
                libraryLog.error("Delete library: \(item.lastPathComponent, privacy: .public) stayed: \(error.localizedDescription, privacy: .public)")
            }
        }
        for item in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where !kept.contains(item.lastPathComponent) {
            remove(item)
        }
        if !inside(trash, root) {
            for item in (try? fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)) ?? [] { remove(item) }
        }
        libraryLog.info("Delete library: \(freed) bytes freed")
        return freed
    }

    /// With mocks, `--seed-library` writes three empty songs and a recording into the Muskey folder, for the delete's
    /// UI test.
    static func seedForTests() {
        let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for path in ["Test Artist/Test Album/01 One.m4a", "Test Artist/Test Album/02 Two.m4a", "Single.mp3", "Recordings/Take 1.m4a"] {
            let url = root.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(count: 200_000).write(to: url)
        }
    }

    private nonisolated static func inside(_ url: URL, _ folder: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let parent = folder.resolvingSymlinksInPath().standardizedFileURL.path
        return path == parent || path.hasPrefix(parent + "/")
    }

    /// The files under `url`, or `url` itself when it is a file, with the storage that each one takes. Hidden files
    /// count, since a sync leaves its unfinished copies under hidden names.
    private nonisolated static func files(in url: URL) -> [(url: URL, bytes: Int64)] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        func entry(_ file: URL) -> (url: URL, bytes: Int64)? {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { return nil }
            return (file, Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0))
        }
        if let single = entry(url) { return [single] }
        guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return [] }
        return walk.compactMap { ($0 as? URL).flatMap(entry) }
    }
}
