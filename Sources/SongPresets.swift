import Accelerate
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

    /// What somebody said about a song while it played in the preset, or in the preset's editor.
    struct Verdict: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable {
            /// The song never plays in the preset again, and songs that sound like it play less.
            case excluded
            /// The song and its artist play more. It counts for less than an example: the preset picked the song itself, so
            /// ranges fitted to such songs would only get narrower.
            case liked
        }

        /// Nil once it was taken back, which the other devices have to learn.
        var kind: Kind?
        /// In seconds since 1970. Each song keeps its newest verdict when two devices meet.
        var at: Double
        /// The song with its measures, which outlive the file. Nil once the verdict was taken back.
        var song: Example?

        init(_ kind: Kind?, _ song: Example, at: Double) {
            self.kind = kind
            self.at = at
            self.song = kind == nil ? nil : song
        }

        private enum Key: String, CodingKey { case kind, at, song }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Key.self)
            at = try values.decode(Double.self, forKey: .at)
            song = try values.decodeIfPresent(Example.self, forKey: .song)
            // A verdict of a newer version says nothing here.
            kind = song == nil ? nil : (try values.decodeIfPresent(String.self, forKey: .kind)).flatMap(Kind.init(rawValue:))
        }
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
    /// What was said about its songs, by `SongSound.id`.
    private(set) var verdicts: [String: Verdict] = [:]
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

    private enum Key: String, CodingKey { case id, name, examples, ranges, instruments, verdicts, made, changed, removed, art }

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
        verdicts = try values.decodeIfPresent([String: Verdict].self, forKey: .verdicts) ?? [:]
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
        if !verdicts.isEmpty { try values.encode(verdicts, forKey: .verdicts) }
        try values.encode(made, forKey: .made)
        try values.encode(changed, forKey: .changed)
        try values.encodeIfPresent(removed, forKey: .removed)
        try values.encodeIfPresent(art, forKey: .art)
    }

    // MARK: Songs that were liked or excluded

    func verdict(on sound: String) -> Verdict.Kind? { verdicts.isEmpty ? nil : verdicts[SongSound.id(sound)]?.kind }

    /// The songs with a verdict, the newest first.
    func songs(_ kind: Verdict.Kind) -> [Example] {
        verdicts.filter { $0.value.kind == kind }.sorted { ($0.value.at, $0.key) > ($1.value.at, $1.key) }.compactMap(\.value.song)
    }

    /// Likes or excludes a song, or takes that back with nil.
    mutating func judge(_ song: Example, _ kind: Verdict.Kind?, now: Date = Date()) {
        let id = SongSound.id(song.sound), before = verdicts[id]
        guard before?.kind != kind else { return }
        verdicts[id] = Verdict(kind, song, at: max(now.timeIntervalSince1970, (before?.at ?? 0) + 0.001))
        settle()
    }

    /// Takes the verdicts of another copy of the preset in, the newest of each song.
    mutating func take(_ others: [String: Verdict]) {
        verdicts.merge(others) { a, b in a.at == b.at ? (a.kind?.rawValue ?? "" >= b.kind?.rawValue ?? "" ? a : b) : a.at > b.at ? a : b }
        settle()
    }

    mutating func forgetVerdicts() { verdicts = [:] }

    /// Makes a song an example of the preset, which lets an excluded one in again.
    mutating func add(_ example: Example) {
        if verdict(on: example.sound) == .excluded { judge(example, nil) }
        if !examples.contains(where: { $0.mark == example.mark }) { examples.append(example) }
    }

    /// An excluded song is no example of the preset, unless the preset has nothing else to pick songs by.
    private mutating func settle() {
        guard !examples.isEmpty, verdicts.values.contains(where: { $0.kind == .excluded }) else { return }
        let left = examples.filter { verdict(on: $0.sound) != .excluded }
        if !left.isEmpty || !ranges.isEmpty || !instruments.isEmpty { examples = left }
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
/// each preset wins when two lists meet. What was said about its songs is kept song by song.
struct SongPresetList: Codable, Equatable, Sendable {
    /// The presets that were made, changed or deleted, by id. A preset of Muskey's is here only once it was changed.
    private(set) var presets: [String: SongPreset] = [:]

    /// The presets to show, the oldest first, with Muskey's before the others.
    var shown: [SongPreset] {
        let own = presets.values.filter { !$0.isStarter && $0.removed != true }.sorted { ($0.made, $0.id) < ($1.made, $1.id) }
        return SongPreset.starters.compactMap { starter in self[starter.id].flatMap { $0.removed == true ? nil : $0 } } + own
    }

    /// The painted pictures of the other presets, which a new one has to differ from.
    func arts(besides id: String) -> [SongPreset.Art] { shown.filter { $0.id != id }.compactMap(\.art) }

    subscript(_ id: String) -> SongPreset? {
        guard let kept = presets[id] else { return SongPreset.starters.first { $0.id == id } }
        // A preset of Muskey's that nobody changed is only here for what was said about its songs.
        guard kept.changed == 0, kept.isStarter, var starter = SongPreset.starters.first(where: { $0.id == id }) else { return kept }
        starter.take(kept.verdicts)
        return starter
    }

    mutating func save(_ preset: SongPreset, now: Date = Date()) {
        var preset = preset
        preset.changed = max(now.timeIntervalSince1970, (presets[preset.id]?.changed ?? 0) + 0.001)
        // An editor that was open meanwhile doesn't know what was said about the songs that played.
        if preset.removed != true, let kept = presets[preset.id] { preset.take(kept.verdicts) }
        presets[preset.id] = preset
    }

    /// Likes or excludes a song of a preset. It isn't a change of the preset, which would win over a new name or new songs
    /// that another device gave it.
    mutating func judge(_ song: SongPreset.Example, _ kind: SongPreset.Verdict.Kind?, in id: String, now: Date = Date()) {
        guard var preset = self[id], preset.removed != true else { return }
        preset.judge(song, kind, now: now)
        presets[id] = preset
    }

    mutating func remove(_ id: String, now: Date = Date()) {
        guard var preset = self[id] else { return }
        preset.removed = true
        preset.examples = []
        preset.instruments = [:]
        preset.forgetVerdicts()
        preset.art = nil
        save(preset, now: now)
    }

    /// True when the other list had something newer.
    @discardableResult
    mutating func merge(_ other: SongPresetList) -> Bool {
        var changed = false
        for (id, preset) in other.presets {
            let mine = presets[id]
            var newer = preset.changed > (mine?.changed ?? -1) ? preset : mine!
            if newer.removed != true {
                newer.take(mine?.verdicts ?? [:])
                newer.take(preset.verdicts)
            }
            guard newer != mine else { continue }
            presets[id] = newer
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

    // MARK: What the likes and the exclusions teach

    /// What was said about the preset's songs, for every song of the library.
    struct Lessons {
        /// How many standard deviations worse a song matches for sounding like the excluded ones, or better for being liked.
        var worth: [Double]
        var excluded: Set<Int> = [], liked: Set<Int> = []
    }

    /// Every song with a verdict, and every example, has a vote on the songs that sound like it. A song that sounds like the
    /// excluded ones and like none of the others loses the most, and one that sounds like none of them loses nothing. The
    /// songs that match best by `scores` have a small vote for each other, or a single excluded song would take everything
    /// like it out of a preset without examples.
    static func lessons(_ preset: SongPreset, in library: SoundLibrary, scores: [Double]) -> Lessons? {
        guard preset.verdicts.values.contains(where: { $0.kind != nil }) else { return nil }
        func count(_ direction: [Float], in votes: inout [Double], same: ((Int) -> Void)? = nil) {
            for (i, likeness) in library.likeness(to: direction).enumerated() {
                votes[i] += exp((Double(likeness) - 1) / hearing)
                if likeness > sameSong { same?(i) }
            }
        }
        let none = [Double](repeating: 0, count: library.count)
        func votes(_ songs: [SongPreset.Example], same: ((Int) -> Void)? = nil) -> [Double] {
            songs.reduce(into: none) { votes, song in
                if let sound = SongSound(text: song.sound) { count(library.read(sound, bpm: song.bpm).direction, in: &votes, same: same) }
            }
        }
        var lessons = Lessons(worth: [])
        let against = votes(preset.songs(.excluded)) { lessons.excluded.insert($0) }
        let liked = votes(preset.songs(.liked)) { lessons.liked.insert($0) }, wanted = votes(preset.examples)
        let best = scores.indices.filter { !lessons.excluded.contains($0) }.sorted { (scores[$0], $1) > (scores[$1], $0) }.prefix(length * 2)
        let crowd = best.reduce(into: none) { votes, i in library.direction(of: library.ids[i]).map { count($0, in: &votes) } }
        lessons.worth = library.ids.indices.map { i in
            let kept = liked[i] + wanted[i] + standing * crowd[i]
            return -harm * max(against[i] - kept, 0) / (against[i] + kept + 0.08) + (lessons.liked.contains(i) ? 0.8 : 0)
        }
        for (trait, lean) in taste(preset, in: library, crowd: Array(best)) {
            for (i, place) in library.places(of: trait).enumerated() { lessons.worth[i] += lean.worth(Double(place)) }
        }
        return lessons
    }

    /// How much a trait says about whether a song belongs, learned from what was liked and excluded.
    struct Lean: Equatable {
        /// Where the liked songs and the excluded ones part, and how far apart the songs of the preset usually are.
        var middle: Double, spread: Double
        /// How many standard deviations better a song matches for being one `spread` over the middle, and worse for being under it.
        var strength: Double

        /// A song far from the ones that were judged gains no more than one at their edge, since nothing was said about it.
        func worth(_ place: Double) -> Double { strength * min(max((place - middle) / spread, -1.5), 1.5) }
    }

    /// What the liked songs have more of than the excluded ones, or less, such as Happiness in a blend whose sad songs were
    /// excluded.
    ///
    /// Both are compared with `crowd`, the songs that the preset picks anyway. Its songs have a lot of what it looks for, so the
    /// excluded ones have too, and that says nothing about them. A few songs also differ from the others by chance, and a trait
    /// only counts as far as it differs more than that. The examples were picked for the preset, not from it, so they only have
    /// a veto: what they have a lot of is never held against a song.
    static func taste(_ preset: SongPreset, in library: SoundLibrary, crowd: [Int]) -> [SongTrait: Lean] {
        // Several songs by one artist count as one, or a trait of that artist would pass for what the songs have in common.
        func places(_ songs: [SongPreset.Example]) -> [[Double]] {
            Dictionary(grouping: songs) { lead($0.artist) }.sorted { $0.key < $1.key }.compactMap { _, songs in
                let places = songs.compactMap { song in SongSound(text: song.sound).map { library.read($0, bpm: song.bpm).places } }
                guard let first = places.first else { return nil }
                return first.indices.map { t in places.reduce(0) { $0 + $1[t] } / Double(places.count) }
            }
        }
        let against = places(preset.songs(.excluded)), liked = places(preset.songs(.liked)), examples = places(preset.examples)
        guard against.count + liked.count > 1, crowd.count > 1 else { return [:] }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(max(values.count, 1)) }
        var found: [SongTrait: Lean] = [:]
        for (t, trait) in SongTrait.allCases.enumerated() {
            let all = library.places(of: trait), others = crowd.map { Double(all[$0]) }, usual = mean(others)
            // The songs that were judged alike have to agree. Two liked songs, one full of guitars and one without any, say
            // nothing about guitars, however few the others have.
            let apart = [liked, against].map { songs in
                let middle = mean(songs.map { $0[t] })
                return songs.reduce(0) { $0 + ($1[t] - middle) * ($1[t] - middle) }
            }
            let own = apart.reduce(0, +) / Double(max(liked.count - 1, 0) + max(against.count - 1, 0))
            let variance = max(mean(others.map { ($0 - usual) * ($0 - usual) }), own.isFinite ? own : 0, 0.01)
            func side(_ songs: [[Double]]) -> (mean: Double, chance: Double) {
                let count = Double(songs.count), sum = count + tasteCrowd
                return ((songs.reduce(0) { $0 + $1[t] } + tasteCrowd * usual) / sum, variance * count / (sum * sum))
            }
            let good = side(liked), bad = side(against), gap = good.mean - bad.mean
            if !examples.isEmpty, (mean(examples.map { $0[t] }) - usual) * gap < 0 { continue }
            let trust = max(1 - tasteDoubt * (good.chance + bad.chance) / max(gap * gap, 1e-9), 0)
            let spread = variance.squareRoot()
            if trust > 0 { found[trait] = Lean(middle: (good.mean + bad.mean) / 2, spread: spread, strength: tasteWeight * trust * gap / spread) }
        }
        return found
    }

    /// How many songs `crowd` counts as on each side, how many times larger than by chance a difference has to be, squared,
    /// and how much a difference that is certain counts.
    private static let tasteCrowd = 2.0, tasteDoubt = 5.0, tasteWeight = 0.5

    /// How alike two files of one song are at least. The files of two different songs are never this alike.
    private static let sameSong: Float = 0.98
    /// How fast a vote fades with the likeness of two songs.
    private static let hearing = 0.18
    /// The vote of each of the best matches, and how many standard deviations a song loses at most.
    private static let standing = 0.05, harm = 1.0

    /// How much more or less often the songs of an artist play, by their first name (`lead`). One excluded song is about the
    /// song. From two on, it is about the artist, unless as many of their songs were liked or are examples.
    static func favour(_ preset: SongPreset) -> [String: Double] {
        var liked: [String: Int] = [:], excluded: [String: Int] = [:]
        for song in preset.songs(.liked) { liked[lead(song.artist), default: 0] += 1 }
        for song in preset.songs(.excluded) { excluded[lead(song.artist), default: 0] += 1 }
        for song in preset.examples where excluded[lead(song.artist)] != nil { excluded[lead(song.artist)]! -= 1 }
        return Dictionary(uniqueKeysWithValues: Set(liked.keys).union(excluded.keys).subtracting(nobody).map { name in
            let sum = liked[name, default: 0] - max(excluded[name, default: 0], 0)
            return (name, sum > 0 ? min(1 + 0.5 * Double(sum), 2.5) : sum < -1 ? max(pow(0.35, Double(-sum)), 0.02) : 1)
        }).filter { $0.value != 1 }
    }

    /// The names of artists that say nothing about who plays.
    private static let nobody: Set<String> = ["", "various artists", "various", "unknown artist"]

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
    static func matches(_ preset: SongPreset, in library: SoundLibrary, among allowed: (String) -> Bool = { _ in true }, names: ((String) -> Double?)? = nil) -> [String] {
        pool(preset, in: library, among: allowed, names: names).best
    }

    /// The songs that a queue is picked from, the best first.
    struct Pool {
        /// The songs that match (`matches`).
        var best: [String] = []
        /// The songs that come after them and are still over the library's mean, for the queue to have more by an artist whose
        /// other songs match well.
        var more: [String] = []
        /// The songs that somebody liked, and how much more or less often an artist's songs play (`favour`).
        var liked: Set<String> = []
        var favour: [String: Double] = [:]

        /// How much likelier a song is drawn for what was said about it and its artist.
        func pull(_ id: String, by artist: String) -> Double { (liked.contains(id) ? 2 : 1) * (favour.isEmpty ? 1 : favour[PresetMixer.lead(artist)] ?? 1) }
    }

    /// The songs of the preset. `names` says how many standard deviations better or worse a song matches for its title and artist
    /// (`NameMatches`), or nil when that isn't known.
    static func pool(_ preset: SongPreset, in library: SoundLibrary, among allowed: (String) -> Bool = { _ in true }, names: ((String) -> Double?)? = nil) -> Pool {
        let wishes = Self.wishes(preset, in: library)
        var scores = Self.scores(preset, in: library)
        if !preset.instruments.isEmpty { scores = standard(zip(scores, wishes.worth).map { $0 + $1 }) }
        let lessons = lessons(preset, in: library, scores: scores)
        if let lessons { scores = zip(scores, lessons.worth).map { $0 + $1 } }
        // Only songs that match by their sound are asked about, so the ones under the mean have no answer.
        if let names { for i in scores.indices where scores[i] > 0 { scores[i] += names(library.ids[i]) ?? 0 } }
        let open = library.ids.indices.filter { lessons?.excluded.contains($0) != true && allowed(library.ids[$0]) }, clean = open.filter { wishes.barred[$0] <= 0 }
        let enough = clean.count >= fewestWithout
        if !enough { for i in open { scores[i] -= 20 * wishes.barred[i] } }
        let order = (enough ? clean : open).sorted { (scores[$0], library.ids[$1]) > (scores[$1], library.ids[$0]) }
        let good = order.prefix { scores[$0] > 1.3 }.count
        let least = min(length * 2, max(length * 4 / 3, library.count / 10))
        // Instruments split a library into the songs with and without them, and a whole half can be over the mean. The best songs
        // for three queues are enough of it.
        let most = min(library.count / 12, preset.instruments.isEmpty ? .max : length * 3)
        let count = min(max(good, least), max(least, most))
        return Pool(best: order.prefix(count).map { library.ids[$0] },
                    more: order.dropFirst(count).prefix { scores[$0] > 0.4 }.prefix(count * 2).map { library.ids[$0] },
                    liked: Set((lessons?.liked ?? []).map { library.ids[$0] }), favour: lessons == nil ? [:] : favour(preset))
    }

    /// The songs that match a preset the best, for its editor, and whether Refresh has others to show.
    struct Closest: Equatable {
        var songs: [String] = []
        var more = false
    }

    /// The songs that match the best, without the ones that the preset was made from and without `passed`, which Refresh took
    /// off the list, by their marks, and never an excluded song. Once every song was passed, the list starts over. A song that the library has in several
    /// albums comes once.
    static func closest(to preset: SongPreset, in library: SoundLibrary, passed: inout Set<String>, most: Int = 12, names: ((String) -> Double?)? = nil,
                        sound: (String) -> String?) -> Closest {
        var seen = Set(preset.examples.map { String($0.mark) })
        let all = matches(preset, in: library, names: names).compactMap { id -> (id: String, mark: String)? in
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

    /// A song that a queue can have: how likely it is drawn, by how well it matches and whether it played lately, and how it
    /// sounds.
    struct Candidate {
        var id: String
        var names: Names
        var weight: Double
        var direction: [Float] = []
    }

    /// An artist of the candidates: how well their songs match together, how many a queue can have, and how they sound.
    private struct Artist {
        var name: String
        var strength = 0.0, songs = 0
        var direction: [Float] = []
    }

    /// The artists of a queue, as someone who puts a playlist together picks them: one to start with, and then others that sound
    /// like the ones already there, until their songs fill the queue. An artist with several songs that match is likelier. `ties`
    /// says how related two artists are, from 0 to 1, or nil when that isn't known, and then only their sound counts.
    static func cast<R: RandomNumberGenerator>(_ songs: [Candidate], ties: (String, String) -> Double? = { _, _ in nil }, using random: inout R) -> Set<String> {
        var artists = Dictionary(grouping: songs) { artist($0.names) }.map { name, songs -> Artist in
            var artist = Artist(name: name), titles: Set<String> = []
            for song in songs.sorted(by: { $0.weight > $1.weight }) where titles.insert(key(song.names)).inserted && artist.songs < mostByOne {
                artist.songs += 1
                artist.strength += song.weight
                if artist.direction.isEmpty { artist.direction = song.direction } else if artist.direction.count == song.direction.count {
                    vDSP.add(artist.direction, song.direction, result: &artist.direction)
                }
            }
            let size = vDSP.sumOfSquares(artist.direction).squareRoot()
            if size > 0 { artist.direction = vDSP.divide(artist.direction, size) }
            return artist
        }.sorted { $0.name < $1.name }
        // Artists with a single song that matches would make a queue of many artists.
        func strength(_ artist: Artist) -> Double { artist.strength * pow(Double(artist.songs), several) }
        var cast: [Artist] = [], room = 0
        while room < length + spare, !artists.isEmpty {
            let odds = artists.map { artist -> Double in
                guard !cast.isEmpty else { return strength(artist) }
                // Alike with all of them, so the last artist still belongs with the first.
                let alike = cast.map { other in
                    SmartShuffle.likeness(other.direction, artist.direction) + (ties(other.name, artist.name).map { related * ($0 - strangers) } ?? 0)
                }
                return strength(artist) * exp(company * (alike.reduce(0, +) / Double(alike.count) + alike.min()!) / 2)
            }
            var target = Double.random(in: 0 ..< max(odds.reduce(0, +), .leastNormalMagnitude), using: &random)
            let i = odds.firstIndex { target -= $0; return target < 0 } ?? odds.count - 1
            room += artists[i].songs
            cast.append(artists.remove(at: i))
        }
        return Set(cast.map(\.name))
    }

    /// A new queue: songs drawn from the candidates, the likelier ones more often, no song in two versions, and at most
    /// `mostByOne` by one artist, as long as others are left.
    static func draw<R: RandomNumberGenerator>(_ songs: [Candidate], using random: inout R) -> [String] {
        var left = songs, picked: [String] = [], artists: [String: Int] = [:], titles: Set<String> = [], most = mostByOne
        while picked.count < length, !left.isEmpty {
            let open = left.indices.filter { artists[artist(left[$0].names), default: 0] < most && !titles.contains(key(left[$0].names)) }
            guard !open.isEmpty else {
                if most >= length { break }
                most += 1
                continue
            }
            var target = Double.random(in: 0 ..< open.reduce(0) { $0 + left[$1].weight }, using: &random)
            let i = open.first { target -= left[$0].weight; return target < 0 } ?? open[open.count - 1]
            let song = left.remove(at: i)
            picked.append(song.id)
            artists[artist(song.names), default: 0] += 1
            titles.insert(key(song.names))
        }
        return picked
    }

    /// A new queue of the preset in the order that it plays in. A few artists that belong together are picked first (`cast`), then
    /// their songs are drawn (`draw`), the songs of the last queue and the ones played lately, `seldom`, less often. The smart
    /// shuffle then swaps some for other songs of the same artists that lead better from one song to the next. `after` is the
    /// song that plays, which the queue follows. `ties` says how related two artists are (`cast`).
    static func queue<R: RandomNumberGenerator>(of pool: Pool, song: (String) -> (item: SmartShuffle.Item, title: String)?, seldom: Set<String> = [],
                                                after: SmartShuffle.Item? = nil, ties: (String, String) -> Double? = { _, _ in nil }, using random: inout R) -> [String] {
        /// What a song costs for matching less well, in the odds of a draw.
        func price(_ rank: Int) -> Double { fade * Double(rank) / Double(max(pool.best.count, 1)) }
        let all = (pool.best + pool.more).enumerated().compactMap { rank, id -> (item: SmartShuffle.Item, song: Candidate, rank: Int)? in
            guard id != after?.id, let (item, title) = song(id) else { return nil }
            return (item, Candidate(id: item.id, names: Names(artist: item.artist, title: title), weight: exp(-price(rank)) * (seldom.contains(item.id) ? repeats : 1) * pool.pull(id, by: item.artist),
                                    direction: item.sound?.direction ?? []), rank)
        }
        let cast = cast(all.map(\.song), ties: ties, using: &random)
        let songs = all.filter { cast.contains(artist($0.song.names)) }
        let drawn = draw(songs.map(\.song), using: &random)
        let place = Dictionary(songs.enumerated().map { ($1.item.id, $0) }, uniquingKeysWith: { first, _ in first })
        var titles: [String: Int] = [:]
        let choice = SmartShuffle.Choice(
            // The same odds as in the draw, as costs. A song that mixes with everything would come back in every queue, so a
            // repeat costs twice as much here.
            prices: songs.map { price($0.rank) + (seldom.contains($0.item.id) ? -2 * log(repeats) : 0) - log(pool.pull($0.item.id, by: $0.item.artist)) },
            titles: songs.map { song in
                let key = key(song.song.names)
                titles[key] = titles[key] ?? titles.count
                return titles[key]!
            },
            start: drawn.compactMap { place[$0] }, most: mostByOne)
        return SmartShuffle.queue(of: songs.map { song in
            // A song with a guest counts as the artist's own.
            var item = song.item
            item.artist = lead(item.artist)
            return item
        }, choice, after: after, using: &random)
    }

    /// The most songs by one artist in a queue, unless its artists have too few songs, and how many more songs than the queue
    /// takes its artists should have, for the shuffle to choose from.
    static let mostByOne = 7
    private static let spare = 10

    /// How much likelier an artist who sounds like the others joins them, as the power of e, than one who sounds nothing like them.
    private static let company = 18.0
    /// How much a tie counts next to the sound, and the tie of two artists that is neither for nor against them.
    private static let related = 1.0, strangers = 0.15
    /// How much likelier an artist with several songs is than their songs alone make them, as a power of the number of songs.
    private static let several = 1.0

    /// How much less often the last match is drawn than the best one, as the power of e, and how often a song of the last
    /// queue is drawn next to the others.
    private static let fade = 1.4, repeats = 0.2

    /// Whose song it is. Songs of a compilation without artists of their own have nothing in common, so each counts alone.
    private static func artist(_ names: Names) -> String {
        let name = lead(names.artist)
        return nobody.contains(name) ? name + "\u{1F}" + names.title.lowercased() : name
    }

    /// The first artist of a song that several made together.
    static func lead(_ artist: String) -> String {
        let name = artist.lowercased()
        let ends = [",", " feat", " ft.", " ft ", " featuring "].compactMap { name.range(of: $0)?.lowerBound }
        let first = name[..<(ends.min() ?? name.endIndex)].trimmingCharacters(in: .whitespaces)
        return first.isEmpty ? name : first
    }

    /// The song's name without what comes in brackets or after a dash, so a live take and its studio version count as one.
    private static func key(_ names: Names) -> String {
        let title = names.title.lowercased()
        let end = title.firstIndex { "([".contains($0) } ?? title.endIndex
        let bare = title[..<end].components(separatedBy: " - ")[0].trimmingCharacters(in: .whitespaces)
        return (bare.isEmpty ? title : bare) + "\u{1F}" + lead(names.artist)
    }
}
