import Foundation

/// A kind of song to play, such as Sleep, or whatever a few songs picked as examples have in common. Playing it makes a
/// new queue of songs of the library that match, every time.
struct SongPreset: Codable, Equatable, Identifiable, Sendable {
    /// Where the songs of the preset stand in a trait: around `middle`, mostly within `spread` of it.
    struct Range: Codable, Equatable, Sendable {
        var middle: Double
        var spread: Double
    }

    /// A song that the preset was made from. It carries its measures, so the preset plays the same after the song is
    /// deleted, and on a device that never had it.
    struct Example: Codable, Equatable, Sendable {
        var title: String
        var artist: String
        var album: String?
        var duration: Double
        var sound: String
        var bpm: Double?

        /// The song that it is, whatever was measured of it since.
        var mark: Substring { SongSound.mark(sound) }
    }

    var id: String
    var name: String
    var examples: [Example] = []
    /// The ranges that a preset of Muskey's comes with. The ones of a preset made from examples are worked out from them.
    var ranges: [SongTrait: Range] = [:]
    /// The instruments that somebody set by hand, each from 0 to 1.5 as the volume of an instrument in a song: 0 keeps the
    /// songs with it out of the queue, 1 says nothing about it, and more than 1 prefers the songs with a lot of it. The
    /// others are what the examples have in common.
    var instruments: [SongTrait: Double] = [:]
    /// When it was made and last changed, in seconds since 1970. Muskey's presets were made before every other.
    var made: Double
    var changed: Double
    /// Deleted, which the other devices have to learn.
    var removed: Bool?
    /// The painted picture of its cover. Without one, the cover has the grooves alone.
    var art: Art?

    init(id: String = UUID().uuidString, name: String, examples: [Example] = [], ranges: [SongTrait: Range] = [:], instruments: [SongTrait: Double] = [:],
         now: Date = Date()) {
        self.id = id
        self.name = name
        self.examples = examples
        self.ranges = ranges
        self.instruments = instruments
        made = now.timeIntervalSince1970
        changed = made
    }

    private enum Key: String, CodingKey { case id, name, examples, ranges, instruments, made, changed, removed, art }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        examples = try values.decodeIfPresent([Example].self, forKey: .examples) ?? []
        // A trait of a newer version is left out rather than failing the whole list.
        let ranges = try values.decodeIfPresent([String: Range].self, forKey: .ranges) ?? [:]
        self.ranges = Dictionary(uniqueKeysWithValues: ranges.compactMap { key, range in SongTrait(rawValue: key).map { ($0, range) } })
        if let instruments = try values.decodeIfPresent([String: Double].self, forKey: .instruments) {
            self.instruments = Dictionary(uniqueKeysWithValues: instruments.compactMap { key, value in SongTrait(rawValue: key).map { ($0, value) } })
        }
        made = try values.decodeIfPresent(Double.self, forKey: .made) ?? 0
        changed = try values.decodeIfPresent(Double.self, forKey: .changed) ?? made
        removed = try values.decodeIfPresent(Bool.self, forKey: .removed)
        art = try? values.decodeIfPresent(Art.self, forKey: .art)
        if !values.contains(.instruments), isStarter, let starter = Self.starters.first(where: { $0.id == id }) {
            // Saved before the instruments had circles, when the ranges held them.
            self.ranges = starter.ranges
            instruments = starter.instruments
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        if !examples.isEmpty { try values.encode(examples, forKey: .examples) }
        if !ranges.isEmpty { try values.encode(Dictionary(uniqueKeysWithValues: ranges.map { ($0.key.rawValue, $0.value) }), forKey: .ranges) }
        if !instruments.isEmpty || isStarter {
            try values.encode(Dictionary(uniqueKeysWithValues: instruments.map { ($0.key.rawValue, $0.value) }), forKey: .instruments)
        }
        try values.encode(made, forKey: .made)
        try values.encode(changed, forKey: .changed)
        try values.encodeIfPresent(removed, forKey: .removed)
        try values.encodeIfPresent(art, forKey: .art)
    }

    // MARK: Muskey's presets

    private static func starter(_ id: String, _ name: String, _ ranges: [SongTrait: (Double, Double)], _ instruments: [SongTrait: Double] = [:]) -> SongPreset {
        var preset = SongPreset(id: "muskey." + id, name: name, ranges: ranges.mapValues { Range(middle: $0.0, spread: $0.1) }, instruments: instruments)
        preset.made = 0
        preset.changed = 0
        return preset
    }

    /// The presets that Muskey comes with, which need no examples.
    static let starters: [SongPreset] = [
        starter("happy-electronic", String(localized: "Happy upbeat electronic"),
                [.happiness: (0.88, 0.15), .energy: (0.8, 0.2), .danceability: (0.75, 0.25), .acoustic: (0.15, 0.2)], [.synthesizer: 1.4, .rap: 0.4]),
        starter("slow-danceable", String(localized: "Slow and danceable"),
                [.danceability: (0.85, 0.15), .energy: (0.35, 0.2), .pace: (0.3, 0.2), .tempo: (0.3, 0.22)]),
        starter("electric-guitar", String(localized: "Instrumental electric guitar"), [:], [.electricGuitar: 1.5, .vocals: 0]),
        starter("contemplative", String(localized: "Contemplative"),
                [.energy: (0.2, 0.15), .happiness: (0.15, 0.15), .danceability: (0.25, 0.25)], [.vocals: 0.3, .drums: 0.5]),
        starter("calm", String(localized: "Calm"), [.energy: (0.15, 0.13), .acoustic: (0.85, 0.2), .pace: (0.3, 0.25), .happiness: (0.45, 0.25)]),
        starter("sleep", String(localized: "Sleep"), [.energy: (0.04, 0.08), .pace: (0.1, 0.15)], [.vocals: 0, .drums: 0]),
    ]

    /// The instruments before anybody set one by hand.
    var ownInstruments: [SongTrait: Double] { Self.starters.first { $0.id == id }?.instruments ?? [:] }

    /// A value of a slide: from 0 to 1.5 in steps of 0.01, with a catch at 1, which is hard to hit otherwise.
    static func caught(_ value: Double) -> Double {
        let value = (min(max(value, 0), 1.5) * 100).rounded() / 100
        return abs(value - 1) < 0.035 ? 1 : value
    }

    mutating func set(_ instrument: SongTrait, to value: Double) {
        // Rap is a voice too, so letting it in lets the vocals in.
        if instrument == .rap, value > 0.005, let vocals = instruments[.vocals], vocals < 0.005 { instruments[.vocals] = 1 }
        // Without songs and without a value of its own, 1 is what the instrument has anyway.
        instruments[instrument] = value == 1 && examples.isEmpty && ownInstruments[instrument] == nil && ranges[instrument] == nil ? nil : value
    }

    /// Keeps the songs with an instrument out, or lets them in again.
    mutating func toggle(_ instrument: SongTrait, at value: Double) { set(instrument, to: value > 0.005 ? 0 : 1) }

    /// Back to what the songs of the preset say, or to the value that a preset of Muskey's comes with.
    mutating func reset(_ instrument: SongTrait) { instruments[instrument] = ownInstruments[instrument] }

    /// Songs with this instrument and no other. The second time, every instrument is back.
    mutating func only(_ instrument: SongTrait) {
        var alone = Dictionary(uniqueKeysWithValues: SongTrait.instruments.map { ($0, $0 == instrument ? 1.5 : 0) })
        if instrument == .rap { alone[.vocals] = 1 }
        instruments = instruments == alone ? ownInstruments : alone
    }

    /// It has something to pick songs by.
    var hasWishes: Bool { !examples.isEmpty || !ranges.isEmpty || !instruments.isEmpty }

    var isStarter: Bool { id.hasPrefix("muskey.") }
}

/// The presets of a library, shared by its devices: each device keeps every change with its time, and the newer change of
/// each preset wins when two lists meet.
struct SongPresetList: Codable, Equatable, Sendable {
    /// The presets that were made, changed or deleted, by id. A preset of Muskey's is here only once it was changed.
    private(set) var presets: [String: SongPreset] = [:]

    /// The presets to show, the oldest first, with Muskey's before the others.
    var shown: [SongPreset] {
        let own = presets.values.filter { !$0.isStarter && $0.removed != true }.sorted { ($0.made, $0.id) < ($1.made, $1.id) }
        return SongPreset.starters.compactMap { starter in presets[starter.id].map { $0.removed == true ? nil : $0 } ?? starter } + own
    }

    /// The painted pictures of the other presets, which a new one has to differ from.
    func arts(besides id: String) -> [SongPreset.Art] { shown.filter { $0.id != id }.compactMap(\.art) }

    subscript(_ id: String) -> SongPreset? { presets[id] ?? SongPreset.starters.first { $0.id == id } }

    mutating func save(_ preset: SongPreset, now: Date = Date()) {
        var preset = preset
        preset.changed = max(now.timeIntervalSince1970, (presets[preset.id]?.changed ?? 0) + 0.001)
        presets[preset.id] = preset
    }

    mutating func remove(_ id: String, now: Date = Date()) {
        guard var preset = self[id] else { return }
        preset.removed = true
        preset.examples = []
        preset.instruments = [:]
        preset.art = nil
        save(preset, now: now)
    }

    /// True when the other list had something newer.
    @discardableResult
    mutating func merge(_ other: SongPresetList) -> Bool {
        var changed = false
        for (id, preset) in other.presets where preset.changed > (presets[id]?.changed ?? -1) {
            presets[id] = preset
            changed = true
        }
        return changed
    }
}

/// Finds the songs of a preset and makes queues of them.
enum PresetMixer {
    /// The songs of a queue.
    static let length = 30
    /// The fewest measured songs that a preset picks from.
    static let fewest = 30

    /// The ranges of what the examples have in common. A trait that they agree on gets a narrow range, and one that they
    /// differ in a range as wide as the library, which says nothing. A few songs always agree on something by chance, so
    /// each range starts from the library's and narrows with every example.
    static func fit(_ examples: [[Double]]) -> [SongTrait: SongPreset.Range] {
        guard !examples.isEmpty else { return [:] }
        let count = Double(examples.count), library = 0.29, trust = 2.0
        return Dictionary(uniqueKeysWithValues: SongTrait.allCases.enumerated().map { t, trait in
            let places = examples.map { $0[t] }
            let middle = (places.reduce(0, +) + 0.15) / (count + 0.3)
            let squares = places.reduce(0) { $0 + ($1 - middle) * ($1 - middle) }
            return (trait, SongPreset.Range(middle: middle, spread: ((squares + trust * library * library / 1.6) / (count + trust)).squareRoot()))
        })
    }

    /// The ranges that a preset looks for in this library. An instrument that was set by hand has none.
    static func ranges(of preset: SongPreset, in library: SoundLibrary) -> [SongTrait: SongPreset.Range] {
        let examples = preset.examples.compactMap { example in SongSound(text: example.sound).map { library.read($0, bpm: example.bpm).places } }
        let ranges = examples.isEmpty ? preset.ranges : {
            // Songs added to a preset of Muskey's move its ranges, the more songs the further.
            let share = Double(examples.count) / Double(examples.count + 3)
            return fit(examples).merging(preset.ranges) { found, own in
                SongPreset.Range(middle: found.middle * share + own.middle * (1 - share), spread: found.spread * share + own.spread * (1 - share))
            }
        }()
        return ranges.filter { preset.instruments[$0.key] == nil }
    }

    /// How much of each instrument the preset wants, as the circles of its screen show it: what was set by hand, and for the
    /// others what the examples have in common, which moves away from 1 the more they agree.
    static func instruments(of preset: SongPreset, in library: SoundLibrary?) -> [SongTrait: Double] {
        let ranges = library.map { Self.ranges(of: preset, in: $0) } ?? [:]
        var wanted = Dictionary(uniqueKeysWithValues: SongTrait.instruments.map { instrument in
            if let set = preset.instruments[instrument] { return (instrument, set) }
            guard let range = ranges[instrument] else { return (instrument, 1) }
            let agreed = min(max(1 - range.spread / 0.29, 0) * 1.6, 1)
            let wanted = range.middle < 0.5 ? range.middle * 2 : range.middle + 0.5
            return (instrument, 1 + (wanted - 1) * agreed)
        })
        // Nobody raps in a song without vocals.
        if let vocals = wanted[.vocals], vocals < 0.005 { wanted[.rap] = 0 }
        return wanted
    }

    /// The ranges that say the most about the preset, narrow and away from the middle, for the screen that makes it. The
    /// instruments have circles there instead.
    static func telling(_ preset: SongPreset, in library: SoundLibrary) -> [(trait: SongTrait, range: SongPreset.Range)] {
        let ranges = ranges(of: preset, in: library).filter { !SongTrait.instruments.contains($0.key) }
        // What a preset of Muskey's looks for was chosen, so all of it tells something.
        if preset.examples.isEmpty { return SongTrait.allCases.compactMap { trait in ranges[trait].map { (trait, $0) } } }
        return telling(ranges)
    }

    static func telling(_ ranges: [SongTrait: SongPreset.Range], most: Int = 6) -> [(trait: SongTrait, range: SongPreset.Range)] {
        // How far the range is from the library's even spread, in nats.
        func news(_ range: SongPreset.Range) -> Double {
            let share = range.spread / 0.29, away = (range.middle - 0.5) / 0.29
            return 0.5 * (share * share + away * away - 1) - log(share)
        }
        return ranges.map { (trait: $0.key, range: $0.value) }.filter { news($0.range) > 0.45 }.sorted { news($0.range) > news($1.range) }
            .prefix(most).map { $0 }
    }

    /// How well every song of the library matches, as standard deviations over the library's mean, before the instruments
    /// that were set by hand.
    static func scores(_ preset: SongPreset, in library: SoundLibrary) -> [Double] {
        let ranges = ranges(of: preset, in: library)
        var byTraits = [Double](repeating: 0, count: library.count)
        for (trait, range) in ranges {
            for (i, place) in library.places(of: trait).enumerated() {
                let near = (Double(place) - range.middle) / range.spread, even = (Double(place) - 0.5) / 0.29
                byTraits[i] += 0.5 * (even * even - near * near)
            }
        }
        let directions = preset.examples.compactMap { example in SongSound(text: example.sound).map { library.read($0, bpm: example.bpm).direction } }
        guard !directions.isEmpty else { return standard(byTraits) }
        // A song may sound like all of the examples a little, or like one of them a lot.
        let likeness = directions.map(library.likeness)
        let bySound = (0 ..< library.count).map { i in
            let all = likeness.map { Double($0[i]) }
            return 0.5 * all.reduce(0, +) / Double(all.count) + 0.5 * (all.max() ?? 0)
        }
        return zip(standard(byTraits), standard(bySound)).map { ($0 + $1) / 2 }
    }

    /// What the instruments that were set by hand say about every song: how many standard deviations better or worse it
    /// matches, and how much it has of the instruments that are off, over the little that a song without them can have.
    static func wishes(_ preset: SongPreset, in library: SoundLibrary) -> (worth: [Double], barred: [Double]) {
        var worth = [Double](repeating: 0, count: library.count), barred = worth
        var most = worth, all = worth
        for (instrument, volume) in preset.instruments {
            guard let amounts = library.amounts(of: instrument) else { continue }
            for (i, amount) in amounts.enumerated() {
                // An instrument that plays half of the time is nearly as clear to hear as one that never stops.
                let amount = Double(amount), heard = 1.25 * amount / (amount + 0.25)
                if volume < 1 {
                    worth[i] -= 3 * (1 - volume) * heard
                    if volume < 0.01 { barred[i] += max(amount - trace, 0) }
                } else {
                    let wanted = min((volume - 1) * 2, 1) * heard
                    most[i] = max(most[i], wanted)
                    all[i] += wanted
                }
            }
        }
        // With the piano and the guitar raised, a song with either of them is as good, and one with both only a little better.
        for i in worth.indices { worth[i] += 3 * most[i] + 0.6 * (all[i] - most[i]) }
        return (worth, barred)
    }

    /// The most of an instrument that a song without it is measured to have.
    private static let trace = 0.1

    private static func standard(_ values: [Double]) -> [Double] {
        let mean = values.reduce(0, +) / Double(max(values.count, 1))
        let deviation = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(max(values.count, 1))).squareRoot()
        return values.map { deviation > 0 ? ($0 - mean) / deviation : 0 }
    }

    /// The songs that match, the best first: the ones well over the library's mean, but enough of them that two queues
    /// differ, which is two queues of songs in a big library, and at most a twelfth of it. Songs with an instrument that is
    /// off only come when hardly any song is without it.
    static func matches(_ preset: SongPreset, in library: SoundLibrary, among allowed: (String) -> Bool = { _ in true }) -> [String] {
        let wishes = Self.wishes(preset, in: library)
        var scores = Self.scores(preset, in: library)
        if !preset.instruments.isEmpty { scores = standard(zip(scores, wishes.worth).map { $0 + $1 }) }
        let open = library.ids.indices.filter { allowed(library.ids[$0]) }, clean = open.filter { wishes.barred[$0] <= 0 }
        let enough = clean.count >= fewestWithout
        if !enough { for i in open { scores[i] -= 20 * wishes.barred[i] } }
        let order = (enough ? clean : open).sorted { (scores[$0], library.ids[$1]) > (scores[$1], library.ids[$0]) }
        let good = order.prefix { scores[$0] > 1.3 }.count
        let least = min(length * 2, max(length * 4 / 3, library.count / 10))
        // Instruments split a library into the songs with and without them, and a whole half can be over the mean. The best songs
        // for three queues are enough of it.
        let most = min(library.count / 12, preset.instruments.isEmpty ? .max : length * 3)
        return order.prefix(min(max(good, least), max(least, most))).map { library.ids[$0] }
    }

    /// The songs that match a preset the best, for its editor, and whether Refresh has others to show.
    struct Closest: Equatable {
        var songs: [String] = []
        var more = false
    }

    /// The songs that match the best, without the ones that the preset was made from and without `passed`, which Refresh took
    /// off the list, by their marks. Once every song was passed, the list starts over. A song that the library has in several
    /// albums comes once.
    static func closest(to preset: SongPreset, in library: SoundLibrary, passed: inout Set<String>, most: Int = 12, sound: (String) -> String?) -> Closest {
        var seen = Set(preset.examples.map { String($0.mark) })
        let all = matches(preset, in: library).compactMap { id -> (id: String, mark: String)? in
            guard let mark = sound(id).map({ String(SongSound.mark($0)) }), seen.insert(mark).inserted else { return nil }
            return (id, mark)
        }
        var left = all.filter { !passed.contains($0.mark) }
        if left.isEmpty, !passed.isEmpty {
            passed = []
            left = all
        }
        return Closest(songs: left.prefix(most).map(\.id), more: all.count > min(left.count, most))
    }

    /// The fewest songs without an instrument that a preset with that instrument off is happy with.
    private static let fewestWithout = 10

    /// Names that songs are kept apart by in a queue.
    struct Names: Sendable {
        var artist: String
        var title: String
    }

    /// A new queue: songs drawn from the matches, the better ones more often, few by one artist, no song in two versions,
    /// and the songs of the last queue and the ones played lately seldom. `queue` puts them in order.
    static func draw<R: RandomNumberGenerator>(_ matches: [String], names: (String) -> Names?, seldom: Set<String> = [], using random: inout R) -> [String] {
        var left = matches.enumerated().map { rank, id in
            (id: id, weight: exp(-fade * Double(rank) / Double(max(matches.count, 1))) * (seldom.contains(id) ? repeats : 1))
        }
        var picked: [String] = [], artists: [String: Int] = [:], titles: Set<String> = []
        // An artist with most of the matches still fills the queue once nobody else is left.
        var most = mostByOne(matches, names: names)
        while picked.count < length, !left.isEmpty {
            let open = left.indices.filter { i in
                guard let names = names(left[i].id) else { return false }
                return artists[names.artist.lowercased(), default: 0] < most && !titles.contains(key(names))
            }
            guard !open.isEmpty else {
                if most >= length { break }
                most += 1
                continue
            }
            var target = Double.random(in: 0 ..< open.reduce(0) { $0 + left[$1].weight }, using: &random)
            let i = open.first { target -= left[$0].weight; return target < 0 } ?? open[open.count - 1]
            let song = left.remove(at: i)
            picked.append(song.id)
            if let names = names(song.id) {
                artists[names.artist.lowercased(), default: 0] += 1
                titles.insert(key(names))
            }
        }
        return picked
    }

    /// A new queue of the preset in the order that it plays in. The songs are drawn from the matches first (`draw`), and then
    /// the smart shuffle swaps some for other matches that lead better from one song to the next. `after` is the song that
    /// plays, which the queue follows.
    static func queue<R: RandomNumberGenerator>(of matches: [String], song: (String) -> (item: SmartShuffle.Item, title: String)?, seldom: Set<String> = [],
                                                after: SmartShuffle.Item? = nil, using random: inout R) -> [String] {
        let songs = matches.enumerated().compactMap { rank, id in
            id == after?.id ? nil : song(id).map { (item: $0.item, names: Names(artist: $0.item.artist, title: $0.title), rank: rank) }
        }
        let names = Dictionary(songs.map { ($0.item.id, $0.names) }, uniquingKeysWith: { first, _ in first })
        let drawn = draw(songs.map(\.item.id), names: { names[$0] }, seldom: seldom, using: &random)
        let place = Dictionary(songs.enumerated().map { ($1.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        var titles: [String: Int] = [:]
        let choice = SmartShuffle.Choice(
            // The same odds as in the draw, as costs. A song that mixes with everything would come back in every queue, so a
            // repeat costs twice as much here.
            prices: songs.map { fade * Double($0.rank) / Double(max(matches.count, 1)) + (seldom.contains($0.item.id) ? -2 * log(repeats) : 0) },
            titles: songs.map { song in
                let key = key(song.names)
                titles[key] = titles[key] ?? titles.count
                return titles[key]!
            },
            start: drawn.compactMap { place[$0] }, most: mostByOne(songs.map(\.item.id)) { names[$0] })
        return SmartShuffle.queue(of: songs.map(\.item), choice, after: after, using: &random)
    }

    /// The most songs by one artist in a queue: two, or three when the matches are by so few artists that two queues in a row
    /// would play mostly the same songs.
    private static func mostByOne(_ matches: [String], names: (String) -> Names?) -> Int {
        let counts = Dictionary(grouping: matches.compactMap { names($0)?.artist.lowercased() }) { $0 }.values.map(\.count)
        return counts.reduce(0) { $0 + min($1, 2) } >= length * 5 / 3 ? 2 : 3
    }

    /// How much less often the last match is drawn than the best one, as the power of e, and how often a song of the last
    /// queue is drawn next to the others.
    private static let fade = 1.4, repeats = 0.2

    /// The song's name without what comes in brackets or after a dash, so a live take and its studio version count as one.
    private static func key(_ names: Names) -> String {
        let title = names.title.lowercased()
        let end = title.firstIndex { "([".contains($0) } ?? title.endIndex
        let bare = title[..<end].components(separatedBy: " - ")[0].trimmingCharacters(in: .whitespaces)
        return (bare.isEmpty ? title : bare) + "\u{1F}" + (names.artist.lowercased().components(separatedBy: ",").first ?? "")
    }
}
