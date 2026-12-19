import Foundation
import os
#if os(macOS)
    import Security
#endif

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TitleModel")

/// The artist and the title of a downloaded video, read from the video's title by the language model that Settings sets
/// up (`LanguageEndpoint`), the same on the Mac and on the iPhone. Whoever uploads a video writes its title in any order
/// and with any decoration, and the rules of `AlbumNames.song` read some titles wrong: a backing track whose title only
/// names a style and a key comes out with that style as its artist, and a channel that writes the song before the artist
/// swaps the two.
///
/// A backing track or a beat is named by its title, cleaned of its key, its tempo, its tags and the artist that it
/// imitates. The model only picks its name when the cleaned title has more than one part. Songs are asked about ten at a
/// time and backing tracks twenty at a time, and a long album runs a few calls at once. An answer is used only when its
/// artist and its title are made of the words of the video's title, its channel and the names that the site gives, so
/// the model can fix the order and the capitals of a name but never invent one. Without a language model, when it
/// doesn't answer in time, or when the answer has other words, the rules name the song as before. Answers are kept in
/// `Caches/Muskey/title-names-3.json`, so a video is asked about once.
enum TitleModel {
    /// What a site says about a video.
    struct Video: Hashable, Codable, Sendable {
        var title: String
        /// The channel or the uploader.
        var channel: String?
        /// The track and the artist that a music site gives. A video that has both keeps them, and no model is asked.
        var track: String? = nil
        var artist: String? = nil

        /// The site names the song already.
        var named: Bool { track?.isEmpty == false && artist?.isEmpty == false }

        /// The answers are kept by the words of the inputs, which are the same for a video in a playlist, in a sync of
        /// the playlist and at its own link.
        var key: String {
            [title, channel ?? "", track ?? "", artist ?? ""].map { TitleModel.words($0).joined(separator: " ") }.joined(separator: "\n")
        }
    }

    /// The names that a model gave for a video, checked against the inputs.
    struct Names: Codable, Equatable, Sendable {
        var title: String
        var artist: String?
        /// False for a video that is no song by a performer, like a backing track, whose artist is its channel.
        var song: Bool
        /// The model that answered, or "cleaned title" for a backing track named by its title alone.
        var model: String
    }

    /// What a model answered, before it is checked against the inputs.
    struct Guess: Equatable, Sendable {
        var artist: String
        var title: String
        var song: Bool
    }

    /// What asking about a video came to. The text of each case is for the log and the self-test.
    enum Outcome: Equatable, Sendable {
        case names(Names)
        /// The model answered with words that the inputs don't have, or it refused to answer about this title.
        case rejected(String)
        /// The model can't be asked: it isn't available, or it was paused after an error.
        case unavailable(String)
        case timedOut(String)
        case failed(String)

        var names: Names? {
            if case let .names(names) = self { return names }
            return nil
        }

        /// The answer is kept, and the video isn't asked about again.
        var kept: Bool {
            switch self {
            case .names, .rejected: true
            case .unavailable, .timedOut, .failed: false
            }
        }

        var unavailable: Bool {
            if case .unavailable = self { return true }
            return false
        }

        var timedOut: Bool {
            if case .timedOut = self { return true }
            return false
        }
    }

    // MARK: Checking an answer

    /// The words of a text in lowercase, without punctuation: `Don't Stop (feat. Ada)` reads `don t stop feat ada`.
    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The words that an answer may use: the words of the inputs, and the names inside a word that joins them by their
    /// capitals, like the channel `AdaBrookVEVO`.
    static func allowedWords(_ video: Video) -> Set<String> {
        var allowed = Set<String>()
        for text in [video.title, video.channel, video.track, video.artist].compactMap({ $0 }) {
            for word in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                allowed.insert(word.lowercased())
                for part in joinedParts(word) { allowed.insert(part.lowercased()) }
            }
        }
        return allowed
    }

    /// The names that a word joins by their capitals: `AdaBrookVEVO` holds `Ada`, `Brook` and `VEVO`. Empty for a word
    /// that holds one name.
    static func joinedParts(_ word: Substring) -> [String] {
        var parts: [String] = []
        var current = ""
        var previous: Character?
        for character in word {
            if let previous, character.isUppercase, previous.isLowercase, !current.isEmpty {
                parts.append(current)
                current = ""
            }
            current.append(character)
            previous = character
        }
        if !current.isEmpty { parts.append(current) }
        return parts.count > 1 ? parts : []
    }

    /// Each word of the inputs as they first write it, by the word in lowercase.
    static func writtenWords(_ video: Video) -> [String: String] {
        var written: [String: String] = [:]
        for text in [video.title, video.track, video.artist, video.channel].compactMap({ $0 }) {
            for word in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let lower = word.lowercased()
                if written[lower] == nil { written[lower] = String(word) }
                for part in joinedParts(word) where written[part.lowercased()] == nil { written[part.lowercased()] = part }
            }
        }
        return written
    }

    /// The text with the model's capitals, which follow the language, as in "Colinda fraților" for "COLINDA FRAȚILOR".
    /// An answer all in lowercase or all in capitals lost them, and each word is written as the inputs write it, except
    /// a word that they write all in capitals. A name that is then all in capitals and has more than one word gets the
    /// usual capitals, before a version in parentheses.
    static func recased(_ text: String, _ written: [String: String]) -> String {
        let letters = text.filter(\.isLetter)
        let lost = letters == letters.lowercased() || letters == letters.uppercased()
        var result = ""
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            if lost, let input = written[word.lowercased()], !shouted(input) { result += input } else { result += word }
            word = ""
        }
        for character in text {
            if character.isLetter || character.isNumber { word.append(character) } else {
                flush()
                result.append(character)
            }
        }
        flush()
        // The name before a version in parentheses, as in "LOW TIDE (Harbour Sessions)".
        let cut = result.range(of: " (")?.lowerBound ?? result.endIndex
        return AlbumNames.displayCase(String(result[..<cut])) + result[cut...]
    }

    /// A word of more than one letter, written all in capitals.
    static func shouted(_ word: String) -> Bool {
        word.count > 1 && word == word.uppercased() && word != word.lowercased()
    }

    /// The video's title is written all in capitals.
    static func shouts(_ video: Video) -> Bool {
        let letters = video.title.filter(\.isLetter)
        return !letters.isEmpty && letters == letters.uppercased() && letters != letters.lowercased()
    }

    /// The words that describe a video rather than name a song, as in `(Official Video)` or `(Videoclip Oficial)`.
    private static let videoWords: Set<String> = [
        "official", "oficial", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "videoclip", "clip", "music", "hd", "hq", "4k", "mv",
    ]

    /// The words that join names in a title, as in "Low Tide ft. June Harlow".
    private static let joiningWords: Set<String> = ["ft", "feat", "featuring", "and", "x", "by", "with"]

    /// The names of a guess, or nil when its artist or its title is empty or has a word that the inputs don't have, or
    /// when the title only describes the video. The title loses what video sites add to it, as the rules clean it, and
    /// a title written in capitals gets the usual capitals.
    static func check(_ guess: Guess, for video: Video, model: String) -> Names? {
        let allowed = allowedWords(video)
        func fits(_ text: String) -> Bool {
            let found = words(text)
            return !found.isEmpty && found.allSatisfy(allowed.contains)
        }
        let written = writtenWords(video)
        let cased = { (text: String) in recased(text, written) }
        var title = cased(AlbumNames.cleanTitle(guess.title.trimmingCharacters(in: .whitespacesAndNewlines)))
        // A karaoke or backing version keeps the words that say so, which the model leaves out at times.
        if !notSong(title), let label = notSongLabel(video.title) { title += " (\(label))" }
        guard fits(title), !words(title).allSatisfy(videoWords.contains) else { return nil }
        let channel = video.channel.map(AlbumNames.artistName).flatMap { $0.isEmpty ? nil : $0 }
        // A backing track or a lesson is by the channel that made it, whichever name the model gave. The model also
        // calls a song from a show's channel no song at times, so only a title that says what else it is counts, and
        // the rules name the rest.
        if !guess.song {
            guard notSong(video.title) else { return nil }
            return Names(title: title, artist: channel, song: false, model: model)
        }
        var artist = guess.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fits(artist) else { return nil }
        // The channel as the artist loses its `VEVO` or ` - Topic`, as the rules write it.
        if let raw = video.channel, artist.caseInsensitiveCompare(raw.trimmingCharacters(in: .whitespaces)) == .orderedSame, let channel { artist = channel }
        // The model names a show's channel at times when the title names the performer, as in "Artist - Song", and the
        // rules name those. A performer that the answer has in its title, as the rules read "Song - Live at the Dome"
        // from the artist's channel, leaves the answer as it is.
        if let channel, LyricsFinder.sameArtist(artist, channel),
           let ruled = AlbumNames.song(title: video.title, channel: video.channel).artist, !LyricsFinder.sameArtist(ruled, channel),
           !Set(words(ruled)).isSubset(of: words(title) + words(artist)) {
            return nil
        }
        // A title with words that are neither the song nor the channel names the performer too, as in "LOW TIDE | Mira
        // Vale | Harbour Sessions" on a show's channel, so the channel isn't its artist. A title that starts with the
        // channel's name is by the channel, whatever credits the answer leaves out, and a year or a note in brackets
        // that the answer leaves out names no one.
        if let channel, LyricsFinder.sameArtist(artist, channel), !words(video.title).starts(with: words(channel)) {
            // The artist counts too when it names more than the channel, as in "Ada Brook & Tom Reyes" on Ada Brook's channel.
            let used = Set(words(title) + words(artist) + words(channel) + words(video.channel ?? "")).union(videoWords).union(joiningWords)
            let unbracketed = video.title.replacingOccurrences(of: #"[\(\[][^\)\]]*[\)\]]"#, with: " ", options: .regularExpression)
            guard Set(words(unbracketed)).filter({ !$0.allSatisfy(\.isNumber) }).isSubset(of: used) else { return nil }
        }
        return Names(title: title, artist: AlbumNames.knownArtist(artist) ?? cased(artist), song: true, model: model)
    }

    /// Words in a video's title that say it is something to play or sing along to, not a song.
    static let notSongWords = ["backing track", "jam track", "drum loop", "drum track", "drumless", "karaoke", "sing along",
                               "sing-along", "play along", "play-along", "practice track", "click track", "metronome",
                               "minus one", "lesson", "tutorial", "how to play"]

    /// The title says that the video is a backing track, a karaoke track, a lesson or the like.
    static func notSong(_ title: String) -> Bool {
        let lower = title.lowercased()
        return notSongWords.contains { lower.contains($0) }
    }

    /// The words in parentheses or brackets of a video's title that say it is a karaoke or backing version, as in
    /// "Song - Artist (Karaoke Version)".
    static func notSongLabel(_ title: String) -> String? {
        var depth = 0
        var group = ""
        for character in title {
            if character == "(" || character == "[" {
                depth += 1
                group = ""
            } else if character == ")" || character == "]" {
                depth = max(0, depth - 1)
                let label = group.trimmingCharacters(in: .whitespaces)
                if notSong(label) { return label }
            } else if depth > 0 {
                group.append(character)
            }
        }
        return nil
    }

    // MARK: Cleaning a title

    /// Words in a video's title that say it is a backing track or a beat to play over. Their titles name a style, a
    /// key, a tempo or the artist that they imitate more often than a name of their own.
    static let instrumentalWords = ["backing track", "jam track", "type beat", "drum loop", "drum track", "drumless",
                                    "practice track", "click track", "play along", "play-along", "minus one"]
    /// A beat named by its style, as in "Dark Trap Beat".
    private static let beatStyle =
        #"\b(?i:type|trap|drill|lofi|lo-fi|hip ?hop|boom ?bap|rap|r&b|afro|reggaeton|dancehall|jazz|chill|sad|dark|hard|melodic|guitar|piano)\s+(?i:beats?)\b"#

    /// The title says that the video is a backing track or a beat.
    static func instrumental(_ title: String) -> Bool {
        let lower = title.lowercased()
        return instrumentalWords.contains { lower.contains($0) } || title.range(of: beatStyle, options: .regularExpression) != nil
    }

    /// How a video is named.
    enum Way: Equatable {
        /// The site names the song, or the video has no title.
        case notAsked
        /// A backing track whose cleaned title has one part that can be its name, or none and a style.
        case cleaned
        /// A backing track whose cleaned title has several parts that can be its name, and the model picks one.
        case picked
        /// A song, which the model names.
        case song
    }

    static func way(_ video: Video) -> Way {
        if video.named || video.title.isEmpty { return .notAsked }
        if instrumental(video.title) { return cleaned(video).names.count > 1 ? .picked : .cleaned }
        return .song
    }

    /// The title that the model is asked about: the title without emoji and symbols, or the parts of a backing track's
    /// title that `parts` leaves, joined by dashes.
    static func prepared(_ video: Video) -> String {
        let plain = withoutSymbols(video.title).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard instrumental(video.title) else { return plain }
        let parts = parts(video)
        return parts.isEmpty ? plain : parts.joined(separator: " - ")
    }

    /// The parts of a backing track's cleaned title, the ones that can be its name first.
    static func parts(_ video: Video) -> [String] {
        let cleaned = cleaned(video)
        return cleaned.names + cleaned.styles
    }

    /// The parts of a backing track's title that can name it. Its key, tempo, year and tags go, and so do the part that
    /// names the artist that it imitates, a producer's credit, a catalog number and the channel, so that the name that
    /// the video gives the track, or the words of its style, are left. The word "minor" of a key also makes the model
    /// refuse some titles, as in a minor and a trap groove. A part that said Backing Track or Beat describes the
    /// track's style, and the other parts can be its name, as in "Lofi Hip Hop Backing Track - Rainy Window". A beat
    /// whose title has nothing else keeps the artist that it imitates, as in "Big Rapper Type Beat".
    static func cleaned(_ video: Video) -> (names: [String], styles: [String]) {
        let title = withoutSymbols(video.title)
        // A group in brackets loses a credit and the words above, and an empty group goes.
        var text = ""
        var rest = Substring(title)
        while let range = rest.range(of: #"[\(\[][^\(\)\[\]]*[\)\]]"#, options: .regularExpression) {
            text += rest[..<range.lowerBound]
            let inside = String(rest[range].dropFirst().dropLast()).replacingOccurrences(of: credit, with: " ", options: .regularExpression)
            let kept = inside.lowercased().contains("type beat") ? "" : stripped(inside)
            if !kept.isEmpty { text += " (\(kept)) " }
            rest = rest[range.upperBound...]
        }
        text += rest
        let channel = video.channel.map { words(AlbumNames.artistName($0)) } ?? []
        var names: [String] = []
        var styles: [String] = []
        var imitated: [String] = []
        let pieces = text.replacingOccurrences(of: #"\s+[-–—~•]\s+|\s*[|｜]\s*|\s+//\s+"#, with: "\u{1F}", options: .regularExpression)
            .split(separator: "\u{1F}")
        for piece in pieces {
            let piece = piece.replacingOccurrences(of: credit, with: " ", options: .regularExpression)
            if piece.lowercased().contains("type beat") {
                imitated.append(stripped(piece.replacingOccurrences(of: #"(?i)\b(?:ft|feat)\.?\s.*$"#, with: " ", options: .regularExpression)))
                continue
            }
            let part = withoutBeat(stripped(piece))
            guard !part.isEmpty, words(part) != channel,
                  part.range(of: #"^[A-Z]{2,6}\s*-?\s*\d{1,5}$"#, options: .regularExpression) == nil else { continue }
            if piece.range(of: trackWords, options: .regularExpression) != nil || piece.range(of: #"\b(?i:beats?|instrumental)\b"#, options: .regularExpression) != nil {
                styles.append(part)
            } else {
                names.append(part)
            }
        }
        if names.isEmpty, styles.isEmpty, let beat = imitated.first(where: { !$0.isEmpty }) { names = [beat] }
        return (names, styles)
    }

    /// The title without emoji and symbols, which say nothing about a song.
    static func withoutSymbols(_ title: String) -> String {
        let kept = title.unicodeScalars.filter { scalar in
            !(scalar.properties.isEmojiPresentation || scalar.properties.generalCategory == .otherSymbol
                || scalar.value == 0xFE0F || scalar.value == 0x200D)
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// A producer's credit, to the end of its part: "Prod. Kilo", "produced by Kilo".
    private static let credit = #"\b(?i:prod\.?|produced)(?:\s+(?i:by))?\s+.*$"#

    /// The key, the tempo, the year, a number like #12 and tags like FREE.
    private static let describing = [
        // A key, as in "in A minor", "G Minor", "C#m" or "Am CHORD".
        #"(?:\bin\s+)?\b[A-G](?:#|b)?(?:\s*(?i:major|minor|maj|min)\b|m\b)(?:\s+(?i:chords?)\b)?"#,
        #"\bin\s+[A-G](?:#|b)?(?=[\s\W]|$)"#,
        #"\b(?i:minor|major)\b"#,
        #"\b\d{2,3}\s*(?i:bpm)\b"#, #"\b(?i:bpm)\s*\d{2,3}\b"#, #"\b(?i:bpm)\b"#,
        #"\b(?:19[5-9]\d|20[0-4]\d)\b"#,
        #"#\d+"#,
        #"\bFREE\b"#, #"\b(?i:tagless|untagged|no tags?)\b"#,
    ]
    private static let trackWords =
        #"\b(?i:backing tracks?|jam tracks?|drum loops?|drum tracks?|drumless|practice tracks?|click tracks?|play[ -]along|minus one)\b"#

    /// The text without what `describing` names and without the words that say it is a backing track.
    static func stripped(_ text: String) -> String {
        var text = text
        for pattern in describing + [trackWords] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return tidy(text)
    }

    /// A style without the words Instrumental and Beat, which say nothing about a backing track. Beat stays when one word
    /// would be left, as in "Arabic Beat".
    static func withoutBeat(_ text: String) -> String {
        let plain = tidy(text.replacingOccurrences(of: #"\b(?i:instrumental)\b"#, with: " ", options: .regularExpression))
        let bare = tidy(plain.replacingOccurrences(of: #"\b(?i:beats?)\b"#, with: " ", options: .regularExpression))
        return bare.split(separator: " ").count > 1 ? bare : plain
    }

    /// The text with single spaces, without empty brackets and without the punctuation that cleaning leaves at its ends.
    static func tidy(_ text: String) -> String {
        var text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[\(\[]\s*[\)\]]"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+([,.:;!?\)\]])"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"([\(\[])\s+"#, with: "$1", options: .regularExpression)
        let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-–—|/,:;~•.&+"))
        while true {
            let trimmed = text.trimmingCharacters(in: edges)
            if trimmed == text { return text }
            text = trimmed
        }
    }

    /// The names of a backing track: the part of its cleaned title that the model picked, or the first part that can be
    /// its name when the model picked none of them, by the channel. A karaoke or backing version of a song keeps its label, as in "Low
    /// Tide (Backing Track)".
    static func cleanedNames(_ video: Video, picked: String? = nil, model: String = cleanedTitle) -> Names? {
        let parts = parts(video)
        guard let first = parts.first else { return nil }
        let match = picked.flatMap { pick in parts.first { words($0) == words(pick) } }
        let part = match ?? first
        var title = shouts(video) ? AlbumNames.displayCase(part) : recased(part, writtenWords(video))
        if let label = notSongLabel(video.title) {
            var label = label
            for pattern in describing { label = label.replacingOccurrences(of: pattern, with: " ", options: .regularExpression) }
            if !tidy(label).isEmpty { title += " (\(tidy(label)))" }
        }
        let channel = video.channel.map(AlbumNames.artistName).flatMap { $0.isEmpty ? nil : $0 }
        return Names(title: title, artist: channel, song: false, model: match == nil ? cleanedTitle : model)
    }

    /// `Names.model` of a backing track named by its cleaned title alone, without the model.
    static let cleanedTitle = "cleaned title"

    /// A title that reads like a video's title, which the model can name more cleanly: with a dash, a bar, square
    /// brackets, words like Official or Lyrics, or the words of a backing track. A featured artist or a version in
    /// parentheses, as in `Low Tide (feat. June Harlow)`, is how a release names a song.
    static func untidy(_ title: String) -> Bool {
        title.range(of: #"\s[-–—~•]\s|[|｜\[]|//|\b(?i:official|lyrics?|video|audio|visuali[sz]er|hd|4k|mv)\b"#, options: .regularExpression) != nil
            || instrumental(title)
    }

    // MARK: Asking

    /// Seconds that a call about one video waits for an answer. A call about several videos waits a little longer for
    /// each of the others.
    static let wait: Double = 12
    /// Songs or backing tracks named in one call. Gemini and the models of a cloud service read a whole album or a
    /// playlist in one prompt, so its instructions are sent once instead of once for every few songs. A server of the
    /// local network gets fewer at a time, since it often runs a small model with a short context.
    static func perCall(_ endpoint: LanguageEndpoint?) -> Int { endpoint?.smallServer == true ? 20 : 100 }
    /// Calls that run at the same time for a playlist longer than one call.
    static let parallelCalls = 4

    /// The seconds that a call about `count` videos waits.
    static func seconds(for count: Int) -> Double { wait + 0.5 * Double(max(0, count - 1)) }

    /// Self-tests and unit tests name their songs with the rules, so that their results don't depend on the language
    /// model that the device is set up with, and they leave the kept answers alone.
    static let off: Bool = {
        let arguments = ProcessInfo.processInfo.arguments.dropFirst()
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || arguments.contains { $0.hasSuffix("selftest") && $0 != "--title-model-selftest" }
    }()

    /// The names for a video, or nil to name it with the rules: the site names the song, the model didn't answer
    /// within `seconds`, or the answer had words that the inputs don't have. A backing track always gets a name from
    /// its cleaned title. Asking about a video that is being asked about already waits for that answer.
    static func names(for video: Video, seconds: Double = wait) async -> Names? {
        guard !off else { return nil }
        let way = way(video)
        switch way {
        case .notAsked: return nil
        case .cleaned: return cleanedNames(video)
        case .picked, .song:
            let outcome = await Asker.shared.outcomes(for: [video], seconds: seconds)[0]
            await Asker.shared.save()
            return outcome.names ?? (way == .picked ? cleanedNames(video) : nil)
        }
    }

    /// A language model is set up.
    static var available: Bool { !off && LanguageEndpoint.current != nil }

    /// The names for a song in the tag editor's suggestions: an answer that the model set up now gave before, or its
    /// answer now. The songs asked about within a moment of each other, or while a call runs, are named together in the
    /// next call, so a list of downloads costs one prompt instead of one for each song.
    static func suggestion(for video: Video) async -> Names? {
        guard !off, way(video) != .notAsked else { return nil }
        guard way(video) != .cleaned else { return cleanedNames(video) }
        return await Gathered.shared.names(for: video)
    }

    /// Songs asked about one at a time, named together by `names(for:)`, one gathering after the other.
    private actor Gathered {
        static let shared = Gathered()
        private var waiting: [(video: Video, answer: CheckedContinuation<Names?, Never>)] = []
        private var running = false

        func names(for video: Video) async -> Names? {
            await withCheckedContinuation { answer in
                waiting.append((video, answer))
                guard !running else { return }
                running = true
                Task { await self.run() }
            }
        }

        private func run() async {
            // The rows of a list ask within a few milliseconds of each other.
            try? await Task.sleep(for: .milliseconds(250))
            while !waiting.isEmpty {
                let asked = waiting
                waiting = []
                var videos: [Video] = []
                for item in asked where !videos.contains(where: { $0.key == item.video.key }) { videos.append(item.video) }
                let answers = await TitleModel.names(for: videos, currentModel: true)
                for item in asked {
                    item.answer.resume(returning: videos.firstIndex { $0.key == item.video.key }.flatMap { answers[$0] })
                }
            }
            running = false
        }
    }

    /// The names for the videos of an album within `budget` seconds for all of them, asked about in calls of several
    /// videos, a few calls at once. A song without an answer by then keeps the rules' names, so a long playlist starts
    /// downloading after a short wait, and a backing track takes the first part of its cleaned title. The album stops
    /// asking once the model can't be asked or two calls took too long. Answers kept from before always count, and
    /// without `asking` they are the only ones: an add that goes on from one that stopped names its songs as that one
    /// did, so the songs that it wrote are found again. With `currentModel`, only the answers of the model set up now
    /// count, for the tag editor's cleanup after another model was picked.
    static func names(for videos: [Video], budget: Double? = nil, asking: Bool = true, currentModel: Bool = false) async -> [Names?] {
        var answers = [Names?](repeating: nil, count: videos.count)
        guard !off else { return answers }
        var picks: [Int] = []
        var songs: [Int] = []
        for (index, video) in videos.enumerated() {
            let way = way(video)
            switch way {
            case .notAsked: break
            case .cleaned: answers[index] = cleanedNames(video)
            case .picked, .song:
                if let kept = await Asker.shared.keptNames(for: video, currentModel: currentModel) {
                    answers[index] = kept
                } else if way == .picked {
                    picks.append(index)
                } else {
                    songs.append(index)
                }
            }
        }
        if asking, !(picks.isEmpty && songs.isEmpty), await Asker.shared.canAsk() {
            let started = Date()
            let deadline = started.addingTimeInterval(budget ?? min(40, 10 + 0.5 * Double(songs.count + picks.count)))
            let perCall = perCall(LanguageEndpoint.current)
            let calls = chunks(picks, perCall) + chunks(songs, perCall)
            var made = 0
            await withTaskGroup(of: (call: [Int], outcomes: [Outcome]).self) { group in
                var next = 0
                var slow = 0
                var stop = false
                func start() {
                    guard !stop, next < calls.count else { return }
                    let left = deadline.timeIntervalSinceNow
                    guard left > 1 else { return stop = true }
                    let call = calls[next]
                    next += 1
                    let questions = call.map { videos[$0] }
                    group.addTask { (call, await Asker.shared.outcomes(for: questions, seconds: min(seconds(for: call.count), left), currentModel: currentModel)) }
                }
                for _ in 0 ..< parallelCalls { start() }
                for await (call, outcomes) in group {
                    made += 1
                    for (index, outcome) in zip(call, outcomes) { answers[index] = outcome.names }
                    if outcomes.contains(where: \.unavailable) { stop = true }
                    if outcomes.contains(where: \.timedOut) {
                        slow += 1
                        if slow >= 2 { stop = true }
                    }
                    start()
                }
            }
            await Asker.shared.save()
            let named = (picks + songs).filter { answers[$0] != nil }.count
            log.info("\(String(format: "the language model named %d of %d songs in %d calls, %.1f s", named, picks.count + songs.count, made, Date().timeIntervalSince(started)), privacy: .public)")
        }
        for index in picks where answers[index] == nil { answers[index] = cleanedNames(videos[index]) }
        return answers
    }

    static func chunks(_ items: [Int], _ size: Int) -> [[Int]] {
        stride(from: 0, to: items.count, by: max(1, size)).map { Array(items[$0 ..< min($0 + max(1, size), items.count)]) }
    }

    /// Asks about videos without the kept answers and without keeping any, for the self-test, in the same calls as an
    /// album, of the endpoint that Settings sets up or of `endpoint`.
    static func ask(_ videos: [Video], endpoint given: LanguageEndpoint? = nil) async -> [Outcome] {
        var outcomes = [Outcome](repeating: .rejected("the site names the track and the artist, the model isn't asked"), count: videos.count)
        var picks: [Int] = []
        var songs: [Int] = []
        for (index, video) in videos.enumerated() {
            switch way(video) {
            case .notAsked: break
            case .cleaned: outcomes[index] = cleanedNames(video).map(Outcome.names) ?? .rejected("nothing is left of the title")
            case .picked: picks.append(index)
            case .song: songs.append(index)
            }
        }
        guard let endpoint = given ?? LanguageEndpoint.current else {
            for index in picks + songs { outcomes[index] = .unavailable("no language model is set up") }
            return outcomes
        }
        await withTaskGroup(of: (call: [Int], outcomes: [Outcome]).self) { group in
            let perCall = perCall(endpoint)
            for call in chunks(picks, perCall) + chunks(songs, perCall) {
                let questions = call.map { videos[$0] }
                group.addTask { (call, await Models.ask(questions, seconds: seconds(for: call.count), endpoint: endpoint).outcomes) }
            }
            for await (call, answers) in group {
                for (index, outcome) in zip(call, answers) { outcomes[index] = outcome }
            }
        }
        return outcomes
    }

    /// The language model that is asked, for the self-test.
    static func describeModels(_ endpoint: LanguageEndpoint? = nil) -> String {
        (endpoint ?? LanguageEndpoint.current)?.summary ?? "no language model is set up"
    }

    /// The answers kept, the questions that run, and the endpoints paused after an error.
    private actor Asker {
        static let shared = Asker()

        private struct Kept: Codable {
            /// Nil for an answer that was rejected, which isn't asked again either.
            var names: Names?
            var date: Date
        }

        private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey")
        /// Answers to the prompts before the current ones stay in the files before this one, which are deleted.
        private static let file = folder.appending(path: "title-names-4.json")
        private static let limit = 5000
        private var kept: [String: Kept]?
        private var changed = false
        private var running: [String: Task<Outcome, Never>] = [:]
        /// An endpoint is asked again after its date, after it refused the key, was busy, slow or not reachable. A
        /// change in Settings makes another endpoint, which isn't paused.
        private var paused: [String: Date] = [:]

        /// The endpoint that can be asked now.
        private func endpoint() -> LanguageEndpoint? {
            guard let endpoint = LanguageEndpoint.current else { return nil }
            return (paused[endpoint.identity] ?? .distantPast) < Date() ? endpoint : nil
        }

        func canAsk() -> Bool { endpoint() != nil }

        /// The answer kept for a video, nil when it wasn't asked about or the answer was rejected. With
        /// `currentModel`, only an answer of the model set up now.
        func keptNames(for video: Video, currentModel: Bool = false) -> Names? {
            if kept == nil { kept = Self.load() }
            guard let names = kept?[video.key]?.names else { return nil }
            return !currentModel || names.model == LanguageEndpoint.current?.model ? names : nil
        }

        /// The outcomes for videos of one way, asked about in one call, with the answers kept from before and the
        /// questions about the same videos that run already.
        func outcomes(for videos: [Video], seconds: Double, currentModel: Bool = false) async -> [Outcome] {
            if kept == nil { kept = Self.load() }
            let model = LanguageEndpoint.current?.model
            var outcomes = [Outcome?](repeating: nil, count: videos.count)
            var asked: [Int] = []
            for (index, video) in videos.enumerated() {
                if let found = kept?[video.key], !currentModel || found.names == nil || found.names?.model == model {
                    outcomes[index] = found.names.map(Outcome.names) ?? .rejected("rejected before")
                } else if let task = running[video.key] {
                    outcomes[index] = await task.value
                } else {
                    asked.append(index)
                }
            }
            guard !asked.isEmpty else { return outcomes.map { $0 ?? .failed("not asked") } }
            guard let endpoint = endpoint() else {
                let reason = LanguageEndpoint.current == nil ? "no language model is set up" : "the language model is paused after an error"
                for index in asked { outcomes[index] = .unavailable(reason) }
                return outcomes.map { $0 ?? .failed("not asked") }
            }
            let questions = asked.map { videos[$0] }
            let batch = Task.detached(priority: .utility) { await Models.ask(questions, seconds: seconds, endpoint: endpoint) }
            for (place, video) in questions.enumerated() { running[video.key] = Task { await batch.value.outcomes[place] } }
            let result = await batch.value
            for video in questions { running[video.key] = nil }
            if let pause = result.pause { paused[endpoint.identity] = Date().addingTimeInterval(pause) }
            for (place, index) in asked.enumerated() {
                let outcome = result.outcomes[place]
                switch outcome {
                case let .rejected(reason): log.info("the language model's answer was rejected: \(reason, privacy: .public)")
                case let .failed(reason), let .unavailable(reason): log.error("the language model failed: \(reason, privacy: .public)")
                case let .timedOut(model): log.notice("\(model, privacy: .public) didn't answer in time")
                case .names: break
                }
                if outcome.kept {
                    kept?[questions[place].key] = Kept(names: outcome.names, date: Date())
                    changed = true
                }
                outcomes[index] = outcome
            }
            return outcomes.map { $0 ?? .failed("not asked") }
        }

        func save() {
            guard changed, var kept else { return }
            changed = false
            if kept.count > Self.limit {
                let oldest = kept.sorted { $0.value.date < $1.value.date }.prefix(kept.count - Self.limit * 9 / 10).map(\.key)
                for key in oldest { kept[key] = nil }
                self.kept = kept
            }
            try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(kept) { try? data.write(to: Self.file, options: .atomic) }
        }

        private static func load() -> [String: Kept] {
            for old in ["title-names.json", "title-names-2.json", "title-names-3.json"] { try? FileManager.default.removeItem(at: folder.appending(path: old)) }
            return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:]
        }
    }
}

// MARK: The model

extension TitleModel {
    enum Models {
        /// The outcomes of one call, by the place of each video, and how long to leave the endpoint alone after an error.
        struct Batch: Sendable {
            var outcomes: [Outcome]
            var pause: TimeInterval?
        }

        static let songInstructions = """
        You name the songs of a music library from the titles of music videos on YouTube and other sites.

        The input lists videos by number, each with its title and its channel. Answer with one entry for each video, with \
        its number, and treat each video on its own.

        Rules:
        1. Copy every word of the artist and of the title from the inputs. Never add, translate, spell out or correct a \
        word, and never use a name that the inputs don't have.
        2. The artist is the singer, the band or the performer. Video titles name the artist before or after the song's \
        name, as in "Artist - Song", "Song - Artist", "Artist: Song", "ARTIST | SONG | Show" or "Artist sings Song". The \
        artist is never the channel when the title names a performer.
        3. Use the channel as the artist only when the video title is the song's name alone, and leave out VEVO, Official \
        and "- Topic" from the channel's name.
        4. The title is the song's name alone, without the artist and without the words that describe the video, like \
        Official Video, Official Audio, Lyrics, Visualizer, Videoclip, HD or 4K. Keep a featured singer as "(feat. Name)". \
        Keep versions like Live, Acoustic, Remix, Remastered or Karaoke Version, and the name of a session, a show or a \
        concert, in parentheses after the song's name, also when the video title gives it after a dash.
        5. Leave out credits and notes about the song: who wrote the lyrics or the music, whose song it covers, "original \
        composition", years and dates, and the quotation marks or the full stop around the song's name.
        6. Write the names with the capitals that their language uses for song titles. A name written all in capitals for \
        emphasis gets the usual capitals, as in "Colindul lunii" in Romanian or "Paper Moon" in English. Keep the capitals \
        of a name that is always written that way, like ABBA.

        Example input:
        Video 1
        Title: Ada Brook - Paper Moon (Official Video)
        Channel: Ada Brook

        Video 2
        Title: PAPER MOON | Ada Brook | Attic Sessions
        Channel: Eastgate TV

        Video 3
        Title: Paper Moon (feat. Tom Reyes) - Ada Brook [Lyrics]
        Channel: Lyric Hall

        Video 4
        Title: Paper Moon - Remastered
        Channel: Ada Brook - Topic

        Video 5
        Title: Ada Brook - PAPER MOON [cover Tom Reyes][Lyrics: June Harlow]
        Channel: Harbour Records

        Video 6
        Title: Paper Moon - Winter Lights Gala - 2023
        Channel: Ada Brook

        Video 7
        Title: Corul Harbour - „COLINDUL LUNII”.
        Channel: Corul Harbour

        Example answer:
        {"songs": [
        {"video": 1, "artist": "Ada Brook", "title": "Paper Moon"},
        {"video": 2, "artist": "Ada Brook", "title": "Paper Moon (Attic Sessions)"},
        {"video": 3, "artist": "Ada Brook", "title": "Paper Moon (feat. Tom Reyes)"},
        {"video": 4, "artist": "Ada Brook", "title": "Paper Moon (Remastered)"},
        {"video": 5, "artist": "Ada Brook", "title": "Paper Moon"},
        {"video": 6, "artist": "Ada Brook", "title": "Paper Moon (Winter Lights Gala)"},
        {"video": 7, "artist": "Corul Harbour", "title": "Colindul lunii"}
        ]}
        """

        static let pickInstructions = """
        You name backing tracks and beats from YouTube for a music library, so that each reads like the title of a song.

        The input lists tracks by number. Each title has parts separated by a dash. One part is usually the track's name, \
        and the others describe its style or its genre. Answer with one entry for each track, with its number.

        Rules:
        1. Copy every word of the name from the input. Never add, translate or correct a word.
        2. The name is the part that names the track, alone, wherever it is: words like Night Drive or Neon Lights, and \
        never words of a genre like Lofi, Hip Hop, Jazz, Funk or Synthwave. When every part only describes a style, the \
        name is the first part.
        3. Write the name with the usual capitals.

        Example input:
        Track 1: Ambient - Night Drive
        Track 2: Sunset - Chill Lofi
        Track 3: Chill Lofi Hip Hop - Rainy Window
        Track 4: Smooth Funk - Groove

        Example answer:
        {"tracks": [
        {"track": 1, "name": "Night Drive"},
        {"track": 2, "name": "Sunset"},
        {"track": 3, "name": "Rainy Window"},
        {"track": 4, "name": "Smooth Funk"}
        ]}
        """

        static func songPrompt(_ videos: [Video]) -> String {
            videos.enumerated().map { index, video in
                var lines = ["Video \(index + 1)", "Title: \(prepared(video))", "Channel: \(video.channel ?? "unknown")"]
                if let artist = video.artist, !artist.isEmpty { lines.append("Artist from the site: \(artist)") }
                if let track = video.track, !track.isEmpty { lines.append("Track from the site: \(track)") }
                return lines.joined(separator: "\n")
            }.joined(separator: "\n\n")
        }

        static func pickPrompt(_ videos: [Video]) -> String {
            videos.enumerated().map { "Track \($0 + 1): \(cleaned($1).names.joined(separator: " - "))" }.joined(separator: "\n")
        }

        static let songSchema = LanguageEndpoint.Schema(name: "songs", list("songs", of: [
            "video": ["type": "integer", "description": "The number of the video"],
            "artist": ["type": "string", "description": "The singer, the band or the performer, with words copied from the inputs"],
            "title": ["type": "string", "description": "The song's name, with words copied from the video title"],
        ]))

        static let pickSchema = LanguageEndpoint.Schema(name: "tracks", list("tracks", of: [
            "track": ["type": "integer", "description": "The number of the track"],
            "name": ["type": "string", "description": "The track's name, with words copied from its title"],
        ]))

        /// The schema of an object that holds a list of objects with these fields, all of them required, as OpenAI's
        /// strict schemas want them.
        private static func list(_ name: String, of fields: [String: [String: String]]) -> [String: Any] {
            let item: [String: Any] = ["type": "object", "properties": fields, "required": fields.keys.sorted(), "additionalProperties": false]
            return ["type": "object", "properties": [name: ["type": "array", "items": item]], "required": [name], "additionalProperties": false]
        }

        struct SongList: Decodable {
            struct Song: Decodable {
                var video: Int
                var artist: String
                var title: String
            }

            var songs: [Song]
        }

        struct NameList: Decodable {
            struct Pick: Decodable {
                var track: Int
                var name: String
            }

            var tracks: [Pick]
        }

        /// Asks the language model about videos of one way in one call: songs, or backing tracks whose names it picks.
        /// A call whose answer can't be read is asked again in halves, so that one title doesn't leave the others
        /// without an answer. An endpoint that fails is paused for a while, so the next songs don't wait for it.
        static func ask(_ videos: [Video], seconds: Double, endpoint: LanguageEndpoint) async -> Batch {
            guard !videos.isEmpty else { return Batch(outcomes: []) }
            let model = endpoint.model
            guard seconds > 0.5 else { return Batch(outcomes: videos.map { _ in .timedOut(model) }) }
            let deadline = Date().addingTimeInterval(seconds)
            let picking = way(videos[0]) == .picked
            // Gemini and a cloud model answer a whole album in a few seconds, but a call stalls at times, and one call
            // holds every song of the album. So it gets half of the time, and is sent once more in the other half. A
            // server of the local network, which can be slow, gets all of it.
            let first = endpoint.smallServer ? seconds : seconds / 2
            var answer = await within(first + 0.5, { try await respond(videos, picking: picking, endpoint: endpoint, seconds: first) })
            if answer == nil, deadline.timeIntervalSinceNow > 2 {
                log.notice("\(model, privacy: .public) didn't answer about \(videos.count, privacy: .public) songs in \(Int(first), privacy: .public) s, asking once more")
                let left = deadline.timeIntervalSinceNow
                answer = await within(left + 0.5, { try await respond(videos, picking: picking, endpoint: endpoint, seconds: left) })
            }
            switch answer {
            case let .success(guesses)?:
                return Batch(outcomes: videos.indices.map { index in
                    guard let guess = guesses[index] else { return .rejected("\(model) gave no answer about \(videos[index].title)") }
                    return judge(guess, videos[index], model: model, picking: picking)
                })
            case nil:
                // Left alone for half a minute, so the next song, or the same one when its download ends, doesn't wait
                // again.
                return Batch(outcomes: videos.map { _ in .timedOut(model) }, pause: 30)
            case let .failure(error)?:
                let failed = failure(error, model: model)
                guard failed.split, videos.count > 1 else {
                    return Batch(outcomes: videos.map { _ in failed.outcome }, pause: failed.pause)
                }
                let half = videos.count / 2
                let first = await ask(Array(videos[..<half]), seconds: deadline.timeIntervalSinceNow, endpoint: endpoint)
                guard first.pause == nil else {
                    return Batch(outcomes: first.outcomes + videos[half...].map { _ in .unavailable("\(model) is paused") }, pause: first.pause)
                }
                let second = await ask(Array(videos[half...]), seconds: deadline.timeIntervalSinceNow, endpoint: endpoint)
                return Batch(outcomes: first.outcomes + second.outcomes, pause: second.pause)
            }
        }

        static func judge(_ guess: Guess, _ video: Video, model: String, picking: Bool) -> Outcome {
            if picking {
                // The answer has to be one of the parts of the cleaned title.
                if let names = cleanedNames(video, picked: guess.title, model: model), names.model == model { return .names(names) }
                return .rejected("\(model) picked \(guess.title) for \(prepared(video))")
            }
            if let names = check(guess, for: video, model: model) { return .names(names) }
            return .rejected("\(model) answered \(guess.artist) / \(guess.title)")
        }

        /// The value of `work`, or nil once `seconds` pass first. The work is cancelled then but never waited for, so a
        /// server that keeps the connection open doesn't hold the download.
        static func within<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async -> Result<T, Error>? {
            await withCheckedContinuation { continuation in
                let finished = OSAllocatedUnfairLock(initialState: false)
                let finish = { @Sendable (result: Result<T, Error>?) in
                    let first = finished.withLock { done in
                        defer { done = true }
                        return !done
                    }
                    if first { continuation.resume(returning: result) }
                }
                let task = Task.detached(priority: .utility) {
                    do { finish(.success(try await work())) } catch { finish(.failure(error)) }
                }
                Task.detached {
                    try? await Task.sleep(for: .seconds(max(0, seconds)))
                    task.cancel()
                    finish(nil)
                }
            }
        }

        /// The answers by the place of each video in `videos`. A number that the model gives twice keeps its last
        /// answer, and a video without an answer has none.
        static func respond(_ videos: [Video], picking: Bool, endpoint: LanguageEndpoint, seconds: Double) async throws -> [Int: Guess] {
            var guesses: [Int: Guess] = [:]
            if picking {
                let answer = try await endpoint.respond(NameList.self, system: pickInstructions, prompt: pickPrompt(videos), schema: pickSchema,
                                                        effort: .low, timeout: seconds)
                for pick in answer.tracks where videos.indices.contains(pick.track - 1) {
                    guesses[pick.track - 1] = Guess(artist: "", title: pick.name, song: false)
                }
            } else {
                let answer = try await endpoint.respond(SongList.self, system: songInstructions, prompt: songPrompt(videos), schema: songSchema,
                                                        effort: .low, timeout: seconds)
                for song in answer.songs where videos.indices.contains(song.video - 1) {
                    let video = videos[song.video - 1]
                    guesses[song.video - 1] = Guess(artist: unlabelled(song.artist, "artist", video), title: unlabelled(song.title, "title", video), song: true)
                }
            }
            return guesses
        }

        /// An answer without the name of its field in front, as in "artist Mira Vale", which a small model writes at
        /// times.
        static func unlabelled(_ text: String, _ field: String, _ video: Video) -> String {
            let text = text.trimmingCharacters(in: .whitespaces)
            guard text.lowercased().hasPrefix(field + " "), !words(video.title).contains(field) else { return text }
            return String(text.dropFirst(field.count + 1)).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":")))
        }

        /// The outcome of an error, how long the endpoint is left alone after it, and whether a call about several
        /// videos is asked again in halves. An endpoint that can't be asked stops an album from asking about the rest.
        static func failure(_ error: Error, model: String) -> (outcome: Outcome, pause: TimeInterval?, split: Bool) {
            guard let failure = error as? LanguageEndpoint.Failure else {
                return (.failed("\(model): \(error.localizedDescription)"), nil, false)
            }
            switch failure {
            case .notSetUp: return (.unavailable("no language model is set up"), nil, false)
            case .refused, .notFound: return (.unavailable("\(model): \(failure.detail)"), 600, false)
            case .unreachable, .busy: return (.unavailable("\(model): \(failure.detail)"), 60, false)
            case .timedOut: return (.timedOut(model), 30, false)
            case let .status(code, _): return (.failed("\(model): \(failure.detail)"), code >= 500 ? 30 : nil, code == 400)
            case .unreadable: return (.failed("\(model): \(failure.detail)"), nil, true)
            }
        }
    }
}

// MARK: Entitlements

/// The entitlements that the app is signed with.
enum SignedEntitlements {
    static func bool(_ key: String) -> Bool {
        (value(key) as? Bool) == true
    }

    static func value(_ key: String) -> Any? {
        #if os(macOS)
            guard let task = SecTaskCreateFromSelf(nil) else { return nil }
            return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        #else
            // iOS has no call that reads them, so they are read from the code signature of the app's executable.
            return signed(in: Bundle.main.executableURL)?[key]
        #endif
    }

    /// The entitlements in the code signature of a Mach-O executable: the XML blob of its signature's superblob. Nil
    /// for a file that isn't one, or that is signed without entitlements.
    static func signed(in file: URL?) -> [String: Any]? {
        guard let file, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        func read(_ offset: UInt64, _ count: Int) -> Data? {
            guard count > 0, count < 8_000_000, (try? handle.seek(toOffset: offset)) != nil,
                  let data = try? handle.read(upToCount: count), data.count == count else { return nil }
            return data
        }
        func little(_ data: Data, _ at: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        }
        func big(_ data: Data, _ at: Int) -> UInt32 {
            data.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        }

        // A universal file holds a slice for each architecture, and the arm64 one is read.
        guard let start = read(0, 8) else { return nil }
        var slice: UInt64 = 0
        if big(start, 0) == 0xCAFE_BABE {
            let count = Int(big(start, 4))
            guard count < 16, let arches = read(8, count * 20) else { return nil }
            guard let arm = (0 ..< count).first(where: { big(arches, $0 * 20) == 0x0100_000C }) else { return nil }
            slice = UInt64(big(arches, arm * 20 + 8))
        }
        guard let header = read(slice, 32), little(header, 0) == 0xFEED_FACF else { return nil }
        let commands = Int(little(header, 16)), size = Int(little(header, 20))
        guard let loads = read(slice + 32, size) else { return nil }
        var offset = 0
        var signature: (offset: UInt32, size: UInt32)?
        for _ in 0 ..< commands where offset + 16 <= loads.count {
            let command = little(loads, offset), length = Int(little(loads, offset + 4))
            // LC_CODE_SIGNATURE
            if command == 0x1D { signature = (little(loads, offset + 8), little(loads, offset + 12)) }
            guard length >= 8 else { return nil }
            offset += length
        }
        guard let signature, let blob = read(slice + UInt64(signature.offset), Int(signature.size)), blob.count >= 12,
              big(blob, 0) == 0xFADE_0CC0 else { return nil }
        let blobs = Int(big(blob, 8))
        for index in 0 ..< blobs where 12 + index * 8 + 8 <= blob.count {
            // CSSLOT_ENTITLEMENTS, whose blob is the XML plist.
            guard big(blob, 12 + index * 8) == 5 else { continue }
            let at = Int(big(blob, 12 + index * 8 + 4))
            guard at + 8 <= blob.count, big(blob, at) == 0xFADE_7171 else { return nil }
            let end = at + Int(big(blob, at + 4))
            guard end <= blob.count, end > at + 8 else { return nil }
            return (try? PropertyListSerialization.propertyList(from: blob.subdata(in: at + 8 ..< end), format: nil)) as? [String: Any]
        }
        return nil
    }
}
