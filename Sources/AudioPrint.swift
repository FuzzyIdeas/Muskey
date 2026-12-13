import Accelerate
import Foundation

/// A fingerprint of a recording, for telling whether two song files hold the same recording when their bytes differ: an
/// AAC and an MP3 of one master, two downloads at different bitrates, a copy with an encoder delay of a few dozen
/// milliseconds. The song is read as mono at 5512.5 Hz, in frames of 2048 samples (0.37 s) every 256 samples (46 ms).
/// Each frame keeps 32 bits and a loudness: the energies of 33 bands between 300 and 2000 Hz, spaced a semitone apart,
/// are taken as logarithms, the song's average for each band is subtracted, and bit m says whether band m is stronger
/// than band m + 1 against that average. The bits stay the same through lossy encoding and a change of volume, and
/// change with the notes, the arrangement and the tuning.
///
/// Two fingerprints are compared aligned from the start, within 1.6 s either way, and count as the same recording only
/// when the bits agree along the whole song and so does the loudness, so a different intro, a live take, another edit,
/// a fade or a slight change of tempo or pitch keeps them apart.
struct AudioPrint: Sendable {
    static let rate = 5512.5
    static let frameLength = 2048
    static let hop = 256
    static let bands = 33
    static let lowHz = 300.0
    static let highHz = 2000.0
    /// Seconds between two frames.
    static var step: Double { Double(hop) / rate }

    /// One word for each frame.
    var bits: [UInt32]
    /// The loudness of each frame, in half decibels above -127.5 dB.
    var level: [UInt8]
    /// The length of the song.
    var seconds: Double

    var frames: Int { bits.count }

    // MARK: Reading

    /// Decodes the whole song and fingerprints it. Throws when the file can't be decoded.
    static func read(_ url: URL) throws -> AudioPrint {
        let reader = try SongFileReader(url, rate: rate)
        var mono: [Float] = []
        mono.reserveCapacity(reader.frames + 4096)
        while let block = try reader.read() {
            let n = block[0].count
            guard n > 0 else { continue }
            var mixed = [Float](repeating: 0, count: n)
            vDSP.add(block[0], block[1], result: &mixed)
            vDSP.multiply(0.5, mixed, result: &mixed)
            mono += mixed
        }
        return of(mono, seconds: reader.seconds)
    }

    /// The fingerprint of mono samples at `rate`.
    static func of(_ samples: [Float], seconds: Double) -> AudioPrint {
        let n = frameLength
        let count = samples.count >= n ? (samples.count - n) / hop + 1 : 0
        guard count > 0, let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(n), .FORWARD) else {
            return AudioPrint(bits: [], level: [], seconds: seconds)
        }
        defer { vDSP_DFT_DestroySetup(setup) }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        let binHz = rate / Double(n)
        let edges = (0 ... bands).map { k in Int((lowHz * pow(highHz / lowHz, Double(k) / Double(bands)) / binHz).rounded()) }

        var logs = [Float](repeating: 0, count: count * bands)
        var level = [UInt8](repeating: 0, count: count)
        var windowed = [Float](repeating: 0, count: n)
        var inReal = [Float](repeating: 0, count: n / 2)
        var inImag = [Float](repeating: 0, count: n / 2)
        var outReal = [Float](repeating: 0, count: n / 2)
        var outImag = [Float](repeating: 0, count: n / 2)
        var power = [Float](repeating: 0, count: n / 2)
        samples.withUnsafeBufferPointer { all in
            for i in 0 ..< count {
                let frame = UnsafeBufferPointer(rebasing: all[i * hop ..< i * hop + n])
                let meanSquare = Double(vDSP.meanSquare(frame))
                let db = 10 * log10(meanSquare + 1e-13)
                level[i] = UInt8(max(0, min(255, ((db + 127.5) * 2).rounded())))

                vDSP.multiply(frame, window, result: &windowed)
                // The real input as even and odd samples, which the real DFT takes as one complex input of half the length.
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { complex in
                        inReal.withUnsafeMutableBufferPointer { re in
                            inImag.withUnsafeMutableBufferPointer { im in
                                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                                vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(n / 2))
                            }
                        }
                    }
                }
                vDSP_DFT_Execute(setup, inReal, inImag, &outReal, &outImag)
                outReal.withUnsafeMutableBufferPointer { re in
                    outImag.withUnsafeMutableBufferPointer { im in
                        let split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                        vDSP.squareMagnitudes(split, result: &power)
                    }
                }
                for b in 0 ..< bands {
                    let low = edges[b], high = max(edges[b + 1], low + 1)
                    var sum: Float = 0
                    for k in low ..< high { sum += power[k] }
                    logs[i * bands + b] = log10(sum + 1e-9)
                }
            }
        }
        // The song's average of each band, which takes out the colour of the master and of the encoder.
        var mean = [Float](repeating: 0, count: bands)
        for i in 0 ..< count {
            for b in 0 ..< bands { mean[b] += logs[i * bands + b] }
        }
        for b in 0 ..< bands { mean[b] /= Float(count) }
        var bits = [UInt32](repeating: 0, count: count)
        for i in 0 ..< count {
            var word: UInt32 = 0
            for m in 0 ..< 32 where logs[i * bands + m] - mean[m] > logs[i * bands + m + 1] - mean[m + 1] {
                word |= 1 << UInt32(m)
            }
            bits[i] = word
        }
        return AudioPrint(bits: bits, level: level, seconds: seconds)
    }

    // MARK: Comparing

    /// Frames quieter than -55 dB, whose bits are mostly noise, aren't compared.
    static let quiet = UInt8((-55.0 + 127.5) * 2)

    /// How two fingerprints compare at the offset where their bits agree best.
    struct Comparison: Sendable, CustomStringConvertible {
        /// Seconds that the second song starts later than the first.
        var offset = 0.0
        /// The share of bits that differ, over every frame compared.
        var bitErrors = 1.0
        /// The share of bits that differ in the worst second of the song.
        var worstSecond = 1.0
        /// Frames compared, which are the frames where both songs are louder than `quiet`.
        var compared = 0
        /// The frames compared, out of the frames where either song is louder than `quiet`.
        var share = 0.0
        /// The longest stretch in which the loudness differs by more than 3 dB, after the difference of volume of the
        /// whole songs is taken out, as a fade or a different master gives.
        var loudnessRun = 0.0
        /// Seconds of either song that aren't quiet and that the other song doesn't cover.
        var outside = 0.0
        /// Seconds that the best offset of the last third of the songs differs from that of the first third, as a
        /// version that plays a little faster or slower gives.
        var drift = 0.0

        /// The same recording. Re-encodes of one master stay under these limits, and a cut, an edit, a fade or a
        /// change of tempo or pitch goes over at least one.
        var sameRecording: Bool {
            compared >= AudioPrint.minimumCompared && abs(offset) <= 1.5 && bitErrors <= 0.12 && worstSecond <= 0.22 && share >= 0.9
                && loudnessRun <= 2 && outside <= 1.5 && drift <= 0.1
        }

        var description: String {
            String(format: "offset %+.2f s, bit errors %.3f, worst second %.3f, compared %d (%.0f%%), loudness run %.1f s, outside %.1f s, drift %.2f s",
                   offset, bitErrors, worstSecond, compared, share * 100, loudnessRun, outside, drift)
        }
    }

    /// About 9 seconds of sound, below which two songs can't be told apart.
    static let minimumCompared = 200

    func compare(with other: AudioPrint) -> Comparison {
        let a = self, b = other
        let maxOffset = Int((1.6 / Self.step).rounded(.up))
        guard a.frames > 0, b.frames > 0 else { return Comparison() }

        func range(_ o: Int) -> Range<Int> { max(0, -o) ..< min(a.frames, b.frames - o) }
        func errors(at o: Int, stride by: Int) -> (errors: Int, compared: Int) {
            var errors = 0, compared = 0
            let frames = range(o)
            guard !frames.isEmpty else { return (0, 0) }
            for i in Swift.stride(from: frames.lowerBound, to: frames.upperBound, by: by) {
                let j = i + o
                guard a.level[i] >= Self.quiet, b.level[j] >= Self.quiet else { continue }
                errors += (a.bits[i] ^ b.bits[j]).nonzeroBitCount
                compared += 1
            }
            return (errors, compared)
        }
        func rate(_ e: (errors: Int, compared: Int)) -> Double { e.compared == 0 ? 1 : Double(e.errors) / Double(e.compared * 32) }

        // Every offset on a quarter of the frames, then the best few on all of them.
        var coarse: [(offset: Int, rate: Double)] = []
        for o in -maxOffset ... maxOffset {
            let e = errors(at: o, stride: 4)
            if e.compared > 0 { coarse.append((o, rate(e))) }
        }
        guard let roughBest = coarse.min(by: { $0.rate < $1.rate }) else { return Comparison() }
        var result = Comparison()
        // Songs that differ disagree on about half of their bits, which a quarter of the frames tells.
        guard roughBest.rate < 0.3 else {
            result.offset = Double(roughBest.offset) * Self.step
            result.bitErrors = roughBest.rate
            return result
        }
        var best = (offset: roughBest.offset, errors: 0, compared: 0, rate: 1.0)
        for o in max(-maxOffset, roughBest.offset - 4) ... min(maxOffset, roughBest.offset + 4) {
            let e = errors(at: o, stride: 1)
            let r = rate(e)
            if e.compared > 0, r < best.rate { best = (o, e.errors, e.compared, r) }
        }
        let o = best.offset
        let frames = range(o)
        result.offset = Double(o) * Self.step
        result.bitErrors = best.rate
        result.compared = best.compared

        // The worst second, as a window that slides a frame at a time, so an edit never falls between two windows.
        let window = Int((1 / Self.step).rounded())
        var windowErrors = 0, windowCompared = 0, worst = 0.0
        var loud = 0
        var differences: [Double] = []
        differences.reserveCapacity(frames.count)
        var errorsOf = [Int](repeating: 0, count: frames.count)
        var comparedOf = [Int](repeating: 0, count: frames.count)
        for (k, i) in frames.enumerated() {
            let j = i + o
            let louder = a.level[i] >= Self.quiet || b.level[j] >= Self.quiet
            if louder {
                loud += 1
                differences.append((Double(a.level[i]) - Double(b.level[j])) / 2)
            } else {
                differences.append(.nan)
            }
            if a.level[i] >= Self.quiet, b.level[j] >= Self.quiet {
                errorsOf[k] = (a.bits[i] ^ b.bits[j]).nonzeroBitCount
                comparedOf[k] = 1
            }
            windowErrors += errorsOf[k]
            windowCompared += comparedOf[k]
            if k >= window {
                windowErrors -= errorsOf[k - window]
                windowCompared -= comparedOf[k - window]
            }
            if k >= window - 1, windowCompared >= window / 2 {
                worst = max(worst, Double(windowErrors) / Double(windowCompared * 32))
            }
        }
        result.worstSecond = worst
        result.share = loud == 0 ? 0 : Double(best.compared) / Double(loud)

        // Loudness: the difference of the whole songs is the median one, and a run of frames that differ by more than
        // 3 dB from it is a fade, a cut or another master.
        let sorted = differences.filter { !$0.isNaN }.sorted()
        if !sorted.isEmpty {
            let gain = sorted[sorted.count / 2]
            var run = 0, longest = 0
            for difference in differences {
                if !difference.isNaN, abs(difference - gain) > 3 {
                    run += 1
                    longest = max(longest, run)
                } else {
                    run = 0
                }
            }
            result.loudnessRun = Double(longest) * Self.step
        }

        // Drift: the offset where the first third agrees best, against the one where the last third does. Copies of one
        // recording keep one offset from start to end.
        let third = frames.count / 3
        if third >= window {
            func bestOffset(_ part: Range<Int>) -> Int {
                var best = (offset: o, rate: 2.0)
                for d in -8 ... 8 {
                    var errors = 0, compared = 0
                    for i in part {
                        let j = i + o + d
                        guard j >= 0, j < b.frames, a.level[i] >= Self.quiet, b.level[j] >= Self.quiet else { continue }
                        errors += (a.bits[i] ^ b.bits[j]).nonzeroBitCount
                        compared += 1
                    }
                    let r = compared < window ? 2 : Double(errors) / Double(compared * 32)
                    if r < best.rate { best = (o + d, r) }
                }
                return best.offset
            }
            let first = bestOffset(frames.lowerBound ..< frames.lowerBound + third)
            let last = bestOffset(frames.upperBound - third ..< frames.upperBound)
            result.drift = Double(abs(last - first)) * Self.step
        }

        // Sound that only one of the songs has, before or after the part that both cover.
        var outside = 0
        for i in 0 ..< a.frames where !frames.contains(i) && a.level[i] >= Self.quiet { outside += 1 }
        for j in 0 ..< b.frames where !frames.contains(j - o) && b.level[j] >= Self.quiet { outside += 1 }
        result.outside = Double(outside) * Self.step
        return result
    }

    // MARK: Storing

    private static let magic: UInt32 = 0x4D4B_5031 // MKP1

    /// The fingerprint as bytes, compressed, for the cache.
    var data: Data? {
        var raw = Data(capacity: 16 + frames * 5)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { raw.append(contentsOf: $0) } }
        append(Self.magic)
        append(UInt32(frames))
        append(seconds.bitPattern)
        for word in bits { append(word) }
        raw.append(contentsOf: level)
        return try? (raw as NSData).compressed(using: .lzfse) as Data
    }

    init(bits: [UInt32], level: [UInt8], seconds: Double) {
        self.bits = bits
        self.level = level
        self.seconds = seconds
    }

    init?(data: Data) {
        guard let raw = try? (data as NSData).decompressed(using: .lzfse) as Data, raw.count >= 16 else { return nil }
        let bytes = [UInt8](raw)
        func read<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
            var value: T = 0
            for k in 0 ..< MemoryLayout<T>.size { value |= T(bytes[offset + k]) << (8 * k) }
            return value
        }
        guard read(UInt32.self, at: 0) == Self.magic else { return nil }
        let count = Int(read(UInt32.self, at: 4))
        guard bytes.count == 16 + count * 5 else { return nil }
        seconds = Double(bitPattern: read(UInt64.self, at: 8))
        bits = (0 ..< count).map { read(UInt32.self, at: 16 + $0 * 4) }
        level = Array(bytes[(16 + count * 4)...])
    }
}
