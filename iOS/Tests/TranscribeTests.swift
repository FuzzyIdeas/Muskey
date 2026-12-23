@testable import Muskey
import XCTest

@MainActor
final class TranscribeTests: XCTestCase {
    func testSkipButtonsAreRemembered() {
        let suite = "skip-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(AppSettings(defaults: defaults).skipButtons, .seconds)
        AppSettings(defaults: defaults).skipButtons = .songs
        XCTAssertEqual(AppSettings(defaults: defaults).skipButtons, .songs)
    }

    func testFailuresKeepTheirReason() {
        XCTAssertEqual(TranscribeButton.failure(for: NotesError.modelMissing), .modelMissing)
        XCTAssertEqual(TranscribeButton.failure(for: NotesError.notSeparated), .notSeparated)
        XCTAssertEqual(TranscribeButton.failure(for: TranscriptionError(message: "The song can't be decoded")), .unreadable)
        XCTAssertEqual(TranscribeButton.failure(for: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOMEM))), .memory)
        XCTAssertEqual(TranscribeFailure.modelMissing.action, "Download")
        XCTAssertNil(TranscribeFailure.notCopied.action)
        XCTAssertNil(TranscribeFailure.unreadable.action)
        XCTAssertEqual(TranscribeFailure.macUnreachable.action, "Retry")
    }

    /// A framework's error never reaches the pill: Core ML's text for a GPU that iOS refused in the background, and
    /// Dettato's own messages, all show as Transcribe failed.
    func testFrameworkTextNeverShows() {
        let coreML = NSError(domain: "com.apple.CoreML", code: 0, userInfo: [
            NSLocalizedDescriptionKey: "Unable to compute the prediction using a neural network model. It can be an invalid input data or broken/unsupported model (error code: -1).",
        ])
        XCTAssertEqual(TranscribeButton.failure(for: coreML), .failed)
        XCTAssertEqual(TranscribeButton.failure(for: TranscriptionError(message: "Dettato returned no maps")), .failed)
        XCTAssertEqual(TranscribeButton.failure(for: URLError(.timedOut)), .failed)
        XCTAssertEqual(TranscribeFailure.failed.text, "Transcribe failed")
    }

    /// Every pill fits on one line beside its button on the smallest iPhone, which leaves about 20 characters.
    func testPillsAreShort() {
        for failure in TranscribeFailure.allCases {
            XCTAssertLessThanOrEqual(failure.text.count, 20, failure.text)
            XCTAssertFalse(failure.text.hasSuffix("."), failure.text)
        }
    }

    /// A Mac's song without a file on the iPhone: Retry after a Mac failed or stopped answering, the wait for the copy
    /// when no Mac took it.
    func testFailuresWithoutAFile() {
        XCTAssertEqual(TranscribeButton.failureWithoutFile(.failed), .failed)
        XCTAssertEqual(TranscribeButton.failureWithoutFile(.failed).action, "Retry")
        XCTAssertEqual(TranscribeButton.failureWithoutFile(.unreachable), .macUnreachable)
        XCTAssertEqual(TranscribeButton.failureWithoutFile(.notTaken), .notCopied)
    }

    /// A Mac that didn't answer is told apart from one whose job failed.
    func testUnreachableMac() {
        XCTAssertTrue(AppModel.unreachable(URLError(.cannotConnectToHost)))
        XCTAssertTrue(AppModel.unreachable(MacLink.Failure.unreachable("Studio")))
        XCTAssertFalse(AppModel.unreachable(MacLink.Failure.mac("The Mac's job stopped moving")))
    }

    /// Notes are kept by instrument and part: the same loop finds them, another loop or instrument doesn't.
    func testTranscriptionsAreKeptByInstrumentAndPart() {
        let whole = TranscriptionKey(stem: .guitar, range: nil)
        XCTAssertEqual(whole, TranscriptionKey(stem: .guitar, range: nil))
        XCTAssertNotEqual(whole, TranscriptionKey(stem: .bass, range: nil))
        XCTAssertEqual(TranscriptionKey(stem: .guitar, range: 10.001 ... 20.0), TranscriptionKey(stem: .guitar, range: 10.0 ... 20.002))
        XCTAssertNotEqual(TranscriptionKey(stem: .guitar, range: 10 ... 20), TranscriptionKey(stem: .guitar, range: 10 ... 21))
        XCTAssertNotEqual(TranscriptionKey(stem: .guitar, range: 10 ... 20), whole)
    }

    /// A loop is heard from stems that are still being separated once its part is there; the whole song needs them all.
    func testStemsOfALoopAreFoundBeforeTheWholeSong() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "stems-part-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let song = folder.appending(path: "song.m4a"), partial = folder.appending(path: "song.stems.partial")
        try Data("not audio".utf8).write(to: song)
        try Data("MSKSTEMS".utf8).write(to: partial)
        let find = StemsLookup.find, findPart = StemsLookup.findPart
        defer { StemsLookup.find = find; StemsLookup.findPart = findPart }
        StemsLookup.find = { _ in nil }
        // Separated from 0 s to 30 s.
        StemsLookup.findPart = { _, from, to in from >= 0 && to <= Int(30 * StemsFile.rate) ? partial : nil }

        XCTAssertNil(StemsLookup.file(for: song))
        XCTAssertEqual(StemsLookup.file(for: song, covering: 8 ... 24), partial)
        XCTAssertNil(StemsLookup.file(for: song, covering: 20 ... 40))
    }

    /// A loop is heard with two seconds on each side where they are separated, and at once from its own stems where
    /// they aren't yet.
    func testALoopIsHeardWithTheContextThatIsSeparated() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "stems-context-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let song = folder.appending(path: "song.m4a"), partial = folder.appending(path: "song.stems.partial")
        try Data("not audio".utf8).write(to: song)
        try Data("MSKSTEMS".utf8).write(to: partial)
        let find = StemsLookup.find, findPart = StemsLookup.findPart
        defer { StemsLookup.find = find; StemsLookup.findPart = findPart }
        StemsLookup.find = { _ in nil }
        // Separated from 10 s to 30 s.
        StemsLookup.findPart = { _, from, to in from >= Int(10 * StemsFile.rate) && to <= Int(30 * StemsFile.rate) ? partial : nil }

        XCTAssertEqual(LiveNotesTranscriber.stems(for: song, around: 15 ... 20)?.heard, 13 ... 22)
        XCTAssertEqual(LiveNotesTranscriber.stems(for: song, around: 11 ... 20)?.heard, 11 ... 22)
        XCTAssertEqual(LiveNotesTranscriber.stems(for: song, around: 20 ... 29)?.heard, 18 ... 29)
        XCTAssertEqual(LiveNotesTranscriber.stems(for: song, around: 10.5 ... 29.5)?.heard, 10.5 ... 29.5)
        XCTAssertNil(LiveNotesTranscriber.stems(for: song, around: 25 ... 35))
        XCTAssertEqual(LiveNotesTranscriber.withContext(1 ... 5), 0 ... 7)
    }
}
