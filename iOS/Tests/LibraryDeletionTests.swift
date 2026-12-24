@testable import Muskey
import XCTest

/// Settings' Delete on the Library on this iPhone row: every song goes, with the Trash and hidden leftovers, and the
/// Recordings folder stays.
final class LibraryDeletionTests: XCTestCase {
    private var root: URL!
    private var trash: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryDeletion-\(UUID().uuidString)")
        root = base.appendingPathComponent("Documents")
        trash = base.appendingPathComponent("Trash")
        try write("Artist/Album/01 One.m4a", bytes: 4000)
        try write("Artist/Album/02 Two.mp3", bytes: 6000)
        try write("Artist/Album/cover.jpg", bytes: 1000)
        try write("Single.flac", bytes: 2000)
        try write(".Muskey-partial-3.m4a", bytes: 3000)
        try write("Recordings/Take 1.m4a", bytes: 5000)
        try write("Recordings/Take 2.m4a", bytes: 5000)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try Data(count: 7000).write(to: trash.appendingPathComponent("Old.m4a"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    private func write(_ path: String, bytes: Int) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
    }

    func testMeasureCountsSongsOutsideRecordingsAndTheTrash() {
        let size = LibraryDeletion.measure(root: root, trash: trash)
        XCTAssertEqual(size.songs, 3, "three songs, not the hidden partial copy, the cover or the song in the Trash")
        XCTAssertEqual(size.recordings, 2)
        // Allocated sizes round up to blocks, so the sum is at least the bytes written.
        XCTAssertGreaterThanOrEqual(size.bytes + size.trash, 4000 + 6000 + 1000 + 2000 + 3000 + 7000)
        XCTAssertGreaterThan(size.trash, 0)
    }

    func testDeleteKeepsOnlyRecordings() throws {
        let measured = LibraryDeletion.measure(root: root, trash: trash)
        let freed = LibraryDeletion.delete(root: root, trash: trash)
        XCTAssertEqual(freed, measured.bytes + measured.trash)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Recordings"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Recordings").path).sorted(), ["Take 1.m4a", "Take 2.m4a"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trash.path), [])
        let after = LibraryDeletion.measure(root: root, trash: trash)
        XCTAssertEqual(after.songs, 0)
        XCTAssertEqual(after.bytes, 0)
        XCTAssertEqual(after.trash, 0)
        XCTAssertEqual(after.recordings, 2)
    }

    func testATrashInsideTheFolderIsDeletedOnce() {
        let inner = root.appendingPathComponent(".Trash")
        try? FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try? Data(count: 9000).write(to: inner.appendingPathComponent("Gone.m4a"))
        let measured = LibraryDeletion.measure(root: root, trash: inner)
        XCTAssertEqual(measured.songs, 3, "the songs in the Trash aren't in the library")
        XCTAssertGreaterThanOrEqual(measured.trash, 9000)
        XCTAssertEqual(LibraryDeletion.delete(root: root, trash: inner), measured.bytes + measured.trash)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inner.path))
    }
}
