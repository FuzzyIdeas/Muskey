import ActivityKit
import Foundation

/// The Live Activity of a recording: the time, the level, the kind of sound heard and a button that pauses or records,
/// on the Lock Screen and in the Dynamic Island. It lasts as long as the recording screen is up. Compiled into the app
/// and the MuskeyLive extension.
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Recording, or in the pre-roll before it.
        var recording: Bool
        /// Playing the recording back. The time runs as it does while recording.
        var playing: Bool = false
        /// When the current run of the timer started, or when the timer stopped while paused.
        var since: Date
        /// The time shown at `since`: the playhead, in seconds.
        var elapsed: TimeInterval
        var name: String
        /// The key and tempo heard ("A minor · 92 BPM"), empty before they are heard or when the name says the same.
        var details: String
        /// Six bars from 0 to 1, the oldest first: the level over the last second. All 0 while paused.
        var levels: [Double]
        /// The markers dropped with Mark, shown beside the Mark button once there are any.
        var marks: Int = 0
        /// The kind of sound heard now, while recording. Nil while paused or playing, and before the first sound is
        /// sorted.
        var heard: RecordingHeard? = nil
        /// The last five minutes up to the playhead, the oldest first: one letter of `RecordingHeard` for every five
        /// seconds, and a space for time before the recording or not sorted yet. Empty while playing.
        var history: String = ""
        /// The recording paused itself after ten minutes of silence, and nothing recorded since.
        var stoppedBySilence: Bool = false

        /// The time runs.
        var running: Bool { recording || playing }

        /// The time shown at `date`, in seconds.
        func time(at date: Date) -> TimeInterval {
            running ? elapsed + max(0, date.timeIntervalSince(since)) : elapsed
        }

        /// The range for `Text(timerInterval:pauseTime:)`: it starts when the timer read 0:00.
        var timerRange: ClosedRange<Date> {
            let zero = since.addingTimeInterval(-elapsed)
            return zero ... zero.addingTimeInterval(24 * 3600)
        }

        /// Where the timer stands still: nil while it runs.
        var pauseTime: Date? { running ? nil : since }
    }

    /// The recording's name when the activity started. The content state has the current one.
    var name: String
}

/// A kind of sound as the recording sorts it, for the extension, which has no `SoundKind`: its name, its glyph and the
/// letter that stands for it in `ContentState.history`.
enum RecordingHeard: String, Codable, Hashable, CaseIterable, Sendable {
    case music, speech, noise, silence

    var letter: Character {
        switch self {
        case .music: "m"
        case .speech: "s"
        case .noise: "n"
        case .silence: "q"
        }
    }

    init?(letter: Character) {
        guard let kind = Self.allCases.first(where: { $0.letter == letter }) else { return nil }
        self = kind
    }

    var title: String {
        switch self {
        case .music: "Music"
        case .speech: "Speech"
        case .noise: "Noise"
        case .silence: "Silence"
        }
    }

    /// The glyphs of the session view's pills.
    var symbol: String {
        switch self {
        case .music: "music.note"
        case .speech: "text.bubble.fill"
        case .noise: "aqi.medium"
        case .silence: "speaker.slash.fill"
        }
    }
}
