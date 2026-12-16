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
