import AVFoundation
import os
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Tour")

/// The song that the tour plays, on a model of its own, so that the key ring, the tempo, the instruments, the lyrics and
/// the record's gestures of its cards work as they do in the player.
///
/// The song comes with the app in the `TourDemo` folder: the mix, each stem, the cover and the first seconds of the
/// next song on its album, with a `tour-demo.json` that names both songs and holds the timed lyrics. The stems are put in place as the song starts, so muting an instrument
/// works at once, without a separation model. Without that folder, or in a test, a silent engine stands in for the
/// song, and the cards still answer every tap.
///
/// The demo leaves nothing behind: its player adds nothing to Recents, the Queue or the song's memory, it has no Now
/// Playing or CarPlay entry, and its settings, memory and stems live in a temporary folder that `stop` removes.
@MainActor @Observable
final class TourDemo {
    /// What `tour-demo.json` holds.
    struct Info: Decodable {
        struct Line: Decodable {
            let time: Double
            let text: String
        }

        /// The song after it on the album, which a slide left plays on the Gestures card. Its first seconds come with the
        /// app as `tour-demo-next`.
        struct Next: Decodable {
            let title: String
            let key: String?
            let bpm: Double?
            let duration: Double?
        }

        let title: String
        let artist: String
        let album: String
        let key: String?
        let bpm: Double?
        let lyrics: [Line]
        /// Seconds: how long the whole song is.
        let duration: Double?
        let next: Next?
    }

    let model: AppModel
    let ui = PlayerUI()
    let song: Song
    /// The song after it on the album, which a slide left on the Gestures card's record plays.
    let next: Song
    let cover: UIImage?
    /// The song plays with sound, from the files that came with the app.
    let live: Bool
    /// The Gestures card's record: the song that the other cards play, with a player face of its own.
    let gesturesUI = PlayerUI()
    /// The made-up albums of the Albums card, on a silent model of their own.
    let shelf: TourShelf
    /// How far the person got through the Gestures card's rows.
    let gestureRows = TourChecklistProgress(count: TourGesturesPiece.Move.allCases.count)
    /// How far the person got through the Lyrics card's rows.
    let lyricsRows = TourChecklistProgress(count: TourLyricsPiece.Move.allCases.count)
    private(set) var loaded = false

    private let mix: URL?
    private let nextFile: URL?
    private let folder: URL
    private let defaults: UserDefaults?
    private var stemsTask: Task<Void, Never>?
    /// The stems file once it is written. The song gets its stems again after the Gestures card played the next song.
    private var stemsFile: URL?
    private static let suite = "com.lowtechguys.Muskey.tour"

    init() {
        let info = Self.info
        let mix = Self.resource("tour-demo-mix")
        live = info != nil && mix != nil && !SongsTestProbe.enabled
        self.mix = live ? mix : nil
        nextFile = live ? Self.resource("tour-demo-next") : nil
        folder = FileManager.default.temporaryDirectory.appending(path: "TourDemo", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: Self.suite)
        defaults?.removePersistentDomain(forName: Self.suite)
        self.defaults = defaults

        let engine: AudioEngine
        if live {
            let liveEngine = LiveEngine()
            liveEngine.stemsKey = { "tour-demo" }
            liveEngine.shownSong = { "tour-demo" }
            liveEngine.modelLocation = { _ in nil }
            engine = liveEngine
        } else {
            engine = MockEngine()
        }
        model = AppModel(engine: engine, mac: nil, lyrics: nil, analyzer: nil,
                         settings: defaults.map { AppSettings(defaults: $0) },
                         memory: SongMemoryStore(url: folder.appending(path: "memory.json")),
                         voice: MyVoice(url: folder.appending(path: "voice.json")),
                         library: Library(transient: true))
        // A scratch on the backdrop would play a random album, and the tour has one song.
        model.settings.scratchToShuffle = false
        // The instruments' levels only move while the dock is open.
        model.dockOpen = true

        let lines = info?.lyrics.map { LyricLine(time: $0.time, text: $0.text) } ?? MockServices.lyrics
        var song = Song(id: "tour-demo", source: .local(path: "tour-demo.m4a"), title: info?.title ?? "Paper Lanterns",
                        artist: info?.artist ?? "Muskey", album: info?.album ?? "Tour", trackNumber: 1, discNumber: 1,
                        duration: info?.duration ?? lines.last.map { $0.time + 4 } ?? 30, size: 0, key: info?.key ?? "Am", bpm: info?.bpm ?? 92)
        var next = Song(id: "tour-demo-next", source: .local(path: "tour-demo-next.m4a"), title: info?.next?.title ?? "Salt and Cedar",
                        artist: song.artist, album: song.album, trackNumber: 2, discNumber: 1, duration: info?.next?.duration ?? 30,
                        size: 0, key: info?.next?.key ?? "C#m", bpm: info?.next?.bpm ?? 104)
        // An album of one or two songs would go on its artist's Singles, and the track list shows its album.
        song.shelfMark = .album
        next.shelfMark = .album
        self.song = song
        self.next = next
        model.lyrics = .ready(lines: lines, credit: nil, estimated: false)
        // Decoded once here: an image read from a JPEG file stays compressed, and the record's label, which is drawn again
        // on every frame while it turns, would decode it again each time on the main thread.
        let image = Bundle.main.url(forResource: "tour-demo-cover", withExtension: "jpg")
            .flatMap { UIImage(contentsOfFile: $0.path) }
            .map { $0.preparingForDisplay() ?? $0 }
        cover = (live ? image : nil) ?? SongsEmpty.cover
        shelf = TourShelf(demo: live ? [song, next] : [], demoCover: cover)
        ui.cover = cover
        ui.glow = cover?.glowColors()
        // Both songs are on one album, so the Gestures card's record keeps its cover after a skip.
        gesturesUI.cover = cover
        gesturesUI.glow = ui.glow
        gesturesUI.slideOpensLyrics = false
    }

    private static var info: Info? {
        guard let url = Bundle.main.url(forResource: "tour-demo", withExtension: "json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Info.self, from: data)
    }

    var player: Player { model.player }

    /// Loads the song without playing it and puts its stems in place, once.
    func prepare() async {
        guard !loaded else { return }
        loaded = true
        player.demoFile = mix ?? URL(filePath: "/tour-demo.m4a")
        if let nextFile { player.demoFiles = [next.id: nextFile] }
        player.demoNext = [next.id: song]
        offerNext(false)
        player.demoHolds = true
        // The whole song comes with the app. The tour's player plays a song again from the top when it ends, so it
        // never stops while a card is up, without the repeat glyph on the record.
        await player.play(song, context: albumContext)
        player.demoHolds = false
        if live {
            putStems()
        } else {
            // The silent engine says that the stems are there after a moment.
            player.engine.separateStems()
        }
    }

    /// Plays the song from where it paused. On the Gestures card the album's next song is there for a slide left. The
    /// other cards play the tour's song with its stems, from the top if the Gestures card moved on to the next song.
    /// Record was pressed on the Recordings card: the song stopped there, and that card and the ones after it stay
    /// silent.
    private(set) var recorded = false

    /// Whether the song plays on a card: on every card after Welcome, until Record is pressed.
    func plays(on page: TourPage) -> Bool {
        guard page != .welcome else { return false }
        guard recorded, let at = TourPage.allCases.firstIndex(of: page),
              let recordings = TourPage.allCases.firstIndex(of: .recordings) else { return true }
        return at < recordings
    }

    func start(for page: TourPage) async {
        await prepare()
        switch page {
        case .gestures:
            // A record that went to the last song from its track list, before the slide left was done, starts the
            // album again.
            if gestureRows.done == 0, player.song?.id == next.id { await player.play(song, context: albumContext) }
            offerNext(true)
        case .albums, .recordings, .songs, .models:
            // The cards after Gestures don't use the song, so the next song plays on until it ends into the song.
            break
        default:
            offerNext(false)
            if player.song?.id != song.id { await player.play(song, context: albumContext) }
            if player.stemsState == .none { placeStems() }
        }
        // The lyrics were set before their song, which the timing of their lines belongs to.
        model.refreshLyricsShift()
        if !player.isPlaying { player.togglePlay() }
        spin()
    }

    /// Record was pressed on the Recordings card: the song stops, and stays stopped from that card on.
    func recordPressed() {
        recorded = true
        pause()
    }

    func pause() {
        guard loaded, player.isPlaying else { return }
        player.togglePlay()
        spin()
    }

    /// Keeps the records turning with the song, as the player face does.
    func spin() {
        ui.spin.set(playing: player.isPlaying, rate: player.speed)
        gesturesUI.spin.set(playing: player.isPlaying, rate: player.speed)
    }

    /// Whether the song `id` comes right after the song `before` on the album, as a skip plays it.
    func isNext(_ id: String?, after before: String?) -> Bool {
        before == song.id && id == next.id
    }

    // MARK: Album

    /// The album of the song, which the record's skips and its track list go through.
    private var albumContext: PlaybackContext {
        model.library.album(of: song).map { .album(id: $0.id) } ?? .single
    }

    /// Only the Gestures card's record has the next song to skip to: the record of the other cards stays on the
    /// song. Without the next song's file, the song that came with the app is the whole album.
    private func offerNext(_ on: Bool) {
        let songs = on && (!live || nextFile != nil) ? [song, next] : [song]
        if model.library.localSongs.map(\.id) != songs.map(\.id) { model.library.localSongs = songs }
    }

    /// Ends the song and removes everything that the demo wrote.
    func stop() {
        stemsTask?.cancel()
        if loaded, player.isPlaying { player.togglePlay() }
        (player.engine as? LiveEngine)?.shutDownForGood()
        try? FileManager.default.removeItem(at: folder)
        defaults?.removePersistentDomain(forName: Self.suite)
        shelf.stop()
    }

    // MARK: Stems

    /// Decodes the stems that came with the app into a stems file, which the engine plays at once.
    private func putStems() {
        guard let mix, player.engine is LiveEngine else { return }
        let target = folder.appending(path: "tour-demo.stems")
        stemsTask = Task { [weak self] in
            let written = await Task.detached(priority: .userInitiated) { Self.writeStems(mix: mix, to: target) }.value
            guard let self, !Task.isCancelled, written else { return }
            stemsFile = target
            placeStems()
        }
    }

    /// Gives the song its stems, also after the Gestures card loaded the next song and the engine let go of them. The
    /// stems of the song never go on the next one, which is shorter.
    private func placeStems() {
        guard player.song?.id == song.id else { return }
        if live {
            guard let stemsFile, let engine = player.engine as? LiveEngine else { return }
            engine.useStems(at: stemsFile)
            player.refresh()
        } else {
            player.engine.separateStems()
        }
    }

    /// A file of the song that came with the app: Opus in a CAF file, or AAC in an older folder.
    nonisolated static func resource(_ name: String) -> URL? {
        ["caf", "m4a"].lazy.compactMap { Bundle.main.url(forResource: name, withExtension: $0) }.first
    }

    /// The stem files, in the order of the stems file: `tour-demo-bass.caf` and so on.
    private nonisolated static func stemURL(_ stem: Stem) -> URL? {
        resource("tour-demo-\(String(describing: stem))")
    }

    private nonisolated static func writeStems(mix: URL, to target: URL) -> Bool {
        do {
            // The stems file holds as many frames as the song has at the engine's rate, whatever the mix's rate.
            let mixFile = try AVAudioFile(forReading: mix)
            let frames = Int((Double(mixFile.length) * engineRate / mixFile.processingFormat.sampleRate).rounded())
            let file = try StemsCacheFile(creating: target, frames: frames)
            // A missing stem, or one that can't be read, stays silent. Each stem writes its own planes of the file,
            // so they are decoded side by side.
            let stems = Stem.live.compactMap { stem in stemURL(stem).map { (stem, $0) } }
            DispatchQueue.concurrentPerform(iterations: stems.count) { i in
                let (stem, url) = stems[i]
                do {
                    try writeStem(stem, from: url, into: file)
                } catch {
                    log.error("tour: the \(String(describing: stem), privacy: .public) stem couldn't be read: \(error.localizedDescription, privacy: .public)")
                }
            }
            try file.finish()
            return true
        } catch {
            log.error("tour: the stems couldn't be written: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Decodes one stem into the stems file at the engine's rate. Opus always decodes at 48 kHz, and a converter takes
    /// it to 44.1 kHz; its priming keeps the stem in time with the mix, which the player converts the same way.
    private nonisolated static func writeStem(_ stem: Stem, from url: URL, into file: StemsCacheFile) throws {
        let source = try AVAudioFile(forReading: url)
        let inFormat = source.processingFormat
        let chunk: AVAudioFrameCount = 32768
        guard let input = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk) else { throw CocoaError(.fileReadUnknown) }
        var at = 0

        func take(_ buffer: AVAudioPCMBuffer) {
            guard let channels = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            let stereo = buffer.format.channelCount > 1
            file.write(channels[0], count: count, stem: stem.rawValue, channel: 0, at: at)
            file.write(channels[stereo ? 1 : 0], count: count, stem: stem.rawValue, channel: 1, at: at)
            at += count
        }

        /// The next chunk of the stem, or an empty buffer at its end: reading past the end throws.
        func readChunk() throws {
            let left = source.length - source.framePosition
            if left > 0 {
                try source.read(into: input, frameCount: AVAudioFrameCount(min(Int64(chunk), left)))
            } else {
                input.frameLength = 0
            }
        }

        if inFormat.sampleRate == engineRate {
            while at < file.frames {
                try readChunk()
                guard input.frameLength > 0 else { break }
                take(input)
            }
            return
        }

        guard let outFormat = AVAudioFormat(standardFormatWithSampleRate: engineRate, channels: min(inFormat.channelCount, 2)),
              let converter = AVAudioConverter(from: inFormat, to: outFormat),
              let output = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(Double(chunk) * engineRate / inFormat.sampleRate) + 1024)
        else { throw CocoaError(.fileReadUnknown) }
        converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
        var ended = false
        var readError: Error?
        while at < file.frames {
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, outStatus in
                if !ended {
                    do { try readChunk() } catch { readError = error }
                    ended = input.frameLength == 0
                }
                outStatus.pointee = ended ? .endOfStream : .haveData
                return ended ? nil : input
            }
            if let readError { throw readError }
            if status == .error { throw conversionError ?? CocoaError(.fileReadUnknown) }
            take(output)
            if status == .endOfStream || (ended && output.frameLength == 0) { break }
        }
    }
}
