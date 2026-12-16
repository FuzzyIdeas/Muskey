import Accelerate
import Darwin
import Foundation
import os
import Synchronization

/// The channels of the recording screen's audio. A clip, a lane and a saved recording have one channel or two (left and
/// right); the classifier, the key and tempo, the tuner, the bands and the waveforms always get one.
enum StudioChannels {
    /// Interleaved frames mixed to one channel, each channel at an equal share, so a sound that is the same in both
    /// channels keeps its level.
    static func mono(_ samples: UnsafePointer<Float>, frames: Int, channels: Int) -> [Float] {
        guard frames > 0 else { return [] }
        guard channels > 1 else { return Array(UnsafeBufferPointer(start: samples, count: frames)) }
        var out = [Float](repeating: 0, count: frames)
        for c in 0 ..< channels {
            vDSP_vadd(out, 1, samples + c, vDSP_Stride(channels), &out, 1, vDSP_Length(frames))
        }
        var scale = 1 / Float(channels)
        vDSP_vsmul(out, 1, &scale, &out, 1, vDSP_Length(frames))
        return out
    }

    static func mono(_ samples: UnsafeBufferPointer<Float>, channels: Int) -> [Float] {
        guard let base = samples.baseAddress else { return [] }
        return mono(base, frames: samples.count / max(1, channels), channels: channels)
    }

    /// Interleaved frames of `from` channels as `to` channels: mixed to one, or one channel in both, so a recording keeps
    /// the channel count that it started with when the input changes under it.
    static func fit(_ samples: UnsafeBufferPointer<Float>, from: Int, to: Int) -> [Float] {
        if from == to { return Array(samples) }
        let mixed = mono(samples, channels: from)
        guard to > 1 else { return mixed }
        var out = [Float](repeating: 0, count: mixed.count * to)
        for (i, sample) in mixed.enumerated() {
            for c in 0 ..< to { out[i * to + c] = sample }
        }
        return out
    }
}

/// A clip file mapped into memory, read by the render thread and by Save. The pages come from the file as they are
/// read, so long recordings don't take their size in memory.
final class ClipData: @unchecked Sendable {
    let frames: Int64
    /// 1, or 2 for a stereo file whose samples are interleaved.
    let channels: Int
    let samples: UnsafePointer<Float>?
    private let base: UnsafeMutableRawPointer?
    private let length: Int

    init?(url: URL, channels: Int = 1) {
        self.channels = max(1, channels)
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        // Whole frames only: a crash in the middle of a stereo frame would otherwise swap left and right after it.
        let frameBytes = 4 * self.channels
        length = Int(info.st_size) / frameBytes * frameBytes
        frames = Int64(length / frameBytes)
        guard length > 0, let mapped = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0), mapped != MAP_FAILED else {
            base = nil
            samples = nil
            return
        }
        base = mapped
        samples = UnsafePointer(mapped.assumingMemoryBound(to: Float.self))
    }

    deinit {
        if let base { munmap(base, length) }
    }
}

/// One stretch of a clip for the render thread, its samples already mapped.
struct RenderPiece: @unchecked Sendable {
    let start: Int64
    let frames: Int64
    /// The piece's first frame.
    let samples: UnsafePointer<Float>
    /// 2 for interleaved stereo samples.
    var channels = 1
}

struct RenderLane: Sendable {
    var volume: Float
    /// The lane is silent from this frame on: the lane that a recording replaces, while it records.
    var muteFrom: Int64 = .max
    var pieces: [RenderPiece]
}

/// What the transport plays. The main actor makes a new one for every change and the render thread takes it at its
/// next buffer.
final class StudioProgram: @unchecked Sendable {
    /// A new generation starts the transport again at `start`; nil keeps its position and only swaps the lanes, for a
    /// volume or a take that changes while it plays.
    let generation: Int?
    let running: Bool
    let start: Int64
    let loop: Range<Int64>?
    /// Playback stops here, at the end of the recording. Nil while recording, which goes on past the end.
    let stopAt: Int64?
    /// Only these frames play, sorted, and the frames between them are skipped: the parts of a track, or the kept
    /// parts. Playback stops at the end of the last one. Nil plays everything.
    let ranges: [Range<Int64>]?
    /// After the last of `ranges`, playback starts again at the first one instead of stopping.
    let repeats: Bool
    let lanes: [RenderLane]
    /// The mapped files of the pieces, kept alive while the render thread reads them.
    let clips: [ClipData]

    init(generation: Int?, running: Bool, start: Int64, loop: Range<Int64>?, stopAt: Int64?, ranges: [Range<Int64>]? = nil,
         repeats: Bool = false, lanes: [RenderLane], clips: [ClipData]) {
        self.generation = generation
        self.running = running
        self.start = start
        self.loop = loop
        self.stopAt = stopAt
        self.ranges = ranges
        self.repeats = repeats
        self.lanes = lanes
        self.clips = clips
    }
}

extension RenderLane {
    /// The lane with only the frames inside `ranges` (sorted), each piece cut at their edges, so the fades at the
    /// edges of every piece soften the cuts between the parts that play.
    func only(_ ranges: [Range<Int64>]) -> RenderLane {
        var lane = self
        lane.pieces = pieces.flatMap { piece -> [RenderPiece] in
            ranges.compactMap { range in
                let lower = max(range.lowerBound, piece.start), upper = min(range.upperBound, piece.start + piece.frames)
                guard upper > lower else { return nil }
                let skip = Int(lower - piece.start) * max(1, piece.channels)
                return RenderPiece(start: lower, frames: upper - lower, samples: piece.samples + skip, channels: piece.channels)
            }
        }
        return lane
    }
}

/// The recording's clock and its playback, run by the output's render thread. Every buffer leaves a mark with its host
/// time and the timeline frame that it plays, so the recorder can place each microphone sample at the frame that was
/// heard when it was played: the input and the output share the host clock, and the marks are a buffer apart, so the
/// mapping never drifts.
final class StudioTransport: @unchecked Sendable {
    struct Mark: Equatable {
        var host: UInt64
        var frame: Int64
        var generation: Int
        /// Passes over the loop since the generation started.
        var pass: Int
        var advancing: Bool
    }

    struct Position: Equatable {
        var frame: Int64 = 0
        /// The host time at which `frame` is output.
        var host: UInt64 = 0
        var advancing = false
        var generation = 0
        /// Playback reached `stopAt`.
        var ended = false
        var pass = 0
    }

    static let capacity = 4096
    /// Short fades at the edges of every piece, so a cut between clips doesn't click.
    static let fadeFrames = 64

    let rate: Double
    let ticksPerFrame: Double

    private let marks: UnsafeMutablePointer<Mark>
    private let written = Atomic<Int>(0)
    private let pending = OSAllocatedUnfairLock<StudioProgram?>(initialState: nil)
    private let published = OSAllocatedUnfairLock(initialState: Position())

    // State that only the render thread reads and writes.
    private var program: StudioProgram?
    private var frame: Int64 = 0
    private var generation = 0
    private var pass = 0
    private var advancing = false
    private var ended = false

    init(rate: Double) {
        self.rate = rate
        ticksPerFrame = Self.ticksPerSecond / rate
        marks = .allocate(capacity: Self.capacity)
        marks.initialize(repeating: Mark(host: 0, frame: 0, generation: 0, pass: 0, advancing: false), count: Self.capacity)
    }

    deinit {
        marks.deinitialize(count: Self.capacity)
        marks.deallocate()
    }

    static let ticksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1e9 * Double(info.denom) / Double(info.numer)
    }()

    static func ticks(_ seconds: Double) -> UInt64 { UInt64(max(0, seconds) * ticksPerSecond) }

    /// Called by the main actor. The render thread takes the program at its next buffer.
    func schedule(_ program: StudioProgram) {
        pending.withLock { $0 = program }
    }

    var position: Position { published.withLock { $0 } }

    // MARK: Render thread

    /// Fills `out` (when given) with the mix of the lanes for the next `count` frames, which are output at `host`: the
    /// left channel in `out` and the right one in `right`, or both mixed in `out` without `right`.
    func render(_ out: UnsafeMutablePointer<Float>?, right: UnsafeMutablePointer<Float>? = nil, count: Int, host: UInt64) {
        // The lock is only tried: when the main actor holds it, the new program waits for the next buffer.
        if let next = pending.withLockIfAvailable({ state -> StudioProgram? in
            defer { state = nil }
            return state
        }), let next {
            adopt(next)
        }
        if let out { out.initialize(repeating: 0, count: count) }
        let right = out == nil ? nil : right
        if let right { right.initialize(repeating: 0, count: count) }
        mark(host: host)
        var done = 0
        while advancing, done < count {
            if let ranges = program?.ranges {
                // The frames between the ranges are skipped, and the ranges end playback, or start it again from the
                // first one that isn't empty, so the loop always plays some frames.
                var found = ranges.first(where: { frame < $0.upperBound })
                if found == nil, program?.repeats == true, let first = ranges.first(where: { !$0.isEmpty }) {
                    frame = first.lowerBound
                    pass += 1
                    mark(host: host &+ UInt64(Double(done) * ticksPerFrame))
                    found = first
                }
                guard let next = found else {
                    advancing = false
                    ended = true
                    mark(host: host &+ UInt64(Double(done) * ticksPerFrame))
                    break
                }
                if frame < next.lowerBound {
                    frame = next.lowerBound
                    mark(host: host &+ UInt64(Double(done) * ticksPerFrame))
                }
                let chunk = min(count - done, Int(next.upperBound - frame))
                if let out, let program { Self.mix(program.lanes, from: frame, count: chunk, into: out + done, right: right.map { $0 + done }) }
                frame += Int64(chunk)
                done += chunk
                continue
            }
            if let loop = program?.loop, frame >= loop.upperBound {
                frame = loop.lowerBound
                pass += 1
                mark(host: host &+ UInt64(Double(done) * ticksPerFrame))
            }
            var chunk = count - done
            if let loop = program?.loop, frame < loop.upperBound { chunk = min(chunk, Int(loop.upperBound - frame)) }
            if program?.loop == nil, let stopAt = program?.stopAt {
                if frame >= stopAt {
                    advancing = false
                    ended = true
                    mark(host: host &+ UInt64(Double(done) * ticksPerFrame))
                    break
                }
                chunk = min(chunk, Int(stopAt - frame))
            }
            if let out, let program { Self.mix(program.lanes, from: frame, count: chunk, into: out + done, right: right.map { $0 + done }) }
            frame += Int64(chunk)
            done += chunk
        }
        let state = Position(frame: frame, host: host &+ UInt64(Double(count) * ticksPerFrame), advancing: advancing, generation: generation,
                             ended: ended, pass: pass)
        _ = published.withLockIfAvailable { $0 = state }
    }

    private func adopt(_ next: StudioProgram) {
        program = next
        guard let newGeneration = next.generation else { return }
        generation = newGeneration
        frame = next.start
        pass = 0
        advancing = next.running
        ended = false
    }

    private func mark(host: UInt64) {
        let index = written.load(ordering: .relaxed)
        marks[index % Self.capacity] = Mark(host: host, frame: frame, generation: generation, pass: pass, advancing: advancing)
        written.store(index + 1, ordering: .releasing)
    }

    // MARK: Reading the marks

    /// The mark in effect at `host` and the host time of the one after it, if any.
    func segment(at host: UInt64) -> (mark: Mark, next: UInt64?)? {
        let count = written.load(ordering: .acquiring)
        guard count > 0 else { return nil }
        var next: UInt64?
        // Old marks may be overwritten while they are read, so the search stays well inside the ring.
        var i = count - 1
        let oldest = max(0, count - Self.capacity + 64)
        while i >= oldest {
            let mark = marks[i % Self.capacity]
            if mark.host <= host { return (mark, next) }
            next = mark.host
            i -= 1
        }
        return nil
    }

    // MARK: Mixing

    /// Adds the lanes' frames `from..<from+count` into `out`, as heard: each piece at its lane's volume, with short
    /// fades at its edges. With `right`, the left channel goes into `out` and the right one into `right`, and a mono
    /// piece plays in the middle, at its full level in both. Without it, a stereo piece's channels are mixed into `out`.
    static func mix(_ lanes: [RenderLane], from: Int64, count: Int, into out: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>? = nil) {
        let upper = from + Int64(count)
        for lane in lanes where lane.volume > 0 {
            let laneUpper = min(upper, lane.muteFrom)
            guard laneUpper > from else { continue }
            for piece in lane.pieces where piece.start < laneUpper && piece.start + piece.frames > from {
                let lower = max(from, piece.start), end = min(laneUpper, piece.start + piece.frames)
                let offset = Int(lower - from)
                if piece.channels < 2 {
                    add(piece, channel: 0, frames: lower ..< end, volume: lane.volume, into: out + offset)
                    if let right { add(piece, channel: 0, frames: lower ..< end, volume: lane.volume, into: right + offset) }
                } else if let right {
                    add(piece, channel: 0, frames: lower ..< end, volume: lane.volume, into: out + offset)
                    add(piece, channel: 1, frames: lower ..< end, volume: lane.volume, into: right + offset)
                } else {
                    add(piece, channel: 0, frames: lower ..< end, volume: lane.volume / 2, into: out + offset)
                    add(piece, channel: 1, frames: lower ..< end, volume: lane.volume / 2, into: out + offset)
                }
            }
        }
    }

    /// Adds one channel of a piece into `out`.
    private static func add(_ piece: RenderPiece, channel: Int, frames: Range<Int64>, volume: Float, into out: UnsafeMutablePointer<Float>) {
        let fade = Int64(min(fadeFrames, Int(piece.frames / 2)))
        let stride = max(1, piece.channels)
        let samples = piece.samples + min(channel, stride - 1)
        var i = frames.lowerBound - piece.start
        let last = frames.upperBound - piece.start
        var o = 0
        // The fade in, then the middle at full volume, then the fade out.
        while i < last, i < fade {
            out[o] += samples[Int(i) * stride] * volume * Float(i + 1) / Float(fade + 1)
            i += 1
            o += 1
        }
        let middleEnd = min(last, piece.frames - fade)
        if middleEnd > i {
            var v = volume
            vDSP_vsma(samples + Int(i) * stride, vDSP_Stride(stride), &v, out + o, 1, out + o, 1, vDSP_Length(middleEnd - i))
            o += Int(middleEnd - i)
            i = middleEnd
        }
        while i < last {
            out[o] += samples[Int(i) * stride] * volume * Float(piece.frames - i) / Float(fade + 1)
            i += 1
            o += 1
        }
    }
}
