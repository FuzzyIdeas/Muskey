import Foundation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "DownloadSender")

/// Send downloads to Mac: on an iPhone or iPad that doesn't sync the library, the songs downloaded here are sent to the
/// Synced folder of the browsed Mac, so its playlists and the other devices get them too. The songs stay here as well.
/// A song is sent once, so one that is deleted or moved on the Mac later doesn't come back there.
@MainActor @Observable
final class DownloadSender {
    static let shared = DownloadSender()

    /// What was sent of a song: where the Mac has it, inside its Synced folder, and its content.
    struct Sent: Codable, Equatable {
        var path: String
        var hash: String
    }

    /// How many downloads wait for the Mac.
    private(set) var waiting = 0
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var again = false
    private static let sentKey = "macSentDownloads"

    /// By Mac id and `key(of:)`.
    @ObservationIgnored private var sent: [String: [String: Sent]] = {
        UserDefaults.standard.data(forKey: sentKey).flatMap { try? JSONDecoder().decode([String: [String: Sent]].self, from: $0) } ?? [:]
    }()

    /// The Mac that gets the downloads: the browsed one, with a Synced folder, while this device syncs with none.
    static func mac(of service: MacService?) -> MacInfo? {
        guard let service, service.syncMac == nil, let mac = service.current, service.syncFolderName(of: mac)?.isEmpty == false else { return nil }
        return mac
    }

    /// The page that a song was downloaded from, with the album or playlist that it belongs to: the copy of a song in
    /// a playlist is another file than the song. It stays the same when the song's tags and its place change.
    nonisolated static func key(of song: Song) -> String? {
        song.sourceLink.map { "\($0)\u{1F}\(song.albumSourceLink ?? "")" }
    }

    /// The downloads of this device that the Mac doesn't have and never got. A song on its own that the Mac has in an
    /// album or a playlist isn't sent a second time.
    nonisolated static func waiting(_ local: [Song], macSongs: [Song], sent: Set<String>) -> [Song] {
        let keys = Set(macSongs.compactMap(key))
        let links = Set(macSongs.compactMap(\.sourceLink))
        let new = local.filter { song in
            guard song.isLocal, !Library.inRecordings(song), let link = song.sourceLink, let key = key(of: song) else { return false }
            if sent.contains(key) || keys.contains(key) { return false }
            return song.albumSourceLink != nil || !links.contains(link)
        }
        return Library.withoutCopies(new, of: macSongs)
    }

    /// The song's place in the Synced folder, or a numbered name next to it when another song has that place.
    nonisolated static func place(_ path: String, taken: Set<String>) -> String {
        let ext = (path as NSString).pathExtension, stem = (path as NSString).deletingPathExtension
        var place = path, number = 2
        while taken.contains(SyncPlanner.fold(place)) {
            place = "\(stem) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
            number += 1
        }
        return place
    }

    /// Sends what waits a few seconds from now, once the names of a song that just downloaded are settled.
    func sendSoon(after seconds: Double = 5) {
        guard let model = AppModel.shared, model.settings.sendDownloads, Self.mac(of: model.mac) != nil else {
            if waiting != 0 { waiting = 0 }
            return
        }
        guard sending == nil else {
            again = true
            return
        }
        sending = Task {
            // A song that downloaded as the app left the screen is still sent, in the time that iOS gives.
            var time = UIBackgroundTaskIdentifier.invalid
            time = UIApplication.shared.beginBackgroundTask(withName: "Send downloads") {
                UIApplication.shared.endBackgroundTask(time)
                time = .invalid
            }
            defer { if time != .invalid { UIApplication.shared.endBackgroundTask(time) } }
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { await send() }
            sending = nil
            if again {
                again = false
                sendSoon()
            }
        }
    }

    /// The switch went off.
    func stop() {
        sending?.cancel()
        again = false
        waiting = 0
    }

    private func waitingSongs(_ library: Library, mac: MacInfo) -> [Song] {
        Self.waiting(library.localSongs, macSongs: library.macSongs.filter { $0.macID == mac.id }, sent: Set((sent[mac.id] ?? [:]).keys))
    }

    private func send() async {
        guard let model = AppModel.shared, let mac = Self.mac(of: model.mac) else { return }
        let songs = waitingSongs(model.library, mac: mac)
        waiting = songs.count
        guard !songs.isEmpty, let link = model.macLink, link.status(of: mac) == .connected else { return }
        do {
            let arrived = try await Self.send(songs, from: Library.folder, to: link.folderRequests(mac)) { key, copy in
                self.sent[mac.id, default: [:]][key] = copy
                UserDefaults.standard.set(try? JSONEncoder().encode(self.sent), forKey: Self.sentKey)
                self.waiting = max(0, self.waiting - 1)
                return model.settings.sendDownloads && link.status(of: mac) == .connected
            }
            log.info("sent \(arrived) downloads to the Mac")
            if arrived > 0 { await link.refreshSongs() }
        } catch {
            log.error("the Mac didn't list its Synced folder: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Sends the songs of `root` that the Mac's folder lacks and gives how many were sent. A file that the Mac has under
    /// any path, and one that was deleted there, count as sent. `done` hears each song that needs no more sending, and
    /// answers whether to go on. A song that fails is tried again the next time, and three failures in a row end the run.
    static func send(_ songs: [Song], from root: URL, to remote: SyncRemote, done: (String, Sent) -> Bool) async throws -> Int {
        let listing = try await remote.list()
        let there = Dictionary(listing.files.map { ($0.hash, $0.path) }, uniquingKeysWith: { first, _ in first })
        let deleted = Set(listing.tombstones.compactMap(\.hash))
        var taken = Set(listing.files.map { SyncPlanner.fold($0.path) })
        var arrived = 0, failures = 0
        for song in songs {
            guard !Task.isCancelled, failures < 3 else { break }
            guard let key = key(of: song), case let .local(path) = song.source else { continue }
            let file = root.appendingPathComponent(path)
            guard let hash = await Task.detached(priority: .utility, operation: { ContentHash.of(file) }).value else { continue }
            var place = there[hash] ?? path
            if there[hash] == nil, !deleted.contains(hash) {
                place = Self.place(path, taken: taken)
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                do {
                    try await remote.upload(place, from: file, modified: modified.timeIntervalSince1970, hash: hash, replaces: nil, born: nil)
                } catch {
                    log.error("a download wasn't sent: \(error.localizedDescription, privacy: .public)")
                    failures += 1
                    continue
                }
                failures = 0
                taken.insert(SyncPlanner.fold(place))
                arrived += 1
            }
            guard done(key, Sent(path: place, hash: hash)) else { break }
        }
        return arrived
    }

    /// Move to Playlist moved these songs to the Trash here, so the Mac's copies that came from this device go to its
    /// Trash too. The Mac keeps a copy that changed there since.
    func trashed(_ songs: [Song]) async {
        guard let model = AppModel.shared, model.settings.sendDownloads, let link = model.macLink, let mac = Self.mac(of: link) else { return }
        for song in songs {
            guard let key = Self.key(of: song), let copy = sent[mac.id]?[key] else { continue }
            do {
                try await link.folderRequests(mac).delete(copy.path, hash: copy.hash)
            } catch {
                log.error("the Mac kept its copy of a moved song: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
