@testable import Muskey
import XCTest

@MainActor
final class SyncActivityTests: XCTestCase {
    override func tearDown() async throws {
        SyncActivity.shared.mock(nil)
    }

    func testARunIsLargeWhenFirstManyBigOrSlow() {
        XCTAssertTrue(SyncActivity.isLarge(first: true, total: 0, bytesTotal: 0, elapsed: 0))
        XCTAssertTrue(SyncActivity.isLarge(first: false, total: 20, bytesTotal: 0, elapsed: 0))
        XCTAssertTrue(SyncActivity.isLarge(first: false, total: 1, bytesTotal: 200_000_000, elapsed: 0))
        XCTAssertTrue(SyncActivity.isLarge(first: false, total: 1, bytesTotal: 0, elapsed: 15))
        XCTAssertFalse(SyncActivity.isLarge(first: false, total: 19, bytesTotal: 199_999_999, elapsed: 14.9))
    }

    func testFailureTexts() {
        let mac = "Studio Mac"
        XCTAssertNil(SyncActivity.failureText(CancellationError(), mac: mac, failedFiles: 0))
        XCTAssertNil(SyncActivity.failureText(URLError(.cancelled), mac: mac, failedFiles: 3))
        XCTAssertNil(SyncActivity.failureText(SyncFailure.stopped, mac: mac, failedFiles: 0))
        XCTAssertNil(SyncActivity.failureText(MacLink.Failure.noSyncedFolder, mac: mac, failedFiles: 0))
        XCTAssertEqual(SyncActivity.failureText(URLError(.timedOut), mac: mac, failedFiles: 12), "Studio Mac can't be reached")
        XCTAssertEqual(SyncActivity.failureText(MacLink.Failure.unreachable(mac), mac: mac, failedFiles: 0), "Studio Mac can't be reached")
        XCTAssertEqual(SyncActivity.failureText(SyncFailure.incomplete, mac: mac, failedFiles: 1), "1 file couldn't be synced")
        XCTAssertEqual(SyncActivity.failureText(SyncFailure.changed, mac: mac, failedFiles: 12_480), "12\u{202F}480 files couldn't be synced")
        XCTAssertEqual(SyncActivity.failureText(CocoaError(.fileWriteOutOfSpace), mac: mac, failedFiles: 1), "Not enough storage")
        XCTAssertEqual(SyncActivity.failureText(SyncFailure.unreadable, mac: mac, failedFiles: 0), "The Muskey folder can't be read")
    }

    func testOnlyAManualOrLargeFailureShowsUntilASyncGoesThrough() {
        let activity = SyncActivity.shared
        activity.mock(nil)
        activity.begin(mac: "Studio Mac", first: false) {}
        activity.update(SyncProgress(total: 2, bytesTotal: 10))
        XCTAssertEqual(activity.run?.total, 2)
        XCTAssertEqual(activity.run?.large, false)
        activity.end(URLError(.timedOut), manual: false)
        XCTAssertNil(activity.run)
        XCTAssertNil(activity.failure, "a small sync that ran on its own fails quietly")

        activity.begin(mac: "Studio Mac", first: false) {}
        activity.end(URLError(.timedOut), manual: true)
        XCTAssertEqual(activity.failure, "Studio Mac can't be reached")

        activity.begin(mac: "Studio Mac", first: false) {}
        activity.stop()
        XCTAssertNil(activity.run, "the pill goes away as soon as the sync is stopped")
        activity.end(URLError(.cancelled), manual: true)
        XCTAssertEqual(activity.failure, "Studio Mac can't be reached", "a stopped sync changes nothing")

        activity.begin(mac: "Studio Mac", first: false) {}
        activity.end(nil, manual: false)
        XCTAssertNil(activity.failure)
    }

    func testPauseKeepsTheRunUntilTheResumedSyncBegins() {
        let activity = SyncActivity.shared
        activity.mock(nil)
        activity.begin(mac: "Studio Mac", first: false) {}
        activity.update(SyncProgress(total: 480, bytesTotal: 480, done: 120, bytesDone: 120))
        activity.pause()
        activity.stop()
        activity.end(CancellationError(), manual: false)
        XCTAssertNil(activity.run)
        XCTAssertEqual(activity.paused?.done, 120, "the pill keeps the paused run")
        XCTAssertNil(activity.failure)

        activity.resume()
        XCTAssertNotNil(activity.paused, "the paused run shows until the next run begins")
        activity.begin(mac: "Studio Mac", first: false) {}
        XCTAssertNil(activity.paused)
        XCTAssertEqual(activity.run?.large, true, "a resumed sync shows while the folders are compared")
        activity.end(nil, manual: true)

        activity.begin(mac: "Studio Mac", first: false) {}
        activity.pause()
        activity.stop()
        activity.end(CancellationError(), manual: false)
        activity.resume()
        activity.end(URLError(.timedOut), manual: true)
        XCTAssertNil(activity.paused, "a resumed sync that fails before it begins ends the pause")
        XCTAssertEqual(activity.failure, "Studio Mac can't be reached")
    }
}
