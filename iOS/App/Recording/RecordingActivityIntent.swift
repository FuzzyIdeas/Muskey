import AppIntents
import Foundation

/// The round button of the recording's Live Activity. The intent is compiled into the app and the MuskeyLive
/// extension, and iOS runs `perform()` in the app, which has the studio, also while the app is in the background. It
/// is an `AudioRecordingIntent` as well, since Record on the Lock Screen may have to start the microphone again in
/// the background, after a phone call paused the recording.
struct RecordingToggleIntent: LiveActivityIntent, AudioRecordingIntent {
    static let title: LocalizedStringResource = "Pause or Record"
    static let isDiscoverable = false

    /// What the button showed when it was pressed: Pause, or Record. A button drawn before the latest update still
    /// does what it showed.
    @Parameter(title: "Pause", default: true)
    var pause: Bool

    init() {}

    init(pause: Bool) {
        self.pause = pause
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !MUSKEY_LIVE_EXTENSION
            if let studio = AppModel.shared?.studio {
                Self.apply(pause: pause, to: studio)
                // The new state shows before iOS takes the button's press as done.
                await RecordingActivity.shared.refresh()
            }
        #endif
        return .result()
    }
}

#if !MUSKEY_LIVE_EXTENSION
    extension RecordingToggleIntent {
        /// Pauses while the studio records or plays, and records while it is paused.
        @MainActor
        static func apply(pause: Bool, to studio: RecordingStudio) {
            if pause {
                if studio.state != .paused {
                    RecordingActivity.shared.pausedFromButton()
                    studio.pause()
                }
            } else if studio.state == .paused {
                // The Session screen may have left the playhead inside the recording. Record on the Lock Screen
                // continues the take at its end, and never records over what is there, unless a loop takes it over.
                if studio.loop == nil, studio.position < studio.duration - 0.05 { studio.seek(to: studio.duration) }
                studio.record()
            }
        }
    }
#endif
