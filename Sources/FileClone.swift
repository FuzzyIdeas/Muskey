import Darwin
import Foundation

/// One song in several albums is stored once: each album folder has a clone of the same file, which shares its
/// blocks with the others on an APFS disk until one of them is written. A tag write changes only the tag block of an
/// M4A (`MPEG4Tags.patch`), so the clones keep sharing their audio even with an album name and a track number of
/// their own. On a disk that can't clone, like an exFAT drive or a network share, a clone is a full copy.
enum FileClone {
    /// Clones `source` to `target`, which must not exist, or copies it where the disk can't clone. True for a clone.
    @discardableResult
    static func clone(_ source: URL, to target: URL) throws -> Bool {
        if Darwin.clonefile(source.path, target.path, 0) == 0 { return true }
        try FileManager.default.copyItem(at: source, to: target)
        return false
    }

    /// Writes the bytes of `source` over `target`, keeping `target`'s file number, and writes only the pages that
    /// differ: a page that is written gets a block of its own, so a clone keeps sharing every page that stays the same.
    /// The number of bytes written.
    @discardableResult
    static func overwrite(_ target: URL, with source: URL) throws -> UInt64 {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forUpdating: target)
        defer { try? output.close() }
        let page = 4096, chunkSize = 256 * page
        var offset: UInt64 = 0, written: UInt64 = 0
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            try output.seek(toOffset: offset)
            let old = try output.read(upToCount: chunk.count) ?? Data()
            if old != chunk {
                var start = 0
                while start < chunk.count {
                    let end = min(start + page, chunk.count)
                    let new = chunk[chunk.startIndex + start ..< chunk.startIndex + end]
                    let same = end <= old.count && old[old.startIndex + start ..< old.startIndex + end] == new
                    if !same {
                        try output.seek(toOffset: offset + UInt64(start))
                        try output.write(contentsOf: new)
                        written += UInt64(end - start)
                    }
                    start = end
                }
            }
            offset += UInt64(chunk.count)
        }
        try output.truncate(atOffset: offset)
        try output.synchronize()
        return written
    }

    /// Makes `copy` share with `base` every page that the two files have the same at the same place, like the audio of
    /// one song in two albums with different tags. A clone of `base` gets the bytes of `copy` written over it page by
    /// page, and takes the place of `copy` when it reads the same and shares at least half of its pages. False when
    /// `copy` stays as it was: the disk can't clone, the two have too little in common, or they share their pages
    /// already.
    @discardableResult
    static func share(_ copy: URL, with base: URL) throws -> Bool {
        let fm = FileManager.default
        guard copy.standardizedFileURL.path != base.standardizedFileURL.path else { return false }
        let size = (try copy.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
        guard size >= 64 * 1024, !sharesBlock(copy, base, at: Int64(size / 2) / 4096 * 4096) else { return false }
        let temporary = copy.deletingLastPathComponent().appending(path: ".muskey-clone-\(UUID().uuidString).\(copy.pathExtension)")
        defer { try? fm.removeItem(at: temporary) }
        guard Darwin.clonefile(base.path, temporary.path, 0) == 0 else { return false }
        let written = try overwrite(temporary, with: copy)
        guard written * 2 <= UInt64(size), try same(temporary, copy) else { return false }
        // The library sorts songs by when they were added, which the copy keeps.
        let values = try? copy.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .addedToDirectoryDateKey])
        var dates: [FileAttributeKey: Any] = [:]
        if let modified = values?.contentModificationDate { dates[.modificationDate] = modified }
        if let created = values?.creationDate { dates[.creationDate] = created }
        try? fm.setAttributes(dates, ofItemAtPath: temporary.path)
        guard Darwin.rename(temporary.path, copy.path) == 0 else { return false }
        return true
    }

    /// The two files have the same bytes.
    static func same(_ a: URL, _ b: URL) throws -> Bool {
        let one = try FileHandle(forReadingFrom: a), two = try FileHandle(forReadingFrom: b)
        defer {
            try? one.close()
            try? two.close()
        }
        while true {
            let first = try one.read(upToCount: 1 << 20) ?? Data(), second = try two.read(upToCount: 1 << 20) ?? Data()
            if first != second { return false }
            if first.isEmpty { return true }
        }
    }

    /// The two files keep the same block on disk at `offset`: one is a clone of the other, and neither was written
    /// there since. False when either file is shorter, or the disk doesn't say where its blocks are.
    static func sharesBlock(_ a: URL, _ b: URL, at offset: Int64) -> Bool {
        guard let first = physicalOffset(a, offset), let second = physicalOffset(b, offset) else { return false }
        // Two disks can have a block at the same offset, so the files must also be on the same disk.
        return first == second
    }

    private static func physicalOffset(_ url: URL, _ offset: Int64) -> (device: dev_t, offset: Int64)? {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, offset >= 0, offset < info.st_size else { return nil }
        var place = log2phys(l2p_flags: 0, l2p_contigbytes: 4096, l2p_devoffset: offset)
        guard fcntl(fd, F_LOG2PHYS_EXT, &place) == 0 else { return nil }
        return (info.st_dev, place.l2p_devoffset)
    }

    // MARK: Clones with tags of their own

    /// The prefix of a clone didn't match: the base file changed or isn't the start of the same song.
    struct PrefixMismatch: LocalizedError {
        var errorDescription: String? { "The file to clone from changed" }
    }

    /// Files that may be MP4 by their extension, which the folder sync gives a prefix identity.
    static func isMP4(_ path: String) -> Bool {
        ["m4a", "m4b", "mp4"].contains((path as NSString).pathExtension.lowercased())
    }

    /// The prefix identity of an MP4 file whose `moov` atom is its last top-level atom: the length of the bytes before
    /// `moov`, and their content hash, which is the `ContentHash` of the file cut to that length. A tag write rewrites
    /// only `moov`, so the clones of one song with tags of their own have the same prefix identity, and only the bytes
    /// after it differ. Nil for any other file.
    static func prefix(of url: URL) -> (length: Int64, hash: String)? {
        guard let atoms = atoms(of: url), atoms.count >= 2, let last = atoms.last, last.type == "moov",
              atoms.contains(where: { $0.type == "mdat" }), let hash = ContentHash.of(url, length: last.offset)
        else { return nil }
        return (last.offset, hash)
    }

    /// A place inside the audio of a file, where the clones of one song share their blocks even after their tags
    /// were written: the middle of the `mdat` atom of an MP4 file, or else the middle of the file, at the start of its
    /// block. Nil for an empty file.
    static func audioOffset(_ url: URL) -> Int64? {
        var middle: Int64
        if let mdat = atoms(of: url)?.first(where: { $0.type == "mdat" }) {
            middle = mdat.offset + mdat.size / 2
        } else {
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_size > 0 else { return nil }
            middle = Int64(info.st_size) / 2
        }
        middle -= middle % 4096
        return middle
    }

    /// Clones `base` to `target`, which must not exist, and cuts the clone to its first `length` bytes, which must have
    /// the content hash `hash`. The clone is then the start of another version of the same song, and the rest of that
    /// version comes from the other device.
    static func clonePrefix(_ base: URL, to target: URL, length: Int64, hash: String) throws {
        try clone(base, to: target)
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        // A shorter file would be padded with zeros by the truncate.
        guard length >= 0, try handle.seekToEnd() >= UInt64(length) else { throw PrefixMismatch() }
        try handle.truncate(atOffset: UInt64(length))
        guard ContentHash.of(target) == hash else { throw PrefixMismatch() }
    }

    /// Writes the bytes of `file` from `offset` to its end into `target`, which must not exist.
    static func copyTail(of file: URL, from offset: Int64, to target: URL) throws {
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        try source.seek(toOffset: UInt64(max(0, offset)))
        while let chunk = try source.read(upToCount: 1 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
    }

    /// Adds the bytes of `tail` at the end of `file`.
    static func append(_ tail: URL, to file: URL) throws {
        let source = try FileHandle(forReadingFrom: tail)
        defer { try? source.close() }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        try output.seekToEnd()
        while let chunk = try source.read(upToCount: 1 << 20), !chunk.isEmpty {
            try output.write(contentsOf: chunk)
        }
    }

    /// The top-level atoms of an MP4 file, which start with `ftyp` and fill the file exactly. Nil for any other file.
    private static func atoms(of url: URL) -> [(type: String, offset: Int64, size: Int64)]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end <= UInt64(Int64.max) else { return nil }
        let size = Int64(end)
        var atoms: [(type: String, offset: Int64, size: Int64)] = []
        var offset: Int64 = 0
        while offset < size {
            // A real file has a handful of top-level atoms.
            guard atoms.count < 1000, (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let header = try? handle.read(upToCount: 16), header.count >= 8
            else { return nil }
            let bytes = [UInt8](header)
            let type = String(decoding: bytes[4 ..< 8], as: UTF8.self)
            var length = bytes[0 ..< 4].reduce(Int64(0)) { $0 << 8 | Int64($1) }
            var headerLength: Int64 = 8
            if length == 1 {
                // A 64-bit size follows the type.
                guard bytes.count >= 16 else { return nil }
                let large = bytes[8 ..< 16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard large <= UInt64(Int64.max) else { return nil }
                length = Int64(large)
                headerLength = 16
            } else if length == 0 {
                // The last atom, up to the end of the file.
                length = size - offset
            }
            guard length >= headerLength, length <= size - offset else { return nil }
            if atoms.isEmpty, type != "ftyp" { return nil }
            atoms.append((type, offset, length))
            offset += length
        }
        return atoms
    }
}

/// When a file came to the path where a listing finds it, at the latest. Moving a folder changes the folder's own date
/// and none of the files inside, so the folders on the way count too: whichever changed last. It tells a file that was
/// put back after a removal from one that the removal is about.
struct FileArrivals {
    let now: Double
    private var folders: [String: Double] = [:]

    init(now: Double) { self.now = now }

    /// `depth` is how many folders lie between the listed folder and the file.
    mutating func latest(_ url: URL, changed: Double?, depth: Int) -> Double {
        guard var latest = changed else { return now }
        var folder = url.deletingLastPathComponent()
        for _ in 0 ..< depth {
            let date: Double
            if let known = folders[folder.path] {
                date = known
            } else {
                var info = stat()
                date = lstat(folder.path, &info) == 0 ? Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9 : now
                folders[folder.path] = date
            }
            latest = max(latest, date)
            folder = folder.deletingLastPathComponent()
        }
        return min(latest, now)
    }
}
