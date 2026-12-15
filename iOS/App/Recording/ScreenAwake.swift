import os
import UIKit

/// Keeps the screen on while a recording runs or counts in with the pre-roll, so the iPhone doesn't lock partway through
/// a take while it lies on a music stand. The screen dims and locks as usual again once the recording pauses or stops.
/// iOS applies the setting only while the app is in front.
@MainActor
enum ScreenAwake {
    private static var watcher: ChangeWatcher?

    static func attach(_ model: AppModel) {
        guard watcher == nil, let studio = model.studio else { return }
        watcher = ChangeWatcher({ _ = studio.state }) { update(studio.state) }
        update(studio.state)
    }

    private static func update(_ state: StudioState) {
        let awake = RecordingActivity.recording(state)
        guard UIApplication.shared.isIdleTimerDisabled != awake else { return }
        UIApplication.shared.isIdleTimerDisabled = awake
        Logger.recording.info("Screen \(awake ? "kept on while recording" : "may lock again", privacy: .public)")
    }
}
