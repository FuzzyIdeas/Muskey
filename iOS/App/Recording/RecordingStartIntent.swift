import AppIntents
import Foundation
#if !MUSKEY_LIVE_EXTENSION
    import os
#endif

/// Starts a new recording: the Record control in Control Center, on the Lock Screen and on the Action button, the App
/// Shortcut for Siri and Spotlight, and the Shortcuts action. Compiled into the app and the MuskeyLive extension, which
/// shows the control, and performed in the app, which iOS starts in the background when it isn't running.
///
/// As an `AudioRecordingIntent` it may start the microphone without opening the app, on the condition that a Live
/// Activity runs for as long as it records, so the recording's Live Activity starts before the microphone does. When the
/// microphone can't start in the background (its permission was never asked for, or iOS refused it), the app opens on
/// the recording screen, which records from there.
struct NewRecordingIntent: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "New Recording"
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]
    /// The studio and the microphone are in the app, never in the extension that shows the control.
    static let allowedExecutionTargets: IntentExecutionTargets = [.main]

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !MUSKEY_LIVE_EXTENSION
            let mode = systemContext.currentMode
            var background = mode == .background
            // The permission prompt can only show in front.
            if background, !QuickRecording.microphoneAllowed {
                guard mode.canContinueInForeground else {
                    Logger.recording.error("New Recording: the microphone isn't allowed yet and the app can't open")
                    return .result()
                }
                Logger.recording.info("New Recording: the microphone isn't allowed yet, opening the app")
                try await continueInForeground(alwaysConfirm: false)
                await QuickRecording.waitUntilActive()
                background = false
            }
            let outcome = QuickRecording.start(from: background ? "an intent in the background" : "an intent", closeOnFailure: background)
            if outcome == .failed, background, mode.canContinueInForeground {
                Logger.recording.info("New Recording: the recording didn't start in the background, opening the app")
                try await continueInForeground(alwaysConfirm: false)
                await QuickRecording.waitUntilActive()
                QuickRecording.start(from: "an intent, after opening the app")
            }
        #endif
        return .result()
    }
}

/// The Mark button of the recording's Live Activity: drops a marker at the playhead while the recording runs or
/// plays. iOS runs `perform()` in the app, which has the studio, also while the app is in the background.
struct RecordingMarkIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mark"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !MUSKEY_LIVE_EXTENSION
            if let studio = AppModel.shared?.studio, studio.state != .paused {
                studio.addMarker(at: studio.position)
                // The new count shows before iOS takes the button's press as done.
                await RecordingActivity.shared.refresh()
            }
        #endif
        return .result()
    }
}
