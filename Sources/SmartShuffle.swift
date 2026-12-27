import Foundation

/// The order of a shuffled album or playlist, on the Mac and on the iPhone. It is random each time, from the system's
/// random numbers, but it steers away from what makes a shuffle feel stuck or jarring:
/// - songs played lately go towards the end, so a new shuffle doesn't open with the same few songs
/// - two songs of the same artist, or of the same album in a playlist, rarely follow each other
/// - when every song has a key, each song tends to follow one whose key mixes well into it on the Camelot wheel: the
///   same key, a fifth up or down, or the relative major or minor
/// - when the songs have tempos, big jumps between slow and fast songs are avoided. The tempos are the ones that people
///   tap along to, which Analyze saves (`PerceivedTempo`), so a ballad that a beat tracker counts at 120 BPM stays
///   with the other slow songs at 60
/// - when Analyze measured the songs (`SongSound`), each one tends to follow a song that sounds like it and has about
///   as much energy, so the shuffle moves from one mood to the next in steps
///
/// Each next song is drawn at random from all the songs left, weighed by how well it follows the one before, so a good
/// neighbour is likely but never certain.
enum SmartShuffle {
    struct Item: Sendable {
        var id: String
        var artist: String
        var album: String
        /// Pitch class from C, and the mode.
        var key: (tonic: Int, minor: Bool)?
        var bpm: Double?
        /// How the song sounds (`SoundLibrary.direction`), and its place in energy, 0 to 1.
        var direction: [Float]?
        var energy: Double?
    }

    /// How strongly each rule weighs. A weight multiplies the chance of a song by `exp(-penalty)`.
    enum Weights {
        static let sameArtist = 2.2
        static let sameAlbum = 0.9
        /// For each step away on the Camelot wheel past the neighbours that mix well.
        static let keyStep = 0.9
        /// For each doubling of the tempo between two songs.
        static let tempoOctave = 4.0
        /// For two songs that sound nothing alike, less the more alike they sound.
        static let sound = 3.2
        /// For a jump from the calmest song of the library to the loudest.
        static let energy = 3.5
        /// A song played lately starts this far behind, less the older its play.
        static let recent = 3.0
        /// The weight of chance against the rules: higher makes the order more random.
        static let temperature = 1.0
    }

    /// The order of `items`, with `first` first when given. `recent` lists song ids played lately, the latest first.
    static func order<R: RandomNumberGenerator>(_ items: [Item], first: String? = nil, recent: [String] = [], using random: inout R) -> [String] {
        guard items.count > 1 else { return items.map(\.id) }
        let useKeys = items.allSatisfy { $0.key != nil }
        let useTempo = items.filter { ($0.bpm ?? 0) > 0 }.count * 2 >= items.count
        let useSound = items.filter { $0.direction != nil }.count * 2 >= items.count
        let lately = Dictionary(recent.prefix(items.count * 2).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // A play counts less the further back it is in the list of plays.
        func recency(_ item: Item) -> Double {
            guard let rank = lately[item.id] else { return 0 }
            return Weights.recent * (1 - Double(rank) / Double(max(1, items.count * 2)))
        }

        var left = items
        var result: [Item] = []
        if let first, let i = left.firstIndex(where: { $0.id == first }) {
            result.append(left.remove(at: i))
        } else {
            // The opening song only steers clear of recent plays.
            result.append(left.remove(at: pick(left.map { -recency($0) }, using: &random)))
        }
        while !left.isEmpty {
            let previous = result[result.count - 1]
            let before = result.count > 1 ? result[result.count - 2] : nil
            let scores = left.map { item -> Double in
                var penalty = recency(item)
                if !previous.artist.isEmpty, same(item.artist, previous.artist) {
                    penalty += Weights.sameArtist
                } else if let before, !before.artist.isEmpty, same(item.artist, before.artist) {
                    penalty += Weights.sameArtist / 3
                }
                if !previous.album.isEmpty, same(item.album, previous.album) { penalty += Weights.sameAlbum }
                if useKeys, let from = previous.key, let to = item.key { penalty += Weights.keyStep * Double(max(0, camelotDistance(from, to) - 1)) }
                if useTempo, let from = previous.bpm, let to = item.bpm, from > 0, to > 0 { penalty += Weights.tempoOctave * tempoGap(from, to) }
                if useSound {
                    if let from = previous.direction, let to = item.direction { penalty += Weights.sound * (1 - likeness(from, to)) }
                    if let from = previous.energy, let to = item.energy { penalty += Weights.energy * abs(from - to) }
                }
                return -penalty
            }
            result.append(left.remove(at: pick(scores, using: &random)))
        }
        return result.map(\.id)
    }

    static func order(_ items: [Item], first: String? = nil, recent: [String] = []) -> [String] {
        var random = SystemRandomNumberGenerator()
        return order(items, first: first, recent: recent, using: &random)
    }

    /// Draws an index with a chance in proportion to `exp(score / temperature)`.
    private static func pick<R: RandomNumberGenerator>(_ scores: [Double], using random: inout R) -> Int {
        let top = scores.max() ?? 0
        let weights = scores.map { exp(($0 - top) / Weights.temperature) }
        var target = Double.random(in: 0 ..< weights.reduce(0, +), using: &random)
        for (i, weight) in weights.enumerated() {
            target -= weight
            if target < 0 { return i }
        }
        return weights.count - 1
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// How alike two songs sound, from 0 for not at all to 1 for the same.
    static func likeness(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count else { return 0 }
        return min(max(Double(zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }), 0), 1)
    }

    // MARK: Keys and tempos

    /// The number of a key on the Camelot wheel, 1 to 12, where neighbours are a fifth apart and a minor key shares
    /// the number of its relative major.
    static func camelotNumber(_ key: (tonic: Int, minor: Bool)) -> Int {
        let major = key.minor ? (key.tonic + 3) % 12 : key.tonic
        return (major * 7 % 12 + 7) % 12 + 1
    }

    /// Steps between two keys on the Camelot wheel: 0 for the same key, 1 for the keys that mix well (a number up or
    /// down in the same mode, or the relative key), more for the rest.
    static func camelotDistance(_ a: (tonic: Int, minor: Bool), _ b: (tonic: Int, minor: Bool)) -> Int {
        let diff = abs(camelotNumber(a) - camelotNumber(b))
        let around = min(diff, 12 - diff)
        return around + (a.minor == b.minor ? 0 : 1)
    }

    /// How far apart two tempos are in octaves: 1 for 60 and 120, 0.58 for 80 and 120.
    static func tempoGap(_ a: Double, _ b: Double) -> Double { abs(log2(a / b)) }

    // MARK: Self-test

    /// A random generator that gives the same numbers for the same seed, for the self-test.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Checks the rules over many shuffles: every song once, neighbours that mix well and close tempos more often than
    /// in a plain shuffle, artists spread, recent plays later, and no two shuffles alike.
    static func selfTest(report: (Bool, String) -> Void) {
        var random = Seeded(state: 7)
        report(camelotDistance((9, true), (0, false)) == 1 && camelotDistance((0, false), (7, false)) == 1 && camelotDistance((0, false), (6, false)) == 6
            && camelotNumber((9, true)) == 8 && camelotNumber((11, false)) == 1 && abs(tempoGap(60, 120) - 1) < 1e-9 && abs(tempoGap(80, 120) - 0.585) < 0.01,
            "smart shuffle    Camelot steps and tempo gaps in octaves")

        // Twenty songs in every key, at tempos from 60 to 170, by five artists.
        let items = (0 ..< 20).map { i in
            Item(id: "s\(i)", artist: "Artist \(i % 5)", album: "Album \(i % 3)", key: ((i * 5) % 12, i % 2 == 0), bpm: 60 + Double((i * 37) % 110))
        }
        var plain = (keys: 0.0, tempo: 0.0, artist: 0.0), smart = (keys: 0.0, tempo: 0.0, artist: 0.0)
        var orders = Set<[String]>()
        var whole = true
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        func measure(_ ids: [String]) -> (keys: Double, tempo: Double, artist: Double) {
            var keys = 0.0, tempo = 0.0, artist = 0.0
            for (a, b) in zip(ids, ids.dropFirst()) {
                let x = byID[a]!, y = byID[b]!
                if camelotDistance(x.key!, y.key!) <= 1 { keys += 1 }
                tempo += tempoGap(x.bpm!, y.bpm!)
                if x.artist == y.artist { artist += 1 }
            }
            return (keys, tempo, artist)
        }
        let runs = 200
        for _ in 0 ..< runs {
            let ids = order(items, using: &random)
            whole = whole && Set(ids) == Set(items.map(\.id)) && ids.count == items.count
            orders.insert(ids)
            let m = measure(ids), p = measure(items.map(\.id).shuffled(using: &random))
            smart = (smart.keys + m.keys, smart.tempo + m.tempo, smart.artist + m.artist)
            plain = (plain.keys + p.keys, plain.tempo + p.tempo, plain.artist + p.artist)
        }
        let steps = Double(runs * (items.count - 1))
        report(whole && orders.count == runs, "smart shuffle    every song once, \(orders.count) different orders in \(runs) shuffles")
        report(smart.keys > plain.keys * 1.5,
               String(format: "smart shuffle    keys that mix well %.0f%% of steps, %.0f%% in a plain shuffle", smart.keys / steps * 100, plain.keys / steps * 100))
        report(smart.tempo < plain.tempo * 0.7,
               String(format: "smart shuffle    tempo gap %.2f octave a step, %.2f in a plain shuffle", smart.tempo / steps, plain.tempo / steps))
        report(smart.artist < plain.artist * 0.5,
               String(format: "smart shuffle    same artist %.1f%% of steps, %.1f%% in a plain shuffle", smart.artist / steps * 100, plain.artist / steps * 100))

        // The same songs in four groups that sound alike, at an energy for each group.
        let grouped = items.enumerated().map { i, item in
            var item = item
            item.key = nil
            item.bpm = nil
            item.direction = (0 ..< 4).map { $0 == i % 4 ? 1 : 0 }
            item.energy = Double(i % 4) / 4
            return item
        }
        let groups = Dictionary(uniqueKeysWithValues: grouped.map { ($0.id, $0.direction!) })
        var together = (smart: 0, plain: 0)
        for _ in 0 ..< runs {
            for (ids, plain) in [(order(grouped, using: &random), false), (grouped.map(\.id).shuffled(using: &random), true)] {
                let same = zip(ids, ids.dropFirst()).filter { groups[$0] == groups[$1] }.count
                if plain { together.plain += same } else { together.smart += same }
            }
        }
        report(Double(together.smart) > Double(together.plain) * 1.8,
               String(format: "smart shuffle    a song that sounds alike follows in %.0f%% of steps, %.0f%% in a plain shuffle",
                      Double(together.smart) / steps * 100, Double(together.plain) / steps * 100))

        // The five songs played last open a shuffle less often than the others.
        let recent = ["s0", "s1", "s2", "s3", "s4"]
        var recentFirst = 0
        for _ in 0 ..< runs where recent.contains(order(items, recent: recent, using: &random)[0]) { recentFirst += 1 }
        report(Double(recentFirst) / Double(runs) < 0.25 * 0.5,
               String(format: "smart shuffle    a recent song opens %.0f%% of shuffles, 25%% by chance", Double(recentFirst) / Double(runs) * 100))
        report(order(items, first: "s7", using: &random).first == "s7", "smart shuffle    the song that plays stays first")
    }
}
