import AppIntents
import AVFoundation
import os
import UIKit

/// A new recording started away from the recording screen: by the Record control (Control Center, the Lock Screen, the
/// Action button), the App Shortcut, or the Home Screen's quick action. All of them start it here, so they agree on
/// what happens when a recording already runs and while CarPlay is connected.
@MainActor
enum QuickRecording {
    enum Outcome: Equatable {
        case recording
        /// A recording ran already and goes on: a new one would have cut it short.
        case alreadyRecording
        /// Recording isn't possible now (no studio, or CarPlay connected).
        case refused
        /// The microphone didn't start, or waits for its permission.
        case failed
    }

    /// The microphone can start without asking for its permission first, which only works in front.
    static var microphoneAllowed: Bool {
        ProcessInfo.processInfo.arguments.contains("--mock") || StudioDebugInput.current != nil
            || AVAudioApplication.shared.recordPermission == .granted
    }

    /// Opens a new recording and records into it, with the recording screen up, so that it shows the recording when
    /// the app opens. The player pauses first, since the microphone would hear it. The recording's Live Activity starts
    /// before the microphone, because iOS stops a recording that an `AudioRecordingIntent` started without one.
    /// `closeOnFailure` closes a recording that didn't start, with its activity, for an attempt in the background that
    /// nobody sees.
    @discardableResult
    static func start(from source: String, closeOnFailure: Bool = false) -> Outcome {
        guard let model = AppModel.shared, let studio = model.studio else { return .refused }
        #if APPSTORE
            // The recording screen stays closed while CarPlay is connected, as Record on the songs face does.
            guard !model.carPlayConnected else {
                Logger.recording.info("New Recording from \(source, privacy: .public) refused: CarPlay is connected")
                return .refused
            }
        #endif
        if RecordingActivity.recording(studio.state) {
            Logger.recording.info("New Recording from \(source, privacy: .public): a recording runs already and goes on")
            return .alreadyRecording
        }
        Logger.recording.info("New Recording from \(source, privacy: .public), \(freeSpace, privacy: .public) free")
        model.player.pause()
        RecordingEntry.onList = false
        model.recordingScreen = true
        RecordingActivity.shared.begin(studio)
        studio.dismissFailure()
        studio.newRecording()
        studio.record()
        if RecordingActivity.recording(studio.state) {
            RecordingActivity.shared.began()
            return .recording
        }
        if let failure = studio.failure {
            Logger.recording.error("New Recording from \(source, privacy: .public) didn't start: \(String(describing: failure), privacy: .public)")
        } else {
            Logger.recording.info("New Recording from \(source, privacy: .public) waits for the microphone permission")
        }
        if closeOnFailure {
            studio.close()
            model.recordingScreen = false
        }
        // A recording that didn't start leaves no activity at 0:00 behind. One that waits for the microphone permission
        // gets a new activity once it records.
        RecordingActivity.shared.began()
        return .failed
    }

    /// Waits until the app is in front, at most `timeout`: `continueInForeground` can return before it is.
    static func waitUntilActive(timeout: Duration = .seconds(3)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while UIApplication.shared.applicationState != .active, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The disk space left for the clips, which take about 690 MB an hour in mono and twice that in stereo.
    private static var freeSpace: String {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let values = try? support.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = values?.volumeAvailableCapacityForImportantUsage else { return "unknown disk space" }
        return String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }
}

/// The Home Screen's quick action: a long press on the app's icon offers New Recording (UIApplicationShortcutItems in
/// the Info.plist), which opens the recording screen and records.
@MainActor
enum QuickActions {
    static let newRecording = "com.lowtechguys.Muskey.new-recording"
    private static var waiting: NSObjectProtocol?

    /// Performs one of Muskey's quick actions. Returns false for an item that isn't one.
    @discardableResult
    static func perform(_ item: UIApplicationShortcutItem) -> Bool {
        perform(type: item.type)
    }

    @discardableResult
    static func perform(type: String) -> Bool {
        guard type == newRecording else { return false }
        Logger.recording.info("Home Screen quick action: New Recording")
        whenActive { QuickRecording.start(from: "the Home Screen quick action") }
        return true
    }

    /// The microphone starts once the app is in front, which it isn't yet while the scene of a launch connects.
    private static func whenActive(_ work: @escaping @MainActor () -> Void) {
        if UIApplication.shared.applicationState == .active { return work() }
        if let waiting { NotificationCenter.default.removeObserver(waiting) }
        waiting = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if let waiting = QuickActions.waiting { NotificationCenter.default.removeObserver(waiting) }
                QuickActions.waiting = nil
                work()
            }
        }
    }

    /// `--quick-action=new-recording` performs the quick action at launch, for the UI tests and for a recording with the
    /// real microphone in the simulator.
    static func applyLaunchFlag() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.first(where: { $0.hasPrefix("--quick-action=") }) else { return }
        perform(type: flag.dropFirst("--quick-action=".count) == "new-recording" ? newRecording : String(flag))
    }
}

/// The scene delegate of the app's windows, which SwiftUI creates beside its own and tells about a quick action picked
/// while the app runs. A quick action that launches the app comes with the scene's connection options instead, here
/// and in `AppDelegate.application(_:configurationForConnecting:options:)`, which UIKit calls only for a new scene
/// session. Both may see the same action, which runs once.
@MainActor
final class MuskeySceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let item = connectionOptions.shortcutItem { QuickActions.perform(item) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem) async -> Bool {
        QuickActions.perform(shortcutItem)
    }
}

/// New Recording for Siri and Spotlight, and for the Action button's Shortcut option.
struct MuskeyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewRecordingIntent(),
                    phrases: [
                        "Start a recording in \(.applicationName)",
                        "New recording in \(.applicationName)",
                        "Record with \(.applicationName)",
                    ],
                    shortTitle: "New Recording",
                    systemImageName: "record.circle")
        AppShortcut(intent: PlaySomethingIntent(),
                    phrases: [
                        "Play something on \(.applicationName)",
                        "Play something in \(.applicationName)",
                        "Play music on \(.applicationName)",
                        "Shuffle \(.applicationName)",
                    ],
                    shortTitle: "Play Something",
                    systemImageName: "shuffle")
    }
}
