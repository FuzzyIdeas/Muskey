import AudioToolbox
import AVFoundation
import Foundation
import ImageIO

/// The format of the files that Share and Save write of a long recording's tracks: MP3 or AAC at a bit rate, or Apple
/// Lossless or FLAC. Both sheets share one setting, so a format picked in one is the format of the other.
struct SessionFormat: Codable, Equatable, Hashable, Sendable {
    enum Codec: String, CaseIterable, Codable, Sendable {
        case mp3, aac, alac, flac

        var name: String {
            switch self {
            case .mp3: "MP3"
            case .aac: "AAC"
            case .alac: "ALAC"
            case .flac: "FLAC"
            }
        }

        var lossless: Bool { self == .alac || self == .flac }

        var fileExtension: String {
            switch self {
            case .mp3: "mp3"
            case .aac, .alac: "m4a"
            case .flac: "flac"
            }
        }
    }

    var codec: Codec
    /// The bit rate of MP3 and AAC, in kbps. A lossless format keeps the last one, so a change back to MP3 or AAC
    /// gets it again.
    var kbps: Int

    static let bitRates = [128, 160, 192, 256, 320]
    static let mp3 = SessionFormat(codec: .mp3, kbps: 192)
    static let aac = SessionFormat(codec: .aac, kbps: 160)
    /// The two formats that the sheets offer first, as large choices.
    static let quick: [SessionFormat] = [.mp3, .aac]

    var lossless: Bool { codec.lossless }
    var fileExtension: String { codec.fileExtension }

    /// "MP3 192 kbps", "AAC 160 kbps", "ALAC", "FLAC".
    var name: String { lossless ? codec.name : "\(codec.name) \(kbps) kbps" }

    /// The name as VoiceOver reads it.
    var spokenName: String {
        switch codec {
        case .alac: "Apple Lossless"
        case .flac: "FLAC"
        case .mp3, .aac: "\(codec.name), \(kbps) kilobits per second"
        }
    }

    /// The same choice: the same codec, and for MP3 and AAC the same bit rate. Two lossless formats that remember
    /// different bit rates write the same files.
    func same(as other: SessionFormat) -> Bool {
        codec == other.codec && (lossless || kbps == other.kbps)
    }

    /// One of the two large choices.
    var isQuick: Bool { Self.quick.contains { same(as: $0) } }

    // MARK: Sizes

    /// How much smaller FLAC and Apple Lossless usually make 24-bit PCM of music recorded in a room.
    static let losslessRatio = 0.6

    /// The size in bytes of the files for `seconds` of audio: from the bit rate, or for a lossless format from the size
    /// of 24-bit PCM at the recording's rate and channels, with a typical compression. VBR files average close to their
    /// bit rate, so the size is an estimate either way.
    func bytes(seconds: Double, rate: Double, channels: Int) -> Double {
        let seconds = max(0, seconds)
        if lossless { return seconds * rate * Double(max(1, channels)) * 3 * Self.losslessRatio }
        return seconds * Double(kbps) * 1000 / 8
    }

    /// A size as the sheets show it: "4.2 MB", "1.3 GB", "0 MB" for nothing.
    static func sizeText(_ bytes: Double) -> String {
        guard bytes > 0 else { return "0 MB" }
        let megabytes = bytes / 1_000_000
        if megabytes >= 1000 { return String(format: "%.1f GB", megabytes / 1000) }
        return String(format: "%.1f MB", max(0.1, megabytes))
    }

    // MARK: Encoding

    /// LAME's VBR level for a bit rate: the level whose files average near it (V5 about 130 kbps, V4 about 165, V2
    /// about 190, V0 about 245). Nil for 320 kbps, which no VBR level reaches, so it is written at a constant 320.
    static func mp3Level(_ kbps: Int) -> Float? {
        switch kbps {
        case ...128: 5
        case ...160: 4
        case ...192: 2
        case ...256: 0
        default: nil
        }
    }

    /// The codecs that this device writes. FLAC is offered only where Core Audio has its encoder.
    static let codecs: [Codec] = Codec.allCases.filter { $0 != .flac || encodes(kAudioFormatFLAC) }

    private static func encodes(_ format: AudioFormatID) -> Bool {
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(kAudioFormatProperty_EncodeFormatIDs, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [AudioFormatID](repeating: 0, count: Int(size) / MemoryLayout<AudioFormatID>.size)
        guard AudioFormatGetProperty(kAudioFormatProperty_EncodeFormatIDs, 0, nil, &size, &ids) == noErr else { return false }
        return ids.contains(format)
    }

    /// The highest AAC bit rate up to `kbps` that the encoder takes at `rate` in stereo, in bits per second, or nil when
    /// it takes none. The encoder's ceiling falls with the sample rate, and it refuses a bit rate above it, so a
    /// microphone recorded at a low sample rate can't be written at the highest bit rates.
    static func aacBitRate(_ kbps: Int, rate: Double) -> Int? {
        var input = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        var output = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0
        )
        var converter: AudioConverterRef?
        guard AudioConverterNew(&input, &output, &converter) == noErr, let converter else { return nil }
        defer { AudioConverterDispose(converter) }
        var size: UInt32 = 0
        guard AudioConverterGetPropertyInfo(converter, kAudioConverterApplicableEncodeBitRates, &size, nil) == noErr,
              size >= UInt32(MemoryLayout<AudioValueRange>.size)
        else { return nil }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioConverterGetProperty(converter, kAudioConverterApplicableEncodeBitRates, &size, &ranges) == noErr else { return nil }
        // The encoder lists single bit rates as ranges of one value, and may list a span as one range.
        let wanted = Double(kbps * 1000)
        let fits = ranges.compactMap { range -> Double? in
            guard range.mMaximum > 0 else { return nil }
            if range.mMinimum <= wanted, wanted <= range.mMaximum { return wanted }
            return range.mMaximum < wanted ? range.mMaximum : nil
        }
        return fits.max().map { Int($0) }
    }

    /// The settings of `AVAudioFile` for AAC, Apple Lossless and FLAC. AAC is VBR, constrained around its bit rate so the
    /// size stays near the estimate; the lossless formats keep 24 bits, as Save's recording does.
    func fileSettings(rate: Double, channels: Int) throws -> [String: Any] {
        switch codec {
        case .aac:
            guard let bitRate = Self.aacBitRate(kbps, rate: rate) else { throw StudioMixdown.Failure.unsupportedRate }
            return [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: bitRate,
                    AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_VariableConstrained]
        case .alac:
            return [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitDepthHintKey: 24]
        case .flac:
            return [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitDepthHintKey: 24]
        case .mp3:
            // LAME writes MP3 (`MP3Writer`), since Core Audio has no MP3 encoder.
            throw StudioMixdown.Failure.unreadable
        }
    }

    // MARK: Storage

    /// "mp3-192", as the setting keeps it.
    var stored: String { "\(codec.rawValue)-\(kbps)" }

    init(codec: Codec, kbps: Int) {
        self.codec = codec
        self.kbps = kbps
    }

    init?(stored: String) {
        let parts = stored.split(separator: "-")
        guard parts.count == 2, let codec = Codec(rawValue: String(parts[0])), let kbps = Int(parts[1]), Self.bitRates.contains(kbps) else { return nil }
        self.init(codec: codec, kbps: kbps)
    }
}

/// MP3 through LAME, written as the mix arrives in chunks: VBR at the level of `SessionFormat.mp3Level`, or a constant
/// 320 kbps, with the Xing and LAME tag frame at the start of the file, which gives players the length and the seek
/// table of a VBR file and the padding that the encoder added at the ends.
final class MP3Writer {
    private let lame: OpaquePointer
    private let handle: FileHandle
    /// What LAME writes in one call: 1.25 times the samples plus 7200 bytes at most.
    private let out: UnsafeMutablePointer<UInt8>
    private let capacity: Int
    private let block: Int

    /// Stereo only: Share and Save write MP3 in stereo, as they write AAC.
    init(url: URL, rate: Double, kbps: Int, block: Int) throws {
        guard let lame = lame_init() else { throw StudioMixdown.Failure.unreadable }
        lame_set_in_samplerate(lame, Int32(rate))
        lame_set_num_channels(lame, 2)
        // MPEG-1's rates are kept as recorded, so the file has the recording's length in its frames. LAME picks the
        // rate for any other, since MPEG-2's ceiling is under 320 kbps.
        if [32000, 44100, 48000].contains(Int(rate)) { lame_set_out_samplerate(lame, Int32(rate)) }
        if let level = SessionFormat.mp3Level(kbps) {
            lame_set_VBR(lame, vbr_mtrh)
            lame_set_VBR_quality(lame, level)
        } else {
            lame_set_VBR(lame, vbr_off)
            lame_set_brate(lame, Int32(kbps))
        }
        lame_set_bWriteVbrTag(lame, 1)
        lame_set_write_id3tag_automatic(lame, 0)
        guard lame_init_params(lame) >= 0 else {
            lame_close(lame)
            throw StudioMixdown.Failure.unsupportedRate
        }
        try? FileManager.default.removeItem(at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: nil), let handle = try? FileHandle(forWritingTo: url) else {
            lame_close(lame)
            throw StudioMixdown.Failure.unreadable
        }
        self.lame = lame
        self.handle = handle
        self.block = block
        capacity = block * 5 / 4 + 7200
        out = .allocate(capacity: capacity)
    }

    deinit {
        lame_close(lame)
        out.deallocate()
        try? handle.close()
    }

    func write(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) throws {
        var from = 0
        while from < count {
            let n = min(block, count - from)
            let written = lame_encode_buffer_ieee_float(lame, left + from, right + from, Int32(n), out, Int32(capacity))
            guard written >= 0 else { throw StudioMixdown.Failure.unreadable }
            if written > 0 { try handle.write(contentsOf: Data(bytes: out, count: Int(written))) }
            from += n
        }
    }

    /// The last frames, then the tag frame over the empty frame that LAME left at the start for it.
    func finish() throws {
        let flushed = lame_encode_flush(lame, out, Int32(capacity))
        if flushed > 0 { try handle.write(contentsOf: Data(bytes: out, count: Int(flushed))) }
        let tag = lame_get_lametag_frame(lame, out, capacity)
        if tag > 0, tag <= capacity {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data(bytes: out, count: tag))
        }
        try handle.synchronize()
    }
}

/// The tags of a FLAC file, as Vorbis comments and a picture block. Core Audio writes FLAC without them, and
/// `TagWriter` writes only M4A and MP3. AVFoundation reads them back as `vorb/…` items, which the library reads.
enum FLACTags {
    /// The Vorbis comment that holds `TagEdit.sessionKey`. Field names are case-insensitive ASCII.
    static let sessionField = TagEdit.sessionKey.uppercased()

    /// Writes the change's fields as the file's Vorbis comments and its cover as the front cover, in place of the ones
    /// it had. The audio frames are copied as they are.
    static func write(_ change: TagEdit.Change, to url: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let marker = try input.read(upToCount: 4), marker == Data("fLaC".utf8) else { throw TagEdit.Failure.unreadable }
        var kept: [(type: UInt8, body: Data)] = []
        var last = false
        while !last {
            guard let header = try input.read(upToCount: 4), header.count == 4 else { throw TagEdit.Failure.unreadable }
            let bytes = [UInt8](header)
            last = bytes[0] & 0x80 != 0
            let type = bytes[0] & 0x7F
            let length = Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
            let body = length > 0 ? try input.read(upToCount: length) ?? Data() : Data()
            guard body.count == length else { throw TagEdit.Failure.unreadable }
            // The comments, the pictures and the padding are written again; STREAMINFO, the seek table and the rest stay.
            if ![1, 4, 6].contains(type) { kept.append((type, body)) }
        }
        guard kept.first?.type == 0 else { throw TagEdit.Failure.unreadable }
        kept.append((4, comments(change)))
        if let cover = change.cover, !cover.isEmpty { kept.append((6, picture(cover))) }
        // Room for edits, so a later change of the tags doesn't move the audio.
        kept.append((1, Data(count: 1024)))

        let temporary = url.deletingLastPathComponent().appendingPathComponent(".muskey-tags-\(UUID().uuidString).flac")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw TagEdit.Failure.notWritten }
        let output = try FileHandle(forWritingTo: temporary)
        do {
            var head = Data("fLaC".utf8)
            for (i, block) in kept.enumerated() {
                let length = block.body.count
                head.append(contentsOf: [(i == kept.count - 1 ? 0x80 : 0) | block.type, UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)])
                head.append(block.body)
            }
            try output.write(contentsOf: head)
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
                try output.write(contentsOf: chunk)
            }
            try output.close()
        } catch {
            try? output.close()
            throw TagEdit.Failure.notWritten
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }

    /// The fields of the change that have a value, as a Vorbis comment block.
    static func comments(_ change: TagEdit.Change) -> Data {
        var fields: [String] = []
        func add(_ name: String, _ value: String?) {
            guard let value else { return }
            let cleaned = TagEdit.clean(value)
            if !cleaned.isEmpty { fields.append("\(name)=\(cleaned)") }
        }
        add("TITLE", change.title)
        add("ARTIST", change.artist)
        add("ALBUMARTIST", change.albumArtist)
        add("ALBUM", change.album)
        add("DATE", change.year)
        add("GENRE", change.genre)
        add("TRACKNUMBER", change.track.flatMap { $0 > 0 ? String($0) : nil })
        add("TRACKTOTAL", change.trackCount.flatMap { $0 > 0 ? String($0) : nil })
        add("DISCNUMBER", change.disc.flatMap { $0 > 0 ? String($0) : nil })
        add(sessionField, change.session)
        var body = Data()
        func le32(_ value: Int) { body.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)]) }
        let vendor = Data("Muskey".utf8)
        le32(vendor.count)
        body.append(vendor)
        le32(fields.count)
        for field in fields {
            let bytes = Data(field.utf8)
            le32(bytes.count)
            body.append(bytes)
        }
        return body
    }

    /// A picture block of the front cover.
    static func picture(_ cover: Data) -> Data {
        var body = Data()
        func be32(_ value: Int) { body.append(contentsOf: [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]) }
        let png = cover.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let mime = Data((png ? "image/png" : "image/jpeg").utf8)
        var width = 0, height = 0
        if let source = CGImageSourceCreateWithData(cover as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
            height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        }
        be32(3)
        be32(mime.count)
        body.append(mime)
        be32(0)
        be32(width)
        be32(height)
        be32(24)
        be32(0)
        be32(cover.count)
        body.append(cover)
        return body
    }
}
