import CryptoKit
import Foundation
import os

/// How well songs fit a blend by their titles and artists, as Gemini answered it (`NameMatcher`). How a song sounds can't tell
/// some artists apart that nobody plays together, and a model that has read about both can. `PresetMixer.pool` ranks the songs
/// that match by sound with it. Without an answer, a song goes by its sound alone.
///
/// The Mac's answers go to the iPhones, iPads and Apple TVs with `GET /api/presets/names`. The songs are named by
/// `SongSound.id`, which is the same on all of them.
struct NameMatches: Codable, Sendable, Equatable {
    struct Blend: Codable, Sendable, Equatable {
        /// What the blend was when Gemini was asked (`NameMatches.stamp`).
        var stamp: String
        /// When Gemini was asked last, in seconds since 1970.
        var at: Double
        /// How likely each song is kept in the blend, in thousandths.
        var songs: [String: Int] = [:]
    }

    var blends: [String: Blend] = [:]

    /// The answer of a Mac: what it knows, and whether it asks Gemini, so the devices that it answers don't ask too.
    struct Listing: Codable, Sendable {
        var asks: Bool
        var matches: NameMatches
    }

    /// The fewest songs that are worth comparing with each other.
    private static let fewest = 10

    /// How many standard deviations better or worse each song of a blend matches for its names, next to the other songs that
    /// Gemini was asked about, one at most. With twice as much, the queues have fewer artists and fit no better.
    func worth(in id: String) -> [String: Double] {
        guard let songs = blends[id]?.songs, songs.count >= Self.fewest else { return [:] }
        let odds = songs.mapValues { value -> Double in
            let share = min(max(Double(value) / 1000, 0.003), 0.997)
            return log(share / (1 - share))
        }
        let mean = odds.values.reduce(0, +) / Double(odds.count)
        return odds.mapValues { min(max(($0 - mean) / 2, -1), 1) }
    }

    /// What Gemini's answers depend on: the name of the blend and the songs that were added, liked and excluded. Nil for a
    /// blend whose name is all that is known of it.
    static func stamp(_ preset: SongPreset) -> String? {
        let songs = [preset.examples, preset.songs(.liked), preset.songs(.excluded)].map { $0.map { SongSound.id($0.sound) }.sorted() }
        guard songs.contains(where: { !$0.isEmpty }) else { return nil }
        let text = preset.name + "\n" + songs.map { $0.joined(separator: ",") }.joined(separator: "\n")
        return SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The songs to ask about and how many seconds from now, or nil when what is known is enough. A blend that changed is asked
    /// about again as a whole, but not after every song that is liked or excluded while it plays. Songs that are new among
    /// the matches are asked about once there are enough of them.
    func due(_ preset: SongPreset, songs: [String], now: Date) -> (songs: [String], wait: Double)? {
        guard let stamp = Self.stamp(preset), songs.count >= Self.fewest else { return nil }
        guard let known = blends[preset.id] else { return (songs, 0) }
        let age = max(now.timeIntervalSince1970 - known.at, 0)
        if known.stamp != stamp { return (songs, max(300 - age, 0)) }
        let missing = songs.filter { known.songs[$0] == nil }
        return missing.count >= max(songs.count / 10, Self.fewest) ? (missing, max(3600 - age, 0)) : nil
    }

    /// Keeps an answer. The songs of an older answer stay as long as the blend is the same.
    mutating func keep(_ songs: [String: Int], for id: String, stamp: String, at date: Date) {
        var blend = blends[id].flatMap { $0.stamp == stamp ? $0 : nil } ?? Blend(stamp: stamp, at: 0)
        blend.songs.merge(songs) { $1 }
        blend.at = date.timeIntervalSince1970
        blends[id] = blend
    }

    /// Takes in what another device knows: the newer answer about each blend.
    mutating func merge(_ other: NameMatches) {
        blends.merge(other.blends) { mine, theirs in
            guard mine.stamp == theirs.stamp else { return mine.at >= theirs.at ? mine : theirs }
            var both = mine.at >= theirs.at ? mine : theirs
            both.songs.merge(mine.at >= theirs.at ? theirs.songs : mine.songs) { newer, _ in newer }
            return both
        }
    }

    // MARK: The question

    /// A request to Gemini's Decisions API: what the blend is, once, and a question for each song. Only names are sent. With
    /// the measures beside them, Gemini chose worse, since they say again what the songs were already picked by.
    static func request(_ preset: SongPreset, songs: [(title: String, artist: String)]) -> [String: Any] {
        func quoted(_ text: String) -> String {
            let text = text.count > 40 ? String(text.prefix(40)) : text, encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return (try? encoder.encode(text)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        }
        func line(_ title: String, _ artist: String) -> String { "{\"title\": \(quoted(title)), \"artist\": \(quoted(artist))}" }
        func list(_ songs: [SongPreset.Example]) -> String { songs.prefix(60).map { "\n" + line($0.title, $0.artist) }.joined() }
        var input = "A blend is a queue of songs that belong together, picked from the listener's library."
        if !preset.name.isEmpty { input += " This blend is called \(quoted(preset.name))." }
        let liked = preset.songs(.liked), excluded = preset.songs(.excluded)
        if !preset.examples.isEmpty { input += "\nblend, the songs that the listener put in:" + list(preset.examples) }
        if !liked.isEmpty { input += "\nliked, songs that the listener liked in it:" + list(liked) }
        if !excluded.isEmpty { input += "\nexcluded, songs that the listener threw out of it:" + list(excluded) }
        let questions = songs.enumerated().map { i, song in
            (String(i), ["type": "noul", "instructions": "Would the listener keep this song in the blend, rather than throw it out? " + line(song.title, song.artist)])
        }
        return ["model": "gemini-decision-2", "input": input, "questions": Dictionary(uniqueKeysWithValues: questions)]
    }

    /// The answers in the order of the questions, in thousandths, and how many tokens they cost. Nil when one is missing.
    static func read(_ data: Data, count: Int) -> (answers: [Int], tokens: Int)? {
        struct Reply: Decodable {
            struct Answer: Decodable { let noul: Double }
            struct Usage: Decodable {
                let tokens: Int?
                enum CodingKeys: String, CodingKey { case tokens = "total_input_tokens" }
            }
            let answers: [String: Answer]
            let usage: Usage?
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        let answers = (0 ..< count).compactMap { reply.answers[String($0)]?.noul }.filter { $0 >= 0 && $0 <= 1 }
        return answers.count == count ? (answers.map { Int(($0 * 1000).rounded()) }, reply.usage?.tokens ?? 0) : nil
    }
}

#if !os(tvOS)
/// Keeps the answers in `Application Support/Muskey/name-matches.json`.
final class NameMatchStore: Sendable {
    static let shared = NameMatchStore()

    private let url: URL
    private let kept = OSAllocatedUnfairLock<NameMatches?>(initialState: nil)

    init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/name-matches.json")) {
        self.url = url
    }

    var matches: NameMatches {
        kept.withLock { kept in
            if let kept { return kept }
            let read = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(NameMatches.self, from: $0) } ?? NameMatches()
            kept = read
            return read
        }
    }

    /// Changes the answers and writes them when something is different.
    func change(_ body: (inout NameMatches) -> Void) {
        var changed = matches
        body(&changed)
        let new = changed
        guard new != matches else { return }
        kept.withLock { $0 = new }
        guard let data = try? JSONEncoder().encode(new) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
#endif
