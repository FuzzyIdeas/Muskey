import Foundation

/// The Smart order, checked with seeded draws over a made-up library: albums added lately near the top without always
/// being first, albums played lately above albums never played, a few never played albums like the ones played lately
/// between them, and the rest last. `--cabinet-selftest` runs these with the turn of the cover.
enum SmartOrderSelfTest {
    private struct Album {
        let id: String
        var signals: SmartOrder.Signals
    }

    /// SplitMix64, which gives the same numbers for the same seed.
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

    static func run(report: (Bool, String) -> Void) {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86400
        func album(_ id: String, artist: String, plays: Int = 0, recent: Double = 0, lastDays: Double? = nil,
                   arrivedDays: Double = 300, genres: Set<String> = []) -> Album
        {
            Album(id: id, signals: SmartOrder.Signals(plays: plays, recentPlays: recent, lastPlayed: lastDays.map { now - $0 * day },
                                                      arrived: now - arrivedDays * day, artist: artist, genres: genres))
        }

        // A library of 80 albums: 10 played long ago, 4 played this week, 60 never played, an artist played this week
        // with 2 albums never played, a never played album of a genre played this week, and an album added today.
        var library = (0 ..< 10).map { album("old\($0)", artist: "Old \($0)", plays: 3 + $0, recent: 0.05, lastDays: 40, genres: ["folk"]) }
        library += (0 ..< 4).map { album("week\($0)", artist: $0 < 2 ? "June Harlow" : "Week \($0)", plays: 4, recent: 3, lastDays: Double($0) + 0.5, genres: ["jazz"]) }
        library += (0 ..< 60).map { album("never\($0)", artist: "Never \($0)", genres: ["metal"]) }
        library += [album("harlow-unplayed1", artist: "June Harlow"), album("harlow-unplayed2", artist: "June Harlow")]
        library += [album("jazz-unplayed", artist: "Mira Vale", genres: ["jazz"])]
        library += [album("today", artist: "Paper Moon", arrivedDays: 0.2)]

        var random = Seeded(state: 11)
        let draws = 300
        var todayPlaces: [Int] = [], todayFirst = 0
        var weekInTop8 = 0, neverInTop14 = 0, alikeInTop14 = 0
        for _ in 0 ..< draws {
            let order = SmartOrder.arrange(library, signals: { $0.signals }, now: now, using: &random).map(\.id)
            let today = order.firstIndex(of: "today")!
            todayPlaces.append(today)
            if today == 0 { todayFirst += 1 }
            weekInTop8 += order.prefix(8).filter { $0.hasPrefix("week") }.count
            neverInTop14 += order.prefix(14).filter { $0.hasPrefix("never") }.count
            alikeInTop14 += order.prefix(14).filter { $0.hasPrefix("harlow-unplayed") || $0 == "jazz-unplayed" }.count
        }
        let todayMean = Double(todayPlaces.reduce(0, +)) / Double(draws)
        report(todayPlaces.max()! <= 7 && todayMean < 2 && todayFirst > draws / 4 && todayFirst < draws * 3 / 4,
               String(format: "smart order: an album added today is in the first %d places (%.1f on average), first in %d of %d draws",
                      todayPlaces.max()! + 1, todayMean + 1, todayFirst, draws))
        report(Double(weekInTop8) / Double(draws) >= 3.5,
               String(format: "smart order: %.1f of the 4 albums played this week are in the first 8 places", Double(weekInTop8) / Double(draws)))
        report(neverInTop14 == 0, "smart order: no album never played and unlike the music played lately is in the first 14 places (\(neverInTop14))")
        report(Double(alikeInTop14) / Double(draws) >= 1.5,
               String(format: "smart order: %.1f of the 3 never played albums like this week's music are in the first 14 places",
                      Double(alikeInTop14) / Double(draws)))

        // An album added ten days ago is no longer above the albums played this week.
        var older = library
        older[older.count - 1] = album("today", artist: "Paper Moon", arrivedDays: 10)
        var aboveWeek = 0
        for _ in 0 ..< draws {
            let order = SmartOrder.arrange(older, signals: { $0.signals }, now: now, using: &random).map(\.id)
            if order.firstIndex(of: "today")! < order.firstIndex(of: "week0")! { aboveWeek += 1 }
        }
        report(aboveWeek < draws / 3, "smart order: an album added ten days ago comes before the album played today in \(aboveWeek) of \(draws) draws")

        // Albums played often but with no dates, as right after the update: an album added yesterday comes before them,
        // and an album added three days ago and never played comes after them.
        var often = (0 ..< 5).map { album("often\($0)", artist: "Often \($0)", plays: 6 + $0) }
        often += (0 ..< 20).map { album("never\($0)", artist: "Never \($0)", genres: ["metal"]) }
        often += [album("yesterday", artist: "Paper Moon", arrivedDays: 1), album("three-days", artist: "Kite Theory", arrivedDays: 3)]
        var yesterdayFirst = 0, threeDaysAbove = 0
        for _ in 0 ..< draws {
            let order = SmartOrder.arrange(often, signals: { $0.signals }, now: now, using: &random).map(\.id)
            if order.firstIndex(of: "yesterday")! < order.firstIndex(of: "often0")! { yesterdayFirst += 1 }
            if order.firstIndex(of: "three-days")! < order.firstIndex(of: "often0")! { threeDaysAbove += 1 }
        }
        report(yesterdayFirst > draws * 9 / 10,
               "smart order: an album added yesterday comes before an album played 6 times in \(yesterdayFirst) of \(draws) draws")
        report(threeDaysAbove < draws / 10,
               "smart order: an album added three days ago and never played comes before an album played 6 times in \(threeDaysAbove) of \(draws) draws")

        // Nothing known but the plays, as on an iPhone that counted no dates yet: the most played album comes first in
        // most draws, and the albums never played come after the played ones.
        let plain = (0 ..< 40).map { Album(id: "a\($0)", signals: SmartOrder.Signals(plays: $0 == 0 ? 50 : $0 < 10 ? 1 : 0, artist: "X")) }
        var firsts = 0, playedFirst = true
        for _ in 0 ..< 200 {
            let order = SmartOrder.arrange(plain, plays: { $0.signals.plays }, using: &random)
            if order.first?.id == "a0" { firsts += 1 }
            playedFirst = playedFirst && order.prefix(10).allSatisfy { $0.signals.plays > 0 }
        }
        report(firsts > 140 && playedFirst, "smart order: with plays alone, the most played album comes first in \(firsts) of 200 draws and the played albums lead")

        // Noiseblend's answer for three names: genres, an artist without genres, and one to ask again later.
        let answer = #"{"artists":[{"name":"Mira Vale","genres":["Indie Folk","chamber pop"]},null,null],"retry":["June Harlow"],"retryAfter":30}"#
        let parsed = ArtistGenres.parse(Data(answer.utf8), names: ["Mira Vale", "Nobody Here", "June Harlow"], at: now)
        report(parsed?.entries["mira vale"]?.genres == ["indie folk", "chamber pop"] && parsed?.entries["nobody here"]?.genres == nil
            && parsed?.entries.keys.contains("nobody here") == true && parsed?.entries["june harlow"] == nil && parsed?.retryAfter == 30,
            "smart order: Noiseblend's artist genres are read, an unknown artist is kept as unknown, and a retried one is asked again")

        let half = SmartOrder.decayed(4, since: now - 7 * day, now: now)
        report(abs(half - 2) < 0.001, String(format: "smart order: 4 plays a week ago count as %.2f", half))
    }

    /// `--smart-order`: reads the albums of the music folders the way the library does, asks Noiseblend for the
    /// genres of their artists when Noiseblend integration is on, and prints the first albums of one Smart draw with what
    /// the order knew about each, then quits without starting the app.
    static func printLibrary(count: Int = 30) -> Never {
        Task { @MainActor in
            let index = await WebRemote.shared.folderIndex()
            let read = await WebLibrary.shared.albumTags(index)
            let albums = MacAlbums.group(index, tags: read.tags)
            let found = await ArtistGenres.shared.fill(albums.filter { !$0.untagged }.map(\.artist))
            print("\(albums.count) albums, \(read.pending) songs to read, genres found for \(found) more artists")
            let recents = SongPlays.recentDates(), now = Date()
            let signals = Dictionary(albums.map { ($0.id, SongPlays.signals(of: $0, recents: recents, now: now)) }, uniquingKeysWith: { a, _ in a })
            let order = SmartOrder.arrange(albums, signals: { signals[$0.id] ?? SmartOrder.Signals() }, now: now)
            func days(_ date: Date?) -> String {
                date.map { String(format: "%.1f", now.timeIntervalSince($0) / 86400) } ?? "-"
            }
            for (i, album) in order.prefix(count).enumerated() {
                let s = signals[album.id] ?? SmartOrder.Signals()
                print(String(format: "%2d  %@ / %@  plays %d, lately %.2f, played %@ d ago, added %@ d ago, %@", i + 1, album.title, album.artist,
                             s.plays, s.recentPlays, days(s.lastPlayed), days(s.arrived), s.genres.sorted().prefix(3).joined(separator: ", ")))
            }
            exit(0)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(600))
        exit(2)
    }
}
