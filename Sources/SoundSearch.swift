import Foundation

/// What a search asks of the sound of the songs, beside their names: an instrument ("piano", "no vocals", "only guitar"),
/// how a song feels ("energetic", "not danceable", "slow"), a tempo ("120 bpm", "under 90 bpm") or a key ("A minor",
/// "F#m", "8A"). The other words have to be in the names of a song, so "june harlow piano" finds the songs of June
/// Harlow with a piano.
struct SoundQuery: Equatable, Sendable {
    /// An instrument as people name it, which can be more than one trait: a guitar is an acoustic or an electric one.
    struct Instrument: Equatable, Sendable {
        let name: String
        let traits: [SongTrait]

        init(_ trait: SongTrait) { (name, traits) = (trait.name, [trait]) }
        init(_ name: String, _ traits: [SongTrait]) { (self.name, self.traits) = (name, traits) }
    }

    enum Term: Equatable, Sendable {
        case has(Instrument), without(Instrument), only(Instrument)
        case high(SongTrait), low(SongTrait)
        case tempo(ClosedRange<Double>)
        /// The mode is nil for a key that was typed without one, such as "key of A".
        case key(tonic: Int, minor: Bool?)
    }

    var terms: [Term] = []
    /// The words that say nothing about the sound.
    var names = ""
    /// The query is only a key in small letters, such as "am", which more often starts a name.
    var doubtful = false
    /// The query is a key as the rows write it, such as "Am" or "F#m", which is no word of a name.
    var keyOnly: Bool {
        if case .key? = terms.first { terms.count == 1 && names.isEmpty && !doubtful } else { false }
    }

    /// Searches to show while the search bar is empty.
    static let examples = [String(localized: "Piano"), String(localized: "No vocals"), String(localized: "Slow"), String(localized: "Energetic"),
                           String(localized: "120 BPM"), String(localized: "A minor")]

    // MARK: Words

    private static let guitar = Instrument(String(localized: "Guitar"), [.acousticGuitar, .electricGuitar])

    private static let vocabulary: [String: [Term]] = {
        var words: [String: [Term]] = [:]
        func add(_ terms: [Term], _ names: String...) { for name in names { words[name] = terms } }
        add([.has(Instrument(.vocals))], "vocals", "vocal", "voice", "voices", "singing", "singer")
        add([.has(Instrument(.rap))], "rap", "rapping", "rapper")
        add([.has(Instrument(.drums))], "drums", "drum", "drumming", "percussion")
        add([.has(Instrument(.bass))], "bass")
        add([.has(Instrument(.piano))], "piano", "pianos")
        add([.has(guitar)], "guitar", "guitars")
        add([.has(Instrument(.acousticGuitar))], "acoustic guitar", "acoustic guitars")
        add([.has(Instrument(.electricGuitar))], "electric guitar", "electric guitars", "electric")
        add([.has(Instrument(.synthesizer))], "synth", "synths", "synthesizer", "synthesizers", "electronic")
        add([.has(Instrument(.strings))], "strings", "string", "violin", "violins", "cello", "orchestra")
        add([.has(Instrument(.winds))], "winds", "brass", "sax", "saxophone", "trumpet", "flute")
        add([.without(Instrument(.vocals))], "instrumental", "instrumentals")
        add([.only(Instrument(.vocals))], "a cappella", "a capella", "acapella")
        add([.high(.energy)], "energy", "energetic", "intense")
        add([.low(.energy)], "calm", "relaxing", "relaxed", "chill", "mellow", "quiet", "soft", "gentle")
        add([.high(.happiness)], "happy", "happiness", "cheerful", "joyful")
        add([.low(.happiness)], "sad", "sadness", "melancholic", "melancholy", "gloomy")
        add([.high(.energy), .high(.happiness)], "upbeat")
        add([.high(.danceability)], "danceable", "danceability", "dance", "dancing", "groovy")
        add([.high(.tempo)], "fast", "tempo", "bpm")
        add([.low(.tempo)], "slow")
        add([.high(.pace)], "note density", "dense", "busy")
        add([.low(.pace)], "sparse")
        add([.high(.acoustic)], "acoustic", "unplugged")
        return words
    }()

    private static let without: Set<String> = ["no", "not", "without", "minus", "zero"]
    private static let little: Set<String> = ["low", "less", "little"]
    private static let much: Set<String> = ["high", "more", "very", "really", "lots"]
    private static let alone: Set<String> = ["only", "solo", "just"]
    /// Words that lead to a term, as in "songs with a lot of piano", and that follow one, as in "slow songs".
    private static let before: Set<String> = ["songs", "song", "tracks", "track", "music", "with", "and", "in", "of", "a", "lot", "has"]
    private static let after: Set<String> = ["songs", "song", "tracks", "track", "music", "tunes"]
    private static let under: Set<String> = ["under", "below", "<"], over: Set<String> = ["over", "above", ">"]

    private struct Word {
        /// As it was typed, and without case, accents and the punctuation around it.
        let typed: String, text: String
    }

    /// Nil for a query that says nothing about the sound.
    init?(_ query: String) {
        var text = query.replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b").replacingOccurrences(of: "–", with: "-")
        // "-vocals" leaves the vocals out, and "<90bpm" has two words.
        text = text.replacing(#/(^|\s)-(?=\p{L})/#) { "\($0.output.1)no " }.replacing(#/[<>]/#) { " \($0.output) " }
        let words = text.split { $0.isWhitespace || $0 == "," }.map { typed in
            Word(typed: String(typed), text: JumpSearch.fold(String(typed)).trimmingCharacters(in: CharacterSet(charactersIn: ".!?:;\"'“”()")))
        }.filter { !$0.text.isEmpty }
        guard !words.isEmpty else { return nil }

        // Each word that belongs to a term is taken out of the names.
        var kept: [String?] = [], small = false
        var i = 0
        while i < words.count {
            if let (found, count, doubtful) = Self.term(words[i...].map { $0 }, first: i == 0) {
                terms += found
                small = small || doubtful
                kept += Array(repeating: nil, count: count)
                i += count
            } else {
                kept.append(words[i].typed)
                i += 1
            }
        }
        guard !terms.isEmpty else { return nil }
        for i in kept.indices.reversed().dropFirst() where kept[i + 1] == nil && kept[i].map({ Self.before.contains(JumpSearch.fold($0)) }) == true { kept[i] = nil }
        for i in kept.indices.dropFirst() where kept[i - 1] == nil && kept[i].map({ Self.after.contains(JumpSearch.fold($0)) }) == true { kept[i] = nil }
        names = kept.compactMap { $0 }.joined(separator: " ")
        doubtful = small && terms.count == 1 && names.isEmpty
        // Beside a name, letters that could be a key are more often a part of the name: "am" of "i am", "C#" of "C# tuning".
        if !names.isEmpty, terms.count == 1, small || Self.isBare(terms[0]), !words.contains(where: { $0.text == "key" }) { return nil }
    }

    /// A key without its mode.
    private static func isBare(_ term: Term) -> Bool { if case .key(_, nil) = term { true } else { false } }

    /// The terms that the words start with, and how many of the words say them.
    private static func term(_ words: [Word], first: Bool) -> (terms: [Term], count: Int, doubtful: Bool)? {
        if let (range, count) = tempo(words) { return ([.tempo(range)], count, false) }
        if let (key, count, doubtful) = key(words) { return ([key], count, doubtful) }
        let word = words[0].text, rest = Array(words.dropFirst())
        if without.contains(word) || little.contains(word), let (terms, count) = meaning(rest) {
            let turned = terms.compactMap { turned($0, off: without.contains(word)) }
            return turned.count == terms.count ? (turned, count + 1, false) : nil
        }
        if much.contains(word) {
            let skipped = word == "lots" && rest.first?.text == "of" ? 1 : 0
            if let (terms, count) = meaning(Array(rest.dropFirst(skipped))) { return (terms, count + 1 + skipped, false) }
        }
        if alone.contains(word), let (terms, count) = meaning(rest), case let .has(instrument)? = terms.first { return ([.only(instrument)], count + 1, false) }
        guard let (terms, count) = meaning(words) else { return nil }
        // "Piano only", "piano solo".
        if case let .has(instrument)? = terms.first, words.count > count, alone.contains(words[count].text), words[count].text != "just" {
            return ([.only(instrument)], count + 1, false)
        }
        return (terms, count, false)
    }

    /// The opposite of a term, or nil for one that has none, such as few drums: a little of an instrument is hard to name.
    private static func turned(_ term: Term, off: Bool) -> Term? {
        switch term {
        case let .has(instrument): off ? .without(instrument) : nil
        case let .without(instrument): off ? .has(instrument) : nil
        case let .high(trait): .low(trait)
        case let .low(trait): .high(trait)
        default: nil
        }
    }

    /// An instrument or a feeling, of two words or one. The last word of the query can still be half typed.
    private static func meaning(_ words: [Word]) -> (terms: [Term], count: Int)? {
        guard let first = words.first?.text else { return nil }
        if words.count > 1 {
            let two = first + " " + words[1].text
            if let terms = vocabulary[two] { return (terms, 2) }
            if words.count == 2, let terms = completed(two), vocabulary[words[1].text] == nil { return (terms, 2) }
        }
        if let terms = vocabulary[first] { return (terms, 1) }
        if words.count == 1, first.count >= 4, let terms = completed(first) { return (terms, 1) }
        return nil
    }

    /// The terms of the words that start with `start`, when all of them mean the same.
    private static func completed(_ start: String) -> [Term]? {
        let found = vocabulary.filter { $0.key.hasPrefix(start) && $0.key.contains(" ") == start.contains(" ") }.values
        guard let terms = found.first, found.allSatisfy({ $0 == terms }) else { return nil }
        return terms
    }

    // MARK: Tempo

    /// "120 bpm", "120bpm", "100-120 bpm", "bpm 120", "tempo 120", "under 90 bpm", "> 120 bpm", "around 120 bpm".
    private static func tempo(_ words: [Word]) -> (range: ClosedRange<Double>, count: Int)? {
        var at = 0
        func next() -> String? { at < words.count ? words[at].text : nil }
        var named = false, limit = 0
        if let word = next(), ["bpm", "tempo"].contains(word) {
            named = true
            at += 1
            if next() == "of" { at += 1 }
        }
        if let word = next() {
            if under.contains(word) { limit = -1 } else if over.contains(word) { limit = 1 }
            if limit != 0 || ["around", "about", "~"].contains(word) { at += 1 }
        }
        guard var number = next() else { return nil }
        at += 1
        if number.hasSuffix("bpm") {
            named = true
            number.removeLast(3)
        } else if next() == "bpm" {
            named = true
            at += 1
        }
        let parts = number.split(separator: "-", omittingEmptySubsequences: false).map { Double($0) }
        guard named, parts.count <= 2, let low = parts.first ?? nil, let high = parts.last ?? nil, (20 ... 400).contains(low), (low ... 400).contains(high) else { return nil }
        if parts.count == 2 { return (low - 0.5 ... high + 0.5, at) }
        return switch limit {
        case -1: (1 ... low, at)
        case 1: (low ... 1000, at)
        default: (low - 3.5 ... low + 3.5, at)
        }
    }

    // MARK: Key

    /// "A minor", "Am", "F#m", "b flat major", "C sharp minor", "8A", "key of A", "key A minor". A letter alone needs the word key.
    private static func key(_ words: [Word]) -> (term: Term, count: Int, doubtful: Bool)? {
        var at = 0, named = false
        if words[0].text == "key" {
            named = true
            at = 1
            if words.count > 1, words[1].text == "of" { at = 2 }
        }
        guard at < words.count else { return nil }
        let word = words[at].text
        at += 1
        if word.wholeMatch(of: #/(1[0-2]|[1-9])[ab]/#) != nil, let key = AnalysisTags.parseKey(word) { return (.key(tonic: key.tonic, minor: key.minor), at, false) }
        guard let match = word.wholeMatch(of: ##/([a-g])(#|b)?(m|min|minor|maj|major)?/##) else { return nil }
        var tonic = ["c": 0, "d": 2, "e": 4, "f": 5, "g": 7, "a": 9, "b": 11][String(match.output.1)]!
        var accidental = match.output.2.map(String.init), mode = match.output.3.map(String.init)
        if accidental == nil, mode == nil, at < words.count, ["sharp", "flat"].contains(words[at].text) {
            accidental = words[at].text
            at += 1
        }
        if mode == nil, at < words.count, ["min", "minor", "maj", "major"].contains(words[at].text) {
            mode = words[at].text
            at += 1
        }
        if let accidental { tonic += accidental == "#" || accidental == "sharp" ? 1 : 11 }
        guard named || mode != nil || accidental == "#" || accidental == "sharp" || (accidental != nil && words[0].typed.first?.isUppercase == true && words[0].typed.last?.isLowercase == true) else { return nil }
        // "Am" is a key, and "am" more often starts a name or stands in one.
        let doubtful = !named && at == 1 && accidental == nil && mode == "m" && words[0].typed.first?.isUppercase != true
        return (.key(tonic: tonic % 12, minor: mode.map { $0.hasPrefix("m") && !$0.hasPrefix("maj") }), at, doubtful)
    }

    // MARK: Songs

    /// What is known of the sound of a song.
    struct Song {
        var bpm: Double?
        var key: (tonic: Int, minor: Bool)?
        /// How much of an instrument it has, from 0 to 1, and its place in the library for how it feels. Nil for a song that
        /// wasn't measured.
        var amount: (SongTrait) -> Double?
        var place: (SongTrait) -> Double?
    }

    struct Match: Equatable, Sendable {
        /// How well the song fits, from 0 to 1.
        var fit: Double
        /// What fits, for the song's row: "Piano 82%", "96 BPM".
        var values: [String]
    }

    /// An instrument that people hear in the song, and the most of one that a song without it is measured to have.
    private static let heard = 0.2, trace = 0.1
    /// A song that feels like the word is among this share of the library.
    private static let share = 0.3

    /// Nil for a song that doesn't fit one of the terms. A song without measures fits none about the instruments or the feel.
    func match(_ song: Song) -> Match? {
        var fits: [Double] = [], values: [String] = [], quiet: [String] = []
        func amount(_ instrument: Instrument) -> Double? {
            let parts = instrument.traits.compactMap(song.amount)
            return parts.isEmpty ? nil : min(parts.reduce(0, +), 1)
        }
        func percent(_ name: String, _ value: Double) -> String { "\(name) \(Int((value * 100).rounded()))%" }
        for term in terms {
            switch term {
            case let .has(instrument):
                guard let amount = amount(instrument), amount >= Self.heard else { return nil }
                fits.append(amount)
                values.append(percent(instrument.name, amount))
            case let .without(instrument):
                guard let amount = amount(instrument), amount <= Self.trace else { return nil }
                quiet.append(percent(instrument.name, amount))
            case let .only(instrument):
                // Rap is a part of the vocals.
                let voices: [SongTrait] = [.vocals, .rap], own = instrument.traits.contains(where: voices.contains) ? voices : instrument.traits
                let others = SongTrait.instruments.filter { !own.contains($0) }.compactMap(song.amount)
                guard let amount = amount(instrument), amount >= Self.heard * 1.5, others.allSatisfy({ $0 <= Self.heard }) else { return nil }
                fits.append(max(amount - others.reduce(0, +) / 2, 0))
                values.append(percent(instrument.name, amount))
            case let .high(trait), let .low(trait):
                guard let place = song.place(trait) else { return nil }
                let fit = term == .high(trait) ? place : 1 - place
                guard fit >= 1 - Self.share else { return nil }
                fits.append(fit)
                values.append(trait == .tempo ? song.bpm.map(Self.bpm) ?? "" : percent(trait.name, place))
            case let .tempo(range):
                guard let bpm = song.bpm, range.contains(bpm) else { return nil }
                let width = range.upperBound - range.lowerBound
                // The closest to the tempo come first, and songs in a range or past a limit are all as good.
                if width <= 7 { fits.append(1 - abs(bpm - range.lowerBound - width / 2) / width) }
                values.append(Self.bpm(bpm))
            case let .key(tonic, minor):
                guard let key = song.key, key.tonic == tonic, minor == nil || key.minor == minor else { return nil }
                quiet.append(Self.name(of: key))
            }
        }
        var shown: [String] = []
        for value in values + quiet where !value.isEmpty && !shown.contains(value) { shown.append(value) }
        return Match(fit: fits.isEmpty ? 0 : fits.reduce(0, +) / Double(fits.count), values: shown)
    }

    private static func bpm(_ value: Double) -> String { "\(Int(value.rounded())) BPM" }

    /// The key as the rows show it, such as F♯m.
    static func name(of key: (tonic: Int, minor: Bool)) -> String {
        let text = AnalysisTags.keyText(key)
        return text.prefix(1) + text.dropFirst().replacingOccurrences(of: "#", with: "♯").replacingOccurrences(of: "b", with: "♭")
    }
}

extension JumpSearch {
    /// The sound of the songs of an index, read when a search asks for it, so a song that was measured since counts at once.
    struct Sounds {
        let library: SoundLibrary?
        /// The id in `library` of the song at a place of the index.
        let id: (Int) -> String?
        let bpm: (Int) -> Double?
        let key: (Int) -> (tonic: Int, minor: Bool)?

        func song(_ item: Int) -> SoundQuery.Song {
            let at = id(item).flatMap { library?.index[$0] }
            return SoundQuery.Song(bpm: bpm(item), key: key(item), amount: { trait in at.flatMap { library?.amount(trait, at: $0) } },
                                   place: { trait in at.flatMap { library?.place(trait, at: $0) } })
        }
    }
}
