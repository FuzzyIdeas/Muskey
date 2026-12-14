import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "AppStore")

/// The App Store link of Muskey for iPhone and iPad, for Settings > Remote and the web remote. Muskey looks it up at
/// every launch, then once a day while it runs. The time of the last lookup is kept only in memory, so a lookup that
/// failed is tried again at the next launch or a day later.
@MainActor
final class AppStoreLink: ObservableObject {
    static let shared = AppStoreLink()

    /// The listing that the last answer found, or nil while the App Store has none.
    @Published private(set) var listing: AppStoreLookup.Listing? = AppStoreLink.current

    private var lastAttempt: Date?
    private var asking = false
    private var timer: Timer?

    /// `--test-appstore-id 1234567890` shows that ID as if the App Store listed it, and `--test-appstore-id none` shows
    /// nothing. Neither sends a request or changes the defaults.
    nonisolated private static var testID: String? { TestFlags.value("--test-appstore-id") }

    /// The kept listing, read from the defaults on any thread, for the web remote's page and `/api/settings`.
    nonisolated static var current: AppStoreLookup.Listing? {
        if let id = testID {
            guard AppStoreLookup.isID(id) else { return nil }
            return AppStoreLookup.Listing(id: id, page: AppStoreLookup.page(nil, id: id))
        }
        return AppStoreLookup.load(.standard)
    }

    func start() {
        guard Self.testID == nil else {
            log.info("app store: test listing \(Self.current?.id ?? "none", privacy: .public)")
            return
        }
        lookUpIfDue()
        // An hourly check, so a Mac that slept through the day still asks soon after it wakes.
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in AppStoreLink.shared.lookUpIfDue() }
        }
    }

    private func lookUpIfDue() {
        let now = Date()
        guard !asking, AppStoreLookup.isDue(lastAttempt: lastAttempt, now: now) else { return }
        lastAttempt = now
        asking = true
        Task { @MainActor in
            let answer = await AppStoreLookup.fetch()
            asking = false
            guard let answer else {
                log.info("app store: lookup failed, the kept listing stays")
                return
            }
            switch answer {
            case let .found(found):
                log.info("app store: listed as \(found.id, privacy: .public) at \(found.page.absoluteString, privacy: .public)")
            case .notListed:
                log.info("app store: not listed")
            }
            AppStoreLookup.save(answer, to: .standard)
            let kept = AppStoreLookup.load(.standard)
            if listing != kept { listing = kept }
        }
    }
}
