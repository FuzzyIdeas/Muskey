import Accelerate
import AVFoundation
import CoreML
import Foundation
import IOKit
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "AccurateStems")

/// DeFormer-S, the model of the accurate separation: twelve stems from a window of 4 seconds, many times slower than
/// the live stems, so a song is separated once on request and its stems are kept in the cache.
///
/// The Core ML model holds only the network. It takes the spectrogram of a window and gives back the spectrograms of
/// the twelve stems, and the STFT, the inverse STFT and the overlap-add of the windows happen here, the way DeFormer's
/// `Separator` does them: a rectangular window of 4096 samples every 1024, normalised by √4096, and the windows of
/// the song weighted by a Hann window that never goes under 0.01.
final class AccurateModel {
    static let file = "DeFormerS"
    static let sampleRate = 44100.0
    /// The samples of a window, 4 seconds.
    static let window = 176_400
    static let size = 4096
    static let hop = 1024
    static let bins = size / 2 + 1
    static let frames = 174
    /// The zeros added after a window, so that it makes the 174 frames that the model takes.
    static let tail = 752
    /// The share of each window that the next one covers again.
    static let overlap = 0.25

    /// The stems of the model in its order.
    static let order: [Stem] = [.drums, .bass, .vocals, .piano, .acousticGuitar, .electricGuitar, .winds, .mallets, .keys, .sitar, .effects, .strings]

    static var url: URL { StemModel.folder.appending(path: "\(file).mlmodelc") }
    static var installed: Bool { FileManager.default.fileExists(atPath: url.appending(path: "coremldata.bin").path) }
    /// A prediction takes several GB of memory with the GPU's buffers, so the separation is offered on Macs with 16 GB
    /// and more. 16 GB reads as a little under that.
    static var supported: Bool { ProcessInfo.processInfo.physicalMemory >= 15 << 30 }

    /// The date of the installed model, which the name of a song's accurate stems includes, so that a new model makes
    /// them again.
    static var stamp: String {
        let changed = (try? FileManager.default.attributesOfItem(atPath: url.appending(path: "coremldata.bin").path))?[.modificationDate] as? Date
        return "\(file)@\(changed?.timeIntervalSince1970 ?? 0)"
    }

    private let model: MLModel
    private let dsp = AccurateDSP()

    init(url: URL = AccurateModel.url) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw SaveError(message: "The accurate separation model is not installed") }
        let configuration = MLModelConfiguration()
        // The Neural Engine's compiler doesn't finish with this model in any reasonable time.
        configuration.computeUnits = .cpuAndGPU
        model = try MLModel(contentsOf: url, configuration: configuration)
    }

    /// The stems of one window of `window` samples of each channel, as [stem in `order`][channel][sample].
    func separate(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>) throws -> [[[Float]]] {
        let spec = try MLMultiArray(shape: [1, 4, NSNumber(value: Self.bins), NSNumber(value: Self.frames)], dataType: .float32)
        let pointer = spec.dataPointer.assumingMemoryBound(to: Float.self)
        let strides = spec.strides.map(\.intValue)
        for (c, channel) in [left, right].enumerated() {
            dsp.spectrogram(channel, into: pointer + c * 2 * strides[1], imaginaryOffset: strides[1], binStride: strides[2], frameStride: strides[3])
        }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["spec": MLFeatureValue(multiArray: spec)]))
        guard let stems = output.featureValue(for: "stems")?.multiArrayValue, stems.shape.count == 4, stems.shape[0].intValue == Self.order.count else {
            throw SaveError(message: "The accurate separation model gave nothing back")
        }
        let s = stems.strides.map(\.intValue)
        return try stems.withUnsafeBufferPointer(ofType: Float.self) { buffer in
            try Self.order.indices.map { k in
                try (0 ..< 2).map { c in
                    let base = buffer.baseAddress! + k * s[0] + c * 2 * s[1]
                    let wave = dsp.signal(real: base, imaginary: base + s[1], binStride: s[2], frameStride: s[3])
                    // Masks that aren't numbers, which a GPU can give back, would write noise over the whole song.
                    guard wave.allSatisfy(\.isFinite) else { throw SaveError(message: "The accurate separation model gave back noise") }
                    return wave
                }
            }
        }
    }
}

/// The STFT and the inverse STFT around the accurate model, which `--accurate-dsp-check` compares with DeFormer's.
final class AccurateDSP {
    private let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(AccurateModel.size), .FORWARD)!
    private let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(AccurateModel.size), .INVERSE)!

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
    }

    /// The window padded with `tail` zeros and reflected by half a frame on each side, cut into 174 frames with no
    /// window function, each one's bins scaled by 1/√4096, written to the real and the imaginary planes of the input.
    func spectrogram(_ signal: UnsafePointer<Float>, into real: UnsafeMutablePointer<Float>, imaginaryOffset: Int, binStride: Int, frameStride: Int) {
        let n = AccurateModel.size, half = n / 2, count = AccurateModel.window + AccurateModel.tail
        var padded = [Float](repeating: 0, count: count + n)
        padded.withUnsafeMutableBufferPointer { p in
            (p.baseAddress! + half).update(from: signal, count: AccurateModel.window)
            // Reflected without repeating the edge sample, as numpy's and torch's `reflect` do. The end reflects the
            // zeros of the tail.
            for i in 0 ..< half {
                p[half - 1 - i] = signal[i + 1]
                p[half + count + i] = p[half + count - 2 - i]
            }
        }
        var inReal = [Float](repeating: 0, count: n), inImaginary = [Float](repeating: 0, count: n)
        var outReal = [Float](repeating: 0, count: n), outImaginary = [Float](repeating: 0, count: n)
        var scale = 1 / Float(n).squareRoot()
        for frame in 0 ..< AccurateModel.frames {
            padded.withUnsafeBufferPointer { source in
                inReal.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: source.baseAddress! + frame * AccurateModel.hop, count: n) }
            }
            vDSP_DFT_Execute(forward, inReal, inImaginary, &outReal, &outImaginary)
            vDSP_vsmul(outReal, 1, &scale, &outReal, 1, vDSP_Length(AccurateModel.bins))
            vDSP_vsmul(outImaginary, 1, &scale, &outImaginary, 1, vDSP_Length(AccurateModel.bins))
            let target = real + frame * frameStride
            for f in 0 ..< AccurateModel.bins {
                target[f * binStride] = outReal[f]
                target[imaginaryOffset + f * binStride] = outImaginary[f]
            }
        }
    }

    /// The samples of the window back from a stem's bins: each frame's full spectrum from its 2049 bins, an inverse
    /// DFT, the frames added up 1024 apart and divided by how many covered each sample, and the half frame of the
    /// centring cut off. The √4096 of the normalisation and the 1/4096 of the inverse DFT make 1/64.
    func signal(real: UnsafePointer<Float>, imaginary: UnsafePointer<Float>, binStride: Int, frameStride: Int) -> [Float] {
        let n = AccurateModel.size, total = n + AccurateModel.hop * (AccurateModel.frames - 1)
        var sum = [Float](repeating: 0, count: total)
        var inReal = [Float](repeating: 0, count: n), inImaginary = [Float](repeating: 0, count: n)
        var outReal = [Float](repeating: 0, count: n), outImaginary = [Float](repeating: 0, count: n)
        for frame in 0 ..< AccurateModel.frames {
            let r = real + frame * frameStride, i = imaginary + frame * frameStride
            for f in 0 ..< AccurateModel.bins {
                inReal[f] = r[f * binStride]
                inImaginary[f] = i[f * binStride]
            }
            // The bins above Nyquist mirror the ones under it, conjugated, so the inverse is real.
            for f in 1 ..< n / 2 {
                inReal[n - f] = inReal[f]
                inImaginary[n - f] = -inImaginary[f]
            }
            inImaginary[0] = 0
            inImaginary[n / 2] = 0
            vDSP_DFT_Execute(inverse, inReal, inImaginary, &outReal, &outImaginary)
            sum.withUnsafeMutableBufferPointer { s in
                vDSP_vadd(s.baseAddress! + frame * AccurateModel.hop, 1, outReal, 1, s.baseAddress! + frame * AccurateModel.hop, 1, vDSP_Length(n))
            }
        }
        let start = n / 2
        var out = [Float](repeating: 0, count: AccurateModel.window)
        for j in 0 ..< AccurateModel.window {
            let at = start + j
            // Frames that cover the sample: 4 in the middle, fewer at the ends.
            let first = at < n ? 0 : (at - n) / AccurateModel.hop + 1, last = min(AccurateModel.frames - 1, at / AccurateModel.hop)
            out[j] = sum[at] / Float(max(1, last - first + 1)) / 64
        }
        return out
    }
}

/// The accurate separation that runs now or ran last. Muskey and the process that separates share it as `job.json` in
/// the folder of the accurate stems, so the separation goes on after Muskey quits, and Muskey finds it again when it
/// opens.
struct AccurateJob: Codable, Equatable {
    enum State: String, Codable {
        /// `paused`: the process that separates ended before the song was done (a crash, the Mac restarted, the process
        /// was quit), and Resume goes on from the last window. Muskey never starts it again without being asked.
        case running, waiting, paused, done, failed, stopped
        var active: Bool { self == .running || self == .waiting }
        /// The separation holds the Mac's one place for a separation: it runs, or it is paused and can go on.
        var holds: Bool { active || self == .paused }
    }

    var path: String
    /// The cache file that the separation writes.
    var stems: String
    var name: String
    var state: State
    /// The song as the iPhone app names it, when the iPhone started the separation: its ID in the music folders, or the
    /// hash of the song that it sent.
    var song: String?
    var hash: String?
    /// The windows of the song, once the separation read its length, and the windows done.
    var windows = 0
    var done = 0
    var started: Date
    var updated: Date
    /// The seconds that a window took on average, after the first one, which also prepares the model for the GPU.
    var secondsPerWindow: Double?
    var pid: Int32?
    var error: String?
    /// Muskey showed how the separation ended.
    var seen = false

    static var url: URL { StemsCache.accurateFolder.appending(path: "job.json") }
    /// There while the live stems separate the song that plays, with the process ID of Muskey: the separation waits.
    static var liveURL: URL { StemsCache.accurateFolder.appending(path: "live") }
    /// Locked by the process that separates for as long as it runs.
    static var lockURL: URL { StemsCache.accurateFolder.appending(path: "worker.lock") }
    static let changed = Notification.Name("com.lowtechguys.Muskey.accurate")

    static func read() -> AccurateJob? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(AccurateJob.self, from: data)
    }

    func write() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: StemsCache.accurateFolder, withIntermediateDirectories: true)
        try? data.write(to: Self.url, options: .atomic)
    }

    /// Tells Muskey that the job changed, which it then reads again.
    static func post() {
        DistributedNotificationCenter.default().postNotificationName(changed, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// The process that separates runs: it holds the lock, which goes away with the process however it ends.
    static var workerRunning: Bool {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return true }
        flock(descriptor, LOCK_UN)
        return false
    }

    /// The files of a separation that didn't finish, which the next process goes on from.
    static func removeProgress(of stems: String) {
        try? FileManager.default.removeItem(atPath: stems + ".partial")
        try? FileManager.default.removeItem(atPath: stems + ".checkpoint")
    }
}

/// `Muskey --accurate-worker`: the process that separates the song of `job.json`. Muskey starts it and leaves it running
/// when it quits. It goes on from the last window that an earlier process finished, and quits when the song is done.
enum AccurateWorker {
    static func run() -> Int32 {
        try? FileManager.default.createDirectory(at: StemsCache.accurateFolder, withIntermediateDirectories: true)
        let lock = open(AccurateJob.lockURL.path, O_CREAT | O_RDWR, 0o644)
        // Another process separates already.
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { return 0 }
        guard var job = AccurateJob.read(), job.state.active else { return 0 }
        let path = job.path
        job.pid = getpid()
        job.updated = Date()
        job.write()
        AccurateJob.post()
        log.notice("accurate stems: separating \(path, privacy: .public) in process \(getpid())")
        // A song takes many minutes, and the Mac stays awake for it like for an export.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Accurate stem separation")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        func update(_ change: (inout AccurateJob) -> Void) {
            guard var now = AccurateJob.read(), now.path == path, now.state.active else { return }
            change(&now)
            now.updated = Date()
            now.write()
            AccurateJob.post()
        }
        let started = Date()
        do {
            let url = URL(fileURLWithPath: job.stems)
            try AccurateSeparation.build(path, to: url, resume: true, live: liveNow, going: {
                AccurateJob.read().map { $0.path == path && $0.state.active } ?? false
            }) { step in
                update { job in
                    job.windows = step.windows
                    job.done = step.done
                    job.state = step.waiting ? .waiting : .running
                    if let seconds = step.secondsPerWindow { job.secondsPerWindow = seconds }
                }
            }
            StemsCache.trimAccurate(keeping: url)
            update { job in
                job.state = .done
                job.done = job.windows
            }
            log.notice("accurate stems: done in \(String(format: "%.0f", Date().timeIntervalSince(started)), privacy: .public) s")
        } catch is CancellationError {
            // Muskey stopped it, and removes what it wrote.
            log.notice("accurate stems: stopped")
        } catch {
            log.error("accurate stems: failed: \(error.localizedDescription, privacy: .public)")
            update { job in
                job.state = .failed
                job.error = error.localizedDescription
            }
        }
        return 0
    }

    /// Muskey separates the song that plays with the live stems, and still runs.
    private static func liveNow() -> Bool {
        guard let text = try? String(contentsOf: AccurateJob.liveURL, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return false }
        return kill(pid, 0) == 0
    }
}

/// Muskey's side of the accurate separation: starts the process that separates, follows its job, pauses it when its
/// process ended early, resumes it and stops it. A separation that runs or ended while Muskey was closed is found at
/// launch by `attach`.
final class AccurateSeparation {
    static let shared = AccurateSeparation()

    /// The job as read last.
    private(set) var job: AccurateJob?
    /// The song separated last, which Retry separates again.
    private(set) var lastPath: String?
    /// The song separated now.
    var path: String? { job?.state.active == true ? job?.path : nil }
    var running: Bool { path != nil }
    /// The process that separated ended before the song was done, and Resume goes on from where it was.
    var paused: Bool { job?.state == .paused }
    /// The song that holds the Mac's one place for a separation: it is separated now, or paused.
    var heldPath: String? { job?.state.holds == true ? job?.path : nil }
    /// The part done, from 0 to 1.
    var fraction: Double {
        guard let job, job.windows > 0 else { return 0 }
        return Double(job.done) / Double(job.windows)
    }
    /// The seconds left, once the separation read the song's length.
    var secondsLeft: TimeInterval? {
        guard let job, job.state.active, job.windows > 0 else { return nil }
        return Double(job.windows - job.done) * (job.secondsPerWindow ?? Self.secondsPerWindow)
    }

    var progress: (Double) -> Void = { _ in }
    /// The separation paused, because its process ended before the song was done.
    var onPause: (AccurateJob) -> Void = { _ in }
    /// The song at the path has its accurate stems, or they couldn't be made: with the error, or a CancellationError once
    /// stopped.
    var onDone: (String, Error?) -> Void = { _, _ in }
    /// The live stems separate the song as it plays, which takes the GPU first.
    var live: () -> Bool = { false }

    private var timer: Timer?
    private var ticks = 0
    private var liveWritten = false
    private var spawned: pid_t?
    private var spawnedAt = Date.distantPast
    private var observer: NSObjectProtocol?

    /// Follows the separation that runs, or shows how one that ended while Muskey was closed ended. Once, at launch.
    func attach() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: AccurateJob.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        try? FileManager.default.removeItem(at: AccurateJob.liveURL)
        reload()
    }

    /// Writes the job and starts the process that separates. The phone's `song` or `hash` names the song for the iPhone app.
    /// A paused separation of the same song goes on instead, and one of another song holds the place until it is
    /// resumed or stopped.
    func start(_ path: String, name: String, song: String? = nil, hash: String? = nil) {
        if paused, job?.path == path { return resume() }
        guard heldPath == nil, let url = StemsCache.accurateURL(for: path) else { return }
        let now = Date()
        let job = AccurateJob(path: path, stems: url.path, name: name, state: .running, song: song, hash: hash, started: now, updated: now)
        AccurateJob.removeProgress(of: url.path)
        job.write()
        self.job = job
        lastPath = path
        log.notice("accurate stems: separating \(path, privacy: .public)")
        spawn()
        watch()
        progress(0)
    }

    /// Resume: the paused separation goes on from the last window that its process finished.
    func resume() {
        guard var job, job.state == .paused else { return }
        job.state = .running
        job.pid = nil
        job.updated = Date()
        job.write()
        self.job = job
        lastPath = job.path
        log.notice("accurate stems: resuming \(job.path, privacy: .public) at \(job.done) of \(job.windows)")
        spawn()
        watch()
        progress(fraction)
    }

    /// Stop: the separation ends, running or paused, and its progress is thrown away.
    func cancel() {
        guard var job, job.state.holds else { return }
        job.state = .stopped
        job.updated = Date()
        job.write()
        if AccurateJob.workerRunning, let pid = job.pid { kill(pid, SIGKILL) }
        // The process may write one more block before the signal lands.
        let stems = job.stems
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            AccurateJob.removeProgress(of: stems)
            self?.reap()
        }
        log.notice("accurate stems: stopped")
        finish(job)
    }

    /// Muskey quits: the separation goes on without it, and doesn't wait for the live stems of a Muskey that is gone.
    func detach() {
        try? FileManager.default.removeItem(at: AccurateJob.liveURL)
    }

    private func reload() {
        guard let read = AccurateJob.read() else {
            job = nil
            return stopWatching()
        }
        let before = job
        job = read
        lastPath = read.path
        if read.state.active {
            watch()
            if before == nil || before?.done != read.done || before?.state != read.state || before?.windows != read.windows { progress(fraction) }
        } else if read.state == .paused {
            stopWatching()
            if before?.state != .paused { onPause(read) }
        } else if !read.seen {
            finish(read)
        } else {
            stopWatching()
        }
    }

    private func finish(_ ended: AccurateJob) {
        var ended = ended
        ended.seen = true
        ended.write()
        job = ended
        stopWatching()
        if ended.state == .done, let seconds = ended.secondsPerWindow, ended.windows > 1 {
            UserDefaults.standard.set(seconds, forKey: Self.speedKey)
        }
        let error: Error? = switch ended.state {
        case .done: nil
        case .stopped: CancellationError()
        default: SaveError(message: ended.error ?? "The separation stopped")
        }
        onDone(ended.path, error)
    }

    private func watch() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
        syncLive(false)
        reap()
    }

    private func tick() {
        guard var job, job.state.active else { return stopWatching() }
        syncLive(live())
        reap()
        ticks += 1
        // The process takes its lock a moment after it starts.
        guard ticks % 5 == 0, Date().timeIntervalSince(spawnedAt) > 10, !AccurateJob.workerRunning else { return }
        if let read = AccurateJob.read(), !read.state.active || read.path != job.path { return reload() }
        // The process ended before the song was done: it crashed, the Mac restarted, or someone quit it. Muskey can't
        // tell these apart, so the separation waits for Resume, with its windows kept.
        job.state = .paused
        job.pid = nil
        job.updated = Date()
        job.write()
        AccurateJob.post()
        log.notice("accurate stems: the separation's process ended at \(job.done) of \(job.windows), paused")
        reload()
    }

    private func syncLive(_ now: Bool) {
        guard now != liveWritten else { return }
        liveWritten = now
        if now {
            try? "\(getpid())".write(to: AccurateJob.liveURL, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: AccurateJob.liveURL)
        }
    }

    /// Collects the exit of a process that this Muskey started.
    private func reap() {
        guard let pid = spawned else { return }
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) != 0 { spawned = nil }
    }

    /// Starts this app's executable as the process that separates, in a session of its own, so it outlives Muskey.
    private func spawn() {
        guard let executable = Bundle.main.executablePath else { return }
        var attributes = posix_spawnattr_t(nil as OpaquePointer?)
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        var actions = posix_spawn_file_actions_t(nil as OpaquePointer?)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var arguments = [executable, "--accurate-worker"]
        if let model = TestFlags.value("--accurate-model") { arguments += ["--accurate-model", model] }
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, &argv, environ)
        guard result == 0 else {
            log.error("accurate stems: the separation's process didn't start: \(String(cString: strerror(result)), privacy: .public)")
            return
        }
        spawned = pid
        spawnedAt = Date()
    }

    // MARK: Time

    private static let speedKey = "accurateSecondsPerWindow"
    /// The seconds of a window on a Mac with 24 GPU cores, as a first guess before this Mac separated a song.
    private static let firstGuess = 12.0
    private static let firstGuessCores = 24.0
    /// Loading the model and preparing it for the GPU, before the first window.
    static let startup: TimeInterval = 10

    /// The seconds that a window takes on this Mac: as the last song took it, or a first guess from the GPU's cores.
    static var secondsPerWindow: Double {
        let measured = UserDefaults.standard.double(forKey: speedKey)
        if measured > 0 { return measured }
        return firstGuess * firstGuessCores / Double(max(gpuCores ?? Int(firstGuessCores), 1))
    }

    /// The seconds of separation for each second of song, which the iPhone app multiplies by the song's length.
    static var secondsPerSecond: Double { secondsPerWindow / (Double(hop) / AccurateModel.sampleRate) }

    /// The seconds that a song of `seconds` takes, all of it.
    static func estimate(seconds: Double) -> TimeInterval {
        let frames = Int(seconds * AccurateModel.sampleRate)
        let windows = frames <= AccurateModel.window ? 1 : Int((Double(frames - AccurateModel.window) / Double(hop)).rounded(.up)) + 1
        return Double(windows) * secondsPerWindow + startup
    }

    /// "about 24 minutes", "about 1 hour 10 minutes": rounded up to the minute.
    static func describe(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        let hours = minutes / 60, rest = minutes % 60
        let restText = rest == 1 ? "1 minute" : "\(rest) minutes"
        if hours == 0 { return restText }
        let hoursText = hours == 1 ? "1 hour" : "\(hours) hours"
        return rest == 0 ? hoursText : "\(hoursText) \(restText)"
    }

    static var hop: Int { max(1, Int((Double(AccurateModel.window) * (1 - AccurateModel.overlap)).rounded())) }

    private static let gpuCores: Int? = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int
    }()

    // MARK: Separation

    /// How far a separation got, for the process's job.
    struct Step {
        var done: Int
        var windows: Int
        var waiting = false
        var secondsPerWindow: Double?
    }

    /// How well the stems rebuild the mix they come from, each at the volume that suits it best: the energy of the mix
    /// over what is left, in dB. The stems aren't simply added up, because the model can hear one guitar as both an
    /// acoustic and an electric one, and the sum of right stems then has that guitar twice.
    static func fit(of stems: [[[Float]]], to mix: [[Float]]) -> Double {
        let n = stems.count
        func product(_ a: [[Float]], _ b: [[Float]]) -> Double { zip(a, b).reduce(0) { $0 + Double(vDSP.dot($1.0, $1.1)) } }
        // The normal equations of the least squares, with a little added to the diagonal for the silent stems.
        var rows = (0 ..< n).map { i in (0 ..< n).map { product(stems[i], stems[$0]) } + [product(stems[i], mix)] }
        let energy = product(mix, mix), little = 1e-6 * (0 ..< n).reduce(0) { $0 + rows[$1][$1] } + 1e-12
        let products = rows
        for i in 0 ..< n { rows[i][i] += little }
        for i in 0 ..< n {
            for j in i + 1 ..< n {
                let share = rows[j][i] / rows[i][i]
                for k in i ... n { rows[j][k] -= share * rows[i][k] }
            }
        }
        var volumes = [Double](repeating: 0, count: n)
        for i in (0 ..< n).reversed() {
            volumes[i] = (rows[i][n] - (i + 1 ..< n).reduce(0) { $0 + rows[i][$1] * volumes[$1] }) / rows[i][i]
        }
        var left = energy
        for i in 0 ..< n {
            left -= 2 * volumes[i] * products[i][n]
            for j in 0 ..< n { left += volumes[i] * volumes[j] * products[i][j] }
        }
        return 10 * log10(energy / max(left, energy * 1e-12))
    }

    /// Reads the song a window at a time at 44 100 Hz, separates each window, and adds up the windows weighted by a
    /// Hann window that never goes under 0.01, divided by the weights that covered each sample. The samples before the
    /// next window's start are final, so they go to the file as soon as each window is done, with Other as what the
    /// twelve stems leave out of the song. After each window the sums that reach into the next windows are kept in a
    /// checkpoint, from which `resume` goes on. Waits between windows while `live` is true.
    static func build(_ path: String, to url: URL, resume: Bool = false, live: () -> Bool, going: () -> Bool,
                                  progress: (Step) -> Void) throws {
        let model = try AccurateModel(url: TestFlags.value("--accurate-model").map { URL(fileURLWithPath: $0) } ?? AccurateModel.url)
        let reader = try SongFileReader(URL(fileURLWithPath: path), rate: AccurateModel.sampleRate)
        let n = reader.frames
        guard n > 0 else { throw SaveError(message: "The song is empty") }
        let size = AccurateModel.window, padded = max(n, size)
        let hop = Self.hop
        var starts = Array(stride(from: 0, through: padded - size, by: hop))
        if let last = starts.last, last + size < padded { starts.append(padded - size) }

        let stems = Stem.accurate
        let checkpoint = AccurateCheckpoint(stems: url, frames: n, windows: starts.count, hop: hop)
        let saved = resume ? checkpoint.read(stems: AccurateModel.order.count) : nil
        let out = try StemsCacheFile(url: url, frames: n, stems: stems, resume: saved != nil)
        let weight = (0 ..< size).map { max(0.01, 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(size))) }
        // The song from `inputStart` on, and the weighted stems and weights from `flushed` on, in the model's order.
        var input: [[Float]] = [[], []], inputStart = 0, ended = false
        var sums = Array(repeating: Array(repeating: [Float](), count: 2), count: AccurateModel.order.count)
        var norm = [Float](), flushed = 0, first = 0
        let levels = LevelCounter(stems: stems)
        let slot = AccurateModel.order.map { stems.firstIndex(of: $0)! }
        let other = stems.firstIndex(of: .other)!

        func read(through end: Int) throws {
            while inputStart + input[0].count < end {
                guard !ended, let block = try reader.read() else {
                    ended = true
                    let missing = end - inputStart - input[0].count
                    input[0] += [Float](repeating: 0, count: missing)
                    input[1] += [Float](repeating: 0, count: missing)
                    return
                }
                input[0] += block[0]
                input[1] += block[1]
            }
        }

        /// Reads the song up to `frame` and lets it go, for a separation that goes on from a checkpoint.
        func skip(to frame: Int) throws {
            while inputStart + input[0].count < frame {
                guard let block = try reader.read() else {
                    ended = true
                    break
                }
                input[0] += block[0]
                input[1] += block[1]
                let drop = min(input[0].count, frame - inputStart)
                input[0].removeFirst(drop)
                input[1].removeFirst(drop)
                inputStart += drop
            }
        }

        /// Some builds of the model for the GPU give wrong stems every time, without an error, and no volumes of wrong
        /// stems come close to the window. So a window that the stems rebuild less than 5 dB over what is left stops the
        /// separation. A nearly silent window can be rebuilt from anything.
        func check(_ window: [[[Float]]], against input: [[Float]], at: Int) throws {
            let mix = input.map { Array($0[at ..< at + size]) }
            guard mix.reduce(0, { $0 + vDSP.sumOfSquares($1) }) / Float(size * 2) >= 1e-6 else { return }
            let over = fit(of: window, to: mix)
            guard over >= 5 else {
                log.error("accurate stems: the stems rebuild a window only \(String(format: "%.1f", over), privacy: .public) dB over what is left")
                throw SaveError(message: "The accurate separation model gives wrong stems on this Mac")
            }
        }

        /// Writes the final samples up to `end`, and the song under them, then lets them go.
        func flush(to end: Int) throws {
            let count = min(end, n) - flushed
            guard count > 0 else { return }
            var block = Array(repeating: Array(repeating: [Float](repeating: 0, count: count), count: 2), count: stems.count)
            var divisor = Array(norm[0 ..< count])
            var least: Float = 1e-8
            vDSP_vthr(divisor, 1, &least, &divisor, 1, vDSP_Length(count))
            let mix = (0 ..< 2).map { c in Array(input[c][(flushed - inputStart) ..< (flushed - inputStart + count)]) }
            for c in 0 ..< 2 {
                var rest = mix[c]
                for k in AccurateModel.order.indices {
                    let samples = vDSP.divide(sums[k][c][0 ..< count], divisor)
                    vDSP.subtract(rest, samples, result: &rest)
                    block[slot[k]][c] = samples
                }
                block[other][c] = rest
            }
            levels.add(block, mix: mix)
            try out.write(block, at: flushed)
            for k in sums.indices { for c in 0 ..< 2 { sums[k][c].removeFirst(count) } }
            norm.removeFirst(count)
            flushed += count
        }

        do {
            if let saved, out.resumed {
                first = saved.done
                flushed = saved.flushed
                norm = saved.norm
                sums = saved.sums
                levels.state = saved.levels
                try skip(to: flushed)
                log.notice("accurate stems: going on from window \(first + 1) of \(starts.count)")
            } else {
                checkpoint.remove()
            }
            progress(Step(done: first, windows: starts.count))
            var timings: [Double] = []
            for w in first ..< starts.count {
                let start = starts[w]
                guard going() else { throw CancellationError() }
                // The live stems keep the GPU while they separate a song as it plays.
                var waited = false
                while live() {
                    guard going() else { throw CancellationError() }
                    if !waited { progress(Step(done: w, windows: starts.count, waiting: true)) }
                    waited = true
                    Thread.sleep(forTimeInterval: 0.5)
                }
                let began = Date()
                try read(through: start + size)
                // The song before this window is in the file, and isn't read again.
                let drop = min(input[0].count, max(0, min(start, flushed) - inputStart))
                if drop > 0 {
                    input[0].removeFirst(drop)
                    input[1].removeFirst(drop)
                    inputStart += drop
                }
                let at = start - inputStart
                let window = try input[0].withUnsafeBufferPointer { l in
                    try input[1].withUnsafeBufferPointer { r in try model.separate(l.baseAddress! + at, r.baseAddress! + at) }
                }
                try check(window, against: input, at: at)
                // The sums reach the end of this window.
                let reach = start + size - flushed
                if norm.count < reach {
                    let more = reach - norm.count
                    norm += [Float](repeating: 0, count: more)
                    for k in sums.indices { for c in 0 ..< 2 { sums[k][c] += [Float](repeating: 0, count: more) } }
                }
                let offset = start - flushed
                for k in window.indices {
                    for c in 0 ..< 2 {
                        sums[k][c].withUnsafeMutableBufferPointer { s in
                            vDSP_vma(window[k][c], 1, weight, 1, s.baseAddress! + offset, 1, s.baseAddress! + offset, 1, vDSP_Length(size))
                        }
                    }
                }
                norm.withUnsafeMutableBufferPointer { s in
                    vDSP_vadd(s.baseAddress! + offset, 1, weight, 1, s.baseAddress! + offset, 1, vDSP_Length(size))
                }
                try flush(to: w + 1 < starts.count ? starts[w + 1] : padded)
                if w + 1 < starts.count {
                    try checkpoint.write(AccurateCheckpoint.Saved(done: w + 1, flushed: flushed, norm: norm, sums: sums, levels: levels.state))
                }
                timings.append(Date().timeIntervalSince(began))
                // The first window also prepares the model for the GPU.
                let average = timings.count > 1 ? timings.dropFirst().reduce(0, +) / Double(timings.count - 1) : nil
                progress(Step(done: w + 1, windows: starts.count, secondsPerWindow: average))
            }
            let (loudness, audible) = levels.result()
            try out.writeLevels(loudness, audible: audible)
            try out.finish()
            checkpoint.remove()
        } catch {
            out.discard()
            checkpoint.remove()
            throw error
        }
    }
}

/// Where a separation got to after a window: the sums and weights that reach into the next windows and the levels
/// counted so far, next to the partial cache file. Another process goes on from the next window with them.
struct AccurateCheckpoint {
    struct Saved {
        var done: Int
        var flushed: Int
        var norm: [Float]
        var sums: [[[Float]]]
        var levels: [Double]
    }

    let url: URL
    let frames: Int
    let windows: Int
    let hop: Int
    private static let magic: Int64 = 0x3150_4B43_4153_4B4D // "MKSACKP1"

    init(stems: URL, frames: Int, windows: Int, hop: Int) {
        url = URL(fileURLWithPath: stems.path + ".checkpoint")
        self.frames = frames
        self.windows = windows
        self.hop = hop
    }

    func write(_ saved: Saved) throws {
        let count = saved.norm.count
        var data = Data(capacity: 64 + count * 4 * (1 + saved.sums.count * 2) + saved.levels.count * 8)
        for number in [Self.magic, Int64(frames), Int64(windows), Int64(hop), Int64(saved.done), Int64(saved.flushed), Int64(count),
                       Int64(saved.levels.count)] {
            withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) }
        }
        saved.norm.withUnsafeBytes { data.append(contentsOf: $0) }
        for stem in saved.sums {
            for channel in stem {
                guard channel.count == count else { throw SaveError(message: "The separation's sums don't line up") }
                channel.withUnsafeBytes { data.append(contentsOf: $0) }
            }
        }
        saved.levels.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url, options: .atomic)
    }

    /// The checkpoint of this song, model and window layout, or nil.
    func read(stems: Int) -> Saved? {
        guard let data = try? Data(contentsOf: url), data.count >= 64 else { return nil }
        let head = (0 ..< 8).map { i in data.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(fromByteOffset: i * 8, as: Int64.self)) } }
        guard head[0] == Self.magic, head[1] == frames, head[2] == windows, head[3] == hop, head[4] > 0, head[4] < windows else { return nil }
        let count = Int(head[6]), levelCount = Int(head[7])
        guard count >= 0, levelCount >= 0, data.count == 64 + count * 4 * (1 + stems * 2) + levelCount * 8 else { return nil }
        func floats(at offset: Int) -> [Float] {
            data.withUnsafeBytes { raw in
                (0 ..< count).map { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset + $0 * 4, as: UInt32.self))) }
            }
        }
        var at = 64
        let norm = floats(at: at)
        at += count * 4
        var sums: [[[Float]]] = []
        for _ in 0 ..< stems {
            var channels: [[Float]] = []
            for _ in 0 ..< 2 {
                channels.append(floats(at: at))
                at += count * 4
            }
            sums.append(channels)
        }
        let levels = data.withUnsafeBytes { raw in
            (0 ..< levelCount).map { Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: at + $0 * 8, as: UInt64.self))) }
        }
        return Saved(done: Int(head[4]), flushed: Int(head[5]), norm: norm, sums: sums, levels: levels)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// How loud each stem is over the whole song next to the song, and for how many seconds it is within 20 dB of it, a
/// second at a time. A stem that the model fills with a little of the others stays more than 20 dB under the song
/// nearly everywhere, so the seconds tell an instrument that plays from one that only leaks.
private final class LevelCounter {
    private let stems: [Stem]
    private var energy: [Double], mixEnergy = 0.0
    private var second: [Double], mixSecond = 0.0, filled = 0
    private var audible: [Double]
    private let length = Int(AccurateModel.sampleRate)

    init(stems: [Stem]) {
        self.stems = stems
        energy = Array(repeating: 0, count: stems.count)
        second = energy
        audible = energy
    }

    /// A block of the song: each stem's channels in `stems` order, and the song's channels.
    func add(_ block: [[[Float]]], mix: [[Float]]) {
        var i = 0
        let count = mix[0].count
        while i < count {
            let n = min(count - i, length - filled)
            for c in 0 ..< 2 {
                let m = Double(vDSP.sumOfSquares(mix[c][i ..< i + n]))
                mixEnergy += m
                mixSecond += m
                for s in stems.indices {
                    let e = Double(vDSP.sumOfSquares(block[s][c][i ..< i + n]))
                    energy[s] += e
                    second[s] += e
                }
            }
            filled += n
            i += n
            if filled == length { close() }
        }
    }

    private func close() {
        // A second that is nearly silent in the song counts for no stem.
        if mixSecond > Double(length * 2) * 1e-6 {
            for s in stems.indices where second[s] > mixSecond * 0.01 { audible[s] += 1 }
        }
        mixSecond = 0
        second = Array(repeating: 0, count: stems.count)
        filled = 0
    }

    /// The sums so far, for a checkpoint.
    var state: [Double] {
        get { energy + [mixEnergy] + second + [mixSecond, Double(filled)] + audible }
        set {
            let n = stems.count
            guard newValue.count == n * 3 + 3 else { return }
            energy = Array(newValue[0 ..< n])
            mixEnergy = newValue[n]
            second = Array(newValue[n + 1 ..< 2 * n + 1])
            mixSecond = newValue[2 * n + 1]
            filled = Int(newValue[2 * n + 2])
            audible = Array(newValue[2 * n + 3 ..< 3 * n + 3])
        }
    }

    func result() -> ([Stem: Float], [Stem: Float]) {
        var levels: [Stem: Float] = [:], seconds: [Stem: Float] = [:]
        for (s, stem) in stems.enumerated() {
            levels[stem] = mixEnergy > 0 && energy[s] > 0 ? Float(10 * log10(energy[s] / mixEnergy)) : -120
            seconds[stem] = Float(audible[s])
        }
        return (levels, seconds)
    }
}

/// `--accurate-stems PATH` separates a song with the accurate model into its cache the way Run More Accurate Stem
/// Separation does, prints how long each window took and the level of each stem, writes the stems as WAVs to the folder
/// that `--accurate-out` names, and quits.
enum AccurateStemsTest {
    static func run(_ path: String) {
        DispatchQueue.global().async {
            do {
                guard let url = StemsCache.accurateURL(for: path) else { throw SaveError(message: "The song can't be read") }
                let started = Date()
                var last = -1
                try AccurateSeparation.build(path, to: url, resume: TestFlags.has("--accurate-resume"), live: { false }, going: { true }) { step in
                    let percent = Int(Double(step.done) / Double(max(step.windows, 1)) * 100)
                    guard percent != last else { return }
                    last = percent
                    print(String(format: "%d%% after %.0f s", percent, Date().timeIntervalSince(started)))
                }
                print(String(format: "separated in %.1f s", Date().timeIntervalSince(started)))
                let cache = try StemsCache(url: url)
                for stem in cache.held {
                    print(String(format: "%@: %.1f dB under the song, audible for %.0f s", stem.name, -(cache.levels[stem] ?? -120), cache.audible[stem] ?? 0))
                }
                print("shown: \(AppDelegate.audibleStems(cache).map(\.name).joined(separator: ", "))")
                if let folder = TestFlags.value("--accurate-out") {
                    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    for stem in cache.held {
                        var samples = [Float](repeating: 0, count: cache.frames * 2)
                        samples.withUnsafeMutableBufferPointer { cache.copy([stem.rawValue * 2, stem.rawValue * 2 + 1], from: 0, count: cache.frames, into: $0.baseAddress!) }
                        try writeWAV(samples, frames: cache.frames, to: URL(fileURLWithPath: folder).appending(path: "\(stem.name.lowercased()).wav"))
                    }
                }
                exit(0)
            } catch {
                print("accurate stems failed: \(error)")
                exit(1)
            }
        }
    }

    /// Two planes, left then right, as a 32-bit float WAV at 44 100 Hz.
    private static func writeWAV(_ planes: [Float], frames: Int, to url: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AccurateModel.sampleRate, channels: 2, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { throw SaveError(message: "The stems can't be written") }
        buffer.frameLength = AVAudioFrameCount(frames)
        planes.withUnsafeBufferPointer { p in
            buffer.floatChannelData![0].update(from: p.baseAddress!, count: frames)
            buffer.floatChannelData![1].update(from: p.baseAddress! + frames, count: frames)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
}

/// The check that tells right stems of the accurate model from wrong ones, for `--selftest`.
enum AccurateFitSelfTest {
    static func run(report: (Bool, String) -> Void) {
        var random = SystemRandomNumberGenerator()
        func part(_ level: Float) -> [[Float]] {
            (0 ..< 2).map { _ in (0 ..< 8192).map { _ in level * Float.random(in: -1 ... 1, using: &random) } }
        }
        func sum(_ parts: [[[Float]]]) -> [[Float]] {
            parts.dropFirst().reduce(parts[0]) { zip($0, $1).map { vDSP.add($0, $1) } }
        }
        let drums = part(0.1), guitar = part(0.4), silence = part(0), rest = part(0.02)
        let mix = sum([drums, guitar, rest])
        let twice = AccurateSeparation.fit(of: [drums, guitar, guitar.map { vDSP.multiply(0.9, $0) }, silence], to: mix)
        report(twice > 20, String(format: "accurate stems: one guitar in two stems rebuilds the song (%.1f dB)", twice))
        let missing = AccurateSeparation.fit(of: [drums, silence, silence], to: mix)
        let wrong = AccurateSeparation.fit(of: (0 ..< 12).map { _ in part(0.2) }, to: mix)
        report(missing < 5 && wrong < 5, String(format: "accurate stems: wrong stems don't rebuild the song (%.1f and %.1f dB)", missing, wrong))
    }
}

/// `--accurate-dsp-check DIR` compares the STFT and the inverse STFT with DeFormer's, on one window that DIR holds as
/// raw floats: `wav_in.bin` [2, 176400], `spec_in.bin` [1, 4, 2049, 174], `spec_out.bin` [12, 4, 2049, 174] and
/// `wav_out.bin` [12, 2, 176400]. Prints how far under each reference the difference is, and quits.
enum AccurateDSPCheck {
    static func run(_ folder: String) {
        func load(_ name: String) -> [Float] {
            let data = (try? Data(contentsOf: URL(fileURLWithPath: folder).appending(path: name))) ?? Data()
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        func snr(_ a: [Float], _ b: [Float]) -> Double {
            let error = zip(a, b).reduce(0.0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) }
            let power = b.reduce(0.0) { $0 + Double($1 * $1) }
            return 10 * log10(power / max(error, 1e-30))
        }
        let dsp = AccurateDSP()
        let n = AccurateModel.window, bins = AccurateModel.bins, frames = AccurateModel.frames
        let wavIn = load("wav_in.bin"), specIn = load("spec_in.bin"), specOut = load("spec_out.bin"), wavOut = load("wav_out.bin")
        guard wavIn.count == 2 * n, specIn.count == 4 * bins * frames, specOut.count == 12 * 4 * bins * frames, wavOut.count == 12 * 2 * n else {
            print("wrong sizes: \(wavIn.count) \(specIn.count) \(specOut.count) \(wavOut.count)")
            exit(1)
        }
        var spec = [Float](repeating: 0, count: 4 * bins * frames)
        spec.withUnsafeMutableBufferPointer { out in
            wavIn.withUnsafeBufferPointer { input in
                for c in 0 ..< 2 {
                    dsp.spectrogram(input.baseAddress! + c * n, into: out.baseAddress! + c * 2 * bins * frames, imaginaryOffset: bins * frames, binStride: frames, frameStride: 1)
                }
            }
        }
        print(String(format: "STFT: %.1f dB under the reference", snr(spec, specIn)))
        var worst = Double.infinity
        specOut.withUnsafeBufferPointer { p in
            for k in 0 ..< 12 {
                for c in 0 ..< 2 {
                    let base = p.baseAddress! + k * 4 * bins * frames + c * 2 * bins * frames
                    let wave = dsp.signal(real: base, imaginary: base + bins * frames, binStride: frames, frameStride: 1)
                    let reference = Array(wavOut[(k * 2 + c) * n ..< (k * 2 + c + 1) * n])
                    worst = min(worst, snr(wave, reference))
                }
            }
        }
        print(String(format: "inverse STFT: %.1f dB under the reference at worst", worst))
        exit(0)
    }
}
