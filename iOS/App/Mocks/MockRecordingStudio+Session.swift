import Foundation

// The parts and tracks of a long recording in the mock studio, worked out by the shared `RecordingAnalysis` and
// `StudioSound` as in the engine.
extension MockRecordingStudio {
    var keptKinds: Set<SoundKind> { Set(kindsKept ?? [.music]) }

    func setKept(_ kind: SoundKind, _ kept: Bool) {
        var kinds = keptKinds
        guard kinds.contains(kind) != kept else { return }
        if kept { kinds.insert(kind) } else { kinds.remove(kind) }
        for lane in lanes {
            guard let analysis = analysis(of: lane.id) else { continue }
            laneEdits[lane.id] = analysis.edits(clearing: kind)
        }
        kindsKept = SoundKind.allCases.filter(kinds.contains)
        unsaved = true
    }

    func setPart(of lane: UUID, _ range: ClosedRange<TimeInterval>, kept: Bool) {
        guard var analysis = analysis(of: lane) else { return }
        analysis.set(range, included: kept)
        laneEdits[lane] = analysis.edits
        unsaved = true
    }

    private var laneAnalyses: [RecordingAnalysis] { lanes.compactMap { analysis(of: $0.id) } }

    var tracks: [StudioTrack] {
        StudioSound.tracks(lanes: laneAnalyses, kept: kept, joins: joins, splits: splits, cuts: cuts, names: names)
    }

    var partCuts: [TimeInterval] { cuts }

    func splitPart(at time: TimeInterval) {
        let cut = StudioSound.cutTime(time)
        guard !cuts.contains(where: { abs($0 - cut) < 1e-6 }) else { return }
        cuts = (cuts + [cut]).sorted()
        joins.removeAll { $0.lowerBound < cut && cut < $0.upperBound }
        unsaved = true
    }

    func joinPart(at time: TimeInterval) {
        let cut = StudioSound.cutTime(time)
        cuts.removeAll { abs($0 - cut) < 1e-6 }
        unsaved = true
    }

    func joinTrack(at time: TimeInterval) {
        let tracks = tracks
        guard let i = tracks.firstIndex(where: { $0.range.contains(time) }), i + 1 < tracks.count else { return }
        let span = tracks[i].range.lowerBound ... tracks[i + 1].range.upperBound
        joins = StudioSound.merge(joins + [span])
        splits.removeAll { span.contains($0) }
        unsaved = true
    }

    func splitTrack(at time: TimeInterval) {
        guard let track = tracks.first(where: { $0.range.contains(time) }),
              let cut = StudioSound.splitTime(of: track, lanes: laneAnalyses) else { return }
        joins.removeAll { $0.lowerBound < cut && cut < $0.upperBound }
        splits = (splits + [cut]).sorted()
        unsaved = true
    }

    func setName(_ name: String, at time: TimeInterval, track: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let range: ClosedRange<Double>?
        var anchor: Double?
        if track {
            // A track's name sits in its first part, which keeps it when Split takes the track apart again.
            let track = tracks.first { $0.range.contains(time) }
            range = track?.range
            anchor = track?.parts.first.map { ($0.lowerBound + $0.upperBound) / 2 }
        } else {
            let lane = lanes.first { $0.id == selectedLane } ?? lanes.first
            range = lane.flatMap { analysis(of: $0.id) }?.parts(merging: StudioSession.merge)
                .first { $0.range.lowerBound <= time && time < $0.range.upperBound }?.range
        }
        guard let range else { return }
        names.removeAll { $0.track == track && range.contains($0.time) }
        if !trimmed.isEmpty {
            names.append(ProjectName(id: UUID(), time: anchor ?? (range.lowerBound + range.upperBound) / 2, name: trimmed, track: track))
        }
        unsaved = true
    }

    func partName(_ range: ClosedRange<TimeInterval>) -> String? { StudioSound.partName(range, names: names) }

    func play(only ranges: [ClosedRange<TimeInterval>], from time: TimeInterval?) {
        play(ranges, kept: false, repeats: false, from: time)
    }

    func playKept(from time: TimeInterval?) {
        let now = StudioSound.keptPlay(kept: kept, loop: loop)
        play(now.ranges, kept: true, repeats: now.repeats, from: time)
    }

    private func play(_ ranges: [ClosedRange<TimeInterval>], kept: Bool, repeats: Bool, from time: TimeInterval?) {
        let ranges = ranges.filter { $0.upperBound > $0.lowerBound }.sorted { $0.lowerBound < $1.lowerBound }
        guard let first = ranges.first else { return }
        if state == .recording || state == .preRoll { pause() }
        var start = first.lowerBound
        if let time, let range = ranges.first(where: { time < $0.upperBound }) { start = max(time, range.lowerBound) }
        rangePlay = (ranges, kept, repeats)
        anchor = start
        startPlaying()
    }
}
