import BackgroundTasks
import Foundation
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "FolderSync")

/// How far a sync of the folders is: the files of its plan with their bytes, and the ones that are done or failed.
/// SyncRun reports it once the plan is made, and as each file starts and ends.
struct SyncProgress: Equatable, Sendable {
    /// Files in the plan, and their bytes.
    var total = 0
    var bytesTotal: Int64 = 0
    /// Files copied, moved or removed, and their bytes.
    var done = 0
    var bytesDone: Int64 = 0
    /// Files whose copy, move or removal failed, and their bytes.
    var failed = 0
    var bytesFailed: Int64 = 0
    /// Files started so far, the one that runs now included.
    var started = 0
    /// The bytes of the file that runs now, 0 between files.
    var current: Int64 = 0
}

/// The folder sync that runs now, for the songs face's pill. Nil while no sync runs.
///
/// MacLink starts and ends each run, and SyncRun reports its progress. A run that turns out large while the app is in
/// front asks iOS for a continued processing task, which keeps the whole app running after it leaves the screen and
/// shows the sync with its progress on the Lock Screen and in the Dynamic Island. Without one (iOS refused it, and the
/// Simulator always does), the sync runs while the app is open, as before.
@MainActor @Observable final class SyncActivity {
    static let shared = SyncActivity()

    struct Run: Equatable {
        /// The paired Mac's name.
        var mac: String
        /// The first sync with this Mac (nothing synced before).
        var first: Bool
        /// Files copied, moved or removed so far.
        var done: Int
        /// Files in the plan; 0 while the sync compares the folders.
        var total: Int
        /// Bytes of the files that are done, and the part of the file that is being copied now.
        var bytesDone: Int64
        var bytesTotal: Int64
        /// First, or total >= 20 files, or bytesTotal >= 200 MB, or running for 15 s+.
        var large: Bool
        /// iOS keeps it running in the background (continued processing granted).
        var background: Bool
        var started: Date
    }

    private(set) var run: Run?
    /// The last sync that failed with an error worth showing (a large or manual one), until dismissed or a sync succeeds.
    /// A short line that says why: “Studio Mac can't be reached”, “3 files couldn't be synced”.
    private(set) var failure: String?

    func dismissFailure() {
        failure = nil
    }

    // MARK: Pause

    /// The run that Pause stopped, which the pill keeps showing with Resume. The syncs that run after a change or on a
    /// schedule wait while it is set, and any sync that a person starts resumes.
    private(set) var paused: Run?
    /// Resume was pressed: the paused run stays on the pill until the next run begins, which shows from its start, so
    /// the pill doesn't go away while the folders are compared again.
    @ObservationIgnored private(set) var resuming = false

    /// Pause on the pill: keeps the run as it is now, and the caller stops it.
    func pause() {
        guard let shown = live ?? run else { return }
        paused = shown
        resuming = false
        failure = nil
    }

    func resume() {
        if paused != nil { resuming = true }
    }

    // MARK: Large

    nonisolated static let largeFiles = 20
    nonisolated static let largeBytes: Int64 = 200_000_000
    nonisolated static let largeAfter: TimeInterval = 15

    /// A run that is worth a pill and a task that keeps it going in the background.
    nonisolated static func isLarge(first: Bool, total: Int, bytesTotal: Int64, elapsed: TimeInterval) -> Bool {
        first || total >= largeFiles || bytesTotal >= largeBytes || elapsed >= largeAfter
    }

    // MARK: Feeding

    /// The run as it is now, which `run` shows at most four times a second.
    @ObservationIgnored private var live: Run?
    @ObservationIgnored private var progress = SyncProgress()
    /// The part of the file that runs now which has crossed the network, 0…1.
    @ObservationIgnored private var partial = 0.0
    /// Names the file that runs now, for the progress of its transfer, which arrives from another thread.
    @ObservationIgnored private(set) var transferToken = 0
    /// The run was stopped, and its last reports are left out until it ends.
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var lastShown = Date.distantPast
    @ObservationIgnored private var trailing: Task<Void, Never>?
    @ObservationIgnored private var largeTimer: Task<Void, Never>?
    @ObservationIgnored private var onExpire: (@MainActor () -> Void)?
    @ObservationIgnored private var background: SyncBackground?
    @ObservationIgnored private var askedBackground = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    private static let interval: TimeInterval = 0.25

    private init() {
        // A run that turned large while the app was away asks for its task once the app is in front.
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SyncActivity.shared.refresh(force: true) }
        }
    }

    /// A sync with `mac` started. `onExpire` stops it, when iOS takes the background time back or it is stopped from
    /// the Lock Screen.
    func begin(mac: String, first: Bool, now: Date = Date(), onExpire: @escaping @MainActor () -> Void) {
        reset()
        self.onExpire = onExpire
        let resumed = resuming
        resuming = false
        if paused != nil { paused = nil }
        live = Run(mac: mac, first: first, done: 0, total: 0, bytesDone: 0, bytesTotal: 0, large: resumed, background: false, started: now)
        refresh(force: true)
        largeTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.largeAfter))
            guard !Task.isCancelled else { return }
            self?.refresh(force: true)
        }
    }

    /// The progress that SyncRun reports.
    func update(_ new: SyncProgress) {
        guard live != nil, !stopping else { return }
        let planned = progress.total == 0 && new.total > 0
        if new.started != progress.started {
            partial = 0
            transferToken += 1
        }
        progress = new
        refresh(force: planned)
    }

    /// The part of the file that runs now which has crossed the network, from the transfer named by `token`.
    func transferred(_ fraction: Double, token: Int) {
        guard live != nil, !stopping, token == transferToken, progress.current > 0, fraction > partial else { return }
        partial = min(1, fraction)
        refresh()
    }

    /// The run is being stopped: the pill goes away now, and the run ends once the file that runs now is put back.
    func stop() {
        guard live != nil, !stopping else { return }
        stopping = true
        trailing?.cancel()
        trailing = nil
        largeTimer?.cancel()
        run = nil
    }

    /// The run ended: with nil after it went through, or with the error that it failed with. A cancelled run changes
    /// nothing, and a run stopped before removing many files has a reminder of its own. A failure shows only for a run
    /// that a person started (`manual`) or a large one.
    func end(_ error: Error?, manual: Bool) {
        let ended = live
        let stopped = stopping
        let failedFiles = progress.failed
        endBackground(success: error == nil && !stopped)
        reset()
        // The sync that Resume started ended before it began, as when the Mac can't be reached: the pause ends, and a
        // failure shows in its place.
        if ended == nil, resuming, let held = paused {
            paused = nil
            resuming = false
            if let error, let text = Self.failureText(error, mac: held.mac, failedFiles: 0) { failure = text }
            return
        }
        guard !stopped else { return }
        guard let error else {
            failure = nil
            return
        }
        guard let ended, manual || ended.large, let text = Self.failureText(error, mac: ended.mac, failedFiles: failedFiles) else { return }
        log.info("sync: showing the failure \(text, privacy: .public)")
        failure = text
    }

    private func reset() {
        trailing?.cancel()
        trailing = nil
        largeTimer?.cancel()
        largeTimer = nil
        live = nil
        progress = SyncProgress()
        partial = 0
        stopping = false
        onExpire = nil
        askedBackground = false
        background?.end(success: false)
        background = nil
        if run != nil { run = nil }
    }

    // MARK: Showing

    private func refresh(force: Bool = false) {
        guard var current = live, !stopping else { return }
        current.done = progress.done
        current.total = progress.total
        current.bytesDone = progress.bytesDone + Int64(partial * Double(progress.current))
        current.bytesTotal = progress.bytesTotal
        if !current.large {
            current.large = Self.isLarge(first: current.first, total: current.total, bytesTotal: current.bytesTotal,
                                         elapsed: Date().timeIntervalSince(current.started))
        }
        live = current
        if current.large { askBackground() }
        show(force: force)
    }

    /// `run` changes at most four times a second, and the last change always lands.
    private func show(force: Bool) {
        let wait = Self.interval - Date().timeIntervalSince(lastShown)
        guard force || wait <= 0 else {
            if trailing == nil {
                trailing = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard let self, !Task.isCancelled else { return }
                    self.trailing = nil
                    self.show(force: true)
                }
            }
            return
        }
        trailing?.cancel()
        trailing = nil
        lastShown = Date()
        if run != live { run = live }
        if let live { background?.show(title: Self.title(live.mac), subtitle: Self.subtitle(done: live.done, total: live.total), fraction: fraction) }
    }

    /// The part of the run that is through, by bytes, or by files when they have none. Failed files count too, so the
    /// progress that iOS shows keeps moving.
    private var fraction: Double {
        guard progress.total > 0 else { return 0 }
        if progress.bytesTotal > 0 {
            let through = progress.bytesDone + progress.bytesFailed + Int64(partial * Double(progress.current))
            return min(1, Double(through) / Double(progress.bytesTotal))
        }
        return min(1, Double(progress.done + progress.failed) / Double(progress.total))
    }

    // MARK: Background

    private var inFront: Bool { UIApplication.shared.applicationState != .background }

    private func askBackground() {
        guard !askedBackground, background == nil, let current = live, inFront else { return }
        askedBackground = true
        background = SyncBackground.start(title: Self.title(current.mac), subtitle: Self.subtitle(done: current.done, total: current.total)) {
            [weak self] in self?.granted()
        } onExpire: { [weak self] in
            self?.expired()
        }
    }

    private func granted() {
        guard var current = live, !stopping else { return }
        log.info("sync: iOS keeps the sync going in the background")
        current.background = true
        live = current
        show(force: true)
    }

    private func expired() {
        guard live != nil else { return }
        log.notice("sync: iOS ended the background task, stopping the sync")
        endBackground(success: false)
        let stop = onExpire
        stop?()
    }

    private func endBackground(success: Bool) {
        background?.end(success: success)
        background = nil
        if var current = live, current.background {
            current.background = false
            live = current
        }
    }

    /// `Syncing with Studio Mac`, which iOS shows as the title of the task.
    static func title(_ mac: String) -> String { "Syncing with \(mac)" }

    /// `120 of 480 files`, which iOS shows under the title.
    static func subtitle(done: Int, total: Int) -> String {
        total > 0 ? "\(spacedCount(done)) of \(spacedCount(total)) files" : "Comparing folders"
    }

    // MARK: Failures

    /// What the pill says about a failed sync, or nil for a failure that it doesn't show: a sync that was stopped, one
    /// that waits for an answer before removing many files, and an iPhone without a Mac or a synced folder.
    static func failureText(_ error: Error, mac: String, failedFiles: Int) -> String? {
        if isCancellation(error) { return nil }
        switch error {
        case SyncFailure.stopped: return nil
        case let failure as MacLink.Failure:
            switch failure {
            case .noMac, .noSyncMac, .noSyncedFolder: return nil
            case .unreachable: return "\(mac) can't be reached"
            default: break
            }
        default: break
        }
        if isOutOfSpace(error) { return "Not enough storage" }
        if let error = error as? URLError, unreachableCodes.contains(error.code) { return "\(mac) can't be reached" }
        if failedFiles > 0 { return failedFiles == 1 ? "1 file couldn't be synced" : "\(spacedCount(failedFiles)) files couldn't be synced" }
        return error.localizedDescription
    }

    private static let unreachableCodes: Set<URLError.Code> = [
        .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed, .notConnectedToInternet,
        .secureConnectionFailed, .internationalRoamingOff, .dataNotAllowed, .callIsActive,
    ]

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private static func isOutOfSpace(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
            if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    // MARK: Mocks

    /// Sets the run and the failure as they are, for the mock Mac and the tests.
    func mock(_ run: Run?, failure: String? = nil) {
        reset()
        live = run
        self.run = run
        self.failure = failure
        paused = nil
        resuming = false
    }
}

/// Lets the progress of a file's transfer through once it moved by a percent, and at its end, since URLSession reports
/// it many times a second and from another thread.
final class SyncProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = 0.0

    func passes(_ fraction: Double) -> Bool {
        lock.withLock {
            guard fraction >= 1 || fraction - last >= 0.01 else { return false }
            last = fraction
            return true
        }
    }
}

/// A continued processing task for one large sync, like AlbumBackground's for an album. iOS keeps the whole app
/// running for it, and shows the sync with its progress on the Lock Screen and in the Dynamic Island.
@MainActor
private final class SyncBackground {
    /// Prefix of the task identifiers, which Info.plist permits as `com.lowtechguys.Muskey.folders.*`. It stays apart from
    /// `com.lowtechguys.Muskey.sync`, the identifier of the background refresh that syncs every 15 minutes or so.
    static let identifierPrefix = "com.lowtechguys.Muskey.folders."

    private var task: BGContinuedProcessingTask?
    private var ended = false
    private var shown: (title: String, subtitle: String, units: Int64)?
    private var latest: (title: String, subtitle: String, fraction: Double)
    private let onGrant: @MainActor () -> Void
    private let onExpire: @MainActor () -> Void

    private init(title: String, subtitle: String, onGrant: @escaping @MainActor () -> Void, onExpire: @escaping @MainActor () -> Void) {
        latest = (title, subtitle, 0)
        self.onGrant = onGrant
        self.onExpire = onExpire
    }

    /// Asks iOS to keep the sync running in the background. `onGrant` runs once iOS started the task, and never when iOS
    /// refused it, as the Simulator always does: the sync then runs while the app is open. Nil when the identifier isn't
    /// permitted.
    static func start(title: String, subtitle: String, onGrant: @escaping @MainActor () -> Void,
                      onExpire: @escaping @MainActor () -> Void) -> SyncBackground? {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--mock") {
            // `--sync-background` stands for an iPhone where iOS accepts the task, which the Simulator never does.
            guard arguments.contains("--sync-background") else { return nil }
            let background = SyncBackground(title: title, subtitle: subtitle, onGrant: onGrant, onExpire: onExpire)
            Task { @MainActor in onGrant() }
            return background
        }
        let background = SyncBackground(title: title, subtitle: subtitle, onGrant: onGrant, onExpire: onExpire)
        // Each sync registers its own identifier, since iOS stops an app that registers one identifier twice.
        let identifier = identifierPrefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak background] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask, let background else { return task.setTaskCompleted(success: false) }
                background.attach(task)
            }
        }
        guard registered else {
            log.error("sync: iOS didn't take the background task: \(identifier, privacy: .public) isn't permitted")
            return nil
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Run now or not at all, since a task that waits for its turn would start after the app left the front.
        request.strategy = .fail
        Task {
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                // The sync runs while the app is open, as before.
                log.notice("sync: iOS refused the background task: \(error.localizedDescription, privacy: .public)")
            }
        }
        return background
    }

    private func attach(_ task: BGContinuedProcessingTask) {
        guard !ended else { return task.setTaskCompleted(success: true) }
        self.task = task
        task.progress.totalUnitCount = 1000
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, !self.ended else { return }
                    self.onExpire()
                }
            }
        }
        update()
        onGrant()
    }

    func show(title: String, subtitle: String, fraction: Double) {
        latest = (title, subtitle, fraction)
        update()
    }

    private func update() {
        guard let task else { return }
        // iOS ends a task whose progress stops moving, so the part of a file that has arrived counts too.
        let units = Int64(min(999, max(0, latest.fraction * 1000)))
        if shown?.units != units { task.progress.completedUnitCount = units }
        if shown?.title != latest.title || shown?.subtitle != latest.subtitle { task.updateTitle(latest.title, subtitle: latest.subtitle) }
        shown = (latest.title, latest.subtitle, units)
    }

    /// The sync ended, went through or failed, or was stopped.
    func end(success: Bool) {
        guard !ended else { return }
        ended = true
        if let task {
            if success { task.progress.completedUnitCount = 1000 }
            task.setTaskCompleted(success: success)
        }
        task = nil
    }
}
