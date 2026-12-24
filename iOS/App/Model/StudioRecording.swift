import Foundation

// A saved recording, which the recording screen lists, and the Recordings box shows on the iPhone, the iPad and the
// Apple TV.

/// A saved recording or a draft, for the list on the back of the field.
struct StudioRecording: Identifiable, Equatable, Sendable {
    /// A project's id, or `file:<file name>` for a recording in Muskey/Recordings that has no project (made before
    /// the recording screen existed). Opening one of those makes a project for it.
    let id: String
    var name: String
    var key: String?
    var bpm: Double?
    var duration: TimeInterval
    /// When it was last recorded or saved.
    var date: Date
    /// There are changes since the last Save, or it was never saved.
    var unsaved: Bool
    /// The saved file in Muskey/Recordings, nil for a draft that was never saved.
    var file: URL?
    /// 48 levels from 0 to 1 for the row's small waveform.
    var peaks: [Float]
    /// How many parts the session view shows, 0 when they weren't counted.
    var parts = 0
    var markers = 0
    /// It was never played since it was recorded, so its sleeve on the Recordings box carries a New badge. False for
    /// recordings made before this was kept, which can't tell.
    var isNew = false

    /// The length from which a recording is a session, whose row offers Review.
    static let sessionLength: TimeInterval = 300

    /// It was saved, and nothing changed since: Review becomes Edit recording.
    var reviewed: Bool { file != nil && !unsaved }

    /// A long recording, which the session view splits into parts.
    var isSession: Bool { duration >= Self.sessionLength && parts > 0 }
}
