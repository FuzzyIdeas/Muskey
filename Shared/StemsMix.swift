import Accelerate
import Foundation

/// The stems that Muskey Player plays in place of its song, on a Mac where Muskey can't record the system's audio and so
/// can't play them itself: the file that keeps the stems of the whole song, and how loud each one plays. Muskey sends it
/// again at every change (`stems` in Player/main.swift).
struct StemsRequest: Codable, Equatable {
    /// The song, by the path that Muskey Player opened it with. The stems of another song never play over it.
    var path: String
    /// The stems: 16-bit samples, the left and the right channel of each stem one after the other.
    var file: String
    /// The bytes of the file before the first sample.
    var offset: Int
    /// The samples in each channel.
    var frames: Int
    var rate: Double
    /// What a sample of 1 is worth.
    var scale: Float
    /// How loud each stem plays, in the order of the file: 0 for a muted one.
    var gains: [Float]
    /// The seconds that a stem takes to fade out or in.
    var fade: Double
    /// The parts of the song that are separated so far, each as its first frame and the one after its last. The song
    /// plays as it is outside of them.
    var ready: [[Int]]
}

/// A file of stems, mapped into memory.
final class StemsFile: @unchecked Sendable {
    let path: String
    let frames: Int
    let stems: Int
    let scale: Float
    private let base: UnsafeMutableRawPointer
    private let length: Int
    private let offset: Int

    /// Nil for a file that can't be read, or that is shorter than the request says.
    init?(_ request: StemsRequest) {
        let count = request.gains.count
        guard count > 0, request.frames > 0, request.offset >= 0 else { return nil }
        let descriptor = Darwin.open(request.file, O_RDONLY)
        guard descriptor >= 0 else { return nil }
        defer { Darwin.close(descriptor) }
        var info = stat()
        let needed = request.offset + count * 2 * request.frames * 2
        guard fstat(descriptor, &info) == 0, Int(info.st_size) >= needed,
              let mapped = mmap(nil, needed, PROT_READ, MAP_SHARED, descriptor, 0), mapped != MAP_FAILED else { return nil }
        base = mapped
        length = needed
        offset = request.offset
        path = request.file
        frames = request.frames
        stems = count
        scale = request.scale
    }

    deinit { munmap(base, length) }

    func plane(_ stem: Int, _ channel: Int) -> UnsafePointer<Int16> {
        UnsafePointer((base + offset).assumingMemoryBound(to: Int16.self) + (stem * 2 + channel) * frames)
    }

    /// Asks macOS to read a part of every stem from the disk ahead of its use.
    func willNeed(from: Int, count: Int) {
        let from = max(0, min(from, frames)), count = min(count, frames - from), page = Int(getpagesize())
        guard count > 0 else { return }
        for plane in 0 ..< stems * 2 {
            let start = (offset + (plane * frames + from) * 2) / page * page
            posix_madvise(base + start, min(length - start, count * 2 + page), POSIX_MADV_WILLNEED)
        }
    }
}

/// Plays the stems of a song in place of the song, each at its volume, inside the tap of Muskey Player.
///
/// The stems add up to the song, and the tap knows the exact sample that each buffer starts with, so the change from the
/// song to its stems and back is a short crossfade of the same sound. With every stem at full volume, the song itself plays.
/// The tap runs about a third of a second ahead of what is heard, on a thread of the player and not of the sound device,
/// so a page of the file that has to come from the disk doesn't leave a gap.
final class StemsMixer: @unchecked Sendable {
    private let lock = NSLock()
    private var wanted: (file: StemsFile, request: StemsRequest)?

    // Used by the audio thread only, from here on.
    private var file: StemsFile?
    private var gains: [Float] = []
    /// How much of the sound is the stems: 0 is the song as it is.
    private var blend: Float = 0
    private var fade = 0.02
    private var ready: [[Int]] = []
    /// The place in the stems, in samples, where the next buffer starts if the song plays on.
    private var expected: Double?
    private var advised = 0
    private var rate = 44100.0
    private var maxFrames = 0
    private var reader: SincReader?
    /// Two channels of a buffer's stems at the rate of the file, one plane of them, two channels at the rate of the song,
    /// and the volume that each sample of a peak needs.
    private let mixed = Samples(channels: 2), plain = Samples(channels: 1), resampled = Samples(channels: 2), needed = Samples(channels: 1)
    private var limit: Float = 1

    /// Memory for samples, which a buffer that needs more makes larger.
    private final class Samples {
        private(set) var capacity = 0
        private let channels: Int
        private var memory: UnsafeMutablePointer<Float>?

        init(channels: Int) { self.channels = channels }
        deinit { memory?.deallocate() }

        func reserve(_ count: Int) {
            guard count > capacity else { return }
            memory?.deallocate()
            memory = .allocate(capacity: count * channels)
            memory?.initialize(repeating: 0, count: count * channels)
            capacity = count
        }

        subscript(channel: Int) -> UnsafeMutablePointer<Float> { memory! + channel * capacity }
    }

    /// The peaks of a mix of louder stems are held under this.
    static let ceiling: Float = 0.97

    /// `file` holds the stems of `request`. Nil plays the song as it is.
    func play(_ request: StemsRequest?, from file: StemsFile?) {
        lock.withLock { wanted = request.flatMap { request in file.map { ($0, request) } } }
    }

    /// For a song whose samples come at `rate`, in buffers of `maxFrames` at most.
    func prepare(rate: Double, maxFrames: Int) {
        self.rate = rate
        self.maxFrames = maxFrames
        expected = nil
        blend = 0
        limit = 1
        reader = nil
        for samples in [mixed, plain, resampled, needed] { samples.reserve(max(1, maxFrames)) }
    }

    /// Changes `count` samples of the song, one pointer for each channel, that start `seconds` into it. Without a place, the
    /// song stays as it is.
    func process(_ channels: [UnsafeMutablePointer<Float>], count: Int, at seconds: Double?) {
        // The main thread holds the lock for a moment at a change, and the change waits for the next buffer then.
        if lock.try() {
            let wanted = wanted
            lock.unlock()
            take(wanted)
        }
        guard let file, let seconds, count > 0, count <= maxFrames, !channels.isEmpty else {
            expected = nil
            blend = 0
            return
        }
        let step = request.rate / rate
        // The song plays on, or it moved: a seek or a loop. A new place starts with the stems right away.
        let place = seconds * request.rate
        let moved = expected.map { abs($0 - place) > 2 } ?? false
        let position = moved ? place : expected ?? place
        expected = position + Double(count) * step

        let targets = request.gains
        let stemsPlay = targets.contains { $0 != 1 } || gains.contains { $0 != 1 }
        // Two buffers more than this one are there, so the song is back before the stems run out.
        let ahead = Int(Double(count + 2 * maxFrames) * step) + 64
        let first = Int(position)
        let here = ready.contains { $0.count == 2 && $0[0] <= max(0, first - 64) && ($0[1] >= first + ahead || $0[1] >= file.frames) }
        let target: Float = stemsPlay && here ? 1 : 0
        if moved {
            blend = target
            gains = targets
        }
        guard blend > 0 || target > 0 else {
            gains = targets
            limit = 1
            return
        }
        if first < advised - Int(request.rate * 4) || first > advised - Int(request.rate) {
            file.willNeed(from: first, count: Int(request.rate * 4))
            advised = first + Int(request.rate * 4)
        }
        mix(from: position, step: step, count: count, file: file, targets: targets)
        // The crossfade, a sample at a time, from the volume of the last buffer on.
        let slope = Float(1 / (Self.crossfade * rate)) * (target > blend ? 1 : -1)
        let gliding = blend == target ? 0 : min(count, Int((abs(target - blend) / abs(slope)).rounded(.up)))
        for (c, channel) in channels.enumerated() {
            let stem = resampled[min(c, 1)], other = resampled[1]
            for i in 0 ..< count {
                let part = i < gliding ? max(0, min(1, blend + slope * Float(i + 1))) : target
                // A mono song takes both sides, and the channels of a surround track after the first two fall silent.
                let value = c > 1 ? 0 : channels.count == 1 ? (stem[i] + other[i]) / 2 : stem[i]
                channel[i] = channel[i] * (1 - part) + value * part
            }
        }
        blend = gliding < count ? target : max(0, min(1, blend + slope * Float(count)))
        hold(channels, count: count)
    }

    /// The seconds from the song to its stems.
    static let crossfade = 0.02

    private var request = StemsRequest(path: "", file: "", offset: 0, frames: 0, rate: 44100, scale: 0, gains: [], fade: 0.02, ready: [])

    private func take(_ wanted: (file: StemsFile, request: StemsRequest)?) {
        guard let wanted else {
            // The stems fade back into the song before they go.
            if file != nil {
                request.gains = [Float](repeating: 1, count: request.gains.count)
                request.fade = Self.crossfade
                if blend == 0 { file = nil }
            }
            return
        }
        if file !== wanted.file {
            // The same stems in another file, as when the whole song is separated, go on where they are.
            if gains.count != wanted.file.stems { gains = [Float](repeating: 1, count: wanted.file.stems) }
            file = wanted.file
            advised = 0
        }
        if request != wanted.request {
            request = wanted.request
            ready = request.ready
        }
    }

    /// Fills `resampled` with the stems at their volumes, from sample `position` of the file on.
    private func mix(from position: Double, step: Double, count: Int, file: StemsFile, targets: [Float]) {
        let direct = abs(step - 1) < 1e-9
        if !direct, reader?.step != step { reader = SincReader(step: step) }
        let span = direct ? (first: Int(position.rounded()), length: count) : reader!.span(from: position, count: count)
        mixed.reserve(span.length)
        plain.reserve(span.length)
        for c in 0 ..< 2 { mixed[c].update(repeating: 0, count: span.length) }
        let plane = plain[0]
        let lower = max(0, span.first), upper = min(file.frames, span.first + span.length)
        let slope = Float(1 / (max(request.fade, 0.001) * request.rate))
        // Where this buffer starts and ends in the span, which reaches a little past both sides of it.
        let start = Int(position.rounded()) - span.first, moves = Int((Double(count) * step).rounded())
        for stem in 0 ..< file.stems {
            let from = gains[stem], to = stem < targets.count ? targets[stem] : 1
            /// The volume of a sample of the span, on its way there.
            func gain(_ sample: Int) -> Float {
                let way = slope * Float(max(0, sample - start))
                return to > from ? min(to, from + way) : max(to, from - way)
            }
            gains[stem] = gain(start + moves)
            guard upper > lower, from != 0 || to != 0 else { continue }
            let n = upper - lower, skip = lower - span.first
            for c in 0 ..< 2 {
                let out = mixed[c] + skip
                vDSP_vflt16(file.plane(stem, c) + lower, 1, plane, 1, vDSP_Length(n))
                if from == to {
                    var volume = to
                    vDSP_vsma(plane, 1, &volume, out, 1, out, 1, vDSP_Length(n))
                } else {
                    for i in 0 ..< n { out[i] += plane[i] * gain(skip + i) }
                }
            }
        }
        var scale = file.scale
        for c in 0 ..< 2 { vDSP_vsmul(mixed[c], 1, &scale, mixed[c], 1, vDSP_Length(span.length)) }
        if direct {
            for c in 0 ..< 2 { resampled[c].update(from: mixed[c], count: count) }
        } else {
            reader?.read([UnsafePointer(mixed[0]), UnsafePointer(mixed[1])], origin: span.first, length: span.length, from: position, count: count,
                         into: [resampled[0], resampled[1]])
        }
    }

    /// Holds the peaks of louder stems under full scale: the volume falls over 2 ms before a peak and comes back over 150 ms.
    private func hold(_ channels: [UnsafeMutablePointer<Float>], count: Int) {
        var peak: Float = 0
        for channel in channels {
            var most: Float = 0
            vDSP_maxmgv(channel, 1, &most, vDSP_Length(count))
            peak = max(peak, most)
        }
        guard peak > Self.ceiling || limit < 1 else { return }
        let attack = Float(1 / (0.002 * rate)), release = Float(1 - exp(-1 / (0.15 * rate)))
        let needed = needed[0]
        var next: Float = 1
        for i in stride(from: count - 1, through: 0, by: -1) {
            var most: Float = 0
            for channel in channels { most = max(most, abs(channel[i])) }
            next = min(most > Self.ceiling ? Self.ceiling / most : 1, next + attack)
            needed[i] = next
        }
        for i in 0 ..< count {
            limit = min(needed[i], limit + (1 - limit) * release)
            for channel in channels { channel[i] *= limit }
        }
        if limit > 0.9999 { limit = 1 }
    }
}
