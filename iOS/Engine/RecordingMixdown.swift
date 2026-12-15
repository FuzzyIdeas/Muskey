import Accelerate
import AVFoundation
import Foundation

/// Save's mix, and the other work on whole recordings: reading an older recording into a project, the mix that the key
/// and tempo are read from, and the waveforms.
enum StudioMixdown {
    enum Failure: LocalizedError {
        case nothingRecorded
        case unreadable
        /// The encoder takes no file at the recording's sample rate.
        case unsupportedRate

        var errorDescription: String? {
            switch self {
            case .nothingRecorded: "Nothing was recorded"
            case .unreadable: "The file couldn't be read back"
            case .unsupportedRate: "The format can't be written at the recording's sample rate"
            }
        }
    }

    static let chunk = 1 << 16

    /// The lanes mixed as they play over a cut (see `forEachChunk(_:cut:rate:channels:_:)`), into an Apple Lossless file
    /// of 24 bits: in stereo when a lane that is heard has a stereo part, with the mono parts in the middle. A mix that
    /// goes over full scale is turned down as a whole to just under it, so the file doesn't clip where the lanes add up.
    /// With `format`, the file is in that format instead, for a file that is shared or a track of an album: MP3 and AAC
    /// always in stereo, Apple Lossless and FLAC in the channels of the recording.
    static func write(_ lanes: [RenderLane], cut: StudioCut, rate: Double, to url: URL, format: SessionFormat? = nil) throws {
        guard cut.frames > 0 else { throw Failure.nothingRecorded }
        let channels = format.map { $0.lossless ? channels(of: lanes, in: cut) : 2 } ?? channels(of: lanes, in: cut)
        guard let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(chunk))
        else { throw Failure.unreadable }
        // One gain for both channels, from the louder one, so the balance between them stays as it was recorded.
        var peak: Float = 0
        forEachChunk(lanes, cut: cut, rate: rate, channels: channels) { outs, count in
            for samples in outs {
                var chunkPeak: Float = 0
                vDSP_maxmgv(samples, 1, &chunkPeak, vDSP_Length(count))
                peak = max(peak, chunkPeak)
            }
        }
        var gain: Float = peak > 1 ? 0.99 / peak : 1
        try? FileManager.default.removeItem(at: url)
        var failure: Error?
        if let format, format.codec == .mp3 {
            let mp3 = try MP3Writer(url: url, rate: rate, kbps: format.kbps, block: 8192)
            forEachChunk(lanes, cut: cut, rate: rate, channels: channels) { outs, count in
                guard failure == nil else { return }
                for (c, samples) in outs.enumerated() {
                    vDSP_vsmul(samples, 1, &gain, buffer.floatChannelData![c], 1, vDSP_Length(count))
                }
                do { try mp3.write(left: buffer.floatChannelData![0], right: buffer.floatChannelData![1], count: count) } catch { failure = error }
            }
            if let failure { throw failure }
            try mp3.finish()
        } else {
            let settings = try (format ?? SessionFormat(codec: .alac, kbps: 0)).fileSettings(rate: rate, channels: channels)
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            forEachChunk(lanes, cut: cut, rate: rate, channels: channels) { outs, count in
                guard failure == nil else { return }
                for (c, samples) in outs.enumerated() {
                    vDSP_vsmul(samples, 1, &gain, buffer.floatChannelData![c], 1, vDSP_Length(count))
                }
                buffer.frameLength = AVAudioFrameCount(count)
                do { try file.write(from: buffer) } catch { failure = error }
            }
            if let failure { throw failure }
        }
        // The length in seconds, since LAME may write another sample rate than the recording's.
        guard let check = try? AVAudioFile(forReading: url), check.fileFormat.sampleRate > 0,
              Double(check.length) / check.fileFormat.sampleRate >= Double(cut.frames - 4096) / rate
        else { throw Failure.unreadable }
    }

    /// 2 when a lane that is heard has a stereo part inside the cut, 1 otherwise.
    static func channels(of lanes: [RenderLane], in cut: StudioCut) -> Int {
        let stereo = lanes.contains { lane in
            lane.volume > 0 && lane.pieces.contains { piece in
                piece.channels > 1 && cut.parts.contains { $0.lowerBound < piece.start + piece.frames && $0.upperBound > piece.start }
            }
        }
        return stereo ? 2 : 1
    }

    /// The mix over a cut in memory, for the key and tempo, with the channels of stereo parts mixed. At most ten minutes
    /// of it.
    static func mono(_ lanes: [RenderLane], cut: StudioCut, rate: Double) -> [Float] {
        let limit = Int(EssentiaAnalyzer.fileLimit * rate)
        var out = [Float]()
        out.reserveCapacity(min(limit, Int(cut.frames)))
        forEachChunk(lanes, cut: cut, rate: rate) { samples, count in
            guard out.count < limit else { return }
            out.append(contentsOf: UnsafeBufferPointer(start: samples, count: min(count, limit - out.count)))
        }
        return out
    }

    /// The mix over a cut in one channel, chunk by chunk: `forEachChunk(_:cut:rate:channels:_:)` with the channels of
    /// stereo parts mixed.
    static func forEachChunk(_ lanes: [RenderLane], cut: StudioCut, rate: Double, _ body: (UnsafePointer<Float>, Int) -> Void) {
        forEachChunk(lanes, cut: cut, rate: rate, channels: 1) { outs, count in body(outs[0], count) }
    }

    /// The mix over a cut, chunk by chunk, at the lanes' volumes, in `channels` channels (1, or 2 for left and right):
    /// the cut's parts one after the other, each faded in and out over 15 ms where it meets another, as the Mac's Save
    /// Song joins the parts of a recording. Inside them, the frames that a lane leaves out are muted, with 15 ms fades
    /// inside the muted frames where the lane's audio goes on around them. Both channels get the same fades.
    static func forEachChunk(_ lanes: [RenderLane], cut: StudioCut, rate: Double, channels: Int,
                             _ body: (_ channels: [UnsafePointer<Float>], _ count: Int) -> Void) {
        let channels = min(2, max(1, channels))
        let fade = Int64(rate * StudioSound.fade)
        let mix = (0 ..< channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: chunk) }
        let lane = (0 ..< channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: chunk) }
        let gain = UnsafeMutablePointer<Float>.allocate(capacity: chunk)
        defer {
            for buffer in mix + lane { buffer.deallocate() }
            gain.deallocate()
        }
        let outs = mix.map { UnsafePointer($0) }
        for (index, part) in cut.parts.enumerated() {
            let joinFade = min(fade, Int64(part.count) / 2)
            var from = part.lowerBound
            while from < part.upperBound {
                let count = Int(min(Int64(chunk), part.upperBound - from))
                let upper = from + Int64(count)
                for out in mix { out.update(repeating: 0, count: count) }
                for (l, render) in lanes.enumerated() {
                    let mutes = l < cut.mutes.count ? cut.mutes[l].filter { $0.lowerBound < upper && $0.upperBound > from } : []
                    guard !mutes.isEmpty else {
                        StudioTransport.mix([render], from: from, count: count, into: mix[0], right: channels > 1 ? mix[1] : nil)
                        continue
                    }
                    for buffer in lane { buffer.update(repeating: 0, count: count) }
                    StudioTransport.mix([render], from: from, count: count, into: lane[0], right: channels > 1 ? lane[1] : nil)
                    gain.update(repeating: 1, count: count)
                    for mute in mutes {
                        for f in max(from, mute.lowerBound) ..< min(upper, mute.upperBound) {
                            gain[Int(f - from)] = muteGain(at: f, in: mute, part: part, fade: fade)
                        }
                    }
                    for c in 0 ..< channels {
                        vDSP_vma(lane[c], 1, gain, 1, mix[c], 1, mix[c], 1, vDSP_Length(count))
                    }
                }
                // The joins, as `StereoAudio.joining` does them on the Mac.
                if joinFade > 0 {
                    let frames = Int64(part.count)
                    for f in from ..< upper {
                        let p = f - part.lowerBound
                        var factor: Float = 1
                        if index > 0, p < joinFade { factor *= Float(p) / Float(joinFade) }
                        if index < cut.parts.count - 1, p >= frames - joinFade { factor *= Float(frames - 1 - p) / Float(joinFade) }
                        guard factor != 1 else { continue }
                        for out in mix { out[Int(f - from)] *= factor }
                    }
                }
                body(outs, count)
                from = upper
            }
        }
    }

    /// The gain of a frame that a lane leaves out: 0, after a 15 ms fade from the lane's kept audio next to it.
    static func muteGain(at frame: Int64, in mute: Range<Int64>, part: Range<Int64>, fade: Int64) -> Float {
        let afterKept = mute.lowerBound > part.lowerBound ? frame - mute.lowerBound : .max
        let beforeKept = mute.upperBound < part.upperBound ? mute.upperBound - 1 - frame : .max
        let distance = min(afterKept, beforeKept)
        return distance >= fade ? 0 : 1 - Float(distance + 1) / Float(fade + 1)
    }

    /// An older recording read into a new project folder as one raw clip with its peaks: a stereo file as a stereo clip,
    /// any other as a mono one. Returns the clip's file name, its frames, its rate and its channels.
    static func importFile(_ url: URL, into folder: URL) throws -> (file: String, frames: Int64, rate: Double, channels: Int) {
        let source = try AVAudioFile(forReading: url)
        let rate = source.processingFormat.sampleRate
        let sourceChannels = Int(source.processingFormat.channelCount)
        let clipChannels = sourceChannels == 2 ? 2 : 1
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".pcm"
        let clipURL = folder.appendingPathComponent(name)
        FileManager.default.createFile(atPath: clipURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: clipURL)
        defer { try? handle.close() }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: AVAudioFrameCount(chunk)) else { throw Failure.unreadable }
        let binFrames = StudioPeaks.binFrames(rate)
        var peaks: [Float] = []
        var frames: Int64 = 0
        var mono = [Float](repeating: 0, count: chunk)
        var interleaved = [Float](repeating: 0, count: chunk * clipChannels)
        // A read at the end of the file throws instead of returning no frames, so the loop stops at the length.
        while source.framePosition < source.length {
            let want = min(Int64(chunk), source.length - source.framePosition)
            try source.read(into: buffer, frameCount: AVAudioFrameCount(want))
            let count = Int(buffer.frameLength)
            guard count > 0, let channels = buffer.floatChannelData else { break }
            let channelCount = Int(buffer.format.channelCount)
            mono.withUnsafeMutableBufferPointer { out in
                out.baseAddress!.update(from: channels[0], count: count)
                for c in 1 ..< max(1, channelCount) { vDSP_vadd(out.baseAddress!, 1, channels[c], 1, out.baseAddress!, 1, vDSP_Length(count)) }
                if channelCount > 1 {
                    var scale = 1 / Float(channelCount)
                    vDSP_vsmul(out.baseAddress!, 1, &scale, out.baseAddress!, 1, vDSP_Length(count))
                }
            }
            if clipChannels == 2 {
                for i in 0 ..< count {
                    interleaved[i * 2] = channels[0][i]
                    interleaved[i * 2 + 1] = channels[1][i]
                }
                try interleaved.withUnsafeBytes { try handle.write(contentsOf: UnsafeRawBufferPointer(rebasing: $0[..<(count * 8)])) }
            } else {
                try mono.withUnsafeBytes { try handle.write(contentsOf: UnsafeRawBufferPointer(rebasing: $0[..<(count * 4)])) }
            }
            // The peaks are of the channels mixed, as the recorder writes them.
            mono.withUnsafeBufferPointer { samples in
                var i = 0
                while i < count {
                    let inBin = Int((frames + Int64(i)) % Int64(binFrames))
                    if inBin == 0 { peaks.append(0) }
                    let n = min(binFrames - inBin, count - i)
                    var peak: Float = 0
                    vDSP_maxmgv(samples.baseAddress! + i, 1, &peak, vDSP_Length(n))
                    peaks[peaks.count - 1] = max(peaks[peaks.count - 1], peak)
                    i += n
                }
            }
            frames += Int64(count)
        }
        guard frames > 0 else {
            try? FileManager.default.removeItem(at: clipURL)
            throw Failure.nothingRecorded
        }
        StudioPeaks.write(peaks, for: clipURL)
        return (name, frames, rate, clipChannels)
    }

    /// 48 levels for the row of a recording that has no project, read from its file.
    static func rowPeaks(of url: URL, columns: Int = 48) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk)) else { return [] }
        let perColumn = max(1, Double(file.length) / Double(columns))
        var peaks = [Float](repeating: 0, count: columns)
        var frame: Int64 = 0
        while (try? file.read(into: buffer, frameCount: AVAudioFrameCount(chunk))) != nil, buffer.frameLength > 0,
              let channels = buffer.floatChannelData {
            let count = Int(buffer.frameLength)
            for c in 0 ..< Int(buffer.format.channelCount) {
                var i = 0
                while i < count {
                    let column = min(columns - 1, Int(Double(frame + Int64(i)) / perColumn))
                    let columnEnd = column == columns - 1 ? Int64.max : Int64((Double(column + 1) * perColumn).rounded(.up))
                    let n = max(1, Int(min(Int64(count - i), columnEnd - (frame + Int64(i)))))
                    var peak: Float = 0
                    vDSP_maxmgv(channels[c] + i, 1, &peak, vDSP_Length(n))
                    peaks[column] = max(peaks[column], peak)
                    i += n
                }
            }
            frame += Int64(count)
        }
        return peaks.map(StudioPeaks.level)
    }
}

/// The waveforms of a recording from the peaks of its clips.
enum StudioWaveform {
    /// The clip being recorded, with its peaks so far.
    typealias Live = (lane: UUID, clip: ProjectClip, peaks: [Float])

    /// `columns` levels over `range`: of one lane or of the mix, each lane at its volume. A column with no audio is 0;
    /// a column after `end` is −1.
    static func peaks(_ state: ProjectState, rate: Double, clipPeaks: [String: [Float]], lane: UUID?, columns: Int,
                      range: ClosedRange<Double>, end: Double, live: Live? = nil) -> [Float] {
        guard columns > 0 else { return [] }
        let binFrames = Int64(StudioPeaks.binFrames(rate))
        let shown = lane.map { id in state.lanes.filter { $0.id == id } } ?? state.lanes
        let lanes = shown.map { lane in
            (volume: lane.volume, pieces: state.pieces(of: lane, live: live?.lane == lane.id ? live?.clip : nil))
        }
        let step = (range.upperBound - range.lowerBound) / Double(columns)
        var out = [Float](repeating: 0, count: columns)
        for c in 0 ..< columns {
            let t0 = range.lowerBound + Double(c) * step
            if t0 + step / 2 > end {
                out[c] = -1
                continue
            }
            let f0 = Int64((t0 * rate).rounded(.down)), f1 = max(f0 + 1, Int64(((t0 + step) * rate).rounded(.down)))
            var peak: Float = 0
            for (volume, pieces) in lanes where volume > 0 {
                for piece in pieces where piece.start < f1 && piece.end > f0 {
                    let peaks = piece.clip == live?.clip.id ? live?.peaks ?? [] : clipPeaks[piece.file] ?? []
                    let a = max(f0, piece.start) - piece.start + piece.offset, b = min(f1, piece.end) - piece.start + piece.offset
                    let first = Int(a / binFrames), last = min(peaks.count - 1, Int((b - 1) / binFrames))
                    guard first <= last else { continue }
                    for bin in first ... last { peak = max(peak, peaks[bin] * volume) }
                }
            }
            out[c] = StudioPeaks.level(peak)
        }
        return out
    }

    /// From a little before the first sound to a little after the last one: −40 dBFS, or 30 dB under the loudest
    /// peak when that is higher, counts as sound.
    static func autoTrim(_ state: ProjectState, rate: Double, clipPeaks: [String: [Float]], end: Double) -> ClosedRange<Double>? {
        guard end > 0 else { return nil }
        let binSeconds = Double(StudioPeaks.binFrames(rate)) / rate
        let bins = Int((end / binSeconds).rounded(.up))
        guard bins > 0 else { return nil }
        // The mix's peak in every bin, each lane at its volume.
        var mix = [Float](repeating: 0, count: bins)
        let binFrames = Int64(StudioPeaks.binFrames(rate))
        for lane in state.lanes where lane.volume > 0 {
            for piece in state.pieces(of: lane) {
                guard let peaks = clipPeaks[piece.file] else { continue }
                var frame = piece.start
                while frame < piece.end {
                    let bin = Int(frame / binFrames)
                    let fileBin = Int((frame - piece.start + piece.offset) / binFrames)
                    if bin < bins, fileBin < peaks.count { mix[bin] = max(mix[bin], peaks[fileBin] * lane.volume) }
                    frame += binFrames
                }
            }
        }
        guard let loudest = mix.max(), loudest > 0 else { return nil }
        let threshold = max(0.01, loudest * 0.0316)
        guard let first = mix.firstIndex(where: { $0 >= threshold }), let last = mix.lastIndex(where: { $0 >= threshold }) else { return nil }
        let lower = max(0, Double(first) * binSeconds - 0.1)
        let upper = min(end, Double(last + 1) * binSeconds + 0.3)
        return upper > lower ? lower ... upper : nil
    }
}
