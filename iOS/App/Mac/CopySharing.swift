import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "FolderSync")

/// Songs that the iPhone's Muskey folder holds more than once take the space of one file once their copies share
/// their blocks: copies with the same content hash, and copies of one song with tags of their own, which have the same
/// prefix identity (the bytes before an index that comes last). Each copy is replaced by a clone of another copy with
/// its own bytes written over it page by page (`FileClone.share`), so it reads exactly as before, keeps its name and
/// dates, and shares every page that the two have in common. No song is ever removed or renamed.
///
/// It runs after each folder sync and once after launch, off the main thread and only while the app is in front, and it
/// stops after the file that it is on when the app leaves the front or a sync starts.
enum CopySharing {
    struct Result: Equatable, Sendable {
        /// Copies that share their pages with another copy now.
        var files = 0
        /// The bytes that those copies share, which the folder no longer stores twice.
        var bytes: Int64 = 0
    }

    /// The groups of copies among `files`: files with the same content hash or the same prefix identity, joined when a
    /// file has both with different files. Each group is sorted by path, and the first file is the one that the others
    /// share with.
    static func groups(_ files: [SyncEntry]) -> [[SyncEntry]] {
        var parent = Array(files.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i {
                parent[i] = parent[parent[i]]
                i = parent[i]
            }
            return i
        }
        var first: [String: Int] = [:]
        for (i, file) in files.enumerated() {
            var keys = ["hash \(file.hash)"]
            if let prefix = file.prefix, prefix > 0, let hash = file.prefixHash { keys.append("prefix \(prefix) \(hash)") }
            for key in keys {
                if let j = first[key] { parent[root(i)] = root(j) } else { first[key] = i }
            }
        }
        return Dictionary(grouping: files.indices, by: root).values.filter { $0.count > 1 }
            .map { $0.map { files[$0] }.sorted { $0.path < $1.path } }
            .sorted { $0[0].path < $1[0].path }
    }

    /// Makes every copy of each group of `files`, the files of the folder `root` with their hashes, share its pages with
    /// the group's first file. A copy that shares them already, or that has too little in common with the first file, is
    /// left as it is. `stop` is asked before each copy.
    static func share(_ files: [SyncEntry], in root: URL, stop: () -> Bool = { false }) -> Result {
        var result = Result()
        for group in groups(files) {
            guard let base = LocalFolder.resolve(group[0].path, in: root) else { continue }
            for copy in group.dropFirst() {
                if stop() { return result }
                guard let url = LocalFolder.resolve(copy.path, in: root) else { continue }
                do {
                    guard try FileClone.share(url, with: base) else { continue }
                } catch {
                    log.error("sync: a copy couldn't share its pages: \(error.localizedDescription, privacy: .public)")
                    continue
                }
                result.files += 1
                // The same content shares the whole file, and another version of the song shares its start.
                result.bytes += copy.hash == group[0].hash ? copy.size : (copy.prefix ?? 0)
            }
        }
        return result
    }

    // MARK: In the app

    /// Asked between files: set when the app leaves the front or a sync starts.
    final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var stopped: Bool { lock.withLock { value } }
        func stop() { lock.withLock { value = true } }
    }

    @MainActor private static var running: Task<Void, Never>?
    @MainActor private static var flag: StopFlag?
    @MainActor private static var watching = false

    /// Shares the copies of the iPhone's Muskey folder `root` in the background, unless a share runs already or the app
    /// isn't in front. The folder is listed with the hashes of the last sync, so only new or changed files are read.
    @MainActor static func start(root: URL) {
        guard running == nil, UIApplication.shared.applicationState == .active else { return }
        if !watching {
            watching = true
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { CopySharing.flag?.stop() }
            }
        }
        let stop = StopFlag()
        flag = stop
        running = Task.detached(priority: .background) {
            let started = Date()
            let files = LocalFolder.scan(root, known: SyncState.load().lastLocal)?.files ?? []
            let result = share(files, in: root, stop: { stop.stopped })
            if result.files > 0 {
                log.info("sync: \(result.files) copies share \(result.bytes) bytes with another copy now, in \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public) s")
            }
            await MainActor.run {
                running = nil
                flag = nil
            }
        }
    }

    /// Stops the share that runs after the file that it is on, and waits for it, since a sync must not replace a file
    /// that a share is replacing.
    @MainActor static func stop() async {
        flag?.stop()
        await running?.value
    }
}
