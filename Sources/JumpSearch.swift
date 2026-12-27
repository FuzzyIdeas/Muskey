import Foundation

/// Jump to: the songs, albums and artists of the library that a few typed letters name, best first, the same on the
/// Mac, in the web remote and on the iPhone.
///
/// Each word of the query can match the title, the artist or the album, without case or accents. A word that is the
/// whole word of a name beats one that starts it, which beats the initials of a name ("bdf" for Blue Delta Fever), a
/// word inside another word, and then a word with one typo, which is forgiven from four letters up. Punctuation,
/// "the" and "feat." never stop a match, and neither does a version in brackets like "(Live)": a title is matched
/// whole without it, and a query that names the version too puts that version first. Ties go to what was played more
/// often, then more recently.
///
/// Words about the sound, such as "piano", "slow" or "120 bpm", also find the songs that sound like that (`SoundQuery`).
/// They come after the songs that have the words in their names.
///
/// The names are folded and split into words once, in `Index`, and the words are kept once each, so a query checks
/// every distinct word of the library once and then adds up the matches of each item.
enum JumpSearch {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case artist, album, song

        /// Artists, then albums, then songs, for results that tie on everything else.
        var order: Int {
            switch self {
            case .artist: 0
            case .album: 1
            case .song: 2
            }
        }

        /// The hue in OKLCH that tells the kind from the others, on its pills and on its section's symbol.
        var hue: Double {
            switch self {
            case .artist: 325
            case .album: 245
            case .song: 130
            }
        }

        /// The kinds in the order that the search bars list them. The songs come last because there can be hundreds of
        /// them, which would leave the few artists and albums out of sight.
        static let sections = allCases.sorted { $0.order < $1.order }

        /// The title of its section among the results.
        var section: String {
            switch self {
            case .artist: "Artists"
            case .album: "Albums"
            case .song: "Songs"
            }
        }

        /// The symbol beside the section's title, and in place of a missing cover.
        var symbol: String {
            switch self {
            case .artist: "person.fill"
            case .album: "square.stack.fill"
            case .song: "music.note"
            }
        }
    }

    /// The results as the search bars list them: artists, albums and then songs, each kind best first. `best` is the
    /// place of the first result, the best match of all, which Return plays.
    static func sections<Hit>(_ hits: [Hit], kind: (Hit) -> Kind) -> (hits: [Hit], best: Int?) {
        guard let first = hits.first.map(kind) else { return ([], nil) }
        let groups = Kind.sections.map { wanted in (wanted, hits.filter { kind($0) == wanted }) }
        let best = groups.prefix { $0.0 != first }.reduce(0) { $0 + $1.1.count }
        return (groups.flatMap(\.1), best)
    }

    /// Something that can be found: a song with its artist and album, an album with its artist, or an artist.
    struct Item: Sendable {
        var kind: Kind
        /// The song's title, the album's title or the artist's name.
        var title: String
        /// The artist of a song or an album.
        var artist = ""
        /// The album of a song.
        var album = ""
        /// How many times it was played: a song's plays, the plays of an album's songs, or of an artist's songs.
        var plays = 0
        /// When it was played last, if Muskey knows.
        var played: Date?

        init(kind: Kind, title: String, artist: String = "", album: String = "", plays: Int = 0, played: Date? = nil) {
            self.kind = kind
            self.title = title
            self.artist = artist
            self.album = album
            self.plays = plays
            self.played = played
        }
    }

    struct Result: Sendable, Equatable {
        /// The item's place in the list that the index was made from.
        let index: Int
        let kind: Kind
        let score: Int
        /// What the song's sound has of the query, such as "Piano 82%", for its row.
        var values: [String] = []
    }

    /// How many results of each kind a search gives at most, so the songs of an artist don't push the artist and the
    /// albums out of the list.
    struct Limits: Sendable {
        var artists = 6
        var albums = 12
        var songs = 40
        var total = 50

        func of(_ kind: Kind) -> Int {
            switch kind {
            case .artist: artists
            case .album: albums
            case .song: songs
            }
        }
    }

    // MARK: Words

    /// Words that a query can leave out, and that never have to be typed to match a whole name: articles, "and",
    /// "of" and the words that introduce a featured artist.
    static let fieldStopWords: Set<String> = ["the", "a", "an", "and", "of", "feat", "ft", "featuring"]
    /// The words of a query that match nothing without failing the search. "a" stays required, since it is more
    /// often the first letter of the next word than the article.
    static let queryStopWords: Set<String> = ["the", "and", "feat", "ft", "featuring"]
    private static let featWords: Set<String> = ["feat", "ft", "featuring"]

    /// A word of a name: its letters, its place among the words of the name, how many words it stands for (two for
    /// "acdc", which "AC/DC" is also split into), and whether it is part of a version or a featured artist, or a word
    /// like "the".
    fileprivate struct Token {
        var chars: [UInt32]
        var position: Int
        var span: Int
        var version: Bool
        var stop: Bool
        /// The word joins the parts of a word with punctuation inside it, which have tokens of their own.
        var joined: Bool
    }

    /// The text without case or accents, with apostrophes dropped so "don't" is one word.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
    }

    private static func isWordScalar(_ s: Unicode.Scalar) -> Bool {
        s.properties.isAlphabetic || s.properties.numericType != nil
    }

    private static func isApostrophe(_ s: Unicode.Scalar) -> Bool {
        s == "'" || s == "\u{2019}" || s == "\u{2018}" || s == "`" || s == "\u{02BC}"
    }

    /// The words of a name. With `versions`, the words in brackets, after " - " and after "feat." are marked as the
    /// version, which a query may leave out.
    fileprivate static func tokens(_ text: String, versions: Bool) -> [Token] {
        var result: [Token] = []
        var position = 0
        var depth = 0
        var afterDash = false
        var afterFeat = false
        // The parts of the chunk between two spaces, split at punctuation.
        var parts: [[UInt32]] = []
        var part: [UInt32] = []
        var chunkHadText = false
        var chunkIsDash = false

        func endPart() {
            if !part.isEmpty { parts.append(part) }
            part = []
        }
        func endChunk() {
            endPart()
            defer {
                parts = []
                chunkHadText = false
            }
            if chunkIsDash, versions, parts.isEmpty, depth == 0 { afterDash = true }
            chunkIsDash = false
            guard !parts.isEmpty else { return }
            let first = position
            for chars in parts {
                let word = String(String.UnicodeScalarView(chars.compactMap(Unicode.Scalar.init)))
                let feat = depth == 0 && featWords.contains(word)
                let version = versions && (depth > 0 || afterDash || afterFeat)
                result.append(Token(chars: chars, position: position, span: 1, version: version || (versions && feat),
                                    stop: fieldStopWords.contains(word), joined: false))
                position += 1
                if feat, versions { afterFeat = true }
            }
            if parts.count > 1, position - first < 64 {
                let version = result[result.count - 1].version
                result.append(Token(chars: parts.flatMap { $0 }, position: first, span: parts.count, version: version, stop: false, joined: true))
            }
        }

        for scalar in fold(text).unicodeScalars {
            if scalar.properties.isWhitespace {
                endChunk()
                continue
            }
            if versions, "([{".unicodeScalars.contains(scalar) {
                endChunk()
                depth += 1
                continue
            }
            if versions, ")]}".unicodeScalars.contains(scalar) {
                endChunk()
                depth = max(0, depth - 1)
                continue
            }
            if isApostrophe(scalar) { continue }
            if isWordScalar(scalar) {
                part.append(scalar.value)
                chunkHadText = true
            } else {
                if !chunkHadText, parts.isEmpty, part.isEmpty, "-\u{2013}\u{2014}".unicodeScalars.contains(scalar) { chunkIsDash = true }
                endPart()
            }
        }
        endChunk()
        return result
    }

    /// The words of a query, each with whether it may match nothing.
    static func queryWords(_ query: String) -> [(chars: [UInt32], optional: Bool)] {
        let words = tokens(query, versions: false).filter { !$0.joined }
        let stops = words.map { queryStopWords.contains(String(String.UnicodeScalarView($0.chars.compactMap(Unicode.Scalar.init)))) }
        // A query of stop words alone, like "the", needs them.
        let allStops = !stops.contains(false)
        return words.enumerated().map { i, word in (word.chars, stops[i] && !allStops) }
    }

    // MARK: Index

    /// The items with their names split into words, made once for a library and searched for every key typed.
    final class Index: @unchecked Sendable {
        /// What a word of an item is matched with, and where it is.
        fileprivate struct Word {
            let token: Int32
            let field: UInt8
            let position: UInt8
            let span: UInt8
            let version: Bool
        }

        /// A name of an item: its role, the places of its words that a whole match needs, of its version, and its
        /// initials, with and without the stop words, and the places that each initial stands for.
        fileprivate struct Field {
            let role: UInt8
            let base: UInt64
            let version: UInt64
            let initials: Int32
            let initialPlaces: [UInt8]
            let coreInitials: Int32
            let coreInitialPlaces: [UInt8]
        }

        let items: [Item]
        /// Every distinct word, its letters one after the other, and where each word starts in them.
        private var chars: [UInt32] = []
        private var starts: [Int32] = [0]
        private var initialsChars: [UInt32] = []
        private var initialsStarts: [Int32] = [0]
        private var words: [Word] = []
        private var wordStarts: [Int32] = [0]
        private var fields: [[Field]] = []

        var count: Int { items.count }

        init(_ items: [Item]) {
            self.items = items
            var vocabulary: [[UInt32]: Int32] = [:]
            var initialsVocabulary: [[UInt32]: Int32] = [:]
            words.reserveCapacity(items.count * 8)
            fields.reserveCapacity(items.count)

            func intern(_ word: [UInt32], in vocabulary: inout [[UInt32]: Int32], chars: inout [UInt32], starts: inout [Int32]) -> Int32 {
                if let id = vocabulary[word] { return id }
                let id = Int32(starts.count - 1)
                vocabulary[word] = id
                chars.append(contentsOf: word)
                starts.append(Int32(chars.count))
                return id
            }

            for item in items {
                // A song's title, artist and album; an album's title and artist; an artist's name.
                let names: [(text: String, role: UInt8, versions: Bool)] = switch item.kind {
                case .song: [(item.title, 0, true), (item.artist, 2, true), (item.album, 3, true)]
                case .album: [(item.title, 0, true), (item.artist, 1, true)]
                case .artist: [(item.title, 0, true)]
                }
                var itemFields: [Field] = []
                for (f, name) in names.enumerated() {
                    let tokens = JumpSearch.tokens(name.text, versions: name.versions).filter { $0.position < 64 }
                    var base: UInt64 = 0, version: UInt64 = 0
                    var initials: [UInt32] = [], places: [UInt8] = []
                    var coreInitials: [UInt32] = [], corePlaces: [UInt8] = []
                    for token in tokens {
                        let id = intern(token.chars, in: &vocabulary, chars: &chars, starts: &starts)
                        words.append(Word(token: id, field: UInt8(f), position: UInt8(token.position), span: UInt8(min(token.span, 63)),
                                          version: token.version))
                        guard !token.joined else { continue }
                        let bit: UInt64 = 1 << UInt64(token.position)
                        if !token.stop { if token.version { version |= bit } else { base |= bit } }
                        guard !token.version, let first = token.chars.first else { continue }
                        initials.append(first)
                        places.append(UInt8(token.position))
                        if !token.stop {
                            coreInitials.append(first)
                            corePlaces.append(UInt8(token.position))
                        }
                    }
                    let initialsID = initials.count >= 2 ? intern(initials, in: &initialsVocabulary, chars: &initialsChars, starts: &initialsStarts) : -1
                    let coreID = coreInitials.count >= 2 && coreInitials != initials
                        ? intern(coreInitials, in: &initialsVocabulary, chars: &initialsChars, starts: &initialsStarts) : -1
                    itemFields.append(Field(role: name.role, base: base, version: version, initials: initialsID, initialPlaces: places,
                                            coreInitials: coreID, coreInitialPlaces: corePlaces))
                }
                fields.append(itemFields)
                wordStarts.append(Int32(words.count))
            }
        }

        // MARK: Matching one word

        /// How well a word of a query matches a word of the library, from best to worst. Zero is no match.
        fileprivate enum Tier: UInt8 {
            case none = 0, typoPrefix, typo, inner, initials, prefix, exact

            /// The points of a match of this tier, before the weight of the name that it is in.
            var points: Int {
                switch self {
                case .none: 0
                case .typoPrefix: 2
                case .typo: 3
                case .inner: 4
                case .initials: 7
                case .prefix: 8
                case .exact: 10
                }
            }
        }

        /// The weight of a match in the title of a song or an album, or an artist's name; in the artist of an album; in
        /// the artist of a song; and in the album of a song. An album that only its artist matches comes before the
        /// songs that only their artist matches.
        private static let roleWeights = [10, 6, 5, 5]

        private static func tier(_ q: UnsafeBufferPointer<UInt32>, _ w: UnsafeBufferPointer<UInt32>) -> Tier {
            let n = q.count, m = w.count
            var i = 0
            while i < n, i < m, q[i] == w[i] { i += 1 }
            if i == n { return n == m ? .exact : .prefix }
            if n >= 3, m > n, contains(w, q) { return .inner }
            guard n >= 4 else { return .none }
            if withinOneEdit(q, w, from: i, prefix: false) { return .typo }
            if withinOneEdit(q, w, from: i, prefix: true) { return .typoPrefix }
            return .none
        }

        private static func contains(_ w: UnsafeBufferPointer<UInt32>, _ q: UnsafeBufferPointer<UInt32>) -> Bool {
            let n = q.count, m = w.count
            guard n <= m else { return false }
            var start = 1
            while start + n <= m {
                if w[start] == q[0] {
                    var k = 1
                    while k < n, w[start + k] == q[k] { k += 1 }
                    if k == n { return true }
                }
                start += 1
            }
            return false
        }

        /// One letter changed, added, left out or swapped with the next one, at the first place where the words differ.
        /// With `prefix`, the query is within one edit of the start of the word, and the edit isn't at the query's last
        /// letter, or any word that starts like the query would match.
        private static func withinOneEdit(_ q: UnsafeBufferPointer<UInt32>, _ w: UnsafeBufferPointer<UInt32>, from i: Int, prefix: Bool) -> Bool {
            let n = q.count, m = w.count
            func rest(_ a: Int, _ b: Int) -> Bool {
                // The rest of the query from `a` against the rest of the word from `b`.
                let left = n - a
                guard left >= 0, b <= m else { return false }
                if prefix {
                    guard left <= m - b else { return false }
                } else {
                    guard left == m - b else { return false }
                }
                var k = 0
                while k < left {
                    if q[a + k] != w[b + k] { return false }
                    k += 1
                }
                return true
            }
            let last = i >= n - 1
            // A letter changed.
            if !(prefix && last), i < m, rest(i + 1, i + 1) { return true }
            // A letter added in the query.
            if !(prefix && last), rest(i + 1, i) { return true }
            // A letter left out of the query.
            if i < m, rest(i, i + 1) { return true }
            // Two letters swapped.
            if i + 1 < n, i + 1 < m, q[i] == w[i + 1], q[i + 1] == w[i], rest(i + 2, i + 2) { return true }
            return false
        }

        /// The tier of every distinct word for one word of the query.
        private func tiers(for query: [UInt32]) -> [UInt8] {
            let count = starts.count - 1
            var result = [UInt8](repeating: 0, count: count)
            query.withUnsafeBufferPointer { q in
                chars.withUnsafeBufferPointer { all in
                    starts.withUnsafeBufferPointer { starts in
                        result.withUnsafeMutableBufferPointer { out in
                            for id in 0 ..< count {
                                let w = UnsafeBufferPointer(rebasing: all[Int(starts[id]) ..< Int(starts[id + 1])])
                                out[id] = Self.tier(q, w).rawValue
                            }
                        }
                    }
                }
            }
            return result
        }

        /// The sets of initials that start with the query, for a query of two letters or more.
        private func initialMatches(for query: [UInt32]) -> [Bool] {
            let count = initialsStarts.count - 1
            guard query.count >= 2 else { return [Bool](repeating: false, count: count) }
            var result = [Bool](repeating: false, count: count)
            for id in 0 ..< count {
                let start = Int(initialsStarts[id]), end = Int(initialsStarts[id + 1])
                guard end - start >= query.count else { continue }
                var k = 0
                while k < query.count, initialsChars[start + k] == query[k] { k += 1 }
                result[id] = k == query.count
            }
            return result
        }

        // MARK: Search

        /// The items that every word of the query matches, best first, at most `limits` of each kind. An empty query
        /// finds nothing. With `sounds`, the words about the sound find songs too.
        func search(_ query: String, limits: Limits = Limits(), sounds: Sounds? = nil) -> [Result] {
            let names = named(query)
            let heard = sounds.flatMap { sounds in SoundQuery(query).map { ($0, self.heard($0, sounds: sounds)) } }
            guard let (asked, songs) = heard, !songs.isEmpty else { return ranked(names.map(\.result), limits: limits) }
            let values = Dictionary(uniqueKeysWithValues: songs.map { ($0.index, $0.values) })
            func told(_ results: [Result]) -> [Result] {
                sorted(results).map { Result(index: $0.index, kind: $0.kind, score: $0.score, values: values[$0.index] ?? []) }
            }
            // The names that have the words as they were typed come first. The songs with only a part of a word or a typo come
            // last. Artists and albums like that are left out, because they are listed above the songs.
            let whole = told(names.filter { asked.doubtful || $0.whole }.map(\.result))
            let rest = told(names.map(\.result).filter { $0.kind == .song })
            var taken: Set<Int> = []
            // The letters of a key start a word of nearly every name, so a key lists its songs first and no parts of words.
            let order = asked.keyOnly ? songs + whole : whole + songs + rest
            return limited(order.filter { taken.insert($0.index).inserted }, limits: limits)
        }

        /// The items that every word of the query matches, and whether each word is typed as it is in the names, or is the
        /// start of a word there.
        private func named(_ query: String) -> [(result: Result, whole: Bool)] {
            let words = JumpSearch.queryWords(query)
            guard !words.isEmpty else { return [] }
            let tiers = words.map { tiers(for: $0.chars) }
            let initials = words.map { initialMatches(for: $0.chars) }
            return items.indices.compactMap { item in
                score(item, words: words, tiers: tiers, initials: initials).map { (Result(index: item, kind: items[item].kind, score: $0.points), $0.whole) }
            }
        }

        /// The songs that sound as asked and have the other words in their names, the best fit first.
        private func heard(_ asked: SoundQuery, sounds: Sounds) -> [Result] {
            var songs = items.indices.filter { items[$0].kind == .song }
            if !asked.names.isEmpty {
                // A typo only counts when no name has the words as they were typed.
                let names = named(asked.names), typed = names.contains(where: \.whole)
                songs = names.filter { $0.result.kind == .song && ($0.whole || !typed) }.map(\.result.index)
            }
            // Fits in steps of 1%, so songs that fit as well are listed by their plays.
            return sorted(songs.compactMap { item in
                asked.match(sounds.song(item)).map { Result(index: item, kind: .song, score: Int(($0.fit * 100).rounded()), values: $0.values) }
            })
        }

        /// The songs that were played, the most recent first, for a query that is still empty.
        func recent(limit: Int = 12) -> [Result] {
            let played = items.indices.filter { items[$0].kind == .song && items[$0].played != nil }
            return played.sorted { items[$0].played! > items[$1].played! }.prefix(limit).map { Result(index: $0, kind: .song, score: 0) }
        }

        private func ranked(_ found: [Result], limits: Limits) -> [Result] { limited(sorted(found), limits: limits) }

        private func sorted(_ found: [Result]) -> [Result] {
            found.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                let x = items[a.index], y = items[b.index]
                if x.plays != y.plays { return x.plays > y.plays }
                if x.played != y.played { return (x.played ?? .distantPast) > (y.played ?? .distantPast) }
                if a.kind != b.kind { return a.kind.order < b.kind.order }
                if x.title.count != y.title.count { return x.title.count < y.title.count }
                return a.index < b.index
            }
        }

        private func limited(_ sorted: [Result], limits: Limits) -> [Result] {
            var taken: [Kind: Int] = [:]
            var result: [Result] = []
            for found in sorted {
                guard taken[found.kind, default: 0] < limits.of(found.kind) else { continue }
                taken[found.kind, default: 0] += 1
                result.append(found)
                if result.count == limits.total { break }
            }
            return result
        }

        /// The points of an item for the query, or nil when a word that the query needs matches none of its names, and whether
        /// the names have every word as it was typed: whole, or its first letters.
        private func score(_ item: Int, words query: [(chars: [UInt32], optional: Bool)], tiers: [[UInt8]], initials: [[Bool]]) -> (points: Int, whole: Bool)? {
            let names = fields[item]
            let range = Int(wordStarts[item]) ..< Int(wordStarts[item + 1])
            var total = 0
            var covered = [UInt64](repeating: 0, count: names.count)
            var primaryOnly = true
            // A typo or a word inside another word finds the item, but never earns the bonuses for a whole title, or a
            // typo of a title would beat the songs of an artist whose name was typed in full ("cole" for J. Cole).
            var strong = true
            var whole = true
            var required = 0
            for (q, word) in query.enumerated() {
                var best = 0, bestField = -1
                var bestTier = Tier.none
                var bestMask: UInt64 = 0
                let table = tiers[q]
                for w in range {
                    let word = words[w]
                    let tier = Tier(rawValue: table[Int(word.token)]) ?? .none
                    guard tier != .none else { continue }
                    let role = Int(names[Int(word.field)].role)
                    var points = tier.points * Self.roleWeights[role]
                    // The first word of a name counts a little more, when it is typed from its start.
                    if word.position == 0, tier.rawValue >= Tier.prefix.rawValue { points += 2 }
                    if points > best {
                        best = points
                        bestTier = tier
                        bestField = Int(word.field)
                        let span = UInt64(word.span)
                        bestMask = span >= 64 ? .max : ((1 << span) - 1) << UInt64(word.position)
                    }
                }
                let typed = word.chars.count
                for (f, name) in names.enumerated() {
                    for (id, places) in [(name.initials, name.initialPlaces), (name.coreInitials, name.coreInitialPlaces)] where id >= 0 && initials[q][Int(id)] {
                        let points = Tier.initials.points * Self.roleWeights[Int(name.role)]
                        guard points > best else { continue }
                        best = points
                        bestTier = .initials
                        bestField = f
                        bestMask = places.prefix(typed).reduce(0) { $0 | (1 << UInt64($1)) }
                    }
                }
                if best == 0 {
                    if word.optional { continue }
                    return nil
                }
                total += word.optional ? best / 2 : best
                covered[bestField] |= bestMask
                if !word.optional {
                    required += 1
                    if bestField != 0 { primaryOnly = false }
                    if bestTier.rawValue < Tier.initials.rawValue { strong = false }
                    // The last of several words can still be half typed.
                    let started = typed >= 3 || q > 0 && q == query.count - 1
                    if bestTier != .exact, bestTier != .prefix || !started { whole = false }
                }
            }
            // Every word in the title or the name itself: the item is what was typed, not something by it or on it.
            if primaryOnly, required > 0, strong { total += 30 }
            // The whole title or name was typed, versions left out, and its version too or it has none.
            if strong, let primary = names.first {
                let base = primary.base
                let complete = base == 0 ? covered[0] != 0 : covered[0] & base == base
                if complete {
                    total += 40
                    if primary.version == 0 || covered[0] & primary.version == primary.version { total += 15 }
                }
            }
            return (total, whole)
        }
    }
}
