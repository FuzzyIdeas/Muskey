import Foundation

// The instruments heard in a recording, for the session view. After Stop, the stems model separates a window of the
// music every `InstrumentHearing.step` seconds, and a few more where an instrument changes between two windows. The
// level of each instrument in each window is saved beside the clip (<clip>.instruments.json), and a lane's windows are
// placed in the recording's time as its analysis is (StudioSound.lane). From them, the session view shows which
// instruments each part has, and where an instrument comes in after a long stretch without it.

/// The level of each instrument in one window of audio, from its stems.
struct InstrumentWindow: Codable, Equatable, Sendable {
    /// Seconds from the start of the clip's file, or of the recording once a lane places it.
    var start: Double
    var length: Double
    /// The level of each stem in dBFS, by `Stem.rawValue`.
    var levels: [Float]

    func level(_ stem: Stem) -> Float { levels.indices.contains(stem.rawValue) ? levels[stem.rawValue] : -120 }
}

/// What was separated of a clip, saved beside it.
struct ClipInstruments: Codable, Equatable {
    static let currentVersion = 1
    var version = Self.currentVersion
    var windows: [InstrumentWindow] = []

    /// A window that starts at `start` seconds of the file was separated already.
    func has(_ start: Double) -> Bool { windows.contains { abs($0.start - start) < 0.5 } }
}

/// Where the instruments of a recording are at, for the session view.
enum InstrumentListening: Equatable, Sendable {
    /// Nothing to listen to, or a listening that stopped and goes on the next time.
    case idle
    /// The share of the windows separated so far.
    case listening(Double)
    case done
    /// The Instruments model isn't downloaded.
    case modelMissing
    case failed
}

/// Where an instrument comes in after a long stretch without it.
struct InstrumentEntrance: Equatable, Hashable, Sendable {
    let stem: Stem
    let time: Double
}

enum StudioInstruments {
    static func url(_ clipFile: URL) -> URL {
        clipFile.deletingPathExtension().appendingPathExtension("instruments.json")
    }

    static func load(_ clipFile: URL) -> ClipInstruments? {
        guard let data = try? Data(contentsOf: url(clipFile)),
              let found = try? JSONDecoder().decode(ClipInstruments.self, from: data),
              found.version == ClipInstruments.currentVersion else { return nil }
        return found
    }

    static func save(_ instruments: ClipInstruments, for clipFile: URL) {
        guard let data = try? JSONEncoder().encode(instruments) else { return }
        try? data.write(to: url(clipFile), options: .atomic)
    }

    /// A lane's windows in the recording's time: each window of a clip whose middle plays in the lane. `pieces` are
    /// sorted, as `ProjectState.pieces(of:)` gives them.
    static func lane(_ pieces: [LanePiece], rate: Double, instruments: (String) -> ClipInstruments?) -> [InstrumentWindow] {
        var out: [InstrumentWindow] = []
        var loaded: [String: ClipInstruments?] = [:]
        for piece in pieces {
            if loaded[piece.file] == nil { loaded[piece.file] = .some(instruments(piece.file)) }
            guard let clip = loaded[piece.file] ?? nil else { continue }
            let from = Double(piece.offset) / rate, to = Double(piece.offset + piece.frames) / rate
            let shift = Double(piece.start) / rate - from
            for window in clip.windows {
                let middle = window.start + window.length / 2
                guard middle >= from, middle < to else { continue }
                out.append(InstrumentWindow(start: window.start + shift, length: window.length, levels: window.levels))
            }
        }
        return out.sorted { $0.start < $1.start }
    }
}

/// When an instrument counts as heard in a window, and where it comes in.
enum InstrumentHearing {
    /// Seconds between two windows of music that the stems model separates.
    static let step = 30.0
    /// Seconds without an instrument after which it coming back is marked: the "large stretch".
    static let absence = 60.0
    /// Seconds after the start of a part where an instrument coming in isn't marked, since the part shows the place.
    static let partStart = 10.0
    /// Seconds after an instrument comes in during which a second window has to hear it too, so a single window that
    /// hears it by mistake doesn't mark it.
    static let confirm = 30.0
    /// An instrument is heard in a window when its stem is louder than this, in dBFS…
    static let floor: Float = -50
    /// …and at most this many decibels below the loudest stem of the window.
    static let spread: Float = 20
    /// The instruments that the session view names. Other holds whatever the model couldn't place, so it is no
    /// instrument that anyone looks for.
    static let shown: [Stem] = [.bass, .drums, .guitar, .piano, .vocals, .winds]

    static func heard(_ stem: Stem, in window: InstrumentWindow) -> Bool {
        let loudest = shown.map(window.level).max() ?? -120
        let level = window.level(stem)
        return level > floor && level > loudest - spread
    }

    /// Where each instrument comes in after `absence` seconds without it, from windows sorted by time. The time
    /// before the first window counts as a stretch without every instrument, and the time that wasn't separated (talk,
    /// silence) counts as a stretch without them. An instrument that comes in within `partStart` seconds of the start
    /// of a part in `partStarts` isn't marked.
    static func entrances(_ windows: [InstrumentWindow], partStarts: [Double], from start: Double = 0) -> [InstrumentEntrance] {
        var out: [InstrumentEntrance] = []
        for stem in shown {
            let flags = confirmed(stem, windows)
            var lastHeard = start
            for (window, on) in zip(windows, flags) where on {
                defer { lastHeard = window.start + window.length }
                guard window.start - lastHeard >= absence else { continue }
                guard !partStarts.contains(where: { window.start >= $0 - 1e-9 && window.start < $0 + partStart }) else { continue }
                out.append(InstrumentEntrance(stem: stem, time: window.start))
            }
        }
        return out.sorted { $0.time < $1.time || ($0.time == $1.time && $0.stem.rawValue < $1.stem.rawValue) }
    }

    /// The windows that hear `stem`, without one that hears it alone: when other windows were separated within
    /// `confirm` seconds of it and none of them hears it, that window heard it by mistake.
    static func confirmed(_ stem: Stem, _ windows: [InstrumentWindow]) -> [Bool] {
        let flags = windows.map { heard(stem, in: $0) }
        return flags.indices.map { i in
            guard flags[i] else { return false }
            let near = windows.indices.filter { $0 != i && abs(windows[$0].start - windows[i].start) <= confirm }
            return near.isEmpty || near.contains { flags[$0] }
        }
    }

    /// The instruments heard in `range`, in the order of `shown`: in at least two of its windows, or in its only one.
    static func heard(in range: ClosedRange<Double>, windows: [InstrumentWindow]) -> [Stem] {
        let inside = windows.filter { range.contains($0.start + $0.length / 2) }
        guard !inside.isEmpty else { return [] }
        let needed = inside.count >= 2 ? 2 : 1
        return shown.filter { stem in inside.count(where: { heard(stem, in: $0) }) >= needed }
    }

    /// The starts of the windows to separate in `duration` seconds, one every `step` seconds where `music` says the
    /// window is mostly music.
    static func plan(duration: Double, length: Double, music: (ClosedRange<Double>) -> Bool) -> [Double] {
        guard duration >= length else { return duration > 1 && music(0 ... duration) ? [0] : [] }
        var out: [Double] = []
        var t = 0.0
        while t + length <= duration + 1e-9 {
            if music(t ... t + length) { out.append(t) }
            t += step
        }
        return out
    }

    /// The starts of three more windows between two windows `step` apart where an instrument changes, so the place where
    /// it comes in is found within a few seconds.
    static func refinement(_ windows: [InstrumentWindow]) -> [Double] {
        var out: [Double] = []
        for (a, b) in zip(windows, windows.dropFirst()) {
            // Only between two windows of the first listening, so the windows added here aren't split again.
            let gap = b.start - a.start
            guard gap >= step * 0.9, gap <= step * 1.5 else { continue }
            guard shown.contains(where: { heard($0, in: a) != heard($0, in: b) }) else { continue }
            for k in 1 ... 2 { out.append(a.start + gap * Double(k) / 3) }
        }
        return out
    }
}
