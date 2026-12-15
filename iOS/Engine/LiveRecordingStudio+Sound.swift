import Foundation
import os

// The sound kinds of the recording screen: what the classifier heard in each lane, the parts that each lane keeps, the
// taps and edge drags that change them, the sensitivity, the kind that the microphone hears now, and what Save keeps.
// RecordingHearing.swift hears the microphone and the clips, RecordingSound.swift puts a lane together from its clips.

/// What a lane's analysis was made from: the cache holds while none of it changes.
struct LaneSoundKey: Equatable {
    var pieces: [LanePiece]
    var edits: [RecordingAnalysis.Edit]
    var sensitivity: RecordingSensitivity
    var keptKinds: [SoundKind]?
    var cells: Int
    var revision: Int
    var heard: Int
}

/// What the key and tempo are read from, which is what Save writes: the kept parts of the lanes, at their volumes.
struct KeySource: Equatable {
    /// Nil for the whole trim, when no lane keeps a part.
    var cut: StudioCut?
    var pieces: [[LanePiece]]
    var volumes: [Float]
}

/// What Save writes, and whether the key and tempo are read from it.
struct SoundPlan {
    var source: KeySource
    var keptSeconds: Double
    /// The classifier scored some of the recording, so what the lanes keep says what is music.
    var scored: Bool

    /// Enough music is kept for a key: only the kept parts count, as on the Mac.
    var readsKey: Bool { scored && keptSeconds >= StudioListener.enough }
}

extension LiveRecordingStudio {
    static let sensitivityKey = "studioSensitivity"

    /// The sensitivity of the last recording, which a new one starts with.
    static var lastSensitivity: RecordingSensitivity {
        get {
            UserDefaults.standard.data(forKey: sensitivityKey).flatMap { try? JSONDecoder().decode(RecordingSensitivity.self, from: $0) }
                ?? RecordingSensitivity()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: sensitivityKey) }
    }

    /// Where the scores come from: Apple's classifier, or nothing for the manual output of tests unless they set a source.
    var soundSource: WindowScorer.Source { WindowScorer.override ?? (output == .manual ? .none : .classifier) }

    // MARK: What was heard

    func analysis(of lane: UUID) -> RecordingAnalysis? {
        // The screen draws again when any of these change.
        _ = soundRevision
        _ = lanes
        _ = takes
        guard let file = project, rate > 0, let index = file.state.lane(lane) else { return nil }
        let live = recorder?.live
        let liveClip = live?.lane == lane ? live?.clip : nil
        let pieces = file.state.pieces(of: file.state.lanes[index], live: liveClip)
        guard !pieces.isEmpty else { return nil }
        var edits = file.state.lanes[index].edits ?? []
        if let liveClip, liveClip.frames > 0, !edits.isEmpty {
            edits = StudioSound.cutting(edits, Double(liveClip.start) / rate ... Double(liveClip.end) / rate)
        }
        let keptKinds = file.state.keptKinds
        let key = LaneSoundKey(pieces: pieces, edits: edits, sensitivity: sensitivity, keptKinds: keptKinds, cells: StudioSound.cells(duration),
                               revision: soundRevision, heard: classifier?.version ?? 0)
        let cuts = file.state.cuts
        if let cached = soundCache[lane], cached.key == key {
            var analysis = cached.analysis
            analysis.cuts = cuts
            return analysis
        }
        let classifier = classifier, sounds = clipSounds
        let analysis = StudioSound.lane(pieces, rate: rate, cells: key.cells, sensitivity: sensitivity, edits: edits, keptKinds: keptKinds) { file in
            classifier?.analysis(of: file) ?? sounds[file]
        }
        soundCache[lane] = (key, analysis)
        var cut = analysis
        cut.cuts = cuts
        return cut
    }

    var kept: [ClosedRange<TimeInterval>] {
        guard let file = project else { return [] }
        return StudioSound.kept(file.state.lanes.compactMap { analysis(of: $0.id) }, in: keptBounds)
    }

    /// The trim, inside the recording.
    private var keptBounds: ClosedRange<Double> {
        let end = max(0, duration)
        guard let trim else { return 0 ... end }
        let lower = min(end, max(0, trim.lowerBound))
        return lower ... max(lower, min(end, trim.upperBound))
    }

    func togglePart(of lane: UUID, at time: TimeInterval) {
        edit(lane) { $0.toggle(at: time) }
    }

    func moveEdge(of lane: UUID, part: ClosedRange<TimeInterval>, start: Bool, to time: TimeInterval) {
        edit(lane) { $0.moveEdge(of: part, start: start, to: time) }
    }

    // MARK: Parts and tracks of a long recording

    var keptKinds: Set<SoundKind> {
        _ = soundRevision
        return Set(project?.state.keptKinds ?? [.music])
    }

    func setKept(_ kind: SoundKind, _ kept: Bool) {
        guard state == .paused || state == .playing, var file = project else { return }
        var kinds = Set(file.state.keptKinds ?? [.music])
        guard kinds.contains(kind) != kept else { return }
        if kept { kinds.insert(kind) } else { kinds.remove(kind) }
        for i in file.state.lanes.indices {
            guard let analysis = analysis(of: file.state.lanes[i].id) else { continue }
            let edits = analysis.edits(clearing: kind)
            file.state.lanes[i].edits = edits.isEmpty ? nil : edits
        }
        file.state.keptKinds = SoundKind.allCases.filter(kinds.contains)
        file.unsaved = true
        project = file
        soundChanged()
    }

    func setPart(of lane: UUID, _ range: ClosedRange<TimeInterval>, kept: Bool) {
        edit(lane) { $0.set(range, included: kept) }
    }

    private var laneAnalyses: [RecordingAnalysis] { project?.state.lanes.compactMap { analysis(of: $0.id) } ?? [] }

    var tracks: [StudioTrack] {
        guard let file = project else { return [] }
        return StudioSound.tracks(lanes: laneAnalyses, kept: kept, joins: file.state.joins ?? [], splits: file.state.splits ?? [],
                                  cuts: file.state.cuts ?? [], names: file.state.names ?? [])
    }

    var partCuts: [TimeInterval] {
        _ = soundRevision
        return project?.state.cuts ?? []
    }

    func splitPart(at time: TimeInterval) {
        guard var file = project else { return }
        let cut = StudioSound.cutTime(time)
        var cuts = file.state.cuts ?? []
        guard !cuts.contains(where: { abs($0 - cut) < 1e-6 }) else { return }
        cuts = (cuts + [cut]).sorted()
        file.state.cuts = cuts
        // The halves are two tracks, so a Join over the cut goes.
        file.state.joins = file.state.joins?.filter { !($0.lowerBound < cut && cut < $0.upperBound) }
        changeParts(file)
    }

    func joinPart(at time: TimeInterval) {
        guard var file = project, var cuts = file.state.cuts else { return }
        let cut = StudioSound.cutTime(time)
        cuts.removeAll { abs($0 - cut) < 1e-6 }
        file.state.cuts = cuts.isEmpty ? nil : cuts
        changeParts(file)
    }

    func joinTrack(at time: TimeInterval) {
        let tracks = tracks
        guard let i = tracks.firstIndex(where: { $0.range.contains(time) }), i + 1 < tracks.count, var file = project else { return }
        let span = tracks[i].range.lowerBound ... tracks[i + 1].range.upperBound
        file.state.joins = StudioSound.merge((file.state.joins ?? []) + [span])
        file.state.splits = file.state.splits?.filter { !span.contains($0) }
        changeParts(file)
    }

    func splitTrack(at time: TimeInterval) {
        guard let track = tracks.first(where: { $0.range.contains(time) }), var file = project,
              let cut = StudioSound.splitTime(of: track, lanes: laneAnalyses) else { return }
        file.state.joins = file.state.joins?.filter { !($0.lowerBound < cut && cut < $0.upperBound) }
        file.state.splits = ((file.state.splits ?? []) + [cut]).sorted()
        changeParts(file)
    }

    func setName(_ name: String, at time: TimeInterval, track: Bool) {
        guard var file = project else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var names = file.state.names ?? []
        let range: ClosedRange<Double>?
        var anchor: Double?
        if track {
            // A track's name sits in its first part, which keeps it when Split takes the track apart again.
            let track = tracks.first { $0.range.contains(time) }
            range = track?.range
            anchor = track?.parts.first.map { ($0.lowerBound + $0.upperBound) / 2 }
        } else {
            let lane = file.state.lanes.first { $0.id == file.state.selectedLane } ?? file.state.lanes.first
            range = lane.flatMap { analysis(of: $0.id) }?.parts(merging: StudioSession.merge)
                .first { $0.range.lowerBound <= time && time < $0.range.upperBound }?.range
        }
        guard let range else { return }
        names.removeAll { $0.track == track && range.contains($0.time) }
        if !trimmed.isEmpty {
            names.append(ProjectName(id: UUID(), time: anchor ?? (range.lowerBound + range.upperBound) / 2, name: trimmed, track: track))
        }
        file.state.names = names.isEmpty ? nil : names
        changeParts(file)
    }

    func partName(_ range: ClosedRange<TimeInterval>) -> String? {
        _ = soundRevision
        return StudioSound.partName(range, names: project?.state.names ?? [])
    }

    /// A Join, a split or a name: saved and shown, without reading the key again, since what is kept stays the same.
    private func changeParts(_ file: RecordingProjectFile) {
        var file = file
        file.unsaved = true
        project = file
        deletedLane = nil
        persist(soon: false)
        publish()
        soundRevision += 1
    }

    /// A tap or a drag on a lane's waveform, which changes nothing while recording.
    private func edit(_ lane: UUID, _ change: (inout RecordingAnalysis) -> Void) {
        guard state == .paused || state == .playing, var analysis = analysis(of: lane), var file = project, let i = file.state.lane(lane)
        else { return }
        let before = analysis.edits
        change(&analysis)
        guard analysis.edits != before else { return }
        file.state.lanes[i].edits = analysis.edits
        file.unsaved = true
        project = file
        soundChanged()
    }

    /// From the setter of `sensitivity`: kept for the next recording, and in the open one.
    func sensitivityChanged() {
        Self.lastSensitivity = sensitivity
        classifier?.sensitivity = sensitivity
        updateHearing()
        guard var file = project else { return }
        file.state.sensitivity = sensitivity
        file.unsaved = true
        project = file
        soundChanged(soon: true)
    }

    /// An edit or a new sensitivity: saved, shown, the end of Undo for a deleted lane, and the key and tempo read again
    /// from what is kept now.
    private func soundChanged(soon: Bool = false) {
        deletedLane = nil
        persist(soon: soon)
        publish()
        soundRevision += 1
        readKeySoon()
    }

    // MARK: The microphone now

    /// The microphone's newest scored quarter second.
    func heardMicrophone(_ heard: StudioClassifier.Heard) {
        guard state != .playing else { return }
        micHeard = heard
        updateHearing()
        if state == .recording, silenceStop.heard(hearing, at: ProcessInfo.processInfo.systemUptime) { stopForSilence() }
    }

    /// The kind heard now and the marks on the sensitivity bars, worked out as the Mac's MicState does from the last
    /// scored quarter second of a recording. Only while recording or paused.
    func updateHearing() {
        guard state == .paused || state == .recording, let heard = micHeard else {
            if hearing != nil { hearing = nil }
            if !marks.isEmpty { marks = [:] }
            return
        }
        var cell = RecordingAnalysis(rate: rate)
        cell.sensitivity = sensitivity
        cell.addCell(level: heard.level)
        cell.score(from: 0, to: RecordingAnalysis.cell, music: heard.music, speech: heard.speech, silence: heard.silence)
        let kind = cell.kind(at: 0)
        // The inverse of the thresholds in RecordingSensitivity.
        let clamp = { (value: Double) in min(1, max(0, value)) }
        let level = Double(heard.level), music = Double(heard.music), speech = Double(heard.speech)
        let now: [SoundKind: Double] = [.silence: clamp((level + 60) / 30), .noise: clamp((music - 0.3) / 0.5), .speech: clamp((0.8 - speech) / 0.6)]
        if hearing != kind { hearing = kind }
        if marks != now { marks = now }
    }

    // MARK: Clips

    /// The analyses of clips that stopped recording, from the classifier.
    func drainSound() {
        guard let finished = classifier?.takeFinished(), !finished.isEmpty else { return }
        clipSounds.merge(finished) { _, new in new }
        soundRevision += 1
        hearUnscoredClips()
        // A clip that stopped recording: its instruments are listened for at the end.
        if state != .recording, state != .preRoll { listenForInstrumentsSoon() }
    }

    /// Waits until the classifier heard everything that was recorded.
    func settleSound() async {
        await classifier?.settle()
        drainSound()
    }

    /// Nothing open, or another recording opens.
    func forgetSound() {
        clipSounds = [:]
        soundCache = [:]
        forgetInstruments()
        keyTask?.cancel()
        keyTask = nil
        keyRead = nil
        soundRevision += 1
    }

    /// The analyses saved beside the clips of a recording that opens. Those that are missing, or behind their samples
    /// after a crash, are heard again in the background: from the samples, or for a clip made from an older recording,
    /// from its file with `RecordingAnalysis.analyze`.
    func loadSound(_ file: RecordingProjectFile, imported: (clip: String, url: URL)?) async {
        let folder = folders.project(file.id), rate = file.rate, names = Array(file.state.files), channels = file.state.fileChannels
        let loaded = await Task.detached(priority: .userInitiated) {
            names.compactMap { name in
                StudioSound.saved(for: folder.appendingPathComponent(name), rate: rate, channels: channels[name] ?? 1).map { (name, $0) }
            }
        }.value
        guard project?.id == file.id else { return }
        clipSounds = Dictionary(loaded) { first, _ in first }
        soundCache = [:]
        soundRevision += 1
        await loadInstruments(file)
        let missing = names.filter { clipSounds[$0] == nil }
        rehear(missing, imported: imported)
        hearUnscoredClips()
    }

    /// Clips of the open recording that the classifier left unscored for more than three seconds, heard again from
    /// their samples. iOS stops the classifier while the app is in the background, so a recording that the Lock Screen
    /// started has no kinds for that time until the app is in front.
    func hearUnscoredClips() {
        // Nothing scores the manual output of tests, so its clips stay unscored.
        if case .none = soundSource { return }
        guard AppFront.isFront, project != nil else { return }
        let live = recorder?.live?.clip.file
        let names = clipSounds.filter { $0.key != live && $0.value.unscored > 12 }.map(\.key).sorted()
        guard !names.isEmpty else { return }
        Logger.recording.info("Hearing \(names.count) clips again for the parts that weren't scored")
        rehear(names, imported: nil)
    }

    /// Hears clip files of the open recording in the background and saves what was heard beside them: from their
    /// samples, or for a clip made from an older recording, from its file with `RecordingAnalysis.analyze`.
    private func rehear(_ names: [String], imported: (clip: String, url: URL)?) {
        guard let file = project else { return }
        let todo = names.filter { !rehearing.contains($0) }
        guard !todo.isEmpty else { return }
        rehearing.formUnion(todo)
        let folder = folders.project(file.id), rate = file.rate, channels = file.state.fileChannels
        let source = soundSource, id = file.id
        Task { @MainActor [weak self] in
            for name in todo {
                let url = folder.appendingPathComponent(name)
                let analysis = await Task.detached(priority: .utility) { () -> RecordingAnalysis in
                    if case .classifier = source, let imported, imported.clip == name, let heard = RecordingAnalysis.analyze(imported.url, keeping: nil) {
                        StudioSound.save(heard, for: url)
                        return heard
                    }
                    return ClipSound.hear(url, rate: rate, channels: channels[name] ?? 1, source: source)
                }.value
                guard let self else { return }
                self.rehearing.remove(name)
                guard self.project?.id == id else { continue }
                self.clipSounds[name] = analysis
                self.soundRevision += 1
            }
        }
    }

    // MARK: Key and tempo

    /// The frames of the trim, or of the whole recording.
    static func trimFrames(_ file: RecordingProjectFile) -> Range<Int64> {
        let rate = file.rate, end = file.state.endFrame()
        if let trim = file.state.trim {
            let lower = max(0, Int64(trim.lowerBound * rate)), upper = min(end, Int64(trim.upperBound * rate))
            if upper > lower { return lower ..< upper }
        }
        return 0 ..< end
    }

    /// What Save writes inside `bounds`: the parts that any lane keeps, with the parts that a lane leaves out muted, or
    /// everything when no lane keeps a part.
    func soundPlan(within bounds: ClosedRange<Double>, forKey: Bool = false) -> SoundPlan {
        guard let file = project else { return SoundPlan(source: KeySource(cut: nil, pieces: [], volumes: []), keptSeconds: 0, scored: false) }
        // The key is read from the music that is kept, also when speech or noise are kept whole for Save.
        let analyses = file.state.lanes.map { lane in analysis(of: lane.id).map { forKey ? $0.musicKept : $0 } }
        let kept = StudioSound.kept(analyses.compactMap { $0 }, in: bounds)
        let cut = kept.isEmpty ? nil : StudioCut(kept: kept, lanes: analyses.map { $0?.regions() ?? [] }, rate: file.rate)
        let source = KeySource(cut: cut, pieces: file.state.lanes.map { file.state.pieces(of: $0) }, volumes: file.state.lanes.map(\.volume))
        let scored = file.state.files.contains { name in
            (classifier?.analysis(of: name) ?? clipSounds[name])?.music.contains { $0 >= 0 } == true
        }
        return SoundPlan(source: source, keptSeconds: kept.reduce(0) { $0 + $1.upperBound - $1.lowerBound }, scored: scored)
    }

    /// Reads the key and tempo again from the kept parts, a moment after the last change.
    func readKeySoon(after delay: Duration = .milliseconds(600)) {
        keyTask?.cancel()
        keyTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            await self?.readKey()
        }
    }

    /// The key and tempo of the mix of the kept parts, once enough is kept. With too little kept there is no key; with
    /// nothing scored yet they stay as they are. While recording, the listener reads them from what the microphone hears
    /// as music, and the end of the recording reads them again from here.
    func readKey() async {
        await settleSound()
        guard !Task.isCancelled, state != .recording, state != .preRoll, let file = project, file.rate > 0 else { return }
        let range = Self.trimFrames(file)
        let plan = soundPlan(within: Double(range.lowerBound) / file.rate ... Double(range.upperBound) / file.rate, forKey: true)
        guard plan.scored else { return }
        guard plan.readsKey, let cut = plan.source.cut else {
            keyRead = nil
            if file.state.key != nil || file.state.bpm != nil {
                project?.state.key = nil
                project?.state.bpm = nil
                persist()
                publish()
            }
            return
        }
        guard keyRead != plan.source else { return }
        let (lanes, data) = renderLanes(file.state)
        let rate = file.rate, id = file.id
        let result = await Task.detached(priority: .utility) { () -> (key: String?, bpm: Double?) in
            withExtendedLifetime(data) { EssentiaAnalyzer.analyze(StudioMixdown.mono(lanes, cut: cut, rate: rate), rate: rate) }
        }.value
        guard !Task.isCancelled, project?.id == id else { return }
        keyRead = plan.source
        heard(key: result.key, bpm: result.bpm, in: id)
    }
}
