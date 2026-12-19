import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Loudness")

/// The loudness of the files that Muskey Player plays, for Settings > Library > Loudness normalization: read from a
/// file's ReplayGain tags, or measured over the whole file once, in the background, and kept by path, size and date in
/// the caches folder. Main thread only.
@MainActor
final class LoudnessCache {
    static let shared = LoudnessCache()

    private struct Entry: Codable {
        var size: Int64
        var modified: Double
        var loudness: Double
        var peak: Double
    }

    private var entries: [String: Entry]
    private var measuring: Set<String> = []
    private var saveTask: Task<Void, Never>?

    private static var file: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/Library/loudness.json")
    }

    private init() {
        entries = (try? Data(contentsOf: Self.file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    static var enabled: Bool { UserDefaults.standard.object(forKey: "loudnessNormalization") as? Bool ?? true }

    /// The volume of Muskey Player for the file at `path`, from 0 to 1: lower for a song louder than the common level.
    /// Muskey Player can't play louder than the file, so a quieter song plays as it is. Nil while it isn't known yet,
    /// and 1 with Loudness normalization off.
    func level(for path: String) -> Float? {
        guard Self.enabled else { return 1 }
        guard let stats = Self.stats(path), let entry = entries[path], entry.size == stats.size, entry.modified == stats.modified else { return nil }
        return Float(min(1, pow(10, ReplayGain.playbackGain(loudness: entry.loudness, peak: entry.peak) / 20)))
    }

    /// Finds the loudness of a file that has none known: its tags, or a measure of the whole file. `done` runs once it
    /// is known.
    func find(_ path: String, done: @escaping @MainActor () -> Void) {
        guard Self.enabled, level(for: path) == nil, !measuring.contains(path), let stats = Self.stats(path) else { return }
        measuring.insert(path)
        Task { @MainActor in
            defer { measuring.remove(path) }
            let url = URL(fileURLWithPath: path)
            let items = (try? await AVURLAsset(url: url).load(.metadata)) ?? []
            let tagged = await AnalysisTags.read(items)
            var found = tagged.loudness.map { (loudness: $0, peak: tagged.peak ?? 1) }
            if found == nil {
                found = await Task.detached(priority: .utility) { LoudnessMeter.measure(url) }.value
            }
            guard let found else { return }
            entries[path] = Entry(size: stats.size, modified: stats.modified, loudness: found.loudness, peak: found.peak)
            log.info("loudness \(found.loudness, format: .fixed(precision: 1)) LUFS for a song of Muskey Player, from its \(tagged.loudness == nil ? "audio" : "tags", privacy: .public)")
            scheduleSave()
            done()
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let data = try? JSONEncoder().encode(entries) else { return }
            try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: Self.file, options: .atomic)
        }
    }

    private static func stats(_ path: String) -> (size: Int64, modified: Double)? {
        guard let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        return (Int64(values.fileSize ?? 0), values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }
}
