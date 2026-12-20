import UIKit

/// `--mock-library` fills the library with made-up albums whose covers are drawn here, in muted colours and simple
/// shapes, for screenshots in the simulator without a Mac. Their songs play the mock song of `--mock-now-playing`.
///
/// With it, `--mock-flow-at=7.4` holds the flow between two sleeves, as in the middle of a riffle, `--mock-front=5`
/// stands it on an album, `--mock-flipped` turns the front cover over to its tracks with the third one highlighted,
/// `--mock-sort-row` moves the focus down to the order under the flow, `--mock-play` plays the front album, and
/// `--mock-back=4` comes back to the library from Now Playing after 4 seconds, as the Back button does.
enum TVMockLibrary {
    static let enabled = ProcessInfo.processInfo.arguments.contains("--mock-library")
    static let macID = "mock-mac"

    static func argument(_ name: String) -> String? {
        ProcessInfo.processInfo.arguments.lazy.compactMap { argument -> String? in
            if argument == name { return "" }
            return argument.hasPrefix(name + "=") ? String(argument.dropFirst(name.count + 1)) : nil
        }.first
    }

    private static let titles: [(album: String, artist: String, tracks: [String])] = [
        ("Harbour Lights", "Fen Ashby", ["Night Ferry", "Rope and Pier", "Lanterns", "Engines Below", "Salt Air", "Homeward"]),
        ("Palm Road", "The Low Tides", ["Palm Road", "Sunset Motel", "Coastline", "Drive Slow", "Postcard"]),
        ("Copper Fields", "Mara Lind", ["Copper Fields", "Old Barn", "Harvest Moon", "Dry Creek"]),
        ("Glass Garden", "Ivo Brandt", ["Greenhouse", "Fern", "Morning Dew", "Orchid", "Glass Garden", "Rain on Panes", "Seedlings"]),
        ("Midnight Atlas", "Noor & The Compass", ["North", "Meridian", "Atlas", "Longitude", "South"]),
        ("Paper Kites", "Juniper Hale", ["Paper Kites", "String", "Windy Hill", "Tailspin"]),
        ("Velvet Static", "Radio Orchard", ["Static", "Velvet", "Dial Tone", "Antenna", "Late Show", "Sign Off"]),
        ("Slow Rivers", "Oskar Vale", ["Delta", "Slow River", "Reeds", "Stillwater", "Ferryman"]),
        ("Ember Hours", "Lotte Kerr", ["Ember", "Hearth", "Kindling", "Ash", "Glow"]),
        ("Northern Echo", "Fjell", ["Echo", "Pines", "Snowline", "Aurora", "Thaw"]),
        ("Sundial", "Cass Moreno", ["Noon", "Shadow Play", "Sundial", "Golden Hour"]),
        ("Blue Hour", "Ada Quill", ["Blue Hour", "Streetlamps", "Tram", "Window Seat", "Last Light"]),
        ("Tin Roof", "The Weathervanes", ["Tin Roof", "Downpour", "Gutter Song", "Clear Skies"]),
        ("Orbit", "Selene Park", ["Launch", "Orbit", "Weightless", "Re-entry", "Splashdown"]),
        ("Driftwood", "Hollis Reed", ["Driftwood", "Tidepool", "Shells", "Low Tide"]),
        ("Lemon Grove", "Bea Santos", ["Lemon Grove", "Siesta", "Terrace", "Citrus"]),
        ("Neon Rain", "Kaito Mori", ["Neon Rain", "Arcade", "Crosswalk", "Taxi", "Rooftop"]),
        ("Quiet Machines", "Loom", ["Gears", "Loom", "Spindle", "Shuttle", "Weave", "Bobbin"]),
        ("Wildflower Radio", "June Ostrow", ["Wildflower", "Static Bloom", "Meadow FM", "Bees"]),
        ("Granite", "Ruth Calder", ["Granite", "Quarry", "Chisel", "Monument"]),
        ("Saltwater Hymns", "The Gulls", ["Hymn", "Breakwater", "Lighthouse", "Fog Horn", "Swell"]),
        ("Moth & Lamp", "Edie Fairweather", ["Moth", "Lamp", "Porch", "Crickets"]),
        ("Atlas Mountains", "Youssef Amrani", ["Pass", "Cedar", "Caravan", "High Plateau", "Descent"]),
        ("Cinder Block", "Pavement Bloom", ["Cinder", "Block Party", "Chalk", "Hydrant"]),
    ]

    @MainActor static func fill(_ library: TVLibrary) {
        let day: Double = 86400
        var albums: [Album] = []
        for (i, entry) in titles.enumerated() {
            let songs = entry.tracks.enumerated().map { n, title in
                Song(id: "mac:\(macID):\(entry.artist)/\(entry.album)/\(n + 1) \(title).m4a",
                     source: .mac(macID: macID, songID: "\(entry.artist)/\(entry.album)/\(n + 1) \(title).m4a"), title: title,
                     artist: entry.artist, album: entry.album, trackNumber: n + 1, discNumber: 1,
                     duration: Double(150 + (i * 37 + n * 53) % 140), size: 4_000_000, key: ["Am", "C", "F#m", "Eb", "G"][(i + n) % 5],
                     bpm: Double(84 + (i * 7 + n * 11) % 60), melodyLow: nil, melodyHigh: nil, contentHash: nil, untagged: false,
                     albumFromFolder: false, downloadedAlone: false, added: Date(timeIntervalSinceNow: -Double(i) * day * 3))
            }
            albums.append(Album(id: songs[0].albumID, title: entry.album, artist: entry.artist, songs: songs))
        }
        let mac = MacInfo(id: macID, name: "MacBook Pro", addresses: ["127.0.0.1"], port: 25471, key: "mock", https: false)
        library.mock(albums: albums, mac: mac)
    }

    /// Holds the flow in the place that the flags ask for, once the library shows: `--mock-flow-at=7.4` between two
    /// sleeves, `--mock-flipped` with the front cover turned over and its third track highlighted, and `--mock-play`
    /// playing the front album, which shows Now Playing. They work on the albums of a real Mac too.
    @MainActor static func pose(_ library: TVLibrary, player: TVPlayer) {
        // Once, so the way back from Now Playing stands on the album that plays.
        guard !posed else { return }
        posed = true
        let flow = library.flow
        if let at = argument("--mock-flow-at").flatMap(Double.init) {
            flow.stand(at: at)
        } else if let front = argument("--mock-front").flatMap(Int.init) {
            flow.jump(to: front)
        }
        if argument("--mock-flipped") != nil, let album = library.album(at: flow.front) {
            library.backTrack = min(2, album.songs.count - 1)
            flow.holdFlip(id: album.id, at: 1)
        }
        if argument("--mock-play") != nil, player.song == nil, let album = library.album(at: flow.front) {
            player.play(album, from: 0)
        }
    }

    @MainActor private static var posed = false

    /// The song of a made-up album as the player takes it.
    static func handoff(_ song: Song) -> TVHandoff.Song {
        TVHandoff.Song(entry: TVPlayer.mockEntry + song.id, title: song.title, artist: song.artist, album: song.album, duration: song.duration, ext: "caf",
                       cover: nil, key: song.key.flatMap(MusicKey.init), bpm: song.bpm)
    }

    /// A cover in muted colours: bands, circles or a grid, picked by the album's name.
    static func cover(for song: Song) -> Data? {
        let seed = song.album.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
        var random = seed
        func next() -> CGFloat {
            random = random &* 1_664_525 &+ 1_013_904_223
            return CGFloat(random >> 8) / CGFloat(1 << 24)
        }
        let hue = next()
        func colour(_ h: CGFloat, _ s: CGFloat, _ b: CGFloat) -> UIColor {
            UIColor(hue: (hue + h).truncatingRemainder(dividingBy: 1), saturation: s, brightness: b, alpha: 1)
        }
        let side: CGFloat = 600
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let cg = context.cgContext
            colour(0, 0.28, 0.42).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: side, height: side))
            switch seed % 4 {
            case 0:
                for band in 0 ..< 6 {
                    colour(CGFloat(band) * 0.04, 0.3, 0.5 + CGFloat(band) * 0.07).setFill()
                    cg.fill(CGRect(x: 0, y: side * CGFloat(band) / 6, width: side, height: side / 6 - 6))
                }
            case 1:
                for ring in (1 ... 5).reversed() {
                    colour(0.08 * CGFloat(ring % 2), 0.32, 0.45 + CGFloat(ring) * 0.08).setFill()
                    let r = side * 0.09 * CGFloat(ring)
                    cg.fillEllipse(in: CGRect(x: side / 2 - r, y: side * 0.55 - r, width: r * 2, height: r * 2))
                }
            case 2:
                for row in 0 ..< 4 {
                    for column in 0 ..< 4 where (row + column) % 2 == 0 || next() > 0.6 {
                        colour(next() * 0.1, 0.3, 0.55 + next() * 0.3).setFill()
                        cg.fill(CGRect(x: side * CGFloat(column) / 4 + 8, y: side * CGFloat(row) / 4 + 8, width: side / 4 - 16, height: side / 4 - 16))
                    }
                }
            default:
                colour(0.5, 0.25, 0.75).setFill()
                cg.fillEllipse(in: CGRect(x: side * 0.3, y: side * 0.18, width: side * 0.4, height: side * 0.4))
                colour(0.05, 0.3, 0.3).setFill()
                cg.fill(CGRect(x: 0, y: side * 0.62, width: side, height: side * 0.38))
            }
            let title = NSAttributedString(string: song.album.uppercased(), attributes: [
                .font: UIFont.systemFont(ofSize: 34, weight: .heavy),
                .foregroundColor: UIColor(white: 1, alpha: 0.82),
                .kern: 2,
            ])
            title.draw(at: CGPoint(x: 36, y: side - 70))
        }
        return image.jpegData(compressionQuality: 0.85)
    }
}
