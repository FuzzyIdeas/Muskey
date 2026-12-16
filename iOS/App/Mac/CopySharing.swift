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
/// stops after the file that it is on when the app leaves the front or a sync starts. No share starts while a sync runs.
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

    /// Asked before each copy: set when the app leaves the front or a sync starts.
    final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var sharing = false

        /// False once the share is stopped. Otherwise the share goes on with its next copy, and may be replacing files
        /// from then on.
        func next() -> Bool {
            lock.withLock {
                if stopped { return false }
                sharing = true
                return true
            }
        }

        /// Stops the share before its next copy, and tells whether it may be replacing a file now.
        @discardableResult
        func stop() -> Bool {
            lock.withLock {
                stopped = true
                return sharing
            }
        }
    }

    @MainActor private static var running: Task<Void, Never>?
    @MainActor private static var flag: StopFlag?
    @MainActor private static var watching = false
    @MainActor private static var syncs = 0

    /// The listing of the last share, whose hashes the next share reuses for the files that stayed the same, as a sync
    /// reuses its own. Without it, a folder that never syncs would be read whole after each launch.
    private static var listingURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "CopySharing.json")
    }

    private static func byPath(_ files: [SyncEntry]) -> [String: SyncEntry] {
        Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Shares the copies of the iPhone's Muskey folder `root` in the background, unless a share or a sync runs already
    /// or the app isn't in front. The folder is listed with the hashes of the last share and the last sync, so only new
    /// or changed files are read.
    @MainActor static func start(root: URL) {
        guard running == nil, syncs == 0, UIApplication.shared.applicationState == .active else { return }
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
            var known = (try? JSONDecoder().decode([String: SyncEntry].self, from: Data(contentsOf: listingURL))) ?? [:]
            known.merge(SyncState.load().lastLocal) { _, synced in synced }
            let files = LocalFolder.scan(root, known: known)?.files ?? []
            let result = share(files, in: root, stop: { !stop.next() })
            // A copy that shares its pages now is a new file with the same bytes, which is read again, unlike the rest.
            let listed = result.files > 0 ? LocalFolder.scan(root, known: byPath(files))?.files ?? files : files
            try? JSONEncoder().encode(byPath(listed)).write(to: listingURL, options: .atomic)
            if result.files > 0 {
                log.info("sync: \(result.files) copies share \(result.bytes) bytes with another copy now, in \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public) s")
            }
            await MainActor.run {
                running = nil
                flag = nil
            }
        }
    }

    /// A sync starts: no share starts until it ends, and the share that runs stops after the file that it is on. The
    /// sync waits for that file, since it must not list or replace a file that a share is replacing. A share that is
    /// still listing the folder replaces nothing from then on, so the sync doesn't wait for the listing.
    @MainActor static func syncStarted() async {
        syncs += 1
        if flag?.stop() == true { await running?.value }
    }

    /// A sync ended, and a share starts once no other sync runs, for the songs that the sync brought.
    @MainActor static func syncEnded(root: URL) {
        syncs = max(syncs - 1, 0)
        start(root: root)
    }
}
