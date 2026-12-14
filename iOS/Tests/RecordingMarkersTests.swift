import AVFoundation
@testable import Muskey
import XCTest

/// Markers, and a recording that goes on after a call or a change of microphone, on the studio without audio hardware
/// (the same way as RecordingStudioTests).
@MainActor
final class RecordingMarkersTests: XCTestCase {
    private let rate = 48000.0
    private let block = 480
    private var root: URL!
    private var folders: StudioFolders!
    private var savedPreRoll: Any?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "studio-markers-\(UUID().uuidString)")
        folders = StudioFolders(projects: root.appending(path: "Projects"), recordings: root.appending(path: "Recordings"))
        try FileManager.default.createDirectory(at: folders.recordings, withIntermediateDirectories: true)
        savedPreRoll = UserDefaults.standard.object(forKey: LiveRecordingStudio.preRollKey)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        UserDefaults.standard.set(savedPreRoll, forKey: LiveRecordingStudio.preRollKey)
    }

    // MARK: Helpers

    private func makeStudio() async -> LiveRecordingStudio {
        let studio = LiveRecordingStudio(output: .manual, folders: folders)
        await studio.startup?.value
        studio.preRoll = 0
        return studio
    }

    /// Runs the transport for `seconds`, with the microphone hearing a steady 0.3.
    private func run(_ studio: LiveRecordingStudio, _ seconds: Double) {
        var n = 0
        while n < Int(seconds * rate) {
            let (host, _) = studio.manualRender(block)
            studio.manualFeed([Float](repeating: 0.3, count: block), host: host)
            n += block
        }
    }

    /// Pauses, then lets one more block through, which ends the recording.
    private func stop(_ studio: LiveRecordingStudio) {
        studio.pause()
        let (host, _) = studio.manualRender(block)
        studio.manualFeed([Float](repeating: 0, count: block), host: host + StudioTransport.ticks(0.2))
    }

    private func savedProject(_ studio: LiveRecordingStudio) throws -> RecordingProjectFile {
        let id = try XCTUnwrap(studio.recordingID.flatMap(UUID.init(uuidString:)))
        return try XCTUnwrap(RecordingProjectFile.load(folders.project(id)))
    }

    private func assertSpans(_ spans: [ClosedRange<TimeInterval>], _ expected: [ClosedRange<TimeInterval>], accuracy: Double = 0.03,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(spans.count, expected.count, "\(spans)", file: file, line: line)
        for (span, want) in zip(spans, expected) {
            XCTAssertEqual(span.lowerBound, want.lowerBound, accuracy: accuracy, file: file, line: line)
            XCTAssertEqual(span.upperBound, want.upperBound, accuracy: accuracy, file: file, line: line)
        }
    }

    // MARK: Markers

    func testMarkersAreSortedSavedAtOnceAndSurviveACrash() async throws {
        let crashed = await makeStudio()
        XCTAssertNil(crashed.addMarker(at: 1), "no recording, no marker")
        crashed.newRecording()
        crashed.record()
        run(crashed, 1.0)
        XCTAssertNotNil(crashed.addMarker(at: 0.8))
        XCTAssertNotNil(crashed.addMarker(at: 0.3))
        XCTAssertNil(crashed.addMarker(at: 0.4), "a press within a quarter of a second of a marker makes no new one")
        XCTAssertNil(crashed.addMarker(at: -1))
        XCTAssertNil(crashed.addMarker(at: 30), "past the end of the recording")
        XCTAssertEqual(crashed.markers.map(\.time), [0.3, 0.8])
        XCTAssertTrue(crashed.unsaved)

        // No pause: the app stopped while recording. The markers are in project.json already.
        let json = try savedProject(crashed)
        XCTAssertEqual(json.state.markers?.map(\.time), [0.3, 0.8])
        let id = try XCTUnwrap(crashed.recordingID)

        let relaunched = await makeStudio()
        try await relaunched.open(id)
        XCTAssertEqual(relaunched.markers.map(\.time), [0.3, 0.8])
        XCTAssertEqual(relaunched.markers.map(\.id), json.state.markers?.map(\.id))
    }

    func testRemoveMarkerAndDiscardTakesMarkersBack() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 1.0)
        stop(studio)
        _ = try await studio.save(name: "Jam")
        XCTAssertFalse(studio.unsaved)
        XCTAssertTrue(studio.markers.isEmpty)
        let id = try XCTUnwrap(studio.recordingID)

        let first = try XCTUnwrap(studio.addMarker(at: 0.2))
        XCTAssertNotNil(studio.addMarker(at: 0.6))
        XCTAssertTrue(studio.unsaved)
        studio.removeMarker(first.id)
        XCTAssertEqual(studio.markers.map(\.time), [0.6])
        XCTAssertEqual(try savedProject(studio).state.markers?.map(\.time), [0.6])

        // Discard goes back to the save, which had no markers.
        studio.discard()
        XCTAssertTrue(studio.markers.isEmpty)
        try await studio.open(id)
        XCTAssertTrue(studio.markers.isEmpty)
        XCTAssertFalse(studio.unsaved)
    }

    func testProjectsFromBeforeMarkersStillLoad() throws {
        var state = ProjectState()
        state.markers = [ProjectMarker(id: UUID(), time: 1.5)]
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        XCTAssertNotNil(object["markers"])
        object["markers"] = nil
        let old = try JSONDecoder().decode(ProjectState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.markers)
        XCTAssertTrue(LiveRecordingStudio.shownMarkers(old).isEmpty)
    }

    // MARK: Going on after an interruption

    func testRecordingGoesOnInTheSameLaneAfterAnInterruption() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 1.0)
        studio.interruptionBegan()
        XCTAssertEqual(studio.state, .paused)
        studio.interruptionEnded(shouldResume: true)
        XCTAssertEqual(studio.state, .recording)
        run(studio, 0.5)
        stop(studio)
        XCTAssertEqual(studio.lanes.map(\.name), ["First take"])
        assertSpans(studio.lanes[0].spans, [0 ... 1.5])
        XCTAssertEqual(studio.duration, 1.5, accuracy: 0.03)
    }

    func testRecordingStaysPausedWhenIOSSaysNotToResume() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 0.5)
        studio.interruptionBegan()
        studio.interruptionEnded(shouldResume: false)
        XCTAssertEqual(studio.state, .paused)
        // A later interruption that ends with resume doesn't bring back the one before it.
        studio.interruptionEnded(shouldResume: true)
        XCTAssertEqual(studio.state, .paused)
    }

    func testRecordingGoesOnAfterTheMicrophoneChanges() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 1.0)
        studio.inputChanged(reset: false)
        XCTAssertEqual(studio.state, .recording)
        run(studio, 1.5)
        studio.inputChanged(reset: true)
        XCTAssertEqual(studio.state, .recording)
        run(studio, 0.5)
        stop(studio)
        XCTAssertEqual(studio.lanes.count, 1)
        assertSpans(studio.lanes[0].spans, [0 ... 3.0], accuracy: 0.05)
    }

    func testChangesRightAfterAResumeDontRecordAgainAndAgain() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 1.0)
        studio.inputChanged(reset: false)
        XCTAssertEqual(studio.state, .recording)
        // A change that the new engine brings about, a moment later.
        run(studio, 0.2)
        studio.inputChanged(reset: false)
        XCTAssertEqual(studio.state, .paused)
        stop(studio)
        assertSpans(studio.lanes[0].spans, [0 ... 1.2])
    }

    func testOverdubStaysPausedAfterAnInterruption() async throws {
        let studio = await makeStudio()
        studio.newRecording()
        studio.record()
        run(studio, 1.0)
        stop(studio)
        studio.seek(to: 0.2)
        studio.mode = .overdub
        studio.record()
        run(studio, 0.3)
        studio.interruptionBegan()
        studio.interruptionEnded(shouldResume: true)
        XCTAssertEqual(studio.state, .paused, "the song under the overdub played on, so the overdub doesn't go on")
    }

    // MARK: Live Activity

    func testActivityStateCarriesTheMarkerCount() throws {
        let state = RecordingActivity.state(studio: .recording, position: 12, name: "Recording 3", key: nil, bpm: nil, levels: [],
                                            now: Date(), last: nil, marks: 3)
        XCTAssertEqual(state.marks, 3)
        let decoded = try JSONDecoder().decode(RecordingActivityAttributes.ContentState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
        XCTAssertEqual(RecordingActivity.state(studio: .paused, position: 0, name: "Recording 3", key: nil, bpm: nil, levels: [],
                                               now: Date(), last: nil).marks, 0)
    }
}
