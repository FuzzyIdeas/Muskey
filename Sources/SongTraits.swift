import Accelerate
import Foundation

/// What a song is like next to the other songs of the library: how energetic, how happy, how much guitar. Each trait is a
/// place from 0 to 1 among the measured songs, so 0.9 for energy is a song with more energy than nine in ten. Measures of
/// different songs only mean something next to each other.
enum SongTrait: String, CaseIterable, Codable, Sendable {
    case energy, happiness, danceability, tempo, pace, acoustic, vocals, rap, electricGuitar, acousticGuitar, piano, synthesizer, strings
    /// Saxophones, trumpets, flutes and the like. The presets that were saved before the flutes counted name it so.
    case winds = "brass"
    case drums, bass

    /// The traits that are an amount of an instrument or of a voice, in the order that a preset shows them.
    static let instruments: [SongTrait] = [.vocals, .rap, .drums, .bass, .piano, .acousticGuitar, .electricGuitar, .synthesizer, .strings, .winds]

    var name: String {
        switch self {
        case .energy: String(localized: "Energy")
        case .happiness: String(localized: "Happiness")
        case .danceability: String(localized: "Danceability")
        case .tempo: String(localized: "Tempo")
        case .pace: String(localized: "Note density")
        case .acoustic: String(localized: "Acoustic")
        case .vocals: String(localized: "Vocals")
        case .rap: String(localized: "Rap")
        case .electricGuitar: String(localized: "Electric guitar")
        case .acousticGuitar: String(localized: "Acoustic guitar")
        case .piano: String(localized: "Piano")
        case .synthesizer: String(localized: "Synthesizer")
        case .strings: String(localized: "Strings")
        case .winds: String(localized: "Winds")
        case .drums: String(localized: "Drums")
        case .bass: String(localized: "Bass")
        }
    }
}

/// The circle of an instrument on a preset's screen, which has the look of the instrument's circle in the player.
extension SongTrait {
    var stem: Stem {
        switch self {
        case .drums: .drums
        case .bass: .bass
        case .piano: .piano
        case .acousticGuitar: .acousticGuitar
        case .electricGuitar: .electricGuitar
        case .synthesizer: .keys
        case .strings: .strings
        case .winds: .winds
        default: .vocals
        }
    }

    /// The name under the circle.
    var short: String {
        switch self {
        case .synthesizer: String(localized: "Synth")
        default: name
        }
    }

    /// Rap shares the colour of the vocals, and the two guitars are hard to tell apart, so these have symbols of their own.
    var symbol: String {
        switch self {
        case .rap: "quote.bubble.fill"
        case .electricGuitar: "amplifier"
        default: stem.symbol
        }
    }
}

/// The numbers that read a fingerprint: how happy a song with it sounds to people, the direction that songs are compared by,
/// and how much of each instrument a song has. The first two were fitted to the songs and ratings of DEAM (Aljanaki, Yang and
/// Soleymani, CC BY-NC 4.0), never to a streaming service's values. The instruments were fitted to what the separation model
/// finds in songs, so that a song gets its amounts from the measures in its tags, without being separated.
struct SoundHeads: Sendable {
    static let size = 64
    static let shared: SoundHeads? = Bundle.main.url(forResource: "SongSoundHeads", withExtension: "bin").flatMap(SoundHeads.init(url:))

    private let mean: [Float], deviation: [Float], happiness: [Float], axes: [Float], offsets: [Float]
    /// For the fingerprint, the levels of the sounds and the five other measures, in that order: their means and deviations,
    /// and a row of weights with an offset for each amount (`Amount`).
    private let soundMean: [Float], soundDeviation: [Float], amountWeights: [Float], amountOffsets: [Float]

    /// What the separation model tells apart in a song.
    enum Amount: Int, CaseIterable { case bass, drums, other, vocals, guitar, piano, winds }

    private static let measures = SongSound.size + SongSound.labels.count + 5

    init?(url: URL) {
        let n = SongSound.size
        guard let data = try? Data(contentsOf: url), data.count == (2 * n + 2 * (n + 1) + Self.size * n + Self.size + Self.measures * (2 + Amount.allCases.count) + Amount.allCases.count) * 4
        else { return nil }
        let numbers = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var at = 0
        func take(_ count: Int) -> [Float] {
            defer { at += count }
            return Array(numbers[at ..< at + count])
        }
        mean = take(n)
        deviation = take(n)
        happiness = take(n + 1)
        _ = take(n + 1)
        axes = take(Self.size * n)
        offsets = take(Self.size)
        soundMean = take(Self.measures)
        soundDeviation = take(Self.measures)
        amountWeights = take(Self.measures * Amount.allCases.count)
        amountOffsets = take(Amount.allCases.count)
    }

    /// How much of the song each instrument has, in the order of `SongTrait.instruments`: 0 for a song without it, and 1 for an
    /// instrument that plays from the start to the end as loud as the whole song.
    func amounts(_ sound: SongSound) -> [Float] {
        if let stems = sound.stems { return Self.amounts(stems.map { Float($0) / 255 }, sound) }
        let numbers = [sound.danceability, sound.onsets, sound.brightness, sound.loudness, sound.range].map(Float.init)
        let x = vDSP.clip(vDSP.divide(vDSP.subtract(sound.features + SongSound.labels.map { Float(sound.level($0)) } + numbers, soundMean), soundDeviation), to: -6 ... 6)
        var found = [Float](repeating: 0, count: Amount.allCases.count)
        vDSP_mmul(amountWeights, 1, x, 1, &found, 1, vDSP_Length(found.count), 1, vDSP_Length(Self.measures))
        found = vDSP.clip(vDSP.add(found, amountOffsets), to: 0 ... 1)
        return Self.amounts(found, sound)
    }

    /// The amounts of the instruments that the separation model doesn't tell apart, such as the acoustic and the electric
    /// guitar, share the amount of their stem by how sure the sound classifier is of each.
    static func amounts(_ found: [Float], _ sound: SongSound) -> [Float] {
        func most(_ labels: String...) -> Double { labels.map(sound.confidence).max() ?? 0 }
        func share(_ part: Double, of whole: Double) -> Float { Float(part / max(whole, 1e-6)) }
        func amount(_ part: Amount) -> Float { found[part.rawValue] }
        let acoustic = most("acoustic_guitar", "ukulele", "banjo", "mandolin"), electric = most("electric_guitar", "steel_guitar_slide_guitar")
        let spoken = most("rapping", "speech"), sung = most("singing", "choir_singing", "humming")
        let synthesizer = most("synthesizer", "electronic_organ", "theremin"), strings = most("bowed_string_instrument", "violin_fiddle", "cello", "orchestra")
        return SongTrait.instruments.map { instrument in
            switch instrument {
            case .rap: amount(.vocals) * share(spoken, of: spoken + sung)
            case .drums: amount(.drums)
            case .bass: amount(.bass)
            case .piano: amount(.piano)
            case .acousticGuitar: amount(.guitar) * share(acoustic, of: acoustic + electric)
            case .electricGuitar: amount(.guitar) * share(electric, of: acoustic + electric)
            case .synthesizer: amount(.other) * share(synthesizer, of: synthesizer + strings)
            case .strings: amount(.other) * share(strings, of: synthesizer + strings)
            case .winds: amount(.winds)
            default: amount(.vocals)
            }
        }
    }

    /// How happy the song sounds, about 1 to 9, and its direction, of length 1.
    func read(_ sound: SongSound) -> (happiness: Double, direction: [Float]) {
        let x = vDSP.divide(vDSP.subtract(sound.features, mean), deviation)
        var direction = [Float](repeating: 0, count: Self.size)
        vDSP_mmul(axes, 1, x, 1, &direction, 1, vDSP_Length(Self.size), 1, vDSP_Length(SongSound.size))
        direction = vDSP.add(direction, offsets)
        let length = sqrtf(vDSP.sumOfSquares(direction))
        if length > 0 { direction = vDSP.divide(direction, length) }
        return (Double(vDSP.dot(happiness.dropLast(), x) + (happiness.last ?? 0)), direction)
    }
}

/// The measured songs of the library next to each other: the place of each song in every trait, and how alike two songs
/// sound. Made from what the songs' tags keep, in a fraction of a second for thousands of songs.
struct SoundLibrary: Sendable {
    struct Song: Sendable {
        var id: String
        var sound: SongSound
        /// The tempo that people tap along to.
        var bpm: Double?
    }

    let ids: [String]
    let index: [String: Int]
    /// The places of the songs in each trait, in the order of `SongTrait.allCases`.
    private let places: [[Float]]
    /// How much of each instrument the songs have, in the order of `SongTrait.instruments`.
    private let amounts: [[Float]]
    /// The directions of the songs one after the other, of length 1 each.
    private let directions: [Float]
    private let ruler: Ruler
    private let heads: SoundHeads

    var count: Int { ids.count }

    init?(_ songs: [Song], heads: SoundHeads? = .shared) {
        guard let heads, !songs.isEmpty else { return nil }
        self.heads = heads
        ids = songs.map(\.id)
        index = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let read = songs.map { heads.read($0.sound) }
        directions = read.flatMap(\.direction)
        let amounts = songs.map { heads.amounts($0.sound) }
        self.amounts = SongTrait.instruments.indices.map { i in amounts.map { $0[i] } }
        let ruler = Ruler(songs, happiness: read.map(\.happiness), amounts: amounts)
        self.ruler = ruler
        let rows = songs.indices.map { ruler.places(of: songs[$0].sound, bpm: songs[$0].bpm, happiness: read[$0].happiness, amounts: amounts[$0]) }
        places = SongTrait.allCases.indices.map { t in rows.map { Float($0[t]) } }
    }

    func place(_ trait: SongTrait, of id: String) -> Double? {
        index[id].map { Double(places[SongTrait.allCases.firstIndex(of: trait)!][$0]) }
    }

    /// The place of the song at a place of `index`, and how much of an instrument it has.
    func place(_ trait: SongTrait, at i: Int) -> Double { Double(places[SongTrait.allCases.firstIndex(of: trait)!][i]) }
    func amount(_ trait: SongTrait, at i: Int) -> Double? { SongTrait.instruments.firstIndex(of: trait).map { Double(amounts[$0][i]) } }

    func direction(of id: String) -> [Float]? {
        index[id].map { Array(directions[$0 * SoundHeads.size ..< ($0 + 1) * SoundHeads.size]) }
    }

    /// What a song is like next to the others of the library: its place in every trait, in the order of
    /// `SongTrait.allCases`, its direction, and how much of each instrument it has, in the order of `SongTrait.instruments`.
    struct Heard: Sendable {
        var places: [Double]
        var direction: [Float]
        var amounts: [Float] = []
    }

    func heard(_ id: String) -> Heard? {
        guard let i = index[id], let direction = direction(of: id) else { return nil }
        return Heard(places: places.map { Double($0[i]) }, direction: direction, amounts: amounts.map { $0[i] })
    }

    /// The places and the direction of a song that may not be in the library, such as an example that was deleted since.
    func read(_ sound: SongSound, bpm: Double?) -> Heard {
        let found = heads.read(sound), amounts = heads.amounts(sound)
        return Heard(places: ruler.places(of: sound, bpm: bpm, happiness: found.happiness, amounts: amounts), direction: found.direction, amounts: amounts)
    }

    func places(of trait: SongTrait) -> [Float] { places[SongTrait.allCases.firstIndex(of: trait)!] }

    /// How much of an instrument every song has, from 0 to 1. Nil for a trait that is no instrument.
    func amounts(of trait: SongTrait) -> [Float]? { SongTrait.instruments.firstIndex(of: trait).map { amounts[$0] } }

    /// How alike every song sounds to `direction`, from -1 to 1.
    func likeness(to direction: [Float]) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        vDSP_mmul(directions, 1, direction, 1, &result, 1, vDSP_Length(count), 1, vDSP_Length(SoundHeads.size))
        return result
    }

    // MARK: Places

    /// The sorted values of every trait in the library, which a value finds its place in.
    private struct Ruler: Sendable {
        /// A group of sounds, whose levels count as their distance from the library's mean.
        struct Group: Sendable {
            let labels: [String]
            var means: [Double] = [], deviations: [Double] = []

            init(_ labels: [String], _ songs: [Song]) {
                self.labels = labels
                for label in labels {
                    let levels = songs.map { $0.sound.level(label) }
                    let mean = levels.reduce(0, +) / Double(levels.count)
                    means.append(mean)
                    deviations.append(max((levels.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(levels.count)).squareRoot(), 1e-3))
                }
            }

            func value(_ sound: SongSound) -> Double {
                labels.indices.reduce(0) { $0 + (sound.level(labels[$1]) - means[$1]) / deviations[$1] } / Double(labels.count)
            }
        }

        let played: Group, beats: Group
        private var playedValues: [Double] = [], beatValues: [Double] = [], loudness: [Double] = []
        private var sorted: [[Double]] = []

        init(_ songs: [Song], happiness: [Double], amounts: [[Float]]) {
            played = Group(["acoustic_guitar", "guitar_strum", "plucked_string_instrument", "piano", "bowed_string_instrument", "violin_fiddle", "cello",
                            "double_bass", "harp"], songs)
            beats = Group(["drum_kit", "bass_drum", "snare_drum", "hi_hat", "synthesizer", "disc_scratching", "rapping", "electronic_organ",
                           "electric_guitar"], songs)
            playedValues = songs.map { [played] in played.value($0.sound) }.sorted()
            beatValues = songs.map { [beats] in beats.value($0.sound) }.sorted()
            loudness = songs.map(\.sound.loudness).sorted()
            let rows = songs.indices.map { values(of: songs[$0].sound, bpm: songs[$0].bpm, happiness: happiness[$0], amounts: amounts[$0]) }
            sorted = SongTrait.allCases.indices.map { t in rows.compactMap { $0[t] }.sorted() }
        }

        func places(of sound: SongSound, bpm: Double?, happiness: Double, amounts: [Float]) -> [Double] {
            // A song without a tempo stands in the middle, where the tempo counts neither for it nor against it.
            zip(values(of: sound, bpm: bpm, happiness: happiness, amounts: amounts), sorted).map { value, all in value.map { Self.place($0, in: all) } ?? 0.5 }
        }

        private func values(of sound: SongSound, bpm: Double?, happiness: Double, amounts: [Float]) -> [Double?] {
            func share(_ value: Double) -> Double { min(max(value, 0), 1) }
            return SongTrait.allCases.map { trait in
                switch trait {
                case .energy: 0.6 * share((sound.loudness + 20) / 15) + 0.4 * share((sound.brightness - 1000) / 2200)
                case .happiness: happiness
                case .danceability: sound.danceability
                case .tempo: bpm.flatMap { $0 > 0 ? $0 : nil }
                case .pace: sound.onsets
                case .acoustic: 0.4 * Self.place(played.value(sound), in: playedValues) + 0.4 * (1 - Self.place(beats.value(sound), in: beatValues))
                    + 0.2 * (1 - Self.place(sound.loudness, in: loudness))
                default: SongTrait.instruments.firstIndex(of: trait).map { Double(amounts[$0]) }
                }
            }
        }

        /// The share of the sorted values under `value`, with half of the equal ones.
        private static func place(_ value: Double, in sorted: [Double]) -> Double {
            guard !sorted.isEmpty else { return 0.5 }
            func bound(_ before: (Double) -> Bool) -> Int {
                var low = 0, high = sorted.count
                while low < high {
                    let middle = (low + high) / 2
                    if before(sorted[middle]) { low = middle + 1 } else { high = middle }
                }
                return low
            }
            return Double(bound { $0 < value } + bound { $0 <= value }) / 2 / Double(sorted.count)
        }
    }
}
