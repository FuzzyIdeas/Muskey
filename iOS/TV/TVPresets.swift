import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVPresets")

/// The presets that the Mac shares with its devices (`/api/presets`) and how its songs sound (`/api/sounds`), which pick
/// the songs of a preset. Both stay in the caches, so the presets show at launch before the Mac answers. The TV plays the
/// presets and takes what somebody says about their songs (`judge`). They are made and changed on the Mac, the iPhone and
/// the iPad.
@MainActor @Observable
final class TVPresets {
    /// The presets to show, Muskey's first and the newest last: none until enough songs are measured.
    private(set) var shown: [SongPreset] = []
    private(set) var list = SongPresetList()
    /// The measured songs of the library next to each other, by the library's ids.
    private(set) var sounds: SoundLibrary?
    /// The songs of the last queue of each preset, which the next one mostly leaves out.
    @ObservationIgnored var lastQueue: [String: [String]] = [:]

    /// A song that a preset can pick, by the Mac's id of it, which its measures come under.
    struct Listed: Equatable, Sendable {
        var entry: String
        var bpm: Double?
    }

    /// The Mac's answer about how its songs sound. It has no songs when nothing changed since the version that was asked about.
    private struct Measures: Codable, Sendable {
        var version = ""
        var songs: [String: String]?
    }

    /// What the songs were compared from, so an arrangement that changes none of it doesn't compare them again.
    private struct Compared: Equatable, Sendable {
        var version: String
        var songs: [String: Listed]
    }

    @ObservationIgnored private var measures = Measures()
    @ObservationIgnored private var listed: [String: Listed] = [:]
    @ObservationIgnored private var compared: Compared?
    @ObservationIgnored private var comparing: Task<Void, Never>?
    @ObservationIgnored private var macID: String?
    @ObservationIgnored private(set) var ties = ArtistTies.Index()
    @ObservationIgnored private(set) var names = NameMatches()
    @ObservationIgnored private var reading: Task<Void, Never>?

    /// The version of the measures that the TV has, once the ones of the last launch are read.
    var version: String {
        get async {
            await reading?.value
            return measures.version
        }
    }

    // MARK: The Mac

    /// The library shows this Mac: what the last launch kept of it counts until it answers. The measures of thousands of
    /// songs are several megabytes, so they are read away from the main thread.
    func open(_ id: String) {
        guard id != macID else { return }
        macID = id
        list = SongPresetList()
        measures = Measures()
        ties = ArtistTies.Index()
        names = NameMatches()
        lastQueue = [:]
        compare()
        reading = Task {
            let kept = await Task.detached(priority: .userInitiated) {
                (list: Self.read(SongPresetList.self, "presets", of: id), measures: Self.read(Measures.self, "sounds", of: id),
                 ties: Self.read(ArtistTies.self, "ties", of: id), names: Self.read(NameMatches.Listing.self, "names", of: id))
            }.value
            guard macID == id else { return }
            if var kept = kept.list {
                kept.merge(list)
                list = kept
            }
            if let kept = kept.measures { measures = kept }
            if let kept = kept.ties { ties = ArtistTies.Index(kept) }
            if let kept = kept.names { names = kept.matches }
            compare()
            show()
        }
    }

    /// The Mac's list of presets, which already has the changes of its other devices. True when the Mac doesn't know something
    /// that was said here yet.
    @discardableResult
    func take(list data: Data, of id: String) throws -> Bool {
        let new = try JSONDecoder().decode(SongPresetList.self, from: data)
        guard macID == id else { return false }
        var merged = list
        if merged.merge(new) {
            list = merged
            show()
            keepList()
        }
        return merged != new
    }

    private func keepList() {
        guard let macID, !TVMockLibrary.enabled, let data = try? JSONEncoder().encode(list) else { return }
        Self.keep(data, "presets", of: macID)
    }

    /// How related the artists of the Mac's library are.
    func take(ties data: Data, of id: String) {
        guard macID == id, let new = try? JSONDecoder().decode(ArtistTies.self, from: data) else { return }
        ties = ArtistTies.Index(new)
        Self.keep(data, "ties", of: id)
    }

    /// How well songs fit the presets by their names, as Gemini answered the Mac.
    func take(names data: Data, of id: String) {
        guard macID == id, let new = try? JSONDecoder().decode(NameMatches.Listing.self, from: data) else { return }
        names = new.matches
        Self.keep(data, "names", of: id)
    }

    func take(measures data: Data, of id: String) async throws {
        let new = try await Task.detached(priority: .userInitiated) { try JSONDecoder().decode(Measures.self, from: data) }.value
        guard macID == id, new.songs != nil else { return }
        measures = new
        compare()
        Self.keep(data, "sounds", of: id)
    }

    // MARK: Likes and dislikes

    /// Likes or excludes a song of a preset, or takes that back with nil. `TVLibrary` tells the Mac.
    func judge(_ song: SongPreset.Example, _ kind: SongPreset.Verdict.Kind?, in id: String) {
        list.judge(song, kind, in: id)
        show()
        keepList()
    }

    /// The measures of a song, by the library's id of it.
    func sound(of id: String) -> String? { listed[id].flatMap { measures.songs?[$0.entry] } }

    // MARK: Songs

    /// The songs that the presets pick from, by the library's ids: the listed ones that aren't hidden.
    func use(_ songs: [String: Listed]) {
        listed = songs
        compare()
    }

    private func compare() {
        let wanted = Compared(version: measures.version, songs: listed)
        guard wanted != compared else { return }
        compared = wanted
        comparing?.cancel()
        let texts = measures.songs ?? [:]
        if TVMockLibrary.enabled {
            // The flags that stand the flow on a preset count on it at launch.
            sounds = Self.library(of: wanted.songs, texts: texts)
            return show()
        }
        comparing = Task {
            let started = Date()
            let library = await Task.detached(priority: .userInitiated) { Self.library(of: wanted.songs, texts: texts) }.value
            guard !Task.isCancelled else { return }
            sounds = library
            show()
            log.info("\(library?.count ?? 0) of \(wanted.songs.count) songs measured, compared in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }
    }

    private nonisolated static func library(of songs: [String: Listed], texts: [String: String]) -> SoundLibrary? {
        SoundLibrary(songs.compactMap { id, song in
            SongSound(text: texts[song.entry]).map { SoundLibrary.Song(id: id, sound: $0, bpm: song.bpm) }
        })
    }

    private func show() {
        let now = (sounds?.count ?? 0) >= PresetMixer.fewest ? list.shown : []
        if now != shown { shown = now }
    }

    // MARK: Caches

    private nonisolated static func url(_ name: String, of id: String) -> URL { TVLibrary.cacheURL("\(name)-", of: id) }

    private nonisolated static func read<T: Decodable>(_ type: T.Type, _ name: String, of id: String) -> T? {
        (try? Data(contentsOf: url(name, of: id))).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private nonisolated static func keep(_ data: Data, _ name: String, of id: String) {
        Task.detached(priority: .utility) {
            let url = url(name, of: id)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: Mock

    /// The presets and the made-up measures of `--mock-presets`, by the ids that the mock songs play under.
    func mock(_ list: SongPresetList, measures texts: [String: String]) {
        self.list = list
        measures = Measures(version: "mock", songs: texts)
    }
}

extension TVLibrary {
    /// The songs that the presets pick from.
    var presetSongs: [Song] { albums.dropLast(hiddenCount).filter { !$0.session }.flatMap(\.songs) }

    /// A new queue of songs that match the preset, where each song leads into the next one. Different every time. It follows
    /// the song `after`, when one plays, and leaves out `heard`, the songs that played already.
    func newQueue(of preset: SongPreset, after: Song? = nil, without heard: Set<String> = []) -> [Song] {
        guard let sounds = presets.sounds, sounds.count >= PresetMixer.fewest else { return [] }
        let songs = Dictionary(presetSongs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let worth = presets.names.worth(in: preset.id)
        let pool = PresetMixer.pool(preset, in: sounds, among: { songs[$0] != nil && !heard.contains($0) },
                                    names: worth.isEmpty ? nil : { id in self.presets.sound(of: id).flatMap { worth[SongSound.id($0)] } })
        var random = SystemRandomNumberGenerator()
        let queue = PresetMixer.queue(of: pool, song: { id in songs[id].map { (self.shuffleItem($0), $0.title) } },
                                      seldom: Set(presets.lastQueue[preset.id] ?? []), after: after.map(shuffleItem), ties: presets.ties.tie, using: &random)
        presets.lastQueue[preset.id] = queue
        return queue.compactMap { songs[$0] }
    }

    /// The song with its measures, as a preset keeps it. Nil for one that isn't measured.
    func example(_ song: Song) -> SongPreset.Example? {
        presets.sound(of: song.id).map {
            SongPreset.Example(title: song.title, artist: song.artist, album: song.album.isEmpty ? nil : song.album, duration: song.duration, sound: $0, bpm: song.bpm)
        }
    }

    /// What the smart shuffle orders a song by, with how it sounds.
    func shuffleItem(_ song: Song) -> SmartShuffle.Item {
        var item = song.shuffleItem
        item.sound = presets.sounds?.heard(song.id)
        return item
    }

    // MARK: Places in the flow

    /// The place of the Recordings box, the first sleeve of the flow, before the presets.
    private var boxPlace: Int? { recordings == nil ? nil : -presets.shown.count - 1 }

    /// The ids of the sleeves before the first album, in their order.
    var openerIDs: [String] { (recordings == nil ? [] : [RecordingsBox.flipID]) + presets.shown.map(\.id) }

    /// The album at a place of the flow, or the recordings at the Recordings box. Nil at a preset.
    func album(at index: Int) -> Album? { index == boxPlace ? recordings : albums.indices.contains(index) ? albums[index] : nil }

    /// The preset at a place of the flow, the newest one at -1.
    func preset(at index: Int) -> SongPreset? {
        let slot = index + presets.shown.count
        return presets.shown.indices.contains(slot) ? presets.shown[slot] : nil
    }

    /// The place in the flow of an album, a preset or the Recordings box.
    func place(of id: String) -> Int? {
        if id == RecordingsBox.flipID { return boxPlace }
        return presets.shown.firstIndex { $0.id == id }.map { $0 - presets.shown.count } ?? albums.firstIndex { $0.id == id }
    }

    /// The preset in front in the vinyl cabinet, which a scratch plays.
    var frontPreset: SongPreset? { view == .cabinet ? preset(at: flow.front) : nil }
}
