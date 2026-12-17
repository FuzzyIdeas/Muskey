import AVFoundation
import os
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Tour")

/// The song that the tour plays, on a model of its own, so that the key ring, the tempo, the instruments and the lyrics
/// of its cards work as they do in the player.
///
/// The song comes with the app in the `TourDemo` folder: the mix, each stem and the cover, with a `tour-demo.json` that
/// names the song and holds its timed lyrics. The stems are put in place as the song starts, so muting an instrument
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

        let title: String
        let artist: String
        let album: String
        let key: String?
        let bpm: Double?
        let lyrics: [Line]
        /// Seconds: where the tour starts the song, at its first sung line, and how long the whole song is.
        let start: Double?
        let duration: Double?
    }

    let model: AppModel
    let ui = PlayerUI()
    let song: Song
    let cover: UIImage?
    /// The song plays with sound, from the files that came with the app.
    let live: Bool
    /// The made-up albums of the Gestures and Albums cards, on a silent model of their own.
    let shelf: TourShelf
    /// How far the person got through the Lyrics card's rows.
    let lyricsRows = TourChecklistProgress(count: TourLyricsPiece.Move.allCases.count)
    private(set) var loaded = false

    private let mix: URL?
    private let folder: URL
    private let defaults: UserDefaults?
    private var stemsTask: Task<Void, Never>?
    private static let suite = "com.lowtechguys.Muskey.tour"

    init() {
        let info = Self.info
        let mix = Bundle.main.url(forResource: "tour-demo-mix", withExtension: "m4a")
        live = info != nil && mix != nil && !SongsTestProbe.enabled
        self.mix = live ? mix : nil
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
        // The instruments' levels only move while the dock is open.
        model.dockOpen = true

        let lines = info?.lyrics.map { LyricLine(time: $0.time, text: $0.text) } ?? MockServices.lyrics
        song = Song(id: "tour-demo", source: .local(path: "tour-demo.m4a"), title: info?.title ?? "Paper Lanterns",
                    artist: info?.artist ?? "Muskey", album: info?.album ?? "Tour", trackNumber: 1, discNumber: 1,
                    duration: info?.duration ?? lines.last.map { $0.time + 4 } ?? 30, size: 0, key: info?.key ?? "Am", bpm: info?.bpm ?? 92)
        model.lyrics = .ready(lines: lines, credit: nil, estimated: false)
        // Decoded once here: an image read from a JPEG file stays compressed, and the record's label, which is drawn again
        // on every frame while it turns, would decode it again each time on the main thread.
        let image = Bundle.main.url(forResource: "tour-demo-cover", withExtension: "jpg")
            .flatMap { UIImage(contentsOfFile: $0.path) }
            .map { $0.preparingForDisplay() ?? $0 }
        cover = (live ? image : nil) ?? SongsEmpty.cover
        shelf = TourShelf(demo: live ? song : nil, demoCover: cover)
        ui.cover = cover
        ui.glow = cover?.glowColors()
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
        player.demoHolds = true
        await player.play(song, context: .single)
        // The whole song comes with the app: the tour starts it where the singing starts, and plays it again from
        // the top when it ends, so it never stops while a card is up.
        player.repeatSong = true
        if live, let start = Self.info?.start, start > 0 { player.seek(to: start) }
        player.demoHolds = false
        if live {
            putStems()
        } else {
            // The silent engine says that the stems are there after a moment.
            player.engine.separateStems()
        }
    }

    /// Plays the song, from where it paused.
    func start() async {
        await prepare()
        if !player.isPlaying { player.togglePlay() }
        spin()
    }

    func pause() {
        guard loaded, player.isPlaying else { return }
        player.togglePlay()
        spin()
    }

    /// Keeps the record turning with the song, as the player face does.
    func spin() {
        ui.spin.set(playing: player.isPlaying, rate: player.speed)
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
        guard let mix, let engine = player.engine as? LiveEngine else { return }
        let target = folder.appending(path: "tour-demo.stems")
        stemsTask = Task { [weak self] in
            let written = await Task.detached(priority: .userInitiated) { Self.writeStems(mix: mix, to: target) }.value
            guard let self, !Task.isCancelled, written else { return }
            engine.useStems(at: target)
            player.refresh()
        }
    }

    /// The stem files, in the order of the stems file: `tour-demo-bass.m4a` and so on.
    private nonisolated static func stemURL(_ stem: Stem) -> URL? {
        Bundle.main.url(forResource: "tour-demo-\(String(describing: stem))", withExtension: "m4a")
    }

    private nonisolated static func writeStems(mix: URL, to target: URL) -> Bool {
        do {
            // The stems file holds as many frames as the song has at the engine's rate, whatever the mix's rate. A
            // stem at another rate is left out, and stays silent.
            let mixFile = try AVAudioFile(forReading: mix)
            let frames = Int((Double(mixFile.length) * engineRate / mixFile.processingFormat.sampleRate).rounded())
            let file = try StemsCacheFile(creating: target, frames: frames)
            for stem in Stem.allCases {
                // A missing stem stays silent.
                guard let url = stemURL(stem) else { continue }
                let source = try AVAudioFile(forReading: url)
                guard source.processingFormat.sampleRate == engineRate,
                      let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 65536) else {
                    log.error("tour: the \(String(describing: stem), privacy: .public) stem isn't at \(Int(engineRate)) Hz")
                    continue
                }
                // A stem can end a few frames before the mix, and reading past its end throws.
                let length = min(frames, Int(source.length))
                var at = 0
                while at < length {
                    try source.read(into: buffer, frameCount: AVAudioFrameCount(min(65536, length - at)))
                    let count = Int(buffer.frameLength)
                    guard count > 0, let channels = buffer.floatChannelData else { break }
                    let stereo = buffer.format.channelCount > 1
                    file.write(channels[0], count: count, stem: stem.rawValue, channel: 0, at: at)
                    file.write(channels[stereo ? 1 : 0], count: count, stem: stem.rawValue, channel: 1, at: at)
                    at += count
                }
            }
            try file.finish()
            return true
        } catch {
            log.error("tour: the stems couldn't be written: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
