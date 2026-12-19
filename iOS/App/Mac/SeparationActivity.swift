import ActivityKit
import Foundation
import os
import UIKit

/// Starts, updates and ends the Live Activity of the accurate separation that this iPhone asked a Mac for. It starts
/// with the separation, which starts in the app, and shows on the Lock Screen and in the Dynamic Island until the
/// stems are on the iPhone (then it shows the separation as done for a while), until it is stopped, or after a
/// failure. While the app is suspended, its bar and its time left run on toward the time that the Mac gave last, and
/// the app corrects them whenever it runs: in front, in the background while a song plays, and in the background
/// refresh. Updates are local, with no pushes.
@MainActor
final class SeparationActivity {
    typealias State = SeparationActivityAttributes.ContentState

    static let shared = SeparationActivity()

    private var activity: Activity<SeparationActivityAttributes>?
    /// The person removed the activity from the Lock Screen: it stays away until the next separation starts.
    private var removed = false
    private var lastSent: State?
    private var sentAt = Date.distantPast
    /// The activity of a separation that ended stays on the Lock Screen this long, with how it ended.
    private static let doneShown: TimeInterval = 15 * 60
    private static let failedShown: TimeInterval = 60 * 60
    private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Accurate")

    /// At launch: takes over the activity of a separation that runs on from before, and ends the ones that nothing
    /// follows any more.
    func attach(_ stems: AccurateStems) {
        let running = Activity<SeparationActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        if stems.request != nil, let first = running.first {
            activity = first
            for other in running.dropFirst() { Task { await other.end(nil, dismissalPolicy: .immediate) } }
        } else {
            for other in running { Task { await other.end(nil, dismissalPolicy: .immediate) } }
        }
        sync(stems)
    }

    /// Follows the separation's phase. A failure ends the activity with the failure shown; a busy Mac has none.
    func sync(_ stems: AccurateStems) {
        guard let request = stems.request, let phase = stems.phase, let mac = stems.requestMac else { return }
        guard let state = Self.state(phase, mac: mac.name) else {
            return end(nil, after: nil)
        }
        if state.step == .failed {
            if activity != nil { end(state, after: Self.failedShown) }
            return
        }
        if let activity, activity.activityState == .active || activity.activityState == .stale {
            update(state)
        } else {
            if activity?.activityState == .dismissed { removed = true }
            activity = nil
            if !removed { start(title: request.title, state) }
        }
    }

    /// A new separation starts, which gets an activity again after one was removed.
    func began() {
        removed = false
    }

    /// The stems arrived (`done`), or the separation was stopped, which takes the activity away at once.
    func finish(done: Bool) {
        guard let lastSent else { return end(nil, after: nil) }
        if done {
            var state = lastSent
            state.step = .done
            state.progress = 1
            state.from = nil
            state.until = nil
            state.checked = Date()
            end(state, after: Self.doneShown)
        } else {
            end(nil, after: nil)
        }
    }

    // MARK: Content

    /// What the activity shows for the phase, or nil for a phase that has no activity.
    static func state(_ phase: AccurateStems.Phase, mac: String) -> State? {
        let now = Date()
        func state(_ step: State.Step, _ progress: Double) -> State {
            State(step: step, progress: min(1, max(0, progress)), mac: mac, checked: now)
        }
        switch phase {
        case let .sending(progress): return state(.sending, progress)
        case let .model(progress): return state(.model, progress)
        case let .separating(progress, secondsLeft):
            var separating = state(.separating, progress)
            // The bar starts where the separation is now and fills at the pace that the time left gives.
            if let secondsLeft, secondsLeft > 0, progress < 1 {
                let done = progress / (1 - progress) * secondsLeft
                separating.from = now.addingTimeInterval(-done)
                separating.until = now.addingTimeInterval(secondsLeft)
            }
            return separating
        case let .waiting(progress): return state(.waiting, progress)
        case let .paused(progress): return state(.paused, progress)
        case let .downloading(progress): return state(.downloading, progress)
        case .failed: return state(.failed, 0)
        case .busy: return nil
        }
    }

    /// Past the moment that the Mac expected to finish, the activity shows when the app last heard from the Mac.
    private static func staleDate(_ state: State) -> Date? {
        state.until.map { $0.addingTimeInterval(120) }
    }

    // MARK: Activity

    private func start(title: String, _ state: State) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // Only one separation runs at a time, so an activity left from another one goes.
        for other in Activity<SeparationActivityAttributes>.activities { Task { await other.end(nil, dismissalPolicy: .immediate) } }
        do {
            activity = try Activity.request(attributes: SeparationActivityAttributes(title: title),
                                            content: ActivityContent(state: state, staleDate: Self.staleDate(state)), pushType: nil)
            lastSent = state
            sentAt = Date()
            log.info("accurate: Live Activity started for \(title, privacy: .public)")
        } catch {
            // iOS refuses a new activity while the app is in the background: the next sync in front asks again.
            log.info("accurate: no Live Activity: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func update(_ state: State) {
        guard let activity else { return }
        if let lastSent, !Self.differs(state, from: lastSent), Date().timeIntervalSince(sentAt) < 30 { return }
        lastSent = state
        sentAt = Date()
        Task { await activity.update(ActivityContent(state: state, staleDate: Self.staleDate(state))) }
    }

    /// A change worth an update: another step, a percent more, or an end that moved by more than half a minute.
    private static func differs(_ state: State, from last: State) -> Bool {
        if state.step != last.step || state.mac != last.mac { return true }
        if abs(state.progress - last.progress) >= 0.01, !state.runs { return true }
        guard let until = state.until, let before = last.until else { return state.until != last.until }
        return abs(until.timeIntervalSince(before)) > 30
    }

    private func end(_ state: State?, after seconds: TimeInterval?) {
        guard let activity else { return }
        self.activity = nil
        lastSent = nil
        let content = state.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = seconds.map { .after(Date().addingTimeInterval($0)) } ?? .immediate
        Task { await activity.end(content, dismissalPolicy: policy) }
        log.info("accurate: Live Activity ended\(state.map { " as \($0.step.rawValue)" } ?? "", privacy: .public)")
    }
}
