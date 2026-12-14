import BackgroundTasks
import Foundation
import Observation
import os
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Background")

/// Keeps the work that the iPhone does on a song going after Muskey leaves the screen: the separation of its
/// instruments, the transcription of an instrument's notes and the timing of its lyrics. One continued processing task
/// covers all of it, which iOS shows with a title, a subtitle and the progress on the Lock Screen and in the Dynamic
/// Island, and it lasts while any of the work runs.
///
/// iOS takes a task only while the app is in front, so a task starts with the first job and again when the app comes
/// back to the front with jobs left. Without one (iOS refused it, took it back, or the job started in the background),
/// the notes and the lyrics timing wait in the background (ModelCompute.held), iOS suspends the app shortly after it
/// leaves the screen unless a song plays, and the work goes on from where it was once the app is in front again. The GPU is asked for where the device can have it in the background (only some
/// iPads); everywhere else the models move to the CPU there (ModelCompute), and the instruments model waits when the CPU
/// doesn't have the memory for it (SeparationLimits).
@MainActor
@Observable
final class BackgroundWork {
    enum Kind: Int, Comparable {
        case lyrics, stems, notes

        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }

    /// One piece of work on a song, from its start to its end.
    @MainActor
    @Observable
    final class Job {
        let kind: Kind
        /// The song's id, and its title, which iOS shows.
        let key: String
        let song: String
        fileprivate(set) var step: String
        fileprivate(set) var progress = 0.0
        fileprivate var ended = false

        fileprivate init(kind: Kind, key: String, song: String, step: String) {
            self.kind = kind
            self.key = key
            self.song = song
            self.step = step
        }
    }

    enum Grant: Equatable {
        case none
        /// Submitted, and iOS hasn't started it yet.
        case asked
        case granted(gpu: Bool)
    }

    private(set) var jobs: [Job] = []
    private(set) var grant: Grant = .none
    @ObservationIgnored private var task: BGContinuedProcessingTask?
    @ObservationIgnored private var askedFor: String?
    @ObservationIgnored private var askedGPU = false
    /// Units of the task's progress: a thousand for each job that it covered, and the ones of the jobs that ended.
    @ObservationIgnored private var totalUnits: Int64 = 0
    @ObservationIgnored private var endedUnits: Int64 = 0
    @ObservationIgnored private var shownUnits: Int64 = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var keepAlive: UIBackgroundTaskIdentifier = .invalid

    /// The app has the Background GPU Access entitlement (`com.apple.developer.background-tasks.continued-processing.gpu`).
    /// A task still asks for the GPU only where `BGTaskScheduler.supportedResources` has it, since iOS refuses a request
    /// for a resource that the device can't give in the background.
    static let gpuEntitled = true

    /// Prefix of the task identifiers, which Info.plist permits as `com.lowtechguys.Muskey.work.*`.
    static let identifierPrefix = "com.lowtechguys.Muskey.work."

    // `--test-background-task[=gpu]` stands for an iPhone (or with `gpu`, an iPad) where iOS takes the task, which the
    // Simulator never does. `--test-background-expire=S` makes iOS take it back S seconds after the app leaves the
    // front, and `--test-background-gpu-refused` refuses the GPU to the models in the background, as an iPhone does.
    // They only work with `--mock`.
    private static let arguments = ProcessInfo.processInfo.arguments
    private static let testing = arguments.contains("--mock")
    private static let testTask: String? = testing ? arguments.first { $0 == "--test-background-task" || $0.hasPrefix("--test-background-task=") } : nil
    private static let testExpiry: Double? = testing
        ? arguments.first { $0.hasPrefix("--test-background-expire=") }.flatMap { Double($0.dropFirst(25)) } : nil
    static let testRefusesGPU = testing && arguments.contains("--test-background-gpu-refused")

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wentToBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cameToFront() }
        })
        // The app is still in the background state while it hears that it enters the front, and iOS takes a task only
        // in front: the task for the jobs left is asked for once the app is active.
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ask() }
        })
        if Self.testRefusesGPU { ModelCompute.simulateRefusal { SeparationLimits.gpuRefused } }
    }

    // MARK: Jobs

    /// Starts a job, and the task that covers it when the app is in front and no task runs yet.
    func begin(_ kind: Kind, key: String, song: String, step: String) -> Job {
        let job = Job(kind: kind, key: key, song: song, step: step)
        jobs.append(job)
        if task != nil || grant != .none {
            totalUnits += 1000
        }
        ask()
        show()
        return job
    }

    func update(_ job: Job, step: String? = nil, progress: Double? = nil) {
        guard !job.ended else { return }
        var changed = false
        if let step, step != job.step {
            job.step = step
            changed = true
        }
        if let progress, case let value = min(1, max(0, progress)), abs(value - job.progress) >= 0.001 {
            job.progress = value
            changed = true
        }
        if changed { show() }
    }

    func end(_ job: Job?) {
        guard let job, !job.ended else { return }
        job.ended = true
        jobs.removeAll { $0 === job }
        endedUnits += 1000
        if jobs.isEmpty { finish(success: true) } else { show() }
    }

    /// The job goes on while Muskey is in the background: a task covers it, and the processor that it needs can run
    /// there. The instruments model needs the GPU, or the memory to run on the CPU.
    func continues(_ job: Job?) -> Bool {
        guard let job else { return false }
        // A task that iOS took starts a moment later, so the button doesn't ask to keep Muskey open in between.
        let gpu: Bool
        switch grant {
        case .none: return false
        case .asked: gpu = askedGPU
        case let .granted(granted): gpu = granted
        }
        return job.kind != .stems || gpu || SeparationLimits.cpuFits
    }

    // MARK: Task

    private var inFront: Bool { UIApplication.shared.applicationState != .background }

    private func ask() {
        guard task == nil, grant == .none, !jobs.isEmpty, inFront else { return }
        // A separation that can only wait in the background gets no task, which would show a progress that stands still.
        let gpu = Self.testTask?.hasSuffix("=gpu") ?? (Self.gpuEntitled && BGTaskScheduler.supportedResources.contains(.gpu))
        guard jobs.contains(where: { $0.kind != .stems || gpu || SeparationLimits.cpuFits }) else { return }
        totalUnits = Int64(jobs.count) * 1000
        endedUnits = 0
        shownUnits = 0
        let (title, subtitle) = texts()
        if let test = Self.testTask {
            grant = .asked
            let gpu = test.hasSuffix("=gpu")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.grant == .asked else { return }
                self.granted(gpu: gpu)
            }
            return
        }
        // Each task registers its own identifier, since iOS stops an app that registers one identifier twice.
        let identifier = Self.identifierPrefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask, let self, self.askedFor == identifier, !self.jobs.isEmpty else {
                    return task.setTaskCompleted(success: true)
                }
                self.attach(task)
            }
        }
        guard registered else {
            log.error("iOS didn't take the task: \(identifier, privacy: .public) isn't permitted")
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Run now or not at all: a task that waits for its turn would start after the app left the front.
        request.strategy = .fail
        // Only some iPads can use the GPU in the background, and only with the Background GPU Access entitlement.
        askedGPU = Self.gpuEntitled && BGTaskScheduler.supportedResources.contains(.gpu)
        if askedGPU { request.requiredResources = .gpu }
        do {
            try BGTaskScheduler.shared.submit(request)
            askedFor = identifier
            grant = .asked
            // A task that runs now or not at all starts within a moment; one that never did leaves the work uncovered.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.grant == .asked, self.askedFor == identifier else { return }
                log.notice("iOS never started the task \(identifier, privacy: .public)")
                self.askedFor = nil
                self.grant = .none
                self.updateHold()
            }
        } catch {
            log.notice("iOS refused the task: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func attach(_ task: BGContinuedProcessingTask) {
        self.task = task
        task.progress.totalUnitCount = max(1000, totalUnits)
        task.expirationHandler = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.expired() }
            }
        }
        granted(gpu: askedGPU)
    }

    private func granted(gpu: Bool) {
        grant = .granted(gpu: gpu)
        SeparationLimits.setGPUInBackground(gpu)
        updateHold()
        log.info("iOS keeps the work going in the background\(gpu ? ", with the GPU" : "", privacy: .public)")
        if !inFront { startExpiry() }
        show()
    }

    /// iOS took the task back, or it was stopped from the Lock Screen: the work goes on while iOS lets the app run, and
    /// a new task starts when the app comes back to the front with work left.
    private func expired() {
        guard grant != .none else { return }
        log.notice("iOS ended the task, with \(self.jobs.count) jobs left")
        let task = task
        drop()
        task?.setTaskCompleted(success: false)
    }

    private func finish(success: Bool) {
        let task = task
        drop()
        if let task {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: success)
        }
    }

    private func drop() {
        task = nil
        askedFor = nil
        expiry?.cancel()
        expiry = nil
        if grant != .none { grant = .none }
        SeparationLimits.setGPUInBackground(false)
        updateHold()
        endKeepAlive()
    }

    /// The notes and lyrics timing wait in the background without a task: iOS suspends the app soon after it leaves
    /// the front, and while a song keeps it running, iOS ends an app that takes this much processor time there. The
    /// separation goes on (SeparationLimits), since the song that plays needs it.
    private func updateHold() {
        let held: Bool = if case .granted = grant { false } else { SeparationLimits.background }
        if held != ModelCompute.held {
            ModelCompute.hold(held)
            log.info("notes and lyrics timing \(held ? "wait until Muskey is in front" : "go on", privacy: .public)")
        }
    }

    private func show() {
        guard let task else { return }
        task.progress.totalUnitCount = max(task.progress.totalUnitCount, totalUnits)
        let running = jobs.reduce(0.0) { $0 + $1.progress }
        // iOS ends a task whose progress stops moving, and the progress never goes back.
        let done = min(task.progress.totalUnitCount - 1, endedUnits + Int64(running * 1000))
        shownUnits = max(shownUnits, done)
        task.progress.completedUnitCount = shownUnits
        let (title, subtitle) = texts()
        task.updateTitle(title, subtitle: subtitle)
    }

    /// The title and subtitle of the job that matters most: Transcribe, then the instruments, then the lyrics.
    private func texts() -> (String, String) {
        guard let job = jobs.max(by: { $0.kind < $1.kind }) else { return ("Muskey", "") }
        return (Self.title(job.kind, song: job.song), job.step)
    }

    /// `Transcribing “Ocean Eyes”`. The quotes set the name apart from the words.
    static func title(_ kind: Kind, song: String) -> String {
        switch kind {
        case .notes: "Transcribing “\(song)”"
        case .stems: "Separating “\(song)”"
        case .lyrics: "Timing “\(song)”"
        }
    }

    // MARK: Front and background

    private func wentToBackground() {
        SeparationLimits.setBackground(true)
        updateHold()
        guard !jobs.isEmpty else { return }
        if case .granted = grant { startExpiry() }
        // The Simulator suspends an app soon after it leaves the front, which a task would prevent on an iPhone.
        if Self.testTask != nil, case .granted = grant, keepAlive == .invalid {
            keepAlive = UIApplication.shared.beginBackgroundTask(withName: "Muskey work test") { [weak self] in
                MainActor.assumeIsolated { self?.endKeepAlive() }
            }
        }
    }

    private func cameToFront() {
        SeparationLimits.setBackground(false)
        updateHold()
        // The models that moved to the CPU go back to the GPU.
        ModelCompute.gpuReturned()
        expiry?.cancel()
        expiry = nil
        endKeepAlive()
        ask()
    }

    private func startExpiry() {
        guard let seconds = Self.testExpiry, expiry == nil else { return }
        expiry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.expired()
        }
    }

    private func endKeepAlive() {
        guard keepAlive != .invalid else { return }
        UIApplication.shared.endBackgroundTask(keepAlive)
        keepAlive = .invalid
    }
}
