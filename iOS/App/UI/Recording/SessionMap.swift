import Foundation

/// Where the recording's time sits on the session view's lines. With All, every second shows where it was recorded.
/// With Enabled, only the enabled time shows, one stretch after the other, and each stretch of disabled time becomes a
/// gap at the point where it was taken out. Times of the recording are "time", times along the lines are "shown".
struct SessionMap: Equatable {
    /// A stretch of the recording that shows, and where it starts along the lines.
    struct Segment: Equatable {
        let range: ClosedRange<Double>
        let start: Double

        var length: Double { range.upperBound - range.lowerBound }
        var end: Double { start + length }
    }

    /// Disabled time that doesn't show, and the point along the lines where it was taken out.
    struct Gap: Equatable {
        let range: ClosedRange<Double>
        let at: Double
    }

    private(set) var segments: [Segment] = []
    private(set) var gaps: [Gap] = []
    /// Seconds along the lines.
    private(set) var duration: Double = 0
    /// Every second shows.
    let whole: Bool

    /// Every second of a recording that lasts `duration`.
    init(duration: Double = 0) {
        whole = true
        self.duration = max(0, duration)
        segments = [Segment(range: 0 ... self.duration, start: 0)]
    }

    /// Only the `enabled` time of a recording that lasts `duration`.
    init(enabled: [ClosedRange<Double>], duration: Double) {
        whole = false
        var start = 0.0, last = 0.0
        for range in StudioSound.merge(enabled) {
            let range = max(0, range.lowerBound) ... min(duration, range.upperBound)
            guard range.upperBound > range.lowerBound + 1e-9 else { continue }
            if range.lowerBound > last + 1e-9 { gaps.append(Gap(range: last ... range.lowerBound, at: start)) }
            segments.append(Segment(range: range, start: start))
            start += range.upperBound - range.lowerBound
            last = range.upperBound
        }
        if duration > last + 1e-9 { gaps.append(Gap(range: last ... duration, at: start)) }
        self.duration = start
    }

    /// The segment that holds `time` or comes after it, by binary search.
    private func segmentIndex(holding time: Double) -> Int {
        var low = 0, high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].range.upperBound < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    /// Where a second of the recording shows along the lines. Disabled time shows at its gap.
    func shown(_ time: Double) -> Double {
        if whole { return time }
        let i = segmentIndex(holding: time)
        guard i < segments.count else { return duration }
        let segment = segments[i]
        return segment.start + max(0, time - segment.range.lowerBound)
    }

    /// The second of the recording at a point along the lines. At the point of a gap it is the start of the enabled
    /// time after the gap.
    func time(_ shown: Double) -> Double {
        if whole { return shown }
        guard !segments.isEmpty else { return 0 }
        var low = 0, high = segments.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if segments[mid].start <= shown + 1e-9 { low = mid } else { high = mid - 1 }
        }
        let segment = segments[low]
        return min(segment.range.upperBound, segment.range.lowerBound + max(0, shown - segment.start))
    }

    /// The stretches of the recording that show between two points along the lines, each cut to that window.
    func pieces(from a: Double, to b: Double) -> [Segment] {
        segments.compactMap { segment in
            let low = max(a, segment.start), high = min(b, segment.end)
            guard high > low + 1e-9 else { return nil }
            let offset = segment.range.lowerBound - segment.start
            return Segment(range: low + offset ... high + offset, start: low)
        }
    }
}

extension SessionSnapshot {
    /// The start of the next part of `kind` after `time`, or of the first one when none comes after it. Nil when the
    /// recording has no part of that kind.
    func nextPart(of kind: SoundKind, after time: Double) -> Double? {
        let starts = parts.filter { $0.kind == kind }.map(\.range.lowerBound)
        return starts.first { $0 > time + 0.05 } ?? starts.first
    }

    /// The next place after `time` where `stem` comes in, or the first one when none comes after it.
    func nextEntrance(of stem: Stem, after time: Double) -> Double? {
        let times = entrances.filter { $0.stem == stem }.map(\.time)
        return times.first { $0 > time + 0.05 } ?? times.first
    }

    /// The nearest start of a silent quarter second within `reach` seconds of `time`, which is where an edge that a
    /// finger moves comes to rest. `time` itself when no quarter second near it is silent.
    func quietEdge(near time: Double, reach: Double = 2) -> Double {
        let cell = RecordingAnalysis.cell
        let center = Int((time / cell).rounded())
        for step in 0 ... Int(reach / cell) {
            for i in step == 0 ? [center] : [center - step, center + step]
                where kinds.indices.contains(i) && kinds[i] == .silence {
                return Double(i) * cell
            }
        }
        return time
    }
}

extension RecordingText {
    /// "3:12.25": minutes, seconds and quarter seconds, for the loupe.
    static func quarters(_ t: TimeInterval) -> String {
        let quarters = max(0, Int((t * 4).rounded()))
        return "\(quarters / 240):" + String(format: "%02d", quarters / 4 % 60) + "." + String(format: "%02d", quarters % 4 * 25)
    }
}
