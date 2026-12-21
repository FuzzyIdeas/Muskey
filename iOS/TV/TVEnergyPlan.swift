import Foundation

/// The parts of a song where its energy rises a lot and stays up for a while: a drop, a chorus, a climax. The TV's
/// record turns the other way through each of them (TVRecordMotion).
///
/// They are found in the song's waveform bars (WaveLevels), which spread a song's loudness so that its sections read
/// apart: a part counts when the seconds after a moment are much louder than the seconds before it, and it ends when
/// the song falls back about halfway to where it was before. Its start is the beat where the loudness steps up the
/// most, which the record's release lands on.
enum TVEnergyPlan {
    /// One loud part of the song, in seconds of the song.
    struct Lift: Equatable, Sendable {
        var start: Double
        var end: Double
    }

    /// How much louder, in the height of the bars from 0 to 1, the seconds after a moment are than the seconds before
    /// it, for the moment to start a loud part.
    static let rise: Float = 0.22
    /// The seconds after the start that a loud part has to be loud on average, in bar heights.
    static let loud: Float = 0.5
    /// The seconds before a moment and after it that are compared.
    static let before = 8.0
    static let after = 8.0
    /// The shortest loud part, the least time between two of them, and how far into the song the first may start.
    static let shortest = 8.0
    static let gap = 8.0
    /// A loud part that stays loud this long ends at the biggest step down in its last 35 seconds: the record turns
    /// back before a song that is loud from its first chorus to its end has gone by.
    static let longest = 60.0
    static let first = 6.0
    /// How far from the best moment of the comparison the start may move to a bigger change in the music, in seconds,
    /// and how much more the second after that change has to rise over the second before it than at the first guess.
    static let reach = 2.0
    static let clearer: Float = 1.6

    /// The loud parts of a song whose bars are `bars` over `duration` seconds. A bar of -1 wasn't heard yet.
    static func lifts(bars: [Float], duration: Double) -> [Lift] {
        let n = bars.count
        guard n > 100, duration > 20 else { return [] }
        let rate = Double(n) / duration
        // A song whose bars aren't all known yet gets its plan once they are.
        guard bars.allSatisfy({ $0 >= 0 }) else { return [] }
        var sums = [Double](repeating: 0, count: n + 1)
        for i in 0 ..< n { sums[i + 1] = sums[i] + Double(bars[i]) }
        func mean(_ from: Int, _ to: Int) -> Float {
            let a = max(0, min(n, from)), b = max(0, min(n, to))
            return b > a ? Float((sums[b] - sums[a]) / Double(b - a)) : 0
        }
        func bins(_ seconds: Double) -> Int { max(1, Int((seconds * rate).rounded())) }

        let pre = bins(before), post = bins(after), quarter = bins(0.25), second = bins(1), half = bins(1.5)
        let earliest = bins(first)
        /// The steepest step up within `range` of `centre`, over a quarter of a second on each side, no earlier than
        /// `floor`.
        func steepest(around centre: Int, within range: Int, floor: Int = 0) -> Int {
            let from = max(quarter, floor, centre - range), to = max(from, min(n - quarter, centre + range))
            var at = centre, top: Float = -1
            for j in from ..< to {
                let step = mean(j, j + quarter) - mean(j - quarter, j)
                if step > top { top = step; at = j }
            }
            return at
        }
        /// How much louder the second after a moment is than the second before it.
        func gain(_ j: Int) -> Float { mean(j, j + second) - mean(j - second, j) }
        // How much louder the seconds after each moment are than the seconds before it.
        var score = [Float](repeating: 0, count: n)
        for i in max(pre, bins(first)) ..< max(max(pre, bins(first)), n - post) {
            let up = mean(i, i + post), down = mean(i - pre, i)
            score[i] = up >= loud ? up - down : 0
        }

        var lifts: [Lift] = []
        var i = 0
        while i < n {
            guard score[i] >= rise else { i += 1; continue }
            // The best moment of this rise, within four seconds after it.
            var best = i
            for j in i ..< min(n, i + bins(4)) where score[j] > score[best] { best = j }
            // The exact start: the steepest step up within a second of it, over a quarter of a second on each side.
            let start = steepest(around: best, within: second)
            // Eight seconds on each side find the loud part, but can put its best moment a second or two away from the
            // beat where the music changes: when the part keeps growing after it starts, or a build-up comes before it.
            // The biggest rise from one second to the next within reach of the best moment marks that change, and the
            // steepest step near it becomes the start when it rises clearly more than the first guess, so the record
            // lets go on that beat. The end and the joining of close parts stay with the first guess.
            var edge = best, biggest: Float = -1
            let from = max(second, earliest, best - bins(reach)), to = max(from, min(n - second, best + bins(reach)))
            for j in from ..< to {
                let r = gain(j)
                if r > biggest { biggest = r; edge = j }
            }
            let other = steepest(around: edge, within: bins(0.5), floor: earliest)
            let beat = gain(other) > gain(start) * clearer ? other : start
            let below = mean(start - pre, start), above = mean(start, start + post)
            let fallsTo = below + (above - below) * 0.5
            // The end: the first moment after the shortest part where the song stays under halfway for two seconds.
            var end = n
            var j = start + bins(shortest)
            while j < min(n, start + bins(longest)) {
                if mean(j - half, j + half) < fallsTo, mean(j, j + bins(2)) < fallsTo {
                    // The steepest step down within a second of it.
                    var drop = j, deepest: Float = 1
                    for k in max(quarter, j - second) ..< min(n - quarter, j + second) {
                        let step = mean(k, k + quarter) - mean(k - quarter, k)
                        if step < deepest { deepest = step; drop = k }
                    }
                    end = max(drop, start + bins(shortest))
                    break
                }
                j += 1
            }
            if end == n, start + bins(longest) < n {
                var drop = start + bins(25), deepest: Float = 1
                for k in start + bins(25) ..< start + bins(longest) {
                    let step = mean(k, k + quarter) - mean(k - quarter, k)
                    if step < deepest { deepest = step; drop = k }
                }
                end = drop
            }
            let lift = Lift(start: Double(beat) / rate, end: min(duration, Double(end) / rate))
            if let last = lifts.last, Double(start) / rate - last.end < gap {
                // Too close to the last one to read as a new rise: the two make one loud part.
                lifts[lifts.count - 1].end = max(last.end, lift.end)
            } else {
                lifts.append(lift)
            }
            i = max(end, i + 1)
        }
        return lifts
    }

    /// `--mock-lifts=8-20,40-55` sets the loud parts of every song, for trying the record's motion in the simulator.
    static let mocked: [Lift]? = ProcessInfo.processInfo.arguments
        .first { $0.hasPrefix("--mock-lifts=") }
        .map { argument in
            argument.dropFirst("--mock-lifts=".count).split(separator: ",").compactMap { part in
                let ends = part.split(separator: "-").compactMap { Double($0) }
                return ends.count == 2 ? Lift(start: ends[0], end: ends[1]) : nil
            }
        }
}
