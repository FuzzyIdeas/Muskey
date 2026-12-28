import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Analyze")

/// Analyze over the whole library: measures how each song of the music folders sounds (`SongSound`), and finds the keys,
/// tempos and loudness that are missing, one song after the other. Settings starts it for every song, and new songs are
/// measured without asking (Analyze new songs).
///
/// The measures go into the songs' files, and a library can be the same folder on several Macs, kept alike by a sync
/// app. Two Macs that measured one song would write two different files, which the sync app then keeps side by side as a
/// conflict. So one Mac at a time measures the songs of the synced folder: the last one that somebody started Analyze on.
/// Its id is in a file of that folder, which reaches the other Macs with the songs.
@MainActor
final class LibraryAnalyzer: ObservableObject {
    static let shared = LibraryAnalyzer()

    struct Progress: Equatable {
        var done: Int
        var total: Int
    }

    /// How many of the library's songs are measured. Nil until the library was counted.
    @Published private(set) var progress: Progress?
    /// Songs are measured now.
    @Published private(set) var running = false
    /// The other Mac that measures the new songs of this library, by its name.
    @Published private(set) var otherMac: String?

    /// Called with each song measured, for the presets.
    var onMeasured: (() -> Void)?
    /// The keys that Muskey remembers from playing the songs.
    var known: @Sendable ([[String?]]) async -> [KnownSong?] = { $0.map { _ in nil } }
    /// The stems of a song are separated as it plays, which comes before the instruments of the library.
    var stemsLive: @Sendable () -> Bool = { false }
    var newSongs = true

    private var task: Task<Void, Never>?
    /// Somebody asked for the whole library, rather than only the songs that came since.
    private var whole = false
    private var timer: Timer?

    /// A new file is measured once it is this old, when a download has its tags and a sync has finished writing it.
    static let settling: TimeInterval = 60
    private static let interval: TimeInterval = 300

    // MARK: Starting

    /// Counts the library a while after the launch, then looks for new songs every few minutes.
    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        timer?.tolerance = 60
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(75))
            self?.look()
        }
    }

    /// Analyze library: measures every song that no listen measured, and makes this Mac the one that measures the new songs of
    /// the synced folder from now on. Needs the model.
    func analyzeLibrary() {
        guard SongListener.installed else { return }
        whole = true
        UserDefaults.standard.set(true, forKey: Self.askedKey)
        if StemSampler.installed { UserDefaults.standard.set(true, forKey: Self.instrumentsKey) }
        UserDefaults.standard.removeObject(forKey: Self.stoppedKey)
        Writer.claim()
        run()
    }

    /// The library waits for the model's download.
    @Published private(set) var waitsForModel = false

    /// Analyze library, after the download of the model when it isn't here. The question about the download came before.
    func analyzeWithModel() {
        if SongListener.installed { return analyzeLibrary() }
        guard !waitsForModel else { return }
        waitsForModel = true
        ModelDownload.songSound.start()
        Task { [weak self] in
            let model = ModelDownload.songSound
            while model.state != .idle, model.state != .failed { try? await Task.sleep(for: .milliseconds(300)) }
            guard let self else { return }
            let wanted = waitsForModel
            waitsForModel = false
            if wanted, SongListener.installed { analyzeLibrary() }
        }
    }

    func stop() {
        if waitsForModel {
            waitsForModel = false
            ModelDownload.songSound.cancel()
        }
        guard running else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.stoppedKey)
        whole = false
        task?.cancel()
    }

    func settingChanged(_ on: Bool) {
        newSongs = on
        // Turned on by hand on a Mac of a shared library: this Mac measures the new songs from now on.
        if on { Writer.claim() } else if !whole { task?.cancel() }
        look()
    }

    /// Counts the songs, and measures the new ones.
    func look() {
        guard task == nil else { return }
        Task { [weak self] in
            await self?.count()
            // A library that nobody asked to analyze waits for Analyze library, however many songs it has. Its first run
            // rewrites the tags of every song, which a person starts.
            guard let self, newSongs, SongListener.installed, UserDefaults.standard.bool(forKey: Self.askedKey) else { return }
            let index = await WebRemote.shared.folderIndex()
            guard await !toMeasure(index, left: waiting(WebLibrary.shared.unmeasured(index))).isEmpty else { return }
            run()
        }
    }

    /// For renders, which count nothing.
    func preview(_ progress: Progress) { self.progress = progress }

    private static let askedKey = "analyzedLibrary"
    /// Somebody started Analyze library on this Mac with the separation model, which adds the instruments to the tags of the
    /// songs that were measured before. The songs that come later get them without asking.
    private static let instrumentsKey = "analyzedInstruments"

    private func waiting(_ songs: (left: [URL], partial: [URL], total: Int)) -> [URL] {
        songs.left + (UserDefaults.standard.bool(forKey: Self.instrumentsKey) ? songs.partial : [])
    }
    /// When somebody stopped Analyze library. The songs from before it wait for the next Analyze library, and only the ones
    /// that came after it count as new.
    private static let stoppedKey = "analyzeLibraryStopped"

    /// The songs of `left` that this Mac measures now.
    private func toMeasure(_ index: FolderIndex, left: [URL]) -> [URL] {
        let ours = Writer.isThisMac
        let synced = WebSync.folder.map { realPath($0.path) + "/" }
        let stopped = whole ? nil : UserDefaults.standard.object(forKey: Self.stoppedKey) as? Double
        let added = stopped == nil ? [:] : Dictionary(index.songs.map { ($0.url.path, $0.added.timeIntervalSince1970) }, uniquingKeysWith: { first, _ in first })
        let now = Date()
        return left.filter { url in
            if !ours, let synced, realPath(url.path).hasPrefix(synced) { return false }
            if let stopped, added[url.path] ?? 0 < stopped { return false }
            let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            return now.timeIntervalSince(changed) > Self.settling
        }
    }

    func count() async {
        let index = await WebRemote.shared.folderIndex()
        let (left, partial, total) = await WebLibrary.shared.unmeasured(index)
        let now = Progress(done: total - left.count - partial.count, total: total)
        if progress != now { progress = now }
        let other = Writer.other
        if otherMac != other { otherMac = other }
    }

    private func run() {
        guard task == nil else { return }
        running = true
        task = Task { [weak self] in
            await self?.measureAll()
            guard let self else { return }
            task = nil
            running = false
            whole = false
            SongListener.unload()
            await WebLibrary.shared.saveNow()
            onMeasured?()
            await count()
        }
    }

    // MARK: Measuring

    private func measureAll() async {
        let started = Date()
        let ear = StemSampler.installed ? InstrumentEar(busy: stemsLive) : nil
        var measured = 0, later: Set<String> = []
        // The list is made again after each round, for the songs that came or changed meanwhile.
        while !Task.isCancelled {
            let index = await WebRemote.shared.folderIndex()
            let songsLeft = await WebLibrary.shared.unmeasured(index)
            progress = Progress(done: songsLeft.total - songsLeft.left.count - songsLeft.partial.count, total: songsLeft.total)
            let ours = Writer.isThisMac
            let songs = toMeasure(index, left: waiting(songsLeft)).filter { !later.contains($0.path) }
            guard !songs.isEmpty else { break }
            for url in songs {
                guard await ready() else { break }
                guard let done = await WebLibrary.shared.measure(url, instruments: ear, known: known) else {
                    // The GPU or the classifier refused, or the file changed: the next look tries it again.
                    later.insert(url.path)
                    continue
                }
                if done {
                    measured += 1
                    progress?.done += 1
                } else {
                    progress?.total -= 1
                }
                if done, measured % 25 == 0 {
                    await WebLibrary.shared.saveNow()
                    onMeasured?()
                    // Another Mac took over.
                    if Writer.isThisMac != ours { break }
                }
            }
        }
        let time = Date().timeIntervalSince(started)
        log.info("analyze: measured \(measured) songs in \(time, format: .fixed(precision: 0)) s, \(later.count) left for later")
    }

    /// False once it was stopped. A Mac that runs hot or in Low Power Mode waits, unless somebody asked for the library.
    private func ready() async -> Bool {
        while !Task.isCancelled {
            let info = ProcessInfo.processInfo
            let hot = info.thermalState == .serious || info.thermalState == .critical
            if !hot, whole || !info.isLowPowerModeEnabled { return true }
            try? await Task.sleep(for: .seconds(20))
        }
        return false
    }

    /// False for a song of the synced folder while another Mac measures that folder: a measure of it stays on this Mac
    /// instead of going into the file's tags.
    static func writesTags(of url: URL) -> Bool {
        guard let synced = WebSync.folder, realPath(url.path).hasPrefix(realPath(synced.path) + "/") else { return true }
        return Writer.isThisMac
    }

    // MARK: One writer

    /// The Mac that measures the songs of the synced folder, in `.muskey/analyzer` there.
    enum Writer {
        private struct Mark: Codable {
            var mac: String
            var name: String
            var at: Double
        }

        private static var file: URL? {
            WebSync.folder?.appending(path: WebSync.logsFolder, directoryHint: .isDirectory).appending(path: "analyzer")
        }

        private static var mark: Mark? { file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Mark.self, from: $0) } }

        /// This Mac measures them. The first Mac that asks claims a folder that has none.
        static var isThisMac: Bool {
            guard file != nil else { return true }
            guard let mark else {
                claim()
                return true
            }
            return mark.mac == WebRemote.macID
        }

        static func claim() {
            guard let file, mark?.mac != WebRemote.macID else { return }
            let mark = Mark(mac: WebRemote.macID, name: WebRemote.computerName, at: Date().timeIntervalSince1970)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(mark).write(to: file, options: .atomic)
            log.info("analyze: this Mac measures the new songs of the synced folder")
        }

        /// The name of the other Mac that measures them.
        static var other: String? {
            mark.flatMap { $0.mac == WebRemote.macID ? nil : $0.name }
        }
    }
}

/// The presets of the Mac's library (`SongPresetList`) and the measured songs that they pick from. The iPhones, iPads and
/// Apple TVs share the list through `/api/presets`, as they share the top shelf.
@MainActor
final class LibraryPresets: ObservableObject {
    static let shared = LibraryPresets()

    @Published private(set) var list: SongPresetList
    /// The measured songs next to each other, or nil while there are too few for a preset.
    @Published private(set) var library: SoundLibrary?
    /// Every measured song by its path, also the ones of hidden albums, which `library` leaves out.
    private(set) var songs: [String: WebLibrary.Measured] = [:]
    /// The songs were read once, so too few of them means a library that isn't analyzed.
    @Published private(set) var wasRead = false
    /// The songs of the last queue of each preset, which the next one mostly leaves out.
    private var last: [String: [String]] = [:]

    static let changed = Notification.Name("com.lowtechguys.Muskey.presetsChanged")

    private static let key = "songPresets"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        list = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(SongPresetList.self, from: $0) } ?? SongPresetList()
    }

    /// The presets to show: none until enough songs are measured.
    var shown: [SongPreset] { ready ? list.shown : [] }

    /// The presets as the library lists them: the newest first, with Muskey's after the others.
    var newestFirst: [SongPreset] { shown.reversed() }

    /// Enough songs are measured for a preset to pick from.
    var ready: Bool { (library?.count ?? 0) >= PresetMixer.fewest }

    func change(_ body: (inout SongPresetList) -> Void) {
        var list = list
        body(&list)
        guard list != self.list else { return }
        self.list = list
        defaults.set(try? JSONEncoder().encode(list), forKey: Self.key)
        NotificationCenter.default.post(name: Self.changed, object: nil)
        askNames()
    }

    func merge(_ other: SongPresetList) -> SongPresetList {
        change { $0.merge(other) }
        return list
    }

    /// New cover in a preset's menu. The picture goes to the preset as it is by then.
    func paint(_ preset: SongPreset) {
        let library = library, others = list.arts(besides: preset.id)
        PresetPainting.shared.start(preset.id, { try await PresetPainter.paint(preset, in: library, besides: others) }) { [weak self] in self?.take($0, for: preset.id) }
    }

    /// The painted picture of a preset, or none.
    func take(_ art: SongPreset.Art?, for id: String) {
        guard var preset = list[id], preset.removed != true else { return }
        preset.art = art
        change { $0.save(preset) }
    }

    // MARK: Songs

    private var reading: Task<Void, Never>?
    private var again = false

    /// Reads what is known of the songs again, after a launch, after songs were measured, and after an album was hidden or
    /// shown again.
    func refresh() { Task { await reload() } }

    /// The same, and returns once the songs known at the call were read.
    func reload() async {
        if let reading {
            again = true
            return await reading.value
        }
        let task = Task {
            repeat {
                again = false
                let measured = await WebLibrary.shared.measured()
                let hidden = await Self.hiddenSongs()
                let read = await Task.detached(priority: .userInitiated) {
                    Self.read(measured.filter { FileManager.default.fileExists(atPath: $0.path) }, hidden: hidden)
                }.value
                songs = read.songs
                library = read.library
                wasRead = true
                askNames()
                if self === Self.shared {
                    let list = list
                    let artists = measured.map(\.artist)
                    Task.detached(priority: .background) {
                        PresetArt.tidy(keeping: list)
                        await ArtistTiesStore.shared.fill(artists)
                    }
                }
            } while again
            reading = nil
        }
        reading = task
        await task.value
    }

    nonisolated static func read(_ measured: [WebLibrary.Measured], hidden: Set<String>) -> (library: SoundLibrary?, songs: [String: WebLibrary.Measured]) {
        let library = SoundLibrary(measured.sorted { $0.path < $1.path }.compactMap { song in
            guard !hidden.contains(song.path) else { return nil }
            return SongSound(text: song.sound).map { SoundLibrary.Song(id: song.path, sound: $0, bpm: song.bpm) }
        })
        return (library, Dictionary(measured.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first }))
    }

    /// The songs of the hidden albums. An album is known by its album artist and its shelf, which the measures don't have,
    /// so the songs are grouped as the vinyl cabinet groups them.
    private static func hiddenSongs() async -> Set<String> {
        let hidden = Set(HiddenAlbums.all.keys)
        guard !hidden.isEmpty else { return [] }
        let index = await WebRemote.shared.folderIndex()
        let tags = await WebLibrary.shared.albumTags(index).tags
        return await Task.detached(priority: .userInitiated) { songs(of: hidden, in: MacAlbums.group(index, tags: tags)) }.value
    }

    nonisolated static func songs(of hidden: Set<String>, in albums: [MacAlbum]) -> Set<String> {
        Set(albums.filter { hidden.contains($0.id) }.flatMap { $0.songs.map(\.url.path) })
    }

    /// Measures a song that was picked as an example of a preset. Nil when it couldn't be measured.
    func measure(_ path: String) async -> SongPreset.Example? {
        guard SongListener.installed else { return nil }
        let url = URL(fileURLWithPath: path)
        let done = await WebLibrary.shared.measure(url, writes: LibraryAnalyzer.writesTags(of: url), known: LibraryAnalyzer.shared.known)
        if !LibraryAnalyzer.shared.running { SongListener.unload() }
        guard done == true else { return nil }
        await reload()
        return example(path)
    }

    /// Made-up songs, for renders and self-tests.
    func preview(_ measured: [WebLibrary.Measured], hidden: Set<String> = []) {
        (library, songs) = Self.read(measured, hidden: hidden)
        wasRead = true
    }

    // MARK: Names

    /// How well a song fits the preset by its names, by the path of the song. Nil when Gemini wasn't asked about the preset.
    func names(for preset: SongPreset) -> ((String) -> Double?)? {
        let worth = NameMatchStore.shared.matches.worth(in: preset.id), songs = songs
        return worth.isEmpty ? nil : { path in songs[path].flatMap { worth[SongSound.id($0.sound)] } }
    }

    private func askNames() {
        guard self === Self.shared else { return }
        if NameMatcher.shared.source == nil {
            NameMatcher.shared.source = NameMatcher.Source(blends: { [weak self] in self?.shown ?? [] }, songs: { [weak self] preset in self?.asked(preset) ?? [] })
        }
        NameMatcher.shared.changed()
    }

    /// The songs that match the preset by their sound, for the question about their names.
    private func asked(_ preset: SongPreset) -> [NameMatcher.Song] {
        guard let library, ready else { return [] }
        let pool = PresetMixer.pool(preset, in: library)
        return (pool.best + pool.more).compactMap { path in
            songs[path].map { NameMatcher.Song(id: SongSound.id($0.sound), title: $0.title, artist: $0.artist) }
        }
    }

    // MARK: Playing

    /// A new queue of the preset, as the paths of its songs. It follows the song at the path `after`, when one plays, and has
    /// none of the songs `without`. With `oneKey`, every song plays in one key, and the keys say nothing about what follows well.
    func queue(of preset: SongPreset, recent: [String], after: String? = nil, without: Set<String> = [], oneKey: Bool = false) -> [String] {
        guard let library, ready else { return [] }
        let pool = PresetMixer.pool(preset, in: library, among: { !without.contains($0) && FileManager.default.isReadableFile(atPath: $0) }, names: names(for: preset))
        var random = SystemRandomNumberGenerator()
        let item = { (path: String) -> SmartShuffle.Item? in
            var item = self.item(path)
            if oneKey { item?.key = nil }
            return item
        }
        let queue = PresetMixer.queue(of: pool, song: { path in item(path).map { ($0, self.songs[path]?.title ?? "") } },
                                      seldom: Set(last[preset.id] ?? []).union(recent.prefix(PresetMixer.length)), after: after.flatMap(item), ties: ArtistTiesStore.shared.index.tie, using: &random)
        last[preset.id] = queue
        return queue
    }

    /// What the smart shuffle orders a song by, from its measures.
    func item(_ path: String) -> SmartShuffle.Item? {
        guard let song = songs[path] else { return nil }
        // A song of a hidden album, which the library leaves out, is still shuffled by how it sounds.
        let heard = library?.heard(path) ?? library.flatMap { library in SongSound(text: song.sound).map { library.read($0, bpm: song.bpm) } }
        return SmartShuffle.Item(id: path, artist: song.artist, album: song.album, key: song.key.flatMap(AnalysisTags.parseKey), bpm: tempo(path), sound: heard)
    }

    /// The tempo of a song. One that was read at the wrong octave counts as it was put right (`scales`).
    func tempo(_ path: String, scales: [String: Double]? = nil) -> Double? {
        guard let song = songs[path], let bpm = song.bpm else { return nil }
        let scales = scales ?? TagEditMac.bpmScales
        return bpm * (scales.isEmpty ? 1 : KeyCache.id([song.title, song.artist, song.album]).flatMap { scales[$0] } ?? 1)
    }

    func example(_ path: String) -> SongPreset.Example? {
        songs[path].map { SongPreset.Example(title: $0.title, artist: $0.artist, album: $0.album, duration: $0.duration, sound: $0.sound, bpm: $0.bpm) }
    }
}
