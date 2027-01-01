import AVFoundation
import SwiftUI

@main
struct MuskeyApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(AppModel.shared).environment(\.covers, AppModel.shared)
                .testAnimationsOff()
                .onOpenURL { url in AppModel.shared.handle(url) }
                // A link that the Share sheet couldn't open the app with waits in the App Group.
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                    AppModel.shared.takeSharedLink()
                    AppModel.shared.tvResumed()
                    #if !APPSTORE
                        // A setup of the language model copied into the app's container from a Mac.
                        LanguageSettings.shared.importIfThere()
                    #endif
                }
        }
        .commands { ControlsCommands() }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated {
            // Before any window, so every text field and text view is made without autocorrection and predictions.
            AppFront.watch()
            QuietTextInput.install()
            ArtistCompletion.install()
            Services.start()
            #if !APPSTORE
                LanguageSettings.shared.importIfThere()
            #endif
        }
        Task.detached(priority: .utility) { LocalFolder.emptyTrash() }
        // Songs stored twice in the Muskey folder, from before the sync cloned them, take the space of one file.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(30))
            CopySharing.start(root: Library.folder)
        }
        return true
    }

    /// The app's windows get a scene delegate of their own beside SwiftUI's, for the Home Screen's quick action, and a
    /// quick action that launched the app is performed once the app is in front. CarPlay's scene stays as the Info.plist
    /// describes it.
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        guard connectingSceneSession.role == .windowApplication else { return connectingSceneSession.configuration }
        if let item = options.shortcutItem { QuickActions.perform(item) }
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = MuskeySceneDelegate.self
        return configuration
    }

    /// The songs face turns to landscape, and every other screen stays upright.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { OrientationLock.mask }
    }

    /// iOS woke the app for a model download that ended while it was in the background.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated {
            guard identifier == LiveModelStore.sessionIdentifier else { return completionHandler() }
            LiveModelStore.backgroundEventsDone = completionHandler
            _ = LiveModelStore.shared
        }
    }
}

/// Builds the app's model with the real parts, or with mocks for UI tests and previews.
@MainActor
enum Services {
    static func start() {
        guard AppModel.shared == nil else { return }
        defer {
            if let model = AppModel.shared {
                NowPlayingHub.start(model)
                ScreenAwake.attach(model)
                PlaylistSyncs.shared.start(model)
            }
        }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--mock") {
            // A link that an earlier share left behind would show up in the search bar of every test.
            ShareInbox.clear()
            if args.contains("--seed-library") { LibraryDeletion.seedForTests() }
            AppModel.shared = MockServices.model(scenario: args.first { $0.hasPrefix("--scenario=") }.map { String($0.dropFirst(11)) })
            return
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        AppModel.shared = AppModel(engine: LiveServices.engine(), mac: LiveServices.mac(), lyrics: LiveServices.lyrics(),
                                   analyzer: LiveServices.analyzer(), models: LiveServices.models(),
                                   recorder: LiveServices.recorder(), studio: LiveServices.studio(), notes: LiveServices.notes(),
                                   links: LiveServices.links())
        // No song is loaded at launch, so the app opens on the songs instead of an empty record.
        AppModel.shared.face = .songs
        // The Mac's songs of its last answer show at once, also in the car when the app starts in the background, and
        // whether the Mac answers or not. Its kept and cached songs play from the iPhone either way.
        if let link = AppModel.shared.macLink { AppModel.shared.library.macSongs = link.listedSongs() }
        TagEditPhone.install(AppModel.shared)
        TagRekey.install(AppModel.shared)
        Task {
            await AppModel.shared.library.scanLocal()
            // Tempos that an Analyze found before the octave choice read whole songs are judged again, once.
            AppModel.shared.checkTempos()
        }
    }
}
