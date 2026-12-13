import Foundation

/// The Smart order of the albums, the same on the iPhone and in the Mac's vinyl cabinet:
///
/// - Albums added today or yesterday come near the top, though not always first, and sink fast after the second day.
/// - Albums played lately, albums of the artists played lately and albums played often fill the top. Albums never
///   played don't, unless they were added lately.
/// - A few albums never played that are like the music played lately (the same artist, the same genres) are spread
///   between them, a few places apart, to find new music in the library.
/// - The other albums never played come last, in a random order.
///
/// Each kind is drawn with odds that grow with its weight, so the order changes from one draw to the next.
enum SmartOrder {
    /// What the order knows about one album.
    struct Signals: Sendable, Equatable {
        /// Every play counted.
        var plays = 0
        /// Plays counted with less weight the older they are, half after `playHalfLife`.
        var recentPlays = 0.0
        var lastPlayed: Date?
        /// When the album's newest song came to the library. A move of the files doesn't count as an arrival.
        var arrived: Date?
        var artist = ""
        /// Lowercased.
        var genres: Set<String> = []
    }

    static let playHalfLife: TimeInterval = 7 * 86400
    /// Albums added lately weigh half as much after this, a sixteenth after twice this, and nothing extra after
    /// `freshWindow`: an album that came the day before still leads, and one of three days ago weighs less than an album
    /// played a few times.
    static let freshHalfLife: TimeInterval = 86400
    static let freshWindow: TimeInterval = 3 * 86400
    /// The weight of an album added just now, against the weight of one play for the others.
    static let freshWeight = 300.0
    /// A never played album at least this alike to the music played lately is spread near the top.
    static let similarEnough = 0.15

    /// Plays counted with less weight the older they are: `score` as it was at `last`, read at `now`.
    static func decayed(_ score: Double, since last: Date, now: Date) -> Double {
        score * pow(0.5, max(0, now.timeIntervalSince(last)) / playHalfLife)
    }

    static func arrange<Item>(_ items: [Item], signals: (Item) -> Signals, now: Date = Date(),
                              using random: inout some RandomNumberGenerator) -> [Item]
    {
        let all = items.map(signals)
        // The artists and the genres played lately.
        var artistRecent: [String: Double] = [:]
        var taste: [String: Double] = [:]
        for s in all where s.plays > 0 {
            artistRecent[s.artist.lowercased(), default: 0] += s.recentPlays
            let weight = s.recentPlays + 0.1 * Double(min(s.plays, 20))
            for genre in s.genres { taste[genre, default: 0] += weight }
        }
        let tasteMax = taste.values.max() ?? 0

        var known: [(index: Int, key: Double)] = []
        var similar: [(index: Int, key: Double)] = []
        var other: [Int] = []
        for (i, s) in all.enumerated() {
            let artistLift = max(0, (artistRecent[s.artist.lowercased()] ?? 0) - s.recentPlays)
            let weight = Self.weight(s, artistLift: artistLift, now: now)
            if weight > 0 {
                known.append((i, key(weight, &random)))
                continue
            }
            let alike = similarity(s, artistLift: artistLift, taste: taste, tasteMax: tasteMax)
            if alike >= similarEnough {
                similar.append((i, key(1 + 30 * alike, &random)))
            } else {
                other.append(i)
            }
        }
        known.sort { $0.key > $1.key }
        similar.sort { $0.key > $1.key }
        other.shuffle(using: &random)

        // The similar albums go between the others: the first after three to five of them, then every four to six.
        var order: [Int] = []
        order.reserveCapacity(items.count)
        var nextSimilar = Int.random(in: 3 ... 5, using: &random)
        var s = 0
        for (n, entry) in known.enumerated() {
            if n == nextSimilar, s < similar.count {
                order.append(similar[s].index)
                s += 1
                nextSimilar += Int.random(in: 4 ... 6, using: &random)
            }
            order.append(entry.index)
        }
        order += similar.dropFirst(s).map(\.index) + other
        return order.map { items[$0] }
    }

    /// The weight of an album played or added lately, or 0 for an album that is neither.
    static func weight(_ s: Signals, artistLift: Double, now: Date) -> Double {
        var weight = 0.0
        if s.plays > 0 {
            weight += Double(s.plays) + 15 * s.recentPlays + 6 * artistLift
            if let last = s.lastPlayed { weight += 30 * pow(0.5, max(0, now.timeIntervalSince(last)) / (2 * 86400)) }
        }
        if let arrived = s.arrived {
            let age = max(0, now.timeIntervalSince(arrived))
            if age < freshWindow { weight += freshWeight * pow(0.5, pow(age / freshHalfLife, 2)) }
        }
        return weight
    }

    /// How much an album never played is like the music played lately, from 0 to 2: its artist played lately, and its
    /// genres among the ones played lately.
    static func similarity(_ s: Signals, artistLift: Double, taste: [String: Double], tasteMax: Double) -> Double {
        let artist = min(1, artistLift / 2)
        guard tasteMax > 0, !s.genres.isEmpty else { return artist }
        let genres = s.genres.map { (taste[$0] ?? 0) / tasteMax }.max() ?? 0
        return artist + genres
    }

    /// A weighted draw without repeats: a random number raised to 1 / weight, and the largest keys come first.
    private static func key(_ weight: Double, _ random: inout some RandomNumberGenerator) -> Double {
        pow(Double.random(in: Double.ulpOfOne ..< 1, using: &random), 1 / weight)
    }

    static func arrange<Item>(_ items: [Item], signals: (Item) -> Signals, now: Date = Date()) -> [Item] {
        var random = SystemRandomNumberGenerator()
        return arrange(items, signals: signals, now: now, using: &random)
    }

    /// The order with nothing known but the plays.
    static func arrange<Item>(_ items: [Item], plays: (Item) -> Int, using random: inout some RandomNumberGenerator) -> [Item] {
        arrange(items, signals: { Signals(plays: plays($0)) }, using: &random)
    }

    static func arrange<Item>(_ items: [Item], plays: (Item) -> Int) -> [Item] {
        var random = SystemRandomNumberGenerator()
        return arrange(items, plays: plays, using: &random)
    }
}
