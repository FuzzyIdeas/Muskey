import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Analyze")

/// How the songs of the library sound (`SongSound`), from wherever each measure is: the tags of the iPhone's own files,
/// the Macs that hold the other songs, and a list kept here for the songs whose files don't carry them. The songs next
/// to each other (`library`) are what the presets and the smart shuffle compare.
@MainActor @Observable
final class SongSounds {
    /// The measured songs, by the ids of the library's songs. Nil before the first song is measured.
    private(set) var library: SoundLibrary?
    /// How many songs the presets can pick from (`measured`), and how many it would be after Analyze library: a song that is
    /// too short, silent or a stream is never measured, so it counts in neither.
    private(set) var measured = 0
    private(set) var total = 0

    /// Enough songs are measured for a preset to pick from.
    var ready: Bool { (library?.count ?? 0) >= PresetMixer.fewest }

    @ObservationIgnored weak var model: AppModel?

    /// The measures of a Mac's songs, by their paths there. An empty one says that the Mac couldn't measure the song.
    struct MacSounds: Codable, Sendable {
        var version = ""
        var songs: [String: String] = [:]
    }

    @ObservationIgnored private var macs: [String: MacSounds] = [:]
    /// Measures that no file carries, by the song's id and size. An empty one says that the song can't be measured.
    @ObservationIgnored private var kept: [String: String] = [:]
    @ObservationIgnored private var building: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var built: Int?

    private let folder: URL

    /// Mock launches and tests keep theirs in a folder of their own.
    init(folder: URL? = nil) {
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "Sounds")
        kept = read("kept.json") ?? [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: self.folder.path)) ?? [] where name.hasPrefix("mac-") {
            guard let sounds: MacSounds = read(name) else { continue }
            macs[String(name.dropFirst(4).dropLast(5))] = sounds
        }
    }

    private func read<T: Decodable>(_ name: String) -> T? {
        (try? Data(contentsOf: folder.appending(path: name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write(_ value: some Encodable, as name: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: folder.appending(path: name), options: .atomic)
    }

    // MARK: Songs

    /// The measure of a song, or nil when it has none.
    func sound(of song: Song) -> String? {
        let found = measure(of: song)
        return found?.isEmpty == true ? nil : found
    }

    /// A listen found that the song is too short or silent, so it isn't listened to again.
    func failed(_ song: Song) -> Bool { measure(of: song)?.isEmpty == true }

    private func measure(of song: Song) -> String? {
        guard let library = model?.library else { return nil }
        switch song.source {
        case let .local(path):
            if let own = library.fileSound(path) { return own }
            // The Mac's copy of a synced song was measured, and the next sync brings its tags.
            for (mac, root) in library.syncedRoots?() ?? [:] {
                if let found = macs[MacCache.slug(mac)]?.songs["\(root)/\(path)"] { return found }
            }
            return kept[Self.key(song)]
        case let .mac(mac, path):
            return macs[MacCache.slug(mac)]?.songs[path] ?? kept[Self.key(song)]
        case .macStream:
            return nil
        }
    }

    private static func key(_ song: Song) -> String { "\(song.id)|\(song.size)" }

    /// Keeps a measure here, or that the song can't be measured for an empty one.
    func keep(_ sound: String, for song: Song) {
        kept[Self.key(song)] = sound
        saveSoon()
        refreshSoon()
    }

    /// A song got a new id or size with an edit of its tags.
    func rekey(from old: Song, to new: Song) {
        guard Self.key(old) != Self.key(new), let sound = kept.removeValue(forKey: Self.key(old)) else { return }
        kept[Self.key(new)] = sound
        saveSoon()
    }

    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            self?.save()
        }
    }

    func save() {
        saving?.cancel()
        saving = nil
        // The files carry most of them by now.
        for song in model?.library.localSongs ?? [] {
            if case let .local(path) = song.source, model?.library.fileSound(path) != nil { kept[Self.key(song)] = nil }
        }
        write(kept, as: "kept.json")
    }

    // MARK: Macs

    func version(of mac: String) -> String? { macs[MacCache.slug(mac)]?.version }

    /// The answer of a Mac about its songs, by their paths there.
    func take(_ sounds: MacSounds, from mac: String) {
        macs[MacCache.slug(mac)] = sounds
        write(sounds, as: "mac-\(MacCache.slug(mac)).json")
        refreshSoon()
    }

    // MARK: The library

    /// Compares the songs again, once several changes in a row are over.
    func refreshSoon() {
        guard building == nil else { return }
        building = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            await self?.refresh()
            self?.building = nil
        }
    }

    func refresh() async {
        guard let model else { return }
        // Each song once, as the albums list them: hidden songs and the Mac's copies of the iPhone's songs are left out.
        let songs = model.library.artists.flatMap(\.albums).filter { !$0.session }.flatMap(\.songs)
        let found = songs.compactMap { song in sound(of: song).map { (id: song.id, sound: $0, bpm: song.bpm) } }
        let all = found.count + songs.count { model.wantsSound($0) }
        if total != all { total = all }
        if measured != found.count { measured = found.count }
        var hasher = Hasher()
        for song in found {
            hasher.combine(song.id)
            hasher.combine(song.sound)
            hasher.combine(song.bpm)
        }
        let mark = hasher.finalize()
        guard mark != built else { return }
        built = mark
        let artists = songs.map(\.artist)
        Task.detached(priority: .background) { await ArtistTiesStore.shared.fill(artists) }
        let started = Date()
        library = await Task.detached(priority: .userInitiated) {
            SoundLibrary(found.compactMap { song in SongSound(text: song.sound).map { SoundLibrary.Song(id: song.id, sound: $0, bpm: song.bpm) } })
        }.value
        log.info("sounds: \(found.count) of \(songs.count) songs measured, compared in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        #if !APPSTORE
            model.askNames()
        #endif
    }
}
