import Foundation

// The sound kinds of the recording screen, put together from the clips. Each clip file has its analysis beside it
// (<clip>.json): the level and the classifier's scores of each quarter second of the file, as RecordingHearing.swift
// hears it. A lane's analysis is made from the clips that play in it, in the recording's time, with the lane's edits and
// the recording's sensitivity, and the shared model (Sources/RecordingAnalysis.swift) works out the kinds and the parts
// that the lane keeps from it, as on the Mac.

/// Long recordings, as the session view shows them.
enum StudioSession {
    /// Seconds under which a run of one kind joins the part around it, when both are kept or both are left out.
    static let merge = 45.0
    /// The pause, in seconds as `StudioSound.pauseWeights` counts them, from which a break between kept parts can
    /// start a new track.
    static let pause = 4.0
    /// A pause this long keeps a short track on its own.
    static let longPause = 20.0
    /// A track shorter than this always joins a neighbour.
    static let shortestTrack = 15.0
    /// A track shorter than this joins a neighbour unless long pauses surround it.
    static let track = 30.0
}

enum StudioSound {
    /// The fades where Save joins two kept parts, and where it mutes a part that a lane leaves out.
    static let fade = 0.015

    /// The analysis saved beside a clip file.
    static func url(_ clipFile: URL) -> URL { clipFile.deletingPathExtension().appendingPathExtension("json") }

    static func load(_ clipFile: URL) -> RecordingAnalysis? {
        guard let data = try? Data(contentsOf: url(clipFile)) else { return nil }
        return try? JSONDecoder().decode(RecordingAnalysis.self, from: data)
    }

    static func save(_ analysis: RecordingAnalysis, for clipFile: URL) {
        guard let data = try? JSONEncoder().encode(analysis) else { return }
        try? data.write(to: url(clipFile), options: .atomic)
    }

    /// The analysis saved beside a clip, nil when it is missing or has fewer quarter seconds than the clip's samples:
    /// it is saved every five seconds while recording, so a crash leaves it behind them.
    static func saved(for clipFile: URL, rate: Double, channels: Int = 1) -> RecordingAnalysis? {
        guard let analysis = load(clipFile) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: clipFile.path)[.size] as? Int) ?? 0
        let full = Int(Double(size / (4 * max(1, channels))) / (rate * RecordingAnalysis.cell))
        return analysis.levels.count >= full ? analysis : nil
    }

    /// The quarter seconds of a recording `seconds` long. The last one counts when its middle is inside the recording.
    static func cells(_ seconds: Double) -> Int { max(0, Int((seconds / RecordingAnalysis.cell).rounded())) }

    /// A lane's analysis in the recording's time. Each quarter second takes the level and the scores of the clip that
    /// plays at its middle, and is silent where the lane has no audio. A clip that wasn't heard that far yet leaves the
    /// quarter second unscored (a music score of −1). `pieces` are sorted, as `ProjectState.pieces(of:)` gives them.
    static func lane(_ pieces: [LanePiece], rate: Double, cells: Int, sensitivity: RecordingSensitivity, edits: [RecordingAnalysis.Edit],
                     keptKinds: [SoundKind]? = nil, sound: (String) -> RecordingAnalysis?) -> RecordingAnalysis {
        var out = RecordingAnalysis(rate: rate)
        out.sensitivity = sensitivity
        out.edits = edits
        out.keptKinds = keptKinds
        out.levels.reserveCapacity(cells)
        out.music.reserveCapacity(cells)
        out.speech.reserveCapacity(cells)
        out.silence.reserveCapacity(cells)
        let cellFrames = rate * RecordingAnalysis.cell
        var heard: [String: RecordingAnalysis?] = [:]
        var unrecorded = [Bool](repeating: false, count: cells)
        var p = 0
        for k in 0 ..< cells {
            let middle = Int64(((Double(k) + 0.5) * cellFrames).rounded(.down))
            while p < pieces.count, pieces[p].end <= middle { p += 1 }
            guard p < pieces.count, pieces[p].start <= middle else {
                unrecorded[k] = true
                out.levels.append(-100)
                out.music.append(0)
                out.speech.append(0)
                out.silence.append(1)
                continue
            }
            let piece = pieces[p]
            if heard[piece.file] == nil { heard[piece.file] = .some(sound(piece.file)) }
            let i = Int(Double(middle - piece.start + piece.offset) / cellFrames)
            if let analysis = heard[piece.file] ?? nil, i < analysis.levels.count {
                out.levels.append(analysis.levels[i])
                out.music.append(analysis.music[i])
                out.speech.append(analysis.speech[i])
                out.silence.append(analysis.silence[i])
            } else {
                out.levels.append(-100)
                out.music.append(-1)
                out.speech.append(-1)
                out.silence.append(-1)
            }
        }
        // Time with no clip on this lane is silent, but never kept, or a layer recorded over part of a recording
        // would keep the time around it that the other lanes leave out.
        if unrecorded.contains(true) { out.unrecorded = unrecorded }
        let marks = pieces.flatMap { piece -> [RecordingAnalysis.Sound] in
            if heard[piece.file] == nil { heard[piece.file] = .some(sound(piece.file)) }
            guard let analysis = heard[piece.file] ?? nil, let clipSounds = analysis.sounds else { return [] }
            return Self.sounds(clipSounds, in: piece, rate: rate, until: Double(cells) * RecordingAnalysis.cell)
        }
        if !marks.isEmpty { out.sounds = RecordingAnalysis.merged(marks) }
        return out
    }

    /// The everyday sounds of a clip that fall inside one piece of a lane, moved from the clip file's time into the
    /// recording's time and cut at the piece's ends and at `until`.
    static func sounds(_ marks: [RecordingAnalysis.Sound], in piece: LanePiece, rate: Double, until: Double) -> [RecordingAnalysis.Sound] {
        let from = Double(piece.offset) / rate, to = Double(piece.offset + piece.frames) / rate
        let shift = Double(piece.start - piece.offset) / rate
        return marks.compactMap { mark in
            let start = max(mark.start, from) + shift, end = min(mark.end, to, until - shift) + shift
            guard end > start else { return nil }
            return RecordingAnalysis.Sound(sound: mark.sound, start: start, end: end, confidence: mark.confidence)
        }
    }

    /// What Save keeps: the time where any lane keeps a part, inside `bounds`, sorted and merged.
    /// What Play plays of the kept parts: all of them, or with a loop only the kept time inside it, over and over. A loop
    /// over time that is left out plays whole, as a part that is asked for by name does.
    static func keptPlay(kept: [ClosedRange<Double>], loop: ClosedRange<Double>?) -> (ranges: [ClosedRange<Double>], repeats: Bool) {
        guard let loop, loop.upperBound > loop.lowerBound else { return (kept, false) }
        let inside = kept.compactMap { range -> ClosedRange<Double>? in
            let lower = max(range.lowerBound, loop.lowerBound), upper = min(range.upperBound, loop.upperBound)
            return upper - lower > 1e-9 ? lower ... upper : nil
        }
        return (inside.isEmpty ? [loop] : inside, true)
    }

    static func kept(_ lanes: [RecordingAnalysis], in bounds: ClosedRange<Double>) -> [ClosedRange<Double>] {
        merge(lanes.flatMap { $0.regions() }).compactMap { range in
            let lower = max(range.lowerBound, bounds.lowerBound), upper = min(range.upperBound, bounds.upperBound)
            return upper - lower > 1e-9 ? lower ... upper : nil
        }
    }

    /// The tracks of a long recording, made of the kept parts without the time between them. Two parts are one track
    /// unless one of `cuts` falls between them (every break cuts while `cuts` is nil), and the parts inside a span that
    /// Join made are always one track. A name given at a time inside a track names it.
    static func tracks(kept: [ClosedRange<Double>], joins: [ClosedRange<Double>], cuts: [Double]? = nil,
                       names: [ProjectName]) -> [StudioTrack] {
        let spans = merge(joins)
        var groups: [[ClosedRange<Double>]] = []
        for part in kept {
            guard let last = groups.last?.last else {
                groups.append([part])
                continue
            }
            let joined = spans.contains { span in
                span.lowerBound < last.upperBound && last.lowerBound < span.upperBound
                    && span.lowerBound < part.upperBound && part.lowerBound < span.upperBound
            }
            let cut = cuts?.contains { last.upperBound <= $0 && $0 <= part.lowerBound } ?? true
            if joined || !cut {
                groups[groups.count - 1].append(part)
            } else {
                groups.append([part])
            }
        }
        let trackNames = names.filter(\.track)
        return groups.enumerated().map { index, parts in
            let range = parts[0].lowerBound ... parts[parts.count - 1].upperBound
            let name = trackNames.first { range.contains($0.time) }?.name
            return StudioTrack(number: index + 1, name: name, range: range, parts: parts)
        }
    }

    /// How much each quarter second counts as a pause between tracks: nothing where a lane plays music, two where
    /// someone talks (talk between takes is the clearest sign of a new one), one where it is silent and a half where
    /// it is noise, such as an instrument being handled. A quarter second that no lane recorded counts as silence.
    static func pauseWeights(_ lanes: [RecordingAnalysis]) -> [Float] {
        let count = lanes.map(\.levels.count).max() ?? 0
        var heard = [Set<SoundKind>](repeating: [], count: count)
        for lane in lanes {
            for (i, kind) in lane.kinds().enumerated() {
                if let unrecorded = lane.unrecorded, i < unrecorded.count, unrecorded[i] { continue }
                heard[i].insert(kind)
            }
        }
        return heard.map { kinds in
            kinds.contains(.music) ? 0 : kinds.contains(.speech) ? 2 : kinds.contains(.noise) ? 0.5 : 1
        }
    }

    /// Where the tracks of a long recording break, at the middle of the time between two kept parts. A break needs a
    /// real pause of `StudioSession.pause` seconds as `pauseWeights` counts them, so a few seconds of handling or a
    /// word between phrases never starts a track. Then a track shorter than `StudioSession.shortestTrack` joins its
    /// neighbour across the shorter pause, and one shorter than `StudioSession.track` does the same unless the
    /// pauses on both of its sides are `StudioSession.longPause` or longer, as for a short take between long silences.
    static func trackCuts(kept: [ClosedRange<Double>], weights: [Float]) -> [Double] {
        guard let first = kept.first else { return [] }
        func pause(_ from: Double, _ to: Double) -> Double { Self.pause(weights, from: from, to: to) }
        func length(_ part: ClosedRange<Double>) -> Double { part.upperBound - part.lowerBound }
        var groups: [(parts: [ClosedRange<Double>], length: Double)] = [([first], length(first))]
        // breaks[i] is the pause between groups[i] and groups[i + 1].
        var breaks: [Double] = []
        for part in kept.dropFirst() {
            let gap = pause(groups[groups.count - 1].parts.last!.upperBound, part.lowerBound)
            if gap < StudioSession.pause {
                groups[groups.count - 1].parts.append(part)
                groups[groups.count - 1].length += length(part)
            } else {
                breaks.append(gap)
                groups.append(([part], length(part)))
            }
        }
        // Each pass joins the shortest track that is too short, so at most one pass for each break.
        for _ in 0 ..< breaks.count {
            var pick: (group: Int, across: Int)?
            for (i, group) in groups.enumerated() where group.length < StudioSession.track {
                let sides = [i > 0 ? i - 1 : nil, i < breaks.count ? i : nil].compactMap { $0 }
                    .filter { group.length < StudioSession.shortestTrack || breaks[$0] < StudioSession.longPause }
                guard let across = sides.min(by: { breaks[$0] < breaks[$1] }) else { continue }
                if pick == nil || group.length < groups[pick!.group].length { pick = (i, across) }
            }
            guard let pick else { break }
            groups[pick.across].parts += groups[pick.across + 1].parts
            groups[pick.across].length += groups[pick.across + 1].length
            groups.remove(at: pick.across + 1)
            breaks.remove(at: pick.across)
        }
        return zip(groups, groups.dropFirst()).map { ($0.parts.last!.upperBound + $1.parts.first!.lowerBound) / 2 }
    }

    /// The pause between two times, in seconds as `pauseWeights` counts them.
    static func pause(_ weights: [Float], from: Double, to: Double) -> Double {
        let a = max(0, Int((from / RecordingAnalysis.cell).rounded()))
        let b = min(weights.count, Int((to / RecordingAnalysis.cell).rounded()))
        return a < b ? Double(weights[a ..< b].reduce(0, +)) * RecordingAnalysis.cell : 0
    }

    /// The tracks of a recording's lanes: cut where `trackCuts` finds a break in what the lanes heard, and where Split
    /// broke a track.
    static func tracks(lanes: [RecordingAnalysis], kept: [ClosedRange<Double>], joins: [ClosedRange<Double>], splits: [Double],
                       cuts partCuts: [Double] = [], names: [ProjectName]) -> [StudioTrack] {
        let cuts = trackCuts(kept: kept, weights: pauseWeights(lanes)) + splits + partCuts
        return tracks(kept: split(kept, at: partCuts), joins: joins, cuts: cuts, names: names)
    }

    /// Where Split part cuts for a playhead at `time`: at the nearest quarter second, where the parts' cells end.
    static func cutTime(_ time: Double) -> Double { (time / RecordingAnalysis.cell).rounded() * RecordingAnalysis.cell }

    /// The ranges cut at each of `cuts` that falls inside one of them, for the tracks after Split part.
    static func split(_ ranges: [ClosedRange<Double>], at cuts: [Double]) -> [ClosedRange<Double>] {
        guard !cuts.isEmpty else { return ranges }
        return ranges.flatMap { range -> [ClosedRange<Double>] in
            let inside = cuts.filter { range.lowerBound + 1e-9 < $0 && $0 < range.upperBound - 1e-9 }.sorted()
            let ends = [range.lowerBound] + inside + [range.upperBound]
            return zip(ends, ends.dropFirst()).map { $0 ... $1 }
        }
    }

    /// Where Split breaks a track of several parts: in the middle of the longest pause between them, the longest time
    /// between them when the pauses are equal.
    static func splitTime(of track: StudioTrack, lanes: [RecordingAnalysis]) -> Double? {
        let weights = pauseWeights(lanes)
        let gaps = zip(track.parts, track.parts.dropFirst()).map { ($0.upperBound, $1.lowerBound) }
        let best = gaps.max { a, b in
            let pa = pause(weights, from: a.0, to: a.1), pb = pause(weights, from: b.0, to: b.1)
            return pa != pb ? pa < pb : a.1 - a.0 < b.1 - b.0
        }
        return best.map { ($0.0 + $0.1) / 2 }
    }

    /// The names given to parts: the first name at a time inside each part.
    static func partName(_ part: ClosedRange<Double>, names: [ProjectName]) -> String? {
        names.first { !$0.track && part.lowerBound <= $0.time && $0.time < part.upperBound }?.name
    }

    /// The name of the first named marker inside a part, which the part shows while it has no name.
    static func markerName(_ part: ClosedRange<Double>, markers: [StudioMarker]) -> String? {
        markers.sorted { $0.time < $1.time }
            .first { part.lowerBound <= $0.time && $0.time < part.upperBound && !($0.name ?? "").trimmingCharacters(in: .whitespaces).isEmpty }?
            .name
    }

    /// Ranges that overlap or touch, as one.
    static func merge(_ ranges: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, range.lowerBound <= last.upperBound + 1e-9 {
                out[out.count - 1] = last.lowerBound ... max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    /// The edits without what they say about `range`, where new audio was recorded: a part that was kept or left out
    /// there was a choice about the audio that it replaced.
    static func cutting(_ edits: [RecordingAnalysis.Edit], _ range: ClosedRange<Double>) -> [RecordingAnalysis.Edit] {
        edits.flatMap { edit -> [RecordingAnalysis.Edit] in
            guard edit.start < range.upperBound, edit.end > range.lowerBound else { return [edit] }
            var parts: [RecordingAnalysis.Edit] = []
            if edit.start < range.lowerBound { parts.append(.init(start: edit.start, end: range.lowerBound, include: edit.include)) }
            if edit.end > range.upperBound { parts.append(.init(start: range.upperBound, end: edit.end, include: edit.include)) }
            return parts
        }
    }
}

/// The frames that Save writes: the kept parts one after the other, and for each lane the frames inside them that the
/// lane leaves out, which are muted.
struct StudioCut: Equatable, Sendable {
    var parts: [Range<Int64>]
    /// One list for each lane, in the order of the lanes, sorted.
    var mutes: [[Range<Int64>]]

    var frames: Int64 { parts.reduce(0) { $0 + Int64($1.count) } }

    /// Everything in `range`, with nothing muted.
    static func whole(_ range: Range<Int64>) -> StudioCut { StudioCut(parts: range.isEmpty ? [] : [range], mutes: []) }

    /// The kept parts, with the parts that each lane keeps (`lanes`, in the order of the lanes) muting the rest of it.
    init(kept: [ClosedRange<Double>], lanes: [[ClosedRange<Double>]], rate: Double) {
        let frame = { (seconds: Double) in Int64((max(0, seconds) * rate).rounded()) }
        let parts = kept.map { frame($0.lowerBound) ..< frame($0.upperBound) }.filter { !$0.isEmpty }
        self.parts = parts
        mutes = lanes.map { regions in
            let keeps = regions.map { frame($0.lowerBound) ..< frame($0.upperBound) }.filter { !$0.isEmpty }
            return parts.flatMap { Self.subtract(keeps, from: $0) }
        }
    }

    init(parts: [Range<Int64>], mutes: [[Range<Int64>]]) {
        self.parts = parts
        self.mutes = mutes
    }

    /// What is left of `range` without `holes`, which are sorted.
    static func subtract(_ holes: [Range<Int64>], from range: Range<Int64>) -> [Range<Int64>] {
        var out: [Range<Int64>] = []
        var from = range.lowerBound
        for hole in holes where hole.upperBound > from && hole.lowerBound < range.upperBound {
            if hole.lowerBound > from { out.append(from ..< hole.lowerBound) }
            from = max(from, hole.upperBound)
        }
        if from < range.upperBound { out.append(from ..< range.upperBound) }
        return out
    }
}
