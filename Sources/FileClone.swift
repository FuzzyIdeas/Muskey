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
        return first == second
    }

    private static func physicalOffset(_ url: URL, _ offset: Int64) -> Int64? {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var place = log2phys(l2p_flags: 0, l2p_contigbytes: 4096, l2p_devoffset: offset)
        guard fcntl(fd, F_LOG2PHYS_EXT, &place) == 0 else { return nil }
        return place.l2p_devoffset
    }
}
