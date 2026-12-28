import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Presets")

/// Asks Gemini which songs of the library fit each blend by their titles and artists, a while after a blend or the library
/// changed. Nothing waits for it: a queue is made with the answers that are there, and without any it goes by the sound. A
/// question about some three hundred songs costs a fraction of a cent.
///
/// Only a Gemini key that is set up as the language model is used, with Blend matching on. An iPhone whose Mac asks takes the
/// Mac's answers and asks nothing.
@MainActor
final class NameMatcher {
    static let shared = NameMatcher()

    /// A song of the library by its names, for the question.
    struct Song {
        /// `SongSound.id`
        var id: String
        var title: String, artist: String
    }

    /// The blends, and the songs that match one of them by their sound.
    struct Source {
        var blends: () -> [SongPreset]
        var songs: (SongPreset) -> [Song]
        /// Another device asks for this one.
        var spared: () -> Bool = { false }
    }

    var source: Source?
    private var waiting: Task<Void, Never>?
    private var asking = false
    /// No question goes out before this date, after one that failed.
    private var pausedUntil = Date.distantPast
    private let store: NameMatchStore

    init(store: NameMatchStore = .shared) { self.store = store }

    /// Gemini is the language model, it has a key, and Blend matching is on.
    static var ready: Bool { LanguageEndpointStore.matchesBlends && LanguageEndpointStore.provider == .gemini && LanguageKeychain.key(.gemini) != nil }

    /// Something that the answers depend on changed. Several changes in a row are asked about once.
    func changed(after seconds: Double = 20) {
        guard Self.ready, source != nil else { return }
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await self?.ask()
        }
    }

    /// The key was set up, or it works again.
    func connected() {
        pausedUntil = .distantPast
        changed()
    }

    private func ask() async {
        guard let source, Self.ready, !source.spared(), !asking, let key = LanguageKeychain.key(.gemini) else { return }
        guard Date() >= pausedUntil else { return changed(after: pausedUntil.timeIntervalSinceNow + 1) }
        asking = true
        var next = Double.infinity
        let blends = source.blends(), shown = Set(blends.map(\.id))
        if !blends.isEmpty { store.change { $0.blends = $0.blends.filter { shown.contains($0.key) } } }
        for blend in blends {
            // A song that the library has in several albums is asked about once.
            var seen: Set<String> = []
            let songs = source.songs(blend).filter { seen.insert($0.id).inserted }
            guard let stamp = NameMatches.stamp(blend), let due = store.matches.due(blend, songs: songs.map(\.id), now: Date()) else { continue }
            guard due.wait <= 0 else {
                next = min(next, due.wait)
                continue
            }
            let wanted = Set(due.songs), asked = songs.filter { wanted.contains($0.id) }
            do {
                let answer = try await Self.ask(blend, asked, key: key)
                store.change { $0.keep(Dictionary(uniqueKeysWithValues: zip(asked.map(\.id), answer.answers)), for: blend.id, stamp: stamp, at: Date()) }
                log.info("names: \(asked.count) songs of a blend, \(answer.tokens) tokens")
            } catch {
                let failure = error as? LanguageEndpoint.Failure ?? .unreachable(error.localizedDescription)
                let pause: Double = switch failure {
                case .refused, .notFound: 6 * 3600
                default: 600
                }
                pausedUntil = Date().addingTimeInterval(pause)
                next = pause
                log.notice("names: \(failure.detail, privacy: .public)")
                break
            }
        }
        asking = false
        if next < .infinity { changed(after: next + 1) }
    }

    static func ask(_ blend: SongPreset, _ songs: [Song], key: String) async throws -> (answers: [Int], tokens: Int) {
        var request = URLRequest(url: LanguageEndpoint.geminiAPI.appending(path: "decisions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: NameMatches.request(blend, songs: songs.map { ($0.title, $0.artist) }))
        guard let answer = NameMatches.read(try await LanguageEndpoint.send(request, timeout: 60), count: songs.count) else {
            throw LanguageEndpoint.Failure.unreadable("not an answer for every song")
        }
        return answer
    }
}
