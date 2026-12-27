import Foundation

/// `--jump-selftest`: the ranking of Jump to with a small library of invented songs, and its speed on a large invented
/// library. Exits before the app starts.
enum JumpSelfTest {
    static func run() -> Int32 {
        var failed = 0
        run { ok, line in
            print("\(ok ? "ok  " : "FAIL") \(line)")
            if !ok { failed += 1 }
        }
        return failed == 0 ? 0 : 1
    }

    private static let day: TimeInterval = 86400

    /// Songs as (title, artist, album, plays, days since played).
    private static let songs: [(String, String, String, Int, Double?)] = [
        ("Paper Moon", "Mira Vale", "Night Garden", 0, nil),
        ("Paper Moon (Live)", "Mira Vale", "Live at the Harbour", 0, nil),
        ("Lighthouse", "June Harlow", "Forest Lights", 0, nil),
        ("Lighthouse", "Mira Vale", "Night Garden", 5, 2),
        ("Love Yourself Slowly", "June Harlow", "Forest Lights", 1, 30),
        ("Lovers in the Snow", "Dorian Sage", "Rivers", 0, nil),
        ("Blue Delta Fever", "Dorian Sage", "Rivers", 0, nil),
        ("Don't Look Back", "The Lantern Keepers", "Lamps", 0, nil),
        ("Café du Soir", "Élodie Marchand", "Rue Calme", 0, nil),
        ("Midnight Train", "Arc/Volt", "Static", 0, nil),
        ("Summer Rain (feat. Ola Brennan)", "June Harlow", "Forest Lights", 0, nil),
        ("Valerie Street", "Dorian Sage", "Rivers", 0, nil),
        ("The Long Road", "Tomas Reed", "Miles", 0, nil),
        ("Long Roads Home", "Tomas Reed", "Miles", 0, nil),
        ("Velvet Hour - 2019 Remaster", "Tomas Reed", "Miles", 0, nil),
        ("Live Wire", "Arc/Volt", "Static", 9, 1),
        ("Reef", "Ola Brennan", "Tides", 0, nil),
    ]

    /// The library of `songs` as Jump to sees it: each song, each album and each artist, with the plays of their songs.
    static func library(_ songs: [(String, String, String, Int, Double?)], now: Date = Date()) -> [JumpSearch.Item] {
        var items: [JumpSearch.Item] = []
        var albums: [String: JumpSearch.Item] = [:], albumOrder: [String] = []
        var artists: [String: JumpSearch.Item] = [:], artistOrder: [String] = []
        func later(_ a: Date?, _ b: Date?) -> Date? {
            guard let a else { return b }
            guard let b else { return a }
            return max(a, b)
        }
        for (title, artist, album, plays, days) in songs {
            let played = days.map { now.addingTimeInterval(-$0 * day) }
            items.append(JumpSearch.Item(kind: .song, title: title, artist: artist, album: album, plays: plays, played: played))
            let albumID = "\(artist)\u{1F}\(album)"
            if albums[albumID] == nil {
                albumOrder.append(albumID)
                albums[albumID] = JumpSearch.Item(kind: .album, title: album, artist: artist)
            }
            albums[albumID]!.plays += plays
            albums[albumID]!.played = later(albums[albumID]!.played, played)
            if artists[artist] == nil {
                artistOrder.append(artist)
                artists[artist] = JumpSearch.Item(kind: .artist, title: artist)
            }
            artists[artist]!.plays += plays
            artists[artist]!.played = later(artists[artist]!.played, played)
        }
        return items + albumOrder.map { albums[$0]! } + artistOrder.map { artists[$0]! }
    }

    static func run(report: (Bool, String) -> Void) {
        let index = JumpSearch.Index(library(songs))
        func names(_ query: String, _ count: Int = 3) -> [String] {
            index.search(query).prefix(count).map { result in
                let item = index.items[result.index]
                return "\(result.kind.rawValue):\(item.title)" + (item.kind == .artist ? "" : " / \(item.artist)")
            }
        }
        func first(_ query: String, is expected: String, _ what: String) {
            let found = names(query)
            report(found.first == expected, "\(what): \"\(query)\" → \(found.joined(separator: ", "))")
        }
        func finds(_ query: String, _ expected: String, _ what: String) {
            let found = names(query, 50)
            report(found.contains(expected), "\(what): \"\(query)\" finds \(expected)")
        }
        func none(_ query: String, _ unexpected: String, _ what: String) {
            let found = names(query, 50)
            report(!found.contains(unexpected), "\(what): \"\(query)\" leaves out \(unexpected)")
        }

        first("harlow love", is: "song:Love Yourself Slowly / June Harlow", "words across artist and title")
        first("love harlow", is: "song:Love Yourself Slowly / June Harlow", "word order")
        first("bdf", is: "song:Blue Delta Fever / Dorian Sage", "initials")
        first("dont look back", is: "song:Don't Look Back / The Lantern Keepers", "apostrophe")
        first("lantern keepers", is: "artist:The Lantern Keepers", "the left out")
        first("the lantern keepers", is: "artist:The Lantern Keepers", "the typed")
        first("cafe soir", is: "song:Café du Soir / Élodie Marchand", "accents in the title")
        first("élodie", is: "artist:Élodie Marchand", "accents in the query")
        first("ELODIE", is: "artist:Élodie Marchand", "case")
        first("arcvolt", is: "artist:Arc/Volt", "punctuation joined")
        first("arc volt", is: "artist:Arc/Volt", "punctuation split")
        first("paper moon", is: "song:Paper Moon / Mira Vale", "version left out ranks the plain song first")
        first("paper moon live", is: "song:Paper Moon (Live) / Mira Vale", "version typed ranks that version first")
        finds("paper moon", "song:Paper Moon (Live) / Mira Vale", "version doesn't block")
        first("summer rain", is: "song:Summer Rain (feat. Ola Brennan) / June Harlow", "featured artist doesn't block")
        finds("summer rain ola", "song:Summer Rain (feat. Ola Brennan) / June Harlow", "featured artist matches")
        first("summer rain feat", is: "song:Summer Rain (feat. Ola Brennan) / June Harlow", "feat typed")
        first("velvet hour", is: "song:Velvet Hour - 2019 Remaster / Tomas Reed", "version after a dash")
        first("lighthouse", is: "song:Lighthouse / Mira Vale", "ties go to the song played more")
        first("lighthuose", is: "song:Lighthouse / Mira Vale", "one typo")
        first("ligthhouse", is: "song:Lighthouse / Mira Vale", "one letter added")
        first("ligthouse", is: "song:Lighthouse / Mira Vale", "two letters swapped")
        first("lighthous", is: "song:Lighthouse / Mira Vale", "word start")
        // An artist typed in full brings their songs before a title that is one letter off.
        let reed = names("reed", 50)
        let reef = reed.firstIndex(of: "song:Reef / Ola Brennan") ?? -1
        let lastReedSong = reed.lastIndex { $0.hasPrefix("song:") && $0.hasSuffix("/ Tomas Reed") } ?? -1
        report(reef > lastReedSong && lastReedSong > 0, "an artist's songs before a typo of a title: \"reed\" → \(reed.prefix(6).joined(separator: ", "))")
        none("lvo", "song:Love Yourself Slowly / June Harlow", "no typo under four letters")
        none("lighthxyz", "song:Lighthouse / Mira Vale", "only one typo")
        first("vale", is: "artist:Mira Vale", "a whole word beats a word start")
        finds("vale", "song:Valerie Street / Dorian Sage", "word start")
        first("mira vale", is: "artist:Mira Vale", "artist before its songs")
        let mira = names("mira vale", 4)
        report(mira.dropFirst().prefix(2).allSatisfy { $0.hasPrefix("album:") }, "albums before songs that only the artist names: \(mira.joined(separator: ", "))")
        first("night garden", is: "album:Night Garden / Mira Vale", "album before its songs")
        first("the long road", is: "song:The Long Road / Tomas Reed", "the typed in a title")
        first("long road", is: "song:The Long Road / Tomas Reed", "the left out of a title")
        finds("harbour", "album:Live at the Harbour / Mira Vale", "album title")
        finds("ightho", "song:Lighthouse / Mira Vale", "inside a word")
        first("live", is: "song:Live Wire / Arc/Volt", "played and whole word")
        first("love", is: "song:Love Yourself Slowly / June Harlow", "plays don't lift a typo over a whole word")
        let love = names("love", 50)
        report((love.firstIndex(of: "song:Lovers in the Snow / Dorian Sage") ?? 99) < (love.firstIndex(of: "song:Live Wire / Arc/Volt") ?? 99),
               "plays don't lift a typo over a word start: \(love.joined(separator: ", "))")
        // The search bars list artists, albums and then songs, and Return still plays the best match.
        for (query, best) in [("mira vale", "Mira Vale"), ("night garden", "Night Garden"), ("live", "Live Wire")] {
            let found = index.search(query)
            let listed = JumpSearch.sections(found, kind: \.kind)
            let order = listed.hits.map(\.kind.order)
            report(order == order.sorted() && listed.hits.count == found.count, "sections: \"\(query)\" lists artists, albums and then songs")
            for kind in JumpSearch.Kind.allCases {
                report(listed.hits.filter { $0.kind == kind }.map(\.index) == found.filter { $0.kind == kind }.map(\.index),
                       "sections: \"\(query)\" keeps the \(kind.section.lowercased()) best first")
            }
            report(listed.best.map { index.items[listed.hits[$0].index].title } == best, "sections: Return for \"\(query)\" plays \(best)")
        }
        report(JumpSearch.sections([JumpSearch.Result](), kind: \.kind).best == nil, "sections: nothing found has no best match")
        report(index.search("").isEmpty, "empty query finds nothing")
        report(index.search("qqqq zzzz").isEmpty, "no match")
        report(index.recent().first.map { index.items[$0.index].title } == "Live Wire", "recent songs, newest first")

        sound(index, report: report)
        speed(report: report)
    }

    /// The words of a search about the sound of the songs, and where the songs that they find go.
    private static func sound(_ index: JumpSearch.Index, report: (Bool, String) -> Void) {
        typealias Instrument = SoundQuery.Instrument
        let guitar = Instrument("Guitar", [.acousticGuitar, .electricGuitar])
        let cases: [(String, [SoundQuery.Term], String)] = [
            ("piano", [.has(Instrument(.piano))], ""), ("no vocals", [.without(Instrument(.vocals))], ""), ("-vocals", [.without(Instrument(.vocals))], ""),
            ("instrumental", [.without(Instrument(.vocals))], ""), ("only piano", [.only(Instrument(.piano))], ""), ("solo guitar", [.only(guitar)], ""),
            ("acoustic guitar", [.has(Instrument(.acousticGuitar))], ""), ("acoustic", [.high(.acoustic)], ""), ("acoustic g", [.has(Instrument(.acousticGuitar))], ""),
            ("energetic", [.high(.energy)], ""), ("low energy", [.low(.energy)], ""), ("not danceable", [.low(.danceability)], ""), ("high energy", [.high(.energy)], ""),
            ("slow piano, no vocals", [.low(.tempo), .has(Instrument(.piano)), .without(Instrument(.vocals))], ""),
            ("songs with a lot of drums", [.has(Instrument(.drums))], ""), ("sad songs", [.low(.happiness)], ""), ("voca", [.has(Instrument(.vocals))], ""),
            ("120 bpm", [.tempo(116.5 ... 123.5)], ""), ("120bpm", [.tempo(116.5 ... 123.5)], ""), ("100-110 bpm", [.tempo(99.5 ... 110.5)], ""),
            ("under 90 bpm", [.tempo(1 ... 90)], ""), ("<90bpm", [.tempo(1 ... 90)], ""), ("tempo 120", [.tempo(116.5 ... 123.5)], ""),
            ("A minor", [.key(tonic: 9, minor: true)], ""), ("Am", [.key(tonic: 9, minor: true)], ""), ("f#m", [.key(tonic: 6, minor: true)], ""), ("F♯m", [.key(tonic: 6, minor: true)], ""),
            ("b flat major", [.key(tonic: 10, minor: false)], ""), ("Bb", [.key(tonic: 10, minor: nil)], ""), ("8a", [.key(tonic: 9, minor: true)], ""), ("8B", [.key(tonic: 0, minor: false)], ""),
            ("key of c", [.key(tonic: 0, minor: nil)], ""), ("June Harlow piano", [.has(Instrument(.piano))], "June Harlow"), ("harlow songs in A minor", [.key(tonic: 9, minor: true)], "harlow"),
        ]
        for (query, terms, names) in cases {
            let read = SoundQuery(query)
            report(read?.terms == terms && read?.names == names, "sound: \"\(query)\" is read as \(terms.count == 1 ? "one term" : "\(terms.count) terms")\(names.isEmpty ? "" : " and the name \(names)")")
        }
        for query in ["paper moon", "a", "e", "bb", "I am", "C# tuning", "no woman", "just the two", "120", "key", "The Em"] {
            report(SoundQuery(query).map { !$0.names.isEmpty && query == "The Em" } ?? true, "sound: \"\(query)\" is only a name")
        }
        report(SoundQuery("am")?.doubtful == true && SoundQuery("Am")?.doubtful == false, "sound: \"am\" could be a name, and \"Am\" is a key")

        func song(_ amounts: [SongTrait: Double], places: [SongTrait: Double] = [:], bpm: Double? = nil, key: (tonic: Int, minor: Bool)? = nil) -> SoundQuery.Song {
            SoundQuery.Song(bpm: bpm, key: key, amount: { SongTrait.instruments.contains($0) ? amounts[$0] ?? 0 : nil }, place: { places[$0] ?? 0.5 })
        }
        func values(_ query: String, _ song: SoundQuery.Song) -> [String]? { SoundQuery(query)?.match(song)?.values }
        let ballad = song([.piano: 0.82, .vocals: 0.04], places: [.tempo: 0.1, .energy: 0.05], bpm: 62.3, key: (9, true))
        let rock = song([.electricGuitar: 0.5, .acousticGuitar: 0.14, .drums: 0.9, .vocals: 0.7], places: [.tempo: 0.8, .energy: 0.91], bpm: 121, key: (6, true))
        report(values("piano", ballad) == ["Piano 82%"] && values("piano", rock) == nil, "sound: the row says how much piano a song has")
        report(values("guitar", rock) == ["Guitar 64%"], "sound: both guitars count as the guitar")
        report(values("slow piano no vocals", ballad) == ["62 BPM", "Piano 82%", "Vocals 4%"], "sound: every term has its value")
        report(values("only piano", ballad) == ["Piano 82%"] && values("only guitar", rock) == nil, "sound: only an instrument leaves out songs with others")
        report(values("energetic", rock) == ["Energy 91%"] && values("calm", ballad) == ["Energy 5%"] && values("energetic", ballad) == nil, "sound: energy, high and low")
        report(values("120 bpm", rock) == ["121 BPM"] && values("120 bpm", ballad) == nil && values("under 90 bpm", ballad) == ["62 BPM"], "sound: tempo")
        report(values("F#m", rock) == ["F♯m"] && values("key of a", ballad) == ["Am"] && values("A major", ballad) == nil, "sound: key")
        let bare = SoundQuery.Song(bpm: nil, key: nil, amount: { _ in nil }, place: { _ in nil })
        report(["piano", "no vocals", "calm", "slow", "120 bpm", "Am"].allSatisfy { values($0, bare) == nil }, "sound: a song without measures fits nothing")

        // Every song of the invented library is in A minor at 120 BPM, except for the ones of Tomas Reed.
        let sounds = JumpSearch.Sounds(library: nil, id: { _ in nil }, bpm: { index.items[$0].artist == "Tomas Reed" ? 80 : 120 },
                                       key: { index.items[$0].artist == "Tomas Reed" ? (2, false) : (9, true) })
        func titles(_ query: String) -> [String] { index.search(query, sounds: sounds).map { index.items[$0.index].title } }
        report(Set(titles("80 bpm")) == ["The Long Road", "Long Roads Home", "Velvet Hour - 2019 Remaster"], "sound: \"80 bpm\" finds the songs with that tempo")
        report(titles("harlow 120 bpm").count == 3, "sound: a name and a tempo: \(titles("harlow 120 bpm").joined(separator: ", "))")
        report(titles("reed 120 bpm").isEmpty, "sound: a name and a tempo that don't go together find nothing")
        report(index.search("live", sounds: sounds) == index.search("live") && index.search("piano", sounds: sounds) == index.search("piano"),
               "sound: names are found as before, also when no song was measured")
    }

    /// A large invented library: songs of made-up words, a tenth of them played.
    private static func speed(report: (Bool, String) -> Void) {
        var random = Seeded(state: 7)
        let syllables = ["ka", "lo", "mi", "ra", "ven", "tor", "sa", "el", "dun", "ri", "ol", "fen", "mar", "qui", "zo", "bel", "an", "cor", "lu", "pe"]
        func word() -> String {
            (0 ..< Int.random(in: 2 ... 3, using: &random)).map { _ in syllables.randomElement(using: &random)! }.joined()
        }
        func name(_ words: ClosedRange<Int>) -> String {
            (0 ..< Int.random(in: words, using: &random)).map { _ in word().capitalized }.joined(separator: " ")
        }
        let artists = (0 ..< 300).map { _ in name(1 ... 2) }
        var songs: [(String, String, String, Int, Double?)] = []
        for _ in 0 ..< 700 {
            let artist = artists.randomElement(using: &random)!
            let album = name(1 ... 3)
            for _ in 0 ..< 8 {
                let title = name(1 ... 4) + (Int.random(in: 0 ..< 10, using: &random) == 0 ? " (Live)" : "")
                let played = Int.random(in: 0 ..< 10, using: &random) == 0
                songs.append((title, artist, album, played ? Int.random(in: 1 ... 20, using: &random) : 0, played ? Double.random(in: 0 ... 90, using: &random) : nil))
            }
        }
        let items = library(songs)
        let built = Date()
        let index = JumpSearch.Index(items)
        let buildTime = Date().timeIntervalSince(built)
        // What a person types: a word as it grows letter by letter, then a second word.
        var queries: [String] = []
        for song in songs.shuffled(using: &random).prefix(40) {
            let words = song.0.split(separator: " ").map(String.init)
            let artist = song.1.split(separator: " ").first.map(String.init) ?? ""
            for end in 1 ... words[0].count { queries.append(String(words[0].prefix(end))) }
            queries.append("\(words[0]) \(artist.prefix(3))")
        }
        let started = Date()
        var results = 0
        for query in queries { results += index.search(query).count }
        let elapsed = Date().timeIntervalSince(started)
        let average = elapsed / Double(queries.count) * 1000
        report(results > 0 && average < 50, String(format: "speed: %d songs, %d items, index in %.0f ms, %d queries at %.2f ms each",
                                                   songs.count, items.count, buildTime * 1000, queries.count, average))
    }

    /// SplitMix64, which gives the same library on every run.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
