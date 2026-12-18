import ActivityKit
import Foundation
import os

/// Starts, updates and ends the Live Activity of an album that a paired Mac adds (`AlbumActivityAttributes`). The Mac
/// goes on while iOS keeps Muskey suspended, so the activity keeps the album on the Lock Screen: updated whenever the
/// app runs, with the time that it last heard from the Mac once that is more than 10 minutes ago. It ends with the
/// album added (shown for 15 minutes), or stopped or failed (shown for an hour), and at once when the add is dismissed.
@MainActor
final class AlbumActivity {
    typealias State = AlbumActivityAttributes.ContentState

    static let shared = AlbumActivity()

    private var activity: Activity<AlbumActivityAttributes>?
    private var url: URL?
    private var lastSent: State?
    private var sentAt = Date.distantPast
    /// The person removed the activity from the Lock Screen: it stays away until another album is added.
    private var removed: URL?
    private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "AlbumAdd")

    /// Follows the add that the songs face shows.
    func sync(_ adding: AlbumAdding?, ending: Bool) {
        guard let adding, adding.place == .mac else { return end(nil, after: nil) }
        let title = adding.status?.title ?? adding.details?.title ?? adding.url.host() ?? "Album"
        let state = Self.state(adding, ending: ending)
        if activity == nil, state.step == .adding { adopt(title) }
        if let activity, url == adding.url, activity.activityState == .active || activity.activityState == .stale {
            switch state.step {
            case .adding: update(state)
            case .added: end(state, after: 15 * 60)
            case .stopped, .failed: end(state, after: 60 * 60)
            }
            return
        }
        if activity?.activityState == .dismissed, url == adding.url { removed = adding.url }
        activity = nil
        guard state.step == .adding, removed != adding.url else { return }
        start(title: title, url: adding.url, state)
    }

    private static func state(_ adding: AlbumAdding, ending: Bool) -> State {
        let completed = adding.status?.completed ?? 0
        let total = adding.status?.total ?? 0
        let place = "Adding on \(adding.mac ?? "the Mac")"
        let step: State.Step = adding.added ? .added : adding.stopped ? .stopped : adding.failed ? .failed : .adding
        let line = switch step {
        case .adding: ending ? "Stopping" : adding.count.map { "\(place) · \($0)" } ?? place
        case .added:
            adding.keptSongs.map { $0 == 1 ? "1 song added" : "\($0) songs added" } ?? (total == 1 ? "1 song added" : "\(total) songs added")
        case .stopped, .failed: adding.failure
        }
        return State(step: step, line: line, completed: completed, total: total, progress: adding.status?.progress, checked: Date())
    }

    /// At launch, the activity of an add that went on while Muskey was closed is taken over by its album's name.
    private func adopt(_ title: String) {
        let running = Activity<AlbumActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        guard let match = running.first(where: { $0.attributes.title == title }) else { return }
        activity = match
        for other in running where other.id != match.id { Task { await other.end(nil, dismissalPolicy: .immediate) } }
    }

    private func start(title: String, url: URL, _ state: State) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        for other in Activity<AlbumActivityAttributes>.activities { Task { await other.end(nil, dismissalPolicy: .immediate) } }
        do {
            activity = try Activity.request(attributes: AlbumActivityAttributes(title: title),
                                            content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(10 * 60)), pushType: nil)
            self.url = url
            removed = nil
            lastSent = state
            sentAt = Date()
            log.info("album: Live Activity started for \(title, privacy: .public)")
        } catch {
            log.info("album: no Live Activity: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The Mac answers every second while Muskey is open: the activity changes with each song, and every half minute.
    private func update(_ state: State) {
        guard let activity else { return }
        if let lastSent, lastSent.line == state.line, Date().timeIntervalSince(sentAt) < 30 { return }
        lastSent = state
        sentAt = Date()
        Task { await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(10 * 60))) }
    }

    private func end(_ state: State?, after seconds: TimeInterval?) {
        guard let activity else { return }
        self.activity = nil
        lastSent = nil
        let content = state.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = seconds.map { .after(Date().addingTimeInterval($0)) } ?? .immediate
        Task { await activity.end(content, dismissalPolicy: policy) }
        log.info("album: Live Activity ended\(state.map { " as \($0.step.rawValue)" } ?? "", privacy: .public)")
    }
}
