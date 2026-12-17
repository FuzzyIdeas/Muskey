import SwiftUI

/// Songs of a made-up album, for the Albums card's vinyl cabinet beside the album of the demo song.
struct TourAlbum {
    let title: String
    let artist: String
    let songs: [String]

    static let shelf: [TourAlbum] = [
        TourAlbum(title: "Low Tide", artist: "Ada Vale", songs: ["Paper Lanterns", "Salt and Cedar", "Northbound", "Glass Orchard"]),
        TourAlbum(title: "Field Notes", artist: "The Wending", songs: ["Copper Sky", "Small Hours", "Wireless"]),
        TourAlbum(title: "Slow Rivers", artist: "June Harlow", songs: ["Morning Static", "Wide Water", "Lantern Road"]),
        TourAlbum(title: "Paper Moons", artist: "Ola Brandt", songs: ["Half Light", "Tin Roof", "Long Way Home"]),
        TourAlbum(title: "Night Drive", artist: "The Wending", songs: ["Exit Lights", "Sodium", "Overpass"]),
    ]
}

/// The made-up albums of the Albums card, in a library of their own on a silent model, so that the vinyl cabinet works
/// on them as it does in the app. The demo song's album leads the vinyl cabinet when the song came with the app.
///
/// Nothing reaches the app's library or its player. The library is transient, so Recents, the Queue and the top shelf
/// stay in memory. Every song plays the same silent stand-in, which keeps no memory of the song (`Player.demoFile`).
/// The covers are drawn for the tour and kept in memory, and the settings, memory and voice range live in a temporary
/// folder that `stop` removes.
@MainActor @Observable
final class TourShelf {
    let model: AppModel
    let state: SongsState
    /// The albums of the vinyl cabinet, in the order that it stands them.
    let albums: [Album]
    /// Every album has its cover. The vinyl cabinet waits for it, since a sleeve that found no cover doesn't ask again.
    private(set) var covered = false

    /// A song of each album, with the cover that its album gets.
    @ObservationIgnored private var covers: [(song: Song, draw: () -> UIImage?)] = []
    @ObservationIgnored private var prepared = false
    private let folder: URL
    private let defaults: UserDefaults?
    private static let suite = "com.lowtechguys.Muskey.tour-shelf"

    /// `demo` holds the songs of the demo song's album, which leads the vinyl cabinet with `demoCover`.
    init(demo: [Song], demoCover: UIImage?) {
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
        // The tour's songs face: a tap that plays an album turns it to the player, which the Albums card watches for.
        model.face = .songs
        state = SongsState(model: model)

        var songs: [Song] = []
        var covers: [(song: Song, draw: () -> UIImage?)] = []
        for (i, demoSong) in demo.enumerated() {
            var song = demoSong
            song.id = "tour:demo/\(i + 1)"
            song.source = .local(path: "Tour/demo/\(i + 1).m4a")
            // An album of one or two songs would go on its artist's Singles, and the vinyl cabinet shows it as its album.
            song.shelfMark = .album
            songs.append(song)
            if i == 0 { covers.append((song, { demoCover })) }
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
        albums = covers.compactMap { library.album(of: $0.song) }
        self.covers = covers
    }

    var player: Player { model.player }

    /// Draws the covers, once. The Albums card asks for it while the card before it shows, so it is done by the time
    /// the card slides in.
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
    }

    /// Stops the album that a tap played and removes everything that the shelf wrote.
    func stop() {
        if player.isPlaying { player.togglePlay() }
        try? FileManager.default.removeItem(at: folder)
        defaults?.removePersistentDomain(forName: Self.suite)
    }
}
