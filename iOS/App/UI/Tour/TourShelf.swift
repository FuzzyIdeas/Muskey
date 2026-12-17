import SwiftUI

/// Songs of a made-up album, for the cards that show more than the demo song.
struct TourAlbum {
    let title: String
    let artist: String
    let songs: [String]

    static let shelf: [TourAlbum] = [
        TourAlbum(title: "Low Tide", artist: "Ada Vale", songs: ["Paper Lanterns", "Salt and Cedar", "Northbound", "Glass Orchard"]),
        TourAlbum(title: "Field Notes", artist: "The Wending", songs: ["Copper Sky", "Small Hours", "Wireless"]),
        TourAlbum(title: "Quiet Engines", artist: "Mira Os", songs: ["Harbour Lights", "Night Ferry", "Signal Fires"]),
        TourAlbum(title: "Slow Rivers", artist: "June Harlow", songs: ["Morning Static", "Wide Water", "Lantern Road"]),
        TourAlbum(title: "Paper Moons", artist: "Ola Brandt", songs: ["Half Light", "Tin Roof", "Long Way Home"]),
        TourAlbum(title: "Night Drive", artist: "The Wending", songs: ["Exit Lights", "Sodium", "Overpass"]),
    ]
}

/// The made-up albums of the Gestures and Albums cards, in a library of their own on a silent model, so that the
/// player's record, its track list and the vinyl cabinet work on them as they do in the app. The demo song's album
/// leads the vinyl cabinet when the song came with the app.
///
/// Nothing reaches the app's library or its player. The library is transient, so Recents, the Queue and the top shelf
/// stay in memory. Every song plays the same silent stand-in, which keeps no memory of the song (`Player.demoFile`).
/// The covers are drawn for the tour and kept in memory, and the settings, memory and voice range live in a temporary
/// folder that `stop` removes.
@MainActor @Observable
final class TourShelf {
    let model: AppModel
    let ui = PlayerUI()
    let state: SongsState
    /// The albums of the vinyl cabinet, in the order that it stands them.
    let albums: [Album]
    /// The album whose songs the Gestures card's record skips through and its disc lists.
    let gestures: Album?
    /// How many of the Gestures card's gestures were made, in order, and how many of its rows show. A row shows a
    /// moment after the gesture before it ticks.
    var gesturesDone = 0
    var gesturesShown = 1
    /// Every album has its cover. The vinyl cabinet waits for it, since a sleeve that found no cover doesn't ask again.
    private(set) var covered = false

    /// A song of each album, with the cover that its album gets.
    @ObservationIgnored private var covers: [(song: Song, draw: () -> UIImage?)] = []
    @ObservationIgnored private var prepared = false
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var turning = false
    private let folder: URL
    private let defaults: UserDefaults?
    private static let suite = "com.lowtechguys.Muskey.tour-shelf"

    init(demo: Song?, demoCover: UIImage?) {
        folder = FileManager.default.temporaryDirectory.appending(path: "TourShelf", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: Self.suite)
        defaults?.removePersistentDomain(forName: Self.suite)
        self.defaults = defaults
        model = AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil,
                         settings: defaults.map { AppSettings(defaults: $0) },
                         memory: SongMemoryStore(url: folder.appending(path: "memory.json")),
                         voice: MyVoice(url: folder.appending(path: "voice.json")),
                         library: Library(transient: true))
        model.player.demoFile = URL(filePath: "/tour-shelf.m4a")
        // A song loads without playing until the Gestures card shows (`turn`).
        model.player.demoHolds = true
        // The tour's songs face: a tap that plays an album turns it to the player, which the Albums card watches for.
        model.face = .songs
        ui.slideOpensLyrics = false
        state = SongsState(model: model)

        var songs: [Song] = []
        var covers: [(song: Song, draw: () -> UIImage?)] = []
        if let demo {
            var song = demo
            song.id = "tour:demo"
            song.source = .local(path: "Tour/demo.m4a")
            // The only song of its album would go on its artist's Singles, and the vinyl cabinet shows it as its album.
            song.shelfMark = .album
            songs.append(song)
            covers.append((song, { demoCover }))
        }
        let keys = ["Am", "C", "Em", "G", "D", "F", "Bm", "E", "Dm", "A"]
        var count = 0
        for album in TourAlbum.shelf {
            for (i, title) in album.songs.enumerated() {
                let song = Song(id: "tour:\(album.title)/\(i + 1)", source: .local(path: "Tour/\(album.title)/\(i + 1) \(title).m4a"),
                                title: title, artist: album.artist, album: album.title, trackNumber: i + 1, discNumber: 1,
                                duration: Double(168 + count * 37 % 110), size: 0, key: keys[count % keys.count],
                                bpm: Double(76 + count * 13 % 64))
                if i == 0 { covers.append((song, { MockCovers.cover(for: album.title, side: 300) })) }
                songs.append(song)
                count += 1
            }
        }
        let library = model.library
        library.localSongs = songs
        let albums = covers.compactMap { library.album(of: $0.song) }
        self.albums = albums
        gestures = albums.first { $0.title == TourAlbum.shelf[0].title }
        self.covers = covers
    }

    var player: Player { model.player }

    /// Draws the covers and loads the Gestures card's first song, once. The cards beside the one shown ask for it, so
    /// it is done by the time either card shows.
    func prepare() async {
        guard !prepared else { return }
        prepared = true
        // One cover at a time, between frames, since a card is sliding in meanwhile.
        for (song, draw) in covers {
            if let image = draw() { model.artwork.give(image, for: song) }
            await Task.yield()
        }
        covers = []
        covered = true
        guard let gestures, let first = gestures.songs.first else { return }
        await player.play(first, context: .album(id: gestures.id))
        loaded = true
        turn(turning)
    }

    /// The Gestures card's record turns while the card shows, as a record that plays does, and stands still otherwise.
    /// A song that starts meanwhile, after a tap on an album, waits the same way.
    func turn(_ on: Bool) {
        turning = on
        player.demoHolds = !on
        guard loaded else { return }
        if on, let gestures, let first = gestures.songs.first,
           !gestures.songs.contains(where: { $0.id == player.song?.id }) || (gesturesDone == 0 && !player.hasNext) {
            // A tap on an album of the Albums card plays it on this model too. The record comes back to its album, where
            // a slide left has a song to skip to.
            Task { await player.play(first, context: .album(id: gestures.id)) }
            return
        }
        if player.isPlaying != on { player.togglePlay() }
    }

    /// Whether the song `id` comes right after the song `before` on the Gestures card's album, as a skip plays it.
    func isNext(_ id: String?, after before: String?) -> Bool {
        guard let songs = gestures?.songs, let i = songs.firstIndex(where: { $0.id == before }), i + 1 < songs.count else { return false }
        return songs[i + 1].id == id
    }

    /// Keeps the record turning with the song, as the player face does.
    func spin() {
        ui.spin.set(playing: player.isPlaying, rate: player.speed)
    }

    /// A new song on the record: its cover and its glow, as the player face loads them.
    func songChanged() async {
        ui.songChanged()
        guard let song = player.song else { return }
        let image = await model.artwork.image(for: song)
        guard player.song?.id == song.id else { return }
        // After a skip, the record comes in with its new cover at once, rather than fading from the old one.
        withAnimation(ui.flight == nil ? .easeInOut(duration: 0.6) : nil) { ui.cover = image }
        withAnimation(.easeInOut(duration: 0.6)) { ui.glow = image?.glowColors() }
    }

    /// Stops the record and removes everything that the shelf wrote.
    func stop() {
        if loaded, player.isPlaying { player.togglePlay() }
        try? FileManager.default.removeItem(at: folder)
        defaults?.removePersistentDomain(forName: Self.suite)
    }
}
