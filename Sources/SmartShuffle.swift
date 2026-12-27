import Accelerate
import Foundation

/// The order of a shuffled album or playlist and of a preset's queue, on the Mac, the iPhone and the Apple TV. It is new
/// each time, and it is planned the way a DJ plans a set, so that every song leads into the next one:
/// - the keys of two neighbours mix on the Camelot wheel: the same key, a fifth up or down, or the relative major or minor
/// - their tempos are close enough to blend, or one is double the other. The tempos are the ones that people tap along to,
///   which Analyze saves (`PerceivedTempo`), so a ballad that a beat tracker counts at 120 BPM stays with the other slow
///   songs at 60
/// - when Analyze measured the songs (`SongSound`), the energy, the danceability, the mood, the density of the notes and the
///   instruments change in small steps, and neighbours sound alike
/// - two songs of the same artist, or of the same album in a playlist, rarely follow each other
/// - songs played lately go towards the end, so a new shuffle doesn't open with the same few songs
///
/// Each step from one song to the next has a cost (`Costs.step`). A first order is drawn song by song, where a song that
/// follows well is likelier, and then the whole of it is improved (`improve`), since songs picked one after the other leave
/// the ones that fit nowhere for the end. Chance stays part of every cost, so no two shuffles come out alike.
enum SmartShuffle {
    struct Item: Sendable {
        var id: String
        var artist: String
        var album: String
        /// Pitch class from C, and the mode.
        var key: (tonic: Int, minor: Bool)?
        var bpm: Double?
        /// How the song sounds next to the others of the library, once Analyze measured it.
        var sound: SoundLibrary.Heard?
    }

    /// How strongly each rule weighs. A song that costs one more than another is picked a third as often.
    enum Weights {
        /// For the steps between two keys on the Camelot wheel: the same key, a neighbour that mixes well, two steps, which
        /// sound like a change, and more, which clash.
        static let keys = [0, 0.1, 1.5, 2.6, 3.2]
        /// For two tempos too far apart to blend, and for each doubling between them.
        static let tempoBlend = 2.4
        static let tempoOctave = 1.5
        /// A song at half or double the tempo keeps the beat, but the change is heard, so it counts as this many octaves.
        static let tempoDouble = 0.12
        /// For a jump across the whole library in each trait. A big jump costs more than two small ones.
        static let traits: [(trait: SongTrait, weight: Double)] = [
            (.energy, 5), (.danceability, 2.6), (.happiness, 2.2), (.pace, 1.6), (.acoustic, 1.8),
        ]
        /// For two songs without an instrument in common, less the more of them they share.
        static let instruments = 2.2
        /// For two songs that sound nothing alike, less the more alike they sound.
        static let sound = 2.6
        /// For a value that one of the two songs doesn't have, about what two songs taken by chance cost.
        static let unknownKey = 1.8, unknownTempo = 1.6
        /// The same artist one, two and three songs later.
        static let sameArtist = [3.0, 1.2, 0.5]
        static let sameAlbum = 0.9
        /// For a song played lately at the start of the order, less the later it comes and the older its play.
        static let recent = 3.0
        /// The part of chance in each step, which makes other neighbours likely in every shuffle. A short list has few good
        /// orders, so chance counts more there: this much more, shared by the songs.
        static let chance = 0.9, chanceOfFew = 45.0
    }

    /// The order of `items`, with `first` first when given. `recent` lists song ids played lately, the latest first.
    static func order<R: RandomNumberGenerator>(_ items: [Item], first: String? = nil, recent: [String] = [], using random: inout R) -> [String] {
        guard items.count > 1 else { return items.map(\.id) }
        let lately = Dictionary(recent.prefix(items.count * 2).enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // A play counts less the further back it is in the list of plays.
        let recency = items.map { item in
            lately[item.id].map { Weights.recent * (1 - Double($0) / Double(max(1, items.count * 2))) } ?? 0
        }
        let costs = Costs(items, seed: random.next())
        // The opening song is drawn by chance, and only steers clear of recent plays.
        let opening = first.flatMap { id in items.firstIndex { $0.id == id } } ?? pick(recency.map { -$0 }, using: &random)
        var order = follow([opening], among: items.indices.filter { $0 != opening }, count: items.count, on: costs, price: recency, using: &random)
        var spare: [Int] = []
        improve(&order, spare: &spare, on: costs, recency: recency, fixed: 1, using: &random)
        return order.map { items[$0].id }
    }

    static func order(_ items: [Item], first: String? = nil, recent: [String] = []) -> [String] {
        var random = SystemRandomNumberGenerator()
        return order(items, first: first, recent: recent, using: &random)
    }

    /// A queue out of more songs than it takes, for a preset: the songs that match best and follow each other best.
    struct Choice {
        /// What each song costs for matching less well, or for playing in the last queue.
        var prices: [Double]
        /// The songs that count as the same one, such as a song and its live take, share a number.
        var titles: [Int]
        /// The songs to start from, as indices, which keep to the rules of the queue already.
        var start: [Int]
        /// The most songs by one artist, unless the start has more.
        var most: Int
    }

    /// Picks and orders the songs of a queue. The queue follows `after`, the song that plays, when given.
    static func queue<R: RandomNumberGenerator>(of items: [Item], _ choice: Choice, after: Item? = nil, using random: inout R) -> [String] {
        guard choice.start.count > 1 || after != nil else { return choice.start.map { items[$0].id } }
        let all = items + (after.map { [$0] } ?? [])
        let costs = Costs(all, seed: random.next(), choice: choice)
        let still = [Double](repeating: 0, count: all.count)
        let opening = after == nil ? choice.start.randomElement(using: &random)! : items.count
        let picked = Set(choice.start)
        var order = follow([opening], among: choice.start.filter { $0 != opening }, count: all.count, on: costs, price: still, using: &random)
        var spare = items.indices.filter { !picked.contains($0) }
        improve(&order, spare: &spare, on: costs, recency: still, fixed: after == nil ? 0 : 1, using: &random)
        return order.filter { $0 < items.count }.map { items[$0].id }
    }

    /// Adds songs to `order` one by one, each drawn from all the songs left, weighed by how well it follows.
    private static func follow<R: RandomNumberGenerator>(_ order: [Int], among songs: [Int], count: Int, on costs: Costs, price: [Double],
                                                         using random: inout R) -> [Int] {
        var order = order, left = songs
        while !left.isEmpty {
            let scores = left.map { song -> Double in
                var cost = price[song] + costs.step(order[order.count - 1], song)
                for lag in 1 ... 3 where order.count >= lag { cost += costs.apart(order[order.count - lag], song, lag) }
                return -cost
            }
            let i = pick(scores, using: &random)
            order.append(left[i])
            left.swapAt(i, left.count - 1)
            left.removeLast()
        }
        return order
    }

    /// Improves a whole order: turns parts of it around, moves songs to where they fit better, and for a queue swaps songs for
    /// others that match. A change that costs more is taken now and then at first, and seldom at the end, which gets the
    /// order out of a dead end. The first `fixed` songs stay.
    private static func improve<R: RandomNumberGenerator>(_ order: inout [Int], spare: inout [Int], on costs: Costs, recency: [Double], fixed: Int,
                                                          using random: inout R) {
        let count = order.count, open = count - fixed
        guard open > 0, count > 2 || !spare.isEmpty else { return }
        let rounds = min(3000 + 150 * count, 50000), hot = 0.8, cold = 0.08
        let late = recency.contains { $0 > 0 } ? recency.map { $0 / Double(max(count - 1, 1)) } : nil

        /// The cost of the pairs up to three songs apart that lie across one of the seams, where a seam at 4 is between the
        /// fourth and the fifth song. A pair across two seams counts once.
        func across(_ seams: [Int]) -> Double {
            var cost = 0.0
            for (s, seam) in seams.enumerated() {
                for lag in 1 ... 3 {
                    for from in max(seam - lag, 0) ..< seam where from + lag < count {
                        if s > 0, seams[s - 1] > from { continue }
                        cost += costs.apart(order[from], order[from + lag], lag)
                        if lag == 1 { cost += costs.step(order[from], order[from + 1]) }
                    }
                }
            }
            return cost
        }
        func lateness(_ range: ClosedRange<Int>) -> Double {
            guard let late else { return 0 }
            return range.reduce(0) { $0 - late[order[$1]] * Double($1) }
        }

        for round in 0 ..< rounds {
            let heat = hot * pow(cold / hot, Double(round) / Double(rounds))
            func keeps(_ change: Double) -> Bool { change <= 0 || Double.random(in: 0 ..< 1, using: &random) < exp(-change / heat) }
            let kind = Int.random(in: 0 ..< (spare.isEmpty ? 2 : 3), using: &random)
            if kind == 2 {
                // Another song takes the place of one.
                let at = Int.random(in: fixed ..< count, using: &random), other = Int.random(in: spare.indices, using: &random)
                let song = order[at], new = spare[other]
                guard costs.allows(new, instead: song, in: order) else { continue }
                let before = across([at, at + 1]) + costs.price[song]
                order[at] = new
                if keeps(across([at, at + 1]) + costs.price[new] - before) { spare[other] = song } else { order[at] = song }
                continue
            }
            guard open > 1 else { continue }
            var a = Int.random(in: fixed ..< count, using: &random), b = Int.random(in: fixed ..< count, using: &random)
            guard a != b else { continue }
            if a > b { swap(&a, &b) }
            if kind == 0 {
                // The songs from a to b play in the opposite order.
                let before = across([a, b + 1]) + lateness(a ... b)
                order[a ... b].reverse()
                if !keeps(across([a, b + 1]) + lateness(a ... b) - before) { order[a ... b].reverse() }
            } else {
                // Up to three songs move from one end of the part from a to b to the other end.
                let length = min(Int.random(in: 1 ... 3, using: &random), b - a), back = Bool.random(using: &random)
                let before = across(back ? [a, b + 1 - length, b + 1] : [a, a + length, b + 1]) + lateness(a ... b)
                rotate(&order, a, b, by: back ? b + 1 - a - length : length)
                let after = across(back ? [a, a + length, b + 1] : [a, b + 1 - length, b + 1]) + lateness(a ... b)
                if !keeps(after - before) { rotate(&order, a, b, by: back ? length : b + 1 - a - length) }
            }
        }
    }

    /// Moves the first `by` songs of the part from a to b behind the others.
    private static func rotate(_ order: inout [Int], _ a: Int, _ b: Int, by: Int) {
        order[a ..< a + by].reverse()
        order[a + by ... b].reverse()
        order[a ... b].reverse()
    }

    /// Draws an index with a chance in proportion to `exp(score)`.
    private static func pick<R: RandomNumberGenerator>(_ scores: [Double], using random: inout R) -> Int {
        let top = scores.max() ?? 0
        let weights = scores.map { exp($0 - top) }
        var target = Double.random(in: 0 ..< weights.reduce(0, +), using: &random)
        for (i, weight) in weights.enumerated() {
            target -= weight
            if target < 0 { return i }
        }
        return weights.count - 1
    }

    /// How alike two songs sound, from 0 for not at all to 1 for the same.
    static func likeness(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        return min(max(Double(vDSP.dot(a, b)), 0), 1)
    }

    // MARK: Costs

    /// The songs of an order, with their values next to each other, since an order compares them many thousand times.
    struct Costs {
        /// The number on the Camelot wheel from 0, and the mode. Nil without a key.
        private let keys: [(number: Int, minor: Bool)?]
        /// The tempos in octaves, where 60 and 120 are 1 apart. Not a number without a tempo.
        private let tempos: [Double]
        /// Whether Analyze measured each song, its places in the traits that count, and its direction, song after song.
        private let measured: [Bool]
        private let places: [Double]
        private let directions: [Float]
        /// How much of each instrument the songs have, song after song.
        private let amounts: [Float]
        private let weights: [Double]
        private let size: Int
        /// Songs with the same number have the same artist or album. Under 0 for a song without one.
        private let artists: [Int], albums: [Int]
        let price: [Double]
        private let titles: [Int], most: Int
        private let seed: UInt64
        /// Values that at least one song of the order has.
        private let hasKeys: Bool, hasTempos: Bool, hasSounds: Bool
        /// What a step to or from a song that Analyze didn't measure costs.
        private let unknownSound: Double
        private let chance: Double

        init(_ items: [Item], seed: UInt64, choice: Choice? = nil) {
            func numbers(_ names: [String]) -> [Int] {
                var known: [String: Int] = [:]
                return names.enumerated().map { i, name in
                    if name.isEmpty { return -i - 1 }
                    let plain = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                    known[plain] = known[plain] ?? known.count
                    return known[plain]!
                }
            }
            keys = items.map { $0.key.map { (camelotNumber($0) - 1, $0.minor) } }
            tempos = items.map { ($0.bpm ?? 0) > 0 ? log2($0.bpm!) : .nan }
            let size = items.lazy.compactMap { $0.sound?.direction.count }.first ?? 0
            let traits = Weights.traits.map { SongTrait.allCases.firstIndex(of: $0.trait)! }
            measured = items.map { $0.sound.map { $0.direction.count == size } ?? false }
            places = items.flatMap { item in traits.map { item.sound?.places[$0] ?? 0 } }
            directions = zip(items, measured).flatMap { $1 ? $0.sound!.direction : [Float](repeating: 0, count: size) }
            let instruments = SongTrait.instruments.count
            amounts = items.flatMap { item in item.sound.flatMap { $0.amounts.count == instruments ? $0.amounts : nil } ?? [Float](repeating: 0, count: instruments) }
            weights = Weights.traits.map(\.weight)
            self.size = size
            artists = numbers(items.map(\.artist))
            albums = numbers(items.map(\.album))
            var price = [Double](repeating: 0, count: items.count), titles = items.indices.map { -$0 - 1 }, most = Int.max
            if let choice {
                price.replaceSubrange(choice.prices.indices, with: choice.prices)
                titles.replaceSubrange(choice.titles.indices, with: choice.titles)
                let started = Dictionary(grouping: choice.start, by: { [artists] in artists[$0] })
                most = max(choice.most, started.values.map(\.count).max() ?? 0)
            }
            self.price = price
            self.titles = titles
            self.most = most
            self.seed = seed
            hasKeys = keys.contains { $0 != nil }
            hasTempos = tempos.contains { !$0.isNaN }
            hasSounds = measured.contains(true)
            chance = Weights.chance + Weights.chanceOfFew / Double(max(items.count, 1))
            unknownSound = weights.reduce(Weights.sound * 0.72 + Weights.instruments * 0.45) { $0 + SmartShuffle.jump(0.3) * $1 }
        }

        /// What it costs to play `b` right after `a`, whoever plays them.
        func step(_ a: Int, _ b: Int) -> Double {
            var cost = chance * luck(a, b)
            if hasKeys {
                if let from = keys[a], let to = keys[b] {
                    let diff = abs(from.number - to.number)
                    cost += Weights.keys[min(min(diff, 12 - diff) + (from.minor == to.minor ? 0 : 1), Weights.keys.count - 1)]
                } else {
                    cost += Weights.unknownKey
                }
            }
            if hasTempos {
                let gap = abs(tempos[a] - tempos[b])
                cost += gap.isNaN ? Weights.unknownTempo : SmartShuffle.tempoCost(gap)
            }
            if hasSounds {
                if measured[a], measured[b] {
                    let alike = directions.withUnsafeBufferPointer { all in
                        var dot: Float = 0
                        vDSP_dotpr(all.baseAddress! + a * size, 1, all.baseAddress! + b * size, 1, &dot, vDSP_Length(size))
                        return min(max(Double(dot), 0), 1)
                    }
                    cost += Weights.sound * (1 - alike)
                    let from = a * weights.count, to = b * weights.count
                    for t in weights.indices { cost += weights[t] * SmartShuffle.jump(places[from + t] - places[to + t]) }
                    cost += Weights.instruments * apartInInstruments(a, b)
                } else {
                    cost += unknownSound
                }
            }
            return cost
        }

        /// The share of the instruments of two songs that only one of them has, from 0 to 1. Songs with next to no instrument
        /// that Muskey knows have nothing to differ in.
        private func apartInInstruments(_ a: Int, _ b: Int) -> Double {
            let count = SongTrait.instruments.count
            var apart: Float = 0, most: Float = 0
            amounts.withUnsafeBufferPointer { all in
                for i in 0 ..< count {
                    let from = all[a * count + i], to = all[b * count + i]
                    apart += abs(from - to)
                    most += max(from, to)
                }
            }
            return Double(apart / max(most, 0.5))
        }

        /// What it costs that two songs of one artist or one album are only `lag` songs apart.
        func apart(_ a: Int, _ b: Int, _ lag: Int) -> Double {
            (artists[a] == artists[b] ? Weights.sameArtist[lag - 1] : 0) + (lag == 1 && albums[a] == albums[b] ? Weights.sameAlbum : 0)
        }

        /// Whether a queue can have `new` in the place of `old`: no song twice, and few by one artist.
        func allows(_ new: Int, instead old: Int, in order: [Int]) -> Bool {
            var same = 1
            for song in order where song != old {
                if titles[song] == titles[new] { return false }
                if artists[song] == artists[new] { same += 1 }
            }
            return same <= most || artists[new] == artists[old]
        }

        /// The chance in a step, from 0 to 1: the same for two songs in one shuffle, and another one in the next shuffle.
        private func luck(_ a: Int, _ b: Int) -> Double {
            var mixed = Seeded(state: seed &+ UInt64(min(a, b)) &* 0x1_0000_0001 &+ UInt64(max(a, b)) &* 0x9E37_79B1)
            return Double(mixed.next() >> 11) / Double(1 << 53)
        }
    }

    /// The part of a trait's weight that a jump costs: little for a small step, and all of it for the whole library.
    static func jump(_ distance: Double) -> Double { 0.35 * abs(distance) + 0.65 * distance * distance }

    /// What a gap between two tempos costs, in octaves: next to nothing within 3%, which nobody hears once two songs are
    /// blended, and most of it from 10% on, where they don't blend any more.
    static func tempoCost(_ octaves: Double) -> Double {
        let gap = min(octaves, abs(octaves - 1) + Weights.tempoDouble)
        return Weights.tempoBlend * gap * gap / (gap * gap + 0.12 * 0.12) + Weights.tempoOctave * gap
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
        let gaps = [(120.0, 122.0), (120, 126), (70, 140), (120, 135), (120, 160)].map { tempoCost(tempoGap($0.0, $0.1)) }
        report(gaps[0] < 0.2 && gaps[1] < gaps[3] && gaps[2] < gaps[3] && gaps[3] < gaps[4],
               "smart shuffle    a close tempo and double the tempo cost less than one that doesn't blend")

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
        // Debug builds run fewer shuffles, since unoptimised code takes thirty times as long.
        #if DEBUG
            let runs = 40
        #else
            let runs = 200
        #endif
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

        // One song without a key leaves the keys of the others in play, and the last songs follow each other as well as the first.
        var gap = items
        gap[3].key = nil
        var mixed = 0, counted = 0, head = 0, tail = 0
        for _ in 0 ..< runs {
            let good = order(gap, using: &random)
            for (at, (a, b)) in zip(good, good.dropFirst()).enumerated() {
                guard let x = byID[a]!.key, let y = byID[b]!.key, a != "s3", b != "s3" else { continue }
                counted += 1
                if camelotDistance(x, y) <= 1 {
                    mixed += 1
                    if at < 9 { head += 1 } else if at >= 10 { tail += 1 }
                }
            }
        }
        report(Double(mixed) / Double(counted) > plain.keys / steps * 1.5 && Double(tail) > Double(head) * 0.8,
               String(format: "smart shuffle    keys that mix well %.0f%% of steps around a song without one, %d in the first half and %d in the last",
                      Double(mixed) / Double(counted) * 100, head, tail))

        // A queue of 12 out of 48 songs by 12 artists, where two of them are the same song: it keeps to its rules, leads better from
        // song to song than the songs that it started from, and follows the song that plays.
        let pool = (0 ..< 48).map { i in
            Item(id: "p\(i)", artist: "Artist \(i % 12)", album: "", key: ((i * 7) % 12, i % 3 == 0), bpm: 70 + Double((i * 29) % 90))
        }
        let poolByID = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0) })
        var rules = true, chained = 0, drawn = 0, followed = 0, matching = 0.0
        for _ in 0 ..< runs {
            let start = Array(pool.indices.shuffled(using: &random).prefix(12)), titles = pool.indices.map { $0 == 47 ? 46 : $0 }
            guard Set(start.map { titles[$0] }).count == 12 else { continue }
            let choice = Choice(prices: pool.indices.map { Double($0) / 24 }, titles: titles, start: start, most: 2)
            let ids = queue(of: pool, choice, after: items[7], using: &random)
            let artists = Dictionary(grouping: ids) { poolByID[$0]!.artist }.values.map(\.count).max() ?? 0
            let allowed = max(2, Dictionary(grouping: start) { pool[$0].artist }.values.map(\.count).max() ?? 0)
            rules = rules && ids.count == 12 && Set(ids).count == 12 && artists <= allowed && !(ids.contains("p46") && ids.contains("p47"))
            for (a, b) in zip(ids, ids.dropFirst()) where camelotDistance(poolByID[a]!.key!, poolByID[b]!.key!) <= 1 { chained += 1 }
            for (a, b) in zip(start, start.dropFirst()) where camelotDistance(pool[a].key!, pool[b].key!) <= 1 { drawn += 1 }
            if camelotDistance(items[7].key!, poolByID[ids[0]]!.key!) <= 1 { followed += 1 }
            matching += ids.reduce(0) { $0 + Double($1.dropFirst())! } / 12 / Double(runs)
        }
        report(rules, "smart shuffle    a queue has every song once, no song in two versions and few by one artist")
        report(chained > drawn * 2 && followed > runs / 2 && matching < 23.5,
               String(format: "smart shuffle    a queue has %d steps that mix where the drawn songs had %d, and follows the song that plays in %d of %d",
                      chained, drawn, followed, runs))

        // The same songs in four groups that sound alike, at an energy for each group.
        let grouped = items.enumerated().map { i, item in
            var item = item
            item.key = nil
            item.bpm = nil
            item.sound = SoundLibrary.Heard(places: SongTrait.allCases.map { $0 == .energy ? Double(i % 4) / 4 : 0.5 }, direction: (0 ..< 4).map { $0 == i % 4 ? 1 : 0 })
            return item
        }
        let groups = Dictionary(uniqueKeysWithValues: grouped.map { ($0.id, $0.sound!.direction) })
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
