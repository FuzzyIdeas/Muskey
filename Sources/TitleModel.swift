import Foundation
import os
#if canImport(FoundationModels)
    import FoundationModels
#endif
#if os(macOS)
    import Security
#endif

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TitleModel")

/// The artist and the title of a downloaded video, read from the video's title by Apple's language model, the same on
/// the Mac and on the iPhone. Whoever uploads a video writes its title in any order and with any decoration, and the
/// rules of `AlbumNames.song` read some titles wrong: a backing track whose title only names a style and a key comes out
/// with that style as its artist, and a channel that writes the song before the artist swaps the two.
///
/// The server model of Private Cloud Compute is asked when the app's signature allows it, and the on-device model
/// otherwise. An answer is used only when its artist and its title are made of the words of the video's title, its
/// channel and the names that the site gives, so the model can fix the order and the capitals of a name but never
/// invent one. Without a model, when no model answers within a few seconds, or when the answer has other words, the
/// rules name the song as before. Answers are kept in `Caches/Muskey/title-names.json`, so a video is asked about once.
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
        /// The model that answered.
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
        /// No model can be asked: none is available, or the ones available were paused after an error.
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

    /// The words that describe a video rather than name a song, as in `(Official Video)` or `(Videoclip Oficial)`.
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

    /// The text with each word written as the inputs write it, since a model changes capitals at times. A name that
    /// is then all in capitals and has more than one word gets the usual capitals, before a version in parentheses.
    static func recased(_ text: String, _ written: [String: String]) -> String {
        var result = ""
        var word = ""
        func flush() {
            guard !word.isEmpty else { return }
            result += written[word.lowercased()] ?? word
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

    private static let videoWords: Set<String> = [
        "official", "oficial", "video", "audio", "lyric", "lyrics", "visualizer", "visualiser", "videoclip", "clip", "music", "hd", "hq", "4k", "mv",
    ]

    /// The names of a guess, or nil when its artist or its title is empty or has a word that the inputs don't have, or
    /// when the title only describes the video. The title loses what video sites add to it, as the rules clean it, and
    /// a title written in capitals gets the usual capitals.
    static func check(_ guess: Guess, for video: Video, model: String) -> Names? {
        let allowed = allowedWords(video)
        func fits(_ text: String) -> Bool {
            let found = words(text)
            return !found.isEmpty && found.allSatisfy(allowed.contains)
        }
        let letters = video.title.filter(\.isLetter)
        let shouts = !letters.isEmpty && letters == letters.uppercased() && letters != letters.lowercased()
        let written = writtenWords(video)
        let cased = { (text: String) in shouts ? AlbumNames.displayCase(text) : recased(text, written) }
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

    // MARK: Asking

    /// Seconds that a song waits for an answer.
    static let wait: Double = 6
    /// Songs of an album asked about at once, which the server model answers side by side. The on-device model gets
    /// one at a time.
    static let parallel = 3
    /// Self-tests and unit tests name their songs with the rules, so that their results don't depend on the models of
    /// the device that runs them, and they leave the kept answers alone.
    static let off: Bool = {
        let arguments = ProcessInfo.processInfo.arguments.dropFirst()
        return ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || arguments.contains { $0.hasSuffix("selftest") && $0 != "--title-model-selftest" }
    }()

    /// The model's names for a video, or nil to name it with the rules: the site names the song, no model answered
    /// within `seconds`, or the answer had words that the inputs don't have. Asking about a video that is being asked
    /// about already waits for that answer.
    static func names(for video: Video, seconds: Double = wait) async -> Names? {
        guard !off, !video.named, !video.title.isEmpty else { return nil }
        let outcome = await Asker.shared.outcome(for: video, seconds: seconds)
        await Asker.shared.save()
        return outcome.names
    }

    /// The model's names for the videos of an album, a few at a time, within `budget` seconds for all of them. A song
    /// without an answer by then keeps the rules' names, so a long playlist starts downloading after a short wait.
    /// The album stops asking once no model can be asked or two questions took too long. Answers kept from before
    /// always count, and without `asking` they are the only ones: an add that goes on from one that stopped names its
    /// songs as that one did, so the songs that it wrote are found again.
    static func names(for videos: [Video], budget: Double? = nil, asking: Bool = true) async -> [Names?] {
        var answers = [Names?](repeating: nil, count: videos.count)
        guard !off else { return answers }
        var asked: [Int] = []
        for index in videos.indices where !videos[index].named && !videos[index].title.isEmpty {
            if let kept = await Asker.shared.keptNames(for: videos[index]) {
                answers[index] = kept
            } else {
                asked.append(index)
            }
        }
        guard asking, !asked.isEmpty, await Asker.shared.canAsk() else { return answers }
        let together = await Asker.shared.cloudReady() ? parallel : 1
        let started = Date()
        let deadline = started.addingTimeInterval(budget ?? min(30, 5 + 2 * Double(asked.count)))
        var stopped = false
        var slow = 0
        await withTaskGroup(of: (Int, Outcome).self) { group in
            var next = asked.makeIterator()
            func askNext() {
                guard !stopped, let index = next.next() else { return }
                let left = deadline.timeIntervalSinceNow
                guard left > 1 else {
                    stopped = true
                    return
                }
                let video = videos[index]
                group.addTask { (index, await Asker.shared.outcome(for: video, seconds: min(wait, left))) }
            }
            for _ in 0 ..< together { askNext() }
            for await (index, outcome) in group {
                answers[index] = outcome.names
                switch outcome {
                case .unavailable: stopped = true
                case .timedOut:
                    slow += 1
                    if slow >= 2 { stopped = true }
                default: break
                }
                askNext()
            }
        }
        await Asker.shared.save()
        let named = answers.compactMap { $0 }.count
        log.info("\(String(format: "the language model named %d of %d songs in %.1f s", named, asked.count, Date().timeIntervalSince(started)), privacy: .public)")
        return answers
    }

    /// Asks the models about a video without the kept answers and without keeping this one, for the self-test.
    static func ask(_ video: Video, seconds: Double = wait) async -> Outcome {
        await Models.ask(video, seconds: seconds, cloud: true, device: true).outcome
    }

    /// The models that can be asked, for the self-test.
    static func describeModels() -> String { Models.describe() }

    /// The answers kept, the questions that run, and the models paused after an error.
    private actor Asker {
        static let shared = Asker()

        private struct Kept: Codable {
            /// Nil for an answer that was rejected, which isn't asked again either.
            var names: Names?
            var date: Date
        }

        private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/title-names.json")
        private static let limit = 5000
        private var kept: [String: Kept]?
        private var changed = false
        private var running: [String: Task<Models.Attempt, Never>] = [:]
        /// A model is asked again after this date, after its quota ran out, it was busy, or it couldn't be reached.
        private var cloudPaused = Date.distantPast
        private var devicePaused = Date.distantPast

        func canAsk() -> Bool {
            Models.available(cloud: cloudPaused < Date(), device: devicePaused < Date())
        }

        func cloudReady() -> Bool { cloudPaused < Date() && Models.cloudReady() }

        /// The answer kept for a video, nil when it wasn't asked about or the answer was rejected.
        func keptNames(for video: Video) -> Names? {
            if kept == nil { kept = Self.load() }
            return kept?[video.key]?.names
        }

        func outcome(for video: Video, seconds: Double) async -> Outcome {
            let key = video.key
            if kept == nil { kept = Self.load() }
            if let found = kept?[key] { return found.names.map(Outcome.names) ?? .rejected("rejected before") }
            if let task = running[key] { return await task.value.outcome }
            let cloud = cloudPaused < Date(), device = devicePaused < Date()
            let task = Task.detached(priority: .utility) { await Models.ask(video, seconds: seconds, cloud: cloud, device: device) }
            running[key] = task
            let attempt = await task.value
            running[key] = nil
            if let pause = attempt.cloudPause {
                cloudPaused = Date().addingTimeInterval(pause)
                log.notice("\(String(format: "the server model is paused for %.0f s", pause), privacy: .public)")
            }
            if let pause = attempt.devicePause { devicePaused = Date().addingTimeInterval(pause) }
            switch attempt.outcome {
            case let .rejected(reason): log.info("the language model's answer was rejected: \(reason, privacy: .public)")
            case let .failed(reason): log.error("the language model failed: \(reason, privacy: .public)")
            case let .timedOut(model): log.notice("\(model, privacy: .public) didn't answer in time")
            default: break
            }
            if attempt.outcome.kept {
                kept?[key] = Kept(names: attempt.outcome.names, date: Date())
                changed = true
            }
            return attempt.outcome
        }

        func save() {
            guard changed, var kept else { return }
            changed = false
            if kept.count > Self.limit {
                let oldest = kept.sorted { $0.value.date < $1.value.date }.prefix(kept.count - Self.limit * 9 / 10).map(\.key)
                for key in oldest { kept[key] = nil }
                self.kept = kept
            }
            try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(kept) { try? data.write(to: Self.file, options: .atomic) }
        }

        private static func load() -> [String: Kept] {
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Kept].self, from: $0) } ?? [:]
        }
    }
}

// MARK: The models

extension TitleModel {
    enum Models {
        /// An outcome, and how long to leave a model alone after the error that it gave.
        struct Attempt: Sendable {
            var outcome: Outcome
            var cloudPause: TimeInterval?
            var devicePause: TimeInterval?
        }

        /// The server model answers only an app whose signature carries this entitlement, and a request without it stops
        /// the app, which the model's availability doesn't tell. Apple gives it to an app on request.
        static let cloudEntitlement = "com.apple.developer.private-cloud-compute"
        static let entitled = SignedEntitlements.bool(cloudEntitlement)

        static let cloudName = "Private Cloud Compute"

        static let instructions = """
        You name the song in the title of a video from YouTube or another site.

        Rules:
        1. Copy every word of the artist and of the title from the inputs. Never add, translate, spell out or correct a \
        word, and never use a name that the inputs don't have.
        2. The artist is the singer, the band or the performer. Video titles write the artist before or after the \
        song's name, as in "Artist - Song", "Song - Artist", "ARTIST | SONG | Show" or "Song by Artist". A featured \
        singer stays in the title as "(feat. Name)".
        3. Use the channel as the artist only when the video title names no performer, and leave out VEVO, Official and \
        "- Topic" from the channel's name.
        4. The title is the song's name, without the artist and without the words that describe the video, like Official \
        Video, Official Audio, Lyrics, Lyric Video, Visualizer, HD or 4K. Keep versions like Live, Acoustic, Remix or \
        Remastered, and the name of a live session or a show, in parentheses after the song's name.
        5. When the video title is written all in capitals, write the names with the usual capitals.
        6. Set isSong to false when the video is no song by a performer: a backing track, a jam track, a drum loop, a \
        karaoke track or a lesson, whose title only names a style, a key or a tempo. Then the title is the video title \
        without the words that describe the video, and the artist is the channel.

        Examples:
        Video title: Ada Brook - Paper Moon (Official Video)
        Channel: Ada Brook
        Answer: isSong true, artist Ada Brook, title Paper Moon

        Video title: PAPER MOON | Ada Brook | Attic Sessions
        Channel: Eastgate TV
        Answer: isSong true, artist Ada Brook, title Paper Moon (Attic Sessions)

        Video title: Funk Backing Track in D minor (95 bpm)
        Channel: Pine Street Jams
        Answer: isSong false, artist Pine Street Jams, title Funk Backing Track in D minor (95 bpm)
        """

        static func prompt(_ video: Video) -> String {
            var lines = ["Video title: \(video.title)", "Channel: \(video.channel ?? "unknown")"]
            if let artist = video.artist, !artist.isEmpty { lines.append("Artist from the site: \(artist)") }
            if let track = video.track, !track.isEmpty { lines.append("Track from the site: \(track)") }
            return lines.joined(separator: "\n")
        }

        static func available(cloud: Bool, device: Bool) -> Bool {
            #if canImport(FoundationModels)
                if cloud, cloudReady() { return true }
                return device && SystemLanguageModel.default.availability == .available
            #else
                return false
            #endif
        }

        /// The server model can be asked: the app is signed for it, and the model is available with quota left.
        static func cloudReady() -> Bool {
            #if canImport(FoundationModels)
                guard entitled, #available(macOS 27, iOS 27, *) else { return false }
                let model = PrivateCloudComputeLanguageModel()
                return model.availability == .available && !model.quotaUsage.isLimitReached
            #else
                return false
            #endif
        }

        static func deviceName() -> String {
            #if canImport(FoundationModels)
                if #available(macOS 27, iOS 27, *) { return "on-device \(SystemLanguageModel.default.variant.displayName)" }
            #endif
            return "on-device"
        }

        static func describe() -> String {
            var lines = ["entitlement \(cloudEntitlement): \(entitled ? "signed" : "missing, the server model is never asked")"]
            #if canImport(FoundationModels)
                if entitled, #available(macOS 27, iOS 27, *) {
                    let model = PrivateCloudComputeLanguageModel()
                    lines.append("\(cloudName): \(model.availability == .available ? "available" : "\(model.availability)"), quota \(model.quotaUsage.isLimitReached ? "reached" : "left")")
                }
                let device = SystemLanguageModel.default.availability
                lines.append("\(deviceName()): \(device == .available ? "available" : "\(device)")")
            #else
                lines.append("FoundationModels isn't part of this build")
            #endif
            return lines.joined(separator: "\n")
        }

        /// Asks the server model first, then the on-device model with the time left. A model that fails is paused for a
        /// while, so the next songs don't wait for it.
        static func ask(_ video: Video, seconds: Double, cloud: Bool, device: Bool) async -> Attempt {
            #if canImport(FoundationModels)
                let deadline = Date().addingTimeInterval(seconds)
                var attempt = Attempt(outcome: .unavailable("no language model is available"))
                let onDevice = device && SystemLanguageModel.default.availability == .available
                if cloud, cloudReady(), #available(macOS 27, iOS 27, *) {
                    // The server model gets most of the time, and the on-device model the rest when the server is slow.
                    switch await within(onDevice ? seconds * 0.6 : seconds, { try await respond(PrivateCloudComputeLanguageModel(), video) }) {
                    case let .success(guess)?:
                        return Attempt(outcome: judge(guess, video, model: cloudName))
                    case nil:
                        attempt = Attempt(outcome: .timedOut(cloudName), cloudPause: 60)
                    case let .failure(error)?:
                        attempt = failure(error, model: cloudName)
                    }
                }
                let left = deadline.timeIntervalSinceNow
                guard onDevice, left > 1 else { return attempt }
                let model = deviceName()
                switch await within(left, { try await respond(SystemLanguageModel.default, video) }) {
                case let .success(guess)?:
                    attempt.outcome = judge(guess, video, model: model)
                case nil:
                    // Left alone for a minute, so the next song, or the same one when its download ends, doesn't
                    // wait again.
                    attempt.outcome = .timedOut(model)
                    attempt.devicePause = 60
                case let .failure(error)?:
                    let failed = failure(error, model: model)
                    attempt.outcome = failed.outcome
                    attempt.devicePause = failed.cloudPause
                }
                return attempt
            #else
                return Attempt(outcome: .unavailable("FoundationModels isn't part of this build"))
            #endif
        }

        static func judge(_ guess: Guess, _ video: Video, model: String) -> Outcome {
            if let names = check(guess, for: video, model: model) { return .names(names) }
            return .rejected("\(model) answered \(guess.artist) / \(guess.title)\(guess.song ? "" : ", no song")")
        }

        /// The value of `work`, or nil once `seconds` pass first. The work is cancelled then but never waited for, since
        /// a model that doesn't stop at once would hold the download for as long as it takes.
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

        #if canImport(FoundationModels)
            /// The song in a video's title, as the model generates it. Whether it is a song comes first, since the names
            /// depend on it.
            @available(macOS 26.0, iOS 26.0, *)
            @Generable(description: "The song in the title of a video")
            struct SongGuess {
                @Guide(description: "False for a backing track, a jam track, a drum loop, a karaoke track or a lesson, whose title only names a style, a key or a tempo")
                var isSong: Bool
                @Guide(description: "The singer, the band or the performer, with words copied from the inputs")
                var artist: String
                @Guide(description: "The song's name, with words copied from the video title")
                var title: String
            }

            @available(macOS 26.0, iOS 26.0, *)
            static func respond(_ model: SystemLanguageModel, _ video: Video) async throws -> Guess {
                let session = LanguageModelSession(model: model, instructions: instructions)
                let answer = try await session.respond(to: prompt(video), generating: SongGuess.self, options: GenerationOptions(samplingMode: .greedy)).content
                return Guess(artist: answer.artist, title: answer.title, song: answer.isSong)
            }

            @available(macOS 27.0, iOS 27.0, *)
            static func respond(_ model: PrivateCloudComputeLanguageModel, _ video: Video) async throws -> Guess {
                let session = LanguageModelSession(model: model, instructions: instructions)
                let answer = try await session.respond(to: prompt(video), generating: SongGuess.self, options: GenerationOptions(samplingMode: .greedy)).content
                return Guess(artist: answer.artist, title: answer.title, song: answer.isSong)
            }
        #endif

        /// The outcome of an error, and how long the model that gave it is left alone, in `cloudPause` for either model.
        /// A title that the model refuses is kept as rejected, so it isn't asked about again.
        static func failure(_ error: Error, model: String) -> Attempt {
            #if canImport(FoundationModels)
                if #available(macOS 27, iOS 27, *) {
                    if let error = error as? PrivateCloudComputeLanguageModel.Error {
                        switch error {
                        case let .quotaLimitReached(quota):
                            let reset = quota.resetDate.map { $0.timeIntervalSinceNow } ?? 3600
                            return Attempt(outcome: .failed("\(model) quota reached"), cloudPause: min(86400, max(300, reset)))
                        case .networkFailure, .serviceUnavailable:
                            return Attempt(outcome: .failed("\(model) unreachable: \(error.localizedDescription)"), cloudPause: 300)
                        @unknown default:
                            return Attempt(outcome: .failed("\(model): \(error.localizedDescription)"), cloudPause: 300)
                        }
                    }
                    if let error = error as? LanguageModelError {
                        switch error {
                        case .rateLimited: return Attempt(outcome: .failed("\(model) is busy"), cloudPause: 60)
                        case .guardrailViolation, .refusal:
                            return Attempt(outcome: .rejected("\(model) refused: \(error.localizedDescription)"))
                        // The language may be the device's and not the title's, so the title is asked about again later.
                        case .unsupportedLanguageOrLocale:
                            return Attempt(outcome: .failed("\(model) doesn't support the language: \(error.localizedDescription)"))
                        default: break
                        }
                    }
                    if error is SystemLanguageModel.Error { return Attempt(outcome: .failed("\(model) isn't ready"), cloudPause: 300) }
                }
            #endif
            return Attempt(outcome: .failed("\(model): \(error.localizedDescription)"))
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
