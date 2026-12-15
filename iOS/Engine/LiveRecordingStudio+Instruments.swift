import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Instruments")

// The instruments of the open recording, listened for after Stop: a window of the music every `InstrumentHearing.step`
// seconds, then two more between windows where an instrument changes. Each window's levels are saved beside its clip
// as soon as they are heard, so a listening that stops (a new pass of recording, the app in the background on an
// iPhone without the memory to run the model on the CPU) goes on from there the next time. A paired Mac that answers
// separates the windows in place of this device, which takes minutes there instead of tens of minutes here; once a
// Mac fails with a recording, the rest of its windows are separated here.
extension LiveRecordingStudio {
    /// The windows of a lane, in the recording's time.
    func instrumentWindows(of lane: UUID) -> [InstrumentWindow] {
        _ = instrumentRevision
        _ = lanes
        guard let file = project, rate > 0, let index = file.state.lane(lane) else { return [] }
        let pieces = file.state.pieces(of: file.state.lanes[index])
        return StudioInstruments.lane(pieces, rate: rate) { clipInstruments[$0] }
    }

    /// Listens for the instruments of the music that wasn't listened to yet, unless a listening runs or a pass records.
    func listenForInstruments() {
        guard instrumentListener == nil, instrumentMacTask == nil, state != .recording, state != .preRoll, let file = project, file.rate > 0
        else { return }
        var jobs = coarseInstrumentJobs(file)
        if jobs.isEmpty { jobs = refinedInstrumentJobs(file) }
        guard !jobs.isEmpty else {
            instrumentCounts = (0, 0)
            let heard = clipInstruments.values.contains { !$0.windows.isEmpty }
            let next: InstrumentListening = heard ? .done : .idle
            if instrumentListening != next { instrumentListening = next }
            return
        }
        // A listening that goes on after its first windows keeps its progress.
        if case .listening = instrumentListening {
            instrumentCounts.total += jobs.count
        } else {
            instrumentCounts = (0, jobs.count)
        }
        instrumentListening = .listening(Double(instrumentCounts.done) / Double(max(1, instrumentCounts.total)))
        if !instrumentsHere, InstrumentListener.fake == nil, let macs, let mac = macs.instrumentsMac() {
            listenOnMac(jobs, mac: mac, macs: macs, project: file.id)
            return
        }
        let listener = InstrumentListener()
        instrumentListener = listener
        let id = file.id
        listener.start(jobs, heard: { [weak self] job, window in
            guard let self, self.project?.id == id, self.instrumentListener === listener else { return }
            self.heardInstruments(job, window)
        }, done: { [weak self] outcome in
            guard let self, self.instrumentListener === listener else { return }
            self.instrumentListener = nil
            switch outcome {
            case .finished:
                // The windows between those that disagree, or nothing more to do.
                self.listenForInstruments()
            case .stopped:
                self.instrumentListening = .idle
            case .modelMissing:
                self.instrumentListening = .modelMissing
            case .failed:
                self.instrumentListening = .failed
            }
        })
        log.info("instruments: listening to \(jobs.count) windows")
    }

    /// Sends the windows of `jobs` to a Mac in one file and saves the levels that it gives back. A failure leaves the
    /// rest of the recording's windows to this device.
    private func listenOnMac(_ jobs: [InstrumentListener.Job], mac: MacInfo, macs: MacService, project id: UUID) {
        let run = UUID()
        instrumentMacRun = run
        let base = instrumentCounts
        let length = InstrumentListener.length
        log.info("instruments: \(jobs.count) windows to a Mac")
        instrumentMacTask = Task { @MainActor [weak self] in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("instrument-windows-\(run.uuidString).m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let written = try await Task.detached(priority: .userInitiated) { try InstrumentListener.write(jobs, to: url) }.value
                guard !written.isEmpty else { throw CancellationError() }
                let levels = try await macs.instruments(url, window: length, on: mac) { [weak self] fraction in
                    guard let self, self.instrumentMacRun == run else { return }
                    let done = Double(base.done) + fraction * Double(written.count)
                    self.instrumentListening = .listening(min(1, done / Double(max(1, base.total))))
                }
                guard let self, self.instrumentMacRun == run else { return }
                if self.project?.id == id {
                    for (job, level) in zip(written, levels) where level.count == Stem.allCases.count {
                        self.heardInstruments(job, InstrumentWindow(start: job.start, length: length, levels: level))
                    }
                    // The Mac heard fewer windows than it got: the others are left to this device, rather than sent again.
                    if levels.count < written.count { self.instrumentsHere = true }
                }
            } catch {
                guard let self, self.instrumentMacRun == run else { return }
                log.error("instruments: the Mac didn't separate the windows: \(error.localizedDescription, privacy: .public)")
                self.instrumentsHere = true
            }
            guard let self, self.instrumentMacRun == run else { return }
            self.instrumentMacTask = nil
            self.instrumentMacRun = nil
            if self.project?.id == id { self.listenForInstruments() }
        }
    }

    /// After the classifier finished the clips of a pass: a moment later, so a pass that starts again right away
    /// doesn't start a listening.
    func listenForInstrumentsSoon() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.listenForInstruments()
        }
    }

    /// Listens again after a failure, or after the Instruments model was downloaded.
    func retryInstruments() {
        stopInstruments()
        instrumentsHere = false
        instrumentListening = .idle
        listenForInstruments()
    }

    func dismissInstruments() {
        if instrumentListening == .failed { instrumentListening = .idle }
    }

    func stopInstruments() {
        guard instrumentListener != nil || instrumentMacTask != nil else { return }
        instrumentListener?.stop()
        instrumentListener = nil
        instrumentMacTask?.cancel()
        instrumentMacTask = nil
        instrumentMacRun = nil
        if case .listening = instrumentListening { instrumentListening = .idle }
    }

    /// Nothing open, or another recording opens.
    func forgetInstruments() {
        stopInstruments()
        clipInstruments = [:]
        instrumentsHere = false
        instrumentCounts = (0, 0)
        instrumentListening = .idle
        instrumentRevision += 1
    }

    /// The windows saved beside the clips of a recording that opens.
    func loadInstruments(_ file: RecordingProjectFile) async {
        let folder = folders.project(file.id), names = Array(file.state.files)
        let loaded = await Task.detached(priority: .userInitiated) {
            names.compactMap { name in StudioInstruments.load(folder.appendingPathComponent(name)).map { (name, $0) } }
        }.value
        guard project?.id == file.id else { return }
        clipInstruments = Dictionary(loaded) { first, _ in first }
        instrumentRevision += 1
        if instrumentListener == nil, instrumentMacTask == nil, instrumentListening != .idle { instrumentListening = .idle }
    }

    private func heardInstruments(_ job: InstrumentListener.Job, _ window: InstrumentWindow) {
        var clip = clipInstruments[job.file] ?? ClipInstruments()
        guard !clip.has(window.start) else { return }
        clip.windows.append(window)
        clip.windows.sort { $0.start < $1.start }
        clipInstruments[job.file] = clip
        StudioInstruments.save(clip, for: job.url)
        instrumentCounts.done += 1
        instrumentListening = .listening(min(1, Double(instrumentCounts.done) / Double(max(1, instrumentCounts.total))))
        instrumentRevision += 1
    }

    // MARK: Windows

    /// A window every `InstrumentHearing.step` seconds of each lane's music, in the clip that plays at its middle,
    /// without those that were separated already.
    private func coarseInstrumentJobs(_ file: RecordingProjectFile) -> [InstrumentListener.Job] {
        let folder = folders.project(file.id), rate = file.rate, length = InstrumentListener.length
        let channels = file.state.fileChannels
        var jobs: [InstrumentListener.Job] = []
        for lane in file.state.lanes {
            guard let analysis = analysis(of: lane.id) else { continue }
            let kinds = analysis.kinds()
            let pieces = file.state.pieces(of: lane)
            let duration = Double(kinds.count) * RecordingAnalysis.cell
            let starts = InstrumentHearing.plan(duration: duration, length: length) { range in
                let a = max(0, Int(range.lowerBound / RecordingAnalysis.cell)), b = min(kinds.count, Int(range.upperBound / RecordingAnalysis.cell))
                guard b > a else { return false }
                return (a ..< b).count(where: { kinds[$0] == .music }) * 2 >= b - a
            }
            for start in starts {
                let middle = Int64((start + length / 2) * rate)
                guard let piece = pieces.first(where: { $0.start <= middle && middle < $0.end }) else { continue }
                let fileStart = max(0, (start * rate - Double(piece.start) + Double(piece.offset)) / rate)
                guard clipInstruments[piece.file]?.has(fileStart) != true,
                      !jobs.contains(where: { $0.file == piece.file && abs($0.start - fileStart) < 0.5 }) else { continue }
                jobs.append(InstrumentListener.Job(file: piece.file, url: folder.appendingPathComponent(piece.file),
                                                   channels: channels[piece.file] ?? 1, rate: rate, start: fileStart))
            }
        }
        return jobs
    }

    /// Two more windows between each two of a clip's windows where an instrument changes.
    private func refinedInstrumentJobs(_ file: RecordingProjectFile) -> [InstrumentListener.Job] {
        let folder = folders.project(file.id), channels = file.state.fileChannels
        var jobs: [InstrumentListener.Job] = []
        for name in file.state.files.sorted() {
            guard let clip = clipInstruments[name] else { continue }
            for start in InstrumentHearing.refinement(clip.windows) where !clip.has(start) {
                jobs.append(InstrumentListener.Job(file: name, url: folder.appendingPathComponent(name), channels: channels[name] ?? 1,
                                                   rate: file.rate, start: start))
            }
        }
        return jobs
    }
}
