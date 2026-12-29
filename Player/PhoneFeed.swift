import Accelerate
import AudioToolbox
import AVFoundation
import Synchronization

/// The sound that a song's tap gave to AVPlayer and that isn't heard yet: about a third of a second of it, in blocks with
/// their places in the song. The audio thread adds blocks and the feed's queue takes them, without locks.
final class HeardBlocks: @unchecked Sendable {
    struct Block {
        /// Where the block starts in the song, in seconds. Not a number for the first block of a song.
        var start = Double.nan
        /// The seconds of the song that a sample is long, and the samples in a second.
        var step = 0.0
        var rate = 44100.0
        var frames = 0
        var move: UInt64 = 0
        /// The block comes from before AVPlayer's rate change, so at another tempo it is as long as the original song.
        var early = false
        /// Every sample is 0.
        var silent = false
    }

    private static let slots = 64
    /// Plain memory, since two threads use it and an array could be copied under one of them.
    private let blocks: UnsafeMutablePointer<Block> = {
        let blocks = UnsafeMutablePointer<Block>.allocate(capacity: slots)
        blocks.initialize(repeating: Block(), count: slots)
        return blocks
    }()
    private var memory: UnsafeMutablePointer<Float>?
    private var room = 0
    /// Memory that a song with larger blocks replaced, which the feed may still read.
    private var retired: [UnsafeMutablePointer<Float>] = []
    private let written = Atomic<UInt64>(0), taken = Atomic<UInt64>(0)

    /// A phone listens. Without one, the taps leave the sound alone.
    static let wanted = Atomic<Bool>(false)
    /// The rate that the songs play at, as the bits of a Double, and the number of moves of the song so far.
    static let speed = Atomic<UInt64>(Double(1).bitPattern)
    static let moves = Atomic<UInt64>(0)

    deinit {
        ([memory] + retired).forEach { $0?.deallocate() }
        blocks.deallocate()
    }

    /// Before the first block, off the audio thread.
    func prepare(maxFrames: Int) {
        guard maxFrames > room else { return }
        if let memory { retired.append(memory) }
        room = max(maxFrames, 8192)
        memory = .allocate(capacity: room * 2 * Self.slots)
        taken.store(written.load(ordering: .relaxed), ordering: .releasing)
    }

    /// The audio thread. Nobody takes the blocks when all of them are full, and the new one is dropped.
    func add(_ buffers: UnsafeMutablePointer<AudioBufferList>, frames: Int, start: Double, rate: Double, early: Bool) {
        let at = written.load(ordering: .relaxed)
        guard let memory, frames > 0, frames <= room, at - taken.load(ordering: .acquiring) < UInt64(Self.slots) else { return }
        let list = UnsafeMutableAudioBufferListPointer(buffers)
        guard let left = list.first?.mData?.assumingMemoryBound(to: Float.self), list[0].mNumberChannels == 1 else { return }
        let right = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) ?? left : left
        let slot = Int(at % UInt64(Self.slots)), place = memory + slot * room * 2
        place.update(from: left, count: frames)
        (place + room).update(from: right, count: frames)
        var peak: Float = 0, other: Float = 0
        vDSP_maxmgv(left, 1, &peak, vDSP_Length(frames))
        vDSP_maxmgv(right, 1, &other, vDSP_Length(frames))
        let speed = early ? 1 : Double(bitPattern: Self.speed.load(ordering: .relaxed))
        blocks[slot] = Block(start: start, step: speed / rate, rate: rate, frames: frames, move: Self.moves.load(ordering: .relaxed), early: early,
                             silent: max(peak, other) == 0)
        written.store(at + 1, ordering: .releasing)
    }

    /// The oldest block and its two channels, for the feed's queue.
    var first: (block: Block, left: UnsafePointer<Float>, right: UnsafePointer<Float>)? {
        let at = taken.load(ordering: .relaxed)
        guard let memory, written.load(ordering: .acquiring) > at else { return nil }
        let slot = Int(at % UInt64(Self.slots)), place = memory + slot * room * 2
        return (blocks[slot], UnsafePointer(place), UnsafePointer(place + room))
    }

    /// Where the block after the oldest one starts, once it is there.
    var second: Double? {
        let at = taken.load(ordering: .relaxed)
        return written.load(ordering: .acquiring) > at + 1 ? blocks[Int((at + 1) % UInt64(Self.slots))].start : nil
    }

    /// How many blocks wait before the first one that starts near a place, when there is one.
    func ahead(of place: Double) -> Int? {
        let at = taken.load(ordering: .relaxed), end = written.load(ordering: .acquiring)
        return (at ..< end).first { abs(blocks[Int($0 % UInt64(Self.slots))].start - place) < 0.5 }.map { Int($0 - at) }
    }

    func drop() { taken.wrappingAdd(1, ordering: .releasing) }
}

/// Sends the song to a phone that listens in place of the Mac, for a Mac where Muskey can't record the player's sound.
///
/// The tap of the song runs about a third of a second ahead of what is heard. So every 20 ms the feed takes the samples
/// that reached the place that plays, at the player's volume, and writes them into a pipe that Muskey reads, as 16-bit
/// stereo at the rate that Muskey asked for. A pause, a seek and a fade reach the phone as they would reach the speakers.
final class PhoneFeed: @unchecked Sendable {
    /// What the player does at a moment.
    struct Moment {
        var blocks: HeardBlocks?
        var position: Double
        var volume: Float
        var speed: Double
    }

    private let queue = DispatchQueue(label: "phone feed", qos: .userInteractive)
    private let pipe: Int32
    private let rate: Double
    // Used on the queue only, from here on.
    private var blocks: HeardBlocks?
    /// Samples of the first block that were sent, and where the block after the last one starts.
    private var sent = 0
    private var next = Double.nan
    /// Where the last seek went, until the sound of that place came.
    private var target: Double?
    /// Since when no block of sound belonged to the place that plays.
    private var lostAt: Date?
    private var volume: Float = 0
    /// The next samples are the first ones of a place.
    private var begins = true
    private var stretch: Stretch?
    private var resample: Resample?
    private var waiting = Data()

    /// Nil when nobody reads the pipe.
    init?(pipe path: String, rate: Double) {
        let pipe = Darwin.open(path, O_WRONLY | O_NONBLOCK)
        guard pipe >= 0, (8000 ... 192_000).contains(rate) else { return nil }
        // A pipe that Muskey closed fails the write instead of ending the player.
        _ = fcntl(pipe, F_SETNOSIGPIPE, 1)
        self.pipe = pipe
        self.rate = rate
    }

    deinit { close(pipe) }

    func tick(_ now: Moment) { queue.async { [self] in send(now) } }

    /// The song moves to `seconds`, or another one opens there: the sound that waits isn't heard any more.
    func move(to seconds: Double) {
        HeardBlocks.moves.wrappingAdd(1, ordering: .relaxed)
        queue.async { [self] in
            fadeOut()
            target = seconds
            restart()
        }
    }

    /// The samples of the fades around a cut, which keep a click away.
    private static let fade = 256

    /// The next few samples of the place that the song leaves.
    private func fadeOut() {
        guard sent > 0, let (block, left, right) = blocks?.first, block.frames - sent >= Self.fade else { return }
        var samples = [left, right].map { Array(UnsafeBufferPointer(start: $0 + sent, count: Self.fade)) }
        for c in 0 ..< 2 { for i in 0 ..< Self.fade { samples[c][i] *= volume * (1 - Float(i + 1) / Float(Self.fade)) } }
        write(samples, block, speed: 1)
    }

    private func restart() {
        sent = 0
        next = .nan
        lostAt = nil
        stretch = nil
        begins = true
    }

    private func send(_ now: Moment) {
        if now.blocks !== blocks {
            // The next song plays: the last samples of the one before it are heard first.
            if let blocks { take(from: blocks, upTo: .infinity, now) }
            blocks = now.blocks
            restart()
        }
        if let blocks { take(from: blocks, upTo: now.position, now) }
        volume = now.volume
    }

    /// Sends the samples of the song up to a place in it.
    private func take(from blocks: HeardBlocks, upTo position: Double, _ now: Moment) {
        let move = HeardBlocks.moves.load(ordering: .relaxed)
        var parts: [(left: [Float], right: [Float], block: HeardBlocks.Block)] = []
        while let (block, left, right) = blocks.first {
            if !block.start.isFinite, !next.isFinite, sent == 0 {
                // A new tap begins with a moment of silence that has no place in the song.
                if block.silent {
                    blocks.drop()
                    continue
                }
                // Any other sound without a place begins where the song is, and keeps that place while it plays.
                next = target ?? now.position
            }
            let start = block.start.isFinite ? block.start : next
            let end = start + Double(block.frames) * block.step
            if sent == 0 {
                // The song plays on, or this is the place that it moved to. Anything else is sound from before the move.
                let joins = next.isFinite ? abs(start - next) < 0.3 : target == nil
                let lands = target.map { abs(start - $0) < 0.15 } ?? false
                guard block.move == move, joins || lands else {
                    blocks.drop()
                    if block.move == move { lose() }
                    continue
                }
                // While the song is paused, and for a moment after a seek, the tap runs on with silence that has no place
                // in the song: the block after it starts at the same place.
                if block.silent, position.isFinite {
                    guard let second = blocks.second ?? (end < position ? start : nil) else { break }
                    if second < start + (end - start) / 2 {
                        blocks.drop()
                        continue
                    }
                }
            }
            if position.isFinite, abs(position - start) > 1.5 {
                // The phone joined during a seek, and the first sound was still from the place before it.
                if let old = blocks.ahead(of: position), old > 0 {
                    for _ in 0 ..< old { blocks.drop() }
                    target = nil
                    restart()
                    continue
                }
                // The player takes a moment to reach the place of a seek.
                lose()
                break
            }
            lostAt = nil
            let due = position.isFinite ? min(block.frames, Int(((position - start) / block.step).rounded(.up))) : block.frames
            guard due > sent else { break }
            // The place of the last seek came. It would keep the start of the next song away, which has no place of its own yet.
            target = nil
            parts.append((Array(UnsafeBufferPointer(start: left + sent, count: due - sent)), Array(UnsafeBufferPointer(start: right + sent, count: due - sent)), block))
            sent = due
            guard due == block.frames else { break }
            blocks.drop()
            sent = 0
            next = end
        }
        let count = parts.reduce(0) { $0 + $1.left.count }
        guard count > 0 else { return }
        // The volume moves from the last moment's to this one's.
        var at = 0
        for part in parts {
            var left = part.left, right = part.right, from = volume + (now.volume - volume) * Float(at) / Float(count), slope = (now.volume - volume) / Float(count)
            var fromRight = from
            vDSP_vrampmul(left, 1, &from, &slope, &left, 1, vDSP_Length(left.count))
            vDSP_vrampmul(right, 1, &fromRight, &slope, &right, 1, vDSP_Length(right.count))
            at += left.count
            if begins {
                begins = false
                for i in 0 ..< min(Self.fade, left.count) {
                    left[i] *= Float(i) / Float(Self.fade)
                    right[i] *= Float(i) / Float(Self.fade)
                }
            }
            write([left, right], part.block, speed: now.speed)
        }
        volume = now.volume
    }

    /// Sound and place don't belong together. When that lasts for a second, the feed goes on with whatever comes.
    private func lose() {
        let since = lostAt ?? Date()
        lostAt = since
        guard Date().timeIntervalSince(since) > 1 else { return }
        while blocks?.first != nil { blocks?.drop() }
        target = nil
        restart()
    }

    /// Samples of the song, at its rate, in the tempo that the song is heard at, then at the phone's rate.
    private func write(_ samples: [[Float]], _ block: HeardBlocks.Block, speed: Double) {
        var samples = samples
        if block.early, abs(speed - 1) > 0.001 {
            if stretch?.rate != block.rate { stretch = Stretch(rate: block.rate) }
            samples = stretch?.process(samples, speed: speed) ?? samples
        } else {
            stretch = nil
        }
        if block.rate != rate {
            if resample?.from != block.rate { resample = Resample(from: block.rate, to: rate) }
            samples = resample!.process(samples)
        }
        let count = samples[0].count
        guard count > 0 else { return }
        var frames = [Int16](repeating: 0, count: count * 2)
        for c in 0 ..< 2 {
            var low: Float = -1, high: Float = 1, scale: Float = 32767
            var channel = samples[c]
            vDSP_vclip(channel, 1, &low, &high, &channel, 1, vDSP_Length(count))
            vDSP_vsmul(channel, 1, &scale, &channel, 1, vDSP_Length(count))
            frames.withUnsafeMutableBufferPointer { vDSP_vfixr16(channel, 1, $0.baseAddress! + c, 2, vDSP_Length(count)) }
        }
        // A reader that stopped for a second loses what comes after it, a whole write at a time.
        if waiting.count < Int(rate) * 4 { frames.withUnsafeBytes { waiting.append(contentsOf: $0) } }
        while !waiting.isEmpty {
            let done = waiting.withUnsafeBytes { Darwin.write(pipe, $0.baseAddress, min($0.count, 32768)) }
            guard done > 0 else { break }
            waiting.removeFirst(done)
        }
    }

    /// Changes the tempo of sound from before AVPlayer's rate change, with the unit that AVPlayer changes it with.
    private final class Stretch {
        let rate: Double
        private var unit: AudioUnit?
        private var input: [[Float]] = [[], []]
        private var time = 0.0
        private static let slice = 512
        /// The unit reads ahead by up to this many samples.
        private static let reserve = 8192

        init?(rate: Double) {
            self.rate = rate
            var description = AudioComponentDescription(componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_NewTimePitch,
                                                        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
            guard let component = AudioComponentFindNext(nil, &description), AudioComponentInstanceNew(component, &unit) == noErr, let unit,
                  let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return nil }
            var stream = format.streamDescription.pointee, frames = UInt32(Self.slice)
            let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var callback = AURenderCallbackStruct(inputProc: { refCon, _, _, _, frames, buffers in
                guard let buffers else { return kAudio_ParamError }
                Unmanaged<Stretch>.fromOpaque(refCon).takeUnretainedValue().give(Int(frames), buffers)
                return noErr
            }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            let steps = [
                AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &stream, size),
                AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &stream, size),
                AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames, UInt32(MemoryLayout<UInt32>.size)),
                AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)),
                AudioUnitInitialize(unit),
            ]
            guard steps.allSatisfy({ $0 == noErr }) else { return nil }
        }

        deinit {
            guard let unit else { return }
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }

        private func give(_ frames: Int, _ buffers: UnsafeMutablePointer<AudioBufferList>) {
            let count = min(frames, input[0].count)
            for (c, buffer) in UnsafeMutableAudioBufferListPointer(buffers).enumerated() {
                guard let out = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                input[min(c, 1)].withUnsafeBufferPointer { out.update(from: $0.baseAddress!, count: count) }
                if frames > count { (out + count).update(repeating: 0, count: frames - count) }
            }
            for c in 0 ..< 2 { input[c].removeFirst(count) }
        }

        func process(_ samples: [[Float]], speed: Double) -> [[Float]] {
            guard let unit else { return samples }
            for c in 0 ..< 2 { input[c] += samples[c] }
            AudioUnitSetParameter(unit, kNewTimePitchParam_Rate, kAudioUnitScope_Global, 0, Float(speed), 0)
            var out: [[Float]] = [[], []]
            let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, frameCapacity: AVAudioFrameCount(Self.slice))!
            while input[0].count >= Self.reserve {
                buffer.frameLength = AVAudioFrameCount(Self.slice)
                var flags = AudioUnitRenderActionFlags(), stamp = AudioTimeStamp()
                stamp.mFlags = .sampleTimeValid
                stamp.mSampleTime = time
                guard AudioUnitRender(unit, &flags, &stamp, 0, UInt32(Self.slice), buffer.mutableAudioBufferList) == noErr else { break }
                time += Double(Self.slice)
                for c in 0 ..< 2 { out[c] += UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Self.slice) }
            }
            return out
        }
    }

    /// Changes the sample rate of a stream that comes in pieces.
    private final class Resample {
        let from: Double
        private let reader: SincReader
        private var input: [[Float]] = [[], []]
        /// The number of the first sample of `input`, and the place that the next output is read at.
        private var origin = 0
        private var position = 0.0

        init(from: Double, to: Double) {
            self.from = from
            reader = SincReader(step: from / to)
        }

        func process(_ samples: [[Float]]) -> [[Float]] {
            for c in 0 ..< 2 { input[c] += samples[c] }
            let last = Double(origin + input[0].count - reader.half - 1)
            let count = max(0, Int(((last - position) / reader.step).rounded(.down)))
            guard count > 0 else { return [[], []] }
            var left = [Float](repeating: 0, count: count), right = left
            input[0].withUnsafeBufferPointer { l in
                input[1].withUnsafeBufferPointer { r in
                    left.withUnsafeMutableBufferPointer { a in
                        right.withUnsafeMutableBufferPointer { b in
                            reader.read([l.baseAddress!, r.baseAddress!], origin: origin, length: l.count, from: position, count: count,
                                        into: [a.baseAddress!, b.baseAddress!])
                        }
                    }
                }
            }
            position += Double(count) * reader.step
            let used = max(0, min(input[0].count, Int(position) - reader.half - origin))
            for c in 0 ..< 2 { input[c].removeFirst(used) }
            origin += used
            return [left, right]
        }
    }
}
