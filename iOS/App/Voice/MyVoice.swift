import Foundation
import Observation

/// Voice range detection learns the singer's range from the key shifts saved on songs, and suggests a key for each song.
///
/// Each song with a saved shift and a known melody range gives a sample: the melody range moved by the shift. The
/// range is the middle of those samples (the median of their lowest notes and of their highest notes) once there are
/// at least three. The suggestion for a song is the smallest shift that fits its melody range inside that range. It
/// only marks a slice of the ring: nothing changes the key until that slice is tapped.
///
/// Mac songs carry their melody range from the Mac's analysis. iPhone songs get one from their vocals once the
/// instruments are separated, kept here by `Song.memoryKey`.
///
/// A song deleted from the list in Settings stays out of the range while its saved shift stays the same. Its melody
/// range is kept, so it still gets a suggestion, and a different shift saved on it later gives a new sample.
@MainActor @Observable
final class MyVoice {
    /// The lowest and highest sung notes, as MIDI pitches.
    struct Range: Codable, Equatable, Sendable {
        var low: Double
        var high: Double
    }

    /// A song's melody range as it is saved, with the title, artist and key that Settings lists it by. Those three are
    /// optional, so a file saved before they were kept still decodes; they are filled in once the song is listed.
    struct Melody: Codable, Equatable, Sendable {
        var low: Double
        var high: Double
        var title: String?
        var artist: String?
        var key: String?

        var range: Range { Range(low: low, high: high) }

        init(_ range: Range, of song: Song? = nil) {
            low = range.low
            high = range.high
            title = song?.title
            artist = song?.artist
            key = song?.key
        }
    }

    /// A song that gave a sample: its melody range moved by its saved shift, and the key it is sung in.
    struct Sample: Identifiable, Equatable, Sendable {
        /// The song's `memoryKey`.
        let id: String
        let title: String
        let artist: String?
        /// The song's own key, before the shift.
        let key: MusicKey?
        let shift: Int
        let range: Range
        let saved: Date
    }

    static let samplesNeeded = 3

    /// The singer's range, nil while fewer than three songs are known.
    private(set) var range: Range?
    /// Songs that gave a sample so far, the last shift saved first.
    private(set) var sampled: [Sample] = []
    var sampleCount: Int { sampled.count }

    /// "A2 to E4", nil while fewer than three songs are known.
    var rangeText: String? { range.map(Self.text) }

    @ObservationIgnored weak var model: AppModel?
    /// Melody ranges of songs by `Song.memoryKey`, saved so that a Mac song keeps its sample when the Mac is away.
    @ObservationIgnored private(set) var melodies: [String: Melody] = [:]
    /// The shift that was saved on each song deleted from the list, by `Song.memoryKey`. It is kept in a file of its own,
    /// since every song listed rewrites its `Melody`.
    @ObservationIgnored private(set) var removed: [String: Int] = [:]
    @ObservationIgnored private let url: URL
    @ObservationIgnored private let removedURL: URL

    init(url: URL = URL.applicationSupportDirectory.appending(path: "melody-ranges.json")) {
        self.url = url
        removedURL = Self.removedURL(for: url)
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([String: Melody].self, from: data) { melodies = saved }
        if let data = try? Data(contentsOf: removedURL), let saved = try? JSONDecoder().decode([String: Int].self, from: data) { removed = saved }
    }

    /// "melody-ranges-removed.json" beside "melody-ranges.json".
    static func removedURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: url.deletingPathExtension().lastPathComponent + "-removed.json")
    }

    // MARK: Hooks

    /// A song started: its melody range is kept when the Mac knows it, and its suggestion is worked out.
    func songChanged(_ song: Song?) {
        if let song, let melody = Self.melody(of: song), melodies[song.memoryKey] != Melody(melody, of: song) { keep(melody, for: song) }
        refresh()
    }

    /// The instruments of the song that plays were separated: an iPhone song's melody range comes from its vocals.
    func stemsReady(for song: Song) {
        guard Self.melody(of: song) == nil, melodies[song.memoryKey] == nil, let engine = model?.player.engine else { return }
        Task {
            guard let found = await engine.melodyRange(), found.high >= found.low else { return }
            keep(Range(low: found.low, high: found.high), for: song)
            refresh()
        }
    }

    /// Deletes a song from the list: the range is worked out again from the songs that are left.
    func remove(_ sample: Sample) {
        removed[sample.id] = sample.shift
        write(removed, to: removedURL)
        sampled.removeAll { $0.id == sample.id }
        range = Self.range(of: sampled.map(\.range))
        refresh()
    }

    /// Works out the range from the saved shifts again, and the suggestion for the song that plays. Called when a
    /// song starts, after a shift is saved and when a melody range arrives.
    func refresh() {
        guard let model else { return }
        let memories = model.player.memory.entries
        // A deleted song whose shift was changed since gives a new sample, and its old shift no longer keeps it out.
        let changed = removed.filter { key, shift in memories[key].map { $0.semitones != 0 && $0.semitones != shift } ?? false }
        if !changed.isEmpty {
            for key in changed.keys { removed[key] = nil }
            write(removed, to: removedURL)
        }
        var known = melodies
        var named = false
        for song in model.library.allSongs {
            if let melody = Self.melody(of: song) {
                let current = Melody(melody, of: song)
                known[song.memoryKey] = current
                // A Mac song's saved range keeps its title, artist and key for when the Mac is away.
                if let saved = melodies[song.memoryKey], saved != current {
                    melodies[song.memoryKey] = current
                    named = true
                }
            } else if let saved = melodies[song.memoryKey], saved != Melody(saved.range, of: song) {
                // A melody range saved before titles were kept, or before the song's tags were edited, gets the song's
                // title, artist and key.
                melodies[song.memoryKey] = Melody(saved.range, of: song)
                known[song.memoryKey] = melodies[song.memoryKey]
                named = true
            }
        }
        if named { write() }
        let sampled = Self.sampled(memories: memories, melodies: known, removed: removed)
        if self.sampled != sampled { self.sampled = sampled }
        range = Self.range(of: sampled.map(\.range))
        let suggestion: Int? = if let song = model.player.song, let range, let melody = known[song.memoryKey]?.range ?? Self.melody(of: song) {
            Self.suggestion(for: melody, in: range)
        } else {
            nil
        }
        if model.suggestedShift != suggestion { model.suggestedShift = suggestion }
    }

    /// A song's file changed with an edit of its tags, and its melody range follows it to its new key, with its deletion
    /// from the list.
    func rekey(from old: String, to new: String) {
        guard old != new else { return }
        if let melody = melodies.removeValue(forKey: old) {
            if melodies[new] == nil { melodies[new] = melody }
            write()
        }
        if let shift = removed.removeValue(forKey: old) {
            if removed[new] == nil { removed[new] = shift }
            write(removed, to: removedURL)
        }
    }

    private func keep(_ melody: Range, for song: Song) {
        melodies[song.memoryKey] = Melody(melody, of: song)
        write()
    }

    private func write() { write(melodies, to: url) }

    private func write(_ value: some Encodable, to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
        } catch {}
    }

    // MARK: Math

    static func melody(of song: Song) -> Range? {
        guard let low = song.melodyLow, let high = song.melodyHigh, high >= low else { return nil }
        return Range(low: low, high: high)
    }

    /// One sample for each song with a saved shift and a known melody range: the range moved by the shift. A song
    /// saved without a shift says nothing about the voice, since only its tempo or instruments were changed.
    static func samples(memories: [String: SongMemory], melodies: [String: Range]) -> [Range] {
        memories.sorted { $0.key < $1.key }.compactMap { key, memory in
            guard memory.semitones != 0, let melody = melodies[key] else { return nil }
            return Range(low: melody.low + Double(memory.semitones), high: melody.high + Double(memory.semitones))
        }
    }

    /// The samples with the songs that gave them, the last shift saved first, without the songs deleted from the list
    /// at the shift that is saved. A song whose title isn't known, from a Mac that is away since before titles were
    /// kept, is listed as "Unknown song".
    static func sampled(memories: [String: SongMemory], melodies: [String: Melody], removed: [String: Int] = [:]) -> [Sample] {
        memories.compactMap { key, memory -> Sample? in
            guard memory.semitones != 0, removed[key] != memory.semitones, let melody = melodies[key] else { return nil }
            let shift = Double(memory.semitones)
            return Sample(id: key, title: melody.title ?? "Unknown song", artist: melody.artist, key: melody.key.flatMap(MusicKey.init),
                          shift: memory.semitones, range: Range(low: melody.low + shift, high: melody.high + shift), saved: memory.saved)
        }
        .sorted { ($0.saved, $1.id) > ($1.saved, $0.id) }
    }

    /// The median of the lowest notes and of the highest notes, once there are enough samples.
    static func range(of samples: [Range]) -> Range? {
        guard samples.count >= samplesNeeded else { return nil }
        return Range(low: median(samples.map(\.low)), high: median(samples.map(\.high)))
    }

    /// The shift of the smallest size that puts the melody inside the range, among the shifts of the ring (−6 to +5).
    /// Notes are compared as the nearest semitone, the way they show. Nil when no shift fits: a melody wider than the
    /// range, or one that would need more than half an octave.
    static func suggestion(for melody: Range, in range: Range) -> Int? {
        let lowest = Int(range.low.rounded()) - Int(melody.low.rounded())
        let highest = Int(range.high.rounded()) - Int(melody.high.rounded())
        guard lowest <= highest else { return nil }
        let shift = min(max(0, lowest), highest)
        return (-6 ... 5).contains(shift) ? shift : nil
    }

    /// "A2 to E4".
    static func text(of range: Range) -> String { "\(noteName(range.low)) to \(noteName(range.high))" }

    /// "A2", "C#4": the note nearest to a MIDI pitch, with middle C as C4.
    static func noteName(_ pitch: Double) -> String {
        let midi = Int(pitch.rounded())
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        return names[((midi % 12) + 12) % 12] + String(Int((Double(midi) / 12).rounded(.down)) - 1)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}
