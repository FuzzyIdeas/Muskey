import Accelerate
import AVFoundation
import SoundAnalysis

// What a recording from the microphone sounds like, part by part: the levels and the scores of Apple's sound classifier
// in quarter seconds, the kinds worked out from them (music, speech, noise and silence), and the parts kept for the key
// and for saving. The Mac's microphone recording and the iPhone's recording screen both use it.

/// What a part of a recording from the microphone sounds like, which decides whether its key counts.
enum SoundKind: String, Codable, CaseIterable {
    case music, speech, noise, silence
}

/// How readily each kind is heard, from 0 to 1. A higher Silence takes louder parts as silence, a higher Noise asks
/// the classifier to be surer before a part counts as music, and a higher Speech takes more parts as speech.
struct RecordingSensitivity: Codable, Equatable {
    /// Where each bar starts, and where a double-click on it puts it back.
    static let standard = 0.5

    var silence = standard
    var noise = standard
    var speech = standard

    /// The level under which a part is silent, in dBFS.
    var silenceLevel: Float { Float(-60 + 30 * silence) }
    /// The music score that a part needs to count as music.
    var musicScore: Float { Float(0.3 + 0.5 * noise) }
    /// The speech score that a part needs to count as speech.
    var speechScore: Float { Float(0.8 - 0.6 * speech) }
    /// The mean music score that voices between two parts of music need to count as singing. Talk scores under half of it.
    var singingScore: Float { musicScore * 0.45 }
    /// How much higher voices between two parts of music may score as speech than as music and still count as singing.
    var talkMargin: Float { Float(1.3 * (1 - speech)) }
}

/// A recording from the microphone, in cells of a quarter second: the level of each cell, the scores that Apple's sound
/// classifier gave the window around it, and the parts that a person added to the key or left out of it. The parts
/// used for the key are worked out from these each time, so a change of sensitivity moves them at once.
struct RecordingAnalysis: Codable, Equatable {
    static let cell = 0.25
    /// Music shorter than this is left out, and a gap in music shorter than this is filled.
    static let shortest = 2.0
    /// The longest rest inside the playing (see `isRest`) that a part keeps, in seconds.
    static let longestRest = 8.0
    /// How many seconds of a gap `isSinging` asks for music in at a time. A held consonant or a breath is shorter.
    static let singingSpan = 4.0
    /// How many seconds of plain talk in a gap are enough to make it a pause.
    static let talkSpan = 2.0

    var rate: Double
    var levels: [Float] = []
    /// -1 while the classifier hasn't reached the cell yet.
    var music: [Float] = []
    var speech: [Float] = []
    var silence: [Float] = []
    var sensitivity = RecordingSensitivity()
    var edits: [Edit] = []
    /// The kinds kept whole before the edits, music alone while nil. Turning a kind on keeps every part of it, and a
    /// change of sensitivity still moves them.
    var keptKinds: [SoundKind]?
    /// The cells that nothing was recorded in, such as the time before or after a layer recorded over part of a
    /// recording. They are never kept, whatever kinds are kept or edited. Nil when every cell was recorded.
    var unrecorded: [Bool]?
    /// The everyday sounds that the classifier was sure of, such as a dog barking or a doorbell, sorted by their start.
    /// They are read from the same windows as the scores, so they cost no extra listening. Nil when none was heard, and
    /// in files written before the marks existed.
    var sounds: [Sound]?
    /// Times where a person cut a part in two, so that each half is enabled, disabled and named alone. Nil before the
    /// first cut.
    var cuts: [Double]?

    /// An everyday sound over a stretch of the recording, from one or more windows of the classifier in a row.
    struct Sound: Codable, Equatable {
        /// The group that the classifier's label belongs to (`soundGroups`), such as "dog" for any of its dog labels.
        var sound: String
        var start: Double
        var end: Double
        /// The surest window's confidence.
        var confidence: Float
    }

    /// A part that a click or a drag added to the key or left out of it, applied in order over what was heard.
    struct Edit: Codable, Equatable {
        var start: Double
        var end: Double
        var include: Bool
    }

    struct Segment: Equatable {
        let kind: SoundKind
        let start: Double
        let end: Double
    }

    var duration: Double { Double(levels.count) * Self.cell }

    /// The quarter seconds that no window of the classifier scored, which read as noise.
    var unscored: Int { music.reduce(0) { $1 < 0 ? $0 + 1 : $0 } }

    mutating func addCell(level: Float) {
        levels.append(level)
        music.append(-1)
        speech.append(-1)
        silence.append(-1)
    }

    /// Scores for the cells whose middles fall between `start` and `end`, in seconds.
    mutating func score(from start: Double, to end: Double, music m: Float, speech s: Float, silence q: Float) {
        guard !levels.isEmpty else { return }
        let first = max(0, Int((start / Self.cell).rounded(.down)))
        let last = min(levels.count - 1, Int((end / Self.cell).rounded(.up)) - 1)
        guard first <= last else { return }
        for i in first ... last {
            music[i] = m
            speech[i] = s
            silence[i] = q
        }
    }

    func kind(at i: Int) -> SoundKind {
        if levels[i] < sensitivity.silenceLevel || silence[i] > 0.6 { return .silence }
        let m = music[i], s = speech[i]
        if m < 0 { return .noise }
        let speaking = s >= sensitivity.speechScore && s > m
        if m >= sensitivity.musicScore, !speaking { return .music }
        return speaking ? .speech : .noise
    }

    func kinds() -> [SoundKind] { levels.indices.map(kind(at:)) }

    func keeps(_ kind: SoundKind) -> Bool { keptKinds?.contains(kind) ?? (kind == .music) }

    /// The same analysis with music alone kept whole, which is what the key is read from.
    var musicKept: RecordingAnalysis {
        var copy = self
        copy.keptKinds = nil
        return copy
    }

    /// The cells kept: the kinds kept whole (music at first), with their short gaps filled and their short bits left
    /// out, then the edits.
    func included() -> [Bool] {
        let count = levels.count
        let kept = Set(SoundKind.allCases.filter(keeps))
        let kinds = kinds()
        var keep = kinds.map { kept.contains($0) }
        let short = Int(Self.shortest / Self.cell)
        // Gaps first, so two parts of a song with a breath or a rest between them stay one part.
        var i = 0
        while i < count {
            guard !keep[i] else { i += 1; continue }
            var j = i
            while j < count, !keep[j] { j += 1 }
            if i > 0, j < count, j - i < short || isRest(i ..< j, kinds: kinds) || isSinging(i ..< j, kinds: kinds) {
                for k in i ..< j { keep[k] = true }
            }
            i = j
        }
        i = 0
        while i < count {
            guard keep[i] else { i += 1; continue }
            var j = i
            while j < count, keep[j] { j += 1 }
            if j - i < short { for k in i ..< j { keep[k] = false } }
            i = j
        }
        for edit in edits {
            let first = max(0, Int((edit.start / Self.cell).rounded()))
            let last = min(count, Int((edit.end / Self.cell).rounded()))
            if first < last { for k in first ..< last { keep[k] = edit.include } }
        }
        if let unrecorded {
            for k in keep.indices where k < unrecorded.count && unrecorded[k] { keep[k] = false }
        }
        return keep
    }

    /// A quiet stretch between kept parts that is a rest inside the playing, such as notes that die away under the
    /// silence level: at most `longestRest` seconds, with less than a second of talk in it, and scored as music by the
    /// classifier on average. A part keeps its rests, so a song isn't cut into pieces at its quiet moments.
    private func isRest(_ cells: Range<Int>, kinds: [SoundKind]) -> Bool {
        guard cells.count <= Int(Self.longestRest / Self.cell) else { return false }
        var scored = 0, talk = 0
        var total: Float = 0
        for k in cells {
            if kinds[k] == .speech { talk += 1 }
            guard music[k] >= 0 else { continue }
            scored += 1
            total += music[k]
        }
        return talk < Int(1 / Self.cell) && scored > 0 && total / Float(scored) >= sensitivity.musicScore * 0.8
    }

    /// A stretch between kept parts that the classifier takes for talk or noise although the voices in it still sing.
    /// Voices without instruments score high as speech and as music at once, and plain talk scores next to nothing as
    /// music, so both scores over a few seconds tell them apart where the kind of one quarter second can't. The whole
    /// stretch needs some music, and no `talkSpan` seconds of it may score much higher as speech than as music, so talk
    /// between two songs, or over a quiet instrument, stays a pause. A mostly silent stretch is left to `isRest`.
    private func isSinging(_ cells: Range<Int>, kinds: [SoundKind]) -> Bool {
        guard keeps(.music), cells.allSatisfy({ music[$0] >= 0 }),
              cells.filter({ kinds[$0] == .silence }).count * 2 < cells.count else { return false }
        let leastMusic = means(of: cells, over: Self.singingSpan) { music[$0] }.min() ?? 0
        let mostTalk = means(of: cells, over: Self.talkSpan) { speech[$0] - music[$0] }.max() ?? 0
        return leastMusic >= sensitivity.singingScore && mostTalk <= sensitivity.talkMargin
    }

    /// The mean of a score over each run of `seconds` in `cells`, or over all of them when they are fewer.
    private func means(of cells: Range<Int>, over seconds: Double, _ score: (Int) -> Float) -> [Float] {
        let span = min(cells.count, Int(seconds / Self.cell))
        guard span > 0 else { return [] }
        var total = cells.prefix(span).reduce(Float(0)) { $0 + score($1) }
        var out = [total / Float(span)]
        for k in cells.dropFirst(span) {
            total += score(k) - score(k - span)
            out.append(total / Float(span))
        }
        return out
    }

    /// The run of cells left out of the key around `time`, nil when that cell is used for the key.
    func leftOut(at time: Double) -> ClosedRange<Double>? {
        let keep = included()
        let i = Int(time / Self.cell)
        guard keep.indices.contains(i), !keep[i] else { return nil }
        var from = i, to = i + 1
        while from > 0, !keep[from - 1] { from -= 1 }
        while to < keep.count, !keep[to] { to += 1 }
        return Double(from) * Self.cell ... Double(to) * Self.cell
    }

    /// The parts used for the key, in seconds.
    func regions() -> [ClosedRange<Double>] {
        runs(of: included()).filter(\.value).map { Double($0.start) * Self.cell ... Double($0.end) * Self.cell }
    }

    /// Runs of cells of one kind, for drawing.
    func segments() -> [Segment] {
        runs(of: kinds()).map { Segment(kind: $0.value, start: Double($0.start) * Self.cell, end: Double($0.end) * Self.cell) }
    }

    private func runs<T: Equatable>(of values: [T]) -> [(value: T, start: Int, end: Int)] {
        var result: [(value: T, start: Int, end: Int)] = []
        var i = 0
        while i < values.count {
            var j = i
            while j < values.count, values[j] == values[i] { j += 1 }
            result.append((values[i], i, j))
            i = j
        }
        return result
    }

    /// The pieces that a click changes, in order: each part used for the key, and each run of one kind left out of it.
    struct Piece: Equatable {
        let range: ClosedRange<Double>
        /// Music used for the key, or the kind of a part left out of it.
        let kind: SoundKind
        let included: Bool
    }

    func pieces() -> [Piece] {
        let keep = included(), kinds = kinds()
        let keys: [Int] = keep.indices.map { keep[$0] ? -1 : SoundKind.allCases.firstIndex(of: kinds[$0])! }
        return runs(of: keys).map { run in
            Piece(range: Double(run.start) * Self.cell ... Double(run.end) * Self.cell,
                  kind: run.value < 0 ? .music : SoundKind.allCases[run.value], included: run.value < 0)
        }
    }

    func piece(at time: Double) -> Piece? { pieces().first { $0.range.lowerBound <= time && time < $0.range.upperBound } }

    /// The parts of a long recording: runs of one kind that are kept or left out together, where a run shorter than
    /// `minimum` seconds joins the part before it (the one after it, at the start) when both are kept or both are left
    /// out. The parts are cut from what the kinds keep without the taps and drags, so that a second tap on a part undoes
    /// the first, and then split where a tap or a drag keeps only some of a part, and at `cuts`. A part takes the kind
    /// that most of its cells have.
    func parts(merging minimum: Double) -> [Piece] {
        let cutCells = Set((cuts ?? []).map { Int(($0 / Self.cell).rounded()) })
        var plain = self
        plain.edits = []
        let rule = plain.included(), keep = included(), kinds = kinds()
        let keys = rule.indices.map { (rule[$0], kinds[$0]) }
        var runs: [(included: Bool, start: Int, end: Int)] = []
        var i = 0
        while i < keys.count {
            var j = i
            while j < keys.count, keys[j] == keys[i] { j += 1 }
            runs.append((keys[i].0, i, j))
            i = j
        }
        let short = Int((minimum / Self.cell).rounded())
        var merged: [(included: Bool, start: Int, end: Int)] = []
        for run in runs {
            if let last = merged.last, last.included == run.included,
               run.end - run.start < short || last.end - last.start < short {
                merged[merged.count - 1].end = run.end
            } else {
                merged.append(run)
            }
        }
        var pieces: [Piece] = []
        for run in merged {
            var a = run.start
            while a < run.end {
                var b = a
                while b < run.end, keep[b] == keep[a], b == a || !cutCells.contains(b) { b += 1 }
                var counts = [SoundKind: Int]()
                for k in a ..< b { counts[kinds[k], default: 0] += 1 }
                let kind = SoundKind.allCases.max { counts[$0, default: 0] < counts[$1, default: 0] } ?? .silence
                pieces.append(Piece(range: Double(a) * Self.cell ... Double(b) * Self.cell, kind: kind, included: keep[a]))
                a = b
            }
        }
        return pieces
    }

    /// Keeps or leaves out `range` whole, over what was heard there.
    mutating func set(_ range: ClosedRange<Double>, included: Bool) {
        add(Edit(start: range.lowerBound, end: range.upperBound, include: included))
    }

    /// The edits without what they say about the cells of `kind`, for a kind turned on or off whole: the kind's rule
    /// then decides for each of its parts, and the edits keep what they say about the other kinds.
    func edits(clearing kind: SoundKind) -> [Edit] {
        let kinds = kinds()
        return edits.flatMap { edit -> [Edit] in
            let first = max(0, Int((edit.start / Self.cell).rounded())), last = min(kinds.count, Int((edit.end / Self.cell).rounded()))
            guard first < last else { return [] }
            var out: [Edit] = []
            var k = first
            while k < last {
                guard kinds[k] != kind else { k += 1; continue }
                var j = k
                while j < last, kinds[j] != kind { j += 1 }
                let start = k == first ? edit.start : Double(k) * Self.cell
                let end = j == last ? edit.end : Double(j) * Self.cell
                out.append(Edit(start: start, end: end, include: edit.include))
                k = j
            }
            return out
        }
    }

    /// A click on the line under the waveform, or an Option-click on the waveform: a part used for the key is left
    /// out, and a run of one kind left out of it is added.
    mutating func toggle(at time: Double) {
        guard let piece = piece(at: time) else { return }
        add(Edit(start: piece.range.lowerBound, end: piece.range.upperBound, include: !piece.included))
    }

    /// Adds an edit over the ones that it covers whole, which no longer change anything. A part toggled back to what
    /// was heard leaves no edit, so a later change of sensitivity still moves it.
    mutating func add(_ edit: Edit) {
        edits.removeAll { edit.start <= $0.start && $0.end <= edit.end }
        let first = max(0, Int((edit.start / Self.cell).rounded())), last = min(levels.count, Int((edit.end / Self.cell).rounded()))
        guard first < last else { return }
        let keep = included()
        if keep[first ..< last].allSatisfy({ $0 == edit.include }) { return }
        edits.append(edit)
    }

    /// A drag of an edge of a part used for the key, from `old` to `new`.
    mutating func moveEdge(of region: ClosedRange<Double>, start: Bool, to new: Double) {
        let new = min(duration, max(0, new))
        if start {
            let edge = min(new, region.upperBound - Self.cell)
            add(edge < region.lowerBound ? Edit(start: edge, end: region.lowerBound, include: true)
                : Edit(start: region.lowerBound, end: edge, include: false))
        } else {
            let edge = max(new, region.lowerBound + Self.cell)
            add(edge > region.upperBound ? Edit(start: region.upperBound, end: edge, include: true)
                : Edit(start: edge, end: region.upperBound, include: false))
        }
    }

    /// The classifier's labels that count as music or as speech.
    static let musicLabels: Set<String> = [
        "music", "singing", "choir_singing", "rapping", "humming", "whistling", "yodeling", "orchestra", "accordion", "acoustic_guitar",
        "bagpipes", "banjo", "bass_drum", "bass_guitar", "bassoon", "bowed_string_instrument", "brass_instrument", "cello", "clarinet",
        "cowbell", "cymbal", "didgeridoo", "disc_scratching", "double_bass", "drum", "drum_kit", "electric_guitar", "electric_piano",
        "electronic_organ", "flute", "french_horn", "glockenspiel", "gong", "guitar", "guitar_strum", "guitar_tapping", "hammond_organ",
        "harmonica", "harp", "harpsichord", "hi_hat", "keyboard_musical", "mallet_percussion", "mandolin", "marimba_xylophone", "oboe",
        "organ", "percussion", "piano", "plucked_string_instrument", "rattle_instrument", "saxophone", "shofar", "singing_bowl", "sitar",
        "snare_drum", "steel_guitar_slide_guitar", "steelpan", "synthesizer", "tabla", "tambourine", "theremin", "timpani", "trombone",
        "trumpet", "ukulele", "vibraphone", "violin_fiddle", "wind_instrument", "zither",
    ]
    static let speechLabels: Set<String> = [
        "speech", "whispering", "chatter", "babble", "shout", "yell", "laughter", "giggling", "chuckle_chortle", "belly_laugh", "snicker",
        "children_shouting",
    ]

    /// The scores of one window of the classifier: the surest label of each group.
    static func scores(_ result: SNClassificationResult) -> (music: Float, speech: Float, silence: Float) {
        var music: Float = 0, speech: Float = 0, silence: Float = 0
        for item in result.classifications {
            let confidence = Float(item.confidence)
            if musicLabels.contains(item.identifier) { music = max(music, confidence) }
            else if speechLabels.contains(item.identifier) { speech = max(speech, confidence) }
            else if item.identifier == "silence" { silence = confidence }
        }
        return (music, speech, silence)
    }

    // MARK: Everyday sounds

    /// The confidence from which an everyday sound is marked. Lower ones mark too much of what a room sounds like.
    static let soundConfidence: Float = 0.8
    /// Two windows of the same sound with at most this many seconds between them are one mark, so a dog that barks a
    /// few times in a row gets one mark.
    static let soundGap = 1.0

    /// The classifier's labels of everyday sounds that can interrupt practice, by the group that a mark shows. None of
    /// them counts as music or speech.
    static let soundGroups: [String: String] = [
        "dog": "dog", "dog_bark": "dog", "dog_bow_wow": "dog", "dog_growl": "dog", "dog_howl": "dog", "dog_whimper": "dog",
        "cat": "cat", "cat_meow": "cat", "cat_purr": "cat",
        "bird": "bird", "bird_chirp_tweet": "bird", "bird_squawk": "bird", "bird_vocalization": "bird", "crow_caw": "bird",
        "owl_hoot": "bird", "pigeon_dove_coo": "bird",
        "applause": "applause", "clapping": "applause", "cheering": "applause",
        "door": "door", "knock": "door", "door_slam": "door", "door_sliding": "door",
        "door_bell": "doorbell",
        "telephone": "phone", "telephone_bell_ringing": "phone", "ringtone": "phone",
        "alarm_clock": "alarm", "smoke_detector": "alarm",
        "baby_crying": "baby", "baby_laughter": "baby",
        "cough": "cough",
        "sneeze": "sneeze", "nose_blowing": "sneeze",
        "siren": "siren", "ambulance_siren": "siren", "police_siren": "siren", "fire_engine_siren": "siren",
        "civil_defense_siren": "siren", "emergency_vehicle": "siren",
        "car_horn": "car_horn", "air_horn": "car_horn",
        "glass_breaking": "glass",
        "thunder": "thunder", "thunderstorm": "thunder",
        "keys_jangling": "keys",
        "microwave_oven": "microwave",
    ]

    /// The surest everyday sound of one window, as its group, nil when none is sure enough. A sound has to be surer
    /// than any music label too, since a drum hit or a clap in time can score as a knock or as applause.
    static func sound(_ classifications: [(identifier: String, confidence: Double)]) -> (sound: String, confidence: Float)? {
        var best: (sound: String, confidence: Float)?
        var music: Float = 0
        for item in classifications {
            let confidence = Float(item.confidence)
            if musicLabels.contains(item.identifier) {
                music = max(music, confidence)
            } else if let group = soundGroups[item.identifier], confidence >= soundConfidence, confidence > best?.confidence ?? 0 {
                best = (group, confidence)
            }
        }
        guard let best, best.confidence > music else { return nil }
        return best
    }

    static func sound(_ result: SNClassificationResult) -> (sound: String, confidence: Float)? {
        sound(result.classifications.map { (identifier: $0.identifier, confidence: $0.confidence) })
    }

    /// A sound heard over the middle half of a window, merged into the latest mark of the same sound when it is close.
    mutating func hear(_ sound: String, confidence: Float, from start: Double, to end: Double) {
        var marks = sounds ?? []
        Self.add(Sound(sound: sound, start: start, end: end, confidence: confidence), to: &marks)
        sounds = marks
    }

    /// Adds a mark to marks sorted by their start, merged into the latest mark of the same sound that it touches or
    /// comes within `soundGap` of.
    static func add(_ mark: Sound, to marks: inout [Sound]) {
        if let i = marks.lastIndex(where: { $0.sound == mark.sound }),
           mark.start <= marks[i].end + soundGap, mark.end >= marks[i].start - soundGap {
            marks[i].start = min(marks[i].start, mark.start)
            marks[i].end = max(marks[i].end, mark.end)
            marks[i].confidence = max(marks[i].confidence, mark.confidence)
            return
        }
        let at = marks.firstIndex { $0.start > mark.start } ?? marks.count
        marks.insert(mark, at: at)
    }

    /// Marks from several places, such as the clips of a lane, sorted and with close marks of one sound merged.
    static func merged(_ marks: [Sound]) -> [Sound] {
        var out: [Sound] = []
        for mark in marks.sorted(by: { $0.start < $1.start }) { add(mark, to: &out) }
        return out
    }

    static func level(_ squares: Float, count: Int) -> Float {
        guard count > 0 else { return -100 }
        return max(-100, 10 * log10(max(squares / Float(count), 1e-10)))
    }
}

/// The classifier's results for a window, handed to a closure on the thread that analyses.
final class ClassifierObserver: NSObject, SNResultsObserving {
    let handle: (SNClassificationResult) -> Void
    /// A classifier that stops with an error scores nothing more, and its parts read as noise, so it is logged.
    let failed: ((Error) -> Void)?
    init(_ handle: @escaping (SNClassificationResult) -> Void, failed: ((Error) -> Void)? = nil) {
        self.handle = handle
        self.failed = failed
    }

    func request(_: SNRequest, didProduce result: SNResult) {
        if let result = result as? SNClassificationResult { handle(result) }
    }

    func request(_: SNRequest, didFailWithError error: Error) { failed?(error) }
}

extension RecordingAnalysis {
    /// The classifier hears windows this long, half of each new.
    static let window = 1.5

    /// The levels and the classifier's scores of a whole song file, keeping the sensitivity and the edits of `old`.
    static func analyze(_ url: URL, keeping old: RecordingAnalysis?) -> RecordingAnalysis? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.processingFormat.sampleRate
        var analysis = RecordingAnalysis(rate: rate)
        if let old {
            analysis.sensitivity = old.sensitivity
            analysis.edits = old.edits
        }
        let cellFrames = AVAudioFrameCount(rate * RecordingAnalysis.cell)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: cellFrames) else { return nil }
        while (try? file.read(into: buffer, frameCount: cellFrames)) != nil, buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] {
            var squares: Float = 0
            vDSP_svesq(channel, 1, &squares, vDSP_Length(buffer.frameLength))
            analysis.addCell(level: RecordingAnalysis.level(squares, count: Int(buffer.frameLength)))
        }
        guard let analyzer = try? SNAudioFileAnalyzer(url: url), let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return analysis }
        request.windowDuration = CMTime(seconds: window, preferredTimescale: 1000)
        request.overlapFactor = 0.5
        let observer = ClassifierObserver { result in
            let scores = RecordingAnalysis.scores(result)
            let start = result.timeRange.start.seconds, length = result.timeRange.duration.seconds
            analysis.score(from: start + length / 4, to: start + length * 3 / 4, music: scores.music, speech: scores.speech, silence: scores.silence)
            if let heard = RecordingAnalysis.sound(result) {
                analysis.hear(heard.sound, confidence: heard.confidence, from: start + length / 4, to: start + length * 3 / 4)
            }
        }
        guard (try? analyzer.add(request, withObserver: observer)) != nil else { return analysis }
        analyzer.analyze()
        return analysis
    }
}
