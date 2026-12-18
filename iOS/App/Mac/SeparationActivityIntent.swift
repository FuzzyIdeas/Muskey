import AppIntents
import Foundation

/// The Stop button of the separation's Live Activity. The intent is compiled into the app and the MuskeyLive extension,
/// and iOS runs `perform()` in the app, which asks the Mac to stop before the press counts as done.
struct SeparationStopIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Accurate Stem Separation"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !MUSKEY_LIVE_EXTENSION
            await AppModel.shared?.accurate.stop()?.value
        #endif
        return .result()
    }
}

/// The Resume button of the separation's Live Activity, while the Mac's separation is paused.
struct SeparationResumeIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Resume Accurate Stem Separation"
    static let isDiscoverable = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !MUSKEY_LIVE_EXTENSION
            await AppModel.shared?.accurate.resume()?.value
        #endif
        return .result()
    }
}
