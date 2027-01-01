import AVFoundation
import CryptoKit
import MediaPlayer
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVPlayer")

/// Plays the song that an iPhone handed over, from the Mac that has it. The song is downloaded whole from the Mac and
/// plays through the iPhone's engine (TVEngine), so the key, the tempo, the loop and the instruments change on the TV
/// as they do on the iPhone. The TV's speakers, AirPlay and the Siri Remote work with it as with any other player.
@MainActor @Observable
final class TVPlayer {
    enum Phase: Equatable {
        case waiting
        /// Asking the Mac's addresses which one answers.
        case connecting
        case loading
        case ready
        case failed(TVHandoff.Failure)
    }

    private(set) var phase = Phase.waiting
    private(set) var song: TVHandoff.Song?
    private(set) var cover: UIImage?
    /// The song that played before this one, with the cover that its record showed, for its record at the edge of the
    /// screen as it moves away. Its small cover may not be on the TV, and the record changed its label as it left.
    private(set) var leftBehind: (song: TVHandoff.Song, cover: UIImage?)?
    /// The angles of the labels of the records whose songs stopped, by `recordKey`, so a record that moves to the edge
    /// keeps its angle, and a record that comes back to the middle turns on from it (`TVRecord`).
    private var recordAngles: [String: Double] = [:]

    func recordAngle(title: String, artist: String, album: String) -> Double? {
        recordAngles[Self.recordKey(title: title, artist: artist, album: album)]
    }

    func keepRecordAngle(_ degrees: Double, title: String, artist: String, album: String) {
        if recordAngles.count > 16 { recordAngles.removeAll() }
        recordAngles[Self.recordKey(title: title, artist: artist, album: album)] = degrees.truncatingRemainder(dividingBy: 360)
    }

    private static func recordKey(title: String, artist: String, album: String) -> String {
        [title, artist, album].joined(separator: "\u{1}")
    }
    private(set) var macName: String?
    /// The song is heard now, as opposed to paused, loading or waiting for frames that aren't decoded yet.
    private(set) var playing = false {
        // The Apple TV's screensaver waits while a song plays, as it does for a video, and comes as usual once the song
        // pauses or ends. It started in the middle of songs.
        didSet {
            guard playing != oldValue, UIApplication.shared.isIdleTimerDisabled != playing else { return }
            UIApplication.shared.isIdleTimerDisabled = playing
        }
    }
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    private(set) var ended = false
    /// The tempo that the song plays at, 1 for its own.
    private(set) var speed: Double = 1
    /// How much of the song arrived from the Mac, from 0 to 1, while it downloads.
    private(set) var loaded: Double?
    /// How the music sounds at the moment that is heard, for `TVBackdrop`: about 30 readings a second while the song
    /// plays, falling calmly to zero after a pause.
    private(set) var levels = TVLevels.zero
    /// What plays differently from the song as it is, as the iPhone set it.
    private(set) var changes = TVHandoff.Changes()
    /// How far the Mac got with separating the instruments for the TV, from 0 to 1, while it separates them.
    private(set) var separating: Double?
    /// The instruments couldn't be separated, and they play as they are until the iPhone asks again.
    private(set) var stemsFailed = false
    /// The moment that a swipe on the Siri Remote points at, shown instead of the position until the finger lifts.
    private(set) var scrubPosition: Double?
    /// The bars of the song's waveform for the seek bar, from 0 to 1 and -1 for a moment that isn't known, worked out
    /// as the iPhone's are. Nil until they arrive from the Mac, or from the file once it is decoded.
    private(set) var wave: [Float]? {
        didSet {
            let span = waveSpan > 0 ? waveSpan : duration
            lifts = TVEnergyPlan.mocked ?? wave.map { TVEnergyPlan.lifts(bars: $0, duration: span) } ?? []
        }
    }
    /// The seconds that the bars of `wave` cover. The Mac may have read a length a little different from the one that
    /// plays, and the loud parts are timed by the bars that they were found in.
    @ObservationIgnored private var waveSpan: Double = 0
    /// The loud parts of the song, found in its waveform, through which the record turns the other way.
    private(set) var lifts: [TVEnergyPlan.Lift] = []
    /// The timed lyrics of the song, from the iPhone that shows them or from the Mac, which take the record's place
    /// while `lyricsShown`.
    var lyrics: TVHandoff.Lyrics?
    /// The song is meant to be heard, also while it loads, until a pause from the iPhone or the TV.
    private var wantsPlaying = false
    var paused: Bool { !wantsPlaying }
    /// The songs that the TV plays one after another when it plays an album from its library, and the place of the one
    /// that plays. Empty while an iPhone hands the songs over, since the iPhone then plays the next song itself.
    private(set) var queue: [Song] = []
    private(set) var queueIndex = 0
    /// The album of the library that the queue plays.
    private(set) var queueAlbumID: String?
    /// The preset that the queue plays, in place of an album. Shuffle and a scratch then make a new queue of it.
    private(set) var queuePresetID: String?
    /// Shuffle on the TV put the songs after the one that plays in a random order.
    private(set) var queueShuffled = false
    /// The album's songs in its own order, which Shuffle's hold or double click goes back to.
    private var queueInOrder: [Song] = []
    /// Goes up when a person starts a song, from the library or from an iPhone, which shows Now Playing. The next song
    /// of the queue doesn't count, so it doesn't take Now Playing over the library.
    private(set) var starts = 0

    // MARK: Siri Remote (TVPlayer+Remote.swift)

    /// Lock key, Lock tempo and Lock instruments, set with the Siri Remote or by the iPhone.
    var locks = TVHandoff.Locks()
    /// The key that Lock key keeps, for the next song whose own key is known.
    @ObservationIgnored var keptKey: MusicKey?
    /// The songs around this one, from the iPhone that drives the TV. The TV's own queue counts instead while it plays an
    /// album of its library (`songsAround`).
    var phoneQueue = TVHandoff.Queue()
    /// The lyrics take the record's place: the iPhone shows them, or Lyrics was picked on the TV. It lasts from song to
    /// song.
    var lyricsShown = false
    /// The Mac looks the lyrics up, or found none.
    var lyricsLookup: TVLyricsLookup?
    /// The start that Loop set, until Loop is picked again and ends the loop.
    var loopStart: Double?
    /// The changes that the Siri Remote made, counted for the iPhone (`Report.remoteChanges`).
    var remoteChanges = 0
    /// Sends Next, Previous or Shuffle to the iPhone that drives the TV, while one is connected.
    @ObservationIgnored var onRequest: ((TVHandoff.Request) -> Void)?
    /// The way that the last Next or Previous went (1 or −1), the song that it left and when. Now Playing slides the
    /// records that way when the new song comes, instead of fading one song into the other.
    @ObservationIgnored private var step: (direction: Int, from: String, at: Date)?
    /// Sends the iPhone's id of a song of its list that was chosen on the back of the record.
    @ObservationIgnored var onPick: ((String) -> Void)?
    /// The lines of the lyrics were moved with the Siri Remote, for the iPhone that drives the TV.
    @ObservationIgnored var onLyricsMove: ((TVHandoff.LyricsMove) -> Void)?
    @ObservationIgnored var lyricsTask: Task<Void, Never>?
    /// A shift of the lyrics on its way to the Mac.
    @ObservationIgnored var lyricsShare: Task<Void, Never>?

    /// Called after each change that the iPhone should hear about at once.
    @ObservationIgnored var onChange: (() -> Void)?

    @ObservationIgnored private let engine = TVEngine()
    @ObservationIgnored let macs: TVMacs
    /// The library that the queue's songs and covers come from.
    @ObservationIgnored weak var library: TVLibrary?
    @ObservationIgnored private let analysis = TVLevelAnalysis()
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var levelClock: Timer?
    @ObservationIgnored private var levelsAt = Date()
    /// The Mac that has the song, and the address that the iPhone reached it at, for the separation of its instruments.
    @ObservationIgnored private(set) var source: (mac: MacInfo, base: String?)?
    @ObservationIgnored private var separation: Task<Void, Never>?
    /// Counts the separations, so that the progress of one that was given up never shows.
    @ObservationIgnored private var separationID = 0
    @ObservationIgnored private var prefetchedAt = Date.distantPast
    @ObservationIgnored private var waveTask: Task<Void, Never>?
    /// The gain of loudness normalization that the iPhone gave the song. Nil when it doesn't know the song's loudness,
    /// and for the songs that the TV plays from its library.
    @ObservationIgnored private var phoneGain: Float?
    @ObservationIgnored private let loudness = TVLoudness()
    /// The file of the song that plays, for its loudness once normalization is turned on.
    @ObservationIgnored private var measurable: URL?

    init(macs: TVMacs) {
        self.macs = macs
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        } catch {
            log.error("audio session: \(error.localizedDescription, privacy: .public)")
        }
        engine.onEnd = { [weak self] in self?.reachedEnd() }
        engine.onInterruption = { [weak self] in self?.interrupted() }
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.tick() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
        setUpRemoteCommands()
        if let mock = Self.mock { startMock(mock) }
    }

    // MARK: Commands from the iPhone

    func play(_ request: TVHandoff.Play) {
        if let fade = request.fade { UserDefaults.standard.set(fade, forKey: "songFade") }
        if let fade = request.pauseFade { UserDefaults.standard.set(fade, forKey: "pauseFade") }
        if let level = request.level { UserDefaults.standard.set(level.on, forKey: "loudnessNormalization") }
        if let shelves = request.shelves { macs.keep(shelves, of: request.mac.id) }
        turn = request.turn
        awaited?.cancel()
        if movedTo != nil, let song {
            // The iPhone was late with the song that the TV went on to, which plays on.
            if song.entry == request.song.entry, Date.now.timeIntervalSince(movedAt) < 15 {
                if let changes = request.changes { apply(changes) }
                return
            }
            // The TV went past this song while the iPhone was away. The report tells the iPhone which one plays.
            if let after = request.after, after != song.entry { return changed() }
        }
        movedTo = nil
        endQueue()
        starts += 1
        begin(request, cover: request.song.cover.flatMap(UIImage.init(data:)))
    }

    private func begin(_ request: TVHandoff.Play, cover: UIImage?) {
        // A song from the iPhone comes with the iPhone's changes, and one from the TV with what the locks keep.
        let startChanges = request.changes ?? keptChanges(for: request.song)
        load?.cancel()
        macs.keep(request.mac)
        if step == nil, let song, song.entry != request.song.entry {
            // The iPhone moved on to a song beside this one in its list: its record slides in from its edge, as after
            // Next or Previous.
            let songs = listedSongs, index = listedIndex
            func beside(_ i: Int) -> Bool {
                songs.indices.contains(i) && songs[i].title == request.song.title && songs[i].artist == request.song.artist
                    && songs[i].album == request.song.album
            }
            if beside(index + 1) { step = (1, song.entry, .now) } else if beside(index - 1) { step = (-1, song.entry, .now) }
        }
        if let song, song.entry != request.song.entry { leftBehind = (song, self.cover) }
        song = request.song
        self.cover = cover
        macName = request.mac.name
        duration = request.song.duration
        position = max(0, request.position)
        wantsPlaying = request.playing
        if wantsPlaying { takeSpeaker() }
        playing = false
        ended = false
        loaded = nil
        source = (request.mac, request.base)
        phoneGain = request.level?.gain
        lyrics = nil
        endWave()
        endSeparation()
        changes = startChanges
        speed = max(0.5, min(1.5, changes.speed))
        songStarted()
        phase = .connecting
        // The song before fades out now, rather than going on while this one downloads.
        engine.leave(fading: UserDefaults.standard.object(forKey: "songFade") as? Bool ?? true)
        updateNowPlaying()
        changed()
        load = Task { [weak self] in await self?.open(request) }
        TVShelfStore.played(request)
    }

    func control(_ control: TVHandoff.Control, seconds: Double? = nil) {
        switch control {
        case .play:
            wantsPlaying = true
            takeSpeaker()
            if ended {
                ended = false
                position = 0
                if phase == .ready { engine.seek(to: 0) }
            }
            if phase == .ready { engine.play() }
        case .pause:
            wantsPlaying = false
            engine.pause()
            if UIApplication.shared.applicationState == .background { letGoOfSpeaker() }
        case .seek:
            guard let seconds else { return }
            position = max(0, duration > 0 ? min(seconds, duration) : seconds)
            ended = false
            if phase == .ready { engine.seek(to: position) }
        case .stop:
            stop()
            return
        }
        refreshPlaying()
        updateNowPlaying()
        changed()
    }

    func togglePlay() {
        control(wantsPlaying && !ended ? .pause : .play)
    }

    // MARK: Siri Remote

    /// A click on the left or the right of the Siri Remote's touch surface.
    func skip(by seconds: Double) {
        guard song != nil, phase == .ready || phase == .loading else { return }
        control(.seek, seconds: max(0, currentPosition + seconds))
    }

    /// A swipe on the touch surface moves through this many seconds from one edge to the other: half of the song,
    /// from 30 seconds to 3 minutes.
    private var scrubSpan: Double { max(30, min(180, duration / 2)) }
    /// The moment that the swipe started from.
    @ObservationIgnored private var scrubFrom: Double?

    func scrub(_ event: TVRemoteGestureView.Scrub) {
        guard song != nil, duration > 0 else { return }
        switch event {
        case let .moved(points):
            let from = scrubFrom ?? currentPosition
            scrubFrom = from
            // A touch that barely moves is a click, not a swipe.
            guard scrubPosition != nil || abs(points) > 40 else { return }
            scrubPosition = max(0, min(duration, from + Double(points) / 1920 * scrubSpan))
        case .ended:
            if let target = scrubPosition {
                scrubPosition = nil
                control(.seek, seconds: target)
            }
            scrubFrom = nil
        case .cancelled:
            scrubPosition = nil
            scrubFrom = nil
        }
    }

    /// The key, the tempo, the loop or the instruments changed on the iPhone. A change of the instruments has the Mac
    /// separate them the first time, and the song plays as it is until their stems are there.
    func apply(_ changes: TVHandoff.Changes) {
        self.changes = changes
        speed = max(0.5, min(1.5, changes.speed))
        applyChanges()
        updateNowPlaying()
        changed()
    }

    /// The lyrics that the iPhone shows for this song, or none after the iPhone hides them.
    func showLyrics(_ lyrics: TVHandoff.Lyrics) {
        guard lyrics.entry == song?.entry else { return }
        if !lyrics.lines.isEmpty { self.lyrics = lyricsFromPhone(lyrics) }
        lyricsShown = !lyrics.lines.isEmpty
        lyricsLookup = nil
    }

    /// Retry on the iPhone's Vocals button, after the instruments failed.
    func retryStems() {
        guard stemsFailed else { return }
        stemsFailed = false
        separateIfNeeded()
        changed()
    }

    // MARK: Loudness

    /// Loudness normalization in the iPhone's Settings.
    private var normalizesLoudness: Bool { UserDefaults.standard.object(forKey: "loudnessNormalization") as? Bool ?? true }

    /// Loudness normalization was turned on or off on the iPhone, or the iPhone found the song's loudness.
    func apply(_ level: TVHandoff.Level) {
        UserDefaults.standard.set(level.on, forKey: "loudnessNormalization")
        // A song that the TV plays from its library has the level that its album gives it here.
        if queue.isEmpty, let gain = level.gain { phoneGain = gain }
        guard phase == .ready else { return }
        applyLevel()
        if let measurable { measureLoudness(measurable) }
    }

    private func applyLevel() {
        let gain = normalizesLoudness ? knownLevel ?? 1 : 1
        engine.setLevel(gain)
        log.info("level \(20 * log10(gain), format: .fixed(precision: 1), privacy: .public) dB")
    }

    /// The gain of the song that plays: the iPhone's, or for a song from the TV's library the one that the library and
    /// the TV's own measurements give. Nil while the song's loudness isn't known. A recording plays as it is.
    private var knownLevel: Float? {
        guard let song else { return nil }
        if TVPlayer.isRecording(song.entry) { return 1 }
        if let phoneGain { return phoneGain }
        if queue.indices.contains(queueIndex) {
            var album = queueShuffled ? nil : queueAlbumID.flatMap { library?.album(id: $0) }
            if let songs = album?.songs { album?.songs = songs.map(measured) }
            if let level = ReplayGain.level(of: measured(queue[queueIndex]), playedIn: album) { return level }
        }
        return loudness[loudnessName(of: song)].map { ReplayGain.level(loudness: $0.loudness, peak: $0.peak) }
    }

    /// The name that the TV keeps the measured loudness of the song that plays under. The song of `--mock-now-playing` has no Mac.
    private func loudnessName(of song: TVHandoff.Song) -> String { Self.fileName(mac: source?.mac.id ?? "", entry: song.entry) }

    /// The song of the library with the loudness that the TV measured, when the Mac lists it without one.
    private func measured(_ song: Song) -> Song {
        guard song.loudness == nil, let mac = song.macID, let entry = library?.entry(of: song),
              let found = loudness[Self.fileName(mac: mac, entry: entry)] else { return song }
        var song = song
        song.loudness = found.loudness
        song.peak = found.peak
        return song
    }

    /// Measures the file of a song whose loudness isn't known, and plays the song at its level from then on.
    private func measureLoudness(_ file: URL) {
        measurable = file
        guard normalizesLoudness, knownLevel == nil, let song else { return }
        let name = loudnessName(of: song)
        Task { [weak self] in
            guard await self?.loudness.measure(file, name: name) != nil, let self, self.song?.entry == song.entry, phase == .ready else { return }
            applyLevel()
        }
    }

    private func applyChanges() {
        engine.setSemitones(changes.semitones)
        engine.setSpeed(speed)
        engine.setLoop(changes.loopRange)
        engine.setVolumes(changes.volumes)
        separateIfNeeded()
    }

    /// Back to waiting for an iPhone.
    func stop() {
        endQueue()
        awaited?.cancel()
        movedTo = nil
        phoneQueue = TVHandoff.Queue()
        letGoOfSpeaker()
        load?.cancel()
        load = nil
        lyrics = nil
        lyricsTask?.cancel()
        lyricsLookup = nil
        loopStart = nil
        endWave()
        endSeparation()
        source = nil
        changes = TVHandoff.Changes()
        speed = 1
        wantsPlaying = false
        engine.unload()
        song = nil
        cover = nil
        playing = false
        ended = false
        loaded = nil
        position = 0
        duration = 0
        phase = .waiting
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        startLevels()
        changed()
    }

    var report: TVHandoff.Report {
        var failure: TVHandoff.Failure?
        if case let .failed(reason) = phase { failure = reason }
        return TVHandoff.Report(entry: song?.entry, playing: playing, position: currentPosition, duration: duration > 0 ? duration : nil,
                                loading: phase == .connecting || phase == .loading, ended: ended, failure: failure, changes: changes,
                                separating: separating, stemsFailed: stemsFailed ? true : nil, locks: locks,
                                remoteChanges: remoteChanges, turn: turn, movedTo: movedTo)
    }

    /// The engine's time while the song is open, which is fresher than the last tick.
    private var currentPosition: Double {
        guard phase == .ready, !ended else { return position }
        return engine.currentTime
    }

    /// The moment that is heard, read on every frame of the seek bar, which isn't redrawn by a change of it.
    var heardTime: Double { currentPosition }

    /// The loudness and the beat of the moment that is heard, which move the light of the seek bar's playhead.
    var heardMeter: (level: Float, pulse: Float) { playing ? engine.heardMeter : (0, 0) }

    /// How loud an instrument plays now, for the glow of its circle.
    func stemLevel(_ stem: Stem) -> Float { playing ? engine.stemLevel(stem) : 0 }

    // MARK: Loading

    private func open(_ request: TVHandoff.Play) async {
        if request.song.entry.hasPrefix(TVPlayer.mockEntry) {
            // A song of `--mock-library`, which plays the mock song.
            phase = .loading
            guard let url = await Task.detached(priority: .userInitiated, operation: { TVMockSong.make() }).value, !Task.isCancelled else { return }
            return await start(url)
        }
        guard let route = await macs.route(for: request.mac, hint: request.base) else {
            if !Task.isCancelled { fail(.macUnreachable) }
            return
        }
        guard !Task.isCancelled else { return }
        phase = .loading
        changed()
        fetchWave(base: route.base, key: request.mac.key, entry: request.song.entry)
        let url = Self.fileURL(route.base, entry: request.song.entry)
        guard let file = await download(url, key: request.mac.key, name: Self.fileName(mac: request.mac.id, entry: request.song.entry),
                                        ext: request.song.ext)
        else {
            guard !Task.isCancelled else { return }
            macs.forgetRoute(of: request.mac)
            fail(.macUnreachable)
            return
        }
        guard !Task.isCancelled else { return }
        await start(file)
    }

    /// Opens the file in the engine at the moment that the iPhone asked for, and plays it when the iPhone wants it heard.
    private func start(_ file: URL) async {
        do {
            let length = try await engine.load(file, at: position)
            guard !Task.isCancelled else { return }
            if length > 0 { duration = length }
            loaded = nil
            phase = .ready
            // The loop goes with the song before, and the changes that the song starts with take its place.
            applyChanges()
            applyLevel()
            measureLoudness(file)
            waveFromFile()
            if wantsPlaying { engine.play() }
            refreshPlaying()
            updateNowPlaying()
            changed()
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            log.error("the song didn't open: \(error.localizedDescription, privacy: .public)")
            fail(.unplayable)
        }
    }

    private func fail(_ failure: TVHandoff.Failure) {
        log.error("failed: \(failure.rawValue, privacy: .public)")
        endSeparation()
        engine.unload()
        playing = false
        loaded = nil
        phase = .failed(failure)
        changed()
    }

    static func fileURL(_ base: URL, entry: String) -> URL {
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        if entry.hasPrefix(recordingEntry) {
            components.path = "/api/recordings/file"
            components.queryItems = [URLQueryItem(name: "id", value: String(entry.dropFirst(recordingEntry.count)))]
        } else {
            components.path = "/api/file"
            components.queryItems = [URLQueryItem(name: "song", value: entry)]
        }
        // URLComponents leaves + as it is, and the Mac reads it as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    /// The name of a song's file in the caches, the same for the same song of the same Mac.
    static func fileName(mac: String, entry: String) -> String {
        SHA256.hash(data: Data("\(mac)|\(entry)".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The songs downloaded last, in the caches, which the system may empty when the TV needs space.
    static var songsFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Songs", isDirectory: true)
    }

    /// Downloads the song from the Mac, or takes the copy downloaded for an earlier play. Only the last few songs stay,
    /// since the TV keeps little space.
    private func download(_ url: URL, key: String, name: String, ext: String?) async -> URL? {
        let fm = FileManager.default
        let folder = Self.songsFolder
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(name + "." + (ext?.isEmpty == false ? ext! : "m4a"))
        if fm.fileExists(atPath: target.path) {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return target
        }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: MacReach.keyHeader)
        request.timeoutInterval = 30
        do {
            let file = try await TVDownload.file(for: request) { [weak self] fraction in
                guard let self, phase == .loading else { return }
                // A step of a percent is all that the status line shows.
                if abs(fraction - (loaded ?? 0)) >= 0.01 || fraction >= 1 { loaded = fraction }
            }
            try? fm.removeItem(at: target)
            try fm.moveItem(at: file, to: target)
            Self.keepLatestSongs(in: folder)
            return target
        } catch {
            if !(error is CancellationError) { log.error("download failed: \(error.localizedDescription, privacy: .public)") }
            return nil
        }
    }

    private static func keepLatestSongs(in folder: URL, count: Int = 3) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(count) {
            try? fm.removeItem(at: file)
        }
    }

    // MARK: Player events

    private func reachedEnd() {
        // The TV plays the album's next song by itself.
        if queueIndex + 1 < queue.count {
            wantsPlaying = true
            if let entry = song?.entry { step = (1, entry, .now) }
            return playQueued(at: queueIndex + 1)
        }
        if Self.mock != nil {
            // The mock song plays again from the start, for screenshots that take a while.
            engine.seek(to: 0)
            engine.play()
            return
        }
        if !phoneConnected, playOn() { return }
        ended = true
        wantsPlaying = false
        playing = false
        if duration > 0 { position = duration }
        updateNowPlaying()
        changed()
        // The iPhone hands over the next song, unless it is locked.
        if phoneConnected { waitForPhone { [weak self] in if self?.ended == true { self?.playOn() } } }
    }

    private func interrupted() {
        wantsPlaying = false
        letGoOfSpeaker()
        refreshPlaying()
        updateNowPlaying()
        changed()
    }

    /// A few times a second: the engine's news and the time on screen.
    private func tick() {
        engine.tick()
        guard phase == .ready, !ended else { return }
        position = engine.currentTime
        refreshPlaying()
        // The stems of the next seconds are read from the disk ahead of the audio thread, every few seconds.
        if let stems = engine.stems, engine.stemsNeeded, Date().timeIntervalSince(prefetchedAt) > 3 {
            prefetchedAt = Date()
            let from = position
            Task.detached(priority: .utility) { stems.prefetch(from: from) }
        }
    }

    private func refreshPlaying() {
        let now = phase == .ready && !ended && engine.wantsPlay && !engine.waiting
        guard now != playing else { return }
        playing = now
        startLevels()
        updateNowPlaying()
        changed()
    }

    private func changed() { onChange?() }

    // MARK: Without the iPhone

    /// An iPhone is connected, which may still be locked and not answer.
    @ObservationIgnored private(set) var phoneConnected = false
    /// The number of the iPhone's last play.
    @ObservationIgnored private var turn: Int?
    /// The iPhone's id of the song that the TV went on to without it, and when.
    @ObservationIgnored private var movedTo: String?
    @ObservationIgnored private var movedAt = Date.distantPast
    @ObservationIgnored private var awaited: Task<Void, Never>?
    /// The time that the iPhone gets to hand a song over before the TV goes on alone.
    private static let phonePatience: Duration = .seconds(3)

    func phoneCame() { phoneConnected = true }

    /// The connection ended, as it does a while after the iPhone locks. The songs after this one stay, and the iPhone's
    /// Previous and Shuffle go.
    func phoneLeft() {
        phoneConnected = false
        phoneQueue.hasPrevious = false
        phoneQueue.canShuffle = false
        phoneQueue.shuffled = false
        phoneQueue.hasNext = phoneQueue.entry == song?.entry && phoneQueue.next?.isEmpty == false
    }

    /// The iPhone's list. One that belongs to another song than the one that plays is late.
    func take(_ queue: TVHandoff.Queue) {
        if let entry = queue.entry, entry != song?.entry { return }
        phoneQueue = queue
    }

    /// Runs `alone` when the iPhone hands no song over in time.
    private func waitForPhone(_ alone: @escaping @MainActor () -> Void) {
        awaited?.cancel()
        let entry = song?.entry
        awaited = Task { [weak self] in
            try? await Task.sleep(for: Self.phonePatience)
            guard let self, !Task.isCancelled, song?.entry == entry, queue.isEmpty else { return }
            alone()
        }
    }

    /// After the end of a song: the iPhone's next song, or this one again while it repeats. False at the end of the list, or from an
    /// iPhone that doesn't send the songs.
    @discardableResult
    private func playOn() -> Bool {
        guard let song, phoneQueue.entry == song.entry else { return false }
        if phoneQueue.repeats == true {
            ended = true
            control(.play)
            return true
        }
        return playFollowing(at: 0)
    }

    private func playFollowing(at index: Int) -> Bool {
        guard let song, let source, phoneQueue.entry == song.entry, let songs = phoneQueue.next, songs.indices.contains(index) else { return false }
        let following = songs[index]
        phoneQueue.entry = following.song.entry
        phoneQueue.next = Array(songs[(index + 1)...])
        phoneQueue.hasNext = index + 1 < songs.count
        if let place = phoneQueue.songs?.firstIndex(where: { $0.id == following.id }) { phoneQueue.index = place }
        step = (1, song.entry, .now)
        movedTo = following.id
        movedAt = .now
        let kept = keptChanges(for: following.song)
        var changes = following.changes ?? kept
        if locks.key { changes.semitones = kept.semitones }
        if locks.tempo { changes.speed = kept.speed }
        if locks.instruments { changes.volumes = kept.volumes }
        let request = TVHandoff.Play(mac: following.mac ?? source.mac, base: following.mac == nil ? source.base : nil, song: following.song, position: 0,
                                     playing: true, changes: changes, level: TVHandoff.Level(on: normalizesLoudness, gain: following.gain))
        let listed = library?.song(of: following.song.entry)
        begin(request, cover: listed.flatMap { library?.artwork.cached($0) ?? library?.artwork.cachedThumbnail($0) })
        guard let listed, let artwork = library?.artwork, artwork.cached(listed) == nil else { return true }
        let entry = following.song.entry
        Task { [weak self] in
            guard let image = await artwork.image(for: listed), let self, self.song?.entry == entry else { return }
            cover = image
            updateNowPlaying()
        }
        return true
    }

    // MARK: Speaker

    /// The Mac was asked for the speaker that was picked for music in its settings.
    @ObservationIgnored private var holdsSpeaker = false

    private func takeSpeaker() {
        guard !holdsSpeaker, Self.mock == nil else { return }
        holdsSpeaker = true
        library?.tellMusic(playing: true)
    }

    /// The music stopped and something else may play, a film for example, on the speaker from before.
    private func letGoOfSpeaker() {
        guard holdsSpeaker else { return }
        holdsSpeaker = false
        library?.tellMusic(playing: false)
    }

    /// Muskey left the screen. Music that plays goes on.
    func leftScreen() {
        if paused { letGoOfSpeaker() }
    }

    // MARK: Queue

    /// The id that the songs of `--mock-library` start with.
    nonisolated static let mockEntry = "mock|"
    /// The start of the entry of a recording of the Mac, which `/api/recordings/file` gives the file of.
    nonisolated static let recordingEntry = "recording|"

    /// The entry is one of the Mac's recordings, or a made-up one of `--mock-library`.
    nonisolated static func isRecording(_ entry: String) -> Bool {
        entry.hasPrefix(recordingEntry) || entry.hasPrefix(mockEntry + "recording:")
    }

    /// Plays an album of the library from one of its songs, and the songs after it one after another, also on the
    /// Top Shelf's links. False when the library doesn't have the album, or shows another Mac.
    @discardableResult
    func playAlbum(macID: String, albumID: String, from index: Int = 0) -> Bool {
        guard let library, library.mac?.id == macID, let album = library.album(id: albumID) else { return false }
        play(album, from: index)
        return true
    }

    /// Plays an album from the song at `index`, and its next songs after it.
    func play(_ album: Album, from index: Int = 0) {
        guard !album.songs.isEmpty else { return }
        startQueue(album.songs, at: min(max(index, 0), album.songs.count - 1), album: album.id)
    }

    /// Plays a new queue of songs that match the preset. False when no song of the library can.
    @discardableResult
    func play(_ preset: SongPreset) -> Bool {
        guard let songs = library?.newQueue(of: preset), !songs.isEmpty else { return false }
        startQueue(songs, at: 0, preset: preset.id)
        return true
    }

    private func startQueue(_ songs: [Song], at index: Int, album: String? = nil, preset: String? = nil) {
        awaited?.cancel()
        movedTo = nil
        queue = songs
        queueInOrder = songs
        queueAlbumID = album
        queuePresetID = preset
        queueShuffled = false
        wantsPlaying = true
        starts += 1
        playQueued(at: index)
    }

    /// The songs of the list that plays, in the order that they play: the TV's queue while it plays an album of its
    /// library, else the songs around the one that plays in the list of the iPhone that drives the TV. Empty from an
    /// iPhone that doesn't send them.
    var listedSongs: [Song] { queue.isEmpty ? (phoneQueue.songs ?? []).map(\.song) : queue }

    /// Where the song that plays is in `listedSongs`. The iPhone's list can come a moment after its song, so the song
    /// is found by its names first.
    var listedIndex: Int {
        guard queue.isEmpty else { return queueIndex }
        let songs = phoneQueue.songs ?? []
        if let song, let found = songs.firstIndex(where: { $0.title == song.title && $0.artist == song.artist && $0.album == song.album }) {
            return found
        }
        return phoneQueue.index ?? 0
    }

    /// Plays a song of `listedSongs`: from the TV's queue, or from the iPhone's list, which the iPhone hands over as
    /// usual.
    func playListed(at index: Int) {
        guard queue.isEmpty else { return playQueuedSong(at: index) }
        guard let songs = phoneQueue.songs, songs.indices.contains(index), index != listedIndex else { return }
        if !phoneConnected {
            if let place = phoneQueue.next?.firstIndex(where: { $0.id == songs[index].id }) { _ = playFollowing(at: place) }
            return
        }
        onPick?(songs[index].id)
    }

    /// The songs around the one that plays, for Previous, Next and Shuffle on the Siri Remote: the TV's queue while it
    /// plays an album of its library, else the list of the iPhone that drives the TV.
    var songsAround: TVHandoff.Queue {
        guard !queue.isEmpty else { return phoneQueue }
        return TVHandoff.Queue(hasPrevious: queueIndex > 0, hasNext: queueIndex + 1 < queue.count, canShuffle: queue.count > 2,
                               shuffled: queueShuffled)
    }

    /// The next song: the album's next one, or the iPhone's next one while an iPhone plays the songs. False at the last
    /// song.
    @discardableResult
    func nextSong() -> Bool {
        guard let song, songsAround.hasNext else { return false }
        step = (1, song.entry, .now)
        if !queue.isEmpty {
            playQueued(at: queueIndex + 1)
        } else if phoneConnected || Self.mock != nil {
            askPhone(.next)
            waitForPhone { [weak self] in _ = self?.playFollowing(at: 0) }
        } else {
            return playFollowing(at: 0)
        }
        return true
    }

    /// Whether the song that plays came from a Next or Previous that left `entry` in the last 10 seconds, and which
    /// way it went. Each step is told once.
    func takeStep(from entry: String?) -> Int? {
        defer { step = nil }
        guard let step, step.from == entry, step.at.timeIntervalSinceNow > -10 else { return nil }
        return step.direction
    }

    /// The way that a Next or Previous from `entry` went, in the last 10 seconds, before Now Playing takes it.
    func pendingStep(from entry: String?) -> Int? {
        guard let step, step.from == entry, step.at.timeIntervalSinceNow > -10 else { return nil }
        return step.direction
    }

    /// Whether a Next or Previous in the last 10 seconds hasn't been told to Now Playing yet, so a new song slides in
    /// instead of fading in.
    var stepping: Bool {
        guard let step else { return false }
        return step.at.timeIntervalSinceNow > -10
    }

    /// The song before. With `restart`, a song that played for more than 3 seconds, or the first song, starts over
    /// instead, as the Previous button of every player does. A swipe on the record goes to the song before and does
    /// nothing on the first one, as on the iPhone.
    @discardableResult
    func previousSong(restart: Bool = true) -> Bool {
        guard song != nil else { return false }
        let hasPrevious = songsAround.hasPrevious
        if restart, heardTime > 3 || !hasPrevious {
            control(.seek, seconds: 0)
            return true
        }
        guard hasPrevious, let entry = song?.entry else { return false }
        step = (-1, entry, .now)
        if queue.isEmpty { askPhone(.previous) } else { playQueued(at: queueIndex - 1) }
        return true
    }

    /// Shuffle, as in CarPlay: the album's other songs come in a smart shuffle, and the first of them plays at once.
    /// Previous goes back to the song that played before. Each press shuffles again, on the TV or on the iPhone that
    /// drives it. A preset gets a new queue instead, which isn't a shuffled order of the one before. False with fewer than
    /// two other songs.
    @discardableResult
    func shuffle() -> Bool {
        guard song != nil, songsAround.canShuffle else { return false }
        if queue.isEmpty {
            onRequest?(.shuffle)
            return true
        }
        let current = queue[queueIndex]
        if let library, let preset = queuePresetID.flatMap({ library.presets.list[$0] }), preset.removed != true {
            let songs = library.newQueue(of: preset, after: current)
            if !songs.isEmpty {
                queue = [current] + songs
                queueInOrder = queue
                queueShuffled = false
                playQueued(at: 1)
                return true
            }
        }
        let others = queue.indices.filter { $0 != queueIndex }.map { queue[$0] }
        var byID = Dictionary(others.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let items = ([current] + others).map { library?.shuffleItem($0) ?? $0.shuffleItem }
        var shuffled = SmartShuffle.order(items, first: current.id).compactMap { byID.removeValue(forKey: $0) }
        shuffled += others.filter { byID[$0.id] != nil }
        queue = [current] + shuffled
        queueShuffled = true
        playQueued(at: 1)
        return true
    }

    // MARK: Like and Dislike

    /// The preset whose queue the TV plays, with Like and Dislike for its songs. Nil while an iPhone hands the songs over.
    var playedPreset: SongPreset? {
        guard song != nil, queue.indices.contains(queueIndex), let preset = queuePresetID.flatMap({ library?.presets.list[$0] }), preset.removed != true
        else { return nil }
        return preset
    }

    /// What was said about the song that plays in its preset.
    var verdict: SongPreset.Verdict.Kind? {
        guard let preset = playedPreset, let sound = library?.presets.sound(of: queue[queueIndex].id) else { return nil }
        return preset.verdict(on: sound)
    }

    /// When Dislike last went on to another song.
    @ObservationIgnored private var excludedAt: Date?

    /// Like or Dislike: a second press takes it back. A disliked song never plays in the preset again. The next song plays at
    /// once, from a new rest of the queue, and Previous still goes back to the songs that played.
    func judge(_ kind: SongPreset.Verdict.Kind) {
        guard let library, let preset = playedPreset else { return }
        // A quick second click would exclude the next song too.
        if let excludedAt, Date.now.timeIntervalSince(excludedAt) < 1 { return }
        let current = queue[queueIndex]
        guard let example = library.example(current) else { return }
        let new = preset.verdict(on: example.sound) == kind ? nil : kind
        library.judge(example, new, in: preset.id)
        guard new == .excluded, let taught = playedPreset else { return }
        excludedAt = .now
        let heard = Array(queue[...queueIndex])
        let rest = library.newQueue(of: taught, after: current, without: Set(heard.map(\.id)))
        if !rest.isEmpty {
            queue = heard + rest
            queueInOrder = queue
            queueShuffled = false
        }
        wantsPlaying = true
        nextSong()
    }

    /// The album plays in its own order again after Shuffle, from the song that plays, on the TV or on the iPhone that
    /// drives it.
    func playInOrder() {
        guard song != nil, songsAround.shuffled else { return }
        if queue.isEmpty {
            onRequest?(.inOrder)
            return
        }
        let current = queue[queueIndex]
        queue = queueInOrder
        queueIndex = queue.firstIndex { $0.id == current.id } ?? 0
        queueShuffled = false
    }

    /// Plays the song at `index` of the queue, picked from the songs on the back of the record.
    func playQueuedSong(at index: Int) {
        guard queue.indices.contains(index), index != queueIndex || song == nil else { return }
        wantsPlaying = true
        playQueued(at: index)
    }

    private func playQueued(at index: Int) {
        guard let library, let mac = library.mac, queue.indices.contains(index) else { return }
        let next = queue[index]
        guard let handed = library.handoff(next) else { return }
        queueIndex = index
        let request = TVHandoff.Play(mac: mac, base: nil, song: handed, position: 0, playing: true, changes: nil)
        // The small cover that the record at the edge showed, until the full one loads, so the record that a swipe
        // brought to the middle keeps its label.
        let full = library.artwork.cached(next)
        begin(request, cover: full ?? library.artwork.cachedThumbnail(next))
        // The songs of a preset count for the albums that list them.
        if let albumID = queueAlbumID ?? library.album(of: handed.entry)?.id { library.countPlay(of: albumID) }
        // The Top Shelf shows the album's cover, also while a song shows its own.
        if next.ownCover == true {
            Task { [artwork = library.artwork] in
                if let image = await artwork.image(for: next.withAlbumCover) { TVShelfStore.coverLoaded(image, of: handed, mac: mac) }
            }
        } else if let full {
            TVShelfStore.coverLoaded(full, of: handed, mac: mac)
        }
        guard full == nil else { return }
        let entry = handed.entry
        Task { [weak self, artwork = library.artwork] in
            let image = await artwork.image(for: next)
            if let image, next.ownCover != true { TVShelfStore.coverLoaded(image, of: handed, mac: mac) }
            guard let self, self.song?.entry == entry, let image else { return }
            self.cover = image
            self.updateNowPlaying()
        }
    }

    private func endQueue() {
        queue = []
        queueInOrder = []
        queueIndex = 0
        queueAlbumID = nil
        queuePresetID = nil
        queueShuffled = false
    }

    // MARK: Waveform

    /// The bins of the song's bars, as many as the iPhone's waveform has.
    private static let waveBins = 4000

    /// Asks the Mac for the song's waveform, which it reads from the file once and keeps.
    private func fetchWave(base: URL, key: String, entry: String) {
        // The Mac keeps no waveform of a recording, which the file gives once it is decoded.
        guard !Self.isRecording(entry) else { return }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return }
        components.path = "/api/waveform"
        components.queryItems = [URLQueryItem(name: "song", value: entry)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: MacReach.keyHeader)
        request.timeoutInterval = 20
        waveTask = Task { [weak self] in
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let answer = try? JSONDecoder().decode(MacWave.self, from: data)
            else { return }
            let bars = await Task.detached(priority: .utility) { answer.bars() }.value
            guard let self, !Task.isCancelled, song?.entry == entry, wave == nil, let bars else { return }
            // Levels of another length belong to another version of the file.
            if duration > 0, abs(answer.duration - duration) > max(2, duration * 0.02) { return }
            waveSpan = answer.duration
            wave = bars
        }
    }

    /// The bars from the file, once the engine decoded it, for a Mac that sent none and for the mock song.
    private func waveFromFile() {
        guard wave == nil else { return }
        let entry = song?.entry
        Task { [weak self] in
            guard let self else { return }
            let bars = await engine.waveform(bins: Self.waveBins)
            guard song?.entry == entry, wave == nil, !bars.isEmpty else { return }
            waveSpan = engine.duration
            wave = bars
        }
    }

    private func endWave() {
        waveTask?.cancel()
        waveTask = nil
        waveSpan = 0
        wave = nil
    }

    // MARK: Instruments

    /// The stems of the song that plays, in the caches. Only the last song's stay, since each takes hundreds of MB.
    static var stemsFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Stems", isDirectory: true)
    }

    /// Has the Mac separate the song's instruments, when an instrument plays at another volume than its own and the
    /// stems aren't there yet.
    private func separateIfNeeded() {
        guard phase == .ready, changes.instrumentsChanged, engine.stems == nil, separation == nil, !stemsFailed,
              let song, let source, !playsRecording else { return }
        let entry = song.entry
        let file = Self.stemsFolder.appendingPathComponent(Self.fileName(mac: source.mac.id, entry: entry) + ".stems")
        if FileManager.default.fileExists(atPath: file.path), adoptStems(file) { return }
        separating = 0
        changed()
        separation = Task { [weak self] in
            await self?.separate(entry, into: file, mac: source.mac, base: source.base)
        }
    }

    private func separate(_ entry: String, into file: URL, mac: MacInfo, base: String?) async {
        let id = separationID
        let current = { [weak self] in self?.separationID == id && self?.song?.entry == entry }
        do {
            guard let route = await macs.route(for: mac, hint: base) else { throw TVStemsFetch.Failure(message: "\(mac.name) not reachable") }
            let fm = FileManager.default
            try? fm.removeItem(at: Self.stemsFolder)
            try fm.createDirectory(at: Self.stemsFolder, withIntermediateDirectories: true)
            _ = try await TVStemsFetch.stems(of: entry, base: route.base, key: mac.key, to: file) { [weak self] value in
                guard let self, current(), abs(value - (separating ?? 0)) >= 0.01 || value >= 1 else { return }
                separating = value
                changed()
            }
            guard current() else { return }
            separation = nil
            separating = nil
            if !adoptStems(file) { throw TVStemsFetch.Failure(message: "The stems belong to another song") }
            changed()
        } catch {
            guard current(), !(error is CancellationError) else { return }
            log.error("the instruments weren't separated: \(error.localizedDescription, privacy: .public)")
            separation = nil
            separating = nil
            stemsFailed = true
            changed()
        }
    }

    /// Plays the instruments from a stems file of the song. False for a file that can't be read or belongs to another
    /// version of the song.
    private func adoptStems(_ file: URL) -> Bool {
        guard let opened = try? StemsCacheFile(opening: file) else { return false }
        let stems = TVStems(file: opened)
        guard engine.useStems(stems) else { return false }
        Task.detached(priority: .userInitiated) { [position] in stems.prefetch(from: position) }
        return true
    }

    private func endSeparation() {
        separationID += 1
        separation?.cancel()
        separation = nil
        separating = nil
        stemsFailed = false
    }

    // MARK: Levels

    /// The levels are read about 30 times a second while the song is heard, and after it stops until they fall to 0.
    private func startLevels() {
        guard levelClock == nil, playing || !levels.isZero else { return }
        levelsAt = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in self?.measureLevels() }
        }
        RunLoop.main.add(timer, forMode: .common)
        levelClock = timer
    }

    private func measureLevels() {
        let now = Date()
        let seconds = Float(min(0.2, max(0.001, now.timeIntervalSince(levelsAt))))
        levelsAt = now
        let delay = Int(engine.outputLatency * engineRate)
        let next = analysis.next(meter: engine.meter, heard: playing, delay: delay, seconds: seconds)
        // A reading that moves no value by more than a fifth of a percent isn't worth drawing again.
        if next.distance(to: levels) > 0.002 || next.isZero != levels.isZero { levels = next }
        if !playing, next.isZero {
            levelClock?.invalidate()
            levelClock = nil
        }
    }

    // MARK: Mock

    /// `--mock-now-playing` shows Now Playing without an iPhone or a Mac, for screenshots in the simulator: a song named
    /// Night Ferry, made up of chords, a bass line and drums, plays through the engine, so the record turns and the
    /// levels move. `--mock-now-playing=<path>` plays the audio file at that path instead, under its own name.
    ///
    /// With it, `--mock-key=2`, `--mock-tempo=0.9` and `--mock-loop=4-12` play the song with those changes, as if an
    /// iPhone had made them, `--mock-volumes=vocals:0,bass:1.3` plays the instruments at those volumes,
    /// `--mock-stems=separating` or `--mock-stems=failed` shows the instruments' status, and `--mock-lyrics` shows
    /// made-up lyrics that scroll with the song. `--mock-details=<file>` names the song at the path from a JSON file with
    /// its title, artist, album, key and bpm, and shows the lyrics in it with their times once Lyrics is picked, or at once
    /// with `--mock-lyrics`. `--mock-seek=84` starts the song at that second. TVPlayer+Remote.swift has the flags of the Siri Remote's controls.
    static let mock: String? = argument("--mock-now-playing")

    static func argument(_ name: String) -> String? {
        ProcessInfo.processInfo.arguments.lazy.compactMap { argument -> String? in
            if argument == name { return "" }
            return argument.hasPrefix(name + "=") ? String(argument.dropFirst(name.count + 1)) : nil
        }.first
    }

    private static var mockChanges: TVHandoff.Changes {
        var changes = TVHandoff.Changes()
        if let key = argument("--mock-key").flatMap(Int.init) { changes.semitones = key }
        if let tempo = argument("--mock-tempo").flatMap(Double.init) { changes.speed = tempo }
        if let loop = argument("--mock-loop")?.split(separator: "-").compactMap({ Double($0) }), loop.count == 2 { changes.loop = loop }
        for part in argument("--mock-volumes")?.split(separator: ",") ?? [] {
            let pair = part.split(separator: ":")
            guard pair.count == 2, let stem = Stem.allCases.first(where: { $0.name.lowercased() == pair[0].lowercased() }),
                  let volume = Float(pair[1]) else { continue }
            changes.setVolume(volume, of: stem)
        }
        return changes
    }

    /// As the iPhone of `--mock-phone-list` answers Next and Previous: the song after or before in its list plays, once
    /// the time that an iPhone takes to hand a song over has passed (`--mock-phone-delay`, 0.5 seconds unless given).
    func mockPhoneAnswers(_ request: TVHandoff.Request) -> Bool {
        guard Self.mock != nil, let songs = phoneQueue.songs, let song else { return false }
        let way = switch request {
        case .next: 1
        case .previous: -1
        default: 0
        }
        guard way != 0 else { return false }
        let index = listedIndex + way
        guard songs.indices.contains(index) else { return true }
        let delay = Self.argument("--mock-phone-delay").flatMap(Double.init) ?? 0.5
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self else { return }
            let listed = songs[index]
            phoneQueue.index = index
            phoneQueue.hasPrevious = index > 0
            phoneQueue.hasNext = index + 1 < songs.count
            leftBehind = (song, cover)
            self.song = TVHandoff.Song(entry: "mock:\(listed.id)", title: listed.title, artist: listed.artist, album: listed.album,
                                       duration: listed.duration, ext: nil, key: song.key, bpm: song.bpm)
        }
        return true
    }

    /// The file of `--mock-details`.
    private struct MockDetails: Decodable {
        struct Line: Decodable {
            let time: TimeInterval
            let text: String
        }

        let title: String
        let artist: String
        let album: String
        let key: String?
        let bpm: Double?
        let lyrics: [Line]?
    }

    private func startMock(_ path: String) {
        let file = path.isEmpty ? nil : URL(fileURLWithPath: path)
        let title = file?.deletingPathExtension().lastPathComponent ?? "Night Ferry"
        song = TVHandoff.Song(entry: "mock", title: title, artist: file == nil ? "Fen Ashby" : "", album: file == nil ? "Harbour Lights" : "",
                              duration: 0, ext: file?.pathExtension, key: file == nil ? MusicKey(tonic: 0, minor: false) : nil,
                              bpm: file == nil ? 96 : nil)
        cover = Self.argument("--mock-cover").flatMap { UIImage(contentsOfFile: $0) } ?? Self.mockCover()
        if let data = Self.argument("--mock-details").flatMap({ FileManager.default.contents(atPath: $0) }),
           let details = try? JSONDecoder().decode(MockDetails.self, from: data) {
            song = TVHandoff.Song(entry: "mock", title: details.title, artist: details.artist, album: details.album, duration: 0,
                                  ext: file?.pathExtension, key: details.key.flatMap(MusicKey.init), bpm: details.bpm)
            if let lines = details.lyrics {
                lyrics = TVHandoff.Lyrics(entry: "mock", lines: lines.map { LyricLine(time: $0.time, text: $0.text) })
            }
        }
        macName = "MacBook Pro"
        changes = Self.mockChanges
        speed = max(0.5, min(1.5, changes.speed))
        if Self.argument("--mock-lyrics") != nil, lyrics == nil {
            let words = ["Lanterns on the water", "Rope against the pier", "Every light behind us", "Fading as we steer", "",
                         "Hold the rail and listen", "Engines hum below", "Night ferry, carry me home"]
            lyrics = TVHandoff.Lyrics(entry: "mock", lines: words.enumerated().map { LyricLine(time: Double($0.offset) * 2.5, text: $0.element) })
        }
        switch Self.argument("--mock-stems") {
        case "separating": separating = 0.42
        case "failed": stemsFailed = true
        default: break
        }
        remoteMocks()
        wantsPlaying = true
        phase = .loading
        load = Task { [weak self] in
            let url: URL
            if let file {
                url = file
            } else {
                guard let made = await Task.detached(priority: .userInitiated, operation: { TVMockSong.make() }).value else { return }
                url = made
            }
            await self?.start(url)
            if let time = Self.argument("--mock-seek").flatMap(Double.init) { self?.engine.seek(to: time) }
            self?.runRemoteTest()
        }
    }

    /// A muted cover for the mock: dusk over a sea, with a low sun.
    private static func mockCover() -> UIImage {
        let side = 600.0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let cg = context.cgContext
            let colors = [UIColor(red: 0.29, green: 0.32, blue: 0.38, alpha: 1).cgColor, UIColor(red: 0.62, green: 0.52, blue: 0.47, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: side * 0.62), options: [.drawsAfterEndLocation])
            }
            UIColor(red: 0.86, green: 0.74, blue: 0.6, alpha: 1).setFill()
            cg.fillEllipse(in: CGRect(x: side * 0.36, y: side * 0.4, width: side * 0.28, height: side * 0.28))
            UIColor(red: 0.18, green: 0.22, blue: 0.27, alpha: 1).setFill()
            cg.fill(CGRect(x: 0, y: side * 0.62, width: side, height: side * 0.38))
        }
    }

    // MARK: Now Playing

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.control(.play) }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.control(.pause) }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlay() }
            return .success
        }
        // The skip buttons that the TV's Control Center and the iPhone's Apple TV Remote show, as the clicks on the left
        // and the right of the touch surface.
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.preferredIntervals = [10]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skip(by: -10) }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skip(by: 10) }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.control(.seek, seconds: event.positionTime) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let song else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist,
            MPMediaItemPropertyAlbumTitle: song.album,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentPosition,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? speed : 0.0,
        ]
        if let cover {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}

/// A download with its progress, which the async download of URLSession doesn't report.
enum TVDownload {
    private final class Box: @unchecked Sendable {
        var task: URLSessionDownloadTask?
        var observation: NSKeyValueObservation?
    }

    /// The downloaded file, in the temporary folder. `progress` gets the part that arrived, on the main actor.
    static func file(for request: URLRequest, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let task = URLSession.shared.downloadTask(with: request) { temporary, response, error in
                    box.observation = nil
                    if let error { return continuation.resume(throwing: error) }
                    guard let temporary, (response as? HTTPURLResponse)?.statusCode == 200 else {
                        return continuation.resume(throwing: URLError(.badServerResponse))
                    }
                    // The system removes the temporary file once this block returns.
                    let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    do {
                        try FileManager.default.moveItem(at: temporary, to: kept)
                        continuation.resume(returning: kept)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                box.task = task
                box.observation = task.progress.observe(\.fractionCompleted) { value, _ in
                    let fraction = value.fractionCompleted
                    Task { @MainActor in progress(fraction) }
                }
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}

extension TVHandoff.Listed {
    /// The song as the TV's views take it. A song of a Mac keeps the Mac's id of it, for its cover.
    var song: Song {
        let source: SongSource = if let macID, let macSong { .mac(macID: macID, songID: macSong) } else { .local(path: "") }
        return Song(id: id, source: source, title: title, artist: artist, album: album, trackNumber: trackNumber, discNumber: 1,
                    duration: duration, size: 0, key: nil, bpm: nil, melodyLow: nil, melodyHigh: nil, contentHash: nil,
                    untagged: false, albumFromFolder: false, downloadedAlone: false)
    }
}
