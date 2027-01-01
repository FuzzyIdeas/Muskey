import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVEngine")

/// The iPhone's audio engine on the TV: the C++ core of ios_engine.cpp plays the song decoded into memory (SongBuffer),
/// with varispeed and Rubber Band's R3 for the key and the tempo, repeats the region loop, and mixes the instruments
/// by their volumes once their stems are there. An AVAudioEngine renders it to the TV's audio output, AirPlay speakers
/// included, and hands every rendered buffer to the levels meter (TVLevels.swift) as well.
@MainActor
final class TVEngine {
    let meter = TVLevelMeter()
    private let core: OpaquePointer
    private var output: AVAudioEngine?
    private(set) var song: SongBuffer?
    private(set) var stems: TVStems?
    /// The song is meant to play: the core plays it as soon as the frames that it reaches are decoded.
    private(set) var wantsPlay = false
    private(set) var semitones = 0
    private(set) var speed = 1.0
    private(set) var loop: ClosedRange<Double>?
    /// The volume of each instrument by its raw value, as the iPhone sets them.
    private(set) var volumes = [Float](repeating: 1, count: Int(ME_STEMS))
    /// A seek that isn't heard yet: the time shows its target until the output plays it.
    private var pending: (seeks: UInt32, renders: UInt64, time: Double)?
    private var lastEnds: UInt32
    private var quietSince: Date?
    private var generation = 0
    /// The song that plays fades out for the next one, and stops once it is silent.
    private var leaving: Task<Void, Never>?
    /// The next song comes after a fade-out, and fades in when it plays.
    private var fadesIn = false
    /// The song was paused where it is, so the next play fades in. A song that starts keeps its first note.
    private var paused = false
    /// Fade on pause in the iPhone's Settings.
    private var fadesPauses: Bool { UserDefaults.standard.object(forKey: "pauseFade") as? Bool ?? true }
    /// Longer than on the iPhone, since a short fade isn't noticed from across the room.
    private static let pauseFade = 0.6
    /// How long a song takes to fade out, and the next one to fade in.
    private static let songFade = 1.0
    private var latencyRead: (value: Double, at: Date) = (0, .distantPast)
    private var observers: [NSObjectProtocol] = []

    /// The song played to its end.
    var onEnd: (() -> Void)?

    init() {
        core = me_create(engineRate)
        lastEnds = me_state(core).ends
        observeSession()
    }

    var duration: Double { song?.duration ?? 0 }
    var changed: Bool { semitones != 0 || abs(speed - 1) > 0.001 || loop != nil || volumes.contains { abs($0 - 1) > 0.001 } }

    // MARK: Loading

    /// Opens a downloaded song, paused at `start` seconds, in place of the one that played, with the key, the tempo and
    /// the instruments as they are. Returns the song's length once the frames at `start` are decoded.
    func load(_ url: URL, at start: Double) async throws -> Double {
        generation += 1
        let current = generation
        let buffer = try await Task.detached(priority: .userInitiated) { try SongBuffer(url: url) }.value
        await leaving?.value
        guard current == generation else {
            buffer.cancel()
            throw CancellationError()
        }
        retireStems()
        let old = song
        song = buffer
        wantsPlay = false
        paused = false
        me_play(core, 0)
        loop = nil
        me_set_loop(core, 0, 0)
        let frame = max(0, start) * engineRate
        me_load_song(core, buffer.pointer, frame)
        pending = (me_seeks_asked(core), me_state(core).renders, max(0, start))
        retire(old)
        // A second of the song from the start moment is there before it plays, so it starts with sound.
        await buffer.wait(for: Int(frame + engineRate))
        if let error = buffer.error, buffer.decoded == 0 { throw error }
        return buffer.duration
    }

    /// The song that plays makes way for another one: it fades out if it is heard, and otherwise stops at once.
    func leave(fading: Bool) {
        generation += 1
        if leaving != nil { return }
        guard fading, wantsPlay, song != nil, me_state(core).playing != 0 else {
            let waits = fadesIn
            unload()
            if waits, fading { prepareFadeIn() }
            return
        }
        wantsPlay = false
        let left = Double(me_state(core).fade) * Self.songFade
        me_fade(core, 0, Self.songFade)
        leaving = Task { [weak self] in
            // A little longer than the fade, for the part that the output renders last.
            try? await Task.sleep(for: .seconds(left + 0.03))
            guard let self, !Task.isCancelled else { return }
            stop()
            prepareFadeIn()
        }
    }

    private func prepareFadeIn() {
        fadesIn = true
        me_fade(core, 0, 0)
    }

    /// Nothing plays and the song's memory goes.
    func unload() {
        generation += 1
        leaving?.cancel()
        stop()
        fadesIn = false
        me_fade(core, 1, 0)
    }

    private func stop() {
        leaving = nil
        paused = false
        wantsPlay = false
        me_play(core, 0)
        retireStems()
        me_set_loop(core, 0, 0)
        loop = nil
        me_unload(core)
        retire(song)
        song = nil
        pending = nil
    }

    /// The memory of a song that the core may still read goes once no render can hold it.
    private func retire(_ old: SongBuffer?) {
        guard let old else { return }
        old.cancel()
        let core = core
        Task.detached {
            me_quiesce(core)
            _ = old
        }
    }

    // MARK: Transport

    func play() {
        guard let song, leaving == nil else { return }
        if song.finished, currentTime >= song.duration - 0.05, loop == nil { seek(to: 0) }
        wantsPlay = true
        if fadesIn {
            fadesIn = false
            me_fade(core, 1, Self.songFade)
        }
        me_play_fading(core, 1, paused && fadesPauses ? Self.pauseFade : 0)
        paused = false
        startOutput()
    }

    func pause() {
        paused = paused || wantsPlay
        wantsPlay = false
        me_play_fading(core, 0, fadesPauses ? Self.pauseFade : 0)
    }

    func seek(to time: Double) {
        let target = max(0, duration > 0 ? min(time, duration) : time)
        if target == 0 { paused = false }
        me_seek(core, target * engineRate)
        pending = (me_seeks_asked(core), me_state(core).renders, target)
    }

    /// The moment that is heard: the one that the output rendered last, moved on by the time since, less the time that
    /// the output takes to be heard, which is long on AirPlay speakers.
    var currentTime: Double {
        let state = me_state(core)
        if let pending {
            if Int32(bitPattern: state.seeksDone &- pending.seeks) >= 0, state.renders > pending.renders + 1 {
                self.pending = nil
            } else {
                return pending.time
            }
        }
        var frames = state.position
        if state.framesPerSecond > 0, state.hostTime > 0 {
            frames += (min(Self.seconds(since: state.hostTime), 0.5) - outputLatency) * state.framesPerSecond
        }
        return max(0, min(frames / engineRate, duration > 0 ? duration : .infinity))
    }

    /// The core waits for frames that aren't decoded yet.
    var waiting: Bool { me_state(core).waiting != 0 }

    /// The loudness (0 at -48 dBFS and below, 1 at full scale) and the beat (0 to 1, a jump on each hit) of the moment
    /// that is heard, which move the light of the waveform as on the iPhone.
    var heardMeter: (level: Float, pulse: Float) {
        let state = me_state(core)
        var frame = Double(state.hostFrame)
        if state.hostTime > 0 {
            frame += (min(Self.seconds(since: state.hostTime), 0.5) - outputLatency) * engineRate
        }
        let meter = me_meter(core, frame)
        let level = meter.level > 0 ? max(0, min(1, (20 * log10(meter.level) + 48) / 48)) : 0
        return (level, meter.pulse)
    }

    /// The bars of the whole song for the waveform, once it is decoded, worked out as the iPhone's are.
    func waveform(bins: Int) async -> [Float] {
        guard let song else { return [] }
        await song.waitUntilFinished()
        guard song === self.song else { return [] }
        return await Task.detached(priority: .utility) { song.waveLevels(bins: bins).levels }.value
    }

    /// How long the output takes to be heard, read from the audio session at most twice a second, which is soon
    /// enough after the output moves to other speakers.
    var outputLatency: Double {
        if Date().timeIntervalSince(latencyRead.at) > 0.5 {
            let session = AVAudioSession.sharedInstance()
            let value = session.outputLatency + session.ioBufferDuration
            // Everything that moves with the music on screen is timed by this, so a change of it is logged with the
            // kind of output, to compare what the session reports with what is heard on those speakers.
            if abs(value - latencyRead.value) > 0.005 {
                let outputs = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ", ")
                log.info("""
                output latency \(session.outputLatency, format: .fixed(precision: 3), privacy: .public) s and buffer \
                \(session.ioBufferDuration, format: .fixed(precision: 3), privacy: .public) s on \(outputs, privacy: .public)
                """)
            }
            latencyRead = (value, Date())
        }
        return latencyRead.value
    }

    private static func seconds(since hostTime: UInt64) -> Double {
        let now = mach_absolute_time()
        return now >= hostTime ? AVAudioTime.seconds(forHostTime: now - hostTime) : -AVAudioTime.seconds(forHostTime: hostTime - now)
    }

    /// Takes the core's news, a few times a second: the end of the song, and an output that has been quiet for a while
    /// after a pause, which stops.
    func tick() {
        let state = me_state(core)
        if state.ends != lastEnds {
            lastEnds = state.ends
            // A song that ends while it fades out was left already.
            guard leaving == nil else { return }
            wantsPlay = false
            onEnd?()
        }
        if !wantsPlay, state.playing == 0, let output, output.isRunning {
            if let quietSince {
                if Date().timeIntervalSince(quietSince) > 5 { output.pause() }
            } else {
                quietSince = Date()
            }
        }
    }

    // MARK: Key, tempo and loop

    func setSemitones(_ value: Int) {
        semitones = max(-12, min(12, value))
        me_set_semitones(core, Float(semitones))
    }

    func setSpeed(_ value: Double) {
        speed = max(0.5, min(1.5, value))
        me_set_speed(core, speed)
    }

    /// The linear gain of loudness normalization for the song that plays. The core's limiter holds the peaks of a song
    /// that is raised.
    func setLevel(_ gain: Float) {
        me_set_level(core, gain)
    }

    func setLoop(_ range: ClosedRange<Double>?) {
        if let range, range.upperBound > range.lowerBound {
            loop = range
            me_set_loop(core, range.lowerBound * engineRate, range.upperBound * engineRate)
        } else {
            loop = nil
            me_set_loop(core, 0, 0)
        }
    }

    // MARK: Instruments

    /// The volumes of the instruments by their raw values. The core mixes the stems only while one of them isn't at
    /// 100% and the stems are there; until then the song plays whole.
    func setVolumes(_ values: [Float]) {
        for i in volumes.indices {
            volumes[i] = i < values.count ? max(0, min(1.5, values[i])) : 1
            me_stems_set_volume(core, Int32(i), volumes[i])
        }
        enableStems()
    }

    /// Plays the instruments from the stems that the Mac separated for the song, once they belong to it.
    func useStems(_ stems: TVStems) -> Bool {
        guard let song, abs(stems.file.frames - song.frames) <= Int(engineRate) else { return false }
        retireStems()
        self.stems = stems
        me_set_stems(core, stems.pointer)
        for (i, volume) in volumes.enumerated() { me_stems_set_volume(core, Int32(i), volume) }
        enableStems()
        return true
    }

    var stemsNeeded: Bool { volumes.contains { abs($0 - 1) > 0.001 } }

    /// How loud an instrument plays at the moment that is rendered, from 0 to 1 over −48 to 0 dBFS, as the iPhone's
    /// engine reads it for the instruments' glow. 0 while the song plays whole, without its stems.
    func stemLevel(_ stem: Stem) -> Float {
        let rms = me_stems_level(core, Int32(stem.rawValue))
        guard rms > 0 else { return 0 }
        return max(0, min(1, (20 * log10(rms) + 48) / 48))
    }

    private func enableStems() {
        // Only stems that are all there: the core then crosses over at the moment that plays instead of stepping back.
        me_stems_enable(core, stems != nil && stemsNeeded ? 1 : 0)
    }

    private func retireStems() {
        me_stems_enable(core, 0)
        me_set_stems(core, nil)
        guard let old = stems else { return }
        stems = nil
        let core = core
        Task.detached {
            me_quiesce(core)
            _ = old
        }
    }

    // MARK: Output

    private func startOutput() {
        quietSince = nil
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            if output == nil { output = makeOutput() }
            if let output, !output.isRunning { try output.start() }
        } catch {
            log.error("the output couldn't start: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func makeOutput() -> AVAudioEngine {
        let engine = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: engineRate, channels: 2)!
        let node = Self.sourceNode(core, meter: meter, format: format)
        engine.attach(node)
        try? engine.connectNode(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        return engine
    }

    /// The audio thread's block: the core renders into the buffers, and the meter copies their mix. Neither takes a
    /// lock or allocates.
    private nonisolated static func sourceNode(_ core: OpaquePointer, meter: TVLevelMeter, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, timestamp, frameCount, data -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(data)
            guard buffers.count >= 2, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let host = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : 0
            me_render(core, left, right, frameCount, host)
            meter.write(left, right, Int(frameCount))
            return noErr
        }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        // Another app took the audio: the song pauses, and the iPhone hears of it in the next report.
        observers.append(center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { [weak self] note in
            let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
            MainActor.assumeIsolated {
                guard let self, context?.source != .app, self.wantsPlay else { return }
                self.pause()
                self.onInterruption?()
            }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let engine = note.object as? AVAudioEngine, engine === self.output else { return }
                // The output moved to other speakers or another rate: the engine stopped, and starts again if it played.
                if self.wantsPlay { self.startOutput() }
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Every audio object is gone, so the output is made again.
                self.output?.stop()
                self.output = nil
                if self.wantsPlay { self.startOutput() }
            }
        })
    }

    /// The song paused because another app took the audio.
    var onInterruption: (() -> Void)?
}

/// The stems that the Mac separated for the song that plays, mapped from a file in the stems cache format, and the
/// core's map of them, with every block there.
final class TVStems: @unchecked Sendable {
    let file: StemsCacheFile
    let pointer: OpaquePointer

    init(file: StemsCacheFile) {
        self.file = file
        if file.listed {
            let stems = file.held.map { UInt8($0.rawValue) }
            pointer = me_stems_create_listed(file.planes, UInt64(file.frames), file.scale, stems, UInt32(stems.count))
        } else {
            pointer = me_stems_create(file.planes, UInt64(file.frames), file.scale)
        }
        me_stems_mark_all(pointer)
    }

    deinit { me_stems_destroy(pointer) }

    /// Reads the pages of the next seconds from `time` into memory, so the audio thread never waits for the disk.
    func prefetch(from time: Double, seconds: Double = 20) {
        let from = Int(time * engineRate)
        _ = file.touch(from: from, to: from + Int(seconds * engineRate))
    }
}
