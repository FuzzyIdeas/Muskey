import Foundation

/// Hears a song that Muskey Player plays in its file, for the lyrics that are timed or written by ear. It reads ahead of
/// the place that plays, so the words are known before they are sung, at any tempo and without recording the Mac's sound.
///
/// The samples come out with the place in the song where they end, which `follow` moves after the player: a seek to a part
/// that this run hasn't read starts there. Main thread only.
final class SongFileTap: AudioTapping {
    let sampleRate: Double
    /// Seconds read ahead of the place that plays.
    static let lead = 30.0
    /// The most seconds that wait for the separation or the listener before the reading goes on.
    static let backlog = 12.0
    /// A jump of the song shorter than this is no seek.
    private static let nearby = 2.0

    /// The samples given so far end at this second of the song.
    var onPlace: (Double) -> Void = { _ in }
    /// The file couldn't be read on.
    var onFailed: (Error) -> Void = { _ in }
    /// Seconds given that nobody has heard yet.
    var waiting: () -> Double = { 0 }

    private let url: URL
    private var reader: SongFileReader
    private var onSamples: (([Float]) -> Void)?
    private var work: Task<Void, Never>?
    /// Where the song plays, and what this run has read of it.
    private var position: Double?
    private(set) var place: Double?
    private var from = 0.0
    private var ended = false
    private static let part: UInt32 = 16384

    /// `duration` is the length that the player reports. A file of another length isn't the song that plays.
    init(_ path: String, duration: Double?) throws {
        url = URL(fileURLWithPath: path)
        reader = try SongFileReader(url, part: Self.part)
        sampleRate = reader.rate
        if let duration, abs(reader.seconds - duration) > max(2, duration * 0.02) {
            throw SaveError(message: String(format: "the file is %.0f s long and the song %.0f s", reader.seconds, duration))
        }
    }

    func prepare() throws {}
    func start(onSamples: @escaping ([Float]) -> Void) throws { self.onSamples = onSamples }

    /// Starts reading, once whoever hears the samples is ready for them.
    func run() {
        guard work == nil, onSamples != nil else { return }
        work = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self {
                if await !self.step() { try? await Task.sleep(for: .milliseconds(100)) }
            }
        }
    }

    func stop() {
        work?.cancel()
        work = nil
        onSamples = nil
    }

    deinit { work?.cancel() }

    /// The song plays at `position`.
    func follow(_ position: Double) { self.position = position }

    /// Reads the next part, and says whether there was one to read.
    @MainActor private func step() async -> Bool {
        guard let position else { return false }
        if place.map({ position > $0 + Self.nearby && !ended || position < from - Self.nearby }) ?? true {
            // The reader can be moved only before its first read.
            guard let moved = try? SongFileReader(url, part: Self.part) else { return false }
            reader = moved
            from = max(0, position < Self.nearby ? 0 : position)
            reader.move(to: from)
            place = from
            ended = false
        }
        guard let place, !ended, place < position + Self.lead, waiting() < Self.backlog else { return false }
        let reader = reader
        let read = await Task.detached(priority: .utility) { Result { try reader.read() } }.value
        // A seek during the read starts over at the next step.
        guard !Task.isCancelled, onSamples != nil, reader === self.reader else { return false }
        switch read {
        case let .failure(error):
            ended = true
            onFailed(error)
        case .success(nil):
            ended = true
            // The last words are heard once silence follows them, and the separation gives the end of the song only after
            // more sound than one of its windows holds.
            for _ in 0 ..< 24 { onSamples?([Float](repeating: 0, count: Int(sampleRate / 2))) }
        case let .success(part?):
            let mono = zip(part[0], part[1]).map { ($0 + $1) * 0.5 }
            // The place is told soon after the start too, so the words of the first part have one.
            let first = min(mono.count, 512)
            give(mono[..<first])
            give(mono[first...])
        }
        return true
    }

    private func give(_ samples: ArraySlice<Float>) {
        guard !samples.isEmpty, let at = place else { return }
        onSamples?(Array(samples))
        let end = at + Double(samples.count) / sampleRate
        place = end
        onPlace(end)
    }
}
