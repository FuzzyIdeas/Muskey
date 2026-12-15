import AVFoundation
@testable import Muskey
import XCTest

/// Stereo on the recording screen: clips of two interleaved channels next to the mono clips of older recordings, the
/// channels mixed for everything that hears one, and Save in stereo with mono lanes in the middle.
@MainActor
final class RecordingStereoTests: XCTestCase {
    private let rate = 48000.0
    private let block = 480
    private var root: URL!
    private var folders: StudioFolders!
    private var savedDefaults: [String: Any] = [:]
    private let defaultsKeys = [LiveRecordingStudio.preRollKey, LiveRecordingStudio.gainKey, LiveRecordingStudio.monitorKey,
                                LiveRecordingStudio.voiceIsolationKey, LiveRecordingStudio.stereoKey]

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "studio-stereo-tests-\(UUID().uuidString)")
        folders = StudioFolders(projects: root.appending(path: "Projects"), recordings: root.appending(path: "Recordings"))
        try FileManager.default.createDirectory(at: folders.recordings, withIntermediateDirectories: true)
        for key in defaultsKeys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
        for key in defaultsKeys { UserDefaults.standard.removeObject(forKey: key) }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        for key in defaultsKeys { UserDefaults.standard.set(savedDefaults[key], forKey: key) }
    }

    // MARK: Helpers

    private func makeStudio() async -> LiveRecordingStudio {
        let studio = LiveRecordingStudio(output: .manual, folders: folders)
        await studio.startup?.value
        studio.preRoll = 0
        return studio
    }

    /// Runs the transport for `seconds` while the microphone hears `left` and `right`, or `left` alone in mono.
    private func run(_ studio: LiveRecordingStudio, _ seconds: Double, left: Float, right: Float? = nil) {
        var n = 0
        while n < Int(seconds * rate) {
            let (host, _) = studio.manualRender(block)
            if let right {
                studio.manualFeed((0 ..< block).flatMap { _ in [left, right] }, channels: 2, host: host)
            } else {
                studio.manualFeed([Float](repeating: left, count: block), host: host)
            }
            n += block
        }
    }

    /// Pauses, then lets one more block through, which brings the samples after the pause and ends the recording.
    private func stop(_ studio: LiveRecordingStudio) {
        studio.pause()
        let (host, _) = studio.manualRender(block)
        studio.manualFeed([Float](repeating: 0, count: block), host: host + StudioTransport.ticks(0.2))
    }

    /// The mix from `from`, for `seconds`, as the tests' output renders it: the channels mixed.
    private func playback(_ studio: LiveRecordingStudio, from: Double, seconds: Double) -> [Float] {
        studio.seek(to: from)
        studio.play()
        var out: [Float] = []
        while out.count < Int(seconds * rate) { out += studio.manualRender(block).samples }
        studio.pause()
        return out
    }

    /// Every channel of a sound file.
    private func read(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return (0 ..< Int(buffer.format.channelCount)).map { c in
            Array(UnsafeBufferPointer(start: buffer.floatChannelData![c], count: Int(buffer.frameLength)))
        }
    }

    /// Lanes of one piece each from the samples, for as long as `body` runs.
    private func constants(_ lanes: [(samples: [Float], channels: Int)], _ body: ([RenderLane]) throws -> Void) rethrows {
        var pointers: [UnsafeMutablePointer<Float>] = []
        defer { pointers.forEach { $0.deallocate() } }
        let render = lanes.map { lane -> RenderLane in
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: lane.samples.count)
            pointer.initialize(from: lane.samples, count: lane.samples.count)
            pointers.append(pointer)
            let frames = Int64(lane.samples.count / lane.channels)
            return RenderLane(volume: 1, pieces: [RenderPiece(start: 0, frames: frames, samples: pointer, channels: lane.channels)])
        }
        try body(render)
    }

    // MARK: Clip format

    func testStereoClipIsInterleavedAndMixedForWhatHearsOneChannel() async throws {
        let studio = await makeStudio()
        studio.manualChannels = 2
        studio.newRecording()
        studio.record()
        run(studio, 1.0, left: 0.4, right: -0.2)
        stop(studio)

        let project = try XCTUnwrap(studio.project)
        let clip = try XCTUnwrap(project.state.lanes.first?.clips.first)
        XCTAssertEqual(clip.channels, 2)
        XCTAssertEqual(Double(clip.frames) / rate, 1.0, accuracy: 0.02)
        let folder = folders.project(project.id)
        let url = folder.appending(path: clip.file)
        // Two samples a frame, left first.
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        XCTAssertEqual(Int64(size), clip.frames * 8)
        let data = try XCTUnwrap(ClipData(url: url, channels: 2))
        XCTAssertEqual(data.frames, clip.frames)
        let samples = try XCTUnwrap(data.samples)
        XCTAssertEqual(samples[2 * 24000], 0.4, accuracy: 0.0001)
        XCTAssertEqual(samples[2 * 24000 + 1], -0.2, accuracy: 0.0001)

        // The waveform's peaks and the classifier's quarter seconds count frames, of the channels mixed.
        let peaks = StudioPeaks.read(for: url, rate: rate, channels: 2)
        XCTAssertEqual(peaks.count, Int((Double(clip.frames) / Double(StudioPeaks.binFrames(rate))).rounded(.up)))
        XCTAssertEqual(peaks[50], 0.1, accuracy: 0.0001)
        let heard = try XCTUnwrap(StudioSound.load(url))
        XCTAssertEqual(heard.levels.count, 4, accuracy: 1)
        XCTAssertNotNil(StudioSound.saved(for: url, rate: rate, channels: 2))

        // The output of the tests mixes the channels.
        XCTAssertEqual(playback(studio, from: 0, seconds: 0.8)[24000], 0.1, accuracy: 0.0001)

        // A stereo clip keeps its channels through Save's compaction.
        var compacted = project.state
        compacted.compact()
        XCTAssertEqual(compacted.lanes.first?.clips.first?.channels, 2)
        XCTAssertEqual(project.state.fileChannels[clip.file], 2)
    }

    /// A project of one mono clip as Muskey wrote them before stereo: its clip has no channels in the JSON.
    private func writeOldProject(_ id: UUID, frames: Int64) throws -> URL {
        let lane = ProjectLane(id: UUID(), name: "First take", clips: [ProjectClip(id: UUID(), file: "old.pcm", start: 0, frames: frames)])
        var file = RecordingProjectFile(id: id, rate: rate, number: 1)
        file.state.lanes = [lane]
        file.state.selectedLane = lane.id
        let folder = folders.project(id)
        try file.write(to: folder)
        let json = try String(contentsOf: folder.appending(path: RecordingProjectFile.fileName), encoding: .utf8)
        XCTAssertFalse(json.contains("channels"))
        return folder
    }

    func testClipsWithoutChannelsAreMono() throws {
        let folder = try writeOldProject(UUID(), frames: 48000)
        let file = try XCTUnwrap(RecordingProjectFile.load(folder))
        let old = try XCTUnwrap(file.state.lanes.first?.clips.first)
        XCTAssertNil(old.channels)
        XCTAssertEqual(old.channelCount, 1)
        XCTAssertEqual(file.state.pieces(of: file.state.lanes[0]).first?.channels, 1)
        XCTAssertEqual(file.state.fileChannels, ["old.pcm": 1])
    }

    func testOldMonoDraftOpensPlaysAndSavesInMono() async throws {
        let id = UUID()
        let folder = try writeOldProject(id, frames: 48000)
        let samples = [Float](repeating: 0.3, count: 48000)
        try samples.withUnsafeBytes { try Data($0).write(to: folder.appending(path: "old.pcm")) }

        let studio = await makeStudio()
        XCTAssertTrue(studio.recordings.contains { $0.id == id.uuidString })
        try await studio.open(id.uuidString)
        XCTAssertEqual(studio.lanes.count, 1)
        XCTAssertEqual(studio.lanes[0].spans.first?.upperBound ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(playback(studio, from: 0, seconds: 0.8)[24000], 0.3, accuracy: 0.0001)
        XCTAssertGreaterThan(studio.peaks(lane: nil, columns: 4, in: 0 ... 1)[1], 0.5)
        let saved = try read(try await studio.save(name: "Old draft"))
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved[0][24000], 0.3, accuracy: 0.001)
    }

    func testMonoOverdubOverAStereoTakeSavesInStereoWithTheMonoLaneInTheMiddle() async throws {
        let studio = await makeStudio()
        studio.manualChannels = 2
        studio.newRecording()
        studio.record()
        run(studio, 1.0, left: 0.4, right: -0.2)
        stop(studio)
        // The next recording comes from a mono input.
        studio.manualChannels = 1
        studio.mode = .overdub
        studio.seek(to: 0)
        studio.record()
        run(studio, 1.0, left: 0.3)
        stop(studio)
        XCTAssertEqual(studio.lanes.map(\.name), ["First take", "Overdub 1"])
        XCTAssertEqual(studio.project?.state.lanes.map { $0.clips.first?.channels }, [2, 1])

        let url = try await studio.save(name: "Wide")
        let channels = try read(url)
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels[0][24000], 0.7, accuracy: 0.001)
        XCTAssertEqual(channels[1][24000], 0.1, accuracy: 0.001)
        // Save's compaction keeps each clip's channels.
        XCTAssertEqual(studio.project?.state.lanes.map { $0.clips.first?.channels }, [2, 1])

        // Without the stereo lane, Save writes one channel again.
        studio.deleteLane(studio.lanes[0].id)
        let mono = try read(try await studio.save(name: "Narrow"))
        XCTAssertEqual(mono.count, 1)
        XCTAssertEqual(mono[0][24000], 0.3, accuracy: 0.001)
    }

    // MARK: Mixing

    func testMixOfAMonoLaneAndAStereoLane() throws {
        let frames = 4800
        let mono = [Float](repeating: 0.5, count: frames)
        let stereo = (0 ..< frames).flatMap { _ in [Float(0.2), Float(-0.1)] }
        try constants([(mono, 1), (stereo, 2)]) { lanes in
            let cut = StudioCut.whole(0 ..< Int64(frames))
            XCTAssertEqual(StudioMixdown.channels(of: lanes, in: cut), 2)
            XCTAssertEqual(StudioMixdown.channels(of: [lanes[0]], in: cut), 1)

            // In stereo, the mono lane is at its full level on both sides.
            var left: [Float] = [], right: [Float] = []
            StudioMixdown.forEachChunk(lanes, cut: cut, rate: rate, channels: 2) { outs, count in
                XCTAssertEqual(outs.count, 2)
                left += UnsafeBufferPointer(start: outs[0], count: count)
                right += UnsafeBufferPointer(start: outs[1], count: count)
            }
            XCTAssertEqual(left.count, frames)
            XCTAssertEqual(left[2400], 0.7, accuracy: 0.0001)
            XCTAssertEqual(right[2400], 0.4, accuracy: 0.0001)

            // In one channel, for the key and tempo, the stereo lane's channels are mixed.
            var mixed: [Float] = []
            StudioMixdown.forEachChunk(lanes, cut: cut, rate: rate) { samples, count in
                mixed += UnsafeBufferPointer(start: samples, count: count)
            }
            XCTAssertEqual(mixed[2400], 0.55, accuracy: 0.0001)
            XCTAssertEqual(StudioMixdown.mono(lanes, cut: cut, rate: rate)[2400], 0.55, accuracy: 0.0001)

            // Save's file has both channels, with one gain for both.
            let url = root.appending(path: "mix.m4a")
            try StudioMixdown.write(lanes, cut: cut, rate: rate, to: url)
            let saved = try read(url)
            XCTAssertEqual(saved.count, 2)
            XCTAssertEqual(saved[0][2400], 0.7, accuracy: 0.001)
            XCTAssertEqual(saved[1][2400], 0.4, accuracy: 0.001)
        }
    }

    func testShareFileIsStereoAAC() throws {
        let mono = [Float](repeating: 0.5, count: 48000)
        try constants([(mono, 1)]) { lanes in
            let url = root.appending(path: "share.m4a")
            try StudioMixdown.write(lanes, cut: StudioCut.whole(0 ..< 48000), rate: rate, to: url, format: .aac)
            let file = try AVAudioFile(forReading: url)
            XCTAssertEqual(file.fileFormat.settings[AVFormatIDKey] as? UInt32, kAudioFormatMPEG4AAC)
            XCTAssertEqual(file.fileFormat.channelCount, 2)
            // A second of audio, give or take the encoder's priming frames.
            XCTAssertEqual(file.fileFormat.sampleRate, rate)
            XCTAssertEqual(Double(file.length), 48000, accuracy: 2200)
        }
    }

    func testLosslessShareKeepsTheRecordingsChannels() throws {
        let mono = [Float](repeating: 0.5, count: 48000)
        let stereo = (0 ..< 48000).flatMap { _ in [Float(0.2), Float(-0.1)] }
        try constants([(mono, 1)]) { lanes in
            let url = root.appending(path: "mono.m4a")
            try StudioMixdown.write(lanes, cut: StudioCut.whole(0 ..< 48000), rate: rate, to: url, format: SessionFormat(codec: .alac, kbps: 192))
            XCTAssertEqual(try AVAudioFile(forReading: url).fileFormat.channelCount, 1)
        }
        try constants([(stereo, 2)]) { lanes in
            let url = root.appending(path: "stereo.m4a")
            try StudioMixdown.write(lanes, cut: StudioCut.whole(0 ..< 48000), rate: rate, to: url, format: SessionFormat(codec: .alac, kbps: 192))
            XCTAssertEqual(try AVAudioFile(forReading: url).fileFormat.channelCount, 2)
            // MP3 is always stereo, as AAC is.
            let mp3 = root.appending(path: "stereo.mp3")
            try StudioMixdown.write(lanes, cut: StudioCut.whole(0 ..< 48000), rate: rate, to: mp3, format: .mp3)
            XCTAssertEqual(try AVAudioFile(forReading: mp3).fileFormat.channelCount, 2)
        }
    }

    func testStereoPieceOutOfTheCutSavesInMono() {
        let mono = [Float](repeating: 0.5, count: 4800)
        let stereo = (0 ..< 4800).flatMap { _ in [Float(0.2), Float(-0.1)] }
        constants([(mono, 1), (stereo, 2)]) { lanes in
            // The stereo piece is 0..<4800; a cut after it is mono.
            var shifted = lanes
            shifted[0] = RenderLane(volume: 1, pieces: [RenderPiece(start: 4800, frames: 4800, samples: lanes[0].pieces[0].samples)])
            XCTAssertEqual(StudioMixdown.channels(of: shifted, in: StudioCut.whole(4800 ..< 9600)), 1)
            XCTAssertEqual(StudioMixdown.channels(of: shifted, in: StudioCut.whole(4000 ..< 9600)), 2)
            // A silent lane doesn't make the file stereo.
            var silent = lanes
            silent[1].volume = 0
            XCTAssertEqual(StudioMixdown.channels(of: silent, in: StudioCut.whole(0 ..< 4800)), 1)
        }
    }

    // MARK: Downmix and meter

    func testMonoDownmix() {
        let interleaved: [Float] = [1, 0, 0.5, -0.5, -1, 0.2]
        XCTAssertEqual(interleaved.withUnsafeBufferPointer { StudioChannels.mono($0, channels: 2) }, [0.5, 0, -0.4])
        XCTAssertEqual(interleaved.withUnsafeBufferPointer { StudioChannels.mono($0, channels: 1) }, interleaved)
        // A buffer of other channels than the clip's is made to fit it.
        let mono: [Float] = [0.1, 0.2]
        XCTAssertEqual(mono.withUnsafeBufferPointer { StudioChannels.fit($0, from: 1, to: 2) }, [0.1, 0.1, 0.2, 0.2])
        XCTAssertEqual(interleaved.withUnsafeBufferPointer { StudioChannels.fit($0, from: 2, to: 1) }, [0.5, 0, -0.4])
    }

    func testTapBuffersAsOneOrTwoChannels() throws {
        // More than two channels need a layout.
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3))
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        for i in 0 ..< 4 {
            buffer.floatChannelData![0][i] = 0.3
            buffer.floatChannelData![1][i] = -0.3
            buffer.floatChannelData![2][i] = 0.9
        }
        let tap = AVReadOnlyAudioPCMBuffer(copying: buffer)
        // Stereo keeps the first two channels, left first; mono mixes all of them.
        XCTAssertEqual(StudioAudioGraph.samples(tap, channels: 2), [0.3, -0.3, 0.3, -0.3, 0.3, -0.3, 0.3, -0.3])
        let mono = try XCTUnwrap(StudioAudioGraph.samples(tap, channels: 1))
        XCTAssertEqual(mono.count, 4)
        XCTAssertEqual(mono[0], 0.3, accuracy: 0.0001)
    }

    func testMeterTakesTheLouderChannelAndClipsOnEither() {
        let meter = StudioMeter(rate: rate, input: true)
        let host: UInt64 = 1_000_000_000
        // Full scale on the left and silence on the right: mixed, they would read 0.5 and never clip.
        let samples = (0 ..< 4096).flatMap { _ in [Float(1), Float(0)] }
        samples.withUnsafeBufferPointer { meter.take($0, channels: 2, host: host, now: host) }
        let now = host + StudioTransport.ticks(0.05)
        let reading = meter.read(now: now)
        XCTAssertEqual(reading.levels.count, 2)
        XCTAssertEqual(reading.levels[0], 1, accuracy: 0.001)
        XCTAssertEqual(reading.levels[1], 0, accuracy: 0.001)
        XCTAssertEqual(reading.level, reading.levels[0])
        XCTAssertTrue(meter.clipping(now: now))

        // A mono input reads one level, as before.
        let mono = StudioMeter(rate: rate, input: true)
        [Float](repeating: 0.5, count: 4096).withUnsafeBufferPointer { mono.take($0, host: host, now: host) }
        XCTAssertEqual(mono.read(now: now).levels.count, 1)
        XCTAssertFalse(mono.clipping(now: now))
    }
}
