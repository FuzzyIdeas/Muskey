import Accelerate
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Stems")

/// The place of the song that is heard, for the threads that separate and prefetch the stems.
final class Playhead: @unchecked Sendable {
    private let lock = NSLock()
    private var _frame = 0
    private var _awaiting = false
    private var _awaited = 0
    private var _speed = 1.0

    var frame: Int { lock.withLock { _frame } }
    /// The output waits for the stems of the moment heard when they were asked for, to step back to it.
    var awaiting: Bool { lock.withLock { _awaiting } }
    /// The song frame of that moment.
    var awaited: Int { lock.withLock { _awaited } }
    var speed: Double { lock.withLock { _speed } }

    func set(_ frame: Int, awaiting: Bool, awaited: Int = 0, speed: Double) {
        lock.withLock {
            _frame = frame
            _awaiting = awaiting
            _awaited = awaited
            _speed = speed
        }
    }
}

/// The stems of the song that plays: a file of them, the core's map of which blocks are there, and, while the iPhone
/// separates them, the thread that does it. The separation starts at the moment heard and goes on to the end of the
/// song, then from the start; when the song moves to a place without stems, it starts again there, and its runs meet
/// with a crossfade where one reaches stems that another wrote.
final class StemsController: @unchecked Sendable {
    let file: StemsCacheFile
    let pointer: OpaquePointer
    var frames: Int { file.frames }
    private let playhead: Playhead
    private let stopped = Flag()
    private let lock = NSLock()
    private var _failure: String?
    private var _secondsPerWindow = 0.0
    private var _windows = 0
    private var _separationSeconds = 0.0
    /// The windows after the first, which also loads the models, and the seconds that they took, on one processor.
    private var steady = (windows: 0, seconds: 0.0, onCPU: false)
    private var firstWindowAt: Date?
    /// The separation waited for the app to come back to the front before its first window, which isn't the
    /// iPhone's speed.
    private var waitedInBackground = false
    private var prefetch: DispatchSourceTimer?

    var failure: String? { lock.withLock { _failure } }
    var progress: Double { me_stems_progress(pointer) }
    /// Every stem is separated from frame `from` up to `to`.
    func ready(from: Int, to: Int) -> Bool { me_stems_ready(pointer, UInt64(max(0, from)), UInt64(max(0, to))) != 0 }
    var complete: Bool { progress >= 1 }
    /// The first frame at or after `frame` that isn't separated yet: the end of the stems that play on from it.
    func firstMissing(from frame: Int) -> Int { Int(me_stems_first_missing(pointer, UInt64(max(0, frame)))) }
    /// The share of frames `from` up to `to` that is separated, from 0 to 1.
    func share(from: Int, to: Int) -> Double {
        let from = max(0, from), to = min(frames, to)
        guard to > from else { return 1 }
        var ready = 0, at = from
        while at < to {
            let missing = min(to, firstMissing(from: at))
            ready += missing - at
            guard missing < to else { break }
            at = min(to, Int(me_stems_next_ready(pointer, UInt64(missing))))
        }
        return Double(ready) / Double(to - from)
    }
    /// Seconds of song separated in each second, from the windows so far, or nil before the first window.
    var pace: Double? {
        lock.withLock {
            guard _windows > 0, _secondsPerWindow > 0 else { return nil }
            return Double(StemModelRunner.chunk - 86 * StemSpectrogram.hop) / engineRate / _secondsPerWindow
        }
    }
    /// Seconds that the models took for each window, and the windows separated so far.
    var timing: (secondsPerWindow: Double, windows: Int, seconds: Double) { lock.withLock { (_secondsPerWindow, _windows, _separationSeconds) } }

    /// Stems that are all on disk.
    init(file: StemsCacheFile, playhead: Playhead) {
        self.file = file
        self.playhead = playhead
        if file.listed {
            let stems = file.held.map { UInt8($0.rawValue) }
            pointer = me_stems_create_listed(file.planes, UInt64(file.frames), file.scale, stems, UInt32(stems.count))
        } else {
            pointer = me_stems_create(file.planes, UInt64(file.frames), file.scale)
        }
        me_stems_mark_all(pointer)
        startPrefetch()
    }

    private static let runningCount = OSAllocatedUnfairLock(initialState: 0)
    /// A song is being separated for the player. The instruments of a recording wait for it (InstrumentListener).
    static var running: Bool { runningCount.withLock { $0 > 0 } }

    /// Separates `song` into a new file, with the models at the given places. `asked` is when the stems were asked
    /// for, which times the wait for the first stems.
    init(separating song: SongBuffer, into file: StemsCacheFile, playhead: Playhead, instruments: URL?, winds: URL?, asked: Date = Date()) {
        self.file = file
        self.playhead = playhead
        pointer = me_stems_create(file.planes, UInt64(file.frames), file.scale)
        let thread = Thread { [self] in
            Self.runningCount.withLock { $0 += 1 }
            defer { Self.runningCount.withLock { $0 -= 1 } }
            separate(song, instruments: instruments, winds: winds)
            learnSpeed(asked: asked)
        }
        thread.qualityOfService = .userInitiated
        thread.name = "Muskey stems"
        thread.stackSize = 4 << 20
        thread.start()
        startPrefetch()
    }

    deinit {
        prefetch?.cancel()
        me_stems_destroy(pointer)
    }

    /// Stops the separation after the window that runs, and the prefetch. The partial file is deleted.
    func stop() {
        stopped.set()
        prefetch?.cancel()
        prefetch = nil
    }

    private func startPrefetch() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let at = playhead.frame
            _ = file.touch(from: at - Int(engineRate), to: at + Int(engineRate * 12))
        }
        timer.resume()
        prefetch = timer
    }

    /// Keeps how fast this run separated, which the choice between the iPhone and a Mac reads. A run of fewer than four
    /// windows doesn't say how fast the iPhone separates, only how long the first stems took.
    private func learnSpeed(asked: Date) {
        let (steady, first, waited, failed) = lock.withLock { (steady, firstWindowAt, waitedInBackground, _failure != nil) }
        guard !failed, first != nil || steady.windows >= 3 else { return }
        let step = Double(StemModelRunner.chunk - 86 * StemSpectrogram.hop) / engineRate
        let speed = steady.windows >= 3 ? step / (steady.seconds / Double(steady.windows)) : 0
        let firstStems = waited ? nil : first.map { $0.timeIntervalSince(asked) }
        PhoneStemsSpeed.record(speed: speed, onCPU: steady.onCPU, firstStems: firstStems)
        log.info("stems: \(String(format: "%.2f", speed), privacy: .public) s of song a second on the \(steady.onCPU ? "CPU" : "GPU", privacy: .public) over \(steady.windows) windows, first stems after \(firstStems.map { String(format: "%.1f s", $0) } ?? "a wait", privacy: .public)")
    }

    private func fail(_ message: String) {
        lock.withLock { _failure = message }
        log.error("stems: \(message, privacy: .public)")
    }

    // MARK: Separation

    private struct Run {
        var start: Int
        /// The frame of the next window.
        var next: Int
        /// The end of the last window, which carries on into the next window's start.
        var tail: [[[Float]]]?
        /// The first window fades in from stems that another run wrote before `start`.
        var fadeFromWritten: Bool
        var frontier: Int { max(next, start) }
    }

    /// Stands in for the models in tests, which run where the models are too slow or missing: each window takes
    /// `seconds` and is split by `split`.
    nonisolated(unsafe) static var fakeSeparation: (seconds: Double, split: ([[Float]]) -> [[[Float]]])?

    private func separate(_ song: SongBuffer, instruments: URL?, winds: URL?) {
        let began = Date()
        var separator: StemWindowSeparator!
        var onCPU = false
        /// The separator for the GPU while the CPU one runs, and the count of the GPU's returns when it moved.
        var gpu: StemWindowSeparator?
        var returns = 0
        var refusals = 0
        let fake = Self.fakeSeparation
        if fake == nil {
            do {
                let model = try StemModelRunner.shared(.instruments, from: instruments)
                separator = StemWindowSeparator(model: model, winds: try? StemModelRunner.shared(.winds, from: winds))
            } catch {
                fail(error.localizedDescription)
                file.discardPartial()
                return
            }
        }
        let chunk = StemModelRunner.chunk, overlap = 86 * StemSpectrogram.hop, step = chunk - overlap
        let block = Int(me_stems_block_frames())
        let frames = file.frames
        let songKey = StemsIndex.key(song.url)
        var run: Run?
        var lastRunPassed = false
        while !stopped.isSet {
            // While the song waits for the stems of the moment asked for, they come first, also where the song has
            // played past that moment, as it does while the model loads or where a window takes longer than it plays.
            let heard = min(max(0, playhead.awaiting ? playhead.awaited : playhead.frame), max(0, frames - 1))
            let heardBlock = heard / block * block
            // The loop that Transcribe waits for comes before that moment: it is a few windows long, and an iPhone that
            // separates slower than the song plays waits for the stems of that moment until they reach the song's end.
            var wanted: Int?
            if let part = StemsIndex.wanted(key: songKey) {
                let missing = Int(me_stems_first_missing(pointer, UInt64(max(0, part.from) / block * block)))
                if missing < min(part.to, frames) { wanted = missing }
            }
            var target = wanted ?? Int(me_stems_first_missing(pointer, UInt64(heardBlock)))
            if target >= frames { target = Int(me_stems_first_missing(pointer, 0)) }
            if target >= frames { break }
            if let current = run, target > current.frontier - block, target <= current.frontier {
                // The run carries on where the stems after the moment heard are missing.
            } else {
                if wanted == nil, let current = run, heard > current.frontier, !playhead.awaiting {
                    lastRunPassed = true
                }
                // The song plays past what is separated: the next run starts far enough ahead to be there first.
                if wanted == nil, lastRunPassed, target < frames {
                    let seconds = lock.withLock { _secondsPerWindow }
                    let lead = Int(seconds * 1.5 * engineRate * max(1, playhead.speed))
                    target = Int(me_stems_first_missing(pointer, UInt64((heard + lead) / block * block)))
                    lastRunPassed = false
                }
                if target >= frames { target = Int(me_stems_first_missing(pointer, 0)) }
                if target >= frames { break }
                let fade = target >= overlap && me_stems_ready(pointer, UInt64(target - 1), UInt64(target)) != 0
                run = Run(start: target, next: fade ? target - overlap : target, tail: nil, fadeFromWritten: fade)
            }
            guard var current = run else { break }
            if SeparationLimits.mustWait {
                lock.withLock { waitedInBackground = true }
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            // Back on the GPU, which is faster, once the app is in front again.
            if onCPU, let back = gpu, ModelCompute.gpuReturns != returns {
                log.info("stems: back on the GPU")
                separator = back
                gpu = nil
                onCPU = false
            }
            let windowStart = Date()
            let w = current.next
            guard let window = read(song, from: w, count: chunk) else { break }
            var out: [[[Float]]]
            do {
                // Core ML hands back its outputs autoreleased, and this thread drains its pool only when it ends.
                out = try autoreleasepool {
                    if let fake {
                        Thread.sleep(forTimeInterval: fake.seconds)
                        return fake.split(window)
                    }
                    return try separator.separate(window)
                }
            } catch {
                // A GPU that can't be used, as in the background: the window waits for the app to come back when the
                // CPU doesn't have the memory for the model, and the rest runs on the CPU when it does.
                if SeparationLimits.mustWait {
                    lock.withLock { waitedInBackground = true }
                    continue
                }
                if !onCPU, SeparationLimits.cpuFits, let cpu = try? StemWindowSeparator(cpuFrom: separator) {
                    ModelCompute.movedToCPU("stems", after: error)
                    returns = ModelCompute.gpuReturns
                    gpu = separator
                    onCPU = true
                    separator = cpu
                    do { out = try autoreleasepool { try separator.separate(window) } } catch {
                        fail(error.localizedDescription)
                        break
                    }
                } else if !onCPU, refusals < 3 {
                    // iOS refuses the GPU as soon as the app leaves the front, a moment before the app hears that it
                    // did: the window runs again a second later, or waits above for the app to come back.
                    refusals += 1
                    log.info("stems: the GPU refused a window, trying again: \(error.localizedDescription, privacy: .public)")
                    Thread.sleep(forTimeInterval: 1)
                    continue
                } else {
                    fail(error.localizedDescription)
                    break
                }
            }
            refusals = 0
            if stopped.isSet { break }
            // Where this window meets stems that are there already.
            let junction = Int(me_stems_next_ready(pointer, UInt64(max(w, current.start))))
            let end = min(frames, w + step, junction)
            for s in 0 ..< out.count {
                for c in 0 ..< 2 {
                    var part = Array(out[s][c].prefix(max(0, end - w)))
                    let fadeLength = min(overlap, part.count)
                    if let tail = current.tail {
                        for i in 0 ..< fadeLength {
                            let fade = sin(Float.pi / 2 * (Float(i) + 0.5) / Float(overlap))
                            part[i] = tail[s][c][i] * (1 - fade * fade) + part[i] * fade * fade
                        }
                    } else if current.fadeFromWritten, w + overlap <= current.start {
                        let written = file.read(stem: s, channel: c, at: w, count: overlap)
                        for i in 0 ..< fadeLength {
                            let fade = sin(Float.pi / 2 * (Float(i) + 0.5) / Float(overlap))
                            part[i] = written[i] * (1 - fade * fade) + part[i] * fade * fade
                        }
                    }
                    part.withUnsafeBufferPointer { file.write($0.baseAddress!, count: $0.count, stem: s, channel: c, at: w) }
                    // Into the stems that another run wrote, this window fades out over them.
                    if junction < min(frames, w + step) {
                        let from = junction - w, n = min(overlap, frames - junction, chunk - from)
                        guard n > 0 else { continue }
                        var written = file.read(stem: s, channel: c, at: junction, count: n)
                        for i in 0 ..< n {
                            let fade = sin(Float.pi / 2 * (Float(i) + 0.5) / Float(overlap))
                            written[i] = out[s][c][from + i] * (1 - fade * fade) + written[i] * fade * fade
                        }
                        written.withUnsafeBufferPointer { file.write($0.baseAddress!, count: n, stem: s, channel: c, at: junction) }
                    }
                }
            }
            me_stems_mark(pointer, UInt64(current.start), UInt64(end))
            file.flush(from: w, to: end)
            let seconds = Date().timeIntervalSince(windowStart)
            lock.withLock {
                _secondsPerWindow = _windows == 0 ? seconds : _secondsPerWindow * 0.7 + seconds * 0.3
                _windows += 1
                _separationSeconds += seconds
                // The window that moved to the CPU also tried the GPU, so the CPU's speed starts with the next one.
                if steady.onCPU != onCPU {
                    steady = (0, 0, onCPU)
                } else if firstWindowAt != nil {
                    steady.windows += 1
                    steady.seconds += seconds
                }
                if firstWindowAt == nil { firstWindowAt = Date() }
            }
            if junction < min(frames, w + step) || w + step >= frames {
                run = nil
                continue
            }
            current.tail = out.map { $0.map { Array($0[step ..< chunk]) } }
            current.next = w + step
            current.fadeFromWritten = false
            run = current
        }
        if complete {
            do {
                try file.finish()
                log.info("stems: the whole song separated in \(Date().timeIntervalSince(began), format: .fixed(precision: 1)) s")
            } catch {
                log.error("stems: the file couldn't be kept: \(error.localizedDescription, privacy: .public)")
            }
            StemModelRunner.unload()
        } else {
            file.discardPartial()
            if !stopped.isSet, failure == nil { fail("The instruments couldn't be separated") }
        }
    }

    /// `count` frames of the song from `from`, silent past its end, once the decoder has them.
    private func read(_ song: SongBuffer, from: Int, count: Int) -> [[Float]]? {
        let needed = from + count
        while !song.finished, song.decoded < needed {
            if stopped.isSet { return nil }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let available = max(0, min(count, song.decoded - from))
        var left = [Float](repeating: 0, count: count), right = [Float](repeating: 0, count: count)
        if available > 0 {
            left.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: song.left + from, count: available) }
            right.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: song.right + from, count: available) }
        }
        return [left, right]
    }

    // MARK: Reading

    /// The mean square of each of `bins` parts of the stems mixed at full volume, over both channels, on the scale of the
    /// song's samples. A part that isn't separated yet counts as silent.
    func meanSquares(of instruments: [Stem], bins: Int) -> [Float] {
        let planes = instruments.flatMap { file.sources(of: $0) }.reduce(into: [Stem]()) { if !$0.contains($1) { $0.append($1) } }
            .map { stem in (0 ..< 2).map { file.plane(of: stem, channel: $0)! } }
        guard bins > 0, frames > 0, !instruments.isEmpty else { return [] }
        guard !planes.isEmpty else { return [Float](repeating: 0, count: bins) }
        let block = Int(me_stems_block_frames())
        var result = [Float](repeating: 0, count: bins)
        let sum = UnsafeMutablePointer<Float>.allocate(capacity: block), scratch = UnsafeMutablePointer<Float>.allocate(capacity: block)
        defer {
            sum.deallocate()
            scratch.deallocate()
        }
        for b in 0 ..< bins {
            let from = min(frames - 1, frames * b / bins), to = max(from + 1, min(frames, frames * (b + 1) / bins))
            var squares: Float = 0
            var at = from
            while at < to {
                let end = min(to, (at / block + 1) * block)
                let n = vDSP_Length(end - at)
                if me_stems_ready(pointer, UInt64(at), UInt64(end)) != 0 {
                    for c in 0 ..< 2 {
                        vDSP_vflt16(planes[0][c] + at, 1, sum, 1, n)
                        for stem in planes.dropFirst() {
                            vDSP_vflt16(stem[c] + at, 1, scratch, 1, n)
                            vDSP_vadd(sum, 1, scratch, 1, sum, 1, n)
                        }
                        var value: Float = 0
                        vDSP_svesq(sum, 1, &value, n)
                        squares += value
                    }
                }
                at = end
            }
            result[b] = squares / Float(2 * (to - from)) * file.scale * file.scale
        }
        return result
    }

    /// The stems mixed by `volumes`, for the whole song.
    func mix(volumes: [Float], into left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, count: Int) {
        let n = min(count, frames)
        let part = 65536
        var scratch = [Float](repeating: 0, count: part)
        vDSP_vclr(left, 1, vDSP_Length(count))
        vDSP_vclr(right, 1, vDSP_Length(count))
        for stem in file.held where stem.rawValue < volumes.count && volumes[stem.rawValue] > 0 {
            var gain = volumes[stem.rawValue] * file.scale
            for (c, out) in [left, right].enumerated() {
                guard let plane = file.plane(of: stem, channel: c) else { continue }
                var at = 0
                while at < n {
                    let m = min(part, n - at)
                    vDSP_vflt16(plane + at, 1, &scratch, 1, vDSP_Length(m))
                    vDSP_vsma(scratch, 1, &gain, out + at, 1, out + at, 1, vDSP_Length(m))
                    at += m
                }
            }
        }
    }

    /// One stem as mono, both channels summed, at the engine's rate. A live stem that the accurate separation splits
    /// is the sum of its finer stems.
    func mono(_ stem: Stem) -> [Float] {
        var out = [Float](repeating: 0, count: frames)
        var scratch = [Float](repeating: 0, count: frames)
        for source in file.sources(of: stem) {
            for c in 0 ..< 2 {
                guard let plane = file.plane(of: source, channel: c) else { continue }
                vDSP_vflt16(plane, 1, &scratch, 1, vDSP_Length(frames))
                vDSP_vadd(out, 1, scratch, 1, &out, 1, vDSP_Length(frames))
            }
        }
        var half = file.scale / 2
        vDSP_vsmul(out, 1, &half, &out, 1, vDSP_Length(frames))
        return out
    }
}
