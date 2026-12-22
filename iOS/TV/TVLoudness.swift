import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVLoudness")

/// The loudness of the songs that the TV measured, for loudness normalization: songs that the Mac lists without one. The
/// caches keep them by the names of the songs' files (`TVPlayer.fileName`), so a song plays at its level from the
/// start the next time.
@MainActor
final class TVLoudness {
    struct Entry: Codable {
        var loudness: Double
        var peak: Double
    }

    private var entries: [String: Entry]
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("loudness.json")

    init() {
        entries = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    subscript(name: String) -> Entry? { entries[name] }

    /// Measures the whole file in the background and keeps the result. Nil for a file of near silence.
    func measure(_ url: URL, name: String) async -> Entry? {
        let measured = await Task.detached(priority: .utility) { LoudnessMeter.measure(url) }.value
        guard let measured else { return nil }
        let entry = Entry(loudness: measured.loudness, peak: measured.peak)
        entries[name] = entry
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: Self.file, options: .atomic) }
        log.info("measured \(measured.loudness, format: .fixed(precision: 1), privacy: .public) LUFS")
        return entry
    }
}
