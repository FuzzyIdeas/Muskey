import Accelerate
import CryptoKit
import Foundation

/// A file in the Mac's stems cache format, mapped into memory: a header of 64 bytes, then the left and the right
/// channel of each stem one after the other, as 16-bit samples at 44.1 kHz. A file that the iPhone separates is written
/// through the mapping as `.partial` and renamed once every stem of the whole song is in it. The Mac's accurate
/// separation writes files of version 2, with a header of 256 bytes that lists the stems that the file holds, in the
/// order of its planes, and how many seconds each one is heard in the song.
final class StemsCacheFile: @unchecked Sendable {
    static let headerSize = 64
    /// The header of a file of version 2, which lists its stems.
    static let listedHeaderSize = 256
    /// The planes of a file of the live stems, which the iPhone writes.
    static let planeCount = Stem.live.count * 2
    static let version: UInt32 = 1
    static let listedVersion: UInt32 = 2
    static let scale: Float = 2.0 / 32767
    private static let magic = Array("MSKSTEMS".utf8)

    let url: URL
    let frames: Int
    let scale: Float
    /// The stems that the file holds, in the order of its planes: the live stems, or the ones that a file of version 2
    /// lists.
    let held: [Stem]
    /// The file is of version 2, from the Mac's accurate separation.
    let listed: Bool
    /// For a file of version 2: the seconds of the song in which each stem is heard.
    let audible: [Stem: Float]
    /// The place of each stem in the planes by its raw value, or -1.
    private let slots: [Int]
    private let dataOffset: Int
    private let descriptor: Int32
    private let base: UnsafeMutableRawPointer
    private let length: Int
    private let partial: URL?

    var planeCount: Int { held.count * 2 }
    var planes: UnsafeMutablePointer<Int16> { (base + dataOffset).assumingMemoryBound(to: Int16.self) }
    /// Plane `p` in the order of the file.
    func plane(_ p: Int) -> UnsafeMutablePointer<Int16> { planes + p * frames }
    /// One channel of a stem, or nil for a stem that the file doesn't hold.
    func plane(of stem: Stem, channel: Int) -> UnsafeMutablePointer<Int16>? {
        let slot = slots[stem.rawValue]
        return slot < 0 ? nil : plane(slot * 2 + channel)
    }

    /// The stems of the file whose sound makes `stem`: the stem itself, or for a live stem that the accurate separation
    /// splits, its finer stems, so that the vocals, the guitar and the rest are found in either file.
    func sources(of stem: Stem) -> [Stem] {
        if slots[stem.rawValue] >= 0 { return [stem] }
        return stem.parts.filter { slots[$0.rawValue] >= 0 }
    }

    /// The stems of the accurate separation that are heard for 4 seconds or more, in the order of the instruments row,
    /// or nil for a file of the live stems. The player asks for them at every refresh, so they are found once.
    let playing: [Stem]?

    private static func playing(held: [Stem], audible: [Stem: Float], listed: Bool) -> [Stem]? {
        guard listed else { return nil }
        let heard = Stem.accurateDisplayOrder.filter { held.contains($0) && (audible[$0] ?? 0) >= 4 }
        return heard.isEmpty ? Stem.accurateDisplayOrder.filter(held.contains) : heard
    }

    /// The folder of the stems that the iPhone separated, kept between launches.
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Stems")
    }

    /// The file of a song's stems, named by the song's key and its length, so the stems of another song or of a
    /// changed file are never used.
    static func url(key: String, frames: Int) -> URL {
        let digest = SHA256.hash(data: Data("\(version)|\(key)|\(frames)".utf8))
        return folder.appendingPathComponent(digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".stems")
    }

    /// The file of the stems that a Mac's accurate separation made for a song, by the song's key.
    static func accurateURL(key: String, in folder: URL = folder) -> URL {
        let digest = SHA256.hash(data: Data("accurate|\(key)".utf8))
        return folder.appendingPathComponent("Accurate").appendingPathComponent(digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".stems")
    }

    /// Opens stems that are on disk, from the Mac or separated here before.
    init(opening url: URL) throws {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, Int(info.st_size) >= Self.headerSize,
              let mapped = mmap(nil, Int(info.st_size), PROT_READ, MAP_SHARED, descriptor, 0), mapped != MAP_FAILED
        else {
            close(descriptor)
            throw CocoaError(.fileReadCorruptFile)
        }
        let size = Int(info.st_size)
        let header = UnsafeRawBufferPointer(start: mapped, count: Self.headerSize)
        let frames = Int(header.loadUnaligned(fromByteOffset: 16, as: UInt64.self))
        let version = header.loadUnaligned(fromByteOffset: 8, as: UInt32.self)
        let listed = version == Self.listedVersion && size >= Self.listedHeaderSize
        var held: [Stem]? = Stem.live
        var audible: [Stem: Float] = [:]
        if listed {
            let table = UnsafeRawBufferPointer(start: mapped, count: Self.listedHeaderSize)
            let count = Int(table.loadUnaligned(fromByteOffset: 32, as: UInt32.self))
            // A raw value that this version doesn't know would shift every plane after it, so the file isn't read.
            let stems = count > 0 && count <= 24 ? (0 ..< count).map { Stem(rawValue: Int(table[36 + $0])) } : []
            held = stems.isEmpty || stems.contains(nil) ? nil : stems.compactMap(\.self)
            for (i, stem) in (held ?? []).enumerated() {
                audible[stem] = table.loadUnaligned(fromByteOffset: 160 + i * 4, as: Float.self)
            }
        }
        let dataOffset = listed ? Self.listedHeaderSize : Self.headerSize
        guard let held, Set(held).count == held.count, Array(header[0 ..< 8]) == Self.magic, version == Self.version || listed,
              header.loadUnaligned(fromByteOffset: 12, as: UInt32.self) == UInt32(engineRate),
              header.loadUnaligned(fromByteOffset: 24, as: UInt32.self) == UInt32(held.count * 2),
              frames > 0, size == dataOffset + held.count * 2 * frames * 2
        else {
            munmap(mapped, size)
            close(descriptor)
            throw CocoaError(.fileReadCorruptFile)
        }
        self.url = url
        self.frames = frames
        scale = header.loadUnaligned(fromByteOffset: 28, as: Float.self)
        self.held = held
        self.listed = listed
        self.audible = audible
        playing = Self.playing(held: held, audible: audible, listed: listed)
        var slots = [Int](repeating: -1, count: Stem.allCases.count)
        for (i, stem) in held.enumerated() { slots[stem.rawValue] = i }
        self.slots = slots
        self.dataOffset = dataOffset
        self.descriptor = descriptor
        base = mapped
        length = size
        partial = nil
    }

    /// Makes an empty file for `frames` of stems, written as `.partial` until `finish()`.
    init(creating url: URL, frames: Int) throws {
        let partial = url.appendingPathExtension("partial")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: partial)
        let length = Self.headerSize + Self.planeCount * frames * 2
        let descriptor = open(partial.path, O_RDWR | O_CREAT | O_TRUNC, 0o644)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        guard ftruncate(descriptor, off_t(length)) == 0,
              let mapped = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor, 0), mapped != MAP_FAILED
        else {
            close(descriptor)
            try? FileManager.default.removeItem(at: partial)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let header = UnsafeMutableRawBufferPointer(start: mapped, count: Self.headerSize)
        header.copyBytes(from: Self.magic)
        header.storeBytes(of: Self.version, toByteOffset: 8, as: UInt32.self)
        header.storeBytes(of: UInt32(engineRate), toByteOffset: 12, as: UInt32.self)
        header.storeBytes(of: UInt64(frames), toByteOffset: 16, as: UInt64.self)
        header.storeBytes(of: UInt32(Self.planeCount), toByteOffset: 24, as: UInt32.self)
        header.storeBytes(of: Self.scale, toByteOffset: 28, as: Float.self)
        self.url = url
        self.frames = frames
        scale = Self.scale
        held = Stem.live
        listed = false
        audible = [:]
        playing = nil
        slots = Stem.allCases.map { Stem.live.firstIndex(of: $0) ?? -1 }
        dataOffset = Self.headerSize
        self.descriptor = descriptor
        base = mapped
        self.length = length
        self.partial = partial
    }

    deinit {
        munmap(base, length)
        close(descriptor)
    }

    var isPartial: Bool { partial != nil && !FileManager.default.fileExists(atPath: url.path) }

    /// The file as it is on disk now: the `.partial` one while the stems are still written, then the finished one.
    var onDisk: URL {
        if let partial, FileManager.default.fileExists(atPath: partial.path) { return partial }
        return url
    }

    /// Writes `count` samples of one channel of one stem from frame `at` on.
    func write(_ samples: UnsafePointer<Float>, count: Int, stem: Int, channel: Int, at: Int) {
        let n = min(count, frames - at)
        guard n > 0, at >= 0 else { return }
        var scaled = [Float](repeating: 0, count: n)
        var factor = 1 / scale, low: Float = -32767, high: Float = 32767
        vDSP_vsmul(samples, 1, &factor, &scaled, 1, vDSP_Length(n))
        vDSP_vclip(scaled, 1, &low, &high, &scaled, 1, vDSP_Length(n))
        vDSP_vfixr16(scaled, 1, plane(stem * 2 + channel) + at, 1, vDSP_Length(n))
    }

    /// `count` samples of one channel of one stem from frame `at` on, as floats.
    func read(stem: Int, channel: Int, at: Int, count: Int) -> [Float] {
        let n = max(0, min(count, frames - at))
        var out = [Float](repeating: 0, count: count)
        guard n > 0, at >= 0 else { return out }
        vDSP_vflt16(plane(stem * 2 + channel) + at, 1, &out, 1, vDSP_Length(n))
        var s = scale
        vDSP_vsmul(out, 1, &s, &out, 1, vDSP_Length(n))
        return out
    }

    /// Lets the pages of frames [from, to) go to the file, so the memory that they hold can be taken back.
    func flush(from: Int, to: Int) {
        let page = Int(getpagesize())
        for p in 0 ..< planeCount {
            let start = (dataOffset + (p * frames + from) * 2) / page * page
            let end = min(length, dataOffset + (p * frames + to) * 2)
            if end > start { msync(base + start, end - start, MS_ASYNC) }
        }
    }

    /// Reads the pages of frames [from, to) into memory, so the audio thread never waits for the disk.
    func touch(from: Int, to: Int) -> Int {
        let page = Int(getpagesize())
        var sum = 0
        for p in 0 ..< planeCount {
            let start = dataOffset + (p * frames + max(0, from)) * 2
            let end = min(length, dataOffset + (p * frames + min(frames, to)) * 2)
            guard end > start else { continue }
            let aligned = start / page * page
            madvise(base + aligned, end - aligned, MADV_WILLNEED)
            var at = aligned
            while at < end {
                sum &+= Int(base.load(fromByteOffset: at, as: UInt8.self))
                at += page
            }
        }
        return sum
    }

    /// Every stem is written: the file takes its name.
    func finish() throws {
        guard let partial else { return }
        msync(base, length, MS_SYNC)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: partial, to: url)
    }

    func discardPartial() {
        guard let partial else { return }
        try? FileManager.default.removeItem(at: partial)
    }
}
