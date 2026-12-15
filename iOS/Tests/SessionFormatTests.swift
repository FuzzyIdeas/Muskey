import AVFoundation
@testable import Muskey
import UIKit
import XCTest

/// The formats of Share and Save in the Session screen: each writes a file of the recording's length that players read,
/// MP3 with its Xing and LAME tag frame, AAC in VBR, and tags that the library reads back in every format.
@MainActor
final class SessionFormatTests: XCTestCase {
    private let rate = 48000.0
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "session-format-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    /// Every format this device writes: both MP3 kinds (VBR and the constant 320 kbps), AAC, ALAC and FLAC.
    private var formats: [SessionFormat] {
        [SessionFormat.mp3, SessionFormat(codec: .mp3, kbps: 320), .aac, SessionFormat(codec: .aac, kbps: 320),
         SessionFormat(codec: .alac, kbps: 192), SessionFormat(codec: .flac, kbps: 192)]
            .filter { SessionFormat.codecs.contains($0.codec) }
    }

    /// A lane of one piece from the samples, for as long as `body` runs.
    private func lane(_ samples: [Float], channels: Int = 1, _ body: ([RenderLane], StudioCut) throws -> Void) rethrows {
        let pointer = UnsafeMutablePointer<Float>.allocate(capacity: samples.count)
        defer { pointer.deallocate() }
        pointer.initialize(from: samples, count: samples.count)
        let frames = Int64(samples.count / channels)
        try body([RenderLane(volume: 1, pieces: [RenderPiece(start: 0, frames: frames, samples: pointer, channels: channels)])],
                 StudioCut.whole(0 ..< frames))
    }

    private func tone(seconds: Double, amplitude: Float = 0.5) -> [Float] {
        (0 ..< Int(seconds * rate)).map { amplitude * Float(sin(2 * .pi * 440 * Double($0) / rate)) }
    }

    private func noise(seconds: Double) -> [Float] {
        var generator = SystemRandomNumberGenerator()
        return (0 ..< Int(seconds * rate)).map { _ in Float.random(in: -0.5 ... 0.5, using: &generator) }
    }

    private func size(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
    }

    private func formatID(_ format: SessionFormat) -> AudioFormatID {
        switch format.codec {
        case .mp3: kAudioFormatMPEGLayer3
        case .aac: kAudioFormatMPEG4AAC
        case .alac: kAudioFormatAppleLossless
        case .flac: kAudioFormatFLAC
        }
    }

    private func cover() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.orange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
    }

    // MARK: Files

    func testEveryFormatWritesTheRecordingsLengthAndChannels() throws {
        XCTAssertTrue(SessionFormat.codecs.contains(.mp3) && SessionFormat.codecs.contains(.aac) && SessionFormat.codecs.contains(.alac))
        try lane(tone(seconds: 2)) { lanes, cut in
            for format in formats {
                let url = root.appending(path: "tone-\(format.stored).\(format.fileExtension)")
                try StudioMixdown.write(lanes, cut: cut, rate: rate, to: url, format: format)
                let file = try AVAudioFile(forReading: url)
                XCTAssertEqual(file.fileFormat.settings[AVFormatIDKey] as? UInt32, formatID(format), format.name)
                // MP3 and AAC are stereo, the lossless formats keep the recording's one channel.
                XCTAssertEqual(file.fileFormat.channelCount, format.lossless ? 1 : 2, format.name)
                XCTAssertEqual(file.fileFormat.sampleRate, rate, format.name)
                // Two seconds, give or take the frames that MP3 and AAC encoders add at the ends.
                XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 2, accuracy: 0.1, format.name)
                // The tone is in it.
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
                try file.read(into: buffer)
                let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
                let middle = samples[samples.count / 4 ..< samples.count * 3 / 4]
                let rms = (middle.reduce(0) { $0 + $1 * $1 } / Float(middle.count)).squareRoot()
                XCTAssertEqual(rms, Float(0.5 / 2.0.squareRoot()), accuracy: 0.05, format.name)
            }
        }
    }

    func testMP3StartsWithItsXingAndLAMETag() throws {
        try lane(tone(seconds: 2)) { lanes, cut in
            for (format, header) in [(SessionFormat.mp3, "Xing"), (SessionFormat(codec: .mp3, kbps: 320), "Info")] {
                let url = root.appending(path: "tag-\(format.kbps).mp3")
                try StudioMixdown.write(lanes, cut: cut, rate: rate, to: url, format: format)
                let head = try [UInt8](Data(contentsOf: url).prefix(400))
                // The file starts with a frame: the sync bits, MPEG-1 Layer III.
                XCTAssertEqual(head[0], 0xFF)
                XCTAssertEqual(head[1] & 0xFE, 0xFA)
                // VBR files carry a Xing frame and constant ones an Info frame, both with LAME's tag after it.
                let text = String(decoding: head.map { (32 ... 126).contains($0) ? $0 : 46 }, as: UTF8.self)
                XCTAssertTrue(text.contains(header), "\(format.name): \(text)")
                XCTAssertTrue(text.contains("LAME"), "\(format.name): \(text)")
            }
        }
    }

    func testMP3AndAACAreVBR() throws {
        // At a constant bit rate a quiet file is as big as a busy one. In VBR it is much smaller.
        for format in [SessionFormat.aac, SessionFormat.mp3] {
            var sizes: [Int] = []
            for (name, samples) in [("quiet", [Float](repeating: 0, count: Int(6 * rate))), ("busy", noise(seconds: 6))] {
                try lane(samples) { lanes, cut in
                    let url = root.appending(path: "\(name).\(format.fileExtension)")
                    try StudioMixdown.write(lanes, cut: cut, rate: rate, to: url, format: format)
                    sizes.append(try size(url))
                }
            }
            XCTAssertLessThan(Double(sizes[0]), Double(sizes[1]) * 0.6, "\(format.name): \(sizes)")
        }
    }

    // MARK: Tags

    func testTagsReadBackInTheLibraryInEveryFormat() async throws {
        let session = UUID().uuidString
        let samples = tone(seconds: 2)
        for format in formats where format.kbps != 320 {
            let url = root.appending(path: "02 Riff.\(format.fileExtension)")
            try lane(samples) { lanes, cut in
                try StudioMixdown.write(lanes, cut: cut, rate: rate, to: url, format: format)
            }
            let change = TagEdit.Change(title: "Riff in A", artist: SessionExport.artist, albumArtist: SessionExport.artist, album: "Monday session",
                                        track: 2, trackCount: 5, year: "2026", session: session, cover: cover())
            try await SessionExport.tag(change, file: url, format: format)
            let song = await Library.readTags(url, id: "local:\(format.stored)", source: .local(path: url.lastPathComponent))
            XCTAssertEqual(song.title, "Riff in A", format.name)
            XCTAssertEqual(song.artist, SessionExport.artist, format.name)
            XCTAssertEqual(song.album, "Monday session", format.name)
            XCTAssertEqual(song.trackNumber, 2, format.name)
            XCTAssertEqual(song.session, session, format.name)
            XCTAssertEqual(song.duration, 2, accuracy: 0.1, format.name)
            let art = await ArtworkStore.embeddedData(in: url)
            XCTAssertNotNil(art.flatMap(UIImage.init(data:)), format.name)
            try FileManager.default.removeItem(at: url)
        }
    }

    func testFLACTagsReplaceTheOldOnesAndKeepTheAudio() async throws {
        try XCTSkipUnless(SessionFormat.codecs.contains(.flac), "This device has no FLAC encoder")
        let url = root.appending(path: "riff.flac")
        try lane(tone(seconds: 1)) { lanes, cut in
            try StudioMixdown.write(lanes, cut: cut, rate: rate, to: url, format: SessionFormat(codec: .flac, kbps: 192))
        }
        let length = try AVAudioFile(forReading: url).length
        try FLACTags.write(TagEdit.Change(title: "First", album: "Monday session", track: 1), to: url)
        try FLACTags.write(TagEdit.Change(title: "Second", track: 3, session: "abc"), to: url)
        let items = try await AVURLAsset(url: url).load(.metadata)
        var fields: [String: String] = [:]
        for item in items {
            guard let id = item.identifier?.rawValue, id.hasPrefix("vorb/"), let value = try? await item.load(.stringValue) else { continue }
            fields[String(id.dropFirst(5)).uppercased(), default: ""] += value
        }
        // Only the second write's fields: the first one's comments went.
        XCTAssertEqual(fields["TITLE"], "Second")
        XCTAssertNil(fields["ALBUM"])
        XCTAssertEqual(fields["TRACKNUMBER"], "3")
        XCTAssertEqual(fields[FLACTags.sessionField], "abc")
        XCTAssertEqual(try AVAudioFile(forReading: url).length, length)
    }

    // MARK: The format

    func testNamesSizesAndStorage() {
        XCTAssertEqual(SessionFormat.mp3.name, "MP3 192 kbps")
        XCTAssertEqual(SessionFormat.aac.name, "AAC 160 kbps")
        XCTAssertEqual(SessionFormat(codec: .flac, kbps: 256).name, "FLAC")
        XCTAssertEqual(SessionFormat.mp3.fileExtension, "mp3")
        XCTAssertEqual(SessionFormat(codec: .alac, kbps: 192).fileExtension, "m4a")
        XCTAssertEqual(SessionFormat(codec: .flac, kbps: 192).fileExtension, "flac")

        // Two lossless formats that remember different bit rates are the same choice.
        XCTAssertTrue(SessionFormat(codec: .alac, kbps: 128).same(as: SessionFormat(codec: .alac, kbps: 320)))
        XCTAssertFalse(SessionFormat(codec: .mp3, kbps: 128).same(as: .mp3))
        XCTAssertTrue(SessionFormat.aac.isQuick)
        XCTAssertFalse(SessionFormat(codec: .mp3, kbps: 320).isQuick)

        // Sizes from the bit rate, and lossless from 24-bit PCM with a typical compression.
        XCTAssertEqual(SessionFormat.mp3.bytes(seconds: 60, rate: 48000, channels: 1), 1_440_000)
        XCTAssertEqual(SessionFormat(codec: .flac, kbps: 192).bytes(seconds: 60, rate: 48000, channels: 2), 60 * 48000 * 2 * 3 * SessionFormat.losslessRatio)
        XCTAssertEqual(SessionFormat.sizeText(4_230_000), "4.2 MB")
        XCTAssertEqual(SessionFormat.sizeText(1_340_000_000), "1.3 GB")
        XCTAssertEqual(SessionFormat.sizeText(0), "0 MB")

        // LAME's VBR levels, and a constant 320 kbps.
        XCTAssertEqual(SessionFormat.bitRates.map(SessionFormat.mp3Level), [5, 4, 2, 0, nil])

        XCTAssertEqual(SessionFormat(stored: SessionFormat(codec: .flac, kbps: 256).stored), SessionFormat(codec: .flac, kbps: 256))
        XCTAssertNil(SessionFormat(stored: "ogg-192"))
        XCTAssertNil(SessionFormat(stored: "mp3-100"))
    }

    func testTheSettingIsKeptForBothSheets() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "session-format-tests"))
        defaults.removePersistentDomain(forName: "session-format-tests")
        defer { defaults.removePersistentDomain(forName: "session-format-tests") }
        XCTAssertEqual(AppSettings(defaults: defaults).sessionFormat, .mp3)
        AppSettings(defaults: defaults).sessionFormat = SessionFormat(codec: .aac, kbps: 256)
        XCTAssertEqual(AppSettings(defaults: defaults).sessionFormat, SessionFormat(codec: .aac, kbps: 256))
    }
}
