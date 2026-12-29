import Accelerate
import Foundation
import Network
import os

/// Self-tests of the stems that Muskey Player plays itself, for `--selftest`: the mixer in its tap, on tones of known
/// loudness, and the parts that a song is separated in when it starts from the place that plays.
enum PlayerStemsTest {
    static func run(_ report: (Bool, String) -> Void) {
        plans(report)
        let folder = FileManager.default.temporaryDirectory.appending(path: "muskey-player-stems-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try seams(report, in: folder)
            for rate in [44100.0, 48000] { try mixes(report, rate: rate, in: folder) }
        } catch {
            report(false, "player stems     \(error)")
        }
    }

    private static func plans(_ report: (Bool, String) -> Void) {
        let second = Int(StemsCache.rate)
        var plan = StemsPlan(frames: 200 * second)
        let whole = plan.next(at: nil), middle = plan.next(at: 60 * second), early = plan.next(at: 2 * second)
        report(whole == 0 ..< 200 * second && middle == 60 * second ..< 200 * second && early == 0 ..< 200 * second,
               "player stems     the separation starts at the place that plays, or at the song's start near it")
        plan.add(60 * second ..< 90 * second)
        let on = plan.leaves(90 * second, end: 200 * second, for: 100 * second), away = plan.leaves(90 * second, end: 200 * second, for: 150 * second)
        let held = plan.leaves(90 * second, end: 200 * second, for: 70 * second), back = plan.leaves(90 * second, end: 200 * second, for: 10 * second)
        report(!on && away && !held && back, "player stems     a seek moves the separation only to a place that it doesn't reach soon")
        plan.add(150 * second ..< 200 * second)
        let next = plan.next(at: 100 * second), rest = plan.next(at: 160 * second)
        report(next == 100 * second ..< 150 * second && rest == 0 ..< 60 * second, "player stems     what is left comes after it")
        plan.add(90 * second ..< 150 * second)
        plan.add(0 ..< 60 * second)
        report(plan.done && plan.next(at: 5 * second) == nil && plan.ready.count == 1, "player stems     the parts join into the whole song")
    }

    /// The later part of a song written first, and the one before it after, whose stems differ a little.
    private static func seams(_ report: (Bool, String) -> Void, in folder: URL) throws {
        let frames = 40000, seam = 2000
        func block(_ value: Float, _ count: Int) -> [[[Float]]] {
            Array(repeating: Array(repeating: [Float](repeating: value, count: count), count: 2), count: Stem.live.count)
        }
        let file = try StemsCacheFile(url: folder.appending(path: "seams.stems"), frames: frames)
        try file.write(block(0.5, 25000), at: 15000, part: 20000 ..< 40000, seam: seam, joinsBefore: false, joinsAfter: false)
        try file.write(block(0.3, 30000), at: 0, part: 0 ..< 20000, seam: seam, joinsBefore: false, joinsAfter: true)
        try file.finish()
        let cache = try StemsCache(url: folder.appending(path: "seams.stems"))
        var out = [Float](repeating: 0, count: frames)
        out.withUnsafeMutableBufferPointer { cache.copy([3], from: 0, count: frames, into: $0.baseAddress!) }
        let steepest = zip(out, out.dropFirst()).map { abs($1 - $0) }.max() ?? 1
        let right = abs(out[19999] - 0.3) < 0.001 && abs(out[21000] - 0.4) < 0.001 && abs(out[22001] - 0.5) < 0.001
        report(right && steepest < 0.001, String(format: "player stems     two parts of a song fade into each other, %.3f %.3f %.3f", out[19999], out[21000], out[22001]))
    }

    private static func mixes(_ report: (Bool, String) -> Void, rate: Double, in folder: URL) throws {
        let frames = Int(StemsCache.rate * 20), name = "at \(Int(rate / 1000)) kHz"
        /// Two stems with a tone each, and the song that they add up to.
        func tone(_ stem: Int, _ t: Double) -> Float { t < 0 || t >= 20 ? 0 : Float(0.4 * sin(2 * .pi * (stem == 0 ? 440 : 1700) * t)) }
        var samples = [Int16](repeating: 0, count: 8 + frames * 4)
        for i in 0 ..< frames {
            for stem in 0 ..< 2 { for c in 0 ..< 2 { samples[8 + (stem * 2 + c) * frames + i] = Int16(tone(stem, Double(i) / StemsCache.rate) * 16383) } }
        }
        let url = folder.appending(path: "tones-\(Int(rate))")
        try samples.withUnsafeBytes { try Data($0).write(to: url) }
        var request = StemsRequest(path: "/song", file: url.path, offset: 16, frames: frames, rate: StemsCache.rate, scale: 1 / 16383, gains: [1, 1], fade: 0.02,
                                   ready: [[0, frames]])
        guard let file = StemsFile(request) else { return report(false, "player stems     the file can't be mapped") }
        let mixer = StemsMixer(), size = 4096
        mixer.prepare(rate: rate, maxFrames: size)
        var at = 2.0
        /// Plays buffers of the song from where it is, and gives the loudness of each tone at the end, the highest peak and the steepest
        /// step from one sample to the next.
        func play(_ buffers: Int) -> (low: Float, high: Float, peak: Float, step: Float) {
            var left = [Float](repeating: 0, count: size), right = left, last: Float?
            var peak: Float = 0, step: Float = 0
            for _ in 0 ..< buffers {
                for i in 0 ..< size {
                    let t = at + Double(i) / rate
                    left[i] = tone(0, t) + tone(1, t)
                    right[i] = left[i]
                }
                left.withUnsafeMutableBufferPointer { l in
                    right.withUnsafeMutableBufferPointer { r in mixer.process([l.baseAddress!, r.baseAddress!], count: size, at: at) }
                }
                for value in left {
                    peak = max(peak, abs(value))
                    if let last { step = max(step, abs(value - last)) }
                    last = value
                }
                at += Double(size) / rate
            }
            /// The amplitude of a tone in the last buffer.
            func loud(_ hz: Double) -> Float {
                var a = 0.0, b = 0.0
                for i in 0 ..< size {
                    let window = 1 - cos(2 * .pi * (Double(i) + 0.5) / Double(size)), t = Double(i) / rate
                    a += Double(left[i]) * window * cos(2 * .pi * hz * t)
                    b += Double(left[i]) * window * sin(2 * .pi * hz * t)
                }
                return Float(hypot(a, b) * 2 / Double(size))
            }
            return (loud(440), loud(1700), peak, step)
        }
        func near(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 0.004 }
        // No sample of the two tones is further from the next than this.
        let steepest = Float(0.4 * 2 * .pi * (440 + 1700) / rate) * 1.02

        _ = play(2)
        mixer.play(request, from: file)
        let whole = play(3)
        request.gains = [0, 1]
        mixer.play(request, from: file)
        let muted = play(4)
        report(near(whole.low, 0.4) && near(whole.high, 0.4) && muted.low < 0.002 && near(muted.high, 0.4) && muted.step < steepest,
               String(format: "player stems     \(name), a muted stem is gone and the other plays on (%.4f, %.4f), with no click", muted.low, muted.high))
        request.gains = [0.5, 1]
        request.fade = 0.45
        mixer.play(request, from: file)
        let early = play(1), late = play(6)
        report(early.low < 0.2 && near(late.low, 0.2) && near(late.high, 0.4), String(format: "player stems     \(name), a stem fades in over 0.45 s to half its volume (%.3f, then %.3f)", early.low, late.low))
        request.gains = [1.5, 1.5]
        request.fade = 0.02
        mixer.play(request, from: file)
        _ = play(1)
        let loud = play(6)
        report(loud.peak <= StemsMixer.ceiling + 0.0001, String(format: "player stems     \(name), louder stems stay under full scale (%.3f)", loud.peak))

        request.gains = [0, 1]
        request.ready = [[0, Int(StemsCache.rate * 8)]]
        mixer.play(request, from: file)
        _ = play(3)
        at = 15
        let missing = play(3)
        at = 3
        let back = play(1)
        report(near(missing.low, 0.4) && near(missing.high, 0.4) && back.low < 0.002 && near(back.high, 0.4),
               String(format: "player stems     \(name), a seek to a part without stems plays the song (%.3f), and one back mutes at once (%.3f)", missing.low, back.low))
        at = 7
        let over = play(16)
        report(near(over.low, 0.4) && over.step < steepest, String(format: "player stems     \(name), the song comes back before the stems run out (%.3f)", over.low))
        at = 4
        _ = play(1)
        mixer.play(nil, from: nil)
        let off = play(4)
        report(near(off.low, 0.4) && near(off.high, 0.4) && off.step < steepest, "player stems     \(name), the song plays as it is again, with no click")
    }

    /// `--stems-parts FILE` separates a song into a temporary file as for Muskey Player: from a third of the song on, with
    /// a move to its start in the middle of it. It prints when the stems of each place were there, and how far they are
    /// from the ones of a separation in one go.
    static func runFile(_ path: String) -> Int32 {
        let folder = FileManager.default.temporaryDirectory.appending(path: "muskey-stems-parts-\(getpid())")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let audio = try SongRender.read(URL(fileURLWithPath: path)), third = audio.seconds / 3
            StemModel.warmUp()
            while !StemModel.prepared { Thread.sleep(forTimeInterval: 0.05) }
            var began = Date(), place = third, first: Double?, second: Double?
            let parts = folder.appending(path: "parts.stems"), whole = folder.appending(path: "whole.stems")
            try StemsCacheBuilder.build(path, to: parts, place: { place }, live: { false }, grown: { part in
                let held = part.ready.contains { $0.contains(Int((place + 1) * StemsCache.rate)) }
                if held, first == nil {
                    first = Date().timeIntervalSince(began)
                    place = 0
                    began = Date()
                } else if held, first != nil, second == nil {
                    second = Date().timeIntervalSince(began)
                }
            }) { true }
            began = Date()
            try StemsCacheBuilder.build(path, to: whole, live: { false }) { true }
            print(String(format: "%.1f s of song, the first stems after %.2f s, and after %.2f s at its start, all of them in one go in %.1f s", audio.seconds, first ?? -1, second ?? -1,
                         Date().timeIntervalSince(began)))
            let a = try StemsCache(url: parts), b = try StemsCache(url: whole), block = Int(StemsCache.rate), planes = Array(0 ..< StemsCache.planes)
            var worst = (at: 0, db: -200.0), sums: [Double] = []
            var one = [Float](repeating: 0, count: block * planes.count), two = one
            for from in stride(from: 0, to: a.frames - block, by: block) {
                one.withUnsafeMutableBufferPointer { a.copy(planes, from: from, count: block, into: $0.baseAddress!) }
                two.withUnsafeMutableBufferPointer { b.copy(planes, from: from, count: block, into: $0.baseAddress!) }
                let db = 10 * log10(Double(vDSP.sumOfSquares(vDSP.subtract(one, two))) / max(1e-9, Double(vDSP.sumOfSquares(two))) + 1e-12)
                sums.append(db)
                if db > worst.db { worst = (from / block, db) }
            }
            print(String(format: "the stems differ by %.0f dB in the middle second and %.0f dB at most, at %d s", sums.sorted()[sums.count / 2], worst.db, worst.at))
            return first != nil && second != nil && worst.db < -8 ? 0 : 1
        } catch {
            print("stems parts failed: \(error)")
            return 1
        }
    }
}

/// A phone for `--player-stems`: a connection to this Mac that takes the sound of `WebStream` as the web remote does.
final class PhoneStandIn: @unchecked Sendable {
    private let queue = DispatchQueue(label: "muskey.test.phone")
    private let listener: NWListener
    private var ends: [NWConnection] = []
    private let heard = OSAllocatedUnfairLock(initialState: Data())

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [self] connection in
            ends.append(connection)
            connection.start(queue: queue)
            _ = WebStream.shared.add(WebSink(connection: connection, queue: queue, onClose: {}))
        }
        listener.stateUpdateHandler = { [self] state in
            guard case .ready = state, let port = listener.port else { return }
            let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
            ends.append(connection)
            connection.start(queue: queue)
            take(from: connection)
        }
        listener.start(queue: queue)
    }

    private func take(from connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self, let data, !done, error == nil else { return }
            heard.withLock { $0.append(data) }
            take(from: connection)
        }
    }

    /// The seconds of sound that arrived over `seconds`, and its loudest sample.
    func listen(_ seconds: Double) async -> (seconds: Double, peak: Double) {
        heard.withLock { $0 = Data() }
        let began = Date()
        try? await Task.sleep(for: .seconds(seconds))
        let data = heard.withLock { $0 }, slept = Date().timeIntervalSince(began)
        let peak = data.withUnsafeBytes { $0.bindMemory(to: Int16.self).reduce(0) { max($0, abs(Int($1))) } }
        return (Double(data.count) / 4 / WebStream.shared.rate * seconds / slept, Double(peak) / 32767)
    }

    func hangUp() {
        queue.async { [self] in
            for end in ends { end.cancel() }
            listener.cancel()
        }
    }
}
